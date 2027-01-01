import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/hanime/ui/widgets/hanime_video_card_widget.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// Hanime1 搜索与多维筛选页面（既可嵌入 Hanime1 分区 Tab 保活，也可作为独立路由打开）
class HanimeSearchPage extends StatefulWidget {
  final HanimeSearchParams? initialParams;
  final bool embedded;

  const HanimeSearchPage({
    super.key,
    this.initialParams,
    this.embedded = false,
  });

  @override
  State<HanimeSearchPage> createState() => HanimeSearchPageState();
}

class HanimeSearchPageState extends State<HanimeSearchPage>
    with AutomaticKeepAliveClientMixin {
  final HanimeNetworkService _api = HanimeNetworkService.to;
  final TextEditingController _queryController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  late HanimeSearchParams _params;
  final List<HanimeVideoCard> _videos = [];
  int _page = 1;
  int _maxPage = 1;
  bool _loading = false;
  bool _loadingMore = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _params = widget.initialParams ?? const HanimeSearchParams(sort: '最新上傳');
    _queryController.text = _params.query ?? '';
    _scrollController.addListener(_onScroll);
    _fetchFirstPage();
  }

  @override
  void dispose() {
    _queryController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void applyParams(HanimeSearchParams newParams) {
    setState(() {
      _params = newParams.copyWith(page: 1);
      _queryController.text = _params.query ?? '';
    });
    _fetchFirstPage();
  }

  void _onScroll() {
    if (_loading || _loadingMore || _page >= _maxPage) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 300) {
      _loadNextPage();
    }
  }

  Future<void> _fetchFirstPage() async {
    setState(() {
      _loading = true;
      _error = null;
      _page = 1;
    });
    try {
      final res = await _api.search(_params.copyWith(page: 1));
      if (!mounted) return;
      setState(() {
        _videos
          ..clear()
          ..addAll(res.videos);
        _maxPage = res.maxPage;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _loadNextPage() async {
    if (_loadingMore || _page >= _maxPage) return;
    setState(() => _loadingMore = true);
    try {
      final next = _page + 1;
      final res = await _api.search(_params.copyWith(page: next));
      if (!mounted) return;
      final existingIds = _videos.map((e) => e.videoCode).toSet();
      setState(() {
        _page = next;
        _maxPage = res.maxPage;
        for (final v in res.videos) {
          if (existingIds.add(v.videoCode)) _videos.add(v);
        }
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  void _submitQuery() {
    _params = _params.copyWith(query: _queryController.text.trim(), page: 1);
    _fetchFirstPage();
  }

  Future<void> _openFilterSheet() async {
    String? genre = _params.genre ?? '全部';
    String? sort = _params.sort ?? '最新上傳';
    String? duration = _params.duration ?? '全部';
    String? date = _params.date ?? '全部';
    bool broad = _params.broad;
    final tags = Set<String>.from(_params.tags);
    final genres =
        _api.isAvSite ? HanimeSearchOptions.avGenres : HanimeSearchOptions.genres;

    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.78,
              maxChildSize: 0.92,
              builder: (_, scrollCtrl) {
                return SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                        child: Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Hanime1 高级筛选',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () {
                                setModalState(() {
                                  genre = '全部';
                                  sort = '最新上傳';
                                  duration = '全部';
                                  date = '全部';
                                  broad = false;
                                  tags.clear();
                                });
                              },
                              child: const Text('重置'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('应用'),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      Expanded(
                        child: ListView(
                          controller: scrollCtrl,
                          padding: const EdgeInsets.all(16),
                          children: [
                            _buildChipGroup(
                              '类型',
                              genres,
                              genre,
                              (v) => setModalState(() => genre = v),
                            ),
                            const SizedBox(height: 14),
                            _buildChipGroup(
                              '排序',
                              HanimeSearchOptions.sortOptions,
                              sort,
                              (v) => setModalState(() => sort = v),
                            ),
                            const SizedBox(height: 14),
                            _buildChipGroup(
                              '时长',
                              HanimeSearchOptions.durations,
                              duration,
                              (v) => setModalState(() => duration = v),
                            ),
                            const SizedBox(height: 14),
                            _buildChipGroup(
                              '发布时间',
                              HanimeSearchOptions.releaseDates,
                              date,
                              (v) => setModalState(() => date = v),
                            ),
                            const SizedBox(height: 10),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('广泛匹配标签 (broad)'),
                              subtitle: const Text('开启后命中任一选中标签即可返回'),
                              value: broad,
                              onChanged: (v) => setModalState(() => broad = v),
                            ),
                            const SizedBox(height: 8),
                            for (final entry
                                in HanimeSearchOptions.tagGroups.entries) ...[
                              Text(
                                entry.key,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  for (final tag in entry.value)
                                    FilterChip(
                                      label: Text(tag),
                                      selected: tags.contains(tag),
                                      onSelected: (selected) {
                                        setModalState(() {
                                          if (selected) {
                                            tags.add(tag);
                                          } else {
                                            tags.remove(tag);
                                          }
                                        });
                                      },
                                    ),
                                ],
                              ),
                              const SizedBox(height: 14),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );

    if (applied == true && mounted) {
      setState(() {
        _params = HanimeSearchParams(
          page: 1,
          query: _queryController.text.trim(),
          genre: genre == '全部' ? null : genre,
          sort: sort,
          duration: duration == '全部' ? null : duration,
          date: date == '全部' ? null : date,
          broad: broad,
          tags: tags,
        );
      });
      _fetchFirstPage();
    }
  }

  Widget _buildChipGroup(
    String label,
    List<String> options,
    String? current,
    ValueChanged<String> onSelected,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final opt in options)
              ChoiceChip(
                label: Text(opt),
                selected: current == opt,
                onSelected: (_) => onSelected(opt),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final body = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _queryController,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _submitQuery(),
                  decoration: InputDecoration(
                    hintText: '搜索 Hanime1 番名 / 标签 / 作者...',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _queryController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _queryController.clear();
                              _submitQuery();
                            },
                          )
                        : null,
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: _openFilterSheet,
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: const Text('筛选'),
              ),
            ],
          ),
        ),
        _buildActiveFiltersStrip(),
        Expanded(child: _buildResultsBody()),
      ],
    );

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: const Text('Hanime1 搜索')),
      body: body,
    );
  }

  Widget _buildActiveFiltersStrip() {
    final chips = <Widget>[];
    if (_params.genre != null) {
      chips.add(
        InputChip(
          label: Text(_params.genre!),
          onDeleted: () {
            setState(() => _params = _params.copyWith(clearGenre: true));
            _fetchFirstPage();
          },
        ),
      );
    }
    if (_params.sort != null) {
      chips.add(Chip(label: Text(_params.sort!)));
    }
    if (_params.duration != null) {
      chips.add(
        InputChip(
          label: Text(_params.duration!),
          onDeleted: () {
            setState(() => _params = _params.copyWith(clearDuration: true));
            _fetchFirstPage();
          },
        ),
      );
    }
    if (_params.date != null) {
      chips.add(
        InputChip(
          label: Text(_params.date!),
          onDeleted: () {
            setState(() => _params = _params.copyWith(clearDate: true));
            _fetchFirstPage();
          },
        ),
      );
    }
    for (final tag in _params.tags) {
      chips.add(
        InputChip(
          label: Text('#$tag'),
          onDeleted: () {
            final next = Set<String>.from(_params.tags)..remove(tag);
            setState(() => _params = _params.copyWith(tags: next));
            _fetchFirstPage();
          },
        ),
      );
    }
    if (chips.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: chips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (_, i) => chips[i],
      ),
    );
  }

  Widget _buildResultsBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _fetchFirstPage, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_videos.isEmpty) {
      return RefreshIndicator(
        onRefresh: _fetchFirstPage,
        child: ListView(
          children: const [
            SizedBox(height: 120),
            Center(child: Text('未找到匹配视频，尝试调整关键词或筛选条件')),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return Obx(() {
          final isSimplified = _videos.first.isSimplified;
          final crossAxisCount = TabletLayoutUtils.gridColumnCount(
            constraints.maxWidth,
            isPortraitCard: isSimplified,
          );
          final childAspectRatio = isSimplified ? 0.56 : 0.94;
          final isTablet = TabletLayoutUtils.isTabletLayout(
            constraints.maxWidth,
          );

          return RefreshIndicator(
            onRefresh: _fetchFirstPage,
            child: GridView.builder(
              controller: _scrollController,
              padding: EdgeInsets.fromLTRB(
                isTablet ? 16 : 12,
                8,
                isTablet ? 16 : 12,
                isTablet ? 40 : 96,
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: isTablet ? 12 : 10,
                crossAxisSpacing: isTablet ? 12 : 10,
                childAspectRatio: childAspectRatio,
              ),
              itemCount: _videos.length + (_loadingMore ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= _videos.length) {
                  return const Center(child: CircularProgressIndicator());
                }
                return HanimeVideoCardWidget(video: _videos[index]);
              },
            ),
          );
        });
      },
    );
  }
}
