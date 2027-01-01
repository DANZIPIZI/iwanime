import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/models/iwara_site.dart';
import 'package:i_iwara/app/multisite/adapters/jmcomic_api_adapter.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_service.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/iwara_site_headers.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/services/video_service.dart';
import 'package:i_iwara/app/ui/pages/video_detail/services/iwara_viewport_prefetch_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// 跨区共同收藏区域：
/// - 统一收录全部 32 个视频 / 漫画 / 写真站点的共同收藏（旧版共同喜欢升级后自动并入）
/// - 修复跨站封面加载：Iwara 保持原生清洁头避免触发 CF 403，Hanime1 与多站走高速
///   SiteImageCacheManager（Conscrypt HTTP/2 + 实时 Cookie + 自动重试），并对缺失或失效封面自动静默补图。
class SharedLibraryPage extends StatefulWidget {
  final int initialTab;
  final bool embedded;

  const SharedLibraryPage({
    super.key,
    this.initialTab = 0,
    this.embedded = false,
  });

  @override
  State<SharedLibraryPage> createState() => _SharedLibraryPageState();
}

class _SharedLibraryPageState extends State<SharedLibraryPage> {
  final SharedLibraryService _shared = SharedLibraryService.to;
  final TextEditingController _searchController = TextEditingController();

  /// 每条记录每个会话最多静默补图一次，避免循环请求
  final Set<String> _repairAttemptedKeys = <String>{};

  SiteCategory? _categoryFilter;
  SharedMediaSource? _sourceFilter;
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _openItem(SharedMediaItem item, List<SharedMediaItem> currentList) {
    final siteId = item.source.siteId;
    if (siteId.isNativeIwara) {
      final targetSite = siteId.isIwaraAi ? IwaraSite.ai : IwaraSite.main;
      if (Get.isRegistered<AppService>() &&
          Get.find<AppService>().currentSiteMode != targetSite) {
        Get.find<AppService>().switchIwaraSiteSeamless(targetSite);
      }
      NaviService.navigateToVideoDetailPage(item.mediaId);
    } else if (siteId.isNativeHanime) {
      NaviService.navigateToHanimeDetailPage(item.mediaId);
    } else if (siteId == AppSiteId.jmcomic) {
      NaviService.navigateToJmcomicAlbumPage(item.mediaId);
    } else if (siteId.isVideoSite) {
      NaviService.navigateToSiteVideoDetailPage(item.toSiteMediaItem());
    } else if (siteId.isSingleImageSite) {
      final sameSite = currentList
          .where((e) => e.source.siteId == siteId)
          .map((e) => e.toSiteMediaItem())
          .toList(growable: false);
      final idx = sameSite.indexWhere((e) => e.mediaId == item.mediaId);
      NaviService.navigateToSingleImageViewerPage(
        items: sameSite.isNotEmpty ? sameSite : [item.toSiteMediaItem()],
        initialIndex: idx >= 0 ? idx : 0,
      );
    } else {
      NaviService.navigateToSiteGalleryDetailPage(item.toSiteMediaItem());
    }
  }

  /// 规范化共同收藏封面 URL（补全相对协议/路径、应用 Hanime 备用 CDN 与多站最新镜像）
  String _resolveCoverUrl(SharedMediaItem item) {
    var raw = (item.coverUrl ?? '').trim();
    final siteId = item.source.siteId;

    if (raw.isEmpty) {
      if (siteId == AppSiteId.hanime1) {
        for (final h in _shared.hanimeHistory) {
          if (h.videoCode == item.mediaId && (h.coverUrl?.isNotEmpty ?? false)) {
            raw = h.coverUrl!.trim();
            break;
          }
        }
      } else if (siteId == AppSiteId.jmcomic && item.mediaId.isNotEmpty) {
        final host = Get.isRegistered<JmcomicService>()
            ? JmcomicService.to.activeImageHost.value
            : JmcomicApiAdapter.defaultImageHosts.first;
        raw = '$host/media/albums/${item.mediaId}_3x4.jpg';
      }
    }

    if (raw.isEmpty) return '';

    // 修复多斜杠/协议相对路径（如 //i.iwara.tv/... 或 ////t4.qy0.ru/...）
    if (raw.startsWith('//')) {
      raw = 'https://${raw.replaceFirst(RegExp(r'^/+'), '')}';
    } else if (raw.startsWith('/')) {
      final base = siteId.def.baseUrl.replaceAll(RegExp(r'/+$'), '');
      raw = '$base$raw';
    } else if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      final base = siteId.def.baseUrl.replaceAll(RegExp(r'/+$'), '');
      raw = '$base/$raw';
    }

