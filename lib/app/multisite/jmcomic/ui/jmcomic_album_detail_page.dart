import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/adapters/manga_adapters.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_models.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_service.dart';
import 'package:i_iwara/app/multisite/jmcomic/ui/jmcomic_shell_page.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_descramble_image.dart';
import 'package:i_iwara/app/routes/app_router.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/app_zone_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// JMComicX 完整漫画详情页：
/// - 详情与目录页：元数据 / 可点击作者与标签搜索 / 原站喜欢与收藏夹移动 / 共同收藏与点赞 / 章节目录与离线缓存 / 页面预览 / 相关推荐
/// - 独立评论页（顶部标签一键直达，无需滑到底部）：HTML 清洗、昵称/头像/等级/剧透折叠、楼中楼回复、发表与回复评论、错误可见与一键重试
class JmcomicAlbumDetailPage extends StatefulWidget {
  final String albumId;
  final JmAlbumSummary? preview;

  const JmcomicAlbumDetailPage({
    super.key,
    required this.albumId,
    this.preview,
  });

  @override
  State<JmcomicAlbumDetailPage> createState() => _JmcomicAlbumDetailPageState();
}

class _JmcomicAlbumDetailPageState extends State<JmcomicAlbumDetailPage>
    with SingleTickerProviderStateMixin {
  final JmcomicService _jm = JmcomicService.to;
  final TextEditingController _commentCtrl = TextEditingController();
  final FocusNode _commentFocus = FocusNode();
  final ScrollController _commentsScrollCtrl = ScrollController();

  late final TabController _tabController;

  JmAlbumDetail? _detail;
  bool _loading = true;
  Object? _error;

  String? _previewChapterId;
  JmChapterContent? _previewChapter;
  bool _loadingPreview = false;
  bool _showAllPreviews = false;

  final List<JmCommentItem> _comments = [];
  int? _commentTotal;
  int _commentPage = 1;
  bool _loadingComments = false;
  bool _commentsLoadedOnce = false;
  bool _hasMoreComments = true;
  Object? _commentsError;
  JmCommentItem? _replyTarget;

  bool _postingComment = false;
  bool _togglingLike = false;
  bool _togglingFav = false;

  String get _canonicalAlbumId => _detail?.id ?? widget.albumId;

  int? get _effectiveCommentCount {
    if (_commentTotal != null) return _commentTotal;
    if (_detail?.commentTotal != null) return _detail!.commentTotal;
    if (_comments.isNotEmpty) return _comments.length;
    return null;
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(_onTabChanged);
    _commentsScrollCtrl.addListener(_onCommentsScroll);
    _loadDetail();
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _commentsScrollCtrl.removeListener(_onCommentsScroll);
    _commentsScrollCtrl.dispose();
    _commentCtrl.dispose();
    _commentFocus.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (!mounted) return;
    if (_tabController.index == 1 &&
        !_loadingComments &&
        (!_commentsLoadedOnce || _commentsError != null)) {
      _loadComments(refresh: true);
    }
  }

  void _onCommentsScroll() {
    if (!_commentsScrollCtrl.hasClients ||
        _loadingComments ||
        !_hasMoreComments ||
        _commentsError != null) {
      return;
    }
    final pos = _commentsScrollCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 280) {
      _loadComments(refresh: false);
    }
  }

  Future<void> _loadDetail() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await _jm.fetchAlbumDetail(widget.albumId);
      if (!mounted) return;
      setState(() {
        _detail = d;
        _commentTotal ??= d.commentTotal;
        _loading = false;
      });
      final chapters = _effectiveChapters(d);
      final prog = _jm.readingProgress[d.id];
      final initialPreviewId =
          chapters.where((c) => c.id == prog?.chapterId).firstOrNull?.id ??
          chapters.first.id;
      _loadPreviewChapter(d, initialPreviewId);
      // 详情就绪后立即使用规范 albumId 预拉首屏评论，切入评论页秒开
      if (!_commentsLoadedOnce && !_loadingComments) {
        _loadComments(refresh: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _loadComments({required bool refresh}) async {
    if (_loadingComments) return;
    if (!refresh && !_hasMoreComments) return;
    setState(() {
      _loadingComments = true;
      if (refresh) _commentsError = null;
    });
    final reqPage = refresh ? 1 : _commentPage + 1;
    try {
      final res = await _jm.fetchAlbumCommentsPage(
        _canonicalAlbumId,
        page: reqPage,
        expectedTotal: _commentTotal ?? _detail?.commentTotal,
      );
      if (!mounted) return;
      setState(() {
        if (refresh) {
          _comments
            ..clear()
            ..addAll(res.items);
        } else {
          final seen = _comments.map((e) => e.id).toSet();
          for (final c in res.items) {
            if (c.id.isEmpty || seen.add(c.id)) _comments.add(c);
          }
        }
        _commentPage = reqPage;
        if (res.total != null) {
          _commentTotal = res.total;
        }
        _hasMoreComments = res.total != null
            ? (_comments.length < res.total! && res.items.isNotEmpty)
            : res.hasMore;
        _commentsLoadedOnce = true;
        _commentsError = null;
        _loadingComments = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _commentsError = e;
        _loadingComments = false;
      });
    }
  }

  Future<void> _probeAndRetryComments() async {
    showAppToast('正在自动测速并切换可用线路...');
    try {
      await _jm.refreshDomains();
      await _jm.probeAllApiHosts();
    } catch (_) {}
    if (mounted) {
      await _loadComments(refresh: true);
    }
  }

  List<JmAlbumChapter> _effectiveChapters(JmAlbumDetail d) {
    if (d.series.isNotEmpty) return d.series;
    return [JmAlbumChapter(id: d.id, title: '全本正篇', sort: '1')];
  }

  Future<void> _loadPreviewChapter(JmAlbumDetail d, String chapterId) async {
    setState(() {
      _previewChapterId = chapterId;
      _loadingPreview = true;
      _showAllPreviews = false;
    });
    try {
      final ch = await _jm.fetchChapterContent(chapterId, albumId: d.id);
      if (!mounted || _previewChapterId != chapterId) return;
      setState(() {
        _previewChapter = ch;
        _loadingPreview = false;
      });
    } catch (_) {
      if (mounted && _previewChapterId == chapterId) {
        setState(() => _loadingPreview = false);
      }
    }
  }

  void _openChapter(
    JmAlbumDetail d,
    JmAlbumChapter chapter, {
    int initialPage = 0,
  }) {
    final chapters = _effectiveChapters(d);
    final offRec = _jm.offlineChapters['${d.id}:${chapter.id}'];
    NaviService.navigateToJmcomicReaderPage(
      albumId: d.id,
      chapterId: chapter.id,
      albumTitle: d.name,
      coverUrl: d.coverUrl,
      chapters: chapters,
      initialPage: initialPage,
      offlineRecord: offRec,
    );
  }

  void _startOrResumeReading(JmAlbumDetail d) {
    final chapters = _effectiveChapters(d);
    final prog = _jm.readingProgress[d.id];
    if (prog != null) {
      final matched = chapters.where((c) => c.id == prog.chapterId).firstOrNull;
      if (matched != null) {
        _openChapter(d, matched, initialPage: prog.pageIndex);
        return;
      }
    }
    _openChapter(d, chapters.first);
  }

  Future<void> _downloadChapter(JmAlbumDetail d, JmAlbumChapter ch) async {
    final key = '${d.id}:${ch.id}';
    if (_jm.offlineChapters.containsKey(key)) {
      showAppToast('该章节已离线缓存，可直接离线阅读');
      return;
    }
    try {
      showAppToast('开始缓存 ${ch.title}...');
      final content = await _jm.fetchChapterContent(ch.id, albumId: d.id);
      await _jm.downloadChapterOffline(album: d, chapter: content);
      showAppToast('${ch.title} 离线缓存完成', type: AppToastType.success);
    } catch (e) {
      showAppToast(
        '缓存失败: ${e.toString().replaceFirst('Exception: ', '')}',
        type: AppToastType.error,
      );
    }
  }

  Future<void> _toggleNativeLike() async {
    final d = _detail;
    if (d == null || _togglingLike) return;
    setState(() => _togglingLike = true);
    try {
      final msg = await _jm.likeAlbum(d.id);
      if (mounted) {
        setState(() {
          _detail = d.copyWith(
            isLiked: true,
            likes: (d.likes ?? 0) + (d.isLiked ? 0 : 1),
          );
        });
      }
      showAppToast(msg, type: AppToastType.success);
    } catch (e) {
      showAppToast(
        e.toString().replaceFirst('Exception: ', ''),
        type: AppToastType.error,
      );
    } finally {
      if (mounted) setState(() => _togglingLike = false);
    }
  }

  Future<void> _toggleNativeFavorite() async {
    final d = _detail;
    if (d == null || _togglingFav) return;
    setState(() => _togglingFav = true);
    try {
      final msg = await _jm.toggleNativeFavorite(d.id);
      if (mounted) {
        setState(() {
          _detail = d.copyWith(isFavorite: !d.isFavorite);
        });
      }
      showAppToast(msg, type: AppToastType.success);
    } catch (e) {
      showAppToast(
        e.toString().replaceFirst('Exception: ', ''),
        type: AppToastType.error,
      );
    } finally {
      if (mounted) setState(() => _togglingFav = false);
    }
  }

  Future<void> _pickFavoriteFolder(JmAlbumDetail d) async {
    if (!_jm.isLoggedIn) {
      showAppToast('请先在 JMComic「我的」页登录账号', type: AppToastType.error);
      return;
    }
    try {
      final favPage = await _jm.fetchNativeFavorites(page: 1);
      if (!mounted) return;
      final folder = await showModalBottomSheet<JmFavoriteFolder>(
        context: context,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 480),
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text(
                  '移动到原站收藏夹',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const Divider(height: 1),
              for (final f in favPage.folders)
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(f.name),
                  onTap: () => Navigator.pop(ctx, f),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
      if (folder == null) return;
      final msg = await _jm.moveFavoritesToFolder([d.id], folder.id);
      showAppToast(msg, type: AppToastType.success);
    } catch (e) {
      showAppToast(
        e.toString().replaceFirst('Exception: ', ''),
        type: AppToastType.error,
      );
    }
  }

  void _startReplyTo(JmCommentItem target) {
    setState(() => _replyTarget = target);
    _commentFocus.requestFocus();
  }

  Future<void> _submitComment() async {
    final text = _commentCtrl.text.trim();
    if (text.isEmpty || _postingComment) return;
    setState(() => _postingComment = true);
    try {
      final msg = await _jm.postComment(
        _canonicalAlbumId,
        text,
        replyCommentId: _replyTarget?.id,
      );
      _commentCtrl.clear();
      if (mounted) {
        setState(() => _replyTarget = null);
        FocusScope.of(context).unfocus();
      }
      showAppToast(msg, type: AppToastType.success);
      await _loadComments(refresh: true);
    } catch (e) {
      showAppToast(
        e.toString().replaceFirst('Exception: ', ''),
        type: AppToastType.error,
      );
    } finally {
      if (mounted) setState(() => _postingComment = false);
    }
  }

  void _searchTagOrAuthor(String keyword) {
    AppZoneService.to.switchToSite(AppSiteId.jmcomic);
    appRouter.go('/multisite');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      JmcomicShellPage.openSearchWithQuery(keyword);
    });
  }

  String _commentsTabLabel() {
    final count = _effectiveCommentCount;
    return count != null ? '评论区 ($count)' : '评论区';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final useSplit = TabletLayoutUtils.shouldUseSplitDetailLayout(screenSize);
    final d = _detail;
    final title = d?.name ?? widget.preview?.name ?? 'JM${widget.albumId}';
    final commentCount = _effectiveCommentCount;

    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '查看评论区',
            icon: Badge(
              isLabelVisible: (commentCount ?? 0) > 0,
              label: Text(
                (commentCount ?? 0) > 999 ? '999+' : '${commentCount ?? 0}',
              ),
              child: const Icon(Icons.forum_outlined, size: 21),
            ),
            onPressed: () {
              final nextIdx = _tabController.index == 1 ? 0 : 1;
              _tabController.animateTo(nextIdx);
            },
          ),
          IconButton(
            tooltip: '复制 JM 车号',
            icon: const Icon(Icons.copy_rounded, size: 20),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: _canonicalAlbumId));
              showAppToast('已复制车号 JM$_canonicalAlbumId');
            },
          ),
        ],
        bottom: useSplit
            ? null
            : TabBar(
                controller: _tabController,
                tabs: [
                  const Tab(text: '详情与目录'),
                  Tab(text: _commentsTabLabel()),
                ],
              ),
      ),
      body: useSplit
          ? _buildSplitLayout(theme, d)
          : TabBarView(
              controller: _tabController,
              children: [
                _buildPhoneDetailTab(theme, d),
                _buildDedicatedCommentsTab(theme),
              ],
            ),
    );
  }

  Widget _buildDetailLoadingOrError(ThemeData theme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 44,
              color: theme.colorScheme.error,
            ),
            const SizedBox(height: 10),
            Text(
              (_error ?? '加载失败').toString().replaceFirst('Exception: ', ''),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: _loadDetail,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPhoneDetailTab(ThemeData theme, JmAlbumDetail? d) {
    if (d == null) return _buildDetailLoadingOrError(theme);
    final chapters = _effectiveChapters(d);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;
    final src = SharedMediaSource.fromSiteId(AppSiteId.jmcomic);
    final siteItem = d.toSummary().toSiteMediaItem(_jm.imageHeaders);
    final isTablet = TabletLayoutUtils.isTabletLayout(
      MediaQuery.sizeOf(context).width,
    );

    return RefreshIndicator(
      onRefresh: _loadDetail,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
        children: [
          ..._buildMetadataWidgets(
            theme,
            d,
            chapters,
            shared,
            src,
            siteItem,
            isTablet: isTablet,
          ),
          const SizedBox(height: 16),
          ..._buildContentWidgets(theme, d, chapters, isTablet: isTablet),
        ],
      ),
    );
  }

  Widget _buildSplitLayout(ThemeData theme, JmAlbumDetail? d) {
    if (d == null) return _buildDetailLoadingOrError(theme);
    final chapters = _effectiveChapters(d);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;
    final src = SharedMediaSource.fromSiteId(AppSiteId.jmcomic);
    final siteItem = d.toSummary().toSiteMediaItem(_jm.imageHeaders);

    return LayoutBuilder(
      builder: (context, constraints) {
        final leftWidth = (constraints.maxWidth * 0.36).clamp(330.0, 430.0);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: leftWidth,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
                children: _buildMetadataWidgets(
                  theme,
                  d,
                  chapters,
                  shared,
                  src,
                  siteItem,
                  isTablet: true,
                ),
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: Column(
                children: [
                  Material(
                    color: theme.colorScheme.surface,
                    child: TabBar(
                      controller: _tabController,
                      tabs: [
                        const Tab(text: '章节与预览'),
                        Tab(text: _commentsTabLabel()),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: TabBarView(
                      controller: _tabController,
                      children: [
                        RefreshIndicator(
                          onRefresh: _loadDetail,
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(18, 12, 18, 40),
                            children: _buildContentWidgets(
                              theme,
                              d,
                              chapters,
                              isTablet: true,
                            ),
                          ),
                        ),
                        _buildDedicatedCommentsTab(theme),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 独立评论区整页（带下拉刷新、滚动自动加载下一页、明确错误重试与测速切线、底部常驻发评/回复栏）
  Widget _buildDedicatedCommentsTab(ThemeData theme) {
    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _loadComments(refresh: true),
            child: _buildCommentsBody(theme),
          ),
        ),
        const Divider(height: 1),
        _buildCommentComposerBar(theme),
      ],
    );
  }

  Widget _buildCommentsBody(ThemeData theme) {
    if (_comments.isEmpty && _loadingComments) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.5));
    }

    if (_comments.isEmpty && _commentsError != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 46,
            color: theme.colorScheme.error,
          ),
          const SizedBox(height: 12),
          Text(
            '评论区加载失败',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _commentsError.toString().replaceFirst('Exception: ', ''),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => _loadComments(refresh: true),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试加载'),
              ),
              OutlinedButton.icon(
                onPressed: _probeAndRetryComments,
                icon: const Icon(Icons.speed_rounded, size: 18),
                label: const Text('自动测速切线'),
              ),
            ],
          ),
        ],
      );
    }

    if (_comments.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 56),
        children: [
          Icon(
            Icons.chat_bubble_outline_rounded,
            size: 42,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
          const SizedBox(height: 10),
          Text(
            '暂无评论，快来抢沙发吧',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton.icon(
              onPressed: () => _loadComments(refresh: true),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('刷新评论'),
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      controller: _commentsScrollCtrl,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      itemCount: _comments.length + 1,
      itemBuilder: (context, index) {
        if (index < _comments.length) {
          final c = _comments[index];
          return _JmCommentTile(
            comment: c,
            imageHeaders: _jm.imageHeaders,
            onReply: c.id.isNotEmpty ? () => _startReplyTo(c) : null,
          );
        }
        if (_commentsError != null) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: TextButton.icon(
                onPressed: () => _loadComments(refresh: false),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('加载更多失败，点击重试'),
              ),
            ),
          );
        }
        if (_hasMoreComments) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Center(
              child: _loadingComments
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : TextButton(
                      onPressed: () => _loadComments(refresh: false),
                      child: const Text('加载更多评论'),
                    ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Center(
            child: Text(
              '已显示全部 ${_comments.length} 条评论',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCommentComposerBar(ThemeData theme) {
    return SafeArea(
      top: false,
      child: Container(
        color: theme.colorScheme.surface,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_replyTarget != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.reply_rounded,
                      size: 15,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '回复 @${_replyTarget!.username}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setState(() => _replyTarget = null),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _commentCtrl,
                    focusNode: _commentFocus,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _submitComment(),
                    decoration: InputDecoration(
                      hintText: _replyTarget != null
                          ? '回复 @${_replyTarget!.username}...'
                          : (_jm.isLoggedIn ? '发表评论...' : '登录后可发表评论'),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _postingComment ? null : _submitComment,
                  child: _postingComment
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('发送'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildMetadataWidgets(
    ThemeData theme,
    JmAlbumDetail d,
    List<JmAlbumChapter> chapters,
    SharedLibraryService? shared,
    SharedMediaSource src,
    SiteMediaItem siteItem, {
    required bool isTablet,
  }) {
    final double coverW = isTablet ? 128 : 112;
    final double coverH = isTablet ? 172 : 150;
    final count = _effectiveCommentCount;
    return [
      // 顶部信息区
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: CachedNetworkImage(
              cacheManager: SiteImageCacheManager.instance,
              imageUrl: d.coverUrl,
              httpHeaders: _jm.imageHeaders,
              memCacheWidth: 380,
              width: coverW,
              height: coverH,
              fit: BoxFit.cover,
              errorWidget: (_, _, _) => Container(
                width: coverW,
                height: coverH,
                color: theme.colorScheme.surfaceContainerHighest,
                child: const Icon(Icons.menu_book_rounded, size: 36),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  d.name,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    _MetaPill(label: 'JM${d.id}'),
                    if (d.imageCount != null)
                      _MetaPill(label: '${d.imageCount}P'),
                    if (d.totalViews != null)
                      _MetaPill(label: '阅读 ${d.totalViews}'),
                    if (d.likes != null) _MetaPill(label: '赞 ${d.likes}'),
                  ],
                ),
                if (d.authors.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: d.authors
                        .map(
                          (a) => ActionChip(
                            avatar: const Icon(Icons.person_outline, size: 15),
                            label: Text(a),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _searchTagOrAuthor(a),
                          ),
                        )
                        .toList(growable: false),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),

      const SizedBox(height: 14),

      // 开始/继续阅读主按钮
      Obx(() {
        final prog = _jm.readingProgress[d.id];
        final label = prog != null
            ? '继续阅读 · ${prog.chapterTitle} (第 ${prog.pageIndex + 1} 页)'
            : '开始阅读 (${chapters.length > 1 ? '共 ${chapters.length} 话' : '${d.imageCount ?? ''}P'})';
        return SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: () => _startOrResumeReading(d),
            icon: const Icon(Icons.auto_stories_rounded),
            label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        );
      }),

      const SizedBox(height: 10),

      // 互动操作栏（直达评论页 + 共同收藏/点赞 + 原站喜欢/收藏/收藏夹）
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          ActionChip(
            avatar: const Icon(Icons.forum_outlined, size: 17),
            label: Text(count != null ? '评论区 ($count)' : '评论区'),
            onPressed: () => _tabController.animateTo(1),
          ),
          if (shared != null) ...[
            Obx(() {
              final fav = shared.isFavorited(src, d.id);
              return FilterChip(
                avatar: Icon(
                  fav ? Icons.star_rounded : Icons.star_outline_rounded,
                  size: 18,
                  color: fav ? Colors.amber.shade700 : null,
                ),
                label: Text(fav ? '已共同收藏' : '共同收藏'),
                selected: fav,
                onSelected: (_) {
                  final next = shared.toggleFavorite(
                    SharedMediaItem.fromSiteItem(siteItem),
                  );
                  showAppToast(
                    next ? '已加入共同收藏' : '已移出共同收藏',
                    type: AppToastType.success,
                  );
                },
              );
            }),
          ],
          ActionChip(
            avatar: Icon(
              d.isLiked ? Icons.thumb_up_rounded : Icons.thumb_up_outlined,
              size: 17,
            ),
            label: Text(d.isLiked ? '原站已赞' : '原站喜欢'),
            onPressed: _togglingLike ? null : _toggleNativeLike,
          ),
          ActionChip(
            avatar: Icon(
              d.isFavorite
                  ? Icons.bookmark_rounded
                  : Icons.bookmark_border_rounded,
              size: 17,
            ),
            label: Text(d.isFavorite ? '原站已藏' : '原站收藏'),
            onPressed: _togglingFav ? null : _toggleNativeFavorite,
          ),
          ActionChip(
            avatar: const Icon(Icons.drive_file_move_outlined, size: 17),
            label: const Text('移至收藏夹'),
            onPressed: () => _pickFavoriteFolder(d),
          ),
        ],
      ),

      if (d.description.isNotEmpty) ...[
        const SizedBox(height: 12),
        Text(
          d.description,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.45,
          ),
        ),
      ],

      // 标签 / 角色 / 原作（全部可点搜索）
      if (d.tags.isNotEmpty || d.works.isNotEmpty || d.actors.isNotEmpty) ...[
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final w in d.works)
              ActionChip(
                label: Text('原作:$w'),
                visualDensity: VisualDensity.compact,
                onPressed: () => _searchTagOrAuthor(w),
              ),
            for (final ac in d.actors)
              ActionChip(
                label: Text('角色:$ac'),
                visualDensity: VisualDensity.compact,
                onPressed: () => _searchTagOrAuthor(ac),
              ),
            for (final tag in d.tags)
              ActionChip(
                label: Text('#$tag'),
                visualDensity: VisualDensity.compact,
                onPressed: () => _searchTagOrAuthor(tag),
              ),
          ],
        ),
      ],
    ];
  }

  Widget _buildChapterCard(
    ThemeData theme,
    JmAlbumDetail d,
    JmAlbumChapter ch,
    JmReadingProgress? prog,
  ) {
    final key = '${d.id}:${ch.id}';
    final isOffline = _jm.offlineChapters.containsKey(key);
    final dlProg = _jm.downloadProgress[key];
    final isLastRead = prog?.chapterId == ch.id;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: isLastRead
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
          : theme.colorScheme.surfaceContainerLow,
      child: ListTile(
        dense: true,
        title: Text(ch.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: isLastRead
            ? Text(
                '上次读到第 ${(prog!.pageIndex) + 1} 页',
                style: TextStyle(
                  color: theme.colorScheme.primary,
                  fontSize: 11,
                ),
              )
            : isOffline
            ? const Text(
                '已离线缓存',
                style: TextStyle(color: Colors.green, fontSize: 11),
              )
            : null,
        trailing: dlProg != null
            ? SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  value: dlProg,
                  strokeWidth: 2.5,
                ),
              )
            : IconButton(
                tooltip: isOffline ? '已离线缓存' : '缓存该话离线阅读',
                icon: Icon(
                  isOffline
                      ? Icons.offline_pin_rounded
                      : Icons.download_outlined,
                  size: 20,
                  color: isOffline ? Colors.green : null,
                ),
                onPressed: () => _downloadChapter(d, ch),
              ),
        onTap: () => _openChapter(
          d,
          ch,
          initialPage: isLastRead ? prog!.pageIndex : 0,
        ),
      ),
    );
  }

  List<Widget> _buildContentWidgets(
    ThemeData theme,
    JmAlbumDetail d,
    List<JmAlbumChapter> chapters, {
    required bool isTablet,
  }) {
    final double relHeight = isTablet ? 224 : 196;
    final double relWidth = isTablet ? 136 : 118;
    return [
      // 章节目录与离线缓存
      Text(
        '章节目录 (${chapters.length})',
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 8),
      Obx(() {
        final prog = _jm.readingProgress[d.id];
        if (isTablet && chapters.length >= 4) {
          return LayoutBuilder(
            builder: (_, c) {
              const gap = 8.0;
              final cols = c.maxWidth >= 620 ? 2 : 1;
              if (cols == 2) {
                final tileW = (c.maxWidth - gap) / 2;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final ch in chapters)
                      SizedBox(
                        width: tileW,
                        child: _buildChapterCard(theme, d, ch, prog),
                      ),
                  ],
                );
              }
              return Column(
                children: [
                  for (final ch in chapters)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: _buildChapterCard(theme, d, ch, prog),
                    ),
                ],
              );
            },
          );
        }
        return Column(
          children: [
            for (final ch in chapters)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _buildChapterCard(theme, d, ch, prog),
              ),
          ],
        );
      }),

      // 页面预览图（点击任意预览页精准从该页开始阅读）
      const SizedBox(height: 18),
      Row(
        children: [
          Text(
            '页面预览${_previewChapter != null ? ' (${_previewChapter!.pageFileNames.length}P)' : ''}',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          Text(
            '点击任意页从该页开始读',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      if (chapters.length > 1) ...[
        const SizedBox(height: 8),
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: chapters.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final ch = chapters[i];
              return ChoiceChip(
                label: Text(ch.title),
                visualDensity: VisualDensity.compact,
                selected: _previewChapterId == ch.id,
                onSelected: (_) {
                  if (_previewChapterId != ch.id) {
                    _loadPreviewChapter(d, ch.id);
                  }
                },
              );
            },
          ),
        ),
      ],
      const SizedBox(height: 10),
      if (_loadingPreview && _previewChapter == null)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        )
      else if (_previewChapter != null &&
          _previewChapter!.pageFileNames.isNotEmpty)
        _buildPreviewGrid(
          theme,
          d,
          chapters,
          _previewChapter!,
          isTablet: isTablet,
        ),

      // 相关推荐
      if (d.related.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(
          '相关推荐',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: relHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: d.related.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, idx) {
              final rel = d.related[idx];
              return SizedBox(
                width: relWidth,
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  elevation: 0,
                  margin: EdgeInsets.zero,
                  color: theme.colorScheme.surfaceContainerLow,
                  child: InkWell(
                    onTap: () => NaviService.navigateToJmcomicAlbumPage(
                      rel.id,
                      preview: rel,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: CachedNetworkImage(
                            cacheManager: SiteImageCacheManager.instance,
                            imageUrl: rel.coverUrl,
                            httpHeaders: _jm.imageHeaders,
                            memCacheWidth: 360,
                            width: double.infinity,
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) => const Center(
                              child: Icon(Icons.menu_book_rounded),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(6),
                          child: Text(
                            rel.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ];
  }

  Widget _buildPreviewGrid(
    ThemeData theme,
    JmAlbumDetail d,
    List<JmAlbumChapter> chapters,
    JmChapterContent previewCh, {
    bool isTablet = false,
  }) {
    final activeCh =
        chapters.where((c) => c.id == previewCh.chapterId).firstOrNull ??
        chapters.first;
    final total = previewCh.pageFileNames.length;
    final defaultLimit = isTablet ? 36 : 24;
    final visibleCount = _showAllPreviews ? total : total.clamp(0, defaultLimit);
    final offRec = _jm.offlineChapters['${d.id}:${previewCh.chapterId}'];

    return Column(
      children: [
        LayoutBuilder(
          builder: (_, constraints) => Obx(() {
            final cols = TabletLayoutUtils.gridColumnCount(
              constraints.maxWidth,
              isPortraitCard: true,
            );
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.72,
              ),
              itemCount: visibleCount,
              itemBuilder: (_, idx) {
                final fileName = previewCh.pageFileNames[idx];
                final candidates = _jm.candidatePageUrls(previewCh, fileName);
                final strips = JmcomicAdapter.computeStripCount(
                  aid: int.tryParse(previewCh.chapterId) ?? 0,
                  pageId: fileName.split('.').first,
                  scrambleId: previewCh.scrambleId,
                  imageUrl: fileName,
                  hasScrambleClass: true,
                );
                final localPath =
                    (offRec != null && idx < offRec.filePaths.length)
                        ? offRec.filePaths[idx]
                        : null;
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => _openChapter(d, activeCh, initialPage: idx),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(
                          color: theme.colorScheme.surfaceContainerHigh,
                          child: SiteGalleryImageView(
                            imageUrl: candidates.first,
                            fallbackUrls: candidates.length > 1
                                ? candidates.sublist(1)
                                : const [],
                            localFilePath: localPath,
                            headers: _jm.imageHeaders,
                            stripsCount: strips,
                            fit: BoxFit.cover,
                            minPlaceholderHeight: 120,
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
                              color: Colors.black.withValues(alpha: 0.68),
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
            );
          }),
        ),
        if (!_showAllPreviews && total > visibleCount)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: OutlinedButton.icon(
              onPressed: () => setState(() => _showAllPreviews = true),
              icon: const Icon(Icons.expand_more_rounded, size: 18),
              label: Text('展开全部 $total 页预览'),
            ),
          ),
      ],
    );
  }
}

class _MetaPill extends StatelessWidget {
  final String label;

  const _MetaPill({required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _JmCommentTile extends StatefulWidget {
  final JmCommentItem comment;
  final Map<String, String> imageHeaders;
  final VoidCallback? onReply;

  const _JmCommentTile({
    required this.comment,
    required this.imageHeaders,
    this.onReply,
  });

  @override
  State<_JmCommentTile> createState() => _JmCommentTileState();
}

class _JmCommentTileState extends State<_JmCommentTile> {
  bool _spoilerRevealed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = widget.comment;
    final initial = c.username.isNotEmpty
        ? String.fromCharCode(c.username.runes.first).toUpperCase()
        : '?';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: theme.colorScheme.primaryContainer,
                backgroundImage:
                    (c.avatarUrl != null && c.avatarUrl!.isNotEmpty)
                        ? CachedNetworkImageProvider(
                            c.avatarUrl!,
                            cacheManager: SiteImageCacheManager.instance,
                            headers: widget.imageHeaders,
                          )
                        : null,
                child: (c.avatarUrl == null || c.avatarUrl!.isEmpty)
                    ? Text(
                        initial,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            c.username,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (c.level != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'Lv.${c.level}',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: theme.colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (c.createdAt.isNotEmpty)
                      Text(
                        c.createdAt,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
              if (c.likes > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.thumb_up_outlined,
                        size: 13,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${c.likes}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              if (widget.onReply != null)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                  ),
                  onPressed: widget.onReply,
                  child: const Text('回复', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (c.isSpoiler && !_spoilerRevealed)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _spoilerRevealed = true),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.visibility_off_outlined,
                      size: 15,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '含剧透内容，点击查看',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            if (c.content.isNotEmpty)
              SelectableText(
                c.content,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
              ),
            if (c.imageUrls.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final imgUrl in c.imageUrls)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: CachedNetworkImage(
                        cacheManager: SiteImageCacheManager.instance,
                        imageUrl: imgUrl,
                        httpHeaders: widget.imageHeaders,
                        height: 68,
                        fit: BoxFit.contain,
                        errorWidget: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                ],
              ),
            ],
          ],
          if (c.replies.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.55,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < c.replies.length; i++)
                    Padding(
                      padding: EdgeInsets.only(
                        bottom: i == c.replies.length - 1 ? 0 : 6,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '${c.replies[i].username}: ',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                TextSpan(
                                  text: c.replies[i].content,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (c.replies[i].createdAt.isNotEmpty)
                            Text(
                              c.replies[i].createdAt,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 10,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
