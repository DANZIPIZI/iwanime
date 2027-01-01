import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_models.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_service.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/pages/shared_library/shared_library_page.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/ui/widgets/global_zone_switcher_pill.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// JMComicX 完整功能壳层（发现 / 排行 / 搜索 / 我的 / 共同收藏）
/// 底部导航栏保留「共同收藏」，顶部保留全局站点切换与线路/图源测速，
/// 不包含任何 GitHub 更新检查或发布外链。
class JmcomicShellPage extends StatefulWidget {
  const JmcomicShellPage({super.key});

  /// 平板左侧 NavigationRail 与本页底部 Tab 的同步通道
  static final RxInt currentTabIndex = 0.obs;
  static void Function(int index)? onExternalTabSelect;
  static void Function(String query)? onExternalSearchTrigger;

  static void selectTabFromRail(int index) {
    final clamped = index.clamp(0, 4);
    currentTabIndex.value = clamped;
    onExternalTabSelect?.call(clamped);
  }

  /// 从详情页点击作者/标签时，切回搜索页并自动发起搜索
  static void openSearchWithQuery(String query) {
    final q = query.trim();
    if (q.isEmpty) return;
    currentTabIndex.value = 2;
    onExternalTabSelect?.call(2);
    onExternalSearchTrigger?.call(q);
  }

  @override
  State<JmcomicShellPage> createState() => _JmcomicShellPageState();
}

class _JmcomicShellPageState extends State<JmcomicShellPage> {
  final JmcomicService _jm = JmcomicService.to;
  final GlobalKey<_JmSearchTabState> _searchKey = GlobalKey();
  int _tabIndex = 0;
  int _reloadNonce = 0;

  @override
  void initState() {
    super.initState();
    _tabIndex = JmcomicShellPage.currentTabIndex.value.clamp(0, 4);
    JmcomicShellPage.onExternalTabSelect = (idx) {
      if (mounted && _tabIndex != idx) {
        setState(() => _tabIndex = idx);
      }
    };
    JmcomicShellPage.onExternalSearchTrigger = (q) {
      if (!mounted) return;
      setState(() => _tabIndex = 2);
      JmcomicShellPage.currentTabIndex.value = 2;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _searchKey.currentState?.triggerSearch(q);
      });
    };
  }

  @override
  void dispose() {
    JmcomicShellPage.onExternalTabSelect = null;
    JmcomicShellPage.onExternalSearchTrigger = null;
    super.dispose();
  }

  void _setTab(int idx) {
    setState(() => _tabIndex = idx);
    JmcomicShellPage.currentTabIndex.value = idx;
  }

  Future<void> _openRouteSheet() async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => const _JmRouteAndCacheSheet(),
    );
    if (changed == true && mounted) {
      setState(() => _reloadNonce++);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isWide = TabletLayoutUtils.isTabletLayout(
      MediaQuery.sizeOf(context).width,
    );

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: const GlobalZoneSwitcherPill(),
        actions: [
          IconButton(
            tooltip: '线路与图源测速',
            icon: const Icon(Icons.speed_rounded, size: 22),
            onPressed: _openRouteSheet,
          ),
          IconButton(
            tooltip: '刷新当前内容',
            icon: const Icon(Icons.refresh_rounded, size: 22),
            onPressed: () {
              _jm.ensureBootstrapped(force: true);
              setState(() => _reloadNonce++);
            },
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _JmDiscoverTab(key: ValueKey('jm_disc_$_reloadNonce')),
          _JmRankingTab(key: ValueKey('jm_rank_$_reloadNonce')),
          _JmSearchTab(key: _searchKey),
          _JmAccountTab(key: ValueKey('jm_me_$_reloadNonce')),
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
                  label: '排行',
                ),
                NavigationDestination(
                  icon: Icon(Icons.search_outlined),
                  selectedIcon: Icon(Icons.search_rounded),
                  label: '搜索',
                ),
                NavigationDestination(
                  icon: Icon(Icons.person_outline_rounded),
                  selectedIcon: Icon(Icons.person_rounded),
                  label: '我的',
                ),
                NavigationDestination(
                  icon: Icon(Icons.star_outline_rounded),
                  selectedIcon: Icon(Icons.star_rounded),
                  label: '共同收藏',
                ),
              ],
            ),
    );
  }
}

// =============================================================================
// 1. 发现 Tab：推荐 (/promote) / 分类筛选 (/categories/filter) / 每周必看 (/week)
// =============================================================================

class _JmDiscoverTab extends StatefulWidget {
  const _JmDiscoverTab({super.key});

  @override
  State<_JmDiscoverTab> createState() => _JmDiscoverTabState();
}

class _JmDiscoverTabState extends State<_JmDiscoverTab>
    with AutomaticKeepAliveClientMixin {
  int _mode = 0; // 0 = 推荐, 1 = 分类, 2 = 每周必看

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('精选推荐')),
                  ButtonSegment(value: 1, label: Text('全部分类')),
                  ButtonSegment(value: 2, label: Text('每周必看')),
                ],
                selected: {_mode},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => _mode = s.first),
              ),
            ),
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _mode,
            children: const [
              _JmPromoteView(),
              _JmCategoryFilterView(),
              _JmWeeklyView(),
            ],
          ),
        ),
      ],
    );
  }
}

class _JmPromoteView extends StatefulWidget {
  const _JmPromoteView();

  @override
  State<_JmPromoteView> createState() => _JmPromoteViewState();
}

