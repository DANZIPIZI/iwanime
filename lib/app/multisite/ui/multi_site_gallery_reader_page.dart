import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_descramble_image.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_x_reader_view.dart';
import 'package:material_ui/material_ui.dart';

/// 全部多站漫画 / 写真统一阅读器（完全复用 JMComicX 阅读引擎 JmcomicXReaderView）：
/// - 预览图点击第几页就精准从第几页开始（条漫/翻页双模式均精准锚定）
/// - 点击左半屏上一张、右半屏下一张、中央切换菜单、音量键翻页、电量时间与页码角标
/// - 自动支持 E-Hentai / ExHentai 懒加载页面解析与前瞻 4 页预取
class MultiSiteGalleryReaderPage extends StatefulWidget {
  final SiteGalleryDetail detail;
  final int initialIndex;
  final String? chapterTitle;

  const MultiSiteGalleryReaderPage({
    super.key,
    required this.detail,
    this.initialIndex = 0,
    this.chapterTitle,
  });

  @override
  State<MultiSiteGalleryReaderPage> createState() =>
      _MultiSiteGalleryReaderPageState();
}

class _MultiSiteGalleryReaderPageState
    extends State<MultiSiteGalleryReaderPage> {
  late SiteGalleryDetail _activeDetail;
  late List<SiteGalleryPageEntry> _pages;
  late int _initialPage;
  late int _currentChapterIndex;
  String? _activeChapterTitle;

  final Set<int> _resolvingIndices = {};
  final Map<int, String> _pageErrors = {};
  final Set<String> _precachedUrls = {};
  bool _loadingChapter = false;
  Object? _chapterError;

  @override
  void initState() {
    super.initState();
    _activeDetail = widget.detail;
    _pages = List<SiteGalleryPageEntry>.from(widget.detail.pages);
    _activeChapterTitle = widget.chapterTitle;
    _initialPage = _pages.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _pages.length - 1);
    _currentChapterIndex = _findEpisodeIndex(widget.chapterTitle);
    _ensureAround(_initialPage);
  }

  int _findEpisodeIndex(String? title) {
    final eps = _activeDetail.episodes;
    if (eps.isEmpty) return 0;
    if (title != null && title.isNotEmpty) {
      final idx = eps.indexWhere((e) => e.title == title);
      if (idx >= 0) return idx;
    }
    return 0;
  }

  Future<void> _switchEpisode(int idx, {bool landOnLastPage = false}) async {
    final eps = _activeDetail.episodes;
    if (idx < 0 || idx >= eps.length) return;
    final ep = eps[idx];
    setState(() {
      _currentChapterIndex = idx;
      _activeChapterTitle = ep.title;
      _loadingChapter = true;
      _chapterError = null;
      _resolvingIndices.clear();
      _pageErrors.clear();
      _precachedUrls.clear();
    });
    try {
      final adapter = MultiSiteService.to.adapterFor(_activeDetail.item.siteId);
      final nextDetail = await adapter.fetchGalleryDetail(
        _activeDetail.item,
        episodeId: ep.id,
      );
      if (!mounted) return;
      final nextPages = List<SiteGalleryPageEntry>.from(nextDetail.pages);
      final targetPage = nextPages.isEmpty
          ? 0
          : (landOnLastPage ? nextPages.length - 1 : 0);
      setState(() {
        _activeDetail = nextDetail;
        _pages = nextPages;
        _initialPage = targetPage;
        _loadingChapter = false;
      });
      _ensureAround(targetPage);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _chapterError = e;
        _loadingChapter = false;
      });
    }
  }

  void _ensureAround(int index) {
    if (_pages.isEmpty) return;
    final start = (index - 1).clamp(0, _pages.length - 1);
    final end = (index + 6).clamp(0, _pages.length - 1);
    for (int i = start; i <= end; i++) {
      if (_activeDetail.needsLazyImageResolve) {
        _resolvePageAt(i);
      } else {
        _precacheDirectAt(i);
      }
    }
  }

  void _precacheDirectAt(int index) {
    if (!mounted || index < 0 || index >= _pages.length) return;
    final page = _pages[index];
    final url = page.directImageUrl;
    if (url == null || url.isEmpty || !_precachedUrls.add(url)) return;
    final headers = page.headers.isNotEmpty
        ? page.headers
        : _activeDetail.imageHeaders;
    unawaited(
      precacheImage(
        CachedNetworkImageProvider(
          url,
          cacheManager: SiteImageCacheManager.instance,
          headers: headers.isEmpty ? null : headers,
        ),
        context,
      ).catchError((_) {}),
    );
  }

  Future<void> _resolvePageAt(int index) async {
    if (index < 0 || index >= _pages.length) return;
    final current = _pages[index];
    if ((current.directImageUrl?.isNotEmpty ?? false) ||
        _resolvingIndices.contains(index)) {
      if (current.directImageUrl?.isNotEmpty ?? false) {
        _precacheDirectAt(index);
      }
      return;
    }
    _resolvingIndices.add(index);
    try {
      final adapter = MultiSiteService.to.adapterFor(_activeDetail.item.siteId);
      final resolved = await adapter.resolveLazyPage(current);
      if (!mounted) return;
      setState(() {
        _pages[index] = resolved;
        _pageErrors.remove(index);
      });
      _precacheDirectAt(index);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pageErrors[index] = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      _resolvingIndices.remove(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final chapters = _activeDetail.episodes
        .map((e) => ReaderChapterMeta(id: e.id, title: e.title))
        .toList(growable: false);
    final subtitle = _activeChapterTitle?.isNotEmpty == true
        ? _activeChapterTitle!
        : '${_activeDetail.item.siteId.def.name} · 共 ${_pages.length} 页';

    return JmcomicXReaderView(
      chapterKey:
          '${_activeDetail.item.siteId.key}:${_activeDetail.item.mediaId}:$_currentChapterIndex',
      title: _activeDetail.item.title,
      subtitle: subtitle,
      pageCount: _pages.length,
      initialPage: _initialPage,
      chapters: chapters,
      currentChapterIndex: _currentChapterIndex,
      loading: _loadingChapter,
      error: _chapterError,
      onRetryLoad: chapters.isNotEmpty
          ? () => _switchEpisode(_currentChapterIndex)
          : null,
      onPageChanged: _ensureAround,
      onSelectChapter: chapters.length > 1 ? _switchEpisode : null,
      pageBuilder: (_, idx, fit, onDims) {
        if (_activeDetail.needsLazyImageResolve) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _resolvePageAt(idx);
          });
        }
        return _buildPageWidget(idx, fit: fit, onDims: onDims);
      },
    );
  }

  Widget _buildPageWidget(
    int idx, {
    required BoxFit fit,
    required void Function(int width, int height) onDims,
  }) {
    final page = _pages[idx];
    final direct = page.directImageUrl;
    final err = _pageErrors[idx];

    if (err != null) {
      return SizedBox(
        height: 260,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.white70, size: 32),
              const SizedBox(height: 8),
              Text(
                '第 ${idx + 1} 页加载失败',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 6),
              FilledButton.tonalIcon(
                onPressed: () {
                  JmcomicXReaderView.suppressNextCanvasTap();
                  setState(() => _pageErrors.remove(idx));
                  _resolvePageAt(idx);
                },
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重试加载'),
              ),
            ],
          ),
        ),
      );
    }

    if (direct == null || direct.isEmpty) {
      return SizedBox(
        height: 300,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white70,
              ),
              const SizedBox(height: 8),
              Text(
                '正在解析第 ${idx + 1} 页...',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ),
        ),
      );
    }

    final mergedHeaders = page.headers.isNotEmpty
        ? page.headers
        : _activeDetail.imageHeaders;

    return SiteGalleryImageView(
      imageUrl: direct,
      headers: mergedHeaders,
      stripsCount: page.stripsCount,
      fit: fit,
      pageLabel: '第 ${idx + 1} 页',
      onImageDimensions: onDims,
    );
  }
}