    if (siteId == AppSiteId.hanime1 &&
        Get.isRegistered<HanimeNetworkService>() &&
        HanimeNetworkService.to.useBackupCdn.value) {
      raw = raw.replaceAll(
        RegExp(r'vdownload\.hembed\.com', caseSensitive: false),
        '1497203185.rsc.cdn77.org',
      );
    }

    return raw;
  }

  /// 为不同来源构建正确的封面请求头：
  /// - Iwara / Iwara.ai：绝不伪造 Chrome UA（Dart BoringSSL + Chrome UA 会触发 CF 403）
  /// - Hanime1 / 多站点：走 SiteImageCacheManager（自动补齐真实设备 UA、实时 Cookie 与 HTTP/2）
  Map<String, String>? _headersForItem(SharedMediaItem item) {
    final siteId = item.source.siteId;
    if (siteId.isNativeIwara) {
      final ref = siteId.isIwaraAi
          ? 'https://www.iwara.ai/'
          : 'https://www.iwara.tv/';
      return <String, String>{'Referer': ref};
    }

    final map = <String, String>{};
    final headersRaw = item.extra['coverHeaders'];
    if (headersRaw is Map) {
      headersRaw.forEach((k, v) {
        if (k != null && v != null) {
          final ks = k.toString().trim();
          final vs = v.toString().trim();
          if (ks.isNotEmpty && vs.isNotEmpty) {
            map[ks] = vs;
          }
        }
      });
    }

    final def = siteId.def;
    if (!map.keys.any((k) => k.toLowerCase() == 'referer') &&
        (def.mediaReferer?.isNotEmpty ?? false)) {
      map['Referer'] = def.mediaReferer!;
    }
    if (def.userAgent != null &&
        def.userAgent!.isNotEmpty &&
        !map.keys.any((k) => k.toLowerCase() == 'user-agent')) {
      map['User-Agent'] = def.userAgent!;
    }
    return map.isEmpty ? null : map;
  }

  /// 针对缺失或失效封面的条目执行一次性静默补图并回写本地数据库
  void _scheduleCoverRepair(SharedMediaItem item, {bool urlFailed = false}) {
    final key = '${item.key}:${urlFailed ? 'err' : 'empty'}';
    if (!_repairAttemptedKeys.add(key)) return;
    unawaited(_repairCoverAsync(item, urlFailed: urlFailed));
  }

  Future<void> _repairCoverAsync(
    SharedMediaItem item, {
    required bool urlFailed,
  }) async {
    try {
      final siteId = item.source.siteId;
      String? repaired;

      if (siteId.isNativeIwara) {
        if (Get.isRegistered<VideoService>()) {
          final targetSite = siteId.isIwaraAi ? IwaraSite.ai : IwaraSite.main;
          final res = await VideoService.to.fetchVideoInfoResult(
            item.mediaId,
            site: targetSite,
          );
          final video = res.data;
          if (res.isSuccess && video != null) {
            if (video.thumbnailUrl.isNotEmpty) {
              repaired = video.thumbnailUrl;
            } else if (video.previewUrl.isNotEmpty) {
              repaired = video.previewUrl;
            }
          }
        }
      } else if (siteId == AppSiteId.hanime1) {
        for (final h in _shared.hanimeHistory) {
          if (h.videoCode == item.mediaId &&
              (h.coverUrl?.isNotEmpty ?? false) &&
              h.coverUrl != item.coverUrl) {
            repaired = h.coverUrl;
            break;
          }
        }
        if ((repaired == null || repaired.isEmpty) &&
            Get.isRegistered<HanimeNetworkService>()) {
          final detail = await HanimeNetworkService.to.fetchVideoDetail(
            item.mediaId,
            allowInteractiveChallenge: false,
          );
          if (detail.coverUrl.isNotEmpty && detail.coverUrl != item.coverUrl) {
            repaired = detail.coverUrl;
          }
        }
      } else if (siteId == AppSiteId.jmcomic) {
        final candidates = Get.isRegistered<JmcomicService>()
            ? JmcomicService.to.imageHosts.toList(growable: false)
            : JmcomicApiAdapter.defaultImageHosts;
        for (final host in candidates) {
          final candidate = '$host/media/albums/${item.mediaId}_3x4.jpg';
          if (candidate != item.coverUrl) {
            repaired = candidate;
            break;
          }
        }
      } else if (siteId.isMultiSite && Get.isRegistered<MultiSiteService>()) {
        final siteItem = item.toSiteMediaItem();
        final currentCover = (item.coverUrl ?? '').trim();
        // 先尝试将旧镜像封面域名切换为当前活跃镜像
        if (urlFailed && currentCover.startsWith('http') && siteId.def.hasMirrors) {
          final oldUri = Uri.tryParse(currentCover);
          final activeBase = MultiSiteService.to.http.activeBaseUrl(siteId);
          final activeUri = Uri.tryParse(activeBase);
          if (oldUri != null &&
              activeUri != null &&
              oldUri.host != activeUri.host &&
              siteId.def.mirrors.any((m) => Uri.tryParse(m)?.host == oldUri.host)) {
            repaired = oldUri.replace(host: activeUri.host).toString();
          }
        }
        // 若仍无有效封面，尝试拉取详情页刷新最新封面地址
        if ((repaired == null || repaired.isEmpty) && siteItem.url.isNotEmpty) {
          final adapter = MultiSiteService.to.adapterFor(siteId);
          if (siteId.isVideoSite) {
            final detail = await adapter.fetchVideoDetail(siteItem);
            if (detail.item.coverUrl.isNotEmpty &&
                detail.item.coverUrl != item.coverUrl) {
              repaired = detail.item.coverUrl;
            }
          } else {
            final detail = await adapter.fetchGalleryDetail(siteItem);
            final candidate = detail.item.coverUrl.isNotEmpty
                ? detail.item.coverUrl
                : (detail.pages.isNotEmpty
                    ? (detail.pages.first.directImageUrl ?? '')
                    : '');
            if (candidate.isNotEmpty && candidate != item.coverUrl) {
              repaired = candidate;
            }
          }
        }
      }

      if (repaired != null &&
          repaired.trim().isNotEmpty &&
          repaired.trim() != item.coverUrl) {
        _shared.updateCoverUrl(item.source, item.mediaId, repaired.trim());
      }
    } catch (_) {
      // 静默兜底，不影响列表正常展示
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final bodyContent = Column(
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            return Obx(() {
              final isTablet = TabletLayoutUtils.isTabletLayout(
                constraints.maxWidth,
              );
              final activeSources = _shared.availableSources(
                category: _categoryFilter,
              );
              if (_sourceFilter != null &&
                  !activeSources.contains(_sourceFilter)) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) setState(() => _sourceFilter = null);
                });
              }

              final searchField = TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: '搜索标题 / 作者 / 站点...',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        )
                      : null,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                  ),
                ),
              );

              final categoryRow = SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ChoiceChip(
                      label: const Text('全部'),
                      selected: _categoryFilter == null,
                      onSelected: (_) => setState(() {
                        _categoryFilter = null;
                        _sourceFilter = null;
                      }),
                    ),
                    const SizedBox(width: 8),
                    for (final cat in SiteCategory.values) ...[
                      ChoiceChip(
                        label: Text(cat.label),
                        selected: _categoryFilter == cat,
                        onSelected: (_) => setState(() {
                          _categoryFilter = cat;
                          _sourceFilter = null;
                        }),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                ),
              );

              final siteChipsRow = activeSources.length > 1
                  ? SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                      child: Row(
                        children: [
                          FilterChip(
                            label: const Text('全部站点'),
                            selected: _sourceFilter == null,
                            onSelected: (_) =>
                                setState(() => _sourceFilter = null),
                          ),
                          const SizedBox(width: 6),
                          for (final src in activeSources) ...[
                            FilterChip(
                              label: Text(src.displayLabel),
                              selected: _sourceFilter == src,
                              onSelected: (_) => setState(() {
                                _sourceFilter =
                                    _sourceFilter == src ? null : src;
                              }),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    )
                  : const SizedBox.shrink();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isTablet)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                      child: Row(
                        children: [
                          Expanded(child: searchField),
                          const SizedBox(width: 12),
                          categoryRow,
                        ],
                      ),
                    )
                  else ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                      child: searchField,
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: categoryRow,
                    ),
                  ],
                  siteChipsRow,
                ],
              );
            });
          },
        ),
        Expanded(child: _buildFavoritesGrid(theme)),
      ],
    );

    if (widget.embedded) {
      return bodyContent;
    }

    return Scaffold(
      appBar: AppBar(
        title: Obx(() {
          final count = _shared.totalFavoritesCount;
          return Text(count > 0 ? '共同收藏 ($count)' : '共同收藏');
        }),
        actions: [
          IconButton(
            tooltip: '共同下载中心',
            icon: const Icon(Icons.download_outlined),
            onPressed: () => NaviService.navigateToDownloadTaskListPage(),
          ),
        ],
      ),
      body: bodyContent,
    );
  }

  Widget _buildFavoritesGrid(ThemeData theme) {
    return Obx(() {
      final items = _shared.queryFavorites(
        source: _sourceFilter,
        category: _categoryFilter,
        query: _query,
      );

      if (items.isEmpty) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.star_outline_rounded,
                  size: 52,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 12),
                Text('暂无共同收藏', style: theme.textTheme.titleMedium),
                const SizedBox(height: 6),
                Text(
                  '在任意视频、漫画或写真站点详情页点击共同收藏，即可统一收录到这里。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        );
      }

      return LayoutBuilder(
        builder: (context, constraints) {
          return Obx(() {
            final crossAxisCount = TabletLayoutUtils.gridColumnCount(
              constraints.maxWidth,
            );
            return GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 48),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 0.84,
              ),
              itemCount: items.length,
              itemBuilder: (_, idx) {
                final item = items[idx];
                final siteId = item.source.siteId;
                final canPrefetchIwara =
                    siteId.isNativeIwara &&
                    currentIwaraSiteOrMain().isAi == siteId.isIwaraAi;
                final coverUrl = _resolveCoverUrl(item);
                if (coverUrl.isEmpty) {
                  _scheduleCoverRepair(item, urlFailed: false);
                }
                final headers = _headersForItem(item);
                final useFastCache = !siteId.isNativeIwara;

                return RepaintBoundary(
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    margin: EdgeInsets.zero,
                    elevation: 0,
                    color: theme.colorScheme.surfaceContainerLow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.4,
                        ),
                      ),
                    ),
                    child: InkWell(
                      onTapDown: canPrefetchIwara
                          ? (_) => IwaraViewportPrefetchService.instance
                              .onCardTapDown(item.mediaId)
                          : null,
                      onTap: () => _openItem(item, items),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AspectRatio(
                            aspectRatio: 16 / 10,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (coverUrl.isNotEmpty)
                                  CachedNetworkImage(
                                    key: ValueKey('shared_cover_${item.key}_$coverUrl'),
                                    imageUrl: coverUrl,
                                    cacheManager: useFastCache
                                        ? SiteImageCacheManager.instance
                                        : null,
                                    httpHeaders: headers,
                                    memCacheWidth: 420,
                                    fadeInDuration: const Duration(
                                      milliseconds: 110,
                                    ),
                                    fit: BoxFit.cover,
                                    placeholder: (_, _) => Container(
                                      color: theme
                                          .colorScheme
                                          .surfaceContainerHighest,
                                      child: Icon(
                                        item.source.category.icon,
                                        color: theme
                                            .colorScheme
                                            .onSurfaceVariant
                                            .withValues(alpha: 0.45),
                                      ),
                                    ),
                                    errorWidget: (_, _, _) {
                                      _scheduleCoverRepair(
                                        item,
                                        urlFailed: true,
                                      );
                                      return Container(
                                        color: theme
                                            .colorScheme
                                            .surfaceContainerHighest,
                                        child: Center(
                                          child: Icon(
                                            item.source.category.icon,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                      );
                                    },
                                  )
                                else
                                  Container(
                                    color: theme
                                        .colorScheme
                                        .surfaceContainerHighest,
                                    child: Center(
                                      child: Icon(
                                        item.source.category.icon,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                Positioned(
                                  top: 6,
                                  left: 6,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: item.source.accentColor.withValues(
                                        alpha: 0.92,
                                      ),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      item.source.displayLabel,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                if (item.durationText?.isNotEmpty ?? false)
                                  Positioned(
                                    right: 6,
                                    bottom: 6,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(
                                          alpha: 0.72,
                                        ),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: Text(
                                        item.durationText!,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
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
                              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const Spacer(),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.authorName ??
                                              item.source.category.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '移出共同收藏',
                                        icon: Icon(
                                          Icons.star_rounded,
                                          size: 18,
                                          color: Colors.amber.shade700,
                                        ),
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(),
                                        onPressed: () {
                                          _shared.removeFavorite(
                                            item.source,
                                            item.mediaId,
                                          );
                                          showAppToast(
                                            '已移出共同收藏',
                                            type: AppToastType.success,
                                          );
                                        },
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          });
        },
      );
    });
  }
}
