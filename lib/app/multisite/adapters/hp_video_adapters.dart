import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';

// =============================================================================
// 公共解析辅助（packer 解包 / VOE ROT13 配置解码）
// =============================================================================
class _HpVideoCodec {
  static String decodeJsLiteral(String value) {
    return value.replaceAllMapped(
      RegExp(r'''\\(u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|[\\/'"nrt])'''),
      (m) {
        final esc = m.group(1)!;
        if (esc.startsWith('u') || esc.startsWith('x')) {
          final code = int.tryParse(esc.substring(1), radix: 16);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        }
        return switch (esc) {
          'n' => '\n',
          'r' => '\r',
          't' => '\t',
          _ => esc,
        };
      },
    );
  }

  /// 解包 Dean Edwards p,a,c,k,e,d 字典字符串（静态替换，绝不执行远程脚本）
  static List<String> unpackPackedScripts(String html) {
    final out = <String>[];
    final re = RegExp(
      r'''\}\s*\(\s*'((?:\\.|[^'\\])*)'\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*'((?:\\.|[^'\\])*)'\.split\('\|'\)''',
    );
    for (final m in re.allMatches(html)) {
      final radix = int.tryParse(m.group(2) ?? '') ?? 0;
      final count = int.tryParse(m.group(3) ?? '') ?? 0;
      if (radix < 2 || radix > 62 || count <= 0 || count > 10000) continue;
      final words = decodeJsLiteral(m.group(4)!).split('|');
      final dict = <String, String>{};
      String encode(int n) {
        if (n < radix) {
          return n > 35 ? String.fromCharCode(n + 29) : n.toRadixString(36);
        }
        return encode(n ~/ radix) + encode(n % radix);
      }

      for (int i = 0; i < count && i < words.length; i++) {
        if (words[i].isNotEmpty) dict[encode(i)] = words[i];
      }
      final payload = decodeJsLiteral(m.group(1)!).replaceAllMapped(
        RegExp(r'\b[0-9a-zA-Z]+\b'),
        (w) => dict[w.group(0)!] ?? w.group(0)!,
      );
      out.add(payload);
    }
    return out;
  }

  /// 解码 VOE / io12379storege 的 application/json 块（ROT13 -> 去标记 -> Base64 -> -3 -> 反转 -> Base64）
  static Map<String, dynamic>? decodeVoeEnvelope(String html) {
    final m = RegExp(
      r'''<script\s+type="application/json"[^>]*>\s*(\["[^"<]{16,1048576}"\])\s*</script>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (m == null) return null;
    try {
      final list = jsonDecode(m.group(1)!);
      if (list is! List || list.length != 1 || list.first is! String) {
        return null;
      }
      final raw = list.first as String;
      final rot13 = raw.replaceAllMapped(RegExp(r'[a-zA-Z]'), (c) {
        final code = c.group(0)!.codeUnitAt(0);
        final base = code <= 90 ? 65 : 97;
        return String.fromCharCode(((code - base + 13) % 26) + base);
      });
      var cleaned = rot13;
      for (final mark in const [r'@$', '^^', '~@', '%?', '*~', '!!', '#&']) {
        cleaned = cleaned.replaceAll(mark, '');
      }
      final firstBytes = base64.decode(base64.normalize(cleaned));
      final shifted = String.fromCharCodes(
        firstBytes.map((b) => (b - 3) & 0xFF).toList().reversed,
      );
      final secondBytes = base64.decode(base64.normalize(shifted));
      final decoded = jsonDecode(utf8.decode(secondBytes, allowMalformed: true));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}

// =============================================================================
// 1. HentaiHaven (https://hentaihaven.xxx) — 公开作品 JSON API + HTML 兜底 + JSON-LD HLS
// =============================================================================
class HentaiHavenAdapter extends MultiSiteAdapter {
  const HentaiHavenAdapter({required super.http})
    : super(siteId: AppSiteId.hentaihaven);

  Future<SiteFeedPage> _fetchApi(
    Map<String, dynamic> params,
    int page,
  ) async {
    try {
      final json = await http.getJson(
        '$baseUrl/api/manga/',
        siteId: siteId,
        referer: '$baseUrl/',
        extraHeaders: {'Origin': baseUrl},
        queryParameters: {...params, 'per_page': 20, 'page': page},
      );
      final rows = json is Map && json['data'] is List
          ? json['data'] as List
          : (json is List ? json : const []);
      final headers = http.mediaHeadersFor(siteId);
      final items = <SiteMediaItem>[];
      for (final row in rows) {
        if (row is! Map) continue;
        final slug = row['slug']?.toString().trim() ?? '';
        final rawTitle = row['title'] is Map
            ? row['title']['rendered']?.toString()
            : row['title']?.toString();
        final title = SiteParseUtils.cleanText(
          html_parser.parseFragment(rawTitle ?? '').text,
        );
        if (slug.isEmpty || title.isEmpty) continue;
        final thumbPath =
            (row['meta'] is Map ? row['meta']['vraven_remote_thumbnail'] : null)
                ?.toString() ??
            '';
        final cover = thumbPath.isNotEmpty
            ? 'https://img.hentaihaven.xxx/${thumbPath.replaceFirst(RegExp(r'^/+'), '')}'
            : '';
        items.add(
          SiteMediaItem(
            siteId: siteId,
            mediaId: slug,
            url: '$baseUrl/watch/$slug/',
            title: title,
            coverUrl: cover,
            coverHeaders: headers,
          ),
        );
      }
      if (items.isNotEmpty) {
        return SiteFeedPage(
          items: SiteParseUtils.dedupeById(items),
          page: page,
          hasNext: rows.length >= 20,
        );
      }
    } on SiteAccessException {
      rethrow;
    } catch (_) {
      // 接口格式变动时自动回退至首页 HTML 解析
    }
    return _fetchHtmlFallback(
      page: page,
      searchQuery: params['search']?.toString(),
    );
  }

  Future<SiteFeedPage> _fetchHtmlFallback({
    required int page,
    String? searchQuery,
  }) async {
    final url = (searchQuery != null && searchQuery.isNotEmpty)
        ? '$baseUrl/?s=${Uri.encodeQueryComponent(searchQuery)}&post_type=wp-manga${page > 1 ? '&paged=$page' : ''}'
        : (page > 1 ? '$baseUrl/page/$page/' : '$baseUrl/');
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final headers = http.mediaHeadersFor(siteId);
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('a[href*="/watch/"]')) {
      final abs = SiteParseUtils.absUrl(baseUrl, a.attributes['href']);
      final m = RegExp(r'/watch/([a-z0-9-]+)/?$').firstMatch(abs);
      if (m == null) continue;
      final slug = m.group(1)!;
      if (!seen.add(slug)) continue;
      final container = a.parent ?? a;
      final img = a.querySelector('img') ?? container.querySelector('img');
      final titleAttr = SiteParseUtils.cleanText(a.attributes['title']);
      final linkText = SiteParseUtils.cleanText(a.text);
      final title = titleAttr.isNotEmpty
          ? titleAttr
          : (linkText.isNotEmpty
                ? linkText
                : SiteParseUtils.cleanText(
                    img?.attributes['alt'] ?? slug.replaceAll('-', ' '),
                  ));
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      if (title.isEmpty && cover.isEmpty) continue;
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: slug,
          url: '$baseUrl/watch/$slug/',
          title: title.isEmpty ? slug : title,
          coverUrl: cover,
          coverHeaders: headers,
        ),
      );
    }
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: items.length >= 16,
    );
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final periodFilter = (filters['period'] ?? '').trim();
    final orderby = (filters['orderby'] ?? '').trim();
    final params = <String, dynamic>{};
    final effectivePeriod = periodFilter.isNotEmpty
        ? periodFilter
        : (tabKey == 'weekly'
              ? 'weekly'
              : (tabKey == 'latest' ? 'all' : 'monthly'));
    if (effectivePeriod != 'all') {
      params['trending_period'] = effectivePeriod;
    }
    if (orderby.isNotEmpty) {
      params['orderby'] = orderby;
    }
    return _fetchApi(params, page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) => fetchDiscover(tabKey: tabKey, page: page, filters: filters);

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final orderby = (filters['orderby'] ?? '').trim();
    return _fetchApi(
      {
        'search': query.trim(),
        if (orderby.isNotEmpty) 'orderby': orderby,
      },
      page,
    );
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final watchUrl = '$baseUrl/watch/${item.mediaId}/';
    final html = await http.getText(watchUrl, siteId: siteId);
    final doc = html_parser.parse(html);
    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1, .entry-title')?.text ?? item.title,
    );
    final cover =
        doc.querySelector('meta[property="og:image"]')?.attributes['content'] ??
        item.coverUrl;

    final episodeUrls = <({int num, String url})>[];
    final seenEp = <int>{};
    for (final a in doc.querySelectorAll('a[href*="/watch/${item.mediaId}/episode-"]')) {
      final abs = SiteParseUtils.absUrl(watchUrl, a.attributes['href']);
      final m = RegExp(r'episode-(\d+)').firstMatch(abs);
      final epNum = int.tryParse(m?.group(1) ?? '');
      if (epNum != null && seenEp.add(epNum)) {
        episodeUrls.add((num: epNum, url: abs));
      }
    }
    episodeUrls.sort((a, b) => a.num.compareTo(b.num));

    final streams = <SiteVideoStream>[];
    final targets = episodeUrls.isEmpty
        ? [(num: 1, url: watchUrl)]
        : episodeUrls.take(6).toList();
    for (final ep in targets) {
      try {
        final epHtml = ep.url == watchUrl
            ? html
            : await http.getText(ep.url, siteId: siteId, referer: watchUrl);
        final m3u8 = _extractJsonLdHls(epHtml, ep.url);
        if (m3u8 != null) {
          streams.add(
            SiteVideoStream(
              label: episodeUrls.length > 1 ? '第 ${ep.num} 集' : 'HLS 原画',
              url: m3u8,
              headers: http.mediaHeadersFor(siteId, referer: ep.url),
            ),
          );
        }
      } catch (_) {}
    }

    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('.genres-content a, .tags-content a')) {
      final n = SiteParseUtils.cleanText(a.text);
      if (n.isNotEmpty) tags.add(SiteTagLink(name: n, query: n));
    }

    return SiteVideoDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover,
      ),
      streams: streams,
      tags: tags.take(20).toList(),
    );
  }

  static String? _extractJsonLdHls(String html, String baseUrl) {
    final doc = html_parser.parse(html);
    final candidates = <String>[];
    void visit(dynamic node) {
      if (node is Map) {
        if (node['@type'] == 'VideoObject' && node['contentUrl'] is String) {
          candidates.add(node['contentUrl'] as String);
        }
        if (node['@graph'] is List) visit(node['@graph']);
      } else if (node is List) {
        for (final item in node) {
          visit(item);
        }
      }
    }

    for (final s in doc.querySelectorAll('script[type="application/ld+json"]')) {
      try {
        visit(jsonDecode(s.text));
      } catch (_) {}
    }
    for (final c in candidates) {
      final abs = SiteParseUtils.absUrl(baseUrl, c);
      if (abs.toLowerCase().contains('.m3u8')) return abs;
    }
    final direct = RegExp(
      r'''https?://[^'"\s\\]+\.m3u8(?:\?[^'"\s\\]*)?''',
      caseSensitive: false,
    ).firstMatch(html)?.group(0);
    return direct != null ? SiteParseUtils.unescapeJsString(direct) : null;
  }
}