class _JmPromoteViewState extends State<_JmPromoteView>
    with AutomaticKeepAliveClientMixin {
  List<JmPromoteSection> _sections = const [];
  bool _loading = true;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await JmcomicService.to.fetchPromoteSections();
      if (!mounted) return;
      setState(() {
        _sections = list;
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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading && _sections.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _sections.isEmpty) {
      return _JmErrorState(error: _error!, onRetry: _load);
    }
    if (_sections.isEmpty) {
      return _JmEmptyState(label: '暂无推荐内容', onRetry: _load);
    }

    final theme = Theme.of(context);
    final isTablet = TabletLayoutUtils.isTabletLayout(
      MediaQuery.sizeOf(context).width,
    );
    final double cardWidth = isTablet ? 160 : 136;
    final double carouselHeight = isTablet ? 264 : 228;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: _sections.length,
        itemBuilder: (_, idx) {
          final sec = _sections[idx];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                child: Row(
                  children: [
                    Container(
                      width: 4,
                      height: 16,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        sec.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      '${sec.albums.length} 本',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: carouselHeight,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  scrollDirection: Axis.horizontal,
                  itemCount: sec.albums.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (_, i) => SizedBox(
                    width: cardWidth,
                    child: _JmAlbumCard(album: sec.albums[i]),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _JmCategoryFilterView extends StatefulWidget {
  const _JmCategoryFilterView();

  @override
  State<_JmCategoryFilterView> createState() => _JmCategoryFilterViewState();
}

class _JmCategoryFilterViewState extends State<_JmCategoryFilterView>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scroll = ScrollController();
  final List<JmAlbumSummary> _albums = [];
  String _category = '0';
  String _order = 'mr';
  String _time = 'a';
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasNext = true;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load(refresh: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || _loadingMore || !_hasNext || !_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 420) {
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
      setState(() => _loadingMore = true);
    }
    final reqPage = refresh ? 1 : _page + 1;
    final reqCat = _category;
    final reqOrder = _order;
    final reqTime = _time;
    try {
      final list = await JmcomicService.to.fetchCategoriesFilter(
        category: reqCat,
        order: reqOrder,
        time: reqTime,
        page: reqPage,
      );
      if (!mounted ||
          reqCat != _category ||
          reqOrder != _order ||
          reqTime != _time) {
        return;
      }
      setState(() {
        if (refresh) {
          _albums
            ..clear()
            ..addAll(list);
        } else {
          final seen = _albums.map((e) => e.id).toSet();
          for (final a in list) {
            if (seen.add(a.id)) _albums.add(a);
          }
        }
        _page = reqPage;
        _hasNext = list.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      children: [
        SizedBox(
          height: 40,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            scrollDirection: Axis.horizontal,
            itemCount: JmcomicService.categories.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, idx) {
              final c = JmcomicService.categories[idx];
              return ChoiceChip(
                label: Text(c.label),
                visualDensity: VisualDensity.compact,
                selected: _category == c.code,
                onSelected: (_) {
                  if (_category == c.code) return;
                  setState(() => _category = c.code);
                  _load(refresh: true);
                },
              );
            },
          ),
        ),
        SizedBox(
          height: 38,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            scrollDirection: Axis.horizontal,
            children: [
              for (final o in JmcomicService.sortOptions) ...[
                FilterChip(
                  label: Text(o.label),
                  visualDensity: VisualDensity.compact,
                  selected: _order == o.code,
                  onSelected: (_) {
                    if (_order == o.code) return;
                    setState(() => _order = o.code);
                    _load(refresh: true);
                  },
                ),
                const SizedBox(width: 6),
              ],
              const VerticalDivider(width: 12, indent: 8, endIndent: 8),
              for (final t in JmcomicService.timeOptions) ...[
                FilterChip(
                  label: Text(t.label),
                  visualDensity: VisualDensity.compact,
                  selected: _time == t.code,
                  onSelected: (_) {
                    if (_time == t.code) return;
                    setState(() => _time = t.code);
                    _load(refresh: true);
                  },
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: _loading && _albums.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _albums.isEmpty
              ? _JmErrorState(
                  error: _error!,
                  onRetry: () => _load(refresh: true),
                )
              : _albums.isEmpty
              ? _JmEmptyState(
                  label: '该分类下暂无漫画',
                  onRetry: () => _load(refresh: true),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(refresh: true),
                  child: _JmAlbumGrid(
                    scrollController: _scroll,
                    albums: _albums,
                    loadingMore: _loadingMore,
                  ),
                ),
        ),
      ],
    );
  }
}

class _JmWeeklyView extends StatefulWidget {
  const _JmWeeklyView();

  @override
  State<_JmWeeklyView> createState() => _JmWeeklyViewState();
}

class _JmWeeklyViewState extends State<_JmWeeklyView>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scroll = ScrollController();
  JmWeekInfo? _weekInfo;
  String? _selectedCatId;
  String? _selectedTypeId;
  final List<JmAlbumSummary> _albums = [];
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasNext = true;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _initWeek();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || _loadingMore || !_hasNext || !_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 420) {
      _loadAlbums(refresh: false);
    }
  }

  Future<void> _initWeek() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await JmcomicService.to.fetchWeekInfo();
      if (!mounted) return;
      _weekInfo = info;
      _selectedCatId = info.categories.isNotEmpty
          ? info.categories.first.id
          : null;
      _selectedTypeId = info.types.isNotEmpty ? info.types.first.id : '0';
      if (_selectedCatId == null) {
        setState(() => _loading = false);
        return;
      }
      await _loadAlbums(refresh: true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _loadAlbums({required bool refresh}) async {
    final catId = _selectedCatId;
    final typeId = _selectedTypeId ?? '0';
    if (catId == null) return;
    if (refresh) {
      setState(() {
        _loading = true;
        _error = null;
        _page = 1;
        _hasNext = true;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    final reqPage = refresh ? 1 : _page + 1;
    try {
      final list = await JmcomicService.to.fetchWeekFilter(
        categoryId: catId,
        typeId: typeId,
        page: reqPage,
      );
      if (!mounted || catId != _selectedCatId || typeId != _selectedTypeId) {
        return;
      }
      setState(() {
        if (refresh) {
          _albums
            ..clear()
            ..addAll(list);
        } else {
          final seen = _albums.map((e) => e.id).toSet();
          for (final a in list) {
            if (seen.add(a.id)) _albums.add(a);
          }
        }
        _page = reqPage;
        _hasNext = list.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final info = _weekInfo;
    return Column(
      children: [
        if (info != null && info.categories.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _selectedCatId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(),
                      labelText: '期数',
                    ),
                    items: info.categories
                        .map(
                          (c) => DropdownMenuItem(
                            value: c.id,
                            child: Text(
                              c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: (v) {
                      if (v == null || v == _selectedCatId) return;
                      setState(() => _selectedCatId = v);
                      _loadAlbums(refresh: true);
                    },
                  ),
                ),
                if (info.types.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _selectedTypeId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        border: OutlineInputBorder(),
                        labelText: '榜单类型',
                      ),
                      items: info.types
                          .map(
                            (t) => DropdownMenuItem(
                              value: t.id,
                              child: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(growable: false),
                      onChanged: (v) {
                        if (v == null || v == _selectedTypeId) return;
                        setState(() => _selectedTypeId = v);
                        _loadAlbums(refresh: true);
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
        Expanded(
          child: _loading && _albums.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _albums.isEmpty
              ? _JmErrorState(error: _error!, onRetry: _initWeek)
              : _albums.isEmpty
              ? _JmEmptyState(label: '暂无每周必看数据', onRetry: _initWeek)
              : RefreshIndicator(
                  onRefresh: () => _loadAlbums(refresh: true),
                  child: _JmAlbumGrid(
                    scrollController: _scroll,
                    albums: _albums,
                    loadingMore: _loadingMore,
                  ),
                ),
        ),
      ],
    );
  }
}

// =============================================================================
// 2. 排行榜 Tab（日榜 / 周榜 / 月榜 / 总观看榜 / 最多收藏 / 高分榜）
// =============================================================================

class _JmRankingTab extends StatefulWidget {
  const _JmRankingTab({super.key});

  @override
  State<_JmRankingTab> createState() => _JmRankingTabState();
}

class _JmRankingTabState extends State<_JmRankingTab>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scroll = ScrollController();
  final List<JmAlbumSummary> _albums = [];
  String _order = JmcomicService.rankingTabs.first.code;
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasNext = true;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load(refresh: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || _loadingMore || !_hasNext || !_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 420) {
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
      setState(() => _loadingMore = true);
    }
    final reqOrder = _order;
    final reqPage = refresh ? 1 : _page + 1;
    try {
      final list = await JmcomicService.to.fetchCategoriesFilter(
        category: '0',
        order: reqOrder,
        time: 'a',
        page: reqPage,
      );
      if (!mounted || reqOrder != _order) return;
      setState(() {
        if (refresh) {
          _albums
            ..clear()
            ..addAll(list);
        } else {
          final seen = _albums.map((e) => e.id).toSet();
          for (final a in list) {
            if (seen.add(a.id)) _albums.add(a);
          }
        }
        _page = reqPage;
        _hasNext = list.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      children: [
        SizedBox(
          height: 46,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            scrollDirection: Axis.horizontal,
            itemCount: JmcomicService.rankingTabs.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (_, idx) {
              final tab = JmcomicService.rankingTabs[idx];
              return ChoiceChip(
                label: Text(tab.label),
                visualDensity: VisualDensity.compact,
                selected: _order == tab.code,
                onSelected: (_) {
                  if (_order == tab.code) return;
                  setState(() {
                    _order = tab.code;
                    _albums.clear();
                  });
                  _load(refresh: true);
                },
              );
            },
          ),
        ),
        Expanded(
          child: _loading && _albums.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _albums.isEmpty
              ? _JmErrorState(
                  error: _error!,
                  onRetry: () => _load(refresh: true),
                )
              : _albums.isEmpty
              ? _JmEmptyState(
                  label: '暂无榜单数据',
                  onRetry: () => _load(refresh: true),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(refresh: true),
                  child: _JmAlbumGrid(
                    scrollController: _scroll,
                    albums: _albums,
                    showRankBadges: true,
                    loadingMore: _loadingMore,
                  ),
                ),
        ),
      ],
    );
  }
}

// =============================================================================
// 3. 搜索 Tab（车号直达、标签/作者/标题、排序与时间筛选、持久化历史）
// =============================================================================

class _JmSearchTab extends StatefulWidget {
  const _JmSearchTab({super.key});

  @override
  State<_JmSearchTab> createState() => _JmSearchTabState();
}

class _JmSearchTabState extends State<_JmSearchTab>
    with AutomaticKeepAliveClientMixin {
  final JmcomicService _jm = JmcomicService.to;
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  final List<JmAlbumSummary> _albums = [];
  String _query = '';
  String _order = 'mr';
  String _time = 'a';
  int _page = 1;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasNext = false;
  Object? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void triggerSearch(String q) {
    _input.text = q;
    _runSearch(refresh: true);
  }

  void _onScroll() {
    if (_loading || _loadingMore || !_hasNext || _query.isEmpty) return;
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 420) {
      _runSearch(refresh: false);
    }
  }

  Future<void> _runSearch({required bool refresh}) async {
    final q = _input.text.trim();
    if (q.isEmpty) return;
    if (refresh) {
      FocusScope.of(context).unfocus();
      setState(() {
        _query = q;
        _loading = true;
        _error = null;
        _page = 1;
        _hasNext = true;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    final reqPage = refresh ? 1 : _page + 1;
    try {
      final res = await _jm.search(
        query: _query,
        page: reqPage,
        order: _order,
        time: _time,
      );
      if (!mounted) return;
      setState(() {
        if (refresh) {
          _albums
            ..clear()
            ..addAll(res.albums);
        } else {
          final seen = _albums.map((e) => e.id).toSet();
          for (final a in res.albums) {
            if (seen.add(a.id)) _albums.add(a);
          }
        }
        _page = reqPage;
        _hasNext = res.redirectAlbumId == null && res.albums.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
      if (refresh && res.redirectAlbumId != null) {
        NaviService.navigateToJmcomicAlbumPage(
          res.redirectAlbumId!,
          preview: res.albums.isNotEmpty ? res.albums.first : null,
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: TextField(
            controller: _input,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _runSearch(refresh: true),
            decoration: InputDecoration(
              hintText: '搜索标题 / 作者 / 标签 / JM 车号（如 422866）...',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_input.text.isNotEmpty || _query.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () {
                        _input.clear();
                        setState(() {
                          _query = '';
                          _albums.clear();
                          _error = null;
                        });
                      },
                    ),
                  IconButton(
                    icon: const Icon(Icons.arrow_forward_rounded),
                    onPressed: () => _runSearch(refresh: true),
                  ),
                ],
              ),
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
              ),
            ),
          ),
        ),
        SizedBox(
          height: 36,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            scrollDirection: Axis.horizontal,
            children: [
              for (final o in JmcomicService.sortOptions) ...[
                ChoiceChip(
                  label: Text(o.label),
                  visualDensity: VisualDensity.compact,
                  selected: _order == o.code,
                  onSelected: (_) {
                    if (_order == o.code) return;
                    setState(() => _order = o.code);
                    if (_query.isNotEmpty) _runSearch(refresh: true);
                  },
                ),
                const SizedBox(width: 6),
              ],
              const VerticalDivider(width: 12, indent: 8, endIndent: 8),
              for (final t in JmcomicService.timeOptions) ...[
                ChoiceChip(
                  label: Text(t.label),
                  visualDensity: VisualDensity.compact,
                  selected: _time == t.code,
                  onSelected: (_) {
                    if (_time == t.code) return;
                    setState(() => _time = t.code);
                    if (_query.isNotEmpty) _runSearch(refresh: true);
                  },
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: _loading && _albums.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _albums.isEmpty
              ? _JmErrorState(
                  error: _error!,
                  onRetry: () => _runSearch(refresh: true),
                )
              : _query.isEmpty
              ? _buildHistoryPanel(theme)
              : _albums.isEmpty
              ? _JmEmptyState(
                  label: '未找到“$_query”的相关漫画',
                  onRetry: () => _runSearch(refresh: true),
                )
              : _JmAlbumGrid(
                  scrollController: _scroll,
                  albums: _albums,
                  loadingMore: _loadingMore,
                ),
        ),
      ],
    );
  }

  Widget _buildHistoryPanel(ThemeData theme) {
    return Obx(() {
      final hist = _jm.searchHistory;
      if (hist.isEmpty) {
        return Center(
          child: Text(
            '支持直接输入 JM 数字车号跳转详情',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        );
      }
      return ListView(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
        children: [
          Row(
            children: [
              Text(
                '搜索历史',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: _jm.clearSearchHistory,
                child: const Text('清空'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in hist)
                InputChip(
                  label: Text(item),
                  onPressed: () => triggerSearch(item),
                  onDeleted: () => _jm.removeSearchHistoryItem(item),
                ),
            ],
          ),
        ],
      );
    });
  }
}

// =============================================================================
// 4. 我的 Tab：JM 账号登录 / 个人资料 / 每日签到 / 原站收藏夹 / 观看历史 / 本地进度 / 离线下载
// =============================================================================

class _JmAccountTab extends StatefulWidget {
  const _JmAccountTab({super.key});

  @override
  State<_JmAccountTab> createState() => _JmAccountTabState();
}

class _JmAccountTabState extends State<_JmAccountTab>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  final JmcomicService _jm = JmcomicService.to;
  late final TabController _subTab;

  JmDailyCheckInfo? _dailyInfo;
  bool _checkingIn = false;

  // 原站收藏状态
  List<JmFavoriteFolder> _folders = const [
    JmFavoriteFolder(id: '0', name: '全部收藏'),
  ];
  String _folderId = '0';
  String _favOrder = 'mr';
  List<JmAlbumSummary> _favAlbums = const [];
  bool _favLoading = false;
  Object? _favError;

  // 原站观看历史状态
  List<JmAlbumSummary> _watchHistory = const [];
  bool _histLoading = false;
  Object? _histError;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _subTab = TabController(length: 4, vsync: this);
    if (_jm.isLoggedIn) {
      _refreshAccountData();
    }
  }

  @override
  void dispose() {
    _subTab.dispose();
    super.dispose();
  }

  Future<void> _refreshAccountData() async {
    if (!_jm.isLoggedIn) return;
    await Future.wait([
      _loadDaily(),
      _loadNativeFavorites(),
      _loadWatchHistory(),
    ]);
  }

  Future<void> _loadDaily() async {
    try {
      final info = await _jm.fetchDailyInfo();
      if (mounted) setState(() => _dailyInfo = info);
    } catch (_) {}
  }

  Future<void> _doDailyCheck() async {
    final id = _dailyInfo?.dailyId;
    if (id == null || id.isEmpty || _checkingIn) return;
    setState(() => _checkingIn = true);
    try {
      final msg = await _jm.performDailyCheck(id);
      showAppToast(msg, type: AppToastType.success);
      await _loadDaily();
    } catch (e) {
      showAppToast('$e', type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _checkingIn = false);
    }
  }

  Future<void> _loadNativeFavorites() async {
    if (!_jm.isLoggedIn) return;
    setState(() {
      _favLoading = true;
      _favError = null;
    });
    try {
      final res = await _jm.fetchNativeFavorites(
        page: 1,
        order: _favOrder,
        folderId: _folderId,
      );
      if (!mounted) return;
      setState(() {
        _favAlbums = res.albums;
        if (res.folders.isNotEmpty) _folders = res.folders;
        _favLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _favError = e;
        _favLoading = false;
      });
    }
  }

  Future<void> _loadWatchHistory() async {
    if (!_jm.isLoggedIn) return;
    setState(() {
      _histLoading = true;
      _histError = null;
    });
    try {
      final list = await _jm.fetchWatchHistory(page: 1);
      if (!mounted) return;
      setState(() {
        _watchHistory = list;
        _histLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _histError = e;
        _histLoading = false;
      });
    }
  }

  Future<void> _showLoginDialog() async {
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    bool submitting = false;
    String? errText;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('登录 JMComic 账号'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: userCtrl,
                decoration: const InputDecoration(
                  labelText: '用户名',
                  prefixIcon: Icon(Icons.person_outline),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: passCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '密码',
                  prefixIcon: Icon(Icons.lock_outline),
                ),
              ),
              if (errText != null) ...[
                const SizedBox(height: 10),
                Text(
                  errText!,
                  style: TextStyle(
                    color: Theme.of(ctx).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: submitting
                  ? null
                  : () async {
                      if (userCtrl.text.trim().isEmpty ||
                          passCtrl.text.isEmpty) {
                        setS(() => errText = '请输入账号和密码');
                        return;
                      }
                      setS(() {
                        submitting = true;
                        errText = null;
                      });
                      try {
                        await _jm.login(userCtrl.text.trim(), passCtrl.text);
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        setS(() {
                          submitting = false;
                          errText = e.toString().replaceFirst('Exception: ', '');
                        });
                      }
                    },
              child: submitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('登录'),
            ),
          ],
        ),
      ),
    );
    userCtrl.dispose();
    passCtrl.dispose();
    if (ok == true) {
      showAppToast('登录成功', type: AppToastType.success);
      await _refreshAccountData();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    return Column(
      children: [
        Obx(() => _buildProfileHeader(theme)),
        TabBar(
          controller: _subTab,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: const [
            Tab(text: '原站收藏'),
            Tab(text: '观看历史'),
            Tab(text: '本地进度'),
            Tab(text: '离线缓存'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _subTab,
            children: [
              _buildNativeFavoritesView(theme),
              _buildWatchHistoryView(theme),
              _buildLocalProgressView(theme),
              _buildOfflineView(theme),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildProfileHeader(ThemeData theme) {
    final profile = _jm.userProfile.value;
    if (!_jm.isLoggedIn || profile == null) {
      return Card(
        margin: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        elevation: 0,
        color: theme.colorScheme.surfaceContainerLow,
        child: ListTile(
          leading: CircleAvatar(
            backgroundColor: theme.colorScheme.primaryContainer,
            child: Icon(
              Icons.person_outline_rounded,
              color: theme.colorScheme.onPrimaryContainer,
            ),
          ),
          title: const Text('登录 JMComic 原站账号'),
          subtitle: const Text('同步原站收藏夹、观看历史、每日签到、喜欢与发表评论'),
          trailing: FilledButton(
            onPressed: _showLoginDialog,
            child: const Text('登录'),
          ),
        ),
      );
    }

    final daily = _dailyInfo;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: Text(
                    profile.username.isNotEmpty
                        ? profile.username[0].toUpperCase()
                        : 'J',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              profile.username,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (profile.level != null) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'Lv.${profile.level}${profile.levelName != null ? ' ${profile.levelName}' : ''}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (profile.uid != null) 'UID ${profile.uid}',
                          if (profile.coin != null) 'JCoin ${profile.coin}',
                          if (profile.favCount != null)
                            '收藏 ${profile.favCount}/${profile.maxFavCount ?? '-'}',
                        ].join(' · '),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '退出登录',
                  icon: const Icon(Icons.logout_rounded, size: 20),
                  onPressed: () {
                    _jm.logout();
                    setState(() {
                      _dailyInfo = null;
                      _favAlbums = const [];
                      _watchHistory = const [];
                    });
                    showAppToast('已退出 JM 账号');
                  },
                ),
              ],
            ),
            if (daily != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer.withValues(
                    alpha: 0.55,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.event_available_rounded,
                      size: 18,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${daily.eventName}${daily.progressText.isNotEmpty ? ' · ${daily.progressText}' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    FilledButton.tonal(
                      onPressed:
                          (daily.dailyId != null && !_checkingIn)
                              ? _doDailyCheck
                              : null,
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: Text(_checkingIn ? '签到中...' : '每日签到'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNativeFavoritesView(ThemeData theme) {
    return Obx(() {
      if (!_jm.isLoggedIn) {
        return Center(
          child: FilledButton.tonal(
            onPressed: _showLoginDialog,
            child: const Text('登录后查看 JM 原站收藏夹'),
          ),
        );
      }
      return Column(
        children: [
          SizedBox(
            height: 44,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              scrollDirection: Axis.horizontal,
              children: [
                for (final f in _folders) ...[
                  ChoiceChip(
                    label: Text(f.name),
                    visualDensity: VisualDensity.compact,
                    selected: _folderId == f.id,
                    onSelected: (_) {
                      setState(() => _folderId = f.id);
                      _loadNativeFavorites();
                    },
                  ),
                  const SizedBox(width: 6),
                ],
                const VerticalDivider(width: 12, indent: 8, endIndent: 8),
                ChoiceChip(
                  label: const Text('按收藏时间'),
                  visualDensity: VisualDensity.compact,
                  selected: _favOrder == 'mr',
                  onSelected: (_) {
                    setState(() => _favOrder = 'mr');
                    _loadNativeFavorites();
                  },
                ),
                const SizedBox(width: 6),
                ChoiceChip(
                  label: const Text('按更新时间'),
                  visualDensity: VisualDensity.compact,
                  selected: _favOrder == 'mp',
                  onSelected: (_) {
                    setState(() => _favOrder = 'mp');
                    _loadNativeFavorites();
                  },
                ),
              ],
            ),
          ),
          Expanded(
            child: _favLoading && _favAlbums.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : _favError != null && _favAlbums.isEmpty
                ? _JmErrorState(
                    error: _favError!,
                    onRetry: _loadNativeFavorites,
                  )
                : _favAlbums.isEmpty
                ? _JmEmptyState(
                    label: '该收藏夹暂无漫画',
                    onRetry: _loadNativeFavorites,
                  )
                : RefreshIndicator(
                    onRefresh: _loadNativeFavorites,
                    child: _JmAlbumGrid(albums: _favAlbums),
                  ),
          ),
        ],
      );
    });
  }

  Widget _buildWatchHistoryView(ThemeData theme) {
    return Obx(() {
      if (!_jm.isLoggedIn) {
        return Center(
          child: FilledButton.tonal(
            onPressed: _showLoginDialog,
            child: const Text('登录后查看 JM 原站观看历史'),
          ),
        );
      }
      if (_histLoading && _watchHistory.isEmpty) {
        return const Center(child: CircularProgressIndicator());
      }
      if (_histError != null && _watchHistory.isEmpty) {
        return _JmErrorState(error: _histError!, onRetry: _loadWatchHistory);
      }
      if (_watchHistory.isEmpty) {
        return _JmEmptyState(label: '暂无原站观看历史', onRetry: _loadWatchHistory);
      }
      return RefreshIndicator(
        onRefresh: _loadWatchHistory,
        child: LayoutBuilder(
          builder: (_, constraints) {
            final twoCols = constraints.maxWidth >= 700;
            Widget buildItem(int idx) {
              final a = _watchHistory[idx];
              return Card(
                elevation: 0,
                margin: EdgeInsets.zero,
                color: theme.colorScheme.surfaceContainerLow,
                child: Center(
                  child: ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: CachedNetworkImage(
                        cacheManager: SiteImageCacheManager.instance,
                        imageUrl: a.coverUrl,
                        httpHeaders: _jm.imageHeaders,
                        memCacheWidth: 160,
                        width: 48,
                        height: 64,
                        fit: BoxFit.cover,
                        errorWidget: (_, _, _) => const Icon(Icons.menu_book),
                      ),
                    ),
                    title: Text(
                      a.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      'JM${a.id}${a.author != null ? ' · ${a.author}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: '移除记录',
                      icon: const Icon(Icons.delete_outline_rounded, size: 20),
                      onPressed: () async {
                        try {
                          await _jm.deleteWatchHistory(a.id);
                          if (mounted) {
                            setState(
                              () => _watchHistory.removeWhere(
                                (e) => e.id == a.id,
                              ),
                            );
                          }
                          showAppToast('已移除观看记录');
                        } catch (e) {
                          showAppToast('$e', type: AppToastType.error);
                        }
                      },
                    ),
                    onTap: () => NaviService.navigateToJmcomicAlbumPage(
                      a.id,
                      preview: a,
                    ),
                  ),
                ),
              );
            }

            if (twoCols) {
              return GridView.builder(
                padding: const EdgeInsets.all(12),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisExtent: 86,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 10,
                ),
                itemCount: _watchHistory.length,
                itemBuilder: (_, idx) => buildItem(idx),
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: _watchHistory.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, idx) => buildItem(idx),
            );
          },
        ),
      );
    });
  }

  Widget _buildLocalProgressView(ThemeData theme) {
    return Obx(() {
      final list = _jm.readingProgress.values.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (list.isEmpty) {
        return const Center(child: Text('暂无本地阅读进度'));
      }
      return LayoutBuilder(
        builder: (_, constraints) {
          final twoCols = constraints.maxWidth >= 700;
          Widget buildItem(int idx) {
            final p = list[idx];
            return Card(
              elevation: 0,
              margin: EdgeInsets.zero,
              color: theme.colorScheme.surfaceContainerLow,
              child: Center(
                child: ListTile(
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: CachedNetworkImage(
                      cacheManager: SiteImageCacheManager.instance,
                      imageUrl: p.coverUrl,
                      httpHeaders: _jm.imageHeaders,
                      memCacheWidth: 160,
                      width: 48,
                      height: 64,
                      fit: BoxFit.cover,
                      errorWidget: (_, _, _) => const Icon(Icons.menu_book),
                    ),
                  ),
                  title: Text(
                    p.albumTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${p.chapterTitle} · 第 ${p.pageIndex + 1}/${p.totalPages > 0 ? p.totalPages : '?'} 页',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: () => NaviService.navigateToJmcomicReaderPage(
                      albumId: p.albumId,
                      chapterId: p.chapterId,
                      albumTitle: p.albumTitle,
                      coverUrl: p.coverUrl,
                      initialPage: p.pageIndex,
                    ),
                    child: const Text('续读'),
                  ),
                  onTap: () => NaviService.navigateToJmcomicAlbumPage(p.albumId),
                ),
              ),
            );
          }

          if (twoCols) {
            return GridView.builder(
              padding: const EdgeInsets.all(12),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisExtent: 86,
                mainAxisSpacing: 8,
                crossAxisSpacing: 10,
              ),
              itemCount: list.length,
              itemBuilder: (_, idx) => buildItem(idx),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.all(12),
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, idx) => buildItem(idx),
          );
        },
      );
    });
  }

  Widget _buildOfflineView(ThemeData theme) {
    return Obx(() {
      final list = _jm.offlineChapters.values.toList()
        ..sort((a, b) => b.savedAt.compareTo(a.savedAt));
      if (list.isEmpty) {
        return const Center(
          child: Text('暂无离线缓存章节\n在漫画详情页点击章节右侧下载图标即可离线缓存'),
        );
      }
      return LayoutBuilder(
        builder: (_, constraints) {
          final twoCols = constraints.maxWidth >= 700;
          Widget buildItem(int idx) {
            final rec = list[idx];
            return Card(
              elevation: 0,
              margin: EdgeInsets.zero,
              color: theme.colorScheme.surfaceContainerLow,
              child: Center(
                child: ListTile(
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: CachedNetworkImage(
                      cacheManager: SiteImageCacheManager.instance,
                      imageUrl: rec.coverUrl,
                      httpHeaders: _jm.imageHeaders,
                      memCacheWidth: 160,
                      width: 48,
                      height: 64,
                      fit: BoxFit.cover,
                      errorWidget: (_, _, _) => const Icon(Icons.offline_pin),
                    ),
                  ),
                  title: Text(
                    rec.albumTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${rec.chapterTitle} · 已缓存 ${rec.filePaths.length} 页',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton.tonal(
                        onPressed: () => NaviService.navigateToJmcomicReaderPage(
                          albumId: rec.albumId,
                          chapterId: rec.chapterId,
                          albumTitle: rec.albumTitle,
                          coverUrl: rec.coverUrl,
                          offlineRecord: rec,
                        ),
                        child: const Text('离线读'),
                      ),
                      IconButton(
                        tooltip: '删除缓存',
                        icon: const Icon(Icons.delete_outline_rounded, size: 20),
                        onPressed: () async {
                          await _jm.deleteOfflineChapter(rec.key);
                          showAppToast('已删除离线缓存');
                        },
                      ),
                    ],
                  ),
                  onTap: () =>
                      NaviService.navigateToJmcomicAlbumPage(rec.albumId),
                ),
              ),
            );
          }

          if (twoCols) {
            return GridView.builder(
              padding: const EdgeInsets.all(12),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisExtent: 86,
                mainAxisSpacing: 8,
                crossAxisSpacing: 10,
              ),
              itemCount: list.length,
              itemBuilder: (_, idx) => buildItem(idx),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.all(12),
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, idx) => buildItem(idx),
          );
        },
      );
    });
  }
}

// =============================================================================
// 5. 线路与图源测速 & 图片缓存清理弹窗（零更新外链）
// =============================================================================

class _JmRouteAndCacheSheet extends StatefulWidget {
  const _JmRouteAndCacheSheet();

  @override
  State<_JmRouteAndCacheSheet> createState() => _JmRouteAndCacheSheetState();
}

class _JmRouteAndCacheSheetState extends State<_JmRouteAndCacheSheet> {
  final JmcomicService _jm = JmcomicService.to;
  List<JmHostProbeResult> _apiResults = const [];
  List<JmHostProbeResult> _imgResults = const [];
  bool _probing = false;
  bool _changed = false;

  Future<void> _refreshAndProbe() async {
    setState(() => _probing = true);
    try {
      await _jm.refreshDomains();
      final res = await Future.wait([
        _jm.probeAllApiHosts(),
        _jm.probeAllImageHosts(),
      ]);
      if (!mounted) return;
      setState(() {
        _apiResults = res[0];
        _imgResults = res[1];
        _probing = false;
        _changed = true;
      });
    } catch (_) {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _clearImageCache() async {
    try {
      await SiteImageCacheManager.clearAll();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      showAppToast('已清理图片缓存', type: AppToastType.success);
    } catch (e) {
      showAppToast('清理失败: $e', type: AppToastType.error);
    }
  }

  String _latencyLabel(String host, List<JmHostProbeResult> results) {
    for (final r in results) {
      if (r.host == host) {
        return r.ok ? '${r.latencyMs} ms' : '不可用';
      }
    }
    return '';
  }

  Color _latencyColor(String host, List<JmHostProbeResult> results) {
    for (final r in results) {
      if (r.host == host) {
        if (!r.ok) return Colors.redAccent;
        if ((r.latencyMs ?? 9999) < 800) return Colors.green;
        return Colors.orange;
      }
    }
    return Colors.grey;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      maxChildSize: 0.92,
      builder: (_, scrollCtrl) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
            child: Row(
              children: [
                Text(
                  'JMComic 线路与图源测速',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context, _changed),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _probing ? null : _refreshAndProbe,
                    icon: _probing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.speed_rounded, size: 18),
                    label: Text(_probing ? '测速中...' : '刷新域名并全节点测速'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _clearImageCache,
                  icon: const Icon(Icons.cleaning_services_outlined, size: 17),
                  label: const Text('清图缓存'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1),
          Expanded(
            child: Obx(
              () => ListView(
                controller: scrollCtrl,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                children: [
                  Row(
                    children: [
                      Text(
                        'API 接口线路',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          _jm.setManualApiHost(null);
                          _changed = true;
                          showAppToast('API 线路已恢复自动优选');
                        },
                        child: Text(
                          _jm.manualApiHost.value == null ? '自动优选已开启' : '恢复自动优选',
                        ),
                      ),
                    ],
                  ),
                  for (final host in _jm.apiHosts)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(host.replaceFirst('https://', '')),
                      subtitle: host == _jm.activeApiHost.value
                          ? Text(
                              _jm.manualApiHost.value == host
                                  ? '当前锁定'
                                  : '当前自动生效',
                              style: TextStyle(
                                color: theme.colorScheme.primary,
                                fontSize: 11,
                              ),
                            )
                          : null,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_latencyLabel(host, _apiResults).isNotEmpty)
                            Text(
                              _latencyLabel(host, _apiResults),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _latencyColor(host, _apiResults),
                              ),
                            ),
                          const SizedBox(width: 8),
                          if (host == _jm.activeApiHost.value)
                            Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                        ],
                      ),
                      onTap: () {
                        _jm.setManualApiHost(host);
                        _changed = true;
                        showAppToast('已切换 API 线路: $host');
                      },
                    ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Text(
                        '图片 CDN 分流',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          _jm.setManualImageHost(null);
                          _changed = true;
                          showAppToast('图源已恢复自动优选');
                        },
                        child: Text(
                          _jm.manualImageHost.value == null ? '自动优选已开启' : '恢复自动优选',
                        ),
                      ),
                    ],
                  ),
                  for (final host in _jm.imageHosts)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(host.replaceFirst('https://', '')),
                      subtitle: host == _jm.activeImageHost.value
                          ? Text(
                              _jm.manualImageHost.value == host
                                  ? '当前锁定'
                                  : '当前自动生效',
                              style: TextStyle(
                                color: theme.colorScheme.primary,
                                fontSize: 11,
                              ),
                            )
                          : null,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_latencyLabel(host, _imgResults).isNotEmpty)
                            Text(
                              _latencyLabel(host, _imgResults),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _latencyColor(host, _imgResults),
                              ),
                            ),
                          const SizedBox(width: 8),
                          if (host == _jm.activeImageHost.value)
                            Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                              color: theme.colorScheme.primary,
                            ),
                        ],
                      ),
                      onTap: () {
                        _jm.setManualImageHost(host);
                        _changed = true;
                        showAppToast('已切换图源: $host');
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// 公共简洁卡片网格 / 卡片 / 状态组件
// =============================================================================

class _JmAlbumGrid extends StatelessWidget {
  final ScrollController? scrollController;
  final List<JmAlbumSummary> albums;
  final bool showRankBadges;
  final bool loadingMore;

  const _JmAlbumGrid({
    this.scrollController,
    required this.albums,
    this.showRankBadges = false,
    this.loadingMore = false,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Obx(() {
        final cols = TabletLayoutUtils.gridColumnCount(
          constraints.maxWidth,
          isPortraitCard: true,
        );
        return CustomScrollView(
          controller: scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (_, idx) => RepaintBoundary(
                    child: _JmAlbumCard(
                      album: albums[idx],
                      rankNumber: showRankBadges ? idx + 1 : null,
                    ),
                  ),
                  childCount: albums.length,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 0.65,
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
      }),
    );
  }
}

class _JmAlbumCard extends StatelessWidget {
  final JmAlbumSummary album;
  final int? rankNumber;

  const _JmAlbumCard({required this.album, this.rankNumber});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final jm = JmcomicService.to;
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;
    final src = SharedMediaSource.fromSiteId(AppSiteId.jmcomic);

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
        onTap: () => NaviService.navigateToJmcomicAlbumPage(
          album.id,
          preview: album,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 0.78,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CachedNetworkImage(
                    cacheManager: SiteImageCacheManager.instance,
                    imageUrl: album.coverUrl,
                    httpHeaders: jm.imageHeaders,
                    memCacheWidth: 360,
                    fadeInDuration: const Duration(milliseconds: 110),
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => Center(
                      child: Icon(
                        Icons.menu_book_rounded,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (rankNumber != null)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: rankNumber == 1
                              ? const Color(0xFFFFB300)
                              : rankNumber == 2
                              ? const Color(0xFF90A4AE)
                              : rankNumber == 3
                              ? const Color(0xFFD87A3F)
                              : Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '#$rankNumber',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  if (album.imageCount != null && album.imageCount! > 0)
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
                          '${album.imageCount}P',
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
                      album.name,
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
                            album.author ?? album.categoryName ?? 'JM${album.id}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (shared != null)
                          Obx(() {
                            final fav = shared.isFavorited(src, album.id);
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                final next = shared.toggleFavorite(
                                  SharedMediaItem.fromSiteItem(
                                    album.toSiteMediaItem(jm.imageHeaders),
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

class _JmErrorState extends StatelessWidget {
  final Object error;
  final VoidCallback onRetry;

  const _JmErrorState({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 44,
              color: theme.colorScheme.error,
            ),
            const SizedBox(height: 10),
            Text(
              error.toString().replaceFirst('Exception: ', ''),
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

class _JmEmptyState extends StatelessWidget {
  final String label;
  final VoidCallback onRetry;

  const _JmEmptyState({required this.label, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.inbox_outlined,
            size: 44,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 8),
          Text(label),
          const SizedBox(height: 10),
          FilledButton.tonal(onPressed: onRetry, child: const Text('刷新')),
        ],
      ),
    );
  }
}
