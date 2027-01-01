import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/hanime/ui/widgets/hanime_video_card_widget.dart';
import 'package:i_iwara/app/routes/app_router.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/download_service.dart';
import 'package:i_iwara/app/services/overlay_tracker.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/pages/video_detail/controllers/my_video_state_controller.dart';
import 'package:i_iwara/app/ui/pages/video_detail/widgets/player/my_video_screen.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/ui/widgets/media_query_insets_fix.dart';
import 'package:i_iwara/app/ui/widgets/system_bars.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:material_ui/material_ui.dart';
import 'package:screen_brightness/screen_brightness.dart';

/// Hanime1 视频播放与详情页：
/// - 统一使用 Iwara 同款 MyVideoScreen / MyVideoStateController 播放器
///   （完整手势亮度/音量/快进、长按倍速、双击快进波纹、多清晰度无缝切换、全屏、画中画、Anime4K、锁屏）
/// - 保留 Hanime1 原生自带喜欢/点赞、稍后再看、片单管理、作者订阅、评论回复
/// - 集成跨区「共享喜欢 / 共享收藏」与「共同下载」
class HanimeVideoDetailPage extends StatefulWidget {
  final String videoCode;

  const HanimeVideoDetailPage({super.key, required this.videoCode});

  @override
  State<HanimeVideoDetailPage> createState() => _HanimeVideoDetailPageState();
}