// =============================================================================
// 2. 123AV (https://123av.com) — JAV 热门/新品 + sadie-shop HLS
// =============================================================================
class Av123Adapter extends MultiSiteAdapter {
  const Av123Adapter({required super.http}) : super(siteId: AppSiteId.av123);

  Future<SiteFeedPage> _listing(String path, int page) async {
    final sep = path.contains('?') ? '&' : '?';
    final url = page > 1 ? '$baseUrl$path${sep}page=$page' : '$baseUrl$path';
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final items = _parseCards(doc);
    int totalPages = page;
    for (final a in doc.querySelectorAll('a[href]')) {
      final m = RegExp(r'[?&]page=(\d+)').firstMatch(a.attributes['href'] ?? '');
      final n = int.tryParse(m?.group(1) ?? '');
      if (n != null && n > totalPages) totalPages = n;
    }
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: page < totalPages,
      totalPages: totalPages,
    );
  }

  List<SiteMediaItem> _parseCards(dom.Document doc) {
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final card in doc.querySelectorAll('.card')) {
      final a = card.querySelector('.card__title a[href]');
      final img = card.querySelector('img.card__img, img');
      final href = a?.attributes['href'] ?? '';
      final m = RegExp(r'/cn/v/([a-z0-9][a-z0-9_-]{1,120})').firstMatch(href);
      final title = SiteParseUtils.cleanText(a?.text);
      if (m == null || title.isEmpty || !seen.add(m.group(1)!)) continue;
      final durRaw = SiteParseUtils.cleanText(card.querySelector('.card__dur')?.text);
      final durSec = int.tryParse(durRaw);
      final dur = durSec != null ? SiteParseUtils.formatSeconds(durSec) : durRaw;
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: m.group(1)!,
          url: '$baseUrl/cn/v/${m.group(1)!}',
          title: title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          badgeText: dur.isEmpty ? null : dur,
          coverHeaders: headers,
        ),
      );
    }
    return items;
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final type = (filters['type'] ?? '').trim();
    final sort = (filters['sort'] ?? '').trim();
    String basePath;
    if (type == 'chinese-subtitle') {
      basePath = '/cn/dm1/chinese-subtitle';
    } else if (type == 'uncensored') {
      basePath = '/cn/dm1/uncensored';
    } else if (type == 'censored') {
      basePath = '/cn/dm1/censored';
    } else {
      basePath = switch (tabKey) {
        'hot' => '/cn/hot',
        'new' => '/cn/new',
        _ => '/cn/recent',
      };
    }
    if (sort.isNotEmpty) {
      basePath = '$basePath?sort=${Uri.encodeQueryComponent(sort)}';
    }
    return _listing(basePath, page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) => _listing(tabKey == 'new' ? '/cn/new' : '/cn/hot', page);

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final sort = (filters['sort'] ?? '').trim();
    final effSort = sort.isNotEmpty ? sort : 'relevant';
    return _listing(
      '/cn/search?keyword=${Uri.encodeQueryComponent(query.trim())}&sort=$effSort',
      page,
    );
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = '$baseUrl/cn/v/${item.mediaId}';
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final title = SiteParseUtils.cleanText(doc.querySelector('h1')?.text ?? item.title);
    final desc = SiteParseUtils.cleanText(doc.querySelector('.watch__desc-text')?.text);

    final streams = <SiteVideoStream>[];
    final node = doc.querySelector('.watch__main[x-data]');
    final xData = node?.attributes['x-data'] ?? '';
    final m = RegExp(r'''player\(JSON\.parse\('((?:\\.|[^'\\])*)'\)''').firstMatch(xData);
    String cover = item.coverUrl;
    if (m != null) {
      try {
        final decoded = jsonDecode(_HpVideoCodec.decodeJsLiteral(m.group(1)!));
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is! Map) continue;
            final epUrl = entry['url']?.toString() ?? '';
            final tokenMatch = RegExp(
              r'^https://sadie-shop\.site/e/([a-z0-9_]+)',
              caseSensitive: false,
            ).firstMatch(epUrl);
            if (tokenMatch == null) continue;
            if (cover.isEmpty) {
              final pm = RegExp(r'[?&]poster=([^&]+)').firstMatch(epUrl);
              if (pm != null) {
                cover = Uri.decodeComponent(pm.group(1)!);
              }
            }
            final token = tokenMatch.group(1)!;
            const origin = 'https://sadie-shop.site';
            final referer = '$origin/e/$token';
            final streamJson = await http.getJson(
              '$origin/stream',
              siteId: siteId,
              queryParameters: {'id': token},
              referer: referer,
            );
            final hlsUrl = streamJson is Map && streamJson['media'] is Map
                ? streamJson['media']['stream']?.toString() ?? ''
                : '';
            if (hlsUrl.startsWith('https://') && hlsUrl.contains('.m3u8')) {
              streams.add(
                SiteVideoStream(
                  label: streams.isEmpty ? '原画 HLS' : '线路 ${streams.length + 1}',
                  url: hlsUrl,
                  headers: {
                    ...http.mediaHeadersFor(siteId, referer: referer),
                    'Origin': origin,
                  },
                ),
              );
              break;
            }
          }
        }
      } catch (_) {}
    }

    return SiteVideoDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover.isNotEmpty ? cover : item.coverUrl,
      ),
      streams: streams,
      description: desc,
    );
  }
}

