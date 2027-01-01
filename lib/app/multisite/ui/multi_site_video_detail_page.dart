import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/multisite_hls_proxy.dart';
import 'package:i_iwara/app/multisite/services/multisite_video_prefetcher.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';
import 'package:i_iwara/app/routes/app_router.dart';
import 'package:i_iwara/app/services/app_service.dart';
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

/// 全部新增视频站点的统一详情与播放页：
/// - 100% 复用用户自带的 MyVideoScreen / MyVideoStateController.forExternalStream
///   （完整手势、纯内部持久音量、倍速、清晰度切换、全屏、Anime4K、平板 62%/38% 分栏）
/// - 集成跨区「共同收藏 / 共同点赞」
class MultiSiteVideoDetailPage extends StatefulWidget {
  final SiteMediaItem initialItem;
  final List<SiteVideoStream>? preloadedStreams;

  const MultiSiteVideoDetailPage({
    super.key,
    required this.initialItem,
    this.preloadedStreams,
  });

  @override
  State<MultiSiteVideoDetailPage> createState() =>
      _MultiSiteVideoDetailPageState();
}

class _MultiSiteVideoDetailPageState extends State<MultiSiteVideoDetailPage>
    with RouteAware {
  static const String _tag = 'MultiSiteVideoDetailPage';

  final SharedLibraryService _shared = SharedLibraryService.to;
  final AppService _appService = Get.find<AppService>();
  final String _playerTag = 'multisite_player_${UniqueKey()}';

  late final MyVideoStateController _playerController;
  final List<String> _activeHlsProxyUrls = [];
  List<VideoResolution> _loadedResolutions = const [];
  final Set<String> _failedResolutionLabels = {};
  Worker? _errorFailoverWorker;

  SiteVideoDetail? _detail;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _playerController = Get.put(
      MyVideoStateController.forExternalStream(
        initialTitle: widget.initialItem.title,
        initialAuthorName:
            widget.initialItem.authorName ?? widget.initialItem.siteId.def.name,
        forceAutoPlay: true,
        enableFastStart: true,
        onExternalRetry: () async {
          if (widget.preloadedStreams != null && _detail != null) {
            await _openStreams(_detail!);
          } else {
            await _loadDetail(forceRefresh: true);
          }
        },
      ),
      tag: _playerTag,
    );

    // 主线路连接失败且尚未出画时自动无缝切换至下一条可用线路（覆盖 SupJav / Pornhub / xHamster / MissAV 等多线路站点）
    _errorFailoverWorker = ever<String?>(
      _playerController.videoErrorMessage,
      (err) {
        if (err == null || err.isEmpty || !mounted) return;
        _tryAutoFailoverLine();
      },
    );

    if (widget.preloadedStreams != null &&
        widget.preloadedStreams!.isNotEmpty) {
      _detail = SiteVideoDetail(
        item: widget.initialItem,
        streams: widget.preloadedStreams!,
      );
      _loading = false;
      _openStreams(_detail!);
    } else {
      _loadDetail();
    }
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

  void _releaseHlsProxies() {
    for (final u in _activeHlsProxyUrls) {
      MultiSiteHlsProxy.instance.releaseByLocalUrl(u);
    }
    _activeHlsProxyUrls.clear();
  }

  @override
  void dispose() {
    _errorFailoverWorker?.dispose();
    _releaseHlsProxies();
    routeObserver.unsubscribe(this);
    try {
      if (_playerController.isDesktopAppFullScreen.value) {
        _appService.showSystemUI();
      }
      Get.delete<MyVideoStateController>(tag: _playerTag);
    } catch (e) {
      LogUtils.e('销毁多站统一播放器失败', tag: _tag, error: e);
    }
    super.dispose();
  }

  Future<void> _loadDetail({bool forceRefresh = false}) async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final detail = await MultiSiteVideoPrefetcher.instance.getOrFetch(
        widget.initialItem,
        forceRefresh: forceRefresh,
        prewarmStream: true,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
      await _openStreams(detail);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _error = e;
        _loading = false;
      });
      _playerController.setExternalStreamError(msg);
    }
  }

  void _tryAutoFailoverLine() {
    if (_loadedResolutions.length <= 1) return;
    if (_playerController.currentPosition > const Duration(seconds: 2)) return;
    final currentTag = _playerController.currentResolutionTag.value;
    if (currentTag != null && currentTag.isNotEmpty) {
      _failedResolutionLabels.add(currentTag);
    }
    VideoResolution? nextCandidate;
    for (final r in _loadedResolutions) {
      if (!_failedResolutionLabels.contains(r.label)) {
        nextCandidate = r;
        break;
      }
    }
    if (nextCandidate == null) return;
    showAppToast(
      '当前线路较慢或失败，自动切换至 ${nextCandidate.label}',
      type: AppToastType.info,
    );
    unawaited(_playerController.switchResolution(nextCandidate.label));
  }

  Future<void> _openStreams(SiteVideoDetail detail) async {
    if (detail.streams.isEmpty) {
      _playerController.setExternalStreamError('未解析到可播放视频流，可尝试切换镜像或刷新重试');
      return;
    }
    _releaseHlsProxies();
    _failedResolutionLabels.clear();
    final usedLabels = <String>{};
    final resolutions = <VideoResolution>[];
    final fallbackHeaders = MultiSiteService.to.http.mediaHeadersFor(
      detail.item.siteId,
    );
    // 若包含嵌入式播放器页链接（如 CosplayTele 的 cossora.stream/embed/...），
    // 自动并发提取真实可播放的 .m3u8 / .mp4 直链后再送入统一播放器
    final rawStreams = detail.streams;
    final hasEmbeds = rawStreams.any((s) => SiteHttpClient.isVideoEmbedUrl(s.url));
    List<SiteVideoStream> effectiveStreams = rawStreams;
    if (hasEmbeds) {
      if (mounted) {
        setState(() => _loading = true);
      }
      final http = MultiSiteService.to.http;
      final resolvedList = await Future.wait(
        rawStreams.map((s) async {
          if (!SiteHttpClient.isVideoEmbedUrl(s.url)) return s;
          final hit = await http.resolveVideoEmbedUrl(
            embedUrl: s.url,
            siteId: detail.item.siteId,
            referer: s.headers['Referer'] ?? detail.item.url,
          );
          if (hit == null || hit.streamUrl.isEmpty) return null;
          return SiteVideoStream(
            label: s.label,
            url: hit.streamUrl,
            headers: hit.headers,
          );
        }),
      );
      if (!mounted) return;
      effectiveStreams = resolvedList.whereType<SiteVideoStream>().toList();
      setState(() => _loading = false);
      if (effectiveStreams.isEmpty) {
        _playerController.setExternalStreamError(
          '未能从内嵌视频页解析出可播放流地址，请稍后重试或检查网络',
        );
        return;
      }
    }

    final preferredIdx = widget.preloadedStreams != null
        ? 0
        : MultiSiteVideoPrefetcher.pickPreferredInitialStreamIndex(
            effectiveStreams,
          );
    final useAppProxy = MultiSiteVideoPrefetcher.isAppProxyEnabled();

    for (int i = 0; i < effectiveStreams.length; i++) {
      final s = effectiveStreams[i];
      var label = s.label.trim().isEmpty ? '线路 ${i + 1}' : s.label.trim();
      if (!usedLabels.add(label)) {
        label = '$label (${i + 1})';
        usedLabels.add(label);
      }
      var playUrl = s.url;
      final streamHeaders = s.headers.isNotEmpty ? s.headers : fallbackHeaders;
      final isPrimary = i == preferredIdx;

      if (MultiSiteHlsProxy.isHlsUrl(playUrl)) {
        try {
          // 仅对当前首选起播线路开启立即预热，其余备用线路零带宽按需映射，避免多线路抢占 VPN
          final wrapped = await MultiSiteHlsProxy.instance.wrapUrl(
            url: playUrl,
            headers: streamHeaders,
            prewarm: isPrimary,
          );
          if (wrapped != playUrl) {
            _activeHlsProxyUrls.add(wrapped);
            playUrl = wrapped;
          }
        } catch (_) {}
      } else if (useAppProxy) {
        // 应用内代理模式下对 MP4 直链也启用热连接池 + 420ms 对冲透传（直连/VPN 走原生 Conscrypt 代理）
        try {
          final wrapped = await MultiSiteHlsProxy.instance.wrapDirectUrl(
            url: playUrl,
            headers: streamHeaders,
          );
          if (wrapped != playUrl) {
            _activeHlsProxyUrls.add(wrapped);
            playUrl = wrapped;
          }
        } catch (_) {}
      }
      resolutions.add(VideoResolution(label: label, url: playUrl));
    }

    if (!mounted) return;
    setState(() {
      _loadedResolutions = resolutions;
    });
    final initialRes = resolutions[preferredIdx.clamp(0, resolutions.length - 1)];
    final primaryStream =
        effectiveStreams[preferredIdx.clamp(0, effectiveStreams.length - 1)];
    final headers = primaryStream.headers.isNotEmpty
        ? primaryStream.headers
        : fallbackHeaders;

    await _playerController.loadExternalStreamSources(
      title: detail.item.title,
      authorName: detail.item.authorName ?? detail.item.siteId.def.name,
      resolutions: resolutions,
      initialResolutionTag: initialRes.label,
      httpHeaders: headers,
      startPosition: Duration.zero,
      playOnOpen: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final paddingTop = MediaQuery.paddingOf(context).top;
    final screenSize = MediaQuery.sizeOf(context);
    final item = _detail?.item ?? widget.initialItem;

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

      final infoPanel = _buildInfoPanel(context, item);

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
                      isFullScreen: isDesktopAppFs,
                      myVideoStateController: _playerController,
                    )
                  : useSplitLayout
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: 62,
                          child: buildPlayerBox(expand: true),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(
                          flex: 38,
                          child: Padding(
                            padding: EdgeInsets.only(top: paddingTop),
                            child: infoPanel,
                          ),
                        ),
                      ],
                    )
                  : Column(
                      children: [
                        buildPlayerBox(expand: false),
                        Expanded(child: infoPanel),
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

  Widget _buildInfoPanel(BuildContext context, SiteMediaItem item) {
    final theme = Theme.of(context);
    final def = item.siteId.def;
    final src = SharedMediaSource.fromSiteId(item.siteId);
    final detail = _detail;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 36),
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: def.accentColor.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                def.name,
                style: TextStyle(
                  color: def.accentColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (item.badgeText?.isNotEmpty ?? false) ...[
              const SizedBox(width: 8),
              Text(
                item.badgeText!,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (item.viewsText?.isNotEmpty ?? false) ...[
              const SizedBox(width: 8),
              Text(
                item.viewsText!,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const Spacer(),
            IconButton(
              tooltip: '重新解析流',
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: () {
                if (widget.preloadedStreams != null && _detail != null) {
                  _openStreams(_detail!);
                } else {
                  _loadDetail(forceRefresh: true);
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          item.title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 12),

        // 简洁操作栏：共同收藏 / 验证入口
        Obx(() {
          final isFav = _shared.isFavorited(src, item.mediaId);
          return Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: () {
                  final next = _shared.toggleFavorite(
                    SharedMediaItem.fromSiteItem(item),
                  );
                  showAppToast(
                    next ? '已加入共同收藏' : '已移出共同收藏',
                    type: AppToastType.success,
                  );
                },
                icon: Icon(
                  isFav ? Icons.star_rounded : Icons.star_outline_rounded,
                  size: 18,
                  color: isFav ? Colors.amber.shade700 : null,
                ),
                label: Text(isFav ? '已收藏' : '共同收藏'),
              ),
              if (_error is SiteAccessException)
                OutlinedButton.icon(
                  onPressed: () async {
                    final ok = await NaviService.navigateToSiteAuthPage(
                      item.siteId,
                      initialUrl: (_error as SiteAccessException).targetUrl,
                    );
                    if (ok == true) _loadDetail();
                  },
                  icon: const Icon(Icons.verified_user_outlined, size: 18),
                  label: const Text('前往验证'),
                ),
            ],
          );
        }),

        if (_loading) ...[
          const SizedBox(height: 20),
          const Center(child: LinearProgressIndicator()),
        ],

        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error.toString().replaceFirst('Exception: ', ''),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ],

        if (_loadedResolutions.length > 1) ...[
          const SizedBox(height: 14),
          Text(
            widget.preloadedStreams != null
                ? '视频列表 (${_loadedResolutions.length})'
                : '线路 / 清晰度 (${_loadedResolutions.length})',
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Obx(() {
            final currentTag = _playerController.currentResolutionTag.value;
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _loadedResolutions.map((r) {
                final selected = currentTag == r.label;
                return ChoiceChip(
                  label: Text(r.label, style: const TextStyle(fontSize: 12)),
                  selected: selected,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    if (!selected) {
                      unawaited(_playerController.switchResolution(r.label));
                    }
                  },
                );
              }).toList(growable: false),
            );
          }),
        ],

        if (detail != null && detail.description.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            detail.description,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.45,
            ),
          ),
        ],

        if (detail != null && detail.tags.isNotEmpty) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: detail.tags
                .map(
                  (t) => ActionChip(
                    label: Text(t.name, style: const TextStyle(fontSize: 11.5)),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: () {
                      Navigator.of(context).pop();
                      MultiSiteService.to.requestTagSearch(
                        item.siteId,
                        t.query,
                      );
                    },
                  ),
                )
                .toList(growable: false),
          ),
        ],

        if (detail != null && detail.related.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(
            '相关推荐',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          ...detail.related.map(
            (rel) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTapDown: (_) =>
                    MultiSiteVideoPrefetcher.instance.onCardTapDown(rel),
                onTap: () => NaviService.navigateToSiteVideoDetailPage(rel),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 132,
                        height: 76,
                        child: rel.coverUrl.isNotEmpty
                            ? CachedNetworkImage(
                                imageUrl: rel.coverUrl,
                                httpHeaders: rel.coverHeaders.isEmpty
                                    ? null
                                    : rel.coverHeaders,
                                memCacheWidth: 320,
                                fadeInDuration: const Duration(
                                  milliseconds: 110,
                                ),
                                fit: BoxFit.cover,
                                errorWidget: (_, __, ___) => const Center(
                                  child: Icon(Icons.movie_outlined),
                                ),
                              )
                            : const Center(child: Icon(Icons.movie_outlined)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            rel.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            [
                              if (rel.badgeText != null) rel.badgeText!,
                              if (rel.viewsText != null) rel.viewsText!,
                            ].join(' · '),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