class _HanimeVideoDetailPageState extends State<HanimeVideoDetailPage>
    with TickerProviderStateMixin, RouteAware {
  static const String _tag = 'HanimeVideoDetailPage';

  final HanimeNetworkService _api = HanimeNetworkService.to;
  final SharedLibraryService _shared = SharedLibraryService.to;
  final AppService _appService = Get.find<AppService>();
  final String _playerTag = 'hanime_player_${UniqueKey()}';

  late final TabController _tabController;
  late final MyVideoStateController _playerController;

  HanimeVideoDetail? _detail;
  bool _loading = true;
  String? _error;

  // 评论状态
  final List<HanimeCommentItem> _comments = [];
  bool _commentsLoading = false;
  bool _commentsLoaded = false;
  bool _hasMoreComments = false;
  int? _nextCommentOffset;
  String? _commentCsrf;
  String? _commentUserId;
  final TextEditingController _commentInputController = TextEditingController();
  bool _postingComment = false;

  Timer? _progressSaveTimer;
  bool _busyAction = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (_tabController.index == 1 && !_commentsLoaded && !_commentsLoading) {
        _loadComments();
      }
    });

    _playerController = Get.put(
      MyVideoStateController.forExternalStream(
        initialTitle: 'Hanime1 #${widget.videoCode}',
        initialAuthorName: 'Hanime1',
        forceAutoPlay: true,
        onExternalRetry: () => _loadVideoDetail(forceRefresh: true),
      ),
      tag: _playerTag,
    );

    _loadVideoDetail();

    _progressSaveTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      _persistWatchProgress();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) {
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() {
    if (OverlayTracker.instance.hasOverlay) return;
    _playerController.onCoveredByAnotherPage();
  }

  @override
  void didPopNext() {
    if (GetPlatform.isAndroid || GetPlatform.isIOS) {
      ScreenBrightness().resetApplicationScreenBrightness();
    }
    _playerController.resumeFromCoveredRoute();
    if (_playerController.isFullscreen.value) {
      _appService.hideSystemUI();
    }
  }

  @override
  void dispose() {
    _progressSaveTimer?.cancel();
    _persistWatchProgress();
    routeObserver.unsubscribe(this);
    _commentInputController.dispose();
    _tabController.dispose();
    try {
      if (_playerController.isDesktopAppFullScreen.value) {
        _appService.showSystemUI();
      }
      Get.delete<MyVideoStateController>(tag: _playerTag);
    } catch (e) {
      LogUtils.e('销毁 Hanime 统一播放器失败', tag: _tag, error: e);
    }
    super.dispose();
  }

  void _persistWatchProgress() {
    final detail = _detail;
    if (detail == null) return;
    final posMs = _playerController.currentPosition.inMilliseconds;
    final durMs = _playerController.totalDuration.value.inMilliseconds;
    if (posMs <= 0) return;
    _shared.recordHanimeWatchProgress(
      videoCode: detail.videoCode,
      title: detail.title,
      coverUrl: detail.coverUrl,
      artist: detail.artist?.name,
      positionMs: posMs,
      durationMs: durMs,
    );
  }

  List<VideoResolution> _buildResolutions(List<HanimeVideoSource> sources) {
    final usedLabels = <String>{};
    final resolutions = <VideoResolution>[];
    for (int i = 0; i < sources.length; i++) {
      final src = sources[i];
      var label = src.resolution.trim();
      if (label.isEmpty) {
        label = '线路${i + 1}';
      }
      if (!usedLabels.add(label)) {
        label = '$label (${i + 1})';
        usedLabels.add(label);
      }
      resolutions.add(VideoResolution(label: label, url: src.url));
    }
    return resolutions;
  }

  Future<void> _loadVideoDetail({bool forceRefresh = false}) async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final detail = await _api.fetchVideoDetail(
        widget.videoCode,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });

      final resolutions = _buildResolutions(detail.sources);
      final Map<String, String>? headers = detail.sources.isNotEmpty
          ? await _api.buildMediaHeaders(detail.sources.first.url)
          : null;
      if (!mounted) return;

      final resumeMs = _shared.getHanimeResumePositionMs(detail.videoCode);
      // 存在 4K 时保留在画质菜单供随时切换，默认优先选 1080P 以兼顾移动网/VPN 秒开流畅度
      final initialTag = resolutions.any((r) => r.label == '1080P')
          ? '1080P'
          : (resolutions.isNotEmpty ? resolutions.first.label : null);
      await _playerController.loadExternalStreamSources(
        title: detail.title,
        authorName: detail.artist?.name ?? 'Hanime1',
        resolutions: resolutions,
        initialResolutionTag: initialTag,
        httpHeaders: headers,
        startPosition:
            resumeMs > 3000 ? Duration(milliseconds: resumeMs) : Duration.zero,
        playOnOpen: true,
      );
    } catch (e) {
      if (!mounted) return;
      final errMsg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _loading = false;
        _error = errMsg;
      });
      _playerController.setExternalStreamError(errMsg);
    }
  }

  SharedMediaItem _toSharedItem(HanimeVideoDetail d) {
    var cover = d.coverUrl.trim();
    if (cover.isEmpty) {
      for (final h in _shared.hanimeHistory) {
        if (h.videoCode == d.videoCode && (h.coverUrl?.isNotEmpty ?? false)) {
          cover = h.coverUrl!;
          break;
        }
      }
    }
    if (cover.isEmpty) {
      for (final s in d.seriesVideos) {
        if (s.videoCode == d.videoCode && s.coverUrl.isNotEmpty) {
          cover = s.coverUrl;
          break;
        }
      }
    }
    return SharedMediaItem(
      source: SharedMediaSource.hanime,
      mediaId: d.videoCode,
      title: d.title,
      coverUrl: cover,
      authorName: d.artist?.name ?? 'Hanime1',
      extra: {
        if (d.views != null) 'views': d.views,
        if (d.uploadTime != null) 'uploadTime': d.uploadTime,
      },
    );
  }

  Future<void> _handleNativeLike({bool positive = true}) async {
    final detail = _detail;
    if (detail == null || _busyAction) return;
    if (!_api.isLoggedIn) {
      showAppToast('Hanime1 原生点赞需要先登录 Hanime1 账号（共享点赞可免登录使用）',
          type: AppToastType.warning);
      return;
    }
    setState(() => _busyAction = true);
    try {
      final updated = await _api.toggleNativeLike(detail, isPositive: positive);
      if (mounted) {
        setState(() => _detail = updated);
        showAppToast(
          updated.isLiked ? '已加入 Hanime1 原生喜欢' : '已取消 Hanime1 原生喜欢',
          type: AppToastType.success,
        );
      }
    } catch (e) {
      showAppToast(e.toString().replaceFirst('Exception: ', ''),
          type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _handleNativeWatchLater() async {
    final detail = _detail;
    if (detail == null || _busyAction) return;
    if (!_api.isLoggedIn) {
      showAppToast('请先登录 Hanime1 账号', type: AppToastType.warning);
      return;
    }
    setState(() => _busyAction = true);
    try {
      final next = !detail.isWatchLater;
      await _api.toggleSaveToPlaylist(
        videoCode: detail.videoCode,
        listCode: 'save',
        isChecked: next,
        tokenOverride: detail.csrfToken,
      );
      if (mounted) {
        setState(() => _detail = detail.copyWith(isWatchLater: next));
        showAppToast(
          next ? '已加入 Hanime1 稍后再看' : '已移出 Hanime1 稍后再看',
          type: AppToastType.success,
        );
      }
    } catch (e) {
      showAppToast(e.toString().replaceFirst('Exception: ', ''),
          type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _handleNativePlaylistsSheet() async {
    final detail = _detail;
    if (detail == null) return;
    if (!_api.isLoggedIn) {
      showAppToast('请先登录 Hanime1 账号管理原生片单', type: AppToastType.warning);
      return;
    }
    var playlists = List<HanimeVideoPlaylistRef>.from(detail.myPlaylists);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Hanime1 自带片单',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            final created = await _showCreatePlaylistDialog();
                            if (created == true && mounted) {
                              Navigator.pop(ctx);
                              _loadVideoDetail();
                            }
                          },
                          icon: const Icon(Icons.add),
                          label: const Text('新建片单'),
                        ),
                      ],
                    ),
                    const Divider(),
                    if (playlists.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Text('暂无自定义片单，点击右上角新建'),
                      )
                    else
                      ...playlists.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final pl = entry.value;
                        return CheckboxListTile(
                          title: Text(pl.title),
                          value: pl.isSelected,
                          onChanged: (checked) async {
                            if (checked == null) return;
                            try {
                              await _api.toggleSaveToPlaylist(
                                videoCode: detail.videoCode,
                                listCode: pl.code,
                                isChecked: checked,
                                tokenOverride: detail.csrfToken,
                              );
                              setModalState(() {
                                playlists[idx] = pl.copyWith(isSelected: checked);
                              });
                              if (mounted) {
                                setState(() {
                                  _detail = _detail?.copyWith(
                                    myPlaylists: List.from(playlists),
                                  );
                                });
                              }
                            } catch (e) {
                              showAppToast('更新片单失败: $e',
                                  type: AppToastType.error);
                            }
                          },
                        );
                      }),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<bool?> _showCreatePlaylistDialog() async {
    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建 Hanime1 片单'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: '片单名称'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: descCtrl,
              decoration: const InputDecoration(labelText: '简介（可选）'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (ok == true && titleCtrl.text.trim().isNotEmpty) {
      try {
        await _api.createPlaylist(
          title: titleCtrl.text.trim(),
          description: descCtrl.text.trim(),
          videoCode: _detail?.videoCode ?? '',
        );
        showAppToast('已创建片单并加入当前视频', type: AppToastType.success);
        return true;
      } catch (e) {
        showAppToast('创建失败: $e', type: AppToastType.error);
      }
    }
    return false;
  }

  Future<void> _handleSubscribeArtist() async {
    final detail = _detail;
    final artist = detail?.artist;
    if (detail == null || artist == null || _busyAction) return;
    if (!_api.isLoggedIn) {
      showAppToast('请先登录 Hanime1 账号', type: AppToastType.warning);
      return;
    }
    setState(() => _busyAction = true);
    try {
      final updatedArtist = await _api.toggleSubscribe(
        artist,
        tokenOverride: detail.csrfToken,
      );
      if (mounted) {
        setState(() => _detail = detail.copyWith(artist: updatedArtist));
        showAppToast(
          updatedArtist.isSubscribed ? '已订阅 ${artist.name}' : '已取消订阅',
          type: AppToastType.success,
        );
      }
    } catch (e) {
      showAppToast(e.toString().replaceFirst('Exception: ', ''),
          type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _handleDownload() async {
    final detail = _detail;
    if (detail == null || detail.sources.isEmpty) {
      showAppToast('当前视频暂无可下载源', type: AppToastType.warning);
      return;
    }

    final selected = await showModalBottomSheet<HanimeVideoSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                '选择下载清晰度（加入共同下载中心）',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            for (final src in detail.sources)
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: Text(src.resolution),
                subtitle: Text(src.isHls ? 'HLS 流' : src.mimeType),
                onTap: () => Navigator.pop(ctx, src),
              ),
          ],
        ),
      ),
    );

    if (selected == null) return;
    if (selected.isHls) {
      showAppToast('暂不支持直接下载 m3u8 流，请选择 MP4 清晰度',
          type: AppToastType.warning);
      return;
    }
    try {
      await DownloadService.to.addHanimeVideoDownload(
        detail: detail,
        source: selected,
      );
      showAppToast(
        '已加入共同下载：${detail.title} (${selected.resolution})',
        type: AppToastType.success,
      );
    } catch (e) {
      showAppToast(
        '加入下载失败: ${e.toString().replaceFirst('Exception: ', '')}',
        type: AppToastType.error,
      );
    }
  }

  // -------------------- 评论 --------------------

  Future<void> _loadComments({bool loadMore = false}) async {
    if (_commentsLoading) return;
    setState(() => _commentsLoading = true);
    try {
      final res = await _api.fetchComments(
        widget.videoCode,
        offset: loadMore ? _nextCommentOffset : null,
      );
      if (!mounted) return;
      setState(() {
        if (!loadMore) _comments.clear();
        _comments.addAll(res.comments);
        _hasMoreComments = res.hasMore;
        _nextCommentOffset = res.nextOffset;
        _commentCsrf = res.csrfToken ?? _commentCsrf;
        _commentUserId = res.currentUserId ?? _commentUserId;
        _commentsLoaded = true;
        _commentsLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _commentsLoading = false);
      showAppToast('加载评论失败: $e', type: AppToastType.error);
    }
  }

  Future<void> _loadRepliesFor(int index) async {
    final comment = _comments[index];
    try {
      final replies = await _api.fetchReplies(comment.id);
      if (!mounted) return;
      setState(() {
        _comments[index] = comment.copyWith(
          replies: replies,
          hasMoreReplies: false,
        );
      });
    } catch (e) {
      showAppToast('加载回复失败: $e', type: AppToastType.error);
    }
  }

  Future<void> _submitComment() async {
    final text = _commentInputController.text.trim();
    if (text.isEmpty || _postingComment) return;
    if (!_api.isLoggedIn) {
      showAppToast('发表评论需要先登录 Hanime1 账号', type: AppToastType.warning);
      return;
    }
    setState(() => _postingComment = true);
    try {
      final posted = await _api.postComment(
        videoCode: widget.videoCode,
        text: text,
        tokenOverride: _commentCsrf ?? _detail?.csrfToken,
        userIdOverride: _commentUserId ?? _detail?.currentUserId,
      );
      _commentInputController.clear();
      if (mounted) {
        if (posted != null) {
          setState(() => _comments.insert(0, posted));
        } else {
          await _loadComments();
        }
        showAppToast('评论已发布', type: AppToastType.success);
      }
    } catch (e) {
      showAppToast('发布失败: $e', type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _postingComment = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final paddingTop = MediaQuery.paddingOf(context).top;
    final screenSize = MediaQuery.sizeOf(context);

    return Obx(() {
      final fullscreenActive = _playerController.isFullscreen.value;
      final overlayActive = OverlayTracker.instance.hasOverlay;
      final isPiP = _playerController.isPiPMode.value;
      final isDesktopAppFs = _playerController.isDesktopAppFullScreen.value;
      final useSplitLayout = TabletLayoutUtils.shouldUseSplitDetailLayout(
        screenSize,
      );
      final isPortraitTablet = TabletLayoutUtils.isPortraitTablet(screenSize);

      Widget buildPlayerBox({required bool expand}) {
        final playerChild = fullscreenActive
            ? const SizedBox.shrink()
            : MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: MyVideoScreen(
                  isFullScreen: false,
                  enableBottomSafeArea: expand,
                  myVideoStateController: _playerController,
                ),
              );

        if (expand) {
          // 宽屏分栏时状态栏整条让给主题底色，避免浅色主题左黑右白导致状态栏图标看不清
          return Column(
            children: [
              SizedBox(height: paddingTop),
              Expanded(
                child: SystemBarsRegion(
                  background: Colors.black,
                  child: ColoredBox(
                    color: Colors.black,
                    child: SizedBox.expand(child: playerChild),
                  ),
                ),
              ),
            ],
          );
        }

        final playerWidget = isPortraitTablet
            ? SizedBox(
                width: double.infinity,
                height: math.min(
                  screenSize.width * 9 / 16,
                  screenSize.height * 0.45,
                ),
                child: playerChild,
              )
            : AspectRatio(aspectRatio: 16 / 9, child: playerChild);

        return SystemBarsRegion(
          background: Colors.black,
          child: ColoredBox(
            color: Colors.black,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(height: paddingTop),
                playerWidget,
              ],
            ),
          ),
        );
      }

      Widget buildDetailBody() {
        if (detail != null) {
          return Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TabBar(
                      controller: _tabController,
                      tabs: [
                        const Tab(text: '简介 / 剧集'),
                        Tab(
                          text: detail.commentsCount != null
                              ? '评论 (${detail.commentsCount})'
                              : '评论',
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '共同下载列表',
                    icon: const Icon(Icons.download_outlined),
                    onPressed: () =>
                        NaviService.navigateToDownloadTaskListPage(),
                  ),
                ],
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _buildInfoTab(context, detail),
                    _buildCommentsTab(context),
                  ],
                ),
              ),
            ],
          );
        }
        if (_loading) {
          return const Center(child: CircularProgressIndicator());
        }
        if (_error != null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    children: [
                      FilledButton(
                        onPressed: _loadVideoDetail,
                        child: const Text('重试'),
                      ),
                      OutlinedButton(
                        onPressed: () async {
                          await NaviService.navigateToHanimeLoginPage();
                          _loadVideoDetail();
                        },
                        child: const Text('过盾 / 登录'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }
        return const SizedBox.shrink();
      }

      return PopScope(
        canPop: !fullscreenActive && !overlayActive,
        onPopInvokedWithResult: (didPop, result) {
          if (didPop) return;
          if (OverlayTracker.instance.hasOverlay) {
            AppService.tryPop(context: context);
            return;
          }
          if (_playerController.isFullscreen.value) {
            unawaited(_playerController.exitFullscreen());
            return;
          }
          AppService.tryPop(context: context);
        },
        child: Stack(
          children: [
            Scaffold(
              body: isPiP || isDesktopAppFs
                  ? MyVideoScreen(
                      isFullScreen: false,
                      myVideoStateController: _playerController,
                    )
                  : useSplitLayout
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 类 PiliPlus 平板横屏分栏：左播放器 ~62% + 右信息/剧集/评论 ~38%
                        Expanded(child: buildPlayerBox(expand: true)),
                        VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: Theme.of(
                            context,
                          ).colorScheme.outlineVariant.withValues(alpha: 0.35),
                        ),
                        SizedBox(
                          width: TabletLayoutUtils.detailSidePanelWidth(
                            screenSize.width,
                          ),
                          child: Column(
                            children: [
                              SizedBox(height: paddingTop),
                              Expanded(child: buildDetailBody()),
                            ],
                          ),
                        ),
                      ],
                    )
                  : Column(
                      children: [
                        // 顶部状态栏黑底 + 统一 Iwara 播放器（竖屏平板限高 ≤ 45% 屏高）
                        buildPlayerBox(expand: false),
                        Expanded(child: buildDetailBody()),
                      ],
                    ),
            ),
            if (fullscreenActive)
              Positioned.fill(
                child: SystemBarsRegion(
                  background: Colors.black,
                  child: RestoreRawMediaQueryInsets(
                    child: MyVideoScreen(
                      isFullScreen: true,
                      myVideoStateController: _playerController,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    });
  }

  Widget _buildInfoTab(BuildContext context, HanimeVideoDetail detail) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 48),
      children: [
        Text(
          detail.title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        if (detail.chineseTitle != null &&
            detail.chineseTitle != detail.title) ...[
          const SizedBox(height: 4),
          Text(
            detail.chineseTitle!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 6),
        Text(
          [
            if (detail.views != null) detail.views!,
            if (detail.uploadTime != null) detail.uploadTime!,
            '编号 #${detail.videoCode}',
          ].join(' · '),
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),

        // 1. 跨区共享收藏 / 点赞 & 共同下载（无需登录 Hanime1，两区通用！）
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.25),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: theme.colorScheme.primary.withValues(alpha: 0.25),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '跨区共享 & 共同下载',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Obx(() {
                final sharedFav = _shared.isFavorited(
                  SharedMediaSource.hanime,
                  detail.videoCode,
                );
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () {
                        final added = _shared.toggleFavorite(_toSharedItem(detail));
                        showAppToast(
                          added ? '已加入共同收藏' : '已移出共同收藏',
                          type: AppToastType.success,
                        );
                      },
                      style: sharedFav
                          ? FilledButton.styleFrom(
                              backgroundColor: Colors.amber.shade700,
                              foregroundColor: Colors.white,
                            )
                          : null,
                      icon: Icon(
                        sharedFav ? Icons.star_rounded : Icons.star_outline_rounded,
                        size: 18,
                      ),
                      label: Text(sharedFav ? '已共同收藏' : '共同收藏'),
                    ),
                    FilledButton.icon(
                      onPressed: _handleDownload,
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: const Text('共同下载'),
                    ),
                  ],
                );
              }),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // 2. Hanime1 站点自带收藏/点赞/片单/稍后再看
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Hanime1 自带账号操作',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busyAction ? null : () => _handleNativeLike(),
                    icon: Icon(
                      detail.isLiked
                          ? Icons.thumb_up_rounded
                          : Icons.thumb_up_outlined,
                      size: 18,
                      color: detail.isLiked ? theme.colorScheme.primary : null,
                    ),
                    label: Text('站点喜欢 (${detail.likesCount})'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busyAction ? null : _handleNativeWatchLater,
                    icon: Icon(
                      detail.isWatchLater
                          ? Icons.watch_later
                          : Icons.watch_later_outlined,
                      size: 18,
                    ),
                    label: Text(detail.isWatchLater ? '已加稍后再看' : '稍后再看'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _handleNativePlaylistsSheet,
                    icon: const Icon(Icons.playlist_add, size: 18),
                    label: const Text('站点片单'),
                  ),
                ],
              ),
            ],
          ),
        ),

        // 作者信息与订阅
        if (detail.artist != null) ...[
          const SizedBox(height: 12),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            tileColor: theme.colorScheme.surfaceContainerLow,
            leading: CircleAvatar(
              backgroundImage: (detail.artist!.avatarUrl?.isNotEmpty ?? false)
                  ? CachedNetworkImageProvider(detail.artist!.avatarUrl!)
                  : null,
              child: (detail.artist!.avatarUrl?.isEmpty ?? true)
                  ? const Icon(Icons.person_outline)
                  : null,
            ),
            title: Text(
              detail.artist!.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: detail.artist!.genre != null
                ? Text(detail.artist!.genre!)
                : null,
            trailing: detail.artist!.artistId != null
                ? FilledButton.tonal(
                    onPressed: _busyAction ? null : _handleSubscribeArtist,
                    child: Text(detail.artist!.isSubscribed ? '已订阅' : '订阅'),
                  )
                : null,
            onTap: () => NaviService.navigateToHanimeSearchPage(
              initialParams: HanimeSearchParams(query: detail.artist!.name),
            ),
          ),
        ],

        // 简介
        if (detail.introduction?.isNotEmpty ?? false) ...[
          const SizedBox(height: 12),
          Text(
            detail.introduction!,
            style: theme.textTheme.bodyMedium,
          ),
        ],

        // 标签
        if (detail.tags.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in detail.tags)
                ActionChip(
                  label: Text('#$tag', style: const TextStyle(fontSize: 12)),
                  onPressed: () => NaviService.navigateToHanimeSearchPage(
                    initialParams: HanimeSearchParams(tags: {tag}),
                  ),
                ),
            ],
          ),
        ],

        // 同系列剧集
        if (detail.seriesVideos.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            detail.seriesName?.isNotEmpty == true
                ? '同系列：${detail.seriesName}'
                : '同系列剧集',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 184,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: detail.seriesVideos.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, idx) {
                final v = detail.seriesVideos[idx];
                return SizedBox(
                  width: 196,
                  child: HanimeVideoCardWidget(
                    video: v,
                    onTap: v.videoCode == detail.videoCode
                        ? null
                        : () => NaviService.navigateToHanimeDetailPage(
                              v.videoCode,
                            ),
                  ),
                );
              },
            ),
          ),
        ],

        // 相关推荐
        if (detail.relatedVideos.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            '相关推荐',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = (constraints.maxWidth / 190).floor().clamp(2, 4);
              return GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: detail.relatedVideos.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 0.92,
                ),
                itemBuilder: (_, idx) {
                  return HanimeVideoCardWidget(
                    video: detail.relatedVideos[idx],
                  );
                },
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _buildCommentsTab(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _commentInputController,
                  decoration: InputDecoration(
                    hintText: _api.isLoggedIn
                        ? '发表 Hanime1 评论...'
                        : '登录 Hanime1 账号后可发表评论',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _postingComment ? null : _submitComment,
                icon: _postingComment
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send_rounded, size: 18),
              ),
            ],
          ),
        ),
        Expanded(
          child: _commentsLoading && _comments.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _comments.isEmpty
                  ? Center(
                      child: TextButton.icon(
                        onPressed: _loadComments,
                        icon: const Icon(Icons.refresh),
                        label: const Text('暂无评论，点击刷新'),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
                      itemCount: _comments.length + (_hasMoreComments ? 1 : 0),
                      separatorBuilder: (_, __) => const Divider(height: 16),
                      itemBuilder: (_, idx) {
                        if (idx >= _comments.length) {
                          return Center(
                            child: TextButton(
                              onPressed: () => _loadComments(loadMore: true),
                              child: const Text('加载更多评论'),
                            ),
                          );
                        }
                        final c = _comments[idx];
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                CircleAvatar(
                                  radius: 16,
                                  backgroundImage: (c.avatarUrl?.isNotEmpty ?? false)
                                      ? CachedNetworkImageProvider(c.avatarUrl!)
                                      : null,
                                  child: (c.avatarUrl?.isEmpty ?? true)
                                      ? const Icon(Icons.person, size: 16)
                                      : null,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              c.username,
                                              style: theme.textTheme.labelMedium
                                                  ?.copyWith(
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            c.date,
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                              color: theme
                                                  .colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(c.content),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.thumb_up_outlined,
                                            size: 13,
                                            color: theme
                                                .colorScheme.onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            '${c.thumbUp}',
                                            style: theme.textTheme.labelSmall,
                                          ),
                                          if (c.hasMoreReplies) ...[
                                            const SizedBox(width: 12),
                                            InkWell(
                                              onTap: () => _loadRepliesFor(idx),
                                              child: Text(
                                                '展开回复${c.replyCount > 0 ? " (${c.replyCount})" : ""}',
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                  color:
                                                      theme.colorScheme.primary,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            if (c.replies.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(
                                  left: 42,
                                  top: 8,
                                ),
                                child: Column(
                                  children: [
                                    for (final r in c.replies)
                                      Padding(
                                        padding: const EdgeInsets.only(bottom: 6),
                                        child: Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.all(8),
                                          decoration: BoxDecoration(
                                            color: theme
                                                .colorScheme.surfaceContainerLow,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${r.username} · ${r.date}',
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                r.content,
                                                style:
                                                    theme.textTheme.bodySmall,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