// =============================================================================
// 3. SupJav (https://supjav.com) — JAV 多线路 (VAS/EVS/FST/LUC/VOE)
// =============================================================================
class SupJavAdapter extends MultiSiteAdapter {
  const SupJavAdapter({required super.http}) : super(siteId: AppSiteId.supjav);

  static const _lineOrder = ['VAS', 'EVS', 'FST', 'LUC', 'VOE'];

  Future<SiteFeedPage> _listing(
    String path,
    int page, {
    String? sort,
    String? searchQuery,
  }) async {
    final cleanPath = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    final pagePath = page > 1 ? '$cleanPath/page/$page/' : '$cleanPath/';
    final params = <String>[];
    if (sort != null && sort.isNotEmpty) params.add('sort=$sort');
    if (searchQuery != null && searchQuery.isNotEmpty) {
      params.add('s=${Uri.encodeQueryComponent(searchQuery)}');
    }
    final url = params.isEmpty
        ? '$baseUrl$pagePath'
        : '$baseUrl$pagePath?${params.join('&')}';
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final items = _parseCards(doc);

    int totalPages = page;
    for (final a in doc.querySelectorAll('.pagination a[href], .wp-pagenavi a[href]')) {
      final m = RegExp(r'/page/(\d+)').firstMatch(a.attributes['href'] ?? '');
      final n = int.tryParse(m?.group(1) ?? '');
      if (n != null && n > totalPages) totalPages = n;
    }
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: page < totalPages || items.length >= 16,
      totalPages: totalPages,
    );
  }

  List<SiteMediaItem> _parseCards(dom.Document doc) {
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final card in doc.querySelectorAll('div.post')) {
      final a = card.querySelector('h3 a[href]');
      final img = card.querySelector('img.thumb, img');
      final href = a?.attributes['href'] ?? '';
      final m = RegExp(r'supjav\.com/(?:zh/)?([0-9]{1,12})\.html').firstMatch(href);
      final title = SiteParseUtils.cleanText(a?.text);
      if (m == null || title.isEmpty || !seen.add(m.group(1)!)) continue;
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: m.group(1)!,
          url: '$baseUrl/zh/${m.group(1)!}.html',
          title: title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          coverHeaders: headers,
        ),
      );
    }
    return items;
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final cat = (filters['cat'] ?? '').trim();
    final sort = (filters['sort'] ?? '').trim();
    if (sort.isNotEmpty) {
      return _listing('/zh/popular', page, sort: sort);
    }
    if (cat.isNotEmpty) {
      return _listing('/zh/category/$cat', page);
    }
    return switch (tabKey) {
      'chinese' => _listing('/zh/category/chinese-subtitles', page),
      'uncensored' => _listing('/zh/category/uncensored-jav', page),
      _ => _listing('/zh', page),
    };
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final sortFilter = (filters['sort'] ?? '').trim();
    final sort = sortFilter.isNotEmpty
        ? sortFilter
        : switch (tabKey) {
            'today-hot' => 'day',
            'monthly-hot' => 'month',
            _ => 'week',
          };
    return _listing('/zh/popular', page, sort: sort);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) => _listing('/zh', page, searchQuery: query.trim());

  Future<Uri?> _resolveEmbed(String token) async {
    final resolver = 'https://lk1.supremejav.com/supjav.php?l=$token';
    final resp = await http.requestRaw(
      resolver,
      siteId: siteId,
      referer: '$baseUrl/',
    );
    if (!resp.isOk) return null;
    final olidMatch = RegExp(
      r'''var\s+OLID\s*=\s*'([a-zA-Z0-9]{32,512})'\s*;''',
    ).firstMatch(resp.body);
    if (olidMatch == null) return null;
    final reversed = olidMatch.group(1)!.split('').reversed.join();
    final jump = await http.requestRaw(
      'https://lk1.supremejav.com/supjav.php?c=$reversed',
      siteId: siteId,
      referer: resolver,
      followRedirects: false,
    );
    final loc = jump.header('location') ?? '';
    if (loc.isEmpty) return null;
    return Uri.tryParse(SiteParseUtils.absUrl(resolver, loc));
  }

  Future<List<String>> _resolveLineUrls(String name, String token) async {
    final embed = await _resolveEmbed(token);
    if (embed == null) return const [];
    final origin = '${embed.scheme}://${embed.host}';
    if (name == 'VAS') {
      final segs = embed.pathSegments;
      if (segs.length < 2) return const [];
      final r = await http.postJson(
        '$origin/api/stream',
        siteId: siteId,
        body: {'filecode': segs[1], 'device': 'android', 'codecs': const []},
        referer: embed.toString(),
      );
      if (!r.isOk) return const [];
      try {
        final data = r.decodeJson();
        final url = data is Map ? data['streaming_url']?.toString() ?? '' : '';
        if (url.startsWith('https://') && url.contains('.m3u8')) return [url];
      } catch (_) {}
      return const [];
    }

    var pageResp = await http.requestRaw(
      embed.toString(),
      siteId: siteId,
      referer: 'https://lk1.supremejav.com/',
    );
    if (!pageResp.isOk) return const [];
    if (name == 'VOE') {
      var config = _HpVideoCodec.decodeVoeEnvelope(pageResp.body);
      if (config == null) {
        final nextUrl = RegExp(
          r"window\.location\.href\s*=\s*'([^'\s]{1,512})'",
        ).firstMatch(pageResp.body)?.group(1);
        if (nextUrl != null) {
          final target = SiteParseUtils.absUrl(pageResp.finalUrl, nextUrl);
          pageResp = await http.requestRaw(
            target,
            siteId: siteId,
            referer: 'https://lk1.supremejav.com/',
          );
          if (pageResp.isOk) {
            config = _HpVideoCodec.decodeVoeEnvelope(pageResp.body);
          }
        }
      }
      final src = config?['source']?.toString() ?? '';
      return src.startsWith('https://') && src.contains('.m3u8') ? [src] : const [];
    }

    final urls = <String>[];
    for (final unpacked in _HpVideoCodec.unpackPackedScripts(pageResp.body)) {
      for (final m in RegExp(r'''https://[^'"\s\\]+?\.m3u8(?:\?[^'"\s\\]*)?''')
          .allMatches(unpacked)) {
        final u = m.group(0)!;
        if (!urls.contains(u)) urls.add(u);
      }
    }
    return urls.take(3).toList();
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = '$baseUrl/zh/${item.mediaId}.html';
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final title = SiteParseUtils.cleanText(
      doc.querySelector('.archive-title h1, h1')?.text ?? item.title,
    );
    final cover = SiteParseUtils.firstImgSrc(
      doc.querySelector('.video-wrap img.img, img.img'),
      baseUrl,
    );

    final tokens = <String, String>{};
    for (final a in doc.querySelectorAll('a.btn-server[data-link]')) {
      final name = SiteParseUtils.cleanText(a.text);
      final token = a.attributes['data-link']?.trim() ?? '';
      if (_lineOrder.contains(name) && token.length >= 32 && !tokens.containsKey(name)) {
        tokens[name] = token;
      }
    }

    final streams = <SiteVideoStream>[];
    final seenUrls = <String>{};
    final headers = http.mediaHeadersFor(siteId, referer: '$baseUrl/');
    final futures = <Future<({String line, List<String> urls})>>[
      for (final line in _lineOrder)
        if (tokens.containsKey(line))
          _resolveLineUrls(line, tokens[line]!)
              .then((urls) => (line: line, urls: urls))
              .catchError((_) => (line: line, urls: const <String>[])),
    ];
    final results = await Future.wait(futures);
    for (final r in results) {
      for (final u in r.urls) {
        if (seenUrls.add(u)) {
          streams.add(SiteVideoStream(label: '${r.line} 线路', url: u, headers: headers));
        }
      }
    }

    final related = _parseCards(doc)
        .where((e) => e.mediaId != item.mediaId)
        .take(12)
        .toList();

    return SiteVideoDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover.isNotEmpty ? cover : item.coverUrl,
      ),
      streams: streams,
      related: related,
    );
  }
}

