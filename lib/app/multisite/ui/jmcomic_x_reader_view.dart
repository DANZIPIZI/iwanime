import 'dart:async';
import 'dart:math' as math;

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// 阅读器点击区域动作
enum ReaderTapAction { previousPage, nextPage, toggleControls }

/// 双页对开排版中的单个跨页组（包含 1 张封面/宽图跨页，或 2 张并排单页）
class ReaderSpread {
  final List<int> pages;

  const ReaderSpread(this.pages);

  int get primaryPage => pages.first;
  int get lastPage => pages.last;
  bool get isDouble => pages.length == 2;
}

class _ReaderPageSlotAlignment extends InheritedWidget {
  final Alignment alignment;

  const _ReaderPageSlotAlignment({
    required this.alignment,
    required super.child,
  });

  @override
  bool updateShouldNotify(covariant _ReaderPageSlotAlignment oldWidget) =>
      oldWidget.alignment != alignment;
}

/// 缩放与位移快照（与 JMComicX ReaderZoomTransform 对齐）
class ReaderZoomState {
  final double scale;
  final Offset offset;

  const ReaderZoomState({
    this.scale = JmcomicXReaderView.minZoom,
    this.offset = Offset.zero,
  });

  bool get isZoomed => JmcomicXReaderView.isZoomedScale(scale);
}

/// 目录中的单个章节描述
class ReaderChapterMeta {
  final String id;
  final String title;
  final String? subtitle;
  final bool available;

  const ReaderChapterMeta({
    required this.id,
    required this.title,
    this.subtitle,
    this.available = true,
  });
}

/// 统一 JMComicX 风格漫画/写真阅读器引擎（供 JMComic 与全部其他漫画/写真站共用）：
/// - 1:1 复刻 JMComicX 原生多点触控自由缩放算法（1.0x~4.0x 双指围绕中心点缩放 + 双指平移 +
///   缩放态单指平移/条漫连续滚动 + 180ms 双击平滑缩放 1.0x⇄2.5x，完全摒弃卡顿冲突的 InteractiveViewer）
/// - 触屏左右半屏极速无闪烁翻页：左半屏上一页、右半屏下一页、正中窄区开关菜单，
///   条漫模式优先平滑滚动到已挂载页（零重建零黑闪），远距跳转走 center 锚点精准直达
/// - 完整保留 JMComicX 顶栏、底栏、电量时间/页码角标、预览图精准定页、拉动换章与音量键翻页
class JmcomicXReaderView extends StatefulWidget {
  static const double minZoom = 1.0;
  static const double maxZoom = 4.0;
  static const double doubleTapZoom = 2.5;
  static const double zoomEpsilon = 0.01;

  static DateTime _suppressTapUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// 供画布内的「重试加载」按钮调用，避免点击按钮同时触发背景翻页
  static void suppressNextCanvasTap() {
    _suppressTapUntil = DateTime.now().add(const Duration(milliseconds: 280));
  }

  /// 获取当前页面槽位的对齐方式（双页对开模式下左页贴近中缝靠右、右页贴近中缝靠左）
  static Alignment pageAlignmentOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_ReaderPageSlotAlignment>()
            ?.alignment ??
        Alignment.center;
  }

  /// 宽幅跨页检测阈值（自然宽/高 >= 1.15 视为自带双页跨图，自动独占全屏显示）
  static const double wideSpreadAspectThreshold = 1.15;

  /// 判断当前视口与模式设置下是否应启用平板双页对开排版
  static bool isEffectiveDoublePage({
    required Size viewportSize,
    required String doublePageMode,
    required bool isVerticalMode,
    String? tabletModeOverride,
  }) {
    if (isVerticalMode) return false;
    switch (doublePageMode) {
      case 'always':
        return true;
      case 'off':
        return false;
      default:
        return TabletLayoutUtils.shouldUseSplitDetailLayout(
          viewportSize,
          modeOverride: tabletModeOverride,
        );
    }
  }

  /// 构建双页对开分组表（对标 Mihon / EhViewer / JMComicX 平板双页算法）：
  /// - [coverAlone] 为 true 时第 1 页（索引 0）单独作封面，后续按 (2,3)(4,5)... 对齐
  /// - 若已探测到某页自然宽高比 >= [wideAspectThreshold]（横向双页跨图），自动独占全屏不与邻页挤压
  static List<ReaderSpread> buildDoublePageSpreads({
    required int pageCount,
    required bool coverAlone,
    Map<int, double> pageAspects = const {},
    double wideAspectThreshold = wideSpreadAspectThreshold,
  }) {
    if (pageCount <= 0) return const [];
    final spreads = <ReaderSpread>[];
    int i = 0;
    if (coverAlone && pageCount > 1) {
      spreads.add(const ReaderSpread([0]));
      i = 1;
    }
    bool isWide(int idx) => (pageAspects[idx] ?? 0.0) >= wideAspectThreshold;
    while (i < pageCount) {
      if (isWide(i)) {
        spreads.add(ReaderSpread([i]));
        i++;
      } else if (i + 1 < pageCount && !isWide(i + 1)) {
        spreads.add(ReaderSpread([i, i + 1]));
        i += 2;
      } else {
        spreads.add(ReaderSpread([i]));
        i++;
      }
    }
    return spreads;
  }

  /// 查找指定页码所属的跨页分组索引
  static int spreadIndexForPage(List<ReaderSpread> spreads, int pageIndex) {
    if (spreads.isEmpty) return 0;
    for (int s = 0; s < spreads.length; s++) {
      final p = spreads[s].pages;
      if (pageIndex >= p.first && pageIndex <= p.last) {
        return s;
      }
    }
    return pageIndex < 0 ? 0 : spreads.length - 1;
  }

  static bool isZoomedScale(double scale) => scale > minZoom + zoomEpsilon;

  /// 将缩放后的视口平移量严格约束在可见边界内，不露出多余黑边（与 JMComicX 一致）
  static Offset constrainZoomOffset({
    required Offset offset,
    required double scale,
    required Size viewportSize,
  }) {
    final safeScale = scale.clamp(minZoom, maxZoom);
    final maxX = math.max(0.0, viewportSize.width * (safeScale - 1.0) / 2.0);
    final maxY = math.max(0.0, viewportSize.height * (safeScale - 1.0) / 2.0);
    return Offset(
      offset.dx.clamp(-maxX, maxX),
      offset.dy.clamp(-maxY, maxY),
    );
  }

  /// 计算以任意触控焦点为中心的缩放与平移结果（与 JMComicX readerZoomOffsetAfterGesture 公式完全等价）
  static ReaderZoomState computeZoomAfterGesture({
    required Offset currentOffset,
    required double currentScale,
    required double requestedScale,
    required Offset focus,
    required Size viewportSize,
    Offset pan = Offset.zero,
  }) {
    final nextScale = requestedScale.clamp(minZoom, maxZoom);
    if (!isZoomedScale(nextScale) ||
        viewportSize.width <= 0 ||
        viewportSize.height <= 0) {
      return const ReaderZoomState();
    }
    final safeCurrent = currentScale.clamp(minZoom, maxZoom);
    final ratio = nextScale / safeCurrent;
    final centerX = viewportSize.width / 2.0;
    final centerY = viewportSize.height / 2.0;
    final relX = focus.dx.isFinite ? focus.dx - centerX : 0.0;
    final relY = focus.dy.isFinite ? focus.dy - centerY : 0.0;
    final candidate = Offset(
      currentOffset.dx * ratio + relX * (1.0 - ratio) + pan.dx,
      currentOffset.dy * ratio + relY * (1.0 - ratio) + pan.dy,
    );
    return ReaderZoomState(
      scale: nextScale,
      offset: constrainZoomOffset(
        offset: candidate,
        scale: nextScale,
        viewportSize: viewportSize,
      ),
    );
  }

  /// 纯函数点击分区判定：
  /// - 菜单栏打开时或关闭触屏翻页时：点击任意处切换菜单栏
  /// - 沉浸阅读时：正中窄区（X: 36%~64%, Y: 34%~66%）切换菜单栏；
  ///   普通从左到右（LTR）：左半屏上一页、右半屏下一页；
  ///   日漫从右到左（RTL）：左半屏下一页、右半屏上一页。
  static ReaderTapAction resolveTapZone({
    required double dx,
    required double dy,
    required double width,
    required double height,
    required bool tapZonePagingEnabled,
    bool controlsVisible = false,
    bool rtl = false,
  }) {
    if (width <= 0 || height <= 0 || controlsVisible || !tapZonePagingEnabled) {
      return ReaderTapAction.toggleControls;
    }
    final rx = dx / width;
    final ry = dy / height;
    if (rx >= 0.36 && rx <= 0.64 && ry >= 0.34 && ry <= 0.66) {
      return ReaderTapAction.toggleControls;
    }
    final isLeft = rx < 0.5;
    if (rtl) {
      return isLeft ? ReaderTapAction.nextPage : ReaderTapAction.previousPage;
    }
    return isLeft ? ReaderTapAction.previousPage : ReaderTapAction.nextPage;
  }

  /// 从可见比例映射中选出当前占屏最大的页码
  static int selectMostVisiblePage(
    Map<int, double> visibleFractions, {
    required int fallback,
  }) {
    if (visibleFractions.isEmpty) return fallback;
    int bestIndex = fallback;
    double bestFraction = -1;
    visibleFractions.forEach((idx, frac) {
      if (frac > bestFraction ||
          (frac == bestFraction && idx < bestIndex)) {
        bestFraction = frac;
        bestIndex = idx;
      }
    });
    return bestIndex;
  }

  final String chapterKey;
  final String title;
  final String subtitle;
  final bool isOffline;
  final int pageCount;
  final int initialPage;
  final List<ReaderChapterMeta> chapters;
  final int currentChapterIndex;
  final bool loading;
  final Object? error;
  final VoidCallback? onRetryLoad;
  final Widget Function(
    BuildContext context,
    int pageIndex,
    BoxFit fit,
    void Function(int width, int height) onDimensions,
  )
  pageBuilder;
  final ValueChanged<int>? onPageChanged;
  final void Function(int chapterIndex, {bool landOnLastPage})? onSelectChapter;
  final VoidCallback? onBack;

  const JmcomicXReaderView({
    super.key,
    required this.chapterKey,
    required this.title,
    required this.subtitle,
    this.isOffline = false,
    required this.pageCount,
    this.initialPage = 0,
    this.chapters = const [],
    this.currentChapterIndex = 0,
    this.loading = false,
    this.error,
    this.onRetryLoad,
    required this.pageBuilder,
    this.onPageChanged,
    this.onSelectChapter,
    this.onBack,
  });

  @override
  State<JmcomicXReaderView> createState() => _JmcomicXReaderViewState();
}

