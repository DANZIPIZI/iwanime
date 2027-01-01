import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';

// =============================================================================
// 1. 4KHD (https://www.4khd.com)
// =============================================================================
class FourKhdAdapter extends MultiSiteAdapter {
  const FourKhdAdapter({required super.http})
    : super(siteId: AppSiteId.fourkhd);

  Future<SiteFeedPage?> _tryWpRestFallback({
    required int page,
    String? searchQuery,
  }) async {
    try {
      final data = await http.getJson(
        '$baseUrl/wp-json/wp/v2/posts',
        siteId: siteId,
        queryParameters: {
          '_embed': 'wp:featuredmedia',
          'per_page': 20,
          'page': page,
          if (searchQuery != null && searchQuery.isNotEmpty)
            'search': searchQuery,
        },
      );
      if (data is! List || data.isEmpty) return null;
      final headers = http.mediaHeadersFor(siteId);
      final items = <SiteMediaItem>[];
      for (final raw in data) {
        if (raw is! Map) continue;
        final id = raw['id']?.toString() ?? '';
        final link = raw['link']?.toString() ?? '';
        final titleRaw = raw['title'] is Map
            ? raw['title']['rendered']?.toString()
            : null;
        final title = SiteParseUtils.cleanText(
          html_parser.parseFragment(titleRaw ?? '').text,
        );
        if (id.isEmpty || title.isEmpty) continue;
        String cover = '';
        final emb = raw['_embedded'];
        if (emb is Map && emb['wp:featuredmedia'] is List) {
          final fm = emb['wp:featuredmedia'] as List;
          if (fm.isNotEmpty && fm.first is Map) {
            cover = fm.first['source_url']?.toString() ?? '';
          }
        }
        if (cover.isEmpty && raw['content'] is Map) {
          final cDoc = html_parser.parseFragment(
            raw['content']['rendered']?.toString() ?? '',
          );
          cover = SiteParseUtils.firstImgSrc(cDoc.querySelector('img'), baseUrl);
        }
        final slug = Uri.tryParse(link)?.pathSegments
                .where((s) => s.isNotEmpty)
                .lastOrNull ??
            id;
        items.add(
          SiteMediaItem(
            siteId: siteId,
            mediaId: slug,
            url: link.isNotEmpty ? link : '$baseUrl/?p=$id',
            title: title,
            coverUrl: cover,
            coverHeaders: headers,
          ),
        );
      }
      final deduped = SiteParseUtils.dedupeById(items);
      if (deduped.isEmpty) return null;
      return SiteFeedPage(
        items: deduped,
        page: page,
        hasNext: data.length >= 20,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final cat = (filters['cat'] ?? '').trim();
    final effTab = cat.isNotEmpty ? cat : tabKey;
    final basePath = switch (effTab) {
      'cosplay' => '/pages/cosplay',
      'album' => '/pages/album',
      'popular' => '/pages/popular',
      _ => '/',
    };
    final url = page > 1
        ? '$baseUrl$basePath?query-3-page=$page'
        : '$baseUrl$basePath';
    try {
      final html = await http.getText(url, siteId: siteId);
      final parsed = parseFeedHtml(
        html,
        baseUrl: baseUrl,
        page: page,
        coverHeaders: http.mediaHeadersFor(siteId),
      );
      if (parsed.items.isNotEmpty) return parsed;
    } catch (e) {
      if (basePath == '/') {
        final rest = await _tryWpRestFallback(page: page);
        if (rest != null) return rest;
      }
      rethrow;
    }
    if (basePath == '/') {
      final rest = await _tryWpRestFallback(page: page);
      if (rest != null) return rest;
    }
    return SiteFeedPage(items: const [], page: page, hasNext: false);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final url = page > 1
        ? '$baseUrl/pages/popular?query-3-page=$page'
        : '$baseUrl/pages/popular';
    try {
      final html = await http.getText(url, siteId: siteId);
      final parsed = parseFeedHtml(
        html,
        baseUrl: baseUrl,
        page: page,
        coverHeaders: http.mediaHeadersFor(siteId),
      );
      if (parsed.items.isNotEmpty) {
        if (tabKey == 'views_rank') {
          return SiteFeedPage(
            items: SiteParseUtils.rankItemsByPopularity(parsed.items),
            page: parsed.page,
            hasNext: parsed.hasNext,
          );
        }
        return parsed;
      }
    } catch (e) {
      final rest = await _tryWpRestFallback(page: page);
      if (rest != null) return rest;
      rethrow;
    }
    final rest = await _tryWpRestFallback(page: page);
    return rest ?? SiteFeedPage(items: const [], page: page, hasNext: false);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final q = Uri.encodeComponent(query.trim());
    final url = page > 1
        ? '$baseUrl/search/$q/page/$page/'
        : '$baseUrl/search/$q/';
    try {
      final html = await http.getText(url, siteId: siteId);
      final parsed = parseFeedHtml(
        html,
        baseUrl: baseUrl,
        page: page,
        coverHeaders: http.mediaHeadersFor(siteId),
      );
      if (parsed.items.isNotEmpty) return parsed;
    } catch (e) {
      final rest = await _tryWpRestFallback(
        page: page,
        searchQuery: query.trim(),
      );
      if (rest != null) return rest;
      rethrow;
    }
    final rest = await _tryWpRestFallback(
      page: page,
      searchQuery: query.trim(),
    );
    return rest ?? SiteFeedPage(items: const [], page: page, hasNext: false);
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final canonical = item.url.endsWith('/')
        ? item.url.substring(0, item.url.length - 1)
        : item.url;
    final firstHtml = await http.getText(item.url, siteId: siteId);
    final doc = html_parser.parse(firstHtml);
    final headers = http.mediaHeadersFor(siteId, referer: item.url);

    final imgUrls = <String>[];
    final seen = <String>{};
    void collect(String h) {
      final d = html_parser.parse(h);
      final bodyRoot = d.querySelector('div.entry-content') ?? d.body;
      if (bodyRoot == null) return;
      for (final img in bodyRoot.querySelectorAll('img')) {
        final parentHref = img.parent?.localName == 'a'
            ? (img.parent?.attributes['href'] ?? '')
            : '';
        final candidate =
            (parentHref.contains('pic.4khd.com') ||
                parentHref.contains('i0.wp.com'))
            ? SiteParseUtils.absUrl(baseUrl, parentHref)
            : SiteParseUtils.firstImgSrc(img, baseUrl);
        if (candidate.isEmpty ||
            candidate.contains('/4KHD-beautifulGirls') ||
            candidate.contains('logo') ||
            candidate.contains('avatar') ||
            candidate.contains('icon')) {
          continue;
        }
        if (seen.add(candidate)) imgUrls.add(candidate);
      }
    }

    collect(firstHtml);

    int maxPage = 1;
    for (final li in doc.querySelectorAll('ul.page-links li.numpages, .page-links a')) {
      final n = int.tryParse(SiteParseUtils.cleanText(li.text));
      if (n != null && n > maxPage) maxPage = n;
    }

    if (maxPage > 1) {
      final capped = maxPage.clamp(2, 16);
      final futures = <Future<String?>>[];
      for (int p = 2; p <= capped; p++) {
        futures.add(
          http
              .getText('$canonical/$p', siteId: siteId, referer: item.url)
              .then<String?>((v) => v)
              .catchError((_) => null),
        );
      }
      final extraHtmls = await Future.wait(futures);
      for (final h in extraHtmls) {
        if (h != null && h.isNotEmpty) collect(h);
      }
    }

    final ogTitle = doc
        .querySelector('meta[property="og:title"]')
        ?.attributes['content'];
    final title = SiteParseUtils.cleanText(
      (ogTitle != null && ogTitle.isNotEmpty
              ? ogTitle.replaceFirst(RegExp(r'\s*-\s*4KHD\s*$'), '')
              : null) ??
          doc.querySelector('h1.wp-block-post-title, h1')?.text ??
          item.title,
    );
    final postedOn = doc.querySelector('time[datetime]')?.attributes['datetime'];
    final pages = <SiteGalleryPageEntry>[
      for (int i = 0; i < imgUrls.length; i++)
        SiteGalleryPageEntry(
          index: i + 1,
          pageUrl: imgUrls[i],
          directImageUrl: imgUrls[i],
          headers: headers,
        ),
    ];

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: imgUrls.isNotEmpty ? imgUrls.first : item.coverUrl,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      postedOn: postedOn,
      imageHeaders: headers,
    );
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];

    var cards = doc.querySelectorAll('li.wp-block-post, li.post, article.post, article');
    for (final card in cards) {
      final link = card.querySelector(
        'h2.wp-block-post-title a[href], h2 a[href], h3 a[href], a[href*="/content/"]',
      );
      final href = link?.attributes['href'] ?? '';
      if (href.isEmpty) continue;
      final abs = SiteParseUtils.absUrl(baseUrl, href);
      final slug = Uri.tryParse(abs)?.pathSegments
              .where((s) => s.isNotEmpty)
              .lastOrNull ??
          abs.hashCode.toString();

      final img = card.querySelector('figure img, img');
      final title = SiteParseUtils.cleanText(
        link?.text ?? img?.attributes['alt'] ?? slug,
      );
      if (title.isEmpty) continue;
      final views = SiteParseUtils.cleanText(
        card.querySelector('.eyeicon, .post-views')?.text,
      );
      final date = SiteParseUtils.cleanText(card.querySelector('time')?.text);

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.fourkhd,
          mediaId: slug,
          url: abs,
          title: title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          viewsText: views.isEmpty ? null : views,
          publishedAt: date.isEmpty ? null : date,
          coverHeaders: coverHeaders,
        ),
      );
    }

    // 兜底：若站方主题变更导致外层容器变化，直接扫描带图的 /content/ 链接
    if (items.isEmpty) {
      for (final a in doc.querySelectorAll('a[href*="/content/"]')) {
        final href = a.attributes['href'] ?? '';
        final img = a.querySelector('img') ?? a.parent?.querySelector('img');
        final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
        if (href.isEmpty || cover.isEmpty) continue;
        final abs = SiteParseUtils.absUrl(baseUrl, href);
        final slug = Uri.tryParse(abs)?.pathSegments
                .where((s) => s.isNotEmpty)
                .lastOrNull ??
            abs.hashCode.toString();
        final titleAttr = SiteParseUtils.cleanText(a.attributes['title']);
        final linkText = SiteParseUtils.cleanText(a.text);
        final title = titleAttr.isNotEmpty
            ? titleAttr
            : (linkText.isNotEmpty
                  ? linkText
                  : SiteParseUtils.cleanText(img?.attributes['alt'] ?? slug));
        if (title.isEmpty) continue;
        items.add(
          SiteMediaItem(
            siteId: AppSiteId.fourkhd,
            mediaId: slug,
            url: abs,
            title: title,
            coverUrl: cover,
            coverHeaders: coverHeaders,
          ),
        );
      }
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector('.wp-block-query-pagination-next, a.next') != null ||
        deduped.length >= 10;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }
}