// =============================================================================
// 4. xHamster (https://xhamster.com) — #initials-script + 7 算法静态解码
// =============================================================================
class XHamsterAdapter extends MultiSiteAdapter {
  const XHamsterAdapter({required super.http})
    : super(siteId: AppSiteId.xhamster);

  static int _u32(int v) => v & 0xFFFFFFFF;
  static int _imul(int a, int b) =>
      ((a & 0xFFFFFFFF) * (b & 0xFFFFFFFF)) & 0xFFFFFFFF;
  static int _shl(int v, int s) => ((v & 0xFFFFFFFF) << s) & 0xFFFFFFFF;
  static int _shr(int v, int s) => (v & 0xFFFFFFFF) >> s;

  /// xHamster 7 种确定性字节流 XOR 解码器（与网页端静态规则位级一致）
  static String decodeHex(String value) {
    if (value.length < 12 ||
        value.length > 10000 ||
        value.length.isOdd ||
        !RegExp(r'^[0-9a-fA-F]+$').hasMatch(value)) {
      return '';
    }
    int byteAt(int index) =>
        int.parse(value.substring(index * 2, index * 2 + 2), radix: 16);
    final alg = byteAt(0);
    if (alg < 1 || alg > 7) return '';
    int state = _u32(
      byteAt(1) | (byteAt(2) << 8) | (byteAt(3) << 16) | (byteAt(4) << 24),
    );
    final buf = StringBuffer();
    final total = value.length ~/ 2;
    for (int i = 5; i < total; i++) {
      int n;
      if (alg == 1) {
        state = _u32(_imul(state, 1664525) + 1013904223);
        n = state;
      } else if (alg == 2) {
        n = _u32(state ^ _shl(state, 13));
        n = _u32(n ^ _shr(n, 17));
        n = _u32(n ^ _shl(n, 5));
        state = n;
      } else if (alg == 3) {
        state = _u32(state + 0x9e3779b9);
        n = _u32(state ^ _shr(state, 16));
        n = _imul(n, 0x85ebca77);
        n = _u32(n ^ _shr(n, 13));
        n = _imul(n, 0xc2b2ae3d);
        n = _u32(n ^ _shr(n, 16));
      } else if (alg == 4) {
        state = _u32(state + 0x6d2b79f5);
        n = _u32((_shl(state, 7) | _shr(state, 25)) + 0x9e3779b9);
        n = _u32(n ^ _shr(n, 11));
        n = _imul(n, 0x27d4eb2d);
      } else if (alg == 5) {
        n = _u32(state ^ _shl(state, 7));
        n = _u32(n ^ _shr(n, 9));
        n = _u32(n ^ _shl(n, 8));
        state = _u32(n + 0xa5a5a5a5);
        n = state;
      } else if (alg == 6) {
        state = _u32(_imul(state, 0x2c9277b5) + 0xac564b05);
        n = _shr(_u32(state ^ _shr(state, 18)), _shr(state, 27) & 31);
      } else {
        state = _u32(state + 0x9e3779b9);
        n = _imul(_u32(state ^ _shl(state, 5)), 0x7feb352d);
        n = _imul(_u32(n ^ _shr(n, 15)), 0x846ca68b);
      }
      buf.writeCharCode(byteAt(i) ^ (n & 0xFF));
    }
    return buf.toString();
  }

  static String decodeMediaUrl(String raw, String baseUrl) {
    var text = raw.trim();
    if (text.isEmpty) return '';
    if (RegExp(r'^[0-9a-fA-F]{12,}$').hasMatch(text)) {
      text = decodeHex(text);
    } else {
      final parsed = Uri.tryParse(text);
      if (parsed != null) {
        final m = RegExp(r'^/([0-9a-fA-F]{12,})([/,].+)$').firstMatch(parsed.path);
        if (m != null) {
          final prefix = decodeHex(m.group(1)!);
          if (prefix.isEmpty) return '';
          text = parsed.replace(path: '/$prefix${m.group(2)!}').toString();
        }
      }
    }
    final abs = SiteParseUtils.absUrl(baseUrl, text);
    return RegExp(r'\.(?:m3u8|mp4)(?:\?|$)', caseSensitive: false).hasMatch(abs)
        ? abs
        : '';
  }

  Map<String, dynamic> _extractInitials(String html) {
    final doc = html_parser.parse(html);
    final script = doc.querySelector('#initials-script')?.text ?? '';
    final m = RegExp(r'window\.initials\s*=\s*([\s\S]+?)\s*;\s*$').firstMatch(script);
    if (m == null) {
      throw SiteAccessException(
        siteId: siteId,
        message: 'xHamster 页面数据解析失败',
        targetUrl: baseUrl,
      );
    }
    final decoded = jsonDecode(m.group(1)!);
    if (decoded is! Map<String, dynamic>) {
      throw SiteAccessException(
        siteId: siteId,
        message: 'xHamster 数据结构无效',
        targetUrl: baseUrl,
      );
    }
    return decoded;
  }

