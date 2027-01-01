import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';

// =============================================================================
// 1 & 2. E-Hentai & ExHentai
// =============================================================================
class EhAdapter extends MultiSiteAdapter {
  const EhAdapter({required super.siteId, required super.http});

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    late final String url;
    if (cursor != null && cursor.isNotEmpty) {
      url = cursor;
    } else {
      final fCatsFilter = (filters['f_cats'] ?? '').trim();
      final langFilter = (filters['lang'] ?? '').trim();
      final minRating = (filters['f_srdd'] ?? '').trim();
      final fCats = fCatsFilter.isNotEmpty
          ? int.tryParse(fCatsFilter)
          : switch (tabKey) {
              'cat_2' => 1021, // Doujinshi
              'cat_4' => 1019, // Manga
              'cat_8' => 1015, // Artist CG
              'cat_16' => 1007, // Game CG
              _ => null,
            };
      final params = <String>[
        if (fCats != null) 'f_cats=$fCats',
        if (langFilter.isNotEmpty)
          'f_search=${Uri.encodeQueryComponent(langFilter)}',
        if (minRating.isNotEmpty) 'f_sr=on&f_srdd=$minRating',
        'inline_set=dm_l',
      ];
      url = '$baseUrl/?${params.join('&')}';
    }
    final html = await http.getText(url, siteId: siteId);
    return parseFeedHtml(
      html,
      siteId: siteId,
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
    if (tabKey == 'popular') {
      final html = await http.getText(
        '$baseUrl/popular?inline_set=dm_l',
        siteId: siteId,
      );
      return parseFeedHtml(
        html,
        siteId: siteId,
        baseUrl: baseUrl,
        page: 1,
        coverHeaders: http.mediaHeadersFor(siteId),
      );
    }

    final tl = switch (tabKey) {
      'tl_13' => '13',
      'tl_12' => '12',
      'tl_11' => '11',
      _ => '15',
    };
    final pIdx = (page - 1).clamp(0, 199);
    // toplist.php 位于 e-hentai.org，ExHentai 也可将条目标识映射至 exhentai.org
    final toplistUrl = 'https://e-hentai.org/toplist.php?tl=$tl&p=$pIdx';
    final html = await http.getText(toplistUrl, siteId: AppSiteId.ehentai);
    return parseToplistHtml(
      html,
      siteId: siteId,
      targetBaseUrl: baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    late final String url;
    if (cursor != null && cursor.isNotEmpty) {
      url = cursor;
    } else {
      final fCats = (filters['f_cats'] ?? '').trim();
      final lang = (filters['lang'] ?? '').trim();
      final minRating = (filters['f_srdd'] ?? '').trim();
      final qParts = <String>[
        query.trim(),
        if (lang.isNotEmpty && !query.contains('language:')) lang,
      ].where((e) => e.isNotEmpty).join(' ');
      final params = <String>[
        'f_search=${Uri.encodeQueryComponent(qParts)}',
        if (fCats.isNotEmpty) 'f_cats=$fCats',
        if (minRating.isNotEmpty) 'f_sr=on&f_srdd=$minRating',
        'inline_set=dm_l',
      ];
      url = '$baseUrl/?${params.join('&')}';
    }
    final html = await http.getText(url, siteId: siteId);
    return parseFeedHtml(
      html,
      siteId: siteId,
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
    final galleryUrl = item.url.isNotEmpty
        ? item.url
        : '$baseUrl/g/${item.mediaId}/';
    final firstHtml = await http.getText(galleryUrl, siteId: siteId);
    final doc = html_parser.parse(firstHtml);
    final headers = http.mediaHeadersFor(siteId, referer: galleryUrl);

    final titleEn = SiteParseUtils.cleanText(doc.querySelector('#gn')?.text);
    final titleJp = SiteParseUtils.cleanText(doc.querySelector('#gj')?.text);
    final title = titleJp.isNotEmpty
        ? titleJp
        : (titleEn.isNotEmpty ? titleEn : item.title);

    var cover = item.coverUrl;
    final gd1Style =
        doc.querySelector('#gd1 div[style], #gd1 [style]')?.attributes['style'] ??
        '';
    final coverMatch = RegExp(
      r'''url\(['"]?([^'")]+)['"]?\)''',
    ).firstMatch(gd1Style);
    if (coverMatch != null) {
      cover = SiteParseUtils.absUrl(baseUrl, coverMatch.group(1));
    }

    int pageCount = 0;
    String? postedOn;
    for (final tr in doc.querySelectorAll('#gdd tr')) {
      final t = SiteParseUtils.cleanText(tr.text);
      if (t.startsWith('Length:')) {
        pageCount =
            int.tryParse(RegExp(r'(\d+)').firstMatch(t)?.group(1) ?? '') ?? 0;
      } else if (t.startsWith('Posted:')) {
        postedOn = t.replaceFirst('Posted:', '').trim();
      }
    }

    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('#taglist a')) {
      final name = SiteParseUtils.cleanText(a.text);
      if (name.isNotEmpty) {
        tags.add(SiteTagLink(name: name, query: name));
      }
      if (tags.length >= 40) break;
    }

    final pageLinks = <String>[];
    void collectLinks(String htmlStr) {
      final d = html_parser.parse(htmlStr);
      for (final a in d.querySelectorAll('#gdt a[href*="/s/"]')) {
        final href = a.attributes['href'] ?? '';
        if (href.isNotEmpty) {
          final abs = SiteParseUtils.absUrl(baseUrl, href);
          if (!pageLinks.contains(abs)) {
            pageLinks.add(abs);
          }
        }
      }
    }

    collectLinks(firstHtml);

    // 探测最大预览页数（table.ptt），补齐其余预览页中的 /s/ 链接
    int maxPreviewIndex = 0;
    for (final a in doc.querySelectorAll('table.ptt a[href]')) {
      final href = a.attributes['href'] ?? '';
      final pVal = int.tryParse(
        RegExp(r'[?&]p=(\d+)').firstMatch(href)?.group(1) ?? '',
      );
      if (pVal != null && pVal > maxPreviewIndex) {
        maxPreviewIndex = pVal;
      }
    }

    if (maxPreviewIndex > 0) {
      final capped = maxPreviewIndex.clamp(1, 15);
      final cleanBase = galleryUrl.split('?').first;
      final futures = <Future<String?>>[];
      for (int p = 1; p <= capped; p++) {
        futures.add(
          http
              .getText('$cleanBase?p=$p', siteId: siteId, referer: galleryUrl)
              .then<String?>((v) => v)
              .catchError((_) => null),
        );
      }
      final extraHtmls = await Future.wait(futures);
      for (final h in extraHtmls) {
        if (h != null && h.isNotEmpty) collectLinks(h);
      }
    }

    final pages = <SiteGalleryPageEntry>[
      for (int i = 0; i < pageLinks.length; i++)
        SiteGalleryPageEntry(
          index: i + 1,
          pageUrl: pageLinks[i],
          referer: pageLinks[i],
          headers: headers,
        ),
    ];

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title,
        coverUrl: cover,
        badgeText: '${pageCount > 0 ? pageCount : pages.length}P',
      ),
      pageCount: pageCount > 0 ? pageCount : pages.length,
      pages: pages,
      tags: tags,
      postedOn: postedOn,
      imageHeaders: headers,
      needsLazyImageResolve: true,
    );
  }

  @override
  Future<SiteGalleryPageEntry> resolveLazyPage(
    SiteGalleryPageEntry entry,
  ) async {
    if (entry.directImageUrl != null && entry.directImageUrl!.isNotEmpty) {
      return entry;
    }
    String html = await http.getText(entry.pageUrl, siteId: siteId);
    String imgUrl = _extractShowImageUrl(html, baseUrl);
    if (imgUrl.isEmpty ||
        imgUrl.contains('509.gif') ||
        imgUrl.contains('509s.gif')) {
      final nlToken = RegExp(r"nl\('([^']+)'\)").firstMatch(html)?.group(1);
      if (nlToken != null && nlToken.isNotEmpty) {
        final sep = entry.pageUrl.contains('?') ? '&' : '?';
        html = await http.getText(
          '${entry.pageUrl}${sep}nl=$nlToken',
          siteId: siteId,
        );
        imgUrl = _extractShowImageUrl(html, baseUrl);
      }
    }
    return entry.copyWith(
      directImageUrl: imgUrl,
      headers: http.mediaHeadersFor(
        siteId,
        referer: entry.pageUrl,
        targetUrl: imgUrl,
      ),
    );
  }

  static String _extractShowImageUrl(String html, String baseUrl) {
    final doc = html_parser.parse(html);
    final src = doc.querySelector('img#img')?.attributes['src'] ?? '';
    return SiteParseUtils.absUrl(baseUrl, src);
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required AppSiteId siteId,
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    final gidRe = RegExp(r'/g/(\d+)/([0-9a-f]+)/?');

    // 列表模式 table.itg tr
    for (final tr in doc.querySelectorAll('table.itg tr')) {
      final link = tr.querySelector('.glname a[href*="/g/"], a[href*="/g/"]');
      final href = link?.attributes['href'] ?? '';
      final m = gidRe.firstMatch(href);
      if (m == null) continue;
      final mediaId = '${m.group(1)}/${m.group(2)}';
      final title = SiteParseUtils.cleanText(
        tr.querySelector('.glink')?.text ?? link?.text ?? mediaId,
      );
      final img = tr.querySelector('.glthumb img, img');
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final cat = SiteParseUtils.cleanText(tr.querySelector('.cn, .cs')?.text);

      String? pagesText;
      for (final div in tr.querySelectorAll('div')) {
        final t = SiteParseUtils.cleanText(div.text);
        if (RegExp(r'^\d+\s*pages?$', caseSensitive: false).hasMatch(t)) {
          pagesText = t.replaceAll(RegExp(r'\s*pages?', caseSensitive: false), 'P');
          break;
        }
      }

      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: mediaId,
          url: SiteParseUtils.absUrl(baseUrl, href),
          title: title,
          coverUrl: cover,
          badgeText: pagesText,
          categoryLabel: cat.isEmpty ? null : cat,
          coverHeaders: coverHeaders,
        ),
      );
    }

    // 缩略图模式 div.gl1t（如部分页面返回缩略图布局）
    if (items.isEmpty) {
      for (final card in doc.querySelectorAll('div.gl1t')) {
        final link = card.querySelector('a[href*="/g/"]');
        final href = link?.attributes['href'] ?? '';
        final m = gidRe.firstMatch(href);
        if (m == null) continue;
        final mediaId = '${m.group(1)}/${m.group(2)}';
        final img = card.querySelector('img');
        final title = SiteParseUtils.cleanText(
          card.querySelector('.gl4t, .glink')?.text ??
              img?.attributes['alt'] ??
              mediaId,
        );
        items.add(
          SiteMediaItem(
            siteId: siteId,
            mediaId: mediaId,
            url: SiteParseUtils.absUrl(baseUrl, href),
            title: title,
            coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
            coverHeaders: coverHeaders,
          ),
        );
      }
    }

    final nextHref = doc.querySelector('a#unext[href]')?.attributes['href'];
    final nextCursor = nextHref != null && nextHref.isNotEmpty
        ? SiteParseUtils.absUrl(baseUrl, nextHref)
        : null;

    return SiteFeedPage(
      items: SiteParseUtils.dedupeById(items),
      page: page,
      hasNext: nextCursor != null,
      nextCursor: nextCursor,
    );
  }

  static SiteFeedPage parseToplistHtml(
    String html, {
    required AppSiteId siteId,
    required String targetBaseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    final gidRe = RegExp(r'/g/(\d+)/([0-9a-f]+)/?');

    for (final tr in doc.querySelectorAll('table.itg tr')) {
      final link = tr.querySelector('a[href*="/g/"]');
      final href = link?.attributes['href'] ?? '';
      final m = gidRe.firstMatch(href);
      if (m == null) continue;
      final gid = m.group(1)!;
      final token = m.group(2)!;
      final mediaId = '$gid/$token';
      final title = SiteParseUtils.cleanText(
        tr.querySelector('.glink')?.text ?? link?.text ?? mediaId,
      );
      final img = tr.querySelector('img');
      final cover = SiteParseUtils.firstImgSrc(img, 'https://e-hentai.org');
      final cat = SiteParseUtils.cleanText(tr.querySelector('.cn, .cs')?.text);

      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: mediaId,
          url: '$targetBaseUrl/g/$gid/$token/',
          title: title,
          coverUrl: cover,
          categoryLabel: cat.isEmpty ? null : cat,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    return SiteFeedPage(
      items: deduped,
      page: page,
      hasNext: deduped.length >= 25 && page < 50,
    );
  }
}

// =============================================================================
// 3. nhentai (JSON API v2)
// =============================================================================
class NhentaiAdapter extends MultiSiteAdapter {
  NhentaiAdapter({required super.http}) : super(siteId: AppSiteId.nhentai);

  String _imageServer = 'https://i1.nhentai.net';
  String _thumbServer = 'https://t1.nhentai.net';
  bool _cdnLoaded = false;

  Future<void> _ensureCdn() async {
    if (_cdnLoaded) return;
    try {
      final data = await http.getJson('$baseUrl/api/v2/cdn', siteId: siteId);
      if (data is Map) {
        final imgList = data['image_servers'];
        final thumbList = data['thumb_servers'];
        if (imgList is List && imgList.isNotEmpty) {
          _imageServer = _normalizeOrigin(imgList.first.toString());
        }
        if (thumbList is List && thumbList.isNotEmpty) {
          _thumbServer = _normalizeOrigin(thumbList.first.toString());
        }
      }
      _cdnLoaded = true;
    } catch (_) {
      _cdnLoaded = true;
    }
  }

  static String _normalizeOrigin(String raw) {
    var s = raw.trim();
    if (s.startsWith('//')) s = 'https:$s';
    if (!s.startsWith('http')) s = 'https://$s';
    return s.endsWith('/') ? s.substring(0, s.length - 1) : s;
  }

  String _resolveCdnUrl(String server, String path) {
    if (path.isEmpty) return '';
    if (path.startsWith('http')) return path;
    if (path.startsWith('//')) return 'https:$path';
    return path.startsWith('/') ? '$server$path' : '$server/$path';
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    await _ensureCdn();
    final lang = (filters['lang'] ?? '').trim();
    final cat = (filters['cat'] ?? '').trim();
    final sort = (filters['sort'] ?? '').trim();
    final terms = <String>[
      if (lang.isNotEmpty)
        lang
      else if (tabKey == 'chinese')
        'language:chinese',
      if (cat.isNotEmpty)
        cat
      else if (tabKey == 'doujinshi')
        'category:doujinshi'
      else if (tabKey == 'manga')
        'category:manga',
    ];
    final effectiveSort = sort.isNotEmpty ? sort : 'date';
    final url = (terms.isEmpty && sort.isEmpty)
        ? '$baseUrl/api/v2/galleries?page=$page'
        : '$baseUrl/api/v2/search?query=${Uri.encodeQueryComponent(terms.isEmpty ? 'pages:>0' : terms.join(' '))}&sort=$effectiveSort&page=$page';
    final json = await http.getJson(url, siteId: siteId);
    return _parseFeedJson(json, page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    await _ensureCdn();
    final lang = (filters['lang'] ?? '').trim();
    final cat = (filters['cat'] ?? '').trim();
    if (lang.isNotEmpty || cat.isNotEmpty) {
      final sort = switch (tabKey) {
        'popular-today' => 'popular-today',
        'popular-week' => 'popular-week',
        _ => 'popular',
      };
      final q = [
        if (lang.isNotEmpty) lang,
        if (cat.isNotEmpty) cat,
      ].join(' ');
      final json = await http.getJson(
        '$baseUrl/api/v2/search?query=${Uri.encodeQueryComponent(q)}&sort=$sort&page=$page',
        siteId: siteId,
      );
      return _parseFeedJson(json, page);
    }
    final url = switch (tabKey) {
      'popular-today' =>
        '$baseUrl/api/v2/search?query=${Uri.encodeQueryComponent('pages:>0')}&sort=popular-today&page=$page',
      'popular-week' =>
        '$baseUrl/api/v2/search?query=${Uri.encodeQueryComponent('pages:>0')}&sort=popular-week&page=$page',
      'popular-cn' =>
        '$baseUrl/api/v2/search?query=${Uri.encodeQueryComponent('language:chinese')}&sort=popular&page=$page',
      _ => '$baseUrl/api/v2/galleries/popular?page=$page',
    };
    final json = await http.getJson(url, siteId: siteId);
    return _parseFeedJson(json, page);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    await _ensureCdn();
    final lang = (filters['lang'] ?? '').trim();
    final cat = (filters['cat'] ?? '').trim();
    final sort = (filters['sort'] ?? '').trim();
    final qParts = <String>[
      query.trim(),
      if (lang.isNotEmpty && !query.contains('language:')) lang,
      if (cat.isNotEmpty && !query.contains('category:')) cat,
    ].where((e) => e.isNotEmpty).join(' ');
    final q = Uri.encodeQueryComponent(qParts);
    final effectiveSort = sort.isNotEmpty ? sort : 'date';
    final json = await http.getJson(
      '$baseUrl/api/v2/search?query=$q&sort=$effectiveSort&page=$page',
      siteId: siteId,
    );
    return _parseFeedJson(json, page);
  }

  SiteFeedPage _parseFeedJson(dynamic json, int page) {
    final headers = http.mediaHeadersFor(siteId);
    final list = (json is Map && json['result'] is List)
        ? (json['result'] as List)
        : (json is List ? json : const []);
    final numPagesTotal = json is Map ? (json['num_pages'] as int?) : null;
    final items = <SiteMediaItem>[];

    for (final raw in list) {
      if (raw is! Map) continue;
      final id = raw['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final title = _extractTitle(raw);
      final cover = _extractCover(raw);
      final pagesCount = raw['num_pages'];
      final favs = raw['num_favorites'];

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.nhentai,
          mediaId: id,
          url: '$baseUrl/g/$id/',
          title: title.isEmpty ? '#$id' : title,
          coverUrl: cover,
          badgeText: pagesCount != null ? '${pagesCount}P' : null,
          viewsText: favs != null ? '♥ $favs' : null,
          coverHeaders: headers,
        ),
      );
    }

    return SiteFeedPage(
      items: SiteParseUtils.dedupeById(items),
      page: page,
      hasNext: numPagesTotal != null ? page < numPagesTotal : items.length >= 20,
      totalPages: numPagesTotal,
    );
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    await _ensureCdn();
    final json = await http.getJson(
      '$baseUrl/api/v2/galleries/${item.mediaId}',
      siteId: siteId,
    );
    final headers = http.mediaHeadersFor(siteId);
    if (json is! Map) {
      throw Exception('无法解析 nhentai 画廊详情');
    }

    final title = _extractTitle(json);
    final cover = _extractCover(json);
    final pages = <SiteGalleryPageEntry>[];

    final rawPages = json['pages'];
    if (rawPages is List) {
      for (int i = 0; i < rawPages.length; i++) {
        final p = rawPages[i];
        if (p is Map && p['path'] is String) {
          final imgUrl = _resolveCdnUrl(_imageServer, p['path'] as String);
          pages.add(
            SiteGalleryPageEntry(
              index: (p['number'] as int?) ?? (i + 1),
              pageUrl: imgUrl,
              directImageUrl: imgUrl,
              headers: headers,
            ),
          );
        }
      }
    }

    // 兼容旧版 images.pages 结构
    if (pages.isEmpty && json['images'] is Map && json['media_id'] != null) {
      final mediaId = json['media_id'].toString();
      final legacyPages = (json['images'] as Map)['pages'];
      if (legacyPages is List) {
        for (int i = 0; i < legacyPages.length; i++) {
          final p = legacyPages[i];
          final ext = switch (p is Map ? p['t'] : 'j') {
            'p' => 'png',
            'g' => 'gif',
            'w' => 'webp',
            _ => 'jpg',
          };
          final imgUrl = '$_imageServer/galleries/$mediaId/${i + 1}.$ext';
          pages.add(
            SiteGalleryPageEntry(
              index: i + 1,
              pageUrl: imgUrl,
              directImageUrl: imgUrl,
              headers: headers,
            ),
          );
        }
      }
    }

    final tags = <SiteTagLink>[];
    if (json['tags'] is List) {
      for (final t in json['tags'] as List) {
        if (t is Map && t['name'] is String) {
          tags.add(
            SiteTagLink(
              name: t['name'] as String,
              query: t['name'] as String,
              group: (t['type'] as String?) ?? 'tag',
            ),
          );
        }
      }
    }

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover.isNotEmpty ? cover : item.coverUrl,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      tags: tags,
      imageHeaders: headers,
    );
  }

  String _extractTitle(Map raw) {
    final t = raw['title'];
    if (t is String) return t;
    if (t is Map) {
      return (t['japanese'] as String?)?.trim().isNotEmpty == true
          ? (t['japanese'] as String).trim()
          : (t['english'] as String?)?.trim().isNotEmpty == true
          ? (t['english'] as String).trim()
          : (t['pretty'] as String?)?.trim() ?? '';
    }
    return '';
  }

  String _extractCover(Map raw) {
    final thumb = raw['thumbnail'];
    if (thumb is String && thumb.isNotEmpty) {
      return _resolveCdnUrl(_thumbServer, thumb);
    }
    if (thumb is Map && thumb['path'] is String) {
      return _resolveCdnUrl(_thumbServer, thumb['path'] as String);
    }
    final cover = raw['cover'];
    if (cover is Map && cover['path'] is String) {
      return _resolveCdnUrl(_thumbServer, cover['path'] as String);
    }
    if (raw['media_id'] != null) {
      return '$_thumbServer/galleries/${raw['media_id']}/cover.jpg';
    }
    return '';
  }
}

