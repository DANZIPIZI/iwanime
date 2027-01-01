import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:i_iwara/app/multisite/adapters/manga_adapters.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_models.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_service.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_descramble_image.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_x_reader_view.dart';
import 'package:material_ui/material_ui.dart';

/// JMComicX 完整漫画阅读页（基于统一 JmcomicXReaderView）：
/// - 预览图点哪一页就精准从哪一页开始
/// - 左半屏上一张 / 右半屏下一张 / 中央菜单 / 音量键翻页 / 条漫与翻页双模式 / 电量时间页码角标
/// - GPU 零拷贝自动反乱序（在线多图床容灾 + 离线文件直读）
/// - 4 页前瞻预加载 / 上下话无缝切换 / 自动保存本地阅读进度
class JmcomicReaderPage extends StatefulWidget {
  final String albumId;
  final String chapterId;
  final String albumTitle;
  final String coverUrl;
  final List<JmAlbumChapter> chapters;
  final int initialPage;
  final JmOfflineChapterRecord? offlineRecord;

  const JmcomicReaderPage({
    super.key,
    required this.albumId,
    required this.chapterId,
    required this.albumTitle,
    required this.coverUrl,
    this.chapters = const [],
    this.initialPage = 0,
    this.offlineRecord,
  });

  @override
  State<JmcomicReaderPage> createState() => _JmcomicReaderPageState();
}

class _JmcomicReaderPageState extends State<JmcomicReaderPage> {
  final JmcomicService _jm = JmcomicService.to;
  final Set<String> _precachedUrls = {};

  late String _currentChapterId;
  late String _currentChapterTitle;
  late int _targetInitialPage;
  late int _currentPage;
  bool _landOnLastPage = false;

  JmOfflineChapterRecord? _activeOffline;
  JmChapterContent? _chapter;
  bool _loading = true;
  Object? _error;

  int get _pageCount {
    if (_activeOffline != null) return _activeOffline!.filePaths.length;
    return _chapter?.pageFileNames.length ?? 0;
  }

  int get _currentChapterIdx =>
      widget.chapters.indexWhere((c) => c.id == _currentChapterId);

  @override
  void initState() {
    super.initState();
    _currentChapterId = widget.chapterId;
    _currentChapterTitle =
        widget.chapters
            .where((c) => c.id == widget.chapterId)
            .firstOrNull
            ?.title ??
        widget.offlineRecord?.chapterTitle ??
        '第 ${widget.chapterId} 话';
    _targetInitialPage = widget.initialPage;
    _currentPage = widget.initialPage;
    _loadChapter(_currentChapterId, initialPage: widget.initialPage);
  }

  @override
  void dispose() {
    _saveProgress();
    super.dispose();
  }

