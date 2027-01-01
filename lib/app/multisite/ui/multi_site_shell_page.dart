import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/jmcomic/ui/jmcomic_shell_page.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/multisite_video_prefetcher.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/pages/shared_library/shared_library_page.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/ui/widgets/global_zone_switcher_pill.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// 多站点统一壳层页面（承载全部 29 个扩展视频 / 漫画 / 写真站点）
/// 底部导航栏：发现 / 排行榜 / 搜索 / 共同收藏
class MultiSiteShellPage extends StatefulWidget {
  const MultiSiteShellPage({super.key});

  /// 平板左侧 NavigationRail 与本页底部 Tab 的轻量同步通道
  static final RxInt currentTabIndex = 0.obs;
  static void Function(int index)? onExternalTabSelect;

  static void selectTabFromRail(int index) {
    final clamped = index.clamp(0, 3);
    currentTabIndex.value = clamped;
    onExternalTabSelect?.call(clamped);
  }

  @override
  State<MultiSiteShellPage> createState() => _MultiSiteShellPageState();
}

class _MultiSiteShellPageState extends State<MultiSiteShellPage> {
  final MultiSiteService _multi = MultiSiteService.to;
  int _tabIndex = 0;
  Worker? _tagSearchWorker;

  @override
  void initState() {
    super.initState();
    _tabIndex = MultiSiteShellPage.currentTabIndex.value.clamp(0, 3);
    MultiSiteShellPage.onExternalTabSelect = (idx) {
      if (mounted && _tabIndex != idx) {
        setState(() => _tabIndex = idx);
      }
    };
    _tagSearchWorker = ever<({AppSiteId siteId, String query, int nonce})?>(
      _multi.pendingTagSearch,
      (req) {
        if (req == null || !mounted) return;
        if (_tabIndex != 2) {
          _setTab(2);
        }
      },
    );
  }

  @override
  void dispose() {
    _tagSearchWorker?.dispose();
    MultiSiteShellPage.onExternalTabSelect = null;
    super.dispose();
  }

  void _setTab(int idx) {
    setState(() => _tabIndex = idx);
    MultiSiteShellPage.currentTabIndex.value = idx;
  }

  Future<void> _showMirrorPicker(SiteDefinition def) async {
    final current = _multi.http.activeBaseUrl(def.id);
    final selected = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Row(
                children: [
                  Text(
                    '切换 ${def.name} 镜像',
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            for (final mirror in def.mirrors)
              ListTile(
                title: Text(mirror),
                trailing: mirror == current
                    ? Icon(
                        Icons.check_rounded,
                        color: Theme.of(ctx).colorScheme.primary,
                      )
                    : null,
                onTap: () => Navigator.pop(ctx, mirror),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (selected != null && selected != current) {
      await _multi.switchMirror(def.id, selected);
      showAppToast('已切换镜像：$selected', type: AppToastType.success);
    }
  }

  Future<void> _openAuth(AppSiteId siteId) async {
    final ok = await NaviService.navigateToSiteAuthPage(siteId);
    if (ok == true) {
      _multi.triggerReload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isWide = TabletLayoutUtils.isTabletLayout(
      MediaQuery.sizeOf(context).width,
    );

    return Obx(() {
      final siteId = _multi.activeMultiSite.value;
      if (siteId == AppSiteId.jmcomic) {
        return const JmcomicShellPage();
      }
      final reloadNonce = _multi.reloadNonce.value;
      final def = siteId.def;

      return Scaffold(
        appBar: AppBar(
          titleSpacing: 12,
          title: const GlobalZoneSwitcherPill(),
          actions: [
            if (def.hasMirrors)
              IconButton(
                tooltip: '切换镜像',
                icon: const Icon(Icons.dns_outlined, size: 21),
                onPressed: () => _showMirrorPicker(def),
              ),
            IconButton(
              tooltip: def.supportsLogin ? '登录 / Cookie 配置' : '站点验证 / Cookie',
              icon: Icon(
                def.supportsLogin
                    ? Icons.key_outlined
                    : Icons.verified_user_outlined,
                size: 21,
              ),
              onPressed: () => _openAuth(siteId),
            ),
          ],
        ),
        body: IndexedStack(
          index: _tabIndex,
          children: [
            _SiteFeedTab(
              key: ValueKey('discover_${siteId.key}_$reloadNonce'),
              siteId: siteId,
              isRanking: false,
              tabs: def.discoverTabs,
            ),
            _SiteFeedTab(
              key: ValueKey('ranking_${siteId.key}_$reloadNonce'),
              siteId: siteId,
              isRanking: true,
              tabs: def.rankingTabs,
            ),
            _SiteSearchTab(
              key: ValueKey('search_${siteId.key}_$reloadNonce'),
              siteId: siteId,
            ),
            const SharedLibraryPage(embedded: true),
          ],
        ),
        bottomNavigationBar: isWide
            ? null
            : NavigationBar(
                height: 64,
                selectedIndex: _tabIndex,
                onDestinationSelected: _setTab,
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.explore_outlined),
                    selectedIcon: Icon(Icons.explore_rounded),
                    label: '发现',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.leaderboard_outlined),
                    selectedIcon: Icon(Icons.leaderboard_rounded),
                    label: '排行榜',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.search_outlined),
                    selectedIcon: Icon(Icons.search_rounded),
                    label: '搜索',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.star_outline_rounded),
                    selectedIcon: Icon(Icons.star_rounded),
                    label: '共同收藏',
                  ),
                ],
              ),
      );
    });
  }
}

