import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';

/// Hanime1 专区原生排行榜标签页（完全复用现有 HanimeNetworkService.search，零改动播放逻辑）
class HanimeRankingTab extends StatefulWidget {
  const HanimeRankingTab({super.key});

  @override
  State<HanimeRankingTab> createState() => HanimeRankingTabState();
}

class HanimeRankingTabState extends State<HanimeRankingTab>
    with AutomaticKeepAliveClientMixin {
  static const _sorts = <({String value, String label})>[
    (value: '本日排行', label: '日榜'),
    (value: '本週排行', label: '周榜'),
    (value: '本月排行', label: '月榜'),
    (value: '觀看次數', label: '最多观看'),
    (value: '讚好比例', label: '最高好评'),
  ];

  final ScrollController _scrollController = ScrollController();
  final List<HanimeVideoCard> _items = [];

  String _activeSort = '本日排行';
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasNext = true;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _load(refresh: true);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> refresh() => _load(refresh: true);

  void _onScroll() {
    if (_loading || _loadingMore || !_hasNext) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      _load(refresh: false);
    }
  }

  Future<void> _load({required bool refresh}) async {
    if (refresh) {
      setState(() {
        _loading = true;
        _error = null;
        _page = 1;
        _hasNext = true;
      });
    } else {
      if (_loadingMore || !_hasNext) return;
      setState(() => _loadingMore = true);
    }

    final reqSort = _activeSort;
    final reqPage = refresh ? 1 : _page + 1;

    try {
      final result = await HanimeNetworkService.to.search(
        HanimeSearchParams(sort: reqSort, page: reqPage),
      );
      if (!mounted || reqSort != _activeSort) return;
      setState(() {
        if (refresh) {
          _items
            ..clear()
            ..addAll(result.videos);
        } else {
          final seen = _items.map((e) => e.videoCode).toSet();
          for (final v in result.videos) {
            if (seen.add(v.videoCode)) _items.add(v);
          }
        }
        _page = reqPage;
        _hasNext = reqPage < result.maxPage && result.videos.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || reqSort != _activeSort) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;

    return Column(
      children: [
        SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            itemCount: _sorts.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, idx) {
              final s = _sorts[idx];
              return ChoiceChip(
                label: Text(s.label),
                selected: _activeSort == s.value,
                visualDensity: VisualDensity.compact,
                onSelected: (_) {
                  if (_activeSort == s.value) return;
                  setState(() => _activeSort = s.value);
                  _load(refresh: true);
                },
              );
            },
          ),
        ),
        Expanded(
          child: _loading && _items.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _items.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton.tonal(
                        onPressed: () => _load(refresh: true),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(refresh: true),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return Obx(() {
                        final cols = TabletLayoutUtils.gridColumnCount(
                          constraints.maxWidth,
                        );
                        return CustomScrollView(
                          controller: _scrollController,
                          physics: const AlwaysScrollableScrollPhysics(),
                          slivers: [
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(
                                12,
                                6,
                                12,
                                24,
                              ),
                              sliver: SliverGrid(
                                delegate: SliverChildBuilderDelegate(
                                  (context, idx) => _buildCard(
                                    theme,
                                    shared,
                                    _items[idx],
                                    idx + 1,
                                  ),
                                  childCount: _items.length,
                                ),
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: cols,
                                      mainAxisSpacing: 10,
                                      crossAxisSpacing: 10,
                                      childAspectRatio: 0.88,
                                    ),
                              ),
                            ),
                            if (_loadingMore)
                              const SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.symmetric(vertical: 16),
                                  child: Center(
                                    child: CircularProgressIndicator(),
                                  ),
                                ),
                              ),
                          ],
                        );
                      });
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildCard(
    ThemeData theme,
    SharedLibraryService? shared,
    HanimeVideoCard card,
    int rank,
  ) {
    final badgeBg = switch (rank) {
      1 => const Color(0xFFFFB300),
      2 => const Color(0xFF90A4AE),
      3 => const Color(0xFFCD7F32),
      _ => Colors.black.withValues(alpha: 0.7),
    };

    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: InkWell(
        onTap: () => NaviService.navigateToHanimeDetailPage(card.videoCode),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (card.coverUrl.isNotEmpty)
                    CachedNetworkImage(
                      imageUrl: card.coverUrl,
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) =>
                          const Center(child: Icon(Icons.movie_outlined)),
                    )
                  else
                    const Center(child: Icon(Icons.movie_outlined)),
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '#$rank',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  if (card.duration?.isNotEmpty ?? false)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          card.duration!,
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
                      card.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            card.views ?? card.artist ?? 'Hanime1',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (shared != null)
                          Obx(() {
                            final fav = shared.isFavorited(
                              SharedMediaSource.hanime,
                              card.videoCode,
                            );
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                final next = shared.toggleFavorite(
                                  SharedMediaItem(
                                    source: SharedMediaSource.hanime,
                                    mediaId: card.videoCode,
                                    title: card.title,
                                    coverUrl: card.coverUrl,
                                    authorName: card.artist,
                                    durationText: card.duration,
                                  ),
                                );
                                showAppToast(
                                  next ? '已加入共同收藏' : '已移出共同收藏',
                                  type: AppToastType.success,
                                );
                              },
                              child: Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Icon(
                                  fav
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  size: 17,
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