  List<SiteMediaItem> _parseThumbProps(dynamic rows) {
    if (rows is! List) return const [];
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final row in rows) {
      if (row is! Map || row['videoType'] != 'video') continue;
      final pageUrl = row['pageURL']?.toString() ?? '';
      final u = Uri.tryParse(pageUrl);
      if (u == null || !u.path.startsWith('/videos/')) continue;
      final id = u.path.substring('/videos/'.length).replaceAll(RegExp(r'/$'), '');
      final title = SiteParseUtils.cleanText(row['title']?.toString());
      if (id.isEmpty || title.isEmpty || !seen.add(id)) continue;
      final durSec = (row['duration'] as num?)?.toInt() ?? 0;
      final views = (row['views'] as num?)?.toInt();
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: id,
          url: '$baseUrl/videos/$id',
          title: title,
          coverUrl: SiteParseUtils.absUrl(
            baseUrl,
            (row['thumbURL'] ?? row['imageURL'])?.toString(),
          ),
          badgeText: durSec > 0 ? SiteParseUtils.formatSeconds(durSec) : null,
          viewsText: views != null && views > 0 ? '$views 次' : null,
          coverHeaders: headers,
        ),
      );
    }
    return items;
  }

  static dynamic _mapPath(dynamic root, List<String> keys) {
    dynamic cur = root;
    for (final k in keys) {
      if (cur is Map && cur.containsKey(k)) {
        cur = cur[k];
      } else {
        return null;
      }
    }
    return cur;
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final sort = (filters['sort'] ?? '').trim();
    final quality = (filters['quality'] ?? '').trim();
    String path;
    if (quality == '4k') {
      path = '/4k';
    } else if (quality == 'hd') {
      path = '/hd';
    } else if (sort == 'newest' || tabKey == 'latest') {
      path = '/newest';
    } else if (sort == 'best') {
      path = '/best/weekly';
    } else if (sort == 'views') {
      path = '/most-viewed/weekly';
    } else if (sort == 'longest') {
      path = '/longest';
    } else {
      path = '';
    }
    final url = page > 1 ? '$baseUrl$path/$page' : '$baseUrl$path/';
    final html = await http.getText(url, siteId: siteId);
    final data = _extractInitials(html);
    final rows = _mapPath(data, const ['layoutPage', 'videoListProps', 'videoThumbProps']);
    final items = _parseThumbProps(rows);
    return SiteFeedPage(items: items, page: page, hasNext: items.length >= 16);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final feed = await fetchDiscover(
      tabKey: 'recommended',
      page: page,
      filters: filters,
    );
    if (tabKey == 'views_rank') {
      return SiteFeedPage(
        items: SiteParseUtils.rankItemsByPopularity(feed.items),
        page: feed.page,
        hasNext: feed.hasNext,
      );
    }
    return feed;
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final sort = (filters['sort'] ?? '').trim();
    final quality = (filters['quality'] ?? '').trim();
    final params = <String>[
      'q=${Uri.encodeQueryComponent(query.trim())}',
      if (sort.isNotEmpty) 'sort=$sort',
      if (quality == 'hd') 'quality=720p',
      if (quality == '4k') 'quality=2160p',
      'page=$page',
    ];
    final url = '$baseUrl/search?${params.join('&')}';
    final html = await http.getText(url, siteId: siteId);
    final data = _extractInitials(html);
    final rows = _mapPath(data, const ['searchResult', 'videoThumbProps']);
    final items = _parseThumbProps(rows);
    return SiteFeedPage(items: items, page: page, hasNext: items.length >= 16);
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = '$baseUrl/videos/${item.mediaId}';
    final html = await http.getText(url, siteId: siteId);
    final data = _extractInitials(html);
    final video = data['videoModel'] is Map ? data['videoModel'] as Map : const {};
    final infoRaw = _mapPath(data, const ['xplayerSettings', 'videoInfo']);
    final info = infoRaw is Map ? infoRaw : const {};
    final sources = _mapPath(data, const ['xplayerSettings', 'sources']);
    final streams = <SiteVideoStream>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId, referer: url);

    if (sources is Map && sources['hls'] is Map) {
      final hlsMap = sources['hls'] as Map;
      for (final codec in const ['h264', 'av1']) {
        final c = hlsMap[codec];
        if (c is! Map) continue;
        for (final pair in [('url', 'HLS 主线'), ('fallback', 'HLS 备用')]) {
          final raw = c[pair.$1]?.toString() ?? '';
          final decoded = decodeMediaUrl(raw, baseUrl);
          if (decoded.isNotEmpty && seen.add(decoded)) {
            streams.add(SiteVideoStream(label: pair.$2, url: decoded, headers: headers));
          }
        }
        if (streams.isNotEmpty) break;
      }
    }

    final tags = <SiteTagLink>[];
    final tagRows = _mapPath(data, const ['videoTagsComponent', 'tags']);
    if (tagRows is List) {
      for (final t in tagRows) {
        if (t is Map) {
          final name = SiteParseUtils.cleanText(t['name']?.toString());
          if (name.isNotEmpty) tags.add(SiteTagLink(name: name, query: name));
        }
      }
    }
    final related = _parseThumbProps(
      _mapPath(data, const [
        'relatedVideosComponent',
        'videoTabInitialData',
        'videoListProps',
        'videoThumbProps',
      ]),
    ).where((e) => e.mediaId != item.mediaId).take(12).toList();

    return SiteVideoDetail(
      item: item.copyWith(
        title: SiteParseUtils.cleanText(
          (info['title'] ?? video['title'])?.toString() ?? item.title,
        ),
        coverUrl: SiteParseUtils.absUrl(
          baseUrl,
          (info['thumbUrl'] ?? video['thumbURL'])?.toString() ?? item.coverUrl,
        ),
      ),
      streams: streams,
      description: SiteParseUtils.cleanText(video['description']?.toString()),
      tags: tags.take(20).toList(),
      related: related,
    );
  }
}

// =============================================================================
// 5. SpankBang (https://spankbang.com) — 校验 Cookie + 内容判定 + var stream_data 多清晰度 MP4
// =============================================================================
class SpankBangAdapter extends MultiSiteAdapter {
  const SpankBangAdapter({required super.http})
    : super(siteId: AppSiteId.spankbang);

  /// 检查 SpankBang 是否已满足年龄确认条件（参考 Hentai-Park spankbang.js 逻辑）
  static bool isAgeCookieAccepted(String cookieHeader) {
    if (cookieHeader.isEmpty) return false;
    final map = <String, String>{};
    for (final part in cookieHeader.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      map[part.substring(0, idx).trim()] = part.substring(idx + 1).trim();
    }
    final av = map['av'] ?? '';
    final agePass = map['age_pass'] ?? '';
    if (agePass == '1') return true;
    final avParts = av.split(':');
    if (avParts.length >= 2) {
      if (avParts[0] == 'simple' && agePass == '1') return true;
      if (avParts[0] == 'advanced' && avParts[1].toLowerCase() == 'false') {
        return true;
      }
      if (avParts[1].toLowerCase() == 'false') return true;
    }
    return false;
  }

