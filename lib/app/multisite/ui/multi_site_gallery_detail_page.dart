import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_descramble_image.dart';
import 'package:i_iwara/app/multisite/ui/multi_site_video_detail_page.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// 全部 11 个漫画 / 写真站点的统一简洁详情页
class MultiSiteGalleryDetailPage extends StatefulWidget {
  final SiteMediaItem initialItem;

  const MultiSiteGalleryDetailPage({super.key, required this.initialItem});

  @override
  State<MultiSiteGalleryDetailPage> createState() =>
      _MultiSiteGalleryDetailPageState();
}

class _MultiSiteGalleryDetailPageState
    extends State<MultiSiteGalleryDetailPage> {
  final SharedLibraryService _shared = SharedLibraryService.to;

  SiteGalleryDetail? _detail;
  String? _activeEpisodeId;
  bool _loading = true;
  bool _showAllPreviews = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _loadDetail();
  }

  Future<void> _loadDetail({String? episodeId}) async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        if (episodeId != null) _activeEpisodeId = episodeId;
      });
    }
    try {
      final adapter = MultiSiteService.to.adapterFor(widget.initialItem.siteId);
      final detail = await adapter.fetchGalleryDetail(
        widget.initialItem,
        episodeId: episodeId ?? _activeEpisodeId,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        if (_activeEpisodeId == null && detail.episodes.isNotEmpty) {
          _activeEpisodeId = detail.episodes.first.id;
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _openReader({int initialIndex = 0}) {
    final detail = _detail;
    if (detail == null || detail.pages.isEmpty) {
      showAppToast('暂无可阅读页面', type: AppToastType.warning);
      return;
    }
    String? epTitle;
    if (_activeEpisodeId != null) {
      for (final ep in detail.episodes) {
        if (ep.id == _activeEpisodeId) {
          epTitle = ep.title;
          break;
        }
      }
    }
    NaviService.navigateToSiteGalleryReaderPage(
      detail: detail,
      initialIndex: initialIndex,
      chapterTitle: epTitle,
    );
  }

  void _playEmbeddedVideos({int startIndex = 0}) {
    final detail = _detail;
    if (detail == null || detail.embeddedVideos.isEmpty) return;
    final ordered = <SiteVideoStream>[
      if (startIndex >= 0 && startIndex < detail.embeddedVideos.length)
        detail.embeddedVideos[startIndex],
      for (int i = 0; i < detail.embeddedVideos.length; i++)
        if (i != startIndex) detail.embeddedVideos[i],
    ];
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MultiSiteVideoDetailPage(
          initialItem: detail.item,
          preloadedStreams: ordered,
        ),
      ),
    );
  }

  Widget _buildHeaderSection(
    ThemeData theme,
    SiteMediaItem item,
    SiteDefinition def, {
    required bool isTablet,
  }) {
    final double coverW = isTablet ? 132 : 118;
    final double coverH = isTablet ? 182 : 162;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: coverW,
            height: coverH,
            child: item.coverUrl.isNotEmpty
                ? CachedNetworkImage(
                    cacheManager: SiteImageCacheManager.instance,
                    imageUrl: item.coverUrl,
                    httpHeaders:
                        item.coverHeaders.isEmpty ? null : item.coverHeaders,
                    memCacheWidth: 380,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => ColoredBox(
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: Icon(def.category.icon, size: 32),
                    ),
                  )
                : ColoredBox(
                    color: theme.colorScheme.surfaceContainerHighest,
                    child: Icon(def.category.icon, size: 32),
                  ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: def.accentColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${def.category.label} · ${def.name}',
                  style: TextStyle(
                    color: def.accentColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                item.title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 8),
              if (item.authorName?.isNotEmpty ?? false)
                Text(
                  item.authorName!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              const SizedBox(height: 4),
              Text(
                [
                  if (_detail != null) '共 ${_detail!.pageCount} 页',
                  if (_detail?.postedOn?.isNotEmpty ?? false)
                    _detail!.postedOn!,
                ].join(' · '),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActionButtons(
    SiteMediaItem item,
    SharedMediaSource src, {
    required bool fullWidthRead,
  }) {
    return Obx(() {
      final isFav = _shared.isFavorited(src, item.mediaId);
      final readBtn = FilledButton.icon(
        onPressed: (_detail != null && _detail!.pages.isNotEmpty)
            ? () => _openReader(initialIndex: 0)
            : null,
        icon: const Icon(Icons.menu_book_rounded, size: 18),
        label: const Text('开始阅读'),
      );
      final secondaryWrap = Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (!fullWidthRead) readBtn,
          if (_detail != null && _detail!.embeddedVideos.isNotEmpty)
            FilledButton.tonalIcon(
              onPressed: _playEmbeddedVideos,
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: Text('播放视频 (${_detail!.embeddedVideos.length})'),
            ),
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
        ],
      );
      if (!fullWidthRead) return secondaryWrap;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          readBtn,
          const SizedBox(height: 10),
          secondaryWrap,
        ],
      );
    });
  }

  List<Widget> _buildErrorWidgets(ThemeData theme, SiteMediaItem item) {
    if (_error == null) return const [];
    return [
      const SizedBox(height: 16),
      Text(
        _error.toString().replaceFirst('Exception: ', ''),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.error,
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          FilledButton.tonal(
            onPressed: () => _loadDetail(episodeId: _activeEpisodeId),
            child: const Text('重试'),
          ),
          if (_error is SiteAccessException)
            FilledButton(
              onPressed: () async {
                final ok = await NaviService.navigateToSiteAuthPage(
                  item.siteId,
                  initialUrl: (_error as SiteAccessException).targetUrl,
                );
                if (ok == true) _loadDetail(episodeId: _activeEpisodeId);
              },
              child: const Text('登录 / 验证'),
            ),
        ],
      ),
    ];
  }

  List<Widget> _buildTagsWidgets(SiteMediaItem item) {
    if (_detail == null || _detail!.tags.isEmpty) return const [];
    return [
      const SizedBox(height: 18),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: _detail!.tags
            .take(36)
            .map(
              (t) => ActionChip(
                label: Text(
                  t.name,
                  style: const TextStyle(fontSize: 11.5),
                ),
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
    ];
  }

  List<Widget> _buildContentWidgets(
    ThemeData theme, {
    required bool isTablet,
  }) {
    final defaultPreviewLimit = isTablet ? 40 : 30;
    return [
      if (_loading) ...[
        const SizedBox(height: 24),
        const Center(child: CircularProgressIndicator()),
      ],
      if (_detail != null && _detail!.episodes.isNotEmpty) ...[
        if (!_loading) const SizedBox(height: 4),
        Text(
          '章节列表 (${_detail!.episodes.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _detail!.episodes.map((ep) {
            final selected = ep.id == _activeEpisodeId;
            return ChoiceChip(
              label: Text(ep.title),
              selected: selected,
              onSelected: (_) => _loadDetail(episodeId: ep.id),
            );
          }).toList(growable: false),
        ),
        const SizedBox(height: 18),
      ],
      if (_detail != null && _detail!.embeddedVideos.isNotEmpty) ...[
        Text(
          '内嵌视频 (${_detail!.embeddedVideos.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (int i = 0; i < _detail!.embeddedVideos.length; i++)
              FilledButton.tonalIcon(
                onPressed: () => _playEmbeddedVideos(startIndex: i),
                icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                label: Text(_detail!.embeddedVideos[i].label),
              ),
          ],
        ),
        if (_detail!.description.contains('说明：')) ...[
          const SizedBox(height: 6),
          Text(
            _detail!.description
                .split('\n')
                .firstWhere(
                  (l) => l.startsWith('说明：'),
                  orElse: () => _detail!.description,
                ),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 18),
      ] else if (_detail != null && _detail!.description.contains('说明：')) ...[
        Text(
          _detail!.description
              .split('\n')
              .firstWhere(
                (l) => l.startsWith('说明：'),
                orElse: () => _detail!.description,
              ),
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 14),
      ],
      if (_detail != null && _detail!.pages.isNotEmpty) ...[
        Row(
          children: [
            Text(
              '页面预览 (${_detail!.pages.length}P)',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            Text(
              '点击任意页开始阅读',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) => Obx(() {
            final cols = TabletLayoutUtils.gridColumnCount(
              constraints.maxWidth,
              isPortraitCard: true,
            );
            final total = _detail!.pages.length;
            final previewCount = _showAllPreviews
                ? total
                : total.clamp(0, defaultPreviewLimit);
            return Column(
              children: [
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.72,
                  ),
                  itemCount: previewCount,
                  itemBuilder: (_, idx) {
                    final page = _detail!.pages[idx];
                    final direct = page.directImageUrl;
                    final headers = page.headers.isEmpty
                        ? _detail!.imageHeaders
                        : page.headers;
                    return InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _openReader(initialIndex: idx),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (direct != null && direct.isNotEmpty)
                              page.stripsCount >= 2
                                  ? ColoredBox(
                                      color: theme
                                          .colorScheme
                                          .surfaceContainerHigh,
                                      child: SiteGalleryImageView(
                                        imageUrl: direct,
                                        headers: headers,
                                        stripsCount: page.stripsCount,
                                        fit: BoxFit.cover,
                                        minPlaceholderHeight: 120,
                                      ),
                                    )
                                  : CachedNetworkImage(
                                      cacheManager:
                                          SiteImageCacheManager.instance,
                                      imageUrl: direct,
                                      httpHeaders:
                                          headers.isEmpty ? null : headers,
                                      memCacheWidth: 320,
                                      fadeInDuration: const Duration(
                                        milliseconds: 110,
                                      ),
                                      fit: BoxFit.cover,
                                      errorWidget: (_, _, _) => ColoredBox(
                                        color: theme
                                            .colorScheme
                                            .surfaceContainerHigh,
                                        child: Center(
                                          child: Text('${idx + 1}'),
                                        ),
                                      ),
                                    )
                            else
                              ColoredBox(
                                color: theme.colorScheme.surfaceContainerHigh,
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.image_outlined,
                                        size: 22,
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'P${idx + 1}',
                                        style: theme.textTheme.labelMedium,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            Positioned(
                              right: 4,
                              bottom: 4,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.65),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '${idx + 1}',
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
                    );
                  },
                ),
                if (!_showAllPreviews && total > previewCount)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          setState(() => _showAllPreviews = true),
                      icon: const Icon(Icons.expand_more_rounded, size: 18),
                      label: Text('展开全部 $total 页预览'),
                    ),
                  ),
              ],
            );
          }),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = _detail?.item ?? widget.initialItem;
    final def = item.siteId.def;
    final src = SharedMediaSource.fromSiteId(item.siteId);

    return Scaffold(
      appBar: AppBar(
        title: Text(def.name),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _loadDetail(episodeId: _activeEpisodeId),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) => Obx(() {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          final isTablet = TabletLayoutUtils.isTabletLayout(size.width);
          final useSplit = TabletLayoutUtils.shouldUseSplitDetailLayout(size);

          if (useSplit) {
            final leftWidth = (size.width * 0.36).clamp(320.0, 420.0);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: leftWidth,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 36),
                    children: [
                      _buildHeaderSection(theme, item, def, isTablet: true),
                      const SizedBox(height: 16),
                      _buildActionButtons(item, src, fullWidthRead: true),
                      ..._buildErrorWidgets(theme, item),
                      ..._buildTagsWidgets(item),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 48),
                    children: _buildContentWidgets(theme, isTablet: true),
                  ),
                ),
              ],
            );
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 48),
            children: [
              _buildHeaderSection(theme, item, def, isTablet: isTablet),
              const SizedBox(height: 16),
              _buildActionButtons(item, src, fullWidthRead: false),
              ..._buildErrorWidgets(theme, item),
              ..._buildTagsWidgets(item),
              const SizedBox(height: 16),
              ..._buildContentWidgets(theme, isTablet: isTablet),
            ],
          );
        }),
      ),
    );
  }
}