/// 统一站点筛选弹窗（供发现 / 排行榜 / 搜索共用）
Future<Map<String, String>?> _showSiteFilterSheet({
  required BuildContext context,
  required SiteDefinition def,
  required Map<String, String> currentFilters,
}) {
  final working = Map<String, String>.from(currentFilters);
  return showModalBottomSheet<Map<String, String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final theme = Theme.of(ctx);
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 12, 8),
                child: Row(
                  children: [
                    Text(
                      '${def.name} 筛选',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setSheetState(() => working.clear()),
                      child: const Text('重置'),
                    ),
                    const SizedBox(width: 4),
                    FilledButton(
                      onPressed: () {
                        final cleaned = <String, String>{
                          for (final e in working.entries)
                            if (e.value.trim().isNotEmpty)
                              e.key: e.value.trim(),
                        };
                        Navigator.pop(ctx, cleaned);
                      },
                      child: const Text('应用'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  children: [
                    for (final group in def.filterGroups) ...[
                      Text(
                        group.label,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: group.options.map((opt) {
                          final selected =
                              (working[group.key] ?? group.defaultValue) ==
                              opt.value;
                          return ChoiceChip(
                            label: Text(opt.label),
                            selected: selected,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) {
                              setSheetState(() {
                                if (opt.value.isEmpty) {
                                  working.remove(group.key);
                                } else {
                                  working[group.key] = opt.value;
                                }
                              });
                            },
                          );
                        }).toList(growable: false),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// 发现 / 排行榜通用分页网格视图（支持筛选与单图模式分页续载）
class _SiteFeedTab extends StatefulWidget {
  final AppSiteId siteId;
  final bool isRanking;
  final List<SiteTabSpec> tabs;

  const _SiteFeedTab({
    super.key,
    required this.siteId,
    required this.isRanking,
    required this.tabs,
  });

  @override
  State<_SiteFeedTab> createState() => _SiteFeedTabState();
}

class _SiteFeedTabState extends State<_SiteFeedTab>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  late String _activeTabKey;

  final List<SiteMediaItem> _items = [];
  Map<String, String> _filters = const {};
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasNext = true;
  int _page = 1;
  String? _nextCursor;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _activeTabKey = widget.tabs.isNotEmpty ? widget.tabs.first.key : 'latest';
    _scrollController.addListener(_onScroll);
    _load(refresh: true);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || _loadingMore || !_hasNext) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      _load(refresh: false);
    }
  }

  Future<List<SiteMediaItem>> _load({required bool refresh}) async {
    if (refresh) {
      setState(() {
        _loading = true;
        _error = null;
        _page = 1;
        _nextCursor = null;
        _hasNext = true;
      });
    } else {
      if (_loadingMore || !_hasNext) return const [];
      setState(() => _loadingMore = true);
    }

    final reqTab = _activeTabKey;
    final reqFilters = Map<String, String>.from(_filters);
    final reqPage = refresh ? 1 : _page + 1;
    final reqCursor = refresh ? null : _nextCursor;

    try {
      final adapter = MultiSiteService.to.adapterFor(widget.siteId);
      final feed = widget.isRanking
          ? await adapter.fetchRanking(
              tabKey: reqTab,
              page: reqPage,
              cursor: reqCursor,
              filters: reqFilters,
            )
          : await adapter.fetchDiscover(
              tabKey: reqTab,
              page: reqPage,
              cursor: reqCursor,
              filters: reqFilters,
            );
      if (!mounted || reqTab != _activeTabKey) return const [];
      final newlyAdded = <SiteMediaItem>[];
      setState(() {
        if (refresh) {
          _items
            ..clear()
            ..addAll(feed.items);
          newlyAdded.addAll(feed.items);
        } else {
          final existingIds = _items.map((e) => e.mediaId).toSet();
          for (final it in feed.items) {
            if (existingIds.add(it.mediaId)) {
              _items.add(it);
              newlyAdded.add(it);
            }
          }
        }
        _page = feed.page;
        _nextCursor = feed.nextCursor;
        _hasNext = feed.hasNext && feed.items.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
      return newlyAdded;
    } catch (e) {
      if (!mounted || reqTab != _activeTabKey) return const [];
      setState(() {
        _error = e;
        _loading = false;
        _loadingMore = false;
      });
      return const [];
    }
  }

  void _selectSubTab(String key) {
    if (_activeTabKey == key) return;
    setState(() {
      _activeTabKey = key;
      _items.clear();
    });
    _load(refresh: true);
  }

  Future<void> _openFilterSheet() async {
    final result = await _showSiteFilterSheet(
      context: context,
      def: widget.siteId.def,
      currentFilters: _filters,
    );
    if (result == null || !mounted) return;
    setState(() {
      _filters = result;
      _items.clear();
    });
    _load(refresh: true);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final def = widget.siteId.def;
    final showTopBar = widget.tabs.length > 1 || def.hasFilters;
    final activeFilterCount = _filters.length;

    return Column(
      children: [
        if (showTopBar)
          SizedBox(
            height: 46,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              scrollDirection: Axis.horizontal,
              children: [
                if (def.hasFilters) ...[
                  FilterChip(
                    avatar: Icon(
                      Icons.tune_rounded,
                      size: 16,
                      color: activeFilterCount > 0
                          ? theme.colorScheme.onSecondaryContainer
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                    label: Text(
                      activeFilterCount > 0 ? '筛选·$activeFilterCount' : '筛选',
                    ),
                    selected: activeFilterCount > 0,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => _openFilterSheet(),
                  ),
                  if (widget.tabs.length > 1) const SizedBox(width: 8),
                ],
                if (widget.tabs.length > 1)
                  for (int idx = 0; idx < widget.tabs.length; idx++) ...[
                    ChoiceChip(
                      label: Text(widget.tabs[idx].label),
                      selected: widget.tabs[idx].key == _activeTabKey,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _selectSubTab(widget.tabs[idx].key),
                    ),
                    if (idx + 1 < widget.tabs.length) const SizedBox(width: 8),
                  ],
              ],
            ),
          ),
        Expanded(child: _buildBody(theme)),
      ],
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return _SiteErrorState(
        siteId: widget.siteId,
        error: _error!,
        onRetry: () => _load(refresh: true),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.inbox_outlined,
              size: 44,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            const Text('暂无内容'),
            const SizedBox(height: 10),
            FilledButton.tonal(
              onPressed: () => _load(refresh: true),
              child: const Text('刷新'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      child: _MediaCardGrid(
        siteId: widget.siteId,
        scrollController: _scrollController,
        items: _items,
        showRankBadges: widget.isRanking,
        loadingMore: _loadingMore,
        onLoadMoreForViewer: widget.siteId.isSingleImageSite
            ? () => _load(refresh: false)
            : null,
      ),
    );
  }
}

/// 搜索页签（支持筛选 + 接收来自单图/详情页的标签跳转搜索）
class _SiteSearchTab extends StatefulWidget {
  final AppSiteId siteId;

  const _SiteSearchTab({super.key, required this.siteId});

  @override
  State<_SiteSearchTab> createState() => _SiteSearchTabState();
}

class _SiteSearchTabState extends State<_SiteSearchTab>
    with AutomaticKeepAliveClientMixin {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  final List<SiteMediaItem> _items = [];
  Map<String, String> _filters = const {};
  String _submittedQuery = '';
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasNext = false;
  int _page = 1;
  String? _nextCursor;
  Object? _error;
  Worker? _tagWorker;
  int _handledTagNonce = -1;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _tagWorker = ever<({AppSiteId siteId, String query, int nonce})?>(
      MultiSiteService.to.pendingTagSearch,
      _consumeTagSearch,
    );
    // 若在当前页签刚挂载前已触发标签跳转，立即消费一次
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _consumeTagSearch(MultiSiteService.to.pendingTagSearch.value);
      }
    });
  }

  void _consumeTagSearch(
    ({AppSiteId siteId, String query, int nonce})? req,
  ) {
    if (req == null ||
        req.siteId != widget.siteId ||
        req.nonce == _handledTagNonce) {
      return;
    }
    _handledTagNonce = req.nonce;
    _input.text = req.query;
    _runSearch(refresh: true);
  }

  @override
  void dispose() {
    _tagWorker?.dispose();
    _input.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || _loadingMore || !_hasNext || _submittedQuery.isEmpty) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      _runSearch(refresh: false);
    }
  }

  Future<List<SiteMediaItem>> _runSearch({required bool refresh}) async {
    final q = _input.text.trim();
    if (q.isEmpty) return const [];
    if (refresh) {
      FocusScope.of(context).unfocus();
      setState(() {
        _submittedQuery = q;
        _loading = true;
        _error = null;
        _page = 1;
        _nextCursor = null;
        _hasNext = true;
      });
    } else {
      if (_loadingMore || !_hasNext) return const [];
      setState(() => _loadingMore = true);
    }

    final reqPage = refresh ? 1 : _page + 1;
    final reqCursor = refresh ? null : _nextCursor;

    try {
      final adapter = MultiSiteService.to.adapterFor(widget.siteId);
      final feed = await adapter.search(
        query: _submittedQuery,
        page: reqPage,
        cursor: reqCursor,
        filters: _filters,
      );
      if (!mounted) return const [];
      final added = <SiteMediaItem>[];
      setState(() {
        if (refresh) {
          _items
            ..clear()
            ..addAll(feed.items);
          added.addAll(feed.items);
        } else {
          final seen = _items.map((e) => e.mediaId).toSet();
          for (final it in feed.items) {
            if (seen.add(it.mediaId)) {
              _items.add(it);
              added.add(it);
            }
          }
        }
        _page = feed.page;
        _nextCursor = feed.nextCursor;
        _hasNext = feed.hasNext && feed.items.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
      return added;
    } catch (e) {
      if (!mounted) return const [];
      setState(() {
        _error = e;
        _loading = false;
        _loadingMore = false;
      });
      return const [];
    }
  }

  Future<void> _openFilterSheet() async {
    final result = await _showSiteFilterSheet(
      context: context,
      def: widget.siteId.def,
      currentFilters: _filters,
    );
    if (result == null || !mounted) return;
    setState(() => _filters = result);
    if (_input.text.trim().isNotEmpty) {
      _runSearch(refresh: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final def = widget.siteId.def;
    final activeFilterCount = _filters.length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _runSearch(refresh: true),
                  decoration: InputDecoration(
                    hintText: '在 ${def.name} 中搜索...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.arrow_forward_rounded),
                      onPressed: () => _runSearch(refresh: true),
                    ),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                  ),
                ),
              ),
              if (def.hasFilters) ...[
                const SizedBox(width: 8),
                Badge(
                  isLabelVisible: activeFilterCount > 0,
                  label: Text('$activeFilterCount'),
                  child: IconButton.filledTonal(
                    tooltip: '搜索筛选',
                    onPressed: _openFilterSheet,
                    icon: const Icon(Icons.tune_rounded, size: 20),
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _loading && _items.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _items.isEmpty
              ? _SiteErrorState(
                  siteId: widget.siteId,
                  error: _error!,
                  onRetry: () => _runSearch(refresh: true),
                )
              : _submittedQuery.isEmpty
              ? Center(
                  child: Text(
                    '输入关键词搜索 ${def.name}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : _items.isEmpty
              ? const Center(child: Text('未找到匹配内容'))
              : _MediaCardGrid(
                  siteId: widget.siteId,
                  scrollController: _scrollController,
                  items: _items,
                  showRankBadges: false,
                  loadingMore: _loadingMore,
                  onLoadMoreForViewer: widget.siteId.isSingleImageSite
                      ? () => _runSearch(refresh: false)
                      : null,
                ),
        ),
      ],
    );
  }
}

/// 统一简洁卡片网格：
/// - 单图站点（yande.re / Gelbooru）：手机 3×3 九宫格满屏纯图预览，点进直接全屏大图上下滑切换
/// - 漫画 / 写真站点：手机 3 列紧凑 3×3 网格（每屏展示约 9 部作品），平板自适应扩展列数
/// - 视频站点：保持 16:9 清晰双列布局（平板自适应多列）
/// - 全量图片限定 `memCacheWidth` + `RepaintBoundary`，大幅降低内存占用与滑动掉帧
class _MediaCardGrid extends StatelessWidget {
  final AppSiteId siteId;
  final ScrollController scrollController;
  final List<SiteMediaItem> items;
  final bool showRankBadges;
  final bool loadingMore;
  final Future<List<SiteMediaItem>> Function()? onLoadMoreForViewer;

  const _MediaCardGrid({
    required this.siteId,
    required this.scrollController,
    required this.items,
    required this.showRankBadges,
    required this.loadingMore,
    this.onLoadMoreForViewer,
  });

  @override
  Widget build(BuildContext context) {
    final isVideo = siteId.isVideoSite;
    final isSingleImage = siteId.isSingleImageSite;
    return LayoutBuilder(
      builder: (context, constraints) {
        return Obx(() {
          final isTablet = TabletLayoutUtils.isTabletLayout(
            constraints.maxWidth,
          );
          final baseCols = TabletLayoutUtils.gridColumnCount(
            constraints.maxWidth,
          );
          final int cols = isVideo
              ? baseCols
              : (isTablet ? math.max(4, baseCols + 1) : 3);

          final double spacing = isSingleImage ? 5.0 : (isVideo ? 10.0 : 7.0);
          final double hPad = isSingleImage ? 6.0 : (isVideo ? 12.0 : 8.0);

          // 手机端单图/漫画/写真精确按 3×3 九宫格自适应单屏展示约 9 张作品
          double aspectRatio;
          if (isVideo) {
            aspectRatio = 0.90;
          } else if (isSingleImage) {
            if (!isTablet && constraints.maxHeight > 200) {
              final tileW = (constraints.maxWidth - hPad * 2 - spacing * 2) / 3;
              final tileH = (constraints.maxHeight - 16 - spacing * 2) / 3;
              aspectRatio = (tileW / tileH).clamp(0.56, 0.84);
            } else {
              aspectRatio = 0.72;
            }
          } else {
            if (!isTablet && constraints.maxHeight > 200) {
              final tileW = (constraints.maxWidth - hPad * 2 - spacing * 2) / 3;
              final tileH = (constraints.maxHeight - 16 - spacing * 2) / 3;
              aspectRatio = (tileW / tileH).clamp(0.52, 0.68);
            } else {
              aspectRatio = 0.62;
            }
          }

          return CustomScrollView(
            controller: scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 24),
                sliver: SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (context, idx) {
                      final item = items[idx];
                      if (isSingleImage) {
                        return RepaintBoundary(
                          child: _SingleImageGridTile(
                            item: item,
                            rankNumber: showRankBadges ? idx + 1 : null,
                            onTap: () =>
                                NaviService.navigateToSingleImageViewerPage(
                                  items: items,
                                  initialIndex: idx,
                                  showRank: showRankBadges,
                                  onLoadMore: onLoadMoreForViewer,
                                ),
                          ),
                        );
                      }
                      return RepaintBoundary(
                        child: _SiteMediaCard(
                          item: item,
                          rankNumber: showRankBadges ? idx + 1 : null,
                          isVideo: isVideo,
                          compact: !isVideo && cols >= 3,
                        ),
                      );
                    },
                    childCount: items.length,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: spacing,
                    crossAxisSpacing: spacing,
                    childAspectRatio: aspectRatio,
                  ),
                ),
              ),
              if (loadingMore)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                ),
            ],
          );
        });
      },
    );
  }
}