  Future<void> _loadChapter(
    String chapterId, {
    int initialPage = 0,
    bool landOnLastPage = false,
  }) async {
    setState(() {
      _currentChapterId = chapterId;
      _landOnLastPage = landOnLastPage;
      _loading = true;
      _error = null;
      _chapter = null;
      _precachedUrls.clear();
    });

    final offline =
        (widget.offlineRecord != null &&
            widget.offlineRecord!.chapterId == chapterId)
        ? widget.offlineRecord
        : _jm.offlineChapters['${widget.albumId}:$chapterId'];

    if (offline != null && offline.filePaths.isNotEmpty) {
      final resolvedPage = landOnLastPage
          ? offline.filePaths.length - 1
          : initialPage.clamp(0, offline.filePaths.length - 1);
      setState(() {
        _activeOffline = offline;
        _currentChapterTitle = offline.chapterTitle;
        _targetInitialPage = resolvedPage;
        _currentPage = resolvedPage;
        _loading = false;
      });
      _saveProgress();
      return;
    }

    _activeOffline = null;
    try {
      final content = await _jm.fetchChapterContent(
        chapterId,
        albumId: widget.albumId,
      );
      if (!mounted || chapterId != _currentChapterId) return;
      final total = content.pageFileNames.length;
      final resolvedPage = total == 0
          ? 0
          : (landOnLastPage ? total - 1 : initialPage.clamp(0, total - 1));
      setState(() {
        _chapter = content;
        _currentChapterTitle = content.title;
        _targetInitialPage = resolvedPage;
        _currentPage = resolvedPage;
        _loading = false;
      });
      _precacheAround(resolvedPage);
      _saveProgress();
    } catch (e) {
      if (!mounted || chapterId != _currentChapterId) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _precacheAround(int index) {
    final ch = _chapter;
    if (ch == null || _activeOffline != null || !mounted) return;
    final start = (index - 1).clamp(0, ch.pageFileNames.length - 1);
    final end = (index + 6).clamp(0, ch.pageFileNames.length - 1);
    for (int i = start; i <= end; i++) {
      final url = _jm.buildPageUrl(ch, ch.pageFileNames[i]);
      if (_precachedUrls.add(url)) {
        unawaited(
          precacheImage(
            CachedNetworkImageProvider(
              url,
              cacheManager: SiteImageCacheManager.instance,
              headers: _jm.imageHeaders,
            ),
            context,
          ).catchError((_) {}),
        );
      }
    }
  }

  void _saveProgress() {
    if (_pageCount <= 0) return;
    _jm.saveReadingProgress(
      JmReadingProgress(
        albumId: widget.albumId,
        albumTitle: widget.albumTitle,
        coverUrl: widget.coverUrl,
        chapterId: _currentChapterId,
        chapterTitle: _currentChapterTitle,
        pageIndex: _currentPage.clamp(0, _pageCount - 1),
        totalPages: _pageCount,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chapterMetas = widget.chapters
        .map(
          (c) => ReaderChapterMeta(
            id: c.id,
            title: c.title,
            subtitle: 'JM${c.id}${_jm.offlineChapters.containsKey('${widget.albumId}:${c.id}') ? ' · 已离线' : ''}',
          ),
        )
        .toList(growable: false);

    return JmcomicXReaderView(
      chapterKey: '${widget.albumId}:$_currentChapterId:${_activeOffline != null ? 'off' : 'on'}',
      title: widget.albumTitle,
      subtitle: _currentChapterTitle,
      isOffline: _activeOffline != null,
      pageCount: _pageCount,
      initialPage: _targetInitialPage,
      chapters: chapterMetas,
      currentChapterIndex: _currentChapterIdx < 0 ? 0 : _currentChapterIdx,
      loading: _loading,
      error: _error,
      onRetryLoad: () => _loadChapter(
        _currentChapterId,
        initialPage: _currentPage,
        landOnLastPage: _landOnLastPage,
      ),
      onPageChanged: (page) {
        _currentPage = page;
        _precacheAround(page);
        _saveProgress();
      },
      onSelectChapter: (idx, {bool landOnLastPage = false}) {
        if (idx < 0 || idx >= widget.chapters.length) return;
        _saveProgress();
        _loadChapter(
          widget.chapters[idx].id,
          initialPage: 0,
          landOnLastPage: landOnLastPage,
        );
      },
      onBack: () {
        _saveProgress();
        Navigator.of(context).maybePop();
      },
      pageBuilder: (_, idx, fit, onDims) {
        final offline = _activeOffline;
        if (offline != null) {
          final path = offline.filePaths[idx];
          final strips =
              idx < offline.stripsCounts.length ? offline.stripsCounts[idx] : 0;
          return SiteGalleryImageView(
            imageUrl: '',
            localFilePath: path,
            stripsCount: strips,
            fit: fit,
            pageLabel: '第 ${idx + 1} 页',
            onImageDimensions: onDims,
          );
        }

        final ch = _chapter!;
        final fileName = ch.pageFileNames[idx];
        final candidates = _jm.candidatePageUrls(ch, fileName);
        final strips = JmcomicAdapter.computeStripCount(
          aid: int.tryParse(ch.chapterId) ?? 0,
          pageId: fileName.split('.').first,
          scrambleId: ch.scrambleId,
          imageUrl: fileName,
          hasScrambleClass: true,
        );
        return SiteGalleryImageView(
          imageUrl: candidates.first,
          fallbackUrls:
              candidates.length > 1 ? candidates.sublist(1) : const [],
          headers: _jm.imageHeaders,
          stripsCount: strips,
          fit: fit,
          pageLabel: '第 ${idx + 1} 页',
          onImageDimensions: onDims,
        );
      },
    );
  }
}