  Future<({String html, dom.Document doc})> _fetchPage(String url) async {
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    if (RegExp(r'''\bid=["']av-wrapper["']''').hasMatch(html)) {
      final savedCookie = http.cookieForHost('spankbang.com', siteId: siteId);
      final hasVideoContent =
          _parseCards(doc).isNotEmpty || html.contains('var stream_data');
      final accepted = isAgeCookieAccepted(savedCookie) || hasVideoContent;
      if (!accepted) {
        throw SiteAccessException(
          siteId: siteId,
          message: 'SpankBang 需要完成一次年龄确认，请点击「前往验证」点击确认后点击右上角「完成」',
          isCloudflare: true,
          targetUrl: baseUrl,
        );
      }
    }
    return (html: html, doc: doc);
  }

  List<SiteMediaItem> _parseCards(dom.Document doc) {
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final a in doc.querySelectorAll(
      '[data-testid="video-item"] a[href*="/video/"], .video-item a[href*="/video/"]',
    )) {
      final img = a.querySelector('img');
      if (img == null) continue;
      final abs = SiteParseUtils.absUrl(baseUrl, a.attributes['href']);
      final u = Uri.tryParse(abs);
      final m = u != null
          ? RegExp(r'^/([a-z0-9]{1,12})/video/([^/]+)/?$').firstMatch(u.path)
          : null;
      final title = SiteParseUtils.cleanText(
        img.attributes['alt'] ?? a.attributes['title'] ?? '',
      );
      if (m == null || title.isEmpty || !seen.add(m.group(1)!)) continue;
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: '${m.group(1)!}/${m.group(2)!}',
          url: abs,
          title: title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          coverHeaders: headers,
        ),
      );
    }
    return items;
  }

  static String _appendFilters(String url, Map<String, String> filters) {
    final params = <String>[];
    for (final key in const ['o', 'q', 'd', 'p']) {
      final v = (filters[key] ?? '').trim();
      if (v.isNotEmpty) {
        params.add('$key=${Uri.encodeQueryComponent(v)}');
      }
    }
    if (params.isEmpty) return url;
    final sep = url.contains('?') ? '&' : '?';
    return '$url$sep${params.join('&')}';
  }

  Future<SiteFeedPage> _listing(String url, int page) async {
    final res = await _fetchPage(url);
    final items = _parseCards(res.doc);
    String? nextCursor;
    for (final a in res.doc.querySelectorAll('a[href]')) {
      if (SiteParseUtils.cleanText(a.text) == '${page + 1}') {
        final href = a.attributes['href'] ?? '';
        if (href.isNotEmpty) {
          nextCursor = SiteParseUtils.absUrl(baseUrl, href);
          break;
        }
      }
    }
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: nextCursor != null || items.length >= 16,
      nextCursor: nextCursor,
    );
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    if (cursor != null && cursor.isNotEmpty) return _listing(cursor, page);
    final o = (filters['o'] ?? '').trim();
    final pageSuffix = page > 1 ? '$page/' : '';
    final String base;
    if (o == 'popular') {
      base = '$baseUrl/most_popular/$pageSuffix';
    } else if (o == 'trending') {
      base = '$baseUrl/trending_videos/$pageSuffix';
    } else if (o == 'new' || tabKey == 'new') {
      base = '$baseUrl/new_videos/$pageSuffix';
    } else {
      base = page > 1 ? '$baseUrl/trending_videos/$page/' : '$baseUrl/';
    }
    final remaining = Map<String, String>.from(filters)..remove('o');
    return _listing(_appendFilters(base, remaining), page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    if (cursor != null && cursor.isNotEmpty) return _listing(cursor, page);
    final pageSuffix = page > 1 ? '$page/' : '';
    final base = tabKey == 'popular'
        ? '$baseUrl/most_popular/$pageSuffix'
        : '$baseUrl/trending_videos/$pageSuffix';
    final remaining = Map<String, String>.from(filters)..remove('o');
    return _listing(_appendFilters(base, remaining), page);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    if (cursor != null && cursor.isNotEmpty) return _listing(cursor, page);
    final slug = Uri.encodeComponent(
      query.trim().toLowerCase(),
    ).replaceAll('%20', '+');
    final base = '$baseUrl/s/$slug/${page > 1 ? '$page/' : ''}';
    return _listing(_appendFilters(base, filters), page);
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final parts = item.mediaId.split('/');
    final url = item.url.startsWith('http')
        ? item.url
        : '$baseUrl/${parts.first}/video/${parts.length > 1 ? parts[1] : ''}';
    final res = await _fetchPage(url);
    final title = SiteParseUtils.cleanText(
      res.doc.querySelector('#new-video-page h1, h1')?.text ?? item.title,
    );
    final cover = SiteParseUtils.absUrl(
      baseUrl,
      res.doc.querySelector('#player_cover_img')?.attributes['src'] ??
          res.doc.querySelector('meta[property="og:image"]')?.attributes['content'] ??
          item.coverUrl,
    );

    final ranked = <({int q, SiteVideoStream s})>[];
    final headers = http.mediaHeadersFor(siteId, referer: url);
    final start = res.html.indexOf('var stream_data');
    final end = start >= 0 ? res.html.indexOf('};', start) : -1;
    if (start >= 0 && end > start && end - start < 256 * 1024) {
      final block = res.html.substring(start, end + 2);
      for (final m in RegExp(r'''['"](\d+p|4k)['"]\s*:\s*\[([^\]]*)\]''').allMatches(block)) {
        final qStr = m.group(1)!.toLowerCase();
        final q = qStr == '4k' ? 2160 : (int.tryParse(qStr.replaceAll('p', '')) ?? 0);
        for (final x in RegExp(r'''['"]([^'"]+)['"]''').allMatches(m.group(2)!)) {
          final streamUrl = SiteParseUtils.unescapeJsString(x.group(1)!);
          if (streamUrl.startsWith('https://')) {
            ranked.add((
              q: q,
              s: SiteVideoStream(
                label: q > 0 ? '${q}P' : qStr,
                url: streamUrl,
                headers: headers,
              ),
            ));
            break;
          }
        }
      }
    }
    ranked.sort((a, b) => b.q.compareTo(a.q));

    return SiteVideoDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover.isNotEmpty ? cover : item.coverUrl,
      ),
      streams: ranked.map((e) => e.s).toList(),
      related: _parseCards(res.doc)
          .where((e) => e.mediaId != item.mediaId)
          .take(12)
          .toList(),
    );
  }
}

// =============================================================================
// 6. Thumbzilla (https://www.thumbzilla.com) — 修复发现路由 + 分类/排序筛选 + mediaDefinitions MP4
// =============================================================================
class ThumbzillaAdapter extends MultiSiteAdapter {
  const ThumbzillaAdapter({required super.http})
    : super(siteId: AppSiteId.thumbzilla);

  static String buildDiscoverUrl({
    required String baseUrl,
    required String tabKey,
    required int page,
    Map<String, String> filters = const {},
  }) {
    final categoryFilter = (filters['category'] ?? '').trim();
    String path;
    if (categoryFilter.isNotEmpty) {
      path = '/category/$categoryFilter/';
    } else if (tabKey != 'popular' && tabKey != 'newest' && tabKey.isNotEmpty) {
      path = '/category/$tabKey/';
    } else {
      path = '/most_viewed/';
    }
    return page > 1 ? '$baseUrl$path?page=$page' : '$baseUrl$path';
  }