/// 单图美图站点 3×3 九宫格满屏纯图卡片
class _SingleImageGridTile extends StatelessWidget {
  final SiteMediaItem item;
  final int? rankNumber;
  final VoidCallback onTap;

  const _SingleImageGridTile({
    required this.item,
    required this.rankNumber,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;
    final src = SharedMediaSource.fromSiteId(item.siteId);

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (item.coverUrl.isNotEmpty)
                CachedNetworkImage(
                  cacheManager: SiteImageCacheManager.instance,
                  imageUrl: item.coverUrl,
                  httpHeaders:
                      item.coverHeaders.isEmpty ? null : item.coverHeaders,
                  memCacheWidth: 360,
                  fadeInDuration: const Duration(milliseconds: 110),
                  fit: BoxFit.cover,
                  errorWidget: (_, _, _) => Center(
                    child: Icon(
                      Icons.image_outlined,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                Center(
                  child: Icon(
                    Icons.image_outlined,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              if (rankNumber != null)
                Positioned(
                  top: 4,
                  left: 4,
                  child: _RankBadge(rank: rankNumber!),
                ),
              if (item.viewsText?.isNotEmpty ?? false)
                Positioned(
                  left: 4,
                  bottom: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      item.viewsText!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              if (shared != null)
                Positioned(
                  right: 3,
                  bottom: 3,
                  child: Obx(() {
                    final fav = shared.isFavorited(src, item.mediaId);
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        final next = shared.toggleFavorite(
                          SharedMediaItem.fromSiteItem(item),
                        );
                        showAppToast(
                          next ? '已加入共同收藏' : '已移出共同收藏',
                          type: AppToastType.success,
                        );
                      },
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          fav ? Icons.star_rounded : Icons.star_outline_rounded,
                          size: 14,
                          color: fav ? Colors.amber : Colors.white,
                        ),
                      ),
                    );
                  }),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SiteMediaCard extends StatelessWidget {
  final SiteMediaItem item;
  final int? rankNumber;
  final bool isVideo;
  final bool compact;

  const _SiteMediaCard({
    required this.item,
    required this.rankNumber,
    required this.isVideo,
    this.compact = false,
  });

  void _open() {
    if (item.siteId.isVideoSite) {
      NaviService.navigateToSiteVideoDetailPage(item);
    } else {
      NaviService.navigateToSiteGalleryDetailPage(item);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;
    final src = SharedMediaSource.fromSiteId(item.siteId);

    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(compact ? 9 : 12),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: InkWell(
        onTapDown: isVideo
            ? (_) => MultiSiteVideoPrefetcher.instance.onCardTapDown(item)
            : null,
        onTap: _open,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: isVideo ? 16 / 10 : (compact ? 0.76 : 0.78),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (item.coverUrl.isNotEmpty)
                    CachedNetworkImage(
                      cacheManager: SiteImageCacheManager.instance,
                      imageUrl: item.coverUrl,
                      httpHeaders:
                          item.coverHeaders.isEmpty ? null : item.coverHeaders,
                      memCacheWidth: isVideo ? 480 : 360,
                      fadeInDuration: const Duration(milliseconds: 120),
                      fit: BoxFit.cover,
                      errorWidget: (_, _, _) => Center(
                        child: Icon(
                          item.siteId.category.icon,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else
                    Center(
                      child: Icon(
                        item.siteId.category.icon,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  if (rankNumber != null)
                    Positioned(
                      top: compact ? 4 : 6,
                      left: compact ? 4 : 6,
                      child: _RankBadge(rank: rankNumber!),
                    ),
                  if (item.badgeText?.isNotEmpty ?? false)
                    Positioned(
                      right: compact ? 4 : 6,
                      bottom: compact ? 4 : 6,
                      child: Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 4 : 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          item.badgeText!,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 9 : 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 6 : 8,
                  compact ? 4 : 6,
                  compact ? 6 : 8,
                  compact ? 4 : 6,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: compact ? 2 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: compact ? 11 : null,
                        fontWeight: FontWeight.w600,
                        height: compact ? 1.2 : 1.25,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.viewsText ??
                                item.authorName ??
                                item.categoryLabel ??
                                item.siteId.def.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: compact ? 9.5 : null,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (shared != null)
                          Obx(() {
                            final fav = shared.isFavorited(src, item.mediaId);
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                final next = shared.toggleFavorite(
                                  SharedMediaItem.fromSiteItem(item),
                                );
                                showAppToast(
                                  next ? '已加入共同收藏' : '已移出共同收藏',
                                  type: AppToastType.success,
                                );
                              },
                              child: Padding(
                                padding: const EdgeInsets.only(left: 3),
                                child: Icon(
                                  fav
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  size: compact ? 15 : 17,
                                  color: fav
                                      ? Colors.amber.shade700
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            );
                          }),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RankBadge extends StatelessWidget {
  final int rank;

  const _RankBadge({required this.rank});

  @override
  Widget build(BuildContext context) {
    final bg = switch (rank) {
      1 => const Color(0xFFFFB300),
      2 => const Color(0xFF90A4AE),
      3 => const Color(0xFFCD7F32),
      _ => Colors.black.withValues(alpha: 0.70),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        '#$rank',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _SiteErrorState extends StatelessWidget {
  final AppSiteId siteId;
  final Object error;
  final VoidCallback onRetry;

  const _SiteErrorState({
    required this.siteId,
    required this.error,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accessErr = error is SiteAccessException
        ? error as SiteAccessException
        : null;
    final msg = accessErr?.message ?? error.toString().replaceFirst('Exception: ', '');

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              accessErr?.requiresAuth == true
                  ? Icons.lock_outline_rounded
                  : Icons.cloud_off_rounded,
              size: 46,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              msg,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重试'),
                ),
                if (accessErr != null || siteId.def.supportsLogin)
                  FilledButton.icon(
                    onPressed: () async {
                      final ok = await NaviService.navigateToSiteAuthPage(
                        siteId,
                        initialUrl: accessErr?.targetUrl,
                      );
                      if (ok == true) onRetry();
                    },
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: Text(
                      accessErr?.requiresAuth == true ? '去登录 / 配 Cookie' : '前往验证',
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