// =============================================================================
// 2, 3, 5. WordPress 写真族（Everia / 4KUp / Cosplaytele）
// =============================================================================
class WordPressPhotoProfile {
  final String itemSelector;
  final String linkSelector;
  final String thumbSelector;
  final String articleSelector;
  final String galleryImageSelector;
  final String? imageHostHint;
  final String? multiPageSelector;
  final bool checkCossoraVideo;

  const WordPressPhotoProfile({
    required this.itemSelector,
    required this.linkSelector,
    required this.thumbSelector,
    required this.articleSelector,
    required this.galleryImageSelector,
    this.imageHostHint,
    this.multiPageSelector,
    this.checkCossoraVideo = false,
  });

  static const Set<String> reservedFirstSegments = {
    'dmca',
    'faq',
    'page',
    'category',
    'tag',
    'search',
    'author',
    'feed',
    'comments',
    'wp-admin',
    'wp-json',
    'wp-content',
    'wp-login.php',
    'about',
    'contact',
    'privacy',
  };

  static const everia = WordPressPhotoProfile(
    itemSelector: 'div.rt-holder',
    linkSelector: 'h3.entry-title a[href], h2.entry-title a[href]',
    thumbSelector: 'img.rt-img-responsive, img',
    articleSelector: 'div.entry-content, article',
    galleryImageSelector: 'figure img, img',
    multiPageSelector:
        'div.page-links a.post-page-numbers, .page-links a[href]',
  );