  Future<SiteFeedPage> _listing(String url, int page) async {
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final items = _parseCards(doc);
    String? nextCursor;
    for (final a in doc.querySelectorAll('a[href]')) {
      if (SiteParseUtils.cleanText(a.text) == '${page + 1}') {
        final abs = SiteParseUtils.absUrl(url, a.attributes['href']);
        if (abs.contains('page=${page + 1}')) {
          nextCursor = abs;
          break;
        }
      }
    }
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: nextCursor != null || items.length >= 16,
      nextCursor: nextCursor,
    );
  }

  List<SiteMediaItem> _parseCards(dom.Document doc) {
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final card in doc.querySelectorAll('article.video-box')) {
      final a = card.querySelector('a[data-testid="plw_video_thumbnail_link"], a[href*="/watch/"]');
      final img = a?.querySelector('img') ?? card.querySelector('img');
      final abs = SiteParseUtils.absUrl(baseUrl, a?.attributes['href']);
      final m = RegExp(r'/watch/(\d{1,15})/').firstMatch(abs);
      final title = SiteParseUtils.cleanText(
        card.querySelector('a.video-title-text')?.text ??
            card.attributes['aria-label'] ??
            '',
      );
      if (m == null || title.isEmpty || !seen.add(m.group(1)!)) continue;
      final dur = SiteParseUtils.cleanText(card.querySelector('.video-duration')?.text);
      final author = SiteParseUtils.cleanText(card.querySelector('.author-title-text')?.text);
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: m.group(1)!,
          url: '$baseUrl/watch/${m.group(1)!}/',
          title: title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          badgeText: dur.isEmpty ? null : dur,
          authorName: author.isEmpty ? null : author,
          coverHeaders: headers,
        ),
      );
    }
    return items;
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final url = cursor ??
        buildDiscoverUrl(
          baseUrl: baseUrl,
          tabKey: tabKey,
          page: page,
          filters: filters,
        );
    return _listing(url, page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final categoryFilter = (filters['category'] ?? '').trim();
    final path = categoryFilter.isNotEmpty
        ? '/category/$categoryFilter/'
        : (tabKey == 'top_rated' ? '/top_rated/' : '/most_viewed/');
    final url = cursor ?? (page > 1 ? '$baseUrl$path?page=$page' : '$baseUrl$path');
    return _listing(url, page);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final q = Uri.encodeQueryComponent(query.trim());
    final sort = (filters['sort'] ?? '').trim();
    final sortPath = const {'views', 'rating', 'date', 'duration'}.contains(sort)
        ? '$sort/'
        : '';
    final url = cursor ??
        '$baseUrl/search/$sortPath?query=$q${page > 1 ? '&page=$page' : ''}';
    return _listing(url, page);
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = '$baseUrl/watch/${item.mediaId}/';
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final title = SiteParseUtils.cleanText(
      doc.querySelector('meta[property="og:title"]')?.attributes['content'] ??
          item.title,
    );
    final cover =
        doc.querySelector('meta[property="og:image"]')?.attributes['content'] ??
        item.coverUrl;

    String? endpoint;
    for (final m in RegExp(r'''mediaDefinitions?"?\s*:\s*(\[.*?\])''').allMatches(html)) {
      try {
        final list = jsonDecode(m.group(1)!);
        if (list is! List) continue;
        for (final entry in list) {
          if (entry is Map && entry['format'] == 'mp4') {
            final vUrl = SiteParseUtils.absUrl(baseUrl, entry['videoUrl']?.toString());
            if (vUrl.contains('/media/mp4/')) {
              endpoint = vUrl;
              break;
            }
          }
        }
      } catch (_) {}
      if (endpoint != null) break;
    }

    final streams = <SiteVideoStream>[];
    if (endpoint != null) {
      final data = await http.getJson(endpoint, siteId: siteId, referer: url);
      if (data is List) {
        final ranked = <({int q, SiteVideoStream s})>[];
        final headers = http.mediaHeadersFor(siteId, referer: url);
        for (final entry in data) {
          if (entry is! Map || entry['format'] != 'mp4') continue;
          final sUrl = entry['videoUrl']?.toString() ?? '';
          final q = int.tryParse(entry['quality']?.toString() ?? '') ?? 0;
          if (sUrl.startsWith('https://') && q > 0) {
            ranked.add((
              q: q,
              s: SiteVideoStream(label: '${q}P', url: sUrl, headers: headers),
            ));
          }
        }
        ranked.sort((a, b) => b.q.compareTo(a.q));
        streams.addAll(ranked.map((e) => e.s));
      }
    }

    return SiteVideoDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: cover,
      ),
      streams: streams,
      related: _parseCards(doc)
          .where((e) => e.mediaId != item.mediaId)
          .take(12)
          .toList(),
    );
  }
}

// =============================================================================
// 7. KoreanBJ.club (https://ww1.koreanbj.club) — 韩国主播录播
// =============================================================================
class KoreanBjAdapter extends MultiSiteAdapter {
  const KoreanBjAdapter({required super.http})
    : super(siteId: AppSiteId.koreanbj);