class _JmcomicXReaderViewState extends State<JmcomicXReaderView>
    with SingleTickerProviderStateMixin {
  final FocusNode _keyFocusNode = FocusNode(debugLabel: 'JmcomicXReaderKeys');
  final Map<int, double> _visibleFractions = {};
  final Map<int, double> _pageAspects = {};
  final Map<int, GlobalKey> _pageKeys = {};

  // 高帧率缩放状态通知器：捏合/平移/动画每帧仅刷新 Transform，零整树重建
  final ValueNotifier<ReaderZoomState> _zoomNotifier = ValueNotifier(
    const ReaderZoomState(),
  );
  late final AnimationController _zoomAnimCtrl;
  ReaderZoomState _zoomAnimStart = const ReaderZoomState();
  ReaderZoomState _zoomAnimTarget = const ReaderZoomState();
  bool _showZoomBadge = false;
  Timer? _zoomBadgeTimer;

  // 多点触控与单击/双击原始指针追踪（无手势竞技场延迟与冲突）
  final Map<int, Offset> _activePointers = {};
  bool _pinchActive = false;
  bool _hadMultiTouchInGesture = false;
  Offset _lastPinchCentroid = Offset.zero;
  double _lastPinchSpan = 0;

  int? _tapPointerId;
  Offset _tapDownPos = Offset.zero;
  DateTime _tapDownTime = DateTime.fromMillisecondsSinceEpoch(0);
  Offset _lastSinglePos = Offset.zero;
  bool _tapCandidateValid = false;

  DateTime? _lastTapUpTime;
  Offset _lastTapUpPos = Offset.zero;
  Timer? _pendingSingleTapTimer;

  static const Duration _doubleTapWindow = Duration(milliseconds: 195);
  static const double _tapSlopPx = 12.0;
  static const double _doubleTapMaxDistPx = 44.0;
  static const Duration _tapMaxDuration = Duration(milliseconds: 260);

  JmcomicService? get _prefs =>
      Get.isRegistered<JmcomicService>() ? JmcomicService.to : null;

  bool get _verticalMode => _prefs?.readerVerticalMode.value ?? true;
  bool get _volumeKeyTurn => _prefs?.readerVolumeKeyTurn.value ?? true;
  bool get _tapZonePaging => _prefs?.readerTapZonePaging.value ?? true;
  bool get _continuousFlip => _prefs?.readerContinuousChapterFlip.value ?? true;
  String get _doublePageMode => _prefs?.readerDoublePageMode.value ?? 'auto';
  bool get _isRtl => _prefs?.readerRtl.value ?? false;
  bool get _coverAlone => _prefs?.readerCoverAlone.value ?? true;

  bool get _effectiveDoublePage => JmcomicXReaderView.isEffectiveDoublePage(
    viewportSize: _viewportSize,
    doublePageMode: _doublePageMode,
    isVerticalMode: _verticalMode,
  );

  bool get _effectiveRtl => !_verticalMode && _isRtl;

  List<ReaderSpread> _currentSpreads() =>
      JmcomicXReaderView.buildDoublePageSpreads(
        pageCount: widget.pageCount,
        coverAlone: _coverAlone,
        pageAspects: _pageAspects,
      );

  String _lastHorizontalLayoutKey = '';
  bool _spreadRebuildScheduled = false;

  bool _showControls = false;
  late int _currentPage;
  late int _anchorPage;
  int _anchorNonce = 0;
  double? _sliderDraft;
  DateTime _suppressVisibilityUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Size _viewportSize = Size.zero;

  PageController? _pageController;
  ScrollController _verticalScroll = ScrollController();
  Key _centerKey = UniqueKey();

  // 章首/章末拉动换章状态
  int _flipDirection = 0; // -1 上一话, 1 下一话
  double _flipOverscroll = 0;
  bool _flipArmed = false;
  static const double _flipThreshold = 110;

  // 沉浸角标电量与时间
  final Battery _battery = Battery();
  int? _batteryLevel;
  BatteryState _batteryState = BatteryState.unknown;
  String _timeLabel = _formatNow();
  Timer? _statusTimer;

  bool get _hasPrevChapter =>
      widget.chapters.length > 1 &&
      widget.currentChapterIndex > 0 &&
      widget.onSelectChapter != null;

  bool get _hasNextChapter =>
      widget.chapters.length > 1 &&
      widget.currentChapterIndex >= 0 &&
      widget.currentChapterIndex + 1 < widget.chapters.length &&
      widget.onSelectChapter != null;

  GlobalKey _keyForPage(int index) =>
      _pageKeys.putIfAbsent(index, () => GlobalKey(debugLabel: 'page_$index'));

  @override
  void initState() {
    super.initState();
    _currentPage = _clampPage(widget.initialPage);
    _anchorPage = _currentPage;
    _pageController = PageController(initialPage: _currentPage);
    _zoomAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(_onZoomAnimTick);
    _applySystemUi();
    _initBatteryAndClock();
  }

  @override
  void didUpdateWidget(covariant JmcomicXReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final chapterChanged = oldWidget.chapterKey != widget.chapterKey;
    final pageCountAppeared =
        oldWidget.pageCount == 0 && widget.pageCount > 0;
    if (chapterChanged || pageCountAppeared) {
      final target = _clampPage(widget.initialPage);
      _currentPage = target;
      _anchorPage = target;
      _sliderDraft = null;
      _visibleFractions.clear();
      _pageKeys.clear();
      if (chapterChanged) {
        _pageAspects.clear();
      }
      _resetZoomImmediate();
      _resetVerticalAnchor(target);
      _lastHorizontalLayoutKey = '';
      _recreatePageController(_controllerIndexForPage(target));
      _suppressVisibilityUntil = DateTime.now().add(
        const Duration(milliseconds: 300),
      );
      if (widget.pageCount > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onPageChanged?.call(_currentPage);
        });
      }
    }
  }

  @override
  void dispose() {
    _pendingSingleTapTimer?.cancel();
    _zoomBadgeTimer?.cancel();
    _statusTimer?.cancel();
    _zoomAnimCtrl.dispose();
    _zoomNotifier.dispose();
    _pageController?.dispose();
    _verticalScroll.dispose();
    _keyFocusNode.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  int _clampPage(int page) {
    if (widget.pageCount <= 0) return 0;
    return page.clamp(0, widget.pageCount - 1);
  }

  int _controllerIndexForPage(int pageIndex) {
    if (_effectiveDoublePage && widget.pageCount > 0) {
      return JmcomicXReaderView.spreadIndexForPage(
        _currentSpreads(),
        pageIndex,
      );
    }
    return pageIndex;
  }

  void _recreatePageController(int initialControllerIndex) {
    _pageController?.dispose();
    _pageController = PageController(initialPage: initialControllerIndex);
  }

  void _resetVerticalAnchor(int targetPage) {
    _verticalScroll.dispose();
    _verticalScroll = ScrollController();
    _centerKey = UniqueKey();
    _anchorPage = targetPage;
    _anchorNonce++;
  }

  void _onZoomAnimTick() {
    final t = Curves.easeOutCubic.transform(_zoomAnimCtrl.value);
    final nextScale =
        _zoomAnimStart.scale + (_zoomAnimTarget.scale - _zoomAnimStart.scale) * t;
    final nextOffset = Offset.lerp(
      _zoomAnimStart.offset,
      _zoomAnimTarget.offset,
      t,
    )!;
    final wasZoomed = _zoomNotifier.value.isZoomed;
    final next = ReaderZoomState(scale: nextScale, offset: nextOffset);
    _zoomNotifier.value = next;
    if (wasZoomed != next.isZoomed && mounted) {
      // 仅在 1.0x 与放大态跨界时通知 ScrollPhysics 刷新
      setState(() {});
    }
  }

  void _resetZoomImmediate() {
    _zoomAnimCtrl.stop();
    _activePointers.clear();
    _pinchActive = false;
    _hadMultiTouchInGesture = false;
    _lastPinchSpan = 0;
    final hadZoom = _zoomNotifier.value.isZoomed;
    _zoomNotifier.value = const ReaderZoomState();
    if (hadZoom && mounted) {
      setState(() => _showZoomBadge = false);
    }
  }

  void _animateZoomTo(double targetScale, Offset focus) {
    final current = _zoomNotifier.value;
    final target = JmcomicXReaderView.computeZoomAfterGesture(
      currentOffset: current.offset,
      currentScale: current.scale,
      requestedScale: targetScale,
      focus: focus,
      viewportSize: _viewportSize,
    );
    _zoomAnimStart = current;
    _zoomAnimTarget = target;
    _zoomAnimCtrl
      ..reset()
      ..forward();
    _revealZoomBadgeBriefly();
  }

  void _revealZoomBadgeBriefly() {
    _zoomBadgeTimer?.cancel();
    if (!_showZoomBadge && mounted) {
      setState(() => _showZoomBadge = true);
    }
    _zoomBadgeTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted && !_pinchActive) {
        setState(() => _showZoomBadge = false);
      }
    });
  }

  void _updateZoomLive(ReaderZoomState next, {bool showBadge = false}) {
    final prevZoomed = _zoomNotifier.value.isZoomed;
    _zoomNotifier.value = next;
    if (prevZoomed != next.isZoomed && mounted) {
      setState(() {});
    }
    if (showBadge) {
      _revealZoomBadgeBriefly();
    }
  }

  // ==================== 原生多点触控与点击识别（JMComicX 核心手感） ====================

  ({Offset centroid, double span}) _computePinchMetrics() {
    final pts = _activePointers.values.toList(growable: false);
    if (pts.isEmpty) return (centroid: Offset.zero, span: 0);
    double sumX = 0;
    double sumY = 0;
    for (final p in pts) {
      sumX += p.dx;
      sumY += p.dy;
    }
    final centroid = Offset(sumX / pts.length, sumY / pts.length);
    double distSum = 0;
    for (final p in pts) {
      distSum += (p - centroid).distance;
    }
    return (centroid: centroid, span: distSum / pts.length);
  }

  void _onPointerDown(PointerDownEvent e) {
    _activePointers[e.pointer] = e.localPosition;
    if (_activePointers.length >= 2) {
      _pendingSingleTapTimer?.cancel();
      _tapCandidateValid = false;
      _hadMultiTouchInGesture = true;
      _zoomAnimCtrl.stop();
      // 立刻冻结正在进行中的惯性滚动或拖动，确保双指捏合从第 0 帧起绝不被列表抢走
      if (_verticalScroll.hasClients) {
        _verticalScroll.position.hold(() {});
      }
      if (_pageController?.hasClients ?? false) {
        _pageController!.position.hold(() {});
      }
      final m = _computePinchMetrics();
      _lastPinchCentroid = m.centroid;
      _lastPinchSpan = m.span;
      if (!_pinchActive) {
        setState(() => _pinchActive = true);
      }
    } else {
      _tapPointerId = e.pointer;
      _tapDownPos = e.localPosition;
      _tapDownTime = DateTime.now();
      _lastSinglePos = e.localPosition;
      _tapCandidateValid = true;
      _hadMultiTouchInGesture = false;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_activePointers.containsKey(e.pointer)) return;
    _activePointers[e.pointer] = e.localPosition;

    if (_activePointers.length >= 2) {
      _hadMultiTouchInGesture = true;
      _tapCandidateValid = false;
      _zoomAnimCtrl.stop();
      final m = _computePinchMetrics();
      if (_lastPinchSpan > 6.0 && m.span > 6.0) {
        final cur = _zoomNotifier.value;
        final factor = m.span / _lastPinchSpan;
        final pan = m.centroid - _lastPinchCentroid;
        final next = JmcomicXReaderView.computeZoomAfterGesture(
          currentOffset: cur.offset,
          currentScale: cur.scale,
          requestedScale: cur.scale * factor,
          focus: m.centroid,
          viewportSize: _viewportSize,
          pan: pan,
        );
        _updateZoomLive(next, showBadge: true);
      }
      _lastPinchCentroid = m.centroid;
      _lastPinchSpan = m.span;
      return;
    }

    // 单指移动
    if (_tapCandidateValid &&
        (e.localPosition - _tapDownPos).distance > _tapSlopPx) {
      _tapCandidateValid = false;
    }

    final delta = e.localPosition - _lastSinglePos;
    _lastSinglePos = e.localPosition;

    final cur = _zoomNotifier.value;
    if (cur.isZoomed && !_hadMultiTouchInGesture) {
      _zoomAnimCtrl.stop();
      if (_verticalMode) {
        // 条漫放大态：单指横向自由平移 offset.dx；纵向默认交给列表丝滑翻页，
        // 若到达顶部/底部边界（或单页长图无可滚动余量）则同时顺滑平移 offset.dy，四角均可查看
        double nextDy = cur.offset.dy;
        final hasScroll = _verticalScroll.hasClients;
        final pos = hasScroll ? _verticalScroll.position : null;
        final atTop = pos == null || pos.pixels <= pos.minScrollExtent + 1.0;
        final atBottom = pos == null || pos.pixels >= pos.maxScrollExtent - 1.0;
        final canPanY =
            (delta.dy > 0 && (atTop || cur.offset.dy < 0)) ||
            (delta.dy < 0 && (atBottom || cur.offset.dy > 0));
        if (canPanY) {
          nextDy += delta.dy;
        }
        final constrained = JmcomicXReaderView.constrainZoomOffset(
          offset: Offset(cur.offset.dx + delta.dx, nextDy),
          scale: cur.scale,
          viewportSize: _viewportSize,
        );
        if (constrained != cur.offset) {
          _updateZoomLive(
            ReaderZoomState(scale: cur.scale, offset: constrained),
          );
        }
      } else {
        // 左右翻页放大态：单指自由 360° 平移整页
        final constrained = JmcomicXReaderView.constrainZoomOffset(
          offset: cur.offset + delta,
          scale: cur.scale,
          viewportSize: _viewportSize,
        );
        if (constrained != cur.offset) {
          _updateZoomLive(
            ReaderZoomState(scale: cur.scale, offset: constrained),
          );
        }
      }
    }
  }

  void _onPointerUpOrCancel(PointerEvent e, {required bool isCancel}) {
    _activePointers.remove(e.pointer);

    if (_activePointers.length < 2 && _pinchActive) {
      _lastPinchSpan = 0;
      if (_activePointers.length == 1) {
        _lastSinglePos = _activePointers.values.first;
      }
      setState(() => _pinchActive = false);
      _revealZoomBadgeBriefly();
    }

    if (isCancel) {
      _tapCandidateValid = false;
      return;
    }

    if (_activePointers.isEmpty &&
        _tapCandidateValid &&
        !_hadMultiTouchInGesture &&
        e.pointer == _tapPointerId) {
      final now = DateTime.now();
      final elapsed = now.difference(_tapDownTime);
      final moved = (e.localPosition - _tapDownPos).distance;
      if (elapsed <= _tapMaxDuration && moved <= _tapSlopPx) {
        if (now.isBefore(JmcomicXReaderView._suppressTapUntil)) {
          return;
        }
        // 判定双击：195ms 内且位移 < 44px -> 取消单击并执行平滑双击缩放
        final prevTap = _lastTapUpTime;
        if (prevTap != null &&
            now.difference(prevTap) <= _doubleTapWindow &&
            (e.localPosition - _lastTapUpPos).distance <= _doubleTapMaxDistPx) {
          _pendingSingleTapTimer?.cancel();
          _lastTapUpTime = null;
          final targetScale = _zoomNotifier.value.isZoomed
              ? JmcomicXReaderView.minZoom
              : JmcomicXReaderView.doubleTapZoom;
          _animateZoomTo(targetScale, e.localPosition);
          return;
        }

        // 若工具栏当前打开，轻点任意处立即收起菜单（无需等待双击窗口）
        if (_showControls) {
          _lastTapUpTime = null;
          _toggleControls();
          return;
        }

        _lastTapUpTime = now;
        _lastTapUpPos = e.localPosition;
        final tapPos = e.localPosition;
        _pendingSingleTapTimer?.cancel();
        _pendingSingleTapTimer = Timer(_doubleTapWindow, () {
          if (!mounted) return;
          if (DateTime.now().isBefore(JmcomicXReaderView._suppressTapUntil)) {
            return;
          }
          _handleSingleTap(tapPos);
        });
      }
    }
  }

  void _handleSingleTap(Offset localPos) {
    final action = JmcomicXReaderView.resolveTapZone(
      dx: localPos.dx,
      dy: localPos.dy,
      width: _viewportSize.width,
      height: _viewportSize.height,
      tapZonePagingEnabled: _tapZonePaging,
      controlsVisible: _showControls,
      rtl: _effectiveRtl,
    );
    switch (action) {
      case ReaderTapAction.previousPage:
        _stepPage(-1);
      case ReaderTapAction.nextPage:
        _stepPage(1);
      case ReaderTapAction.toggleControls:
        _toggleControls();
    }
  }

  // ==================== 翻页与精准跳转（零黑闪平滑定位） ====================

  void _initBatteryAndClock() {
    unawaited(_refreshBatteryAndClock());
    _statusTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(_refreshBatteryAndClock());
    });
  }

  Future<void> _refreshBatteryAndClock() async {
    int? lvl;
    BatteryState state = _batteryState;
    try {
      lvl = await _battery.batteryLevel;
      state = await _battery.batteryState;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _batteryLevel = lvl;
      _batteryState = state;
      _timeLabel = _formatNow();
    });
  }

  static String _formatNow() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  void _applySystemUi() {
    if (_showControls) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    _applySystemUi();
  }

  void _jumpToPage(int target, {bool smooth = false}) {
    if (widget.pageCount <= 0) return;
    final safe = _clampPage(target);

    if (_zoomNotifier.value.isZoomed) {
      _animateZoomTo(JmcomicXReaderView.minZoom, Offset.zero);
    }

    if (_verticalMode) {
      final targetCtx = _pageKeys[safe]?.currentContext;
      if (targetCtx != null) {
        // 目标页已在渲染/缓存树中：直接平滑滚到页首，零重建、零黑闪、零重新解码！
        setState(() {
          _currentPage = safe;
          _sliderDraft = null;
          _suppressVisibilityUntil = DateTime.now().add(
            const Duration(milliseconds: 320),
          );
        });
        unawaited(
          Scrollable.ensureVisible(
            targetCtx,
            duration: smooth
                ? const Duration(milliseconds: 220)
                : Duration.zero,
            curve: Curves.easeOutCubic,
            alignment: 0.0,
          ),
        );
        widget.onPageChanged?.call(safe);
        return;
      }

      // 若是相邻翻页但当前单页超高导致下页尚未进入缓存区，先按屏高平滑翻动
      final delta = safe - _currentPage;
      if (smooth &&
          delta.abs() == 1 &&
          _verticalScroll.hasClients &&
          _viewportSize.height > 0) {
        final pos = _verticalScroll.position;
        final stepPx = _viewportSize.height * 0.85 * delta;
        final nextPx = (pos.pixels + stepPx).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        if ((nextPx - pos.pixels).abs() > 24.0) {
          unawaited(
            _verticalScroll.animateTo(
              nextPx,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
            ),
          );
          return;
        }
      }

      // 远距跳转（进度条 / 目录 / 初始定页）：通过 center 锚点 O(1) 精准落位
      setState(() {
        _currentPage = safe;
        _sliderDraft = null;
        _visibleFractions.clear();
        _pageKeys.clear();
        _suppressVisibilityUntil = DateTime.now().add(
          const Duration(milliseconds: 300),
        );
        _resetVerticalAnchor(safe);
      });
      widget.onPageChanged?.call(safe);
      return;
    }

    // 左右翻页 / 平板双页对开模式
    final isDouble = _effectiveDoublePage;
    final targetCtrlIndex = isDouble
        ? JmcomicXReaderView.spreadIndexForPage(_currentSpreads(), safe)
        : safe;
    setState(() {
      _currentPage = safe;
      _sliderDraft = null;
    });
    final pc = _pageController;
    if (pc != null && pc.hasClients) {
      if (smooth) {
        unawaited(
          pc.animateToPage(
            targetCtrlIndex,
            duration: const Duration(milliseconds: 210),
            curve: Curves.easeOutCubic,
          ),
        );
      } else {
        pc.jumpToPage(targetCtrlIndex);
      }
    } else {
      _recreatePageController(targetCtrlIndex);
    }
    widget.onPageChanged?.call(safe);
  }

  void _stepPage(int delta) {
    if (widget.pageCount <= 0) return;

    if (!_verticalMode && _effectiveDoublePage) {
      final spreads = _currentSpreads();
      if (spreads.isEmpty) return;
      final curSpreadIdx = JmcomicXReaderView.spreadIndexForPage(
        spreads,
        _currentPage,
      );
      final nextSpreadIdx = curSpreadIdx + delta;
      if (nextSpreadIdx < 0) {
        if (_hasPrevChapter) {
          widget.onSelectChapter?.call(
            widget.currentChapterIndex - 1,
            landOnLastPage: true,
          );
        } else {
          showAppToast('已经是第一页');
        }
        return;
      }
      if (nextSpreadIdx >= spreads.length) {
        if (_hasNextChapter) {
          widget.onSelectChapter?.call(
            widget.currentChapterIndex + 1,
            landOnLastPage: false,
          );
        } else {
          showAppToast('已经是最后一页');
        }
        return;
      }
      _jumpToPage(spreads[nextSpreadIdx].primaryPage, smooth: true);
      return;
    }

    final next = _currentPage + delta;
    if (next < 0) {
      if (_hasPrevChapter) {
        widget.onSelectChapter?.call(
          widget.currentChapterIndex - 1,
          landOnLastPage: true,
        );
      } else {
        showAppToast('已经是第一页');
      }
      return;
    }
    if (next >= widget.pageCount) {
      if (_hasNextChapter) {
        widget.onSelectChapter?.call(
          widget.currentChapterIndex + 1,
          landOnLastPage: false,
        );
      } else {
        showAppToast('已经是最后一页');
      }
      return;
    }
    _jumpToPage(next, smooth: true);
  }

  void _onPageVisibility(int pageIndex, double fraction) {
    if (!mounted || !_verticalMode) return;
    if (fraction <= 0.02) {
      _visibleFractions.remove(pageIndex);
    } else {
      _visibleFractions[pageIndex] = fraction;
    }
    if (DateTime.now().isBefore(_suppressVisibilityUntil)) return;
    final best = JmcomicXReaderView.selectMostVisiblePage(
      _visibleFractions,
      fallback: _currentPage,
    );
    if (best != _currentPage && best >= 0 && best < widget.pageCount) {
      setState(() => _currentPage = best);
      widget.onPageChanged?.call(best);
    }
  }

  double _estimatedAspect(int index) {
    final exact = _pageAspects[index];
    if (exact != null && exact > 0.15 && exact < 5.0) return exact;
    if (_pageAspects.isNotEmpty) {
      final sorted = _pageAspects.values.toList()..sort();
      return sorted[sorted.length ~/ 2];
    }
    return 0.71; // 标准漫画约 3:4 宽高比
  }

  void _recordDimensions(int index, int w, int h) {
    if (w <= 0 || h <= 0) return;
    final ratio = w / h;
    final prev = _pageAspects[index];
    if (prev == ratio) return;
    final wasWide =
        (prev ?? 0.0) >= JmcomicXReaderView.wideSpreadAspectThreshold;
    final isNowWide = ratio >= JmcomicXReaderView.wideSpreadAspectThreshold;
    _pageAspects[index] = ratio;

    // 双页模式下若某页被实测为横向双页跨图，自动刷新分组并保持当前阅读页不跳动
    if (wasWide != isNowWide &&
        !_verticalMode &&
        _effectiveDoublePage &&
        !_spreadRebuildScheduled) {
      _spreadRebuildScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _spreadRebuildScheduled = false;
        if (!mounted || !_effectiveDoublePage) return;
        final spreads = _currentSpreads();
        final desiredIdx = JmcomicXReaderView.spreadIndexForPage(
          spreads,
          _currentPage,
        );
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final pc = _pageController;
          if (pc != null &&
              pc.hasClients &&
              (pc.page?.round() ?? -1) != desiredIdx) {
            pc.jumpToPage(desiredIdx);
          }
        });
      });
    }
  }

  bool _onVerticalScrollNotification(ScrollNotification n) {
    if (!_continuousFlip ||
        _zoomNotifier.value.isZoomed ||
        _pinchActive ||
        widget.chapters.length <= 1) {
      return false;
    }
    if (n is OverscrollNotification) {
      final dir = n.overscroll > 0 ? 1 : (n.overscroll < 0 ? -1 : 0);
      if (dir == 0) return false;
      final allowed = dir > 0 ? _hasNextChapter : _hasPrevChapter;
      final nextOver = allowed
          ? (_flipDirection == dir
                ? _flipOverscroll + n.overscroll.abs() * 0.65
                : n.overscroll.abs() * 0.65)
          : 0.0;
      final nextArmed = allowed && nextOver >= _flipThreshold;
      if (nextArmed && !_flipArmed) {
        HapticFeedback.mediumImpact();
      }
      setState(() {
        _flipDirection = dir;
        _flipOverscroll = nextOver;
        _flipArmed = nextArmed;
      });
    } else if (n is ScrollEndNotification) {
      if (_flipDirection != 0) {
        final shouldFlip = _flipArmed;
        final dir = _flipDirection;
        setState(() {
          _flipDirection = 0;
          _flipOverscroll = 0;
          _flipArmed = false;
        });
        if (shouldFlip) {
          if (dir > 0 && _hasNextChapter) {
            widget.onSelectChapter?.call(
              widget.currentChapterIndex + 1,
              landOnLastPage: false,
            );
          } else if (dir < 0 && _hasPrevChapter) {
            widget.onSelectChapter?.call(
              widget.currentChapterIndex - 1,
              landOnLastPage: true,
            );
          }
        }
      }
    }
    return false;
  }

  void _applyReadingMode({required bool vertical, String? doublePageMode}) {
    _prefs?.setReaderVerticalMode(vertical);
    if (doublePageMode != null) {
      _prefs?.setReaderDoublePageMode(doublePageMode);
    }
    _resetZoomImmediate();
    setState(() {
      _pageKeys.clear();
      _lastHorizontalLayoutKey = '';
      _suppressVisibilityUntil = DateTime.now().add(
        const Duration(milliseconds: 300),
      );
      if (vertical) {
        _resetVerticalAnchor(_currentPage);
      } else {
        _recreatePageController(_controllerIndexForPage(_currentPage));
      }
    });
  }

  void _toggleReadingMode() {
    final nextVertical = !_verticalMode;
    _applyReadingMode(vertical: nextVertical);
    final label = nextVertical
        ? '已切换为竖向条漫模式'
        : (_effectiveDoublePage ? '已切换为平板双页对开模式' : '已切换为左右翻页模式');
    showAppToast(label);
  }

  Future<void> _showResponsivePanel({
    required WidgetBuilder builder,
    double tabletWidth = 400,
  }) {
    final size = MediaQuery.sizeOf(context);
    if (TabletLayoutUtils.isTabletLayout(size.width)) {
      final panelW = math.min(tabletWidth, size.width * 0.86);
      return showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: '关闭面板',
        barrierColor: Colors.black54,
        transitionDuration: const Duration(milliseconds: 210),
        pageBuilder: (ctx, _, _) => Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: panelW,
            height: double.infinity,
            child: Material(
              color: Theme.of(ctx).colorScheme.surface,
              elevation: 12,
              clipBehavior: Clip.antiAlias,
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(20),
              ),
              child: SafeArea(child: builder(ctx)),
            ),
          ),
        ),
        transitionBuilder: (_, anim, _, child) {
          final slide = Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic));
          return SlideTransition(position: slide, child: child);
        },
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: builder,
    );
  }

  void _showCatalogSheet() {
    final isTablet = TabletLayoutUtils.isTabletLayout(
      MediaQuery.sizeOf(context).width,
    );
    _showResponsivePanel(
      tabletWidth: 410,
      builder: (ctx) => _ReaderCatalogSheet(
        chapters: widget.chapters,
        currentChapterIndex: widget.currentChapterIndex,
        pageCount: widget.pageCount,
        currentPage: _currentPage,
        asSidePanel: isTablet,
        onSelectChapter: (idx) {
          Navigator.pop(ctx);
          if (idx != widget.currentChapterIndex) {
            widget.onSelectChapter?.call(idx, landOnLastPage: false);
          }
        },
        onJumpToPage: (p) {
          Navigator.pop(ctx);
          _jumpToPage(p);
        },
      ),
    );
  }

  void _showSettingsSheet() {
    final prefs = _prefs;
    if (prefs == null) return;
    final isTablet = TabletLayoutUtils.isTabletLayout(
      MediaQuery.sizeOf(context).width,
    );
    _showResponsivePanel(
      tabletWidth: 410,
      builder: (ctx) => SafeArea(
        child: Obx(() {
          final vertical = prefs.readerVerticalMode.value;
          final doubleMode = prefs.readerDoublePageMode.value;
          final rtl = prefs.readerRtl.value;
          final coverAlone = prefs.readerCoverAlone.value;
          final centerStrip = prefs.readerTabletCenteredStrip.value;

          return ListView(
            shrinkWrap: !isTablet,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
            children: [
              Row(
                children: [
                  Text(
                    '阅读设置',
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.chrome_reader_mode_outlined),
                title: const Text('阅读方式'),
                subtitle: Text(
                  vertical
                      ? '竖向条漫（连续滚动 + 自由缩放）'
                      : (_effectiveDoublePage
                            ? '双页对开（平板书本排版 + 跨图自动全屏）'
                            : '单页翻页（整页切换 + 自由缩放）'),
                ),
                trailing: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('条漫')),
                    ButtonSegment(value: false, label: Text('翻页')),
                  ],
                  selected: {vertical},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) {
                    if (s.first != vertical) {
                      _toggleReadingMode();
                    }
                  },
                ),
              ),
              if (!vertical) ...[
                const SizedBox(height: 4),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.menu_book_outlined),
                  title: const Text('平板双页对开'),
                  subtitle: Text(
                    doubleMode == 'auto'
                        ? '横屏宽屏自动双页，竖屏自动回落单页'
                        : doubleMode == 'always'
                        ? '强制并排双页对开显示'
                        : '始终保持单页显示',
                  ),
                ),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'auto', label: Text('横屏自动')),
                    ButtonSegment(value: 'always', label: Text('始终双页')),
                    ButtonSegment(value: 'off', label: Text('关闭双页')),
                  ],
                  selected: {doubleMode},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) {
                    _applyReadingMode(vertical: false, doublePageMode: s.first);
                  },
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.swap_horiz_rounded),
                  title: const Text('日漫从右到左翻页 (RTL)'),
                  subtitle: Text(
                    rtl
                        ? '右翻前进；双页右先左后，点左半屏下一页'
                        : '左翻前进；双页左先右后，点右半屏下一页',
                  ),
                  value: rtl,
                  onChanged: (v) {
                    prefs.setReaderRtl(v);
                    setState(() => _lastHorizontalLayoutKey = '');
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.book_outlined),
                  title: const Text('双页封面单独显示'),
                  subtitle: const Text('第 1 页单独作为封面，避免跨页错位（错位时可一键切换）'),
                  value: coverAlone,
                  onChanged: (v) {
                    prefs.setReaderCoverAlone(v);
                    setState(() => _lastHorizontalLayoutKey = '');
                  },
                ),
              ] else ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.fit_screen_outlined),
                  title: const Text('平板条漫居中适宽'),
                  subtitle: const Text('宽屏下将条漫限制在舒适阅读宽度，防止单页过长'),
                  value: centerStrip,
                  onChanged: prefs.setReaderTabletCenteredStrip,
                ),
              ],
              const Divider(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.touch_app_outlined),
                title: const Text('触屏左右翻页'),
                subtitle: Text(
                  (!vertical && rtl)
                      ? '日漫模式：点左半屏下一页，点右半屏上一页，中央开关菜单'
                      : '点左半屏上一页，点右半屏下一页，点中央开关菜单，双击缩放',
                ),
                value: prefs.readerTapZonePaging.value,
                onChanged: prefs.setReaderTapZonePaging,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.volume_up_outlined),
                title: const Text('音量键翻页'),
                subtitle: const Text('音量上键上一页，音量下键下一页（不改系统音量）'),
                value: prefs.readerVolumeKeyTurn.value,
                onChanged: prefs.setReaderVolumeKeyTurn,
              ),
              if (widget.chapters.length > 1)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.swipe_vertical_outlined),
                  title: const Text('持续阅读换章'),
                  subtitle: const Text('在章首或章末继续拉动，松手切换上一话／下一话'),
                  value: prefs.readerContinuousChapterFlip.value,
                  onChanged: prefs.setReaderContinuousChapterFlip,
                ),
              const Divider(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.battery_std_rounded),
                title: const Text('沉浸态显示电量与时间'),
                subtitle: const Text('隐藏菜单栏时显示在右上角'),
                value: prefs.readerShowBatteryTime.value,
                onChanged: prefs.setReaderShowBatteryTime,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.format_list_numbered_rounded),
                title: const Text('沉浸态显示当前页码'),
                subtitle: const Text('隐藏菜单栏时显示在右下角'),
                value: prefs.readerShowPageNumber.value,
                onChanged: prefs.setReaderShowPageNumber,
              ),
            ],
          );
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return KeyboardListener(
      focusNode: _keyFocusNode,
      autofocus: true,
      onKeyEvent: (event) {
        if (!_volumeKeyTurn || event is! KeyDownEvent) return;
        if (event.logicalKey == LogicalKeyboardKey.audioVolumeDown ||
            event.logicalKey == LogicalKeyboardKey.pageDown) {
          _stepPage(1);
        } else if (event.logicalKey == LogicalKeyboardKey.audioVolumeUp ||
            event.logicalKey == LogicalKeyboardKey.pageUp) {
          _stepPage(-1);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _stepPage(_effectiveRtl ? -1 : 1);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _stepPage(_effectiveRtl ? 1 : -1);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LayoutBuilder(
          builder: (context, constraints) {
            final newSize = Size(constraints.maxWidth, constraints.maxHeight);
            if (newSize != _viewportSize && newSize.width > 0 && newSize.height > 0) {
              _viewportSize = newSize;
              final cur = _zoomNotifier.value;
              if (cur.isZoomed) {
                final clamped = JmcomicXReaderView.constrainZoomOffset(
                  offset: cur.offset,
                  scale: cur.scale,
                  viewportSize: newSize,
                );
                if (clamped != cur.offset) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      _zoomNotifier.value = ReaderZoomState(
                        scale: cur.scale,
                        offset: clamped,
                      );
                    }
                  });
                }
              }
            }

            return Obx(() {
              final isVertical = _prefs?.readerVerticalMode.value ?? true;
              final showBattery = _prefs?.readerShowBatteryTime.value ?? true;
              final showPage = _prefs?.readerShowPageNumber.value ?? true;
              final doublePageMode =
                  _prefs?.readerDoublePageMode.value ?? 'auto';
              final isRtl = _prefs?.readerRtl.value ?? false;
              final coverAlone = _prefs?.readerCoverAlone.value ?? true;
              final tabletCenteredStrip =
                  _prefs?.readerTabletCenteredStrip.value ?? true;
              final _ = _prefs?.readerTapZonePaging.value;
              final isDouble = JmcomicXReaderView.isEffectiveDoublePage(
                viewportSize: newSize,
                doublePageMode: doublePageMode,
                isVerticalMode: isVertical,
              );
              final isWideControls = newSize.width >= 680.0;
              final spreads = isDouble
                  ? JmcomicXReaderView.buildDoublePageSpreads(
                      pageCount: widget.pageCount,
                      coverAlone: coverAlone,
                      pageAspects: _pageAspects,
                    )
                  : const <ReaderSpread>[];

              final displayedPage =
                  ((_sliderDraft ?? _currentPage.toDouble()).round()).clamp(
                    0,
                    (widget.pageCount - 1).clamp(0, 99999),
                  );
              String pageBadgeText = '${_currentPage + 1}/${widget.pageCount}';
              String pageBarText = '${displayedPage + 1} / ${widget.pageCount}';
              int progressPage = displayedPage;
              if (isDouble && spreads.isNotEmpty) {
                final activeSpread = spreads[
                    JmcomicXReaderView.spreadIndexForPage(
                      spreads,
                      _currentPage,
                    )];
                if (activeSpread.isDouble) {
                  pageBadgeText =
                      '${activeSpread.pages[0] + 1}-${activeSpread.pages[1] + 1}/${widget.pageCount}';
                }
                if (_sliderDraft == null && activeSpread.isDouble) {
                  pageBarText =
                      '${activeSpread.pages[0] + 1}-${activeSpread.pages[1] + 1} / ${widget.pageCount}';
                  progressPage = activeSpread.lastPage;
                }
              }
              final percent = widget.pageCount > 0
                  ? ((progressPage + 1) * 100 ~/ widget.pageCount)
                  : 0;

              return Stack(
                fit: StackFit.expand,
                children: [
                  // 1. 主阅读画布（外层统一 JMComicX 多点触控缩放 + 触屏左右翻页层）
                  if (widget.loading)
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 14),
                          Text(
                            '正在准备 ${widget.subtitle}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (widget.error != null)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.error_outline_rounded,
                              color: Colors.white70,
                              size: 44,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              widget.error
                                  .toString()
                                  .replaceFirst('Exception: ', ''),
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white70),
                            ),
                            const SizedBox(height: 14),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                OutlinedButton(
                                  onPressed:
                                      widget.onBack ??
                                      () => Navigator.of(context).maybePop(),
                                  child: const Text('返回'),
                                ),
                                if (widget.onRetryLoad != null) ...[
                                  const SizedBox(width: 10),
                                  FilledButton.tonal(
                                    onPressed: widget.onRetryLoad,
                                    child: const Text('重试'),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (widget.pageCount <= 0)
                    const Center(
                      child: Text(
                        '暂无可阅读页面',
                        style: TextStyle(color: Colors.white70),
                      ),
                    )
                  else
                    _buildInteractiveCanvas(
                      isVertical: isVertical,
                      viewportSize: newSize,
                      isDouble: isDouble,
                      isRtl: isRtl,
                      coverAlone: coverAlone,
                      tabletCenteredStrip: tabletCenteredStrip,
                      spreads: spreads,
                    ),

                  // 2. 缩放倍率即时浮标（仅在缩放过程中短暂出现）
                  if (_showZoomBadge)
                    IgnorePointer(
                      child: SafeArea(
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 14),
                            child: ValueListenableBuilder<ReaderZoomState>(
                              valueListenable: _zoomNotifier,
                              builder: (_, z, _) => _ImmersiveBadge(
                                text: '${z.scale.toStringAsFixed(1)}x',
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 3. 沉浸阅读角标（JMComicX 同款右上角电量时间 + 右下角页码）
                  if (!_showControls && widget.pageCount > 0 && !widget.loading)
                    IgnorePointer(
                      child: SafeArea(
                        child: Stack(
                          children: [
                            if (showBattery)
                              Positioned(
                                top: 8,
                                right: 10,
                                child: _ImmersiveBadge(
                                  text: _batteryLevel != null
                                      ? '${_batteryState == BatteryState.charging ? '充电' : '电量'} $_batteryLevel%  $_timeLabel'
                                      : _timeLabel,
                                ),
                              ),
                            if (showPage)
                              Positioned(
                                right: 10,
                                bottom: 10,
                                child: _ImmersiveBadge(text: pageBadgeText),
                              ),
                          ],
                        ),
                      ),
                    ),

                  // 4. 顶部控制条（JMComicX 同款滑入顶栏）
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: AnimatedSlide(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      offset: _showControls ? Offset.zero : const Offset(0, -1.1),
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 180),
                        opacity: _showControls ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !_showControls,
                          child: Material(
                            color: theme.colorScheme.surface.withValues(
                              alpha: 0.96,
                            ),
                            elevation: 2,
                            child: SafeArea(
                              bottom: false,
                              child: Row(
                                children: [
                                  IconButton(
                                    tooltip: '返回',
                                    icon: const Icon(Icons.arrow_back_rounded),
                                    onPressed:
                                        widget.onBack ??
                                        () => Navigator.of(context).maybePop(),
                                  ),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          widget.chapters.length > 1
                                              ? '${widget.isOffline ? '离线 · ' : ''}第 ${widget.currentChapterIndex + 1} / ${widget.chapters.length} 话'
                                              : '${widget.isOffline ? '离线 · ' : ''}${widget.title}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                        Text(
                                          widget.subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  ValueListenableBuilder<ReaderZoomState>(
                                    valueListenable: _zoomNotifier,
                                    builder: (_, z, _) {
                                      if (!z.isZoomed) {
                                        return const SizedBox.shrink();
                                      }
                                      return TextButton(
                                        onPressed: () => _animateZoomTo(
                                          JmcomicXReaderView.minZoom,
                                          Offset.zero,
                                        ),
                                        child: Text(
                                          '${z.scale.toStringAsFixed(1)}x 复位',
                                        ),
                                      );
                                    },
                                  ),
                                  if (isDouble)
                                    IconButton(
                                      tooltip: coverAlone
                                          ? '当前封面单页（点此切换跨页偏移）'
                                          : '当前封面双页（点此封面单页对齐）',
                                      icon: Icon(
                                        coverAlone
                                            ? Icons.filter_1_outlined
                                            : Icons.filter_2_outlined,
                                        size: 20,
                                      ),
                                      onPressed: () {
                                        final next = !coverAlone;
                                        _prefs?.setReaderCoverAlone(next);
                                        setState(
                                          () => _lastHorizontalLayoutKey = '',
                                        );
                                        showAppToast(
                                          next
                                              ? '封面已单页显示（对齐内页跨页）'
                                              : '封面已并入双页偏移',
                                        );
                                      },
                                    ),
                                  if (isWideControls)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 10),
                                      child: SegmentedButton<String>(
                                        style: ButtonStyle(
                                          visualDensity: VisualDensity.compact,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          padding: WidgetStateProperty.all(
                                            const EdgeInsets.symmetric(
                                              horizontal: 10,
                                            ),
                                          ),
                                        ),
                                        segments: const [
                                          ButtonSegment(
                                            value: 'strip',
                                            label: Text('条漫'),
                                          ),
                                          ButtonSegment(
                                            value: 'single',
                                            label: Text('单页'),
                                          ),
                                          ButtonSegment(
                                            value: 'double',
                                            label: Text('双页'),
                                          ),
                                        ],
                                        selected: {
                                          isVertical
                                              ? 'strip'
                                              : (isDouble ? 'double' : 'single'),
                                        },
                                        showSelectedIcon: false,
                                        onSelectionChanged: (s) {
                                          switch (s.first) {
                                            case 'strip':
                                              _applyReadingMode(vertical: true);
                                              showAppToast('已切换为竖向条漫模式');
                                            case 'single':
                                              _applyReadingMode(
                                                vertical: false,
                                                doublePageMode: 'off',
                                              );
                                              showAppToast('已切换为单页翻页模式');
                                            case 'double':
                                              _applyReadingMode(
                                                vertical: false,
                                                doublePageMode: 'auto',
                                              );
                                              if (!JmcomicXReaderView
                                                  .isEffectiveDoublePage(
                                                    viewportSize: newSize,
                                                    doublePageMode: 'auto',
                                                    isVerticalMode: false,
                                                  )) {
                                                _applyReadingMode(
                                                  vertical: false,
                                                  doublePageMode: 'always',
                                                );
                                              }
                                              showAppToast('已切换为平板双页对开模式');
                                          }
                                        },
                                      ),
                                    )
                                  else
                                    IconButton(
                                      tooltip: isVertical
                                          ? '当前条漫模式，点击切换左右翻页'
                                          : '当前左右翻页模式，点击切换条漫',
                                      icon: Icon(
                                        isVertical
                                            ? Icons.view_day_outlined
                                            : Icons.view_carousel_outlined,
                                        size: 21,
                                      ),
                                      onPressed: _toggleReadingMode,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 5. 底部控制面板（JMComicX 同款页码+百分比+滑块+四键操作栏）
                  if (widget.pageCount > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: AnimatedSlide(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOut,
                        offset: _showControls ? Offset.zero : const Offset(0, 1.1),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 180),
                          opacity: _showControls ? 1 : 0,
                          child: IgnorePointer(
                            ignoring: !_showControls,
                            child: Material(
                              color: theme.colorScheme.surfaceContainer
                                  .withValues(alpha: 0.96),
                              elevation: 6,
                              child: SafeArea(
                                top: false,
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 760,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        10,
                                        16,
                                        8,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(
                                                pageBarText,
                                                style: theme
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                              ),
                                              Text(
                                                '$percent%',
                                                style: theme
                                                    .textTheme
                                                    .labelMedium
                                                    ?.copyWith(
                                                      color: theme
                                                          .colorScheme
                                                          .onSurfaceVariant,
                                                    ),
                                              ),
                                            ],
                                          ),
                                      Slider(
                                        value:
                                            (_sliderDraft ??
                                                    _currentPage.toDouble())
                                                .clamp(
                                                  0,
                                                  (widget.pageCount - 1)
                                                      .clamp(1, 99999)
                                                      .toDouble(),
                                                ),
                                        min: 0,
                                        max: (widget.pageCount - 1)
                                            .clamp(1, 99999)
                                            .toDouble(),
                                        onChanged: widget.pageCount <= 1
                                            ? null
                                            : (v) => setState(() {
                                                _sliderDraft = v;
                                              }),
                                        onChangeEnd: widget.pageCount <= 1
                                            ? null
                                            : (v) => _jumpToPage(v.round()),
                                      ),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceAround,
                                        children: [
                                          IconButton(
                                            tooltip: '上一话',
                                            icon: const Icon(
                                              Icons.chevron_left_rounded,
                                            ),
                                            onPressed: _hasPrevChapter
                                                ? () => widget.onSelectChapter
                                                      ?.call(
                                                        widget.currentChapterIndex -
                                                            1,
                                                        landOnLastPage: false,
                                                      )
                                                : null,
                                          ),
                                          IconButton(
                                            tooltip: '目录与选页',
                                            icon: const Icon(
                                              Icons
                                                  .format_list_bulleted_rounded,
                                            ),
                                            onPressed: _showCatalogSheet,
                                          ),
                                          IconButton(
                                            tooltip: '下一话',
                                            icon: const Icon(
                                              Icons.chevron_right_rounded,
                                            ),
                                            onPressed: _hasNextChapter
                                                ? () => widget.onSelectChapter
                                                      ?.call(
                                                        widget.currentChapterIndex +
                                                            1,
                                                        landOnLastPage: false,
                                                      )
                                                : null,
                                          ),
                                          IconButton(
                                            tooltip: '阅读设置',
                                            icon: const Icon(
                                              Icons.settings_outlined,
                                            ),
                                            onPressed: _showSettingsSheet,
                                          ),
                                        ],
                                      ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 6. 章首/章末拉动换章浮卡（JMComicX 同款进度提示）
                  if (_flipDirection != 0)
                    Positioned(
                      left: 24,
                      right: 24,
                      top: _flipDirection < 0
                          ? MediaQuery.paddingOf(context).top + 20
                          : null,
                      bottom: _flipDirection > 0
                          ? MediaQuery.paddingOf(context).bottom + 20
                          : null,
                      child: Center(
                        child: Card(
                          elevation: 6,
                          color: theme.colorScheme.surfaceContainerHigh,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _flipDirection > 0
                                      ? (_hasNextChapter
                                            ? (_flipArmed
                                                  ? '松手进入下一话'
                                                  : '继续上拉进入下一话')
                                            : '已经是最后一话')
                                      : (_hasPrevChapter
                                            ? (_flipArmed
                                                  ? '松手进入上一话'
                                                  : '继续下拉进入上一话')
                                            : '已经是第一话'),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if ((_flipDirection > 0 && _hasNextChapter) ||
                                    (_flipDirection < 0 && _hasPrevChapter)) ...[
                                  const SizedBox(height: 6),
                                  SizedBox(
                                    width: 160,
                                    child: LinearProgressIndicator(
                                      value: (_flipOverscroll / _flipThreshold)
                                          .clamp(0.0, 1.0),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            });
          },
        ),
      ),
    );
  }

  /// 外层原始指针监听 + GPU 硬件加速 Transform 画布（与 JMComicX Box + graphicsLayer 完全对应）
  Widget _buildInteractiveCanvas({
    required bool isVertical,
    required Size viewportSize,
    required bool isDouble,
    required bool isRtl,
    required bool coverAlone,
    required bool tabletCenteredStrip,
    required List<ReaderSpread> spreads,
  }) {
    final readerBody = isVertical
        ? _buildVerticalReader(
            viewportSize,
            tabletCenteredStrip: tabletCenteredStrip,
          )
        : _buildHorizontalReader(
            viewportSize,
            isDouble: isDouble,
            isRtl: isRtl,
            coverAlone: coverAlone,
            spreads: spreads,
          );

    return ClipRect(
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: (e) => _onPointerUpOrCancel(e, isCancel: false),
        onPointerCancel: (e) => _onPointerUpOrCancel(e, isCancel: true),
        child: ValueListenableBuilder<ReaderZoomState>(
          valueListenable: _zoomNotifier,
          builder: (_, zoom, child) {
            final matrix = Matrix4.identity()
              ..translateByDouble(zoom.offset.dx, zoom.offset.dy, 0, 1)
              ..scaleByDouble(zoom.scale, zoom.scale, 1.0, 1.0);
            return Transform(
              alignment: Alignment.center,
              transform: matrix,
              child: child,
            );
          },
          child: readerBody,
        ),
      ),
    );
  }

  Widget _buildVerticalReader(
    Size viewportSize, {
    required bool tabletCenteredStrip,
  }) {
    final anchor = _anchorPage.clamp(0, widget.pageCount - 1);
    final topCount = anchor;
    final bottomCount = widget.pageCount - anchor;
    final bool useCenteredColumn =
        tabletCenteredStrip && viewportSize.width >= 760.0;
    final double stripWidth = useCenteredColumn
        ? math.min(viewportSize.width * 0.74, 860.0)
        : viewportSize.width;

    Widget buildVerticalItem(int pageIndex) {
      final estHeight = stripWidth / _estimatedAspect(pageIndex);
      final double safeMinHeight = estHeight
          .clamp(180.0, math.max(420.0, viewportSize.height * 1.25))
          .toDouble();
      final pageContent = ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: stripWidth,
          maxWidth: stripWidth,
          minHeight: safeMinHeight,
        ),
        child: widget.pageBuilder(
          context,
          pageIndex,
          BoxFit.fitWidth,
          (w, h) => _recordDimensions(pageIndex, w, h),
        ),
      );

      return KeyedSubtree(
        key: _keyForPage(pageIndex),
        child: VisibilityDetector(
          key: ValueKey('vis_${widget.chapterKey}_$pageIndex'),
          onVisibilityChanged: (info) =>
              _onPageVisibility(pageIndex, info.visibleFraction),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: useCenteredColumn
                ? Center(child: pageContent)
                : pageContent,
          ),
        ),
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: _onVerticalScrollNotification,
      child: CustomScrollView(
        key: ValueKey('vscroll_${widget.chapterKey}_${anchor}_$_anchorNonce'),
        controller: _verticalScroll,
        center: _centerKey,
        scrollCacheExtent: const ScrollCacheExtent.viewport(2.4),
        // 双指捏合瞬间锁住列表滚动，绝不抢双指缩放手势；单指（含放大态）始终保持丝滑纵向滚动
        physics: _pinchActive
            ? const NeverScrollableScrollPhysics()
            : const ClampingScrollPhysics(),
        slivers: [
          if (topCount > 0)
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (_, i) => buildVerticalItem(anchor - 1 - i),
                childCount: topCount,
              ),
            ),
          SliverList(
            key: _centerKey,
            delegate: SliverChildBuilderDelegate(
              (_, i) => buildVerticalItem(anchor + i),
              childCount: bottomCount,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHorizontalReader(
    Size viewportSize, {
    required bool isDouble,
    required bool isRtl,
    required bool coverAlone,
    required List<ReaderSpread> spreads,
  }) {
    final layoutKey = '${widget.chapterKey}|$isDouble|$isRtl|$coverAlone';
    final int targetIdx = isDouble
        ? JmcomicXReaderView.spreadIndexForPage(spreads, _currentPage)
        : _clampPage(_currentPage);

    if (_pageController == null || _lastHorizontalLayoutKey != layoutKey) {
      _lastHorizontalLayoutKey = layoutKey;
      _recreatePageController(targetIdx);
    }
    final pc = _pageController!;
    final lockSwipe = _pinchActive || _zoomNotifier.value.isZoomed;

    if (isDouble) {
      return PageView.builder(
        key: ValueKey('hpv_$layoutKey'),
        controller: pc,
        reverse: isRtl,
        itemCount: spreads.length,
        physics: lockSwipe
            ? const NeverScrollableScrollPhysics()
            : const PageScrollPhysics(),
        onPageChanged: (spreadIdx) {
          if (_zoomNotifier.value.isZoomed) {
            _resetZoomImmediate();
          }
          if (spreadIdx < 0 || spreadIdx >= spreads.length) return;
          final page = spreads[spreadIdx].primaryPage;
          setState(() => _currentPage = page);
          widget.onPageChanged?.call(page);
        },
        itemBuilder: (_, spreadIdx) {
          final spread = spreads[spreadIdx];
          if (!spread.isDouble) {
            final idx = spread.primaryPage;
            return SizedBox(
              width: viewportSize.width,
              height: viewportSize.height,
              child: Center(
                child: _ReaderPageSlotAlignment(
                  alignment: Alignment.center,
                  child: widget.pageBuilder(
                    context,
                    idx,
                    BoxFit.contain,
                    (w, h) => _recordDimensions(idx, w, h),
                  ),
                ),
              ),
            );
          }
          final int leftPage = isRtl ? spread.pages[1] : spread.pages[0];
          final int rightPage = isRtl ? spread.pages[0] : spread.pages[1];
          return SizedBox(
            width: viewportSize.width,
            height: viewportSize.height,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _ReaderPageSlotAlignment(
                    alignment: Alignment.centerRight,
                    child: widget.pageBuilder(
                      context,
                      leftPage,
                      BoxFit.contain,
                      (w, h) => _recordDimensions(leftPage, w, h),
                    ),
                  ),
                ),
                Expanded(
                  child: _ReaderPageSlotAlignment(
                    alignment: Alignment.centerLeft,
                    child: widget.pageBuilder(
                      context,
                      rightPage,
                      BoxFit.contain,
                      (w, h) => _recordDimensions(rightPage, w, h),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
    }

    return PageView.builder(
      key: ValueKey('hpv_$layoutKey'),
      controller: pc,
      reverse: isRtl,
      itemCount: widget.pageCount,
      physics: lockSwipe
          ? const NeverScrollableScrollPhysics()
          : const PageScrollPhysics(),
      onPageChanged: (idx) {
        if (_zoomNotifier.value.isZoomed) {
          _resetZoomImmediate();
        }
        setState(() => _currentPage = idx);
        widget.onPageChanged?.call(idx);
      },
      itemBuilder: (_, idx) => SizedBox(
        width: viewportSize.width,
        height: viewportSize.height,
        child: Center(
          child: _ReaderPageSlotAlignment(
            alignment: Alignment.center,
            child: widget.pageBuilder(
              context,
              idx,
              BoxFit.contain,
              (w, h) => _recordDimensions(idx, w, h),
            ),
          ),
        ),
      ),
    );
  }
}

class _ImmersiveBadge extends StatelessWidget {
  final String text;

  const _ImmersiveBadge({required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _ReaderCatalogSheet extends StatefulWidget {
  final List<ReaderChapterMeta> chapters;
  final int currentChapterIndex;
  final int pageCount;
  final int currentPage;
  final bool asSidePanel;
  final ValueChanged<int> onSelectChapter;
  final ValueChanged<int> onJumpToPage;

  const _ReaderCatalogSheet({
    required this.chapters,
    required this.currentChapterIndex,
    required this.pageCount,
    required this.currentPage,
    this.asSidePanel = false,
    required this.onSelectChapter,
    required this.onJumpToPage,
  });

  @override
  State<_ReaderCatalogSheet> createState() => _ReaderCatalogSheetState();
}

class _ReaderCatalogSheetState extends State<_ReaderCatalogSheet> {
  late int _tab; // 0 = 章节, 1 = 选页

  @override
  void initState() {
    super.initState();
    _tab = widget.chapters.length > 1 ? 0 : 1;
  }

  Widget _buildContent(ThemeData theme, ScrollController? scrollCtrl) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
          child: Row(
            children: [
              if (widget.chapters.length > 1)
                SegmentedButton<int>(
                  segments: [
                    ButtonSegment(
                      value: 0,
                      label: Text('章节 (${widget.chapters.length})'),
                    ),
                    ButtonSegment(
                      value: 1,
                      label: Text('跳页 (${widget.pageCount})'),
                    ),
                  ],
                  selected: {_tab},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => setState(() => _tab = s.first),
                )
              else
                Text(
                  '快速跳页 (${widget.pageCount} 页)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _tab == 0
              ? ListView.builder(
                  controller: scrollCtrl,
                  itemCount: widget.chapters.length,
                  itemBuilder: (_, idx) {
                    final ch = widget.chapters[idx];
                    final current = idx == widget.currentChapterIndex;
                    return ListTile(
                      enabled: ch.available,
                      leading: Icon(
                        Icons.format_list_bulleted_rounded,
                        color: current ? theme.colorScheme.primary : null,
                      ),
                      title: Text(
                        ch.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: ch.subtitle != null
                          ? Text(ch.subtitle!)
                          : null,
                      trailing: current
                          ? Text(
                              '当前',
                              style: TextStyle(
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            )
                          : null,
                      onTap: () => widget.onSelectChapter(idx),
                    );
                  },
                )
              : GridView.builder(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.all(14),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: widget.asSidePanel ? 6 : 5,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 1.45,
                  ),
                  itemCount: widget.pageCount,
                  itemBuilder: (_, idx) {
                    final current = idx == widget.currentPage;
                    return FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.zero,
                        backgroundColor: current
                            ? theme.colorScheme.primary
                            : null,
                        foregroundColor: current
                            ? theme.colorScheme.onPrimary
                            : null,
                      ),
                      onPressed: () => widget.onJumpToPage(idx),
                      child: Text('${idx + 1}'),
                    );
                  },
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.asSidePanel) {
      return _buildContent(theme, null);
    }
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      maxChildSize: 0.9,
      builder: (_, scrollCtrl) => _buildContent(theme, scrollCtrl),
    );
  }
}