// =============================================================================
// 4. Hitomi (gg.js 路由 + Range .nozomi + galleries/{id}.js)
// =============================================================================
class HitomiGgConfig {
  final String prefix;
  final int defaultO;
  final Map<int, int> overrides;

  const HitomiGgConfig({
    required this.prefix,
    required this.defaultO,
    required this.overrides,
  });

  static HitomiGgConfig parse(String js) {
    final prefix =
        RegExp(r'''\bb\s*:\s*['"]([0-9]+/)['"]''').firstMatch(js)?.group(1) ??
        '';
    final defaultO =
        int.tryParse(
          RegExp(r'var\s+o\s*=\s*([01])\s*;').firstMatch(js)?.group(1) ?? '0',
        ) ??
        0;
    final overrides = <int, int>{};
    for (final m in RegExp(
      r'((?:\s*case\s+\d+\s*:)+)\s*o\s*=\s*([01])\s*;\s*break\s*;',
    ).allMatches(js)) {
      final val = int.tryParse(m.group(2) ?? '0') ?? 0;
      for (final c in RegExp(r'case\s+(\d+)\s*:').allMatches(m.group(1)!)) {
        final key = int.tryParse(c.group(1)!);
        if (key != null) overrides[key] = val;
      }
    }
    return HitomiGgConfig(
      prefix: prefix,
      defaultO: defaultO,
      overrides: overrides,
    );
  }

