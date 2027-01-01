import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/models/iwara_site.dart';
import 'package:i_iwara/app/models/video.model.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/iwara_site_headers.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/services/video_service.dart';
import 'package:i_iwara/app/ui/pages/video_detail/services/iwara_viewport_prefetch_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';

/// Iwara 专属排行榜页面（热门趋势 / 全站人气 / 最多播放 / 最多点赞）
class IwaraRankingPage extends StatefulWidget {
  const IwaraRankingPage({super.key});

  @override
  State<IwaraRankingPage> createState() => _IwaraRankingPageState();
}

class _IwaraRankingPageState extends State<IwaraRankingPage> {
  static const _sorts = <({String key, String label})>[
    (key: 'trending', label: '热门趋势'),
    (key: 'popularity', label: '人气榜'),
    (key: 'views', label: '播放榜'),
    (key: 'likes', label: '点赞榜'),
  ];

  final ScrollController _scrollController = ScrollController();
  final List<Video> _videos = [];

  String _sort = 'trending';
  String _dateFilter = ''; // '', 'YYYY-MM', 'YYYY'
  int _page = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasNext = true;
  String? _error;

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
        _page = 0;
        _hasNext = true;
      });
    } else {
      if (_loadingMore || !_hasNext) return;
      setState(() => _loadingMore = true);
    }

    final reqPage = refresh ? 0 : _page + 1;
    final reqSort = _sort;
    final reqDate = _dateFilter;

    final params = <String, dynamic>{
      'sort': reqSort,
      if (reqDate.isNotEmpty) 'date': reqDate,
    };

    final res = await VideoService.to.fetchVideosByParams(
      params: params,
      page: reqPage,
      limit: 24,
    );
    if (!mounted || reqSort != _sort || reqDate != _dateFilter) return;

    if (res.isSuccess && res.data != null) {
      final list = res.data!.results;
      setState(() {
        if (refresh) {
          _videos
            ..clear()
            ..addAll(list);
        } else {
          final seen = _videos.map((e) => e.id).toSet();
          for (final v in list) {
            if (seen.add(v.id)) _videos.add(v);
          }
        }
        _page = reqPage;
        _hasNext = list.length >= 20;
        _loading = false;
        _loadingMore = false;
      });
    } else {
      setState(() {
        _error = res.message;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  List<({String key, String label})> get _dateChoices {
    final now = DateTime.now();
    final ym = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    return [
      (key: '', label: '全部时间'),
      (key: ym, label: '本月'),
      (key: '${now.year}', label: '今年'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;
    final isAi = currentIwaraSiteOrMain().isAi;

    return Scaffold(
      appBar: AppBar(
        title: Text(isAi ? 'Iwara.ai 排行榜' : 'Iwara 排行榜'),
        actions: [
          IconButton(
            tooltip: '共同收藏',
            icon: const Icon(Icons.star_outline_rounded),
            onPressed: () =>
                NaviService.navigateToSharedLibraryPage(initialTab: 0),
          ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 46,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                for (final s in _sorts) ...[
                  ChoiceChip(
                    label: Text(s.label),
                    selected: _sort == s.key,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      if (_sort == s.key) return;
                      setState(() => _sort = s.key);
                      _load(refresh: true);
                    },
                  ),
                  const SizedBox(width: 8),
                ],
                const VerticalDivider(width: 12),
                for (final d in _dateChoices) ...[
                  FilterChip(
                    label: Text(d.label),
                    selected: _dateFilter == d.key,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      if (_dateFilter == d.key) return;
                      setState(() => _dateFilter = d.key);
                      _load(refresh: true);
                    },
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
          Expanded(
            child: _loading && _videos.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : _error != null && _videos.isEmpty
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
                                      _videos[idx],
                                      idx + 1,
                                    ),
                                    childCount: _videos.length,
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
      ),
    );
  }

  Widget _buildCard(
    ThemeData theme,
    SharedLibraryService? shared,
    Video video,
    int rank,
  ) {
    final badgeBg = switch (rank) {
      1 => const Color(0xFFFFB300),
      2 => const Color(0xFF90A4AE),
      3 => const Color(0xFFCD7F32),
      _ => Colors.black.withValues(alpha: 0.7),
    };
    final thumb = video.thumbnailUrl;
    final dur = video.minutesDuration;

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
        onTapDown: (_) =>
            IwaraViewportPrefetchService.instance.onCardTapDown(video.id),
        onTap: () => NaviService.navigateToVideoDetailPage(video.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (thumb.isNotEmpty)
                    CachedNetworkImage(
                      imageUrl: thumb,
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
                  if (dur != null && dur.isNotEmpty)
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
                          dur,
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
                      video.title ?? '无标题',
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
                            '${video.user?.name ?? (currentIwaraSiteOrMain().isAi ? 'Iwara.ai' : 'Iwara')} · ${video.numViews ?? 0}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (shared != null)
                          Obx(() {
                            final isAi = currentIwaraSiteOrMain().isAi;
                            final src = isAi
                                ? SharedMediaSource.iwaraAi
                                : SharedMediaSource.iwara;
                            final fav = shared.isFavorited(
                              src,
                              video.id,
                            );
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                final next = shared.toggleFavorite(
                                  SharedMediaItem(
                                    source: src,
                                    mediaId: video.id,
                                    title:
                                        video.title ??
                                        '${isAi ? 'Iwara.ai' : 'Iwara'} #${video.id}',
                                    coverUrl: thumb,
                                    authorName: video.user?.name,
                                    authorId: video.user?.id,
                                    durationText: dur,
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