  Future<SiteFeedPage> _listing(String path, int page) async {
    final uri = Uri.parse('$baseUrl$path');
    final target = page > 1
        ? uri.replace(
            path: '${uri.path.replaceFirst(RegExp(r'/$'), '')}/page/$page/',
          ).toString()
        : uri.toString();
    final html = await http.getText(target, siteId: siteId, referer: '$baseUrl/');
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final art in doc.querySelectorAll('article.loop-video')) {
      final a = art.querySelector('a[href*="/video/"]');
      final img = art.querySelector('.post-thumbnail img, img');
      final abs = SiteParseUtils.absUrl(baseUrl, a?.attributes['href']);
      final m = RegExp(r'/video/([^/?#]+)/?').firstMatch(abs);
      final title = SiteParseUtils.cleanText(
        a?.attributes['title'] ?? art.querySelector('.entry-header')?.text ?? '',
      );
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      if (m == null || title.isEmpty || cover.contains('placeholder.png')) {
        continue;
      }
      if (!seen.add(m.group(1)!)) continue;
      final dur = SiteParseUtils.cleanText(art.querySelector('.duration')?.text);
      final views = SiteParseUtils.cleanText(art.querySelector('.views')?.text);
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: m.group(1)!,
          url: abs,
          title: title,
          coverUrl: cover,
          badgeText: dur.isEmpty ? null : dur,
          viewsText: views.isEmpty ? null : views,
          coverHeaders: headers,
        ),
      );
    }
    final hasNext =
        doc.querySelector('link[rel="next"], a.next, a.next.page-numbers') != null;
    return SiteFeedPage(items: items, page: page, hasNext: hasNext && items.isNotEmpty);
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final filter = (filters['filter'] ?? '').trim();
    final eff = filter.isNotEmpty
        ? filter
        : (tabKey == 'popular' ? 'most-viewed' : 'latest');
    return _listing('/?filter=$eff', page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final filter = (filters['filter'] ?? '').trim();
    final eff = filter.isNotEmpty
        ? filter
        : (tabKey == 'latest_rank' ? 'latest' : 'most-viewed');
    return _listing('/?filter=$eff', page);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final q = Uri.encodeQueryComponent(query.trim());
    final filter = (filters['filter'] ?? '').trim();
    final eff = filter.isNotEmpty ? filter : 'latest';
    return _listing('/?s=$q&filter=$eff${page > 1 ? '&paged=$page' : ''}', page);
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final detailUrl = '$baseUrl/video/${item.mediaId}/';
    final html = await http.getText(detailUrl, siteId: siteId, referer: '$baseUrl/');
    final doc = html_parser.parse(html);
    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1')?.text ?? item.title,
    );
    final cover =
        doc.querySelector('meta[property="og:image"]')?.attributes['content'] ??
        item.coverUrl;
    final streams = <SiteVideoStream>[];

    // 1. 直接嵌入 MP4
    for (final s in doc.querySelectorAll('video#player source[src], video source[src]')) {
      final src = s.attributes['src']?.trim() ?? '';
      if (src.startsWith('https://') && src.toLowerCase().contains('.mp4')) {
        streams.add(
          SiteVideoStream(
            label: '原画 MP4',
            url: src,
            headers: http.mediaHeadersFor(siteId, referer: detailUrl),
          ),
        );
      }
    }

    // 2. iframe / structured contentURL / click-script embed
    if (streams.isEmpty) {
      String? embedUrl;
      final candidates = <String>[
        ...doc.querySelectorAll('iframe[src]').map((e) => e.attributes['src'] ?? ''),
        ...doc
            .querySelectorAll('meta[itemprop="contentURL"]')
            .map((e) => e.attributes['content'] ?? ''),
      ];
      for (final raw in candidates) {
        final abs = SiteParseUtils.absUrl(baseUrl, raw);
        if (abs.contains('/embed/player-6w.php') || abs.contains('/embed/kbj.php')) {
          embedUrl = abs;
          break;
        }
      }
      if (embedUrl == null) {
        final m = RegExp(
          r'''\.setAttribute\(\s*['"]src['"]\s*,\s*['"](https://io12379storege\.xyz/e/[a-z0-9]+/)['"]\s*\)''',
          caseSensitive: false,
        ).firstMatch(html);
        if (m != null) embedUrl = m.group(1);
      }
      if (embedUrl != null) {
        final pHtml = await http.getText(
          embedUrl,
          siteId: siteId,
          referer: detailUrl,
        );
        if (embedUrl.contains('io12379storege.xyz')) {
          final cfg = _HpVideoCodec.decodeVoeEnvelope(pHtml);
          final src = cfg?['source']?.toString() ?? '';
          if (src.startsWith('https://')) {
            streams.add(
              SiteVideoStream(
                label: '原画 HLS',
                url: src,
                headers: http.mediaHeadersFor(siteId, referer: embedUrl),
              ),
            );
          }
        } else {
          final fm = RegExp(
            r'''\bfile\s*:\s*["'](https?:\\?/\\?/[^"']+)["']''',
            caseSensitive: false,
          ).firstMatch(pHtml);
          if (fm != null) {
            final mediaUrl = fm.group(1)!.replaceAll(r'\/', '/');
            streams.add(
              SiteVideoStream(
                label: '原画',
                url: mediaUrl,
                headers: http.mediaHeadersFor(siteId, referer: detailUrl),
              ),
            );
          }
        }
      }
    }

    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('.tags-list a')) {
      final name = SiteParseUtils.cleanText(a.text);
      if (name.isNotEmpty) tags.add(SiteTagLink(name: name, query: name));
    }

    return SiteVideoDetail(
      item: item.copyWith(title: title.isNotEmpty ? title : item.title, coverUrl: cover),
      streams: streams,
      tags: tags,
    );
  }
}

// =============================================================================
// 8. CamwhoresBay (https://www.camwhoresbay.com) — 亚洲主播录播
// =============================================================================
class CamwhoresBayAdapter extends MultiSiteAdapter {
  const CamwhoresBayAdapter({required super.http})
    : super(siteId: AppSiteId.camwhoresbay);

  Future<SiteFeedPage> _listing(
    String path,
    String keyword,
    int page, {
    String sortBy = '',
  }) async {
    var reqUrl = '$baseUrl$path';
    if (page > 1 || sortBy.isNotEmpty) {
      final p = page.toString().padLeft(2, '0');
      reqUrl +=
          '?mode=async&function=get_block&block_id=list_videos_videos_list_search_result'
          '&q=${Uri.encodeQueryComponent(keyword)}&category_ids=&sort_by=${Uri.encodeQueryComponent(sortBy)}&from_videos=$p&from_albums=$p';
    }
    final html = await http.getText(reqUrl, siteId: siteId, referer: '$baseUrl/');
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final a in doc.querySelectorAll('a.thumb[href*="/videos/"]')) {
      final img = a.querySelector('img');
      final abs = SiteParseUtils.absUrl(baseUrl, a.attributes['href']);
      final m = RegExp(r'/videos/([1-9]\d{0,8}/[a-z0-9-]+)/?').firstMatch(abs);
      final title = SiteParseUtils.cleanText(
        a.attributes['title'] ?? img?.attributes['alt'] ?? '',
      );
      if (m == null || title.isEmpty || !seen.add(m.group(1)!)) continue;
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: m.group(1)!,
          url: '$baseUrl/videos/${m.group(1)!}/',
          title: title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          coverHeaders: headers,
        ),
      );
    }
    final hasNext = doc
        .querySelectorAll('.pagination a')
        .any((a) => RegExp(r'next', caseSensitive: false).hasMatch(a.text));
    return SiteFeedPage(items: items, page: page, hasNext: hasNext);
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final region = (filters['region'] ?? '').trim();
    final effRegion = region.isNotEmpty ? region : tabKey;
    final sortBy = (filters['sort_by'] ?? '').trim();
    return _listing('/search/$effRegion/', effRegion, page, sortBy: sortBy);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final regionFilter = (filters['region'] ?? '').trim();
    final region = regionFilter.isNotEmpty
        ? regionFilter
        : tabKey.replaceFirst('_hot', '');
    final sortBy = (filters['sort_by'] ?? '').trim();
    final feed = await _listing(
      '/search/$region/',
      region,
      page,
      sortBy: sortBy.isNotEmpty ? sortBy : 'video_viewed',
    );
    return SiteFeedPage(
      items: SiteParseUtils.rankItemsByPopularity(feed.items),
      page: feed.page,
      hasNext: feed.hasNext,
    );
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final kw = query.trim();
    final encoded = Uri.encodeComponent(kw).replaceAll('%20', '+');
    final sortBy = (filters['sort_by'] ?? '').trim();
    return _listing('/search/$encoded/', kw, page, sortBy: sortBy);
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = '$baseUrl/videos/${item.mediaId}/';
    final html = await http.getText(url, siteId: siteId, referer: '$baseUrl/');
    final doc = html_parser.parse(html);
    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1')?.text ?? item.title,
    );
    final cover =
        doc.querySelector('meta[property="og:image"]')?.attributes['content'] ??
        item.coverUrl;
    final streams = <SiteVideoStream>[];
    final m = RegExp(r"video_url:\s*'([^']+)'").firstMatch(html);
    if (m != null) {
      final mediaUrl = SiteParseUtils.absUrl(baseUrl, m.group(1));
      if (mediaUrl.startsWith('https://')) {
        streams.add(
          SiteVideoStream(
            label: '原画 MP4',
            url: mediaUrl,
            headers: http.mediaHeadersFor(siteId, referer: '$baseUrl/'),
          ),
        );
      }
    }
    return SiteVideoDetail(
      item: item.copyWith(title: title.isNotEmpty ? title : item.title, coverUrl: cover),
      streams: streams,
    );
  }
}