  int bucketForHash(String hash) {
    if (hash.length < 64) return 0;
    final hex = '${hash[63]}${hash.substring(61, 63)}';
    return int.tryParse(hex, radix: 16) ?? 0;
  }

  int routeO(String hash) {
    final b = bucketForHash(hash);
    return overrides[b] ?? defaultO;
  }

  String imageUrl(String hash) {
    final b = bucketForHash(hash);
    final o = routeO(hash);
    return 'https://w${o + 1}.gold-usergeneratedcontent.net/$prefix$b/$hash.webp';
  }

  String thumbUrl(String hash) {
    final o = routeO(hash);
    final sub = String.fromCharCode(97 + o);
    return 'https://${sub}tn.gold-usergeneratedcontent.net/webpbigtn/${hash[63]}/${hash.substring(61, 63)}/$hash.webp';
  }
}

class HitomiAdapter extends MultiSiteAdapter {
  HitomiAdapter({required super.http}) : super(siteId: AppSiteId.hitomi);

  static const String _ltn = 'https://ltn.gold-usergeneratedcontent.net';
  static const int _pageSize = 20;

  HitomiGgConfig? _gg;
  DateTime? _ggFetchedAt;

  Future<HitomiGgConfig> _getGg() async {
    if (_gg != null &&
        _ggFetchedAt != null &&
        DateTime.now().difference(_ggFetchedAt!).inMinutes < 15) {
      return _gg!;
    }
    final js = await http.getText(
      '$_ltn/gg.js',
      siteId: siteId,
      referer: 'https://hitomi.la/',
      detectChallenge: false,
    );
    _gg = HitomiGgConfig.parse(js);
    _ggFetchedAt = DateTime.now();
    return _gg!;
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final lang = (filters['lang'] ?? '').trim();
    final type = (filters['type'] ?? '').trim();
    final effLang = lang.isNotEmpty
        ? lang
        : (tabKey == 'chinese' ? 'chinese' : 'all');
    final effType = type.isNotEmpty
        ? type
        : switch (tabKey) {
            'doujinshi' => 'doujinshi',
            'manga' => 'manga',
            'artistcg' => 'artistcg',
            _ => '',
          };
    final nozomiPath = effType.isNotEmpty
        ? '/type/$effType-$effLang.nozomi'
        : '/index-$effLang.nozomi';
    return _fetchNozomiPage(nozomiPath, page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final lang = (filters['lang'] ?? '').trim();
    final effLang = lang.isNotEmpty ? lang : 'all';
    final period = switch (tabKey) {
      'week' => 'week',
      'month' => 'month',
      'year' => 'year',
      _ => 'today',
    };
    return _fetchNozomiPage('/popular/$period-$effLang.nozomi', page);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final q = query.trim();
    if (RegExp(r'^\d{4,10}$').hasMatch(q)) {
      final gg = await _getGg();
      final item = await _fetchGalleryCard(int.parse(q), gg);
      return SiteFeedPage(
        items: item != null ? [item] : const [],
        page: 1,
        hasNext: false,
      );
    }
    final lang = (filters['lang'] ?? '').trim();
    final effLang = lang.isNotEmpty ? lang : 'all';
    final slug = Uri.encodeComponent(q.toLowerCase().replaceAll(' ', '_'));
    try {
      return await _fetchNozomiPage('/tag/$slug-$effLang.nozomi', page);
    } catch (_) {
      return _fetchNozomiPage('/n/tag/$slug-$effLang.nozomi', page);
    }
  }

  Future<SiteFeedPage> _fetchNozomiPage(String path, int page) async {
    final gg = await _getGg();
    final start = (page - 1) * _pageSize * 4;
    final end = start + _pageSize * 4 - 1;
    final bytes = await http.getBytes(
      '$_ltn$path',
      siteId: siteId,
      referer: 'https://hitomi.la/',
      rangeHeader: 'bytes=$start-$end',
    );
    final ids = parseNozomiIds(bytes);
    final cards = await Future.wait(
      ids.map((id) => _fetchGalleryCard(id, gg)),
    );
    final items = cards.whereType<SiteMediaItem>().toList(growable: false);
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: ids.length >= _pageSize,
    );
  }