  static const fourkup = WordPressPhotoProfile(
    itemSelector: 'div.generate-columns-container article',
    linkSelector: 'h2.entry-title a[href]',
    thumbSelector: 'div.post-thumbnail img, img',
    articleSelector: 'div.entry-content, div#gallery, article',
    galleryImageSelector: 'a.thumb-photo[href], img',
    imageHostHint: 'googleusercontent.com',
  );

  static const cosplaytele = WordPressPhotoProfile(
    itemSelector: 'div.col.post-item',
    linkSelector: 'h5.post-title a[href], h2.entry-title a[href]',
    thumbSelector: 'img.wp-post-image, img',
    articleSelector: 'div.entry-content, div#gallery-1, article',
    galleryImageSelector: 'figure a[href], img',
    imageHostHint: 'cosplaytele.com/wp-content/uploads',
    checkCossoraVideo: true,
  );
}

class WordPressPhotoAdapter extends MultiSiteAdapter {
  final WordPressPhotoProfile profile;

  const WordPressPhotoAdapter({
    required super.siteId,
    required super.http,
    required this.profile,
  });

  Future<SiteFeedPage?> _tryWpRestFallback({
    required int page,
    String? searchQuery,
  }) async {
    try {
      final data = await http.getJson(
        '$baseUrl/wp-json/wp/v2/posts',
        siteId: siteId,
        queryParameters: {
          '_embed': 'wp:featuredmedia',
          'per_page': 20,
          'page': page,
          if (searchQuery != null && searchQuery.isNotEmpty)
            'search': searchQuery,
        },
      );
      if (data is! List || data.isEmpty) return null;
      final headers = http.mediaHeadersFor(siteId);
      final items = <SiteMediaItem>[];
      for (final raw in data) {
        if (raw is! Map) continue;
        final id = raw['id']?.toString() ?? '';
        final link = raw['link']?.toString() ?? '';
        final titleRaw = raw['title'] is Map
            ? raw['title']['rendered']?.toString()
            : null;
        final title = SiteParseUtils.cleanText(
          html_parser.parseFragment(titleRaw ?? '').text,
        );
        if (id.isEmpty || title.isEmpty) continue;
        String cover = '';
        final emb = raw['_embedded'];
        if (emb is Map && emb['wp:featuredmedia'] is List) {
          final fm = emb['wp:featuredmedia'] as List;
          if (fm.isNotEmpty && fm.first is Map) {
            cover = fm.first['source_url']?.toString() ?? '';
          }
        }
        if (cover.isEmpty && raw['content'] is Map) {
          final cDoc = html_parser.parseFragment(
            raw['content']['rendered']?.toString() ?? '',
          );
          cover = SiteParseUtils.firstImgSrc(cDoc.querySelector('img'), baseUrl);
        }
        final slug = Uri.tryParse(link)?.pathSegments
                .where((s) => s.isNotEmpty)
                .lastOrNull ??
            id;
        items.add(
          SiteMediaItem(
            siteId: siteId,
            mediaId: slug,
            url: link.isNotEmpty ? link : '$baseUrl/?p=$id',
            title: title,
            coverUrl: cover,
            coverHeaders: headers,
          ),
        );
      }
      final deduped = SiteParseUtils.dedupeById(items);
      if (deduped.isEmpty) return null;
      return SiteFeedPage(
        items: deduped,
        page: page,
        hasNext: data.length >= 20,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final cat = (filters['cat'] ?? '').trim();
    final eff = cat.isNotEmpty ? cat : tabKey;
    final prefix = switch (eff) {
      'japan' => '/category/japan',
      'korea' => '/category/korea',
      'cosplay' => '/category/cosplay',
      'thailand' => '/category/thailand',
      'chinese' => '/category/chinese',
      _ => '',
    };
    final path = page > 1 ? '$prefix/page/$page/' : (prefix.isEmpty ? '/' : '$prefix/');
    try {
      final html = await http.getText('$baseUrl$path', siteId: siteId);
      final parsed = parseFeedHtml(
        html,
        siteId: siteId,
        baseUrl: baseUrl,
        page: page,
        profile: profile,
        coverHeaders: http.mediaHeadersFor(siteId),
      );
      if (parsed.items.isNotEmpty) return parsed;
    } catch (e) {
      if (prefix.isEmpty) {
        final rest = await _tryWpRestFallback(page: page);
        if (rest != null) return rest;
      }
      rethrow;
    }
    if (prefix.isEmpty) {
      final rest = await _tryWpRestFallback(page: page);
      if (rest != null) return rest;
    }
    return SiteFeedPage(items: const [], page: page, hasNext: false);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final cat = (filters['cat'] ?? '').trim();
    final prefix = cat.isNotEmpty
        ? '/category/$cat'
        : (tabKey == 'cosplay_rank' ? '/category/cosplay' : '');
    final path = page > 1 ? '$prefix/page/$page/' : (prefix.isEmpty ? '/' : '$prefix/');
    final html = await http.getText('$baseUrl$path', siteId: siteId);
    final parsed = parseFeedHtml(
      html,
      siteId: siteId,
      baseUrl: baseUrl,
      page: page,
      profile: profile,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
    return SiteFeedPage(
      items: SiteParseUtils.rankItemsByPopularity(parsed.items),
      page: parsed.page,
      hasNext: parsed.hasNext,
    );
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final q = Uri.encodeQueryComponent(query.trim());
    final url = page > 1 ? '$baseUrl/page/$page/?s=$q' : '$baseUrl/?s=$q';
    final html = await http.getText(url, siteId: siteId);
    return parseFeedHtml(
      html,
      siteId: siteId,
      baseUrl: baseUrl,
      page: page,
      profile: profile,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final firstHtml = await http.getText(item.url, siteId: siteId);
    final doc = html_parser.parse(firstHtml);
    final headers = http.mediaHeadersFor(siteId, referer: item.url);

    final imgUrls = <String>[];
    final seen = <String>{};
    void collect(String h) {
      final d = html_parser.parse(h);
      final bodyRoot = d.querySelector(profile.articleSelector) ?? d.body;
      if (bodyRoot == null) return;
      final preferred = <String>[];
      final fallback = <String>[];

      for (final el in bodyRoot.querySelectorAll(profile.galleryImageSelector)) {
        String candidate = '';
        if (el.localName == 'a') {
          final href = el.attributes['href'] ?? '';
          if (RegExp(r'\.(?:jpe?g|png|webp)(?:\?|$)', caseSensitive: false)
                  .hasMatch(href) ||
              href.contains('googleusercontent.com')) {
            candidate = SiteParseUtils.absUrl(baseUrl, href);
          }
        } else {
          candidate = SiteParseUtils.firstImgSrc(el, baseUrl);
        }
        if (candidate.isEmpty ||
            candidate.contains('logo') ||
            candidate.contains('avatar') ||
            candidate.contains('gravatar') ||
            candidate.contains('emoji')) {
          continue;
        }
        if (profile.imageHostHint != null &&
            candidate.contains(profile.imageHostHint!)) {
          preferred.add(candidate);
        } else {
          fallback.add(candidate);
        }
      }

      for (final u in (preferred.isNotEmpty ? preferred : fallback)) {
        if (seen.add(u)) imgUrls.add(u);
      }
    }

    collect(firstHtml);

    // 多页图集抓取（Everia 等）
    if (profile.multiPageSelector != null) {
      final extraUrls = <String>[];
      for (final a in doc.querySelectorAll(profile.multiPageSelector!)) {
        final href = a.attributes['href'] ?? '';
        if (href.isNotEmpty) {
          final abs = SiteParseUtils.absUrl(baseUrl, href);
          if (abs != item.url && !extraUrls.contains(abs)) {
            extraUrls.add(abs);
          }
        }
      }
      if (extraUrls.isNotEmpty) {
        final limited = extraUrls.take(12).toList();
        final extraHtmls = await Future.wait(
          limited.map(
            (u) => http
                .getText(u, siteId: siteId, referer: item.url)
                .then<String?>((v) => v)
                .catchError((_) => null),
          ),
        );
        for (final h in extraHtmls) {
          if (h != null && h.isNotEmpty) collect(h);
        }
      }
    }

    // Cosplaytele 内嵌 cossora.stream 视频提取
    final embeddedVideos = <SiteVideoStream>[];
    if (profile.checkCossoraVideo) {
      for (final iframe in doc.querySelectorAll('iframe[src*="cossora.stream"]')) {
        final src = iframe.attributes['src'] ?? '';
        if (src.isEmpty) continue;
        try {
          final absIframe = SiteParseUtils.absUrl(baseUrl, src);
          final iframeHtml = await http.getText(
            absIframe,
            siteId: siteId,
            referer: item.url,
          );
          final videoUrl = await extractCossoraM3u8(iframeHtml);
          if (videoUrl != null && videoUrl.isNotEmpty) {
            embeddedVideos.add(
              SiteVideoStream(
                label: '内嵌视频 ${embeddedVideos.length + 1}',
                url: videoUrl,
                headers: http.mediaHeadersFor(siteId, referer: absIframe),
              ),
            );
          }
        } catch (_) {}
      }
    }

    final ogTitle = doc
        .querySelector('meta[property="og:title"]')
        ?.attributes['content'];
    final title = SiteParseUtils.cleanText(
      (ogTitle != null && ogTitle.isNotEmpty
              ? ogTitle.replaceFirst(RegExp(r'\s*[-|–]\s*[^-|–]*$'), '')
              : null) ??
          doc.querySelector('h1.entry-title, h1')?.text ??
          item.title,
    );
    final pages = <SiteGalleryPageEntry>[
      for (int i = 0; i < imgUrls.length; i++)
        SiteGalleryPageEntry(
          index: i + 1,
          pageUrl: imgUrls[i],
          directImageUrl: imgUrls[i],
          headers: headers,
        ),
    ];

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      imageHeaders: headers,
      embeddedVideos: embeddedVideos,
    );
  }

  /// 从内嵌播放器页面提取直链（支持明文 .m3u8/.mp4、<video><source>、file/sources JS 配置、AES-CBC videoURL）
  static Future<String?> extractCossoraM3u8(String html, {String baseUrl = ''}) async {
    final directM3u8 = RegExp(
      r'''(https?:\\?/\\?/[^'"\s\\]+\.m3u8[^'"\s\\]*)''',
      caseSensitive: false,
    ).firstMatch(html)?.group(1);
    if (directM3u8 != null) {
      return SiteParseUtils.unescapeJsString(directM3u8);
    }

    // 检查 <video><source src="..."> / <video src="...">
    final doc = html_parser.parse(html);
    for (final el in doc.querySelectorAll('video source[src], video[src]')) {
      final raw = el.attributes['src']?.trim() ?? '';
      if (raw.isEmpty) continue;
      final abs = baseUrl.isNotEmpty ? SiteParseUtils.absUrl(baseUrl, raw) : raw;
      if (abs.startsWith('http') &&
          RegExp(r'\.(?:m3u8|mp4|webm)(?:\?|$)', caseSensitive: false)
              .hasMatch(abs)) {
        return abs;
      }
    }

    // 检查常见播放器 JS 字段 file / source / hlsUrl / video_url
    final jsField = RegExp(
      r'''(?:file|hlsUrl|video_url|streamUrl|src)\s*[:=]\s*['"](https?:\\?/\\?/[^'"\s]+\.(?:m3u8|mp4)[^'"\s]*)['"]''',
      caseSensitive: false,
    ).firstMatch(html)?.group(1);
    if (jsField != null) {
      return SiteParseUtils.unescapeJsString(jsField);
    }

    // 检查直链 .mp4
    final directMp4 = RegExp(
      r'''(https?:\\?/\\?/[^'"\s\\]+\.mp4(?:\?[^'"\s\\]*)?)''',
      caseSensitive: false,
    ).firstMatch(html)?.group(1);
    if (directMp4 != null) {
      return SiteParseUtils.unescapeJsString(directMp4);
    }

    // AES-256-CBC 加密的 videoURL (cossora.stream: decryptLink(videoURL, '<32-char-key>'))
    final cipherB64 = RegExp(
      r'''videoURL\s*[:=]\s*['"]([A-Za-z0-9+/=]{24,})['"]''',
    ).firstMatch(html)?.group(1);
    final keyStr =
        RegExp(
          r'''decryptLink\s*\(\s*videoURL\s*,\s*['"]([^'"]{16,64})['"]\s*\)''',
        ).firstMatch(html)?.group(1) ??
        RegExp(
          r'''(?:key|secret)\s*[:=]\s*['"]([0-9a-fA-F]{32})['"]''',
        ).firstMatch(html)?.group(1);
    final ivHex = RegExp(
      r'''iv\s*[:=]\s*['"]([0-9a-fA-F]{32})['"]''',
    ).firstMatch(html)?.group(1);
    if (cipherB64 == null || keyStr == null) return null;

    try {
      final cipherBytes = base64.decode(cipherB64);
      final keyBytes = utf8.encode(keyStr);
      final alg = keyBytes.length == 16
          ? AesCbc.with128bits(macAlgorithm: MacAlgorithm.empty)
          : AesCbc.with256bits(macAlgorithm: MacAlgorithm.empty);

      final attempts = <(List<int> iv, List<int> ct)>[
        if (ivHex != null) (_hexToBytes(ivHex), cipherBytes),
        // 实测 cossora.stream 线上格式：前 16 字节为随机 IV，其余为 PKCS7 密文
        if (cipherBytes.length > 16)
          (cipherBytes.sublist(0, 16), cipherBytes.sublist(16)),
        (Uint8List(16), cipherBytes),
      ];

      for (final (ivBytes, ctBytes) in attempts) {
        if (ctBytes.isEmpty || ctBytes.length % 16 != 0) continue;
        try {
          final clear = await alg.decrypt(
            SecretBox(ctBytes, nonce: ivBytes, mac: Mac.empty),
            secretKey: SecretKey(keyBytes),
          );
          final text = utf8.decode(clear, allowMalformed: true).trim();
          final m = RegExp(r'https?://[^\s"\\<>]+').firstMatch(text);
          if (m != null) return m.group(0);
        } catch (_) {}
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 从文章 HTML 中提取所有直接视频流地址与待解析的视频播放器 iframe 链接（供 CosplayTele 等图集使用）
  static ({List<String> directUrls, List<String> iframeUrls})
      extractVideoCandidatesFromHtml(String html, String baseUrl) {
    final direct = <String>[];
    final iframes = <String>[];
    final seenDirect = <String>{};
    final seenIframes = <String>{};

    void addDirect(String raw) {
      final u = SiteParseUtils.absUrl(baseUrl, SiteParseUtils.unescapeJsString(raw.trim()));
      if (u.startsWith('http') &&
          !u.contains('preview_thumb') &&
          seenDirect.add(u)) {
        direct.add(u);
      }
    }

    void addIframe(String raw) {
      final cleaned = SiteParseUtils.unescapeJsString(raw.trim());
      if (cleaned.isEmpty ||
          cleaned.startsWith('about:') ||
          cleaned.startsWith('javascript:')) {
        return;
      }
      final lower = cleaned.toLowerCase();
      if (lower.contains('google') ||
          lower.contains('googletagmanager') ||
          lower.contains('facebook') ||
          lower.contains('twitter') ||
          lower.contains('disqus') ||
          lower.contains('recaptcha') ||
          lower.contains('challenges.cloudflare') ||
          lower.contains('/ads') ||
          lower.contains('doubleclick')) {
        return;
      }
      final abs = SiteParseUtils.absUrl(baseUrl, cleaned);
      if (abs.startsWith('http') && seenIframes.add(abs)) {
        iframes.add(abs);
      }
    }

    final doc = html_parser.parse(html);
    // 1. <video> / <source>
    for (final el in doc.querySelectorAll('video source, video')) {
      final src = el.attributes['src'] ??
          el.attributes['data-src'] ??
          el.attributes['data-lazy-src'] ??
          '';
      if (src.isNotEmpty) addDirect(src);
    }
    // 2. 直接指向 .mp4/.m3u8 或已知视频播放器托管站的链接
    final embedLinkRe = RegExp(
      r'cossora\.stream/(?:embed|e|v)/|d000d\.com/[ed]/|dood(?:stream|s)?\.[a-z]+/[ed]/|streamtape\.[a-z]+/[ev]/|filemoon\.[a-z]+/[ed]/|mixdrop\.[a-z]+/[ef]/|vidhide[a-z]*\.[a-z]+/[ev]/|voe\.sx/e/',
      caseSensitive: false,
    );
    for (final a in doc.querySelectorAll('a[href]')) {
      final href = a.attributes['href'] ?? '';
      if (RegExp(r'\.(?:mp4|m3u8)(?:\?|$)', caseSensitive: false).hasMatch(href)) {
        addDirect(href);
      } else if (embedLinkRe.hasMatch(href)) {
        addIframe(href);
      }
    }
    // 3. 嵌入式播放器 iframe（支持 src / data-src / data-lazy-src / data-litespeed-src 等懒加载属性）
    for (final iframe in doc.querySelectorAll('iframe')) {
      final raw = (iframe.attributes['data-src'] ??
              iframe.attributes['data-lazy-src'] ??
              iframe.attributes['data-litespeed-src'] ??
              iframe.attributes['data-iframe-src'] ??
              iframe.attributes['data-embed-src'] ??
              iframe.attributes['src'] ??
              '')
          .trim();
      if (raw.isNotEmpty) addIframe(raw);
    }
    // 4. 脚本、短代码或正文内裸露的 .m3u8 / .mp4 直链
    for (final m in RegExp(
      r'''https?:\\?/\\?/[^'"\s<>\\]+\.(?:m3u8|mp4)(?:\?[^'"\s<>\\]*)?''',
      caseSensitive: false,
    ).allMatches(html)) {
      addDirect(m.group(0)!);
    }

    return (directUrls: direct, iframeUrls: iframes);
  }

  static Uint8List _hexToBytes(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (int i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required AppSiteId siteId,
    required String baseUrl,
    required int page,
    required WordPressPhotoProfile profile,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    var cards = doc.querySelectorAll(profile.itemSelector);
    if (cards.isEmpty) {
      cards = doc.querySelectorAll('article');
    }

    for (final card in cards) {
      final link =
          card.querySelector(profile.linkSelector) ??
          card.querySelector('a[href]');
      final href = link?.attributes['href'] ?? '';
      if (href.isEmpty) continue;
      final abs = SiteParseUtils.absUrl(baseUrl, href);
      final parsedUri = Uri.tryParse(abs);
      final segments =
          parsedUri?.pathSegments.where((s) => s.isNotEmpty).toList() ??
          const [];
      if (segments.isEmpty ||
          WordPressPhotoProfile.reservedFirstSegments.contains(
            segments.first.toLowerCase(),
          )) {
        continue;
      }
      final slug = segments.last;

      final img = card.querySelector(profile.thumbSelector);
      final title = SiteParseUtils.cleanText(
        link?.attributes['title'] ?? link?.text ?? img?.attributes['alt'] ?? '',
      );
      if (title.isEmpty) continue;

      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final views = SiteParseUtils.cleanText(
        card.querySelector('.views, .post-views')?.text,
      );
      final pMatch = RegExp(
        r'(\d+)\s*(?:P|Photos?|Pics?)',
        caseSensitive: false,
      ).firstMatch(title);

      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: slug,
          url: abs,
          title: title,
          coverUrl: cover,
          badgeText: pMatch != null ? '${pMatch.group(1)}P' : null,
          viewsText: views.isEmpty ? null : views,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector('a.next, a.next.page-numbers, a[rel="next"]') != null ||
        deduped.length >= 10;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }
}

// =============================================================================
// 4. GalleryEpic (https://galleryepic.com)
// =============================================================================
class GalleryEpicAdapter extends MultiSiteAdapter {
  const GalleryEpicAdapter({required super.http})
    : super(siteId: AppSiteId.galleryepic);

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final html = await http.getText('$baseUrl/en/cosplays/$page', siteId: siteId);
    return parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final html = await http.getText('$baseUrl/en/cosplays/$page', siteId: siteId);
    final parsed = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
    return SiteFeedPage(
      items: SiteParseUtils.rankItemsByPopularity(parsed.items),
      page: parsed.page,
      hasNext: parsed.hasNext,
    );
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final q = Uri.encodeQueryComponent(query.trim());
    final html = await http.getText(
      '$baseUrl/en/cosers/$page?coserName=$q',
      siteId: siteId,
    );
    return parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final html = await http.getText(item.url, siteId: siteId);
    final doc = html_parser.parse(html);
    final headers = http.mediaHeadersFor(siteId, referer: item.url);

    final imgUrls = extractImageUrls(html);
    if (imgUrls.isEmpty) {
      for (final img in doc.querySelectorAll('img[src*="static.galleryepic.xyz/image/"]')) {
        final src = img.attributes['src']?.trim() ?? '';
        if (src.isNotEmpty && !imgUrls.contains(src)) imgUrls.add(src);
      }
    }
    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1')?.text ?? item.title,
    );
    final ogCover =
        doc.querySelector('meta[property="og:image"]')?.attributes['content'] ??
        '';
    final metaDesc =
        doc.querySelector('meta[name="description"]')?.attributes['content'] ??
        '';

    final pages = <SiteGalleryPageEntry>[
      for (int i = 0; i < imgUrls.length; i++)
        SiteGalleryPageEntry(
          index: i + 1,
          pageUrl: imgUrls[i],
          directImageUrl: imgUrls[i],
          headers: headers,
        ),
    ];

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: ogCover.isNotEmpty ? ogCover : item.coverUrl,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      description: SiteParseUtils.cleanText(metaDesc),
      imageHeaders: headers,
    );
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    final pathRe = RegExp(r'^/en/cosplay/(\d+)/?$');

    for (final a in doc.querySelectorAll('a[href^="/en/cosplay/"]')) {
      final href = a.attributes['href'] ?? '';
      if (href.isEmpty) continue;
      final pathOnly = href.split('?').first;
      final m = pathRe.firstMatch(pathOnly);
      final slug =
          m?.group(1) ??
          pathOnly.replaceFirst('/en/cosplay/', '').replaceAll('/', '');
      if (slug.isEmpty) continue;

      final img = a.querySelector('img[src*="static.galleryepic.xyz"], img');
      final title = SiteParseUtils.cleanText(
        a.querySelector('h3')?.text ?? img?.attributes['alt'] ?? slug,
      );
      final author = SiteParseUtils.cleanText(a.querySelector('p')?.text);
      final allText = SiteParseUtils.cleanText(a.text);
      final countMatch = RegExp(r'(\d+)\s*P\b').firstMatch(allText);

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.galleryepic,
          mediaId: slug,
          url: SiteParseUtils.absUrl(baseUrl, '/en/cosplay/$slug'),
          title: title.isEmpty ? slug : title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          badgeText: countMatch != null ? '${countMatch.group(1)}P' : null,
          authorName: author.isEmpty ? null : author,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    return SiteFeedPage(
      items: deduped,
      page: page,
      hasNext: deduped.length >= 12,
    );
  }

  static List<String> extractImageUrls(String html) {
    final unescaped = html
        .replaceAll(r'\\\"', '"')
        .replaceAll(r'\"', '"');
    final urls = <String>[];
    final seen = <String>{};
    final uuidRe = RegExp(
      r'[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}',
      caseSensitive: false,
    );

    for (final arrMatch in RegExp(
      r'"images"\s*:\s*\[([^\]]+)\]',
      dotAll: true,
    ).allMatches(unescaped)) {
      for (final m in uuidRe.allMatches(arrMatch.group(1)!)) {
        final url = 'https://static.galleryepic.xyz/image/${m.group(0)!}';
        if (seen.add(url)) urls.add(url);
      }
    }

    if (urls.isEmpty) {
      for (final m in uuidRe.allMatches(unescaped)) {
        final url = 'https://static.galleryepic.xyz/image/${m.group(0)!}';
        if (seen.add(url)) urls.add(url);
      }
    }
    return urls;
  }
}