  static List<int> parseNozomiIds(Uint8List bytes) {
    final count = bytes.length ~/ 4;
    final data = ByteData.sublistView(bytes);
    final ids = <int>[];
    for (int i = 0; i < count; i++) {
      ids.add(data.getInt32(i * 4, Endian.big));
    }
    return ids;
  }

  Future<SiteMediaItem?> _fetchGalleryCard(int id, HitomiGgConfig gg) async {
    try {
      final js = await http.getText(
        '$_ltn/galleries/$id.js',
        siteId: siteId,
        referer: 'https://hitomi.la/',
        detectChallenge: false,
      );
      final map = _decodeGalleryJs(js);
      if (map == null) return null;
      final title =
          (map['japanese_title'] as String?)?.trim().isNotEmpty == true
          ? (map['japanese_title'] as String).trim()
          : (map['title'] as String?)?.trim() ?? '#$id';
      final files = map['files'] is List ? map['files'] as List : const [];
      String cover = '';
      if (files.isNotEmpty && files.first is Map && files.first['hash'] is String) {
        cover = gg.thumbUrl(files.first['hash'] as String);
      }
      final artists = map['artists'] is List
          ? (map['artists'] as List)
                .whereType<Map>()
                .map((e) => e['artist']?.toString() ?? '')
                .where((s) => s.isNotEmpty)
                .join(', ')
          : null;

      return SiteMediaItem(
        siteId: AppSiteId.hitomi,
        mediaId: '$id',
        url: 'https://hitomi.la/galleries/$id.html',
        title: title,
        coverUrl: cover,
        badgeText: files.isNotEmpty ? '${files.length}P' : null,
        authorName: artists?.isNotEmpty == true ? artists : null,
        categoryLabel: map['type']?.toString(),
        coverHeaders: http.mediaHeadersFor(
          siteId,
          referer: 'https://hitomi.la/',
        ),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final gg = await _getGg();
    final js = await http.getText(
      '$_ltn/galleries/${item.mediaId}.js',
      siteId: siteId,
      referer: 'https://hitomi.la/',
      detectChallenge: false,
    );
    final map = _decodeGalleryJs(js);
    if (map == null) {
      throw Exception('无法解析 Hitomi 画廊数据');
    }
    final headers = http.mediaHeadersFor(siteId, referer: 'https://hitomi.la/');
    final files = map['files'] is List ? map['files'] as List : const [];
    final pages = <SiteGalleryPageEntry>[];
    for (int i = 0; i < files.length; i++) {
      final f = files[i];
      if (f is Map && f['hash'] is String) {
        final imgUrl = gg.imageUrl(f['hash'] as String);
        pages.add(
          SiteGalleryPageEntry(
            index: i + 1,
            pageUrl: imgUrl,
            directImageUrl: imgUrl,
            referer: 'https://hitomi.la/',
            headers: headers,
          ),
        );
      }
    }

    final tags = <SiteTagLink>[];
    if (map['tags'] is List) {
      for (final t in map['tags'] as List) {
        if (t is Map && t['tag'] is String) {
          tags.add(SiteTagLink(name: t['tag'] as String, query: t['tag'] as String));
        }
      }
    }

    final title =
        (map['japanese_title'] as String?)?.trim().isNotEmpty == true
        ? (map['japanese_title'] as String).trim()
        : (map['title'] as String?)?.trim() ?? item.title;

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      tags: tags,
      postedOn: map['date']?.toString(),
      imageHeaders: headers,
    );
  }

  static Map<String, dynamic>? _decodeGalleryJs(String js) {
    final idx = js.indexOf('{');
    if (idx < 0) return null;
    try {
      final decoded = jsonDecode(js.substring(idx));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}

// =============================================================================
// 5. WNACG (https://www.wnacg.com / https://www.wnacg.ru)
//    同时兼容桌面版 (.gallary_item) 与移动版 (ul.col_2#classify_container li)
// =============================================================================
class WnacgAdapter extends MultiSiteAdapter {
  const WnacgAdapter({required super.http}) : super(siteId: AppSiteId.wnacg);

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final cate = (filters['cate'] ?? '').trim();
    final path = cate.isNotEmpty
        ? '/albums-index-page-$page-cate-$cate.html'
        : switch (tabKey) {
            'cate_1' => '/albums-index-page-$page-cate-1.html',
            'cate_5' => '/albums-index-page-$page-cate-5.html',
            'cate_9' => '/albums-index-page-$page-cate-9.html',
            'cate_12' => '/albums-index-page-$page-cate-12.html',
            _ => '/albums-index-page-$page.html',
          };
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: path,
    );
    return parseFeedHtml(
      res.body,
      baseUrl: res.baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId, referer: '${res.baseUrl}/'),
    );
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final cate = (filters['cate'] ?? '').trim();
    final path = cate.isNotEmpty
        ? '/albums-index-page-$page-cate-$cate.html'
        : switch (tabKey) {
            'hot_doujin' => '/albums-index-page-$page-cate-1.html',
            'hot_tankoubon' => '/albums-index-page-$page-cate-5.html',
            _ => '/albums-index-page-$page.html',
          };
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: path,
    );
    final parsed = parseFeedHtml(
      res.body,
      baseUrl: res.baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId, referer: '${res.baseUrl}/'),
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
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: '/search/index.php?q=$q&p=$page&s=create_time_DESC',
    );
    return parseFeedHtml(
      res.body,
      baseUrl: res.baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId, referer: '${res.baseUrl}/'),
    );
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final aid = item.mediaId;
    final infoRes = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: '/photos-index-aid-$aid.html',
    );
    final activeBase = infoRes.baseUrl;
    final infoUrl = '$activeBase/photos-index-aid-$aid.html';
    final galleryJsUrl = '$activeBase/photos-gallery-aid-$aid.html';

    final galleryJs = await http.getText(
      galleryJsUrl,
      siteId: siteId,
      referer: infoUrl,
    );

    return parseDetailHtml(
      infoHtml: infoRes.body,
      galleryJs: galleryJs,
      item: item,
      baseUrl: activeBase,
      imageHeaders: http.mediaHeadersFor(siteId, referer: infoUrl),
    );
  }

  /// 解析 WNACG 详情页（兼容桌面版与移动版 HTML）与图集 JS
  static SiteGalleryDetail parseDetailHtml({
    required String infoHtml,
    required String galleryJs,
    required SiteMediaItem item,
    required String baseUrl,
    Map<String, String> imageHeaders = const {},
  }) {
    final doc = html_parser.parse(infoHtml);
    final rawTitle = SiteParseUtils.cleanText(
      doc.querySelector('#comicName, #bodywrap h2, h2')?.text,
    );
    final fallbackTitle = SiteParseUtils.cleanText(
      doc
          .querySelector('title')
          ?.text
          .replaceFirst(RegExp(r'\s*-\s*紳士漫畫.*$|\s*-\s*绅士漫画.*$'), ''),
    );
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : (fallbackTitle.isNotEmpty ? fallbackTitle : item.title);

    final cover = SiteParseUtils.firstImgSrc(
      doc.querySelector('#Cover img, .uwthumb img, .Introduct_Sub .pic img'),
      baseUrl,
    );

    final author = SiteParseUtils.cleanText(
      doc.querySelector('.introName, .uwuinfo p')?.text,
    );

    var desc = SiteParseUtils.cleanText(doc.querySelector('.uwconn')?.text);
    if (desc.isEmpty) {
      final metaParts = <String>[];
      for (final p in doc.querySelectorAll('.sub_r p.txtItme')) {
        final t = SiteParseUtils.cleanText(p.text);
        if (t.isNotEmpty) metaParts.add(t);
      }
      desc = metaParts.join(' · ');
    }

    final tags = <SiteTagLink>[];
    final seenTags = <String>{};
    for (final a in doc.querySelectorAll(
      '.addtags a.tagshow, a.dv-tag, a[href*="albums-index-tag-"]',
    )) {
      final t = SiteParseUtils.cleanText(a.text);
      if (t.isNotEmpty && seenTags.add(t.toLowerCase())) {
        tags.add(SiteTagLink(name: t, query: t));
      }
    }

    final imgUrls = extractGalleryImageUrls(galleryJs, baseUrl);
    final pages = <SiteGalleryPageEntry>[
      for (int i = 0; i < imgUrls.length; i++)
        SiteGalleryPageEntry(
          index: i + 1,
          pageUrl: imgUrls[i],
          directImageUrl: imgUrls[i],
          headers: imageHeaders,
        ),
    ];

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover.isNotEmpty ? cover : item.coverUrl,
        authorName: author.isNotEmpty ? author : item.authorName,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      tags: tags,
      description: desc,
      imageHeaders: imageHeaders,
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
    final idRe = RegExp(r'-aid-(\d+)\.html');
    final pageCountRe = RegExp(r'(\d+)\s*(?:[張张][圖图]片|P\b)', caseSensitive: false);

    // 1. 桌面版卡片 (.gallary_item) 与移动版列表 (#classify_container li / ul.col_2 li)
    var cards = doc.querySelectorAll('.gallary_item');
    if (cards.isEmpty) {
      cards = doc.querySelectorAll('#classify_container > li, ul.col_2 > li');
    }

    for (final card in cards) {
      final link = card.querySelector(
        '.title > a[href*="-aid-"], a.txtA[href*="-aid-"], a.ImgA[href*="-aid-"], a[href*="-aid-"]',
      );
      final href = link?.attributes['href'] ?? '';
      final id = idRe.firstMatch(href)?.group(1) ?? '';
      if (id.isEmpty) continue;

      final img = card.querySelector('img');
      final titleEl = card.querySelector('.title > a, a.txtA, a.ImgA > span');
      final rawTitle = SiteParseUtils.cleanText(
        titleEl?.attributes['title'] ??
            titleEl?.text ??
            link?.attributes['title'] ??
            link?.text ??
            img?.attributes['alt'] ??
            '',
      );
      final title = rawTitle.isNotEmpty ? rawTitle : '#$id';
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final infoText = SiteParseUtils.cleanText(
        card.querySelector('.info_col, span.info, .info')?.text,
      );
      final pagesNum = pageCountRe.firstMatch(infoText)?.group(1);

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.wnacg,
          mediaId: id,
          url: SiteParseUtils.absUrl(baseUrl, href),
          title: title,
          coverUrl: cover,
          badgeText: pagesNum != null ? '${pagesNum}P' : null,
          coverHeaders: coverHeaders,
        ),
      );
    }

    // 2. 兜底：若未来站方更换外层列表类名，直接扫描所有带图的 -aid- 链接
    if (items.isEmpty) {
      for (final a in doc.querySelectorAll('a[href*="-aid-"]')) {
        final href = a.attributes['href'] ?? '';
        final id = idRe.firstMatch(href)?.group(1) ?? '';
        if (id.isEmpty) continue;
        final img = a.querySelector('img') ?? a.parent?.querySelector('img');
        final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
        if (cover.isEmpty) continue;
        final spanText = SiteParseUtils.cleanText(a.querySelector('span')?.text);
        final anchorText = SiteParseUtils.cleanText(a.text);
        final rawTitle = SiteParseUtils.cleanText(
          a.attributes['title'] ??
              (spanText.isNotEmpty
                  ? spanText
                  : (anchorText.isNotEmpty
                        ? anchorText
                        : img?.attributes['alt'] ?? '')),
        );
        items.add(
          SiteMediaItem(
            siteId: AppSiteId.wnacg,
            mediaId: id,
            url: SiteParseUtils.absUrl(baseUrl, href),
            title: rawTitle.isNotEmpty ? rawTitle : '#$id',
            coverUrl: cover,
            coverHeaders: coverHeaders,
          ),
        );
      }
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector(
              '.paginator .next a, a.next, a[href*="albums-index-page-${page + 1}"]',
            ) !=
            null ||
        deduped.length >= 12;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }

  static List<String> extractGalleryImageUrls(String js, String baseUrl) {
    final cleaned = js
        .replaceAll(r'\"', '"')
        .replaceAll(r'\/', '/')
        .replaceAll(r"\'", "'");
    final urls = <String>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''url\s*:\s*fast_img_host\s*\+\s*["']([^"']+)["']|url\s*:\s*["']((?:https?:)?//[^"']+)["']''',
    ).allMatches(cleaned)) {
      final raw = m.group(1) ?? m.group(2) ?? '';
      if (raw.isEmpty || raw.contains('shoucang.jpg')) continue;
      final abs = SiteParseUtils.absUrl(baseUrl, raw);
      if (abs.isNotEmpty && seen.add(abs)) {
        urls.add(abs);
      }
    }
    return urls;
  }
}

// =============================================================================
// 6. JMComic (自动镜像 + 原生榜单 + 精确分条拼图还原)
// =============================================================================
class JmcomicAdapter extends MultiSiteAdapter {
  const JmcomicAdapter({required super.http})
    : super(siteId: AppSiteId.jmcomic);

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final order = tabKey == 'mp' ? 'mp' : 'mr';
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: '/albums?o=$order&page=$page',
    );
    return parseFeedHtml(
      res.body,
      baseUrl: res.baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId, referer: '${res.baseUrl}/'),
    );
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final order = switch (tabKey) {
      'mv_t' => 'mv_t',
      'mv_w' => 'mv_w',
      'mv_m' => 'mv_m',
      'tf' => 'tf',
      _ => 'mv',
    };
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: '/albums?o=$order&page=$page',
    );
    return parseFeedHtml(
      res.body,
      baseUrl: res.baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId, referer: '${res.baseUrl}/'),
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
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: '/search/photos?search_query=$q&page=$page',
    );
    return parseFeedHtml(
      res.body,
      baseUrl: res.baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId, referer: '${res.baseUrl}/'),
    );
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final albumRes = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: '/album/${item.mediaId}',
    );
    final workingBase = albumRes.baseUrl;
    final albumDoc = html_parser.parse(albumRes.body);

    final title = SiteParseUtils.cleanText(
      albumDoc.querySelector('#book-name, h1')?.text ?? item.title,
    );
    final cover = SiteParseUtils.firstImgSrc(
      albumDoc.querySelector('img[itemprop="image"], .thumb-overlay img'),
      workingBase,
    );

    final episodes = <SiteGalleryEpisode>[];
    final seenEp = <String>{};
    for (final a in albumDoc.querySelectorAll('#episode-block .episode a[href], .episode a[href*="/photo/"]')) {
      final href = a.attributes['href'] ?? '';
      final id = RegExp(r'/photo/(\d+)').firstMatch(href)?.group(1) ?? '';
      if (id.isEmpty || !seenEp.add(id)) continue;
      final epTitle = SiteParseUtils.cleanText(a.text);
      episodes.add(
        SiteGalleryEpisode(
          id: id,
          title: epTitle.isEmpty ? '第 ${episodes.length + 1} 话' : epTitle,
          url: SiteParseUtils.absUrl(workingBase, href),
        ),
      );
    }

    final tags = <SiteTagLink>[];
    for (final a in albumDoc.querySelectorAll('span[data-type="tags"] a, .tag-block a')) {
      final t = SiteParseUtils.cleanText(a.text);
      if (t.isNotEmpty && t.length <= 28) {
        tags.add(SiteTagLink(name: t, query: t));
      }
      if (tags.length >= 24) break;
    }

    // 决定要加载哪一话的页面
    final targetChapterId = episodeId ??
        (episodes.isNotEmpty
            ? episodes.first.id
            : RegExp(r'/photo/(\d+)')
                      .firstMatch(
                        albumDoc.querySelector('a.reading[href]')?.attributes['href'] ??
                            '',
                      )
                      ?.group(1) ??
                  item.mediaId);

    final chapterRes = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: '/photo/$targetChapterId',
    );
    final chapterUrl = '${chapterRes.baseUrl}/photo/$targetChapterId';
    final headers = http.mediaHeadersFor(siteId, referer: chapterUrl);
    final pages = parseChapterPages(
      chapterRes.body,
      baseUrl: chapterRes.baseUrl,
      chapterId: targetChapterId,
      headers: headers,
    );

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover.isNotEmpty ? cover : item.coverUrl,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      episodes: episodes,
      tags: tags,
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
    final idRe = RegExp(r'/(?:album|photo)/([1-9][0-9]*)');

    final cards = doc.querySelectorAll(
      '.list-col, .thumb-overlay-albums, .thumb-overlay',
    );
    for (final card in cards) {
      final link = card.querySelector('a[href*="/album/"], a[href*="/photo/"]');
      final href = link?.attributes['href'] ?? '';
      final id = idRe.firstMatch(href)?.group(1) ?? '';
      if (id.isEmpty) continue;

      final img = card.querySelector('img');
      final title = SiteParseUtils.cleanText(
        card.querySelector('.video-title, .title-truncate')?.text ??
            img?.attributes['title'] ??
            img?.attributes['alt'] ??
            'JM$id',
      );
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final views = SiteParseUtils.cleanText(
        card.querySelector('.label-loveicon, .views')?.text,
      );

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.jmcomic,
          mediaId: id,
          url: '$baseUrl/album/$id',
          title: title.isEmpty ? 'JM$id' : title,
          coverUrl: cover,
          viewsText: views.isEmpty ? null : views,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector('a.prevnext[rel="next"], ul.pagination li.active + li a') !=
            null ||
        deduped.length >= 16;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }

  static List<SiteGalleryPageEntry> parseChapterPages(
    String html, {
    required String baseUrl,
    required String chapterId,
    Map<String, String> headers = const {},
  }) {
    final doc = html_parser.parse(html);
    final scrambleId =
        int.tryParse(
          RegExp(r'var\s+scramble_id\s*=\s*(\d+)').firstMatch(html)?.group(1) ??
              '220980',
        ) ??
        220980;
    final aid =
        int.tryParse(
          RegExp(r'var\s+aid\s*=\s*(\d+)').firstMatch(html)?.group(1) ??
              chapterId,
        ) ??
        int.tryParse(chapterId) ??
        0;

    final pages = <SiteGalleryPageEntry>[];
    final imgs = doc.querySelectorAll('img[id^="album_photo"]');
    for (int i = 0; i < imgs.length; i++) {
      final img = imgs[i];
      final src = SiteParseUtils.firstImgSrc(img, baseUrl);
      if (src.isEmpty) continue;
      final pageAttr = img.attributes['data-page']?.trim() ?? '';
      final pageId = pageAttr.isNotEmpty
          ? pageAttr
          : RegExp(r'/([^/]+)\.[a-zA-Z0-9]+(?:\?|$)').firstMatch(src)?.group(1) ??
                '${i + 1}'.padLeft(5, '0');
      final hasScrambleClass =
          (img.attributes['class'] ?? '').contains('scramble-page');

      final strips = computeStripCount(
        aid: aid,
        pageId: pageId,
        scrambleId: scrambleId,
        imageUrl: src,
        hasScrambleClass: hasScrambleClass,
      );

      pages.add(
        SiteGalleryPageEntry(
          index: i + 1,
          pageUrl: src,
          directImageUrl: src,
          stripsCount: strips,
          headers: headers,
        ),
      );
    }
    return pages;
  }

  /// JMComic 精确分条数计算（与官方网页 / 参考 APK 完全一致）
  static int computeStripCount({
    required int aid,
    required String pageId,
    required int scrambleId,
    required String imageUrl,
    required bool hasScrambleClass,
  }) {
    if (!hasScrambleClass) return 0;
    if (imageUrl.toLowerCase().contains('.gif')) return 0;
    if (aid < scrambleId) return 0;
    if (aid < 268850) return 10;
    final cleanPageId = pageId.split('.').first;
    final hex = md5.convert(utf8.encode('$aid$cleanPageId')).toString();
    final lastCode = hex.codeUnitAt(hex.length - 1);
    final mod = aid < 421926 ? 10 : 8;
    return (lastCode % mod) * 2 + 2;
  }

  /// 计算还原每个水平条带的 (srcTop, dstTop, stripHeight) 区间
  static List<({int srcTop, int dstTop, int height})> computeStripBounds(
    int totalHeight,
    int strips,
  ) {
    if (strips < 2 || totalHeight <= 0) {
      return [(srcTop: 0, dstTop: 0, height: totalHeight)];
    }
    final base = totalHeight ~/ strips;
    final rem = totalHeight % strips;
    final out = <({int srcTop, int dstTop, int height})>[];
    int dstTop = 0;
    for (int i = 0; i < strips; i++) {
      final h = base + (i == 0 ? rem : 0);
      final srcTop = totalHeight - (i + 1) * base - rem;
      out.add((srcTop: srcTop, dstTop: dstTop, height: h));
      dstTop += h;
    }
    return out;
  }
}
