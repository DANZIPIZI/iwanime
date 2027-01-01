import 'dart:convert';

import 'package:html/parser.dart' as html_parser;
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';

// =============================================================================
// 1. Rule34Video (https://rule34video.com)
// =============================================================================
class Rule34VideoAdapter extends MultiSiteAdapter {
  const Rule34VideoAdapter({required super.http})
    : super(siteId: AppSiteId.rule34video);

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final sortBy = (filters['sort_by'] ?? '').trim();
    final basePath = tabKey == 'foryou' && page == 1 && sortBy.isEmpty
        ? '/for-you/'
        : '/latest-updates/$page/';
    final path = sortBy.isNotEmpty ? '$basePath?sort_by=$sortBy' : basePath;
    final html = await http.getText('$baseUrl$path', siteId: siteId);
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
    final sortBy = (filters['sort_by'] ?? '').trim();
    final path = sortBy.isNotEmpty
        ? '/latest-updates/$page/?sort_by=$sortBy'
        : switch (tabKey) {
            'rated' => '/top-rated/$page/',
            'views' => '/latest-updates/$page/?sort_by=video_viewed',
            _ => '/most-popular/$page/',
          };
    final html = await http.getText('$baseUrl$path', siteId: siteId);
    return parseFeedHtml(
      html,
      baseUrl: baseUrl,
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
    final slug = Uri.encodeComponent(
      query.trim().replaceAll(RegExp(r'\s+'), '-'),
    );
    final sortBy = (filters['sort_by'] ?? '').trim();
    final q = sortBy.isNotEmpty ? '?sort_by=$sortBy' : '';
    final html = await http.getText(
      '$baseUrl/search/$slug/$page/$q',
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
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = item.url.isNotEmpty
        ? item.url
        : '$baseUrl/video/${item.mediaId}/';
    final html = await http.getText(url, siteId: siteId);
    final headers = http.mediaHeadersFor(siteId, referer: url);
    return parseDetailHtml(
      html,
      baseUrl: baseUrl,
      fallbackItem: item,
      headers: headers,
    );
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final cards = doc.querySelectorAll('div[data-video-card-id], div.item.thumb');
    final items = <SiteMediaItem>[];
    final idRe = RegExp(r'/video/(\d+)/');

    for (final card in cards) {
      final link = card.querySelector('a.th, a[href*="/video/"]');
      final href = link?.attributes['href'] ?? '';
      final idMatch = idRe.firstMatch(href);
      final id =
          card.attributes['data-video-card-id']?.trim() ??
          idMatch?.group(1) ??
          '';
      if (id.isEmpty) continue;

      final img = card.querySelector('img');
      final title = SiteParseUtils.cleanText(
        card.querySelector('.thumb_title')?.text ??
            link?.attributes['title'] ??
            img?.attributes['alt'] ??
            'Video #$id',
      );
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final duration = SiteParseUtils.cleanText(
        card.querySelector('.time, .duration')?.text,
      );
      final views = SiteParseUtils.cleanText(
        card.querySelector('.video-views-count, .views')?.text,
      );
      final rating = SiteParseUtils.cleanText(
        card.querySelector('.video-card-meta__rating, .rating')?.text,
      );

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.rule34video,
          mediaId: id,
          url: SiteParseUtils.absUrl(baseUrl, href.isNotEmpty ? href : '/video/$id/'),
          title: title.isEmpty ? 'Video #$id' : title,
          coverUrl: cover,
          badgeText: duration.isEmpty ? null : duration,
          viewsText: views.isEmpty ? null : views,
          ratingText: rating.isEmpty ? null : rating,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector('.next a, a[title*="Next"], a[rel="next"]') != null ||
        deduped.length >= 16;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }

  static SiteVideoDetail parseDetailHtml(
    String html, {
    required String baseUrl,
    required SiteMediaItem fallbackItem,
    Map<String, String> headers = const {},
  }) {
    final doc = html_parser.parse(html);
    final streams = <SiteVideoStream>[];
    final seenUrls = <String>{};

    void addStream(String label, String rawUrl) {
      var u = SiteParseUtils.unescapeJsString(rawUrl.trim());
      if (u.startsWith('function/0/')) {
        u = u.substring('function/0/'.length);
      }
      u = SiteParseUtils.absUrl(baseUrl, u);
      if (u.isEmpty ||
          (!u.startsWith('http://') && !u.startsWith('https://')) ||
          !seenUrls.add(u)) {
        return;
      }
      streams.add(SiteVideoStream(label: label, url: u, headers: headers));
    }

    // 1. 解析 flashvars 中的多清晰度地址
    final kvMap = <String, String>{};
    for (final m in RegExp(
      r'''(video_(?:alt_)?url\d*(?:_text)?|preview_url|video_title)\s*:\s*['"]([^'"]+)['"]''',
    ).allMatches(html)) {
      kvMap[m.group(1)!] = m.group(2)!;
    }

    const urlKeys = [
      'video_alt_url4',
      'video_alt_url3',
      'video_alt_url2',
      'video_alt_url',
      'video_url',
    ];
    for (final key in urlKeys) {
      final rawUrl = kvMap[key];
      if (rawUrl == null || rawUrl.isEmpty) continue;
      final label =
          kvMap['${key}_text'] ??
          RegExp(r'(\d{3,4}p)', caseSensitive: false).firstMatch(rawUrl)?.group(1) ??
          '默认';
      addStream(label, rawUrl);
    }

    // 2. 补充 download=true 清晰度直链
    for (final a in doc.querySelectorAll('a[href*="download=true"]')) {
      final href = a.attributes['href'] ?? '';
      if (href.isEmpty) continue;
      final qMatch = RegExp(
        r'(\d{3,4})p?\.mp4',
        caseSensitive: false,
      ).firstMatch(href);
      final label = qMatch != null
          ? '${qMatch.group(1)}p'
          : SiteParseUtils.cleanText(a.text).isNotEmpty
          ? SiteParseUtils.cleanText(a.text)
          : 'MP4';
      addStream(label, href);
    }

    streams.sort((a, b) => _qualityWeight(b.label).compareTo(_qualityWeight(a.label)));

    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1.title_video, h1')?.text ??
          kvMap['video_title'] ??
          fallbackItem.title,
    );
    final preview = kvMap['preview_url'] != null
        ? SiteParseUtils.absUrl(baseUrl, kvMap['preview_url'])
        : fallbackItem.coverUrl;
    final desc = SiteParseUtils.cleanText(
      doc.querySelector('.video_description, .description')?.text,
    );

    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('.tag_item a, .tags a, a[href*="/tags/"]')) {
      final name = SiteParseUtils.cleanText(a.text);
      if (name.isNotEmpty && name.length <= 36) {
        tags.add(SiteTagLink(name: name, query: name));
      }
      if (tags.length >= 24) break;
    }

    final related = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: 1,
      coverHeaders: headers,
    ).items.where((e) => e.mediaId != fallbackItem.mediaId).take(16).toList();

    return SiteVideoDetail(
      item: fallbackItem.copyWith(
        title: title.isNotEmpty ? title : fallbackItem.title,
        coverUrl: preview.isNotEmpty ? preview : fallbackItem.coverUrl,
      ),
      streams: streams,
      description: desc,
      tags: tags,
      related: related,
    );
  }
}

// =============================================================================
// 2. MissAV (https://missav.ws 及自动镜像切换)
// =============================================================================
class MissavAdapter extends MultiSiteAdapter {
  const MissavAdapter({required super.http}) : super(siteId: AppSiteId.missav);

  static String _buildQuery(
    String basePath,
    int page,
    Map<String, String> filters, {
    String? forcedSort,
  }) {
    final params = <String, String>{};
    final sort = (forcedSort ?? filters['sort'] ?? '').trim();
    final filterVal = (filters['filters'] ?? '').trim();
    if (sort.isNotEmpty) params['sort'] = sort;
    if (filterVal.isNotEmpty) params['filters'] = filterVal;
    if (page > 1) params['page'] = '$page';
    if (params.isEmpty) return basePath;
    final qs = params.entries
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return '$basePath?$qs';
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final basePath = switch (tabKey) {
      'release' => '/release',
      'chinese-subtitle' => '/chinese-subtitle',
      'uncensored-leak' => '/uncensored-leak',
      _ => '/new',
    };
    final path = _buildQuery(basePath, page, filters);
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
    final path = switch (tabKey) {
      'today-hot' => _buildQuery('/today-hot', page, filters),
      'weekly-hot' => _buildQuery('/weekly-hot', page, filters),
      'monthly-hot' => _buildQuery('/monthly-hot', page, filters),
      _ => _buildQuery('/new', page, filters, forcedSort: 'monthly_views'),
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
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final q = Uri.encodeComponent(query.trim());
    final path = _buildQuery('/search/$q', page, filters);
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
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final relPath = _extractPath(item.url, '/${item.mediaId}');
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: relPath,
    );
    final pageUrl = '${res.baseUrl}$relPath';
    final headers = http.mediaHeadersFor(siteId, referer: pageUrl);
    return parseDetailHtml(
      res.body,
      baseUrl: res.baseUrl,
      fallbackItem: item,
      headers: headers,
    );
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final cards = doc.querySelectorAll('div.thumbnail.group');
    final items = <SiteMediaItem>[];
    final codeRe = RegExp(
      r'(?:/(?:cn|en|ja|ko|zh|dm\d+))?/([a-z0-9]+(?:-[a-z0-9]+)*-[a-z]*\d+)/?$',
      caseSensitive: false,
    );

    for (final card in cards) {
      String href = '';
      String mediaId = '';
      for (final a in card.querySelectorAll('a[href]')) {
        final candidateHref = a.attributes['href']?.trim() ?? '';
        if (candidateHref.isEmpty || candidateHref.startsWith('#')) continue;
        final cleanPath = Uri.tryParse(candidateHref)?.path ?? candidateHref;
        final m = codeRe.firstMatch(cleanPath);
        if (m != null) {
          href = candidateHref;
          mediaId = m.group(1)!;
          break;
        }
      }
      if (mediaId.isEmpty) {
        final fallbackLink = card.querySelector('div.truncate a[href], a[href]');
        href = fallbackLink?.attributes['href']?.trim() ?? '';
        final cleanPath = Uri.tryParse(href)?.path ?? href;
        mediaId =
            cleanPath.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '';
      }
      if (mediaId.isEmpty || href.isEmpty) continue;

      final img = card.querySelector('img');
      final title = SiteParseUtils.cleanText(
        card.querySelector('div.truncate a, a.text-secondary')?.text ??
            img?.attributes['alt'] ??
            mediaId.toUpperCase(),
      );
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final duration = SiteParseUtils.cleanText(
        card.querySelector('span.absolute, span.bottom-1')?.text,
      );

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.missav,
          mediaId: mediaId,
          url: SiteParseUtils.absUrl(baseUrl, href),
          title: title.isEmpty ? mediaId.toUpperCase() : title,
          coverUrl: cover,
          badgeText: duration.isEmpty ? null : duration,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector('a[rel="next"]') != null || deduped.length >= 12;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }

  /// Dean Edwards Packer 解包器（严格 base-62 词表 0-9a-zA-Z）
  static String unpackDeanEdwards(String html) {
    final re = RegExp(
      r'''eval\(function\(p,a,c,k,e,d\)\{.*?\}\('((?:\\.|[^'\\])*)'\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*'((?:\\.|[^'\\])*)'\.split\('\|'\)''',
      dotAll: true,
    );
    final buffer = StringBuffer();
    for (final m in re.allMatches(html)) {
      var payload = m.group(1)!.replaceAll(r"\'", "'").replaceAll(r'\\', '\\');
      final radix = int.tryParse(m.group(2) ?? '36') ?? 36;
      final count = int.tryParse(m.group(3) ?? '0') ?? 0;
      final symtab = m.group(4)!.split('|');
      final dict = <String, String>{};
      for (int i = 0; i < count && i < symtab.length; i++) {
        final key = _encodeBase(i, radix);
        final val = symtab[i];
        dict[key] = val.isEmpty ? key : val;
      }
      payload = payload.replaceAllMapped(RegExp(r'\b[0-9a-zA-Z]+\b'), (tok) {
        final k = tok.group(0)!;
        return dict[k] ?? k;
      });
      buffer.writeln(payload);
    }
    return buffer.toString();
  }

  static String _encodeBase(int value, int radix) {
    const alphabet =
        '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
    final r = radix.clamp(2, alphabet.length);
    if (value == 0) return '0';
    var n = value;
    final chars = <String>[];
    while (n > 0) {
      chars.add(alphabet[n % r]);
      n ~/= r;
    }
    return chars.reversed.join();
  }

  static List<String> extractM3u8Urls(String html) {
    final unpacked = unpackDeanEdwards(html);
    final combined = '$unpacked\n$html';
    final found = <String>{};
    final uuidRe = RegExp(
      r'''(https?://[^'"\s\\]+?/[0-9a-f-]{32,36}/playlist\.m3u8[^'"\s\\]*)''',
      caseSensitive: false,
    );
    for (final m in uuidRe.allMatches(combined)) {
      found.add(SiteParseUtils.unescapeJsString(m.group(1)!));
    }
    if (found.isEmpty) {
      // 从解包后脚本中的 CDN host + UUID 重建 playlist.m3u8
      for (final m in RegExp(
        r'''https?://([a-z0-9.-]+)/[^'"\s\\]*?/([0-9a-f-]{32,36})/''',
        caseSensitive: false,
      ).allMatches(unpacked)) {
        final host = m.group(1)!;
        final uuid = m.group(2)!;
        if (!host.contains('missav.')) {
          found.add('https://$host/$uuid/playlist.m3u8');
        }
      }
    }
    if (found.isEmpty) {
      for (final m in RegExp(
        r'''(https?://[^'"\s\\]+?\.m3u8[^'"\s\\]*)''',
        caseSensitive: false,
      ).allMatches(combined)) {
        found.add(SiteParseUtils.unescapeJsString(m.group(1)!));
      }
    }
    return found.toList(growable: false);
  }

  static SiteVideoDetail parseDetailHtml(
    String html, {
    required String baseUrl,
    required SiteMediaItem fallbackItem,
    Map<String, String> headers = const {},
  }) {
    final doc = html_parser.parse(html);
    final urls = extractM3u8Urls(html);
    final streams = <SiteVideoStream>[
      for (int i = 0; i < urls.length; i++)
        SiteVideoStream(
          label: i == 0 ? 'HLS 原画' : '线路 ${i + 1}',
          url: urls[i],
          headers: headers,
        ),
    ];

    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1.text-base, h1')?.text ?? fallbackItem.title,
    );
    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('a[href*="/genres/"], a[href*="/actresses/"]')) {
      final t = SiteParseUtils.cleanText(a.text);
      if (t.isNotEmpty && t.length <= 28) {
        tags.add(SiteTagLink(name: t, query: t));
      }
      if (tags.length >= 20) break;
    }

    final related = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: 1,
      coverHeaders: headers,
    ).items.where((e) => e.mediaId != fallbackItem.mediaId).take(14).toList();

    return SiteVideoDetail(
      item: fallbackItem.copyWith(
        title: title.isNotEmpty ? title : fallbackItem.title,
      ),
      streams: streams,
      tags: tags,
      related: related,
    );
  }
}

// =============================================================================
// 3. Jable (https://jable.vip / https://jable.tv)
// =============================================================================
class JableAdapter extends MultiSiteAdapter {
  const JableAdapter({required super.http}) : super(siteId: AppSiteId.jable);

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final sort = (filters['sort'] ?? '').trim();
    if (sort == 'hits' && tabKey == 'new') {
      final path = page > 1 ? '/label/hot/page/$page/' : '/label/hot/';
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
    final prefix = switch (tabKey) {
      'c28' => '/vodtype/28/',
      'c21' => '/vodtype/21/',
      'c22' => '/vodtype/22/',
      'c20' => '/vodtype/20/',
      'c24' => '/vodtype/24/',
      _ => '/label/new/',
    };
    final path = page > 1 ? '${prefix}page/$page/' : prefix;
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
    if (sort == 'hits' || sort == 'score') {
      return SiteFeedPage(
        items: SiteParseUtils.rankItemsByPopularity(parsed.items),
        page: parsed.page,
        hasNext: parsed.hasNext,
      );
    }
    return parsed;
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final prefix = switch (tabKey) {
      'c28_hot' => '/vodtype/28/',
      'c22_hot' => '/vodtype/22/',
      _ => '/label/hot/',
    };
    final path = page > 1 ? '${prefix}page/$page/' : prefix;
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
    if (tabKey == 'hot') return parsed;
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
    final q = Uri.encodeComponent(query.trim());
    final sort = (filters['sort'] ?? '').trim();
    final by = sort.isNotEmpty ? sort : 'time';
    final path = page <= 1
        ? '/vodsearch/$q-$by----------/'
        : '/vodsearch/$q-$by-----$page---/';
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
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final relPath = _extractPath(item.url, '/vodplay/${item.mediaId}-1-1/');
    final res = await http.getTextWithMirrorFallback(
      siteId: siteId,
      pathAndQuery: relPath,
    );
    final pageUrl = '${res.baseUrl}$relPath';
    final headers = http.mediaHeadersFor(siteId, referer: pageUrl);
    return parseDetailHtml(
      res.body,
      baseUrl: res.baseUrl,
      fallbackItem: item,
      headers: headers,
    );
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final cards = doc.querySelectorAll('div.video-img-box');
    final items = <SiteMediaItem>[];
    final idRe = RegExp(r'/vodplay/(\d+)-\d+-\d+');

    for (final card in cards) {
      final link = card.querySelector('h6.title a[href], a[href*="vodplay"]');
      final href = link?.attributes['href'] ?? '';
      final idMatch = idRe.firstMatch(href);
      final id =
          idMatch?.group(1) ??
          Uri.tryParse(href)?.pathSegments.where((e) => e.isNotEmpty).lastOrNull ??
          '';
      if (id.isEmpty) continue;

      final img = card.querySelector('img.lazyload, img');
      final title = SiteParseUtils.cleanText(
        link?.text ?? img?.attributes['alt'] ?? 'Video #$id',
      );
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final duration = SiteParseUtils.cleanText(
        card.querySelector('.label, .duration')?.text,
      );
      final subSpans = card.querySelectorAll('p.sub-title span');
      final views = subSpans.isNotEmpty
          ? SiteParseUtils.cleanText(subSpans.first.text)
          : '';

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.jable,
          mediaId: id,
          url: SiteParseUtils.absUrl(baseUrl, href),
          title: title.isEmpty ? 'Video #$id' : title,
          coverUrl: cover,
          badgeText: duration.isEmpty ? null : duration,
          viewsText: views.isEmpty ? null : views,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector('a.next, a[rel="next"], li.active + li a') != null ||
        deduped.length >= 12;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }

  static SiteVideoDetail parseDetailHtml(
    String html, {
    required String baseUrl,
    required SiteMediaItem fallbackItem,
    Map<String, String> headers = const {},
  }) {
    final doc = html_parser.parse(html);
    final streams = <SiteVideoStream>[];
    final seen = <String>{};

    void addUrl(String label, String raw) {
      final u = SiteParseUtils.unescapeJsString(raw.trim());
      if (u.startsWith('http') && seen.add(u)) {
        streams.add(SiteVideoStream(label: label, url: u, headers: headers));
      }
    }

    // player_aaaa 中的 "url":"..."
    final playerBlock = RegExp(
      r'player_aaaa\s*=\s*(\{.*?\})\s*;?\s*</script>',
      dotAll: true,
    ).firstMatch(html)?.group(1);
    if (playerBlock != null) {
      final m = RegExp(r'"url"\s*:\s*"([^"]+)"').firstMatch(playerBlock);
      if (m != null) {
        addUrl('HLS 原画', m.group(1)!);
      }
    }

    // 兜底匹配 hlsUrl 或直接 m3u8
    for (final m in RegExp(
      r'''(?:var\s+hlsUrl\s*=\s*|source\s*=\s*)['"](https?://[^'"]+\.m3u8[^'"]*)['"]''',
    ).allMatches(html)) {
      addUrl('HLS', m.group(1)!);
    }
    if (streams.isEmpty) {
      for (final m in RegExp(
        r'''(https?://[^'"\s\\]+\.m3u8[^'"\s\\]*)''',
      ).allMatches(html)) {
        addUrl('HLS', m.group(1)!);
      }
    }

    final title = SiteParseUtils.cleanText(
      doc.querySelector('h4, h1')?.text ?? fallbackItem.title,
    );
    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('h5.tags a, .tags a')) {
      final t = SiteParseUtils.cleanText(a.text);
      if (t.isNotEmpty && t.length <= 28) {
        tags.add(SiteTagLink(name: t, query: t));
      }
      if (tags.length >= 20) break;
    }

    final related = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: 1,
      coverHeaders: headers,
    ).items.where((e) => e.mediaId != fallbackItem.mediaId).take(14).toList();

    return SiteVideoDetail(
      item: fallbackItem.copyWith(
        title: title.isNotEmpty ? title : fallbackItem.title,
      ),
      streams: streams,
      tags: tags,
      related: related,
    );
  }
}

// =============================================================================
// 4. rou.video (https://rou.video)
// =============================================================================
class RouVideoAdapter extends MultiSiteAdapter {
  const RouVideoAdapter({required super.http})
    : super(siteId: AppSiteId.rouvideo);

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final tag = (filters['tag'] ?? '').trim();
    final order = (filters['order'] ?? '').trim();
    final basePath = tag.isNotEmpty
        ? '/t/${Uri.encodeComponent(tag)}'
        : (tabKey == 'v' ? '/v' : '/home');
    final params = <String>[
      if (order.isNotEmpty) 'order=${Uri.encodeQueryComponent(order)}',
      if (page > 1) 'page=$page',
    ];
    final path = params.isEmpty ? basePath : '$basePath?${params.join('&')}';
    final html = await http.getText('$baseUrl$path', siteId: siteId);
    final parsed = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
    if (order == 'views') {
      return SiteFeedPage(
        items: SiteParseUtils.rankItemsByPopularity(parsed.items),
        page: parsed.page,
        hasNext: parsed.hasNext,
      );
    }
    return parsed;
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final tag = (filters['tag'] ?? '').trim();
    final basePath = tag.isNotEmpty
        ? '/t/${Uri.encodeComponent(tag)}'
        : (tabKey == 'home_rank' ? '/home' : '/v');
    final html = await http.getText(
      '$baseUrl$basePath${page > 1 ? '?page=$page' : ''}',
      siteId: siteId,
    );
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
    final order = (filters['order'] ?? '').trim();
    final params = <String>[
      'q=$q',
      if (order.isNotEmpty) 'order=${Uri.encodeQueryComponent(order)}',
      if (page > 1) 'page=$page',
    ];
    final html = await http.getText(
      '$baseUrl/search?${params.join('&')}',
      siteId: siteId,
    );
    final parsed = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: page,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
    if (order == 'views') {
      return SiteFeedPage(
        items: SiteParseUtils.rankItemsByPopularity(parsed.items),
        page: parsed.page,
        hasNext: parsed.hasNext,
      );
    }
    return parsed;
  }

  @override
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = item.url.isNotEmpty ? item.url : '$baseUrl/v/${item.mediaId}';
    final html = await http.getText(url, siteId: siteId);
    final headers = http.mediaHeadersFor(siteId, referer: url);
    return parseDetailHtml(
      html,
      baseUrl: baseUrl,
      fallbackItem: item,
      headers: headers,
    );
  }

  static final RegExp _idRe = RegExp(r'^/v/([A-Za-z0-9]{16,40})/?$');
  static final RegExp _durRe = RegExp(
    r'^(?:(?:\d+[小小时時])?\d+分\d+秒|\d+:\d{2}(?::\d{2})?)$',
  );

  static bool _isMetaNoiseText(String text) {
    final t = text.trim();
    if (t.isEmpty) return true;
    if (_durRe.hasMatch(t)) return true;
    if (RegExp(r'^[\d.,kKmM萬万]+\s*(?:次觀看|次观看|views?)$', caseSensitive: false)
        .hasMatch(t)) {
      return true;
    }
    if (RegExp(r'^(?:HD|4K|1080P|720P|VIP|NEW)$', caseSensitive: false)
        .hasMatch(t)) {
      return true;
    }
    return false;
  }

  /// 向上查找仅归属于当前视频 ID 的最外层独立卡片容器，严防越界抓到整个网格/栏目共用标题
  static dynamic _findOwnCardContainer(dynamic anchor, String targetId) {
    dynamic best = anchor;
    dynamic cur = anchor.parent;
    for (int depth = 0; depth < 3 && cur != null; depth++) {
      final childVideoIds = <String>{};
      for (final a in cur.querySelectorAll('a[href^="/v/"]')) {
        final m = _idRe.firstMatch(a.attributes['href'] ?? '');
        if (m != null) childVideoIds.add(m.group(1)!);
        if (childVideoIds.length > 1) break;
      }
      if (childVideoIds.length == 1 && childVideoIds.contains(targetId)) {
        best = cur;
        cur = cur.parent;
      } else {
        break;
      }
    }
    return best;
  }

  static String _extractAnchorTitleText(dynamic anchor) {
    for (final sel in const ['h3', 'h2', 'h4', 'p', '.line-clamp-2', '.truncate']) {
      final candidate = SiteParseUtils.cleanText(anchor.querySelector(sel)?.text);
      if (candidate.isNotEmpty && !_isMetaNoiseText(candidate)) {
        return candidate;
      }
    }
    final titleAttr = SiteParseUtils.cleanText(anchor.attributes['title']);
    if (titleAttr.isNotEmpty && !_isMetaNoiseText(titleAttr)) {
      return titleAttr;
    }
    // 剔除角标 span（时长/播放量）后的剩余文案，避免封面链接上的时长覆盖真实标题
    final clone = anchor.clone(true);
    for (final sp in clone.querySelectorAll('span')) {
      final t = SiteParseUtils.cleanText(sp.text);
      if (_isMetaNoiseText(t)) sp.remove();
    }
    final raw = SiteParseUtils.cleanText(clone.text);
    if (raw.isNotEmpty && !_isMetaNoiseText(raw)) {
      return raw;
    }
    return '';
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final anchors = doc.querySelectorAll('a[href^="/v/"]');

    // 先按视频 ID 分组聚合（同一卡片常见「封面 <a> + 标题 <a>」双链接），彻底杜绝标题串卡与重复
    final orderedIds = <String>[];
    final grouped = <String, List<dynamic>>{};
    final hrefById = <String, String>{};
    for (final a in anchors) {
      final href = a.attributes['href'] ?? '';
      final m = _idRe.firstMatch(href);
      if (m == null) continue;
      final id = m.group(1)!;
      if (!grouped.containsKey(id)) {
        orderedIds.add(id);
        grouped[id] = [];
        hrefById[id] = href;
      }
      grouped[id]!.add(a);
    }

    final items = <SiteMediaItem>[];
    for (final id in orderedIds) {
      final links = grouped[id]!;
      final cardRoot = _findOwnCardContainer(links.first, id);

      String cover = '';
      String imgAlt = '';
      for (final a in links) {
        final img = a.querySelector('img');
        if (img != null) {
          if (cover.isEmpty) cover = SiteParseUtils.firstImgSrc(img, baseUrl);
          if (imgAlt.isEmpty) imgAlt = SiteParseUtils.cleanText(img.attributes['alt']);
        }
      }
      if (cover.isEmpty) {
        final img = cardRoot.querySelector('img');
        if (img != null) {
          cover = SiteParseUtils.firstImgSrc(img, baseUrl);
          if (imgAlt.isEmpty) imgAlt = SiteParseUtils.cleanText(img.attributes['alt']);
        }
      }

      String title = '';
      // 1. 优先从所有指向本 ID 的 <a> 内部提取标题
      for (final a in links) {
        final t = _extractAnchorTitleText(a);
        if (t.length > title.length) title = t;
      }
      // 2. 其次在当前视频专属卡片容器内查找标题节点（已确认不含其他视频）
      if (title.isEmpty && cardRoot != links.first) {
        for (final sel in const ['h3', 'h2', 'h4', '.line-clamp-2', '.truncate', 'div.text-sm']) {
          final t = SiteParseUtils.cleanText(cardRoot.querySelector(sel)?.text);
          if (t.isNotEmpty && !_isMetaNoiseText(t)) {
            title = t;
            break;
          }
        }
      }
      // 3. 兜底使用本卡片封面 img alt
      if (title.isEmpty && imgAlt.isNotEmpty && !_isMetaNoiseText(imgAlt)) {
        title = imgAlt;
      }
      if (title.isEmpty && cover.isEmpty) continue;

      String? duration;
      String? views;
      for (final sp in cardRoot.querySelectorAll('span')) {
        final t = SiteParseUtils.cleanText(sp.text);
        if (t.isEmpty) continue;
        if (duration == null && _durRe.hasMatch(t)) {
          duration = t;
        } else if (views == null &&
            (t.contains('次觀看') || t.contains('次观看') || t.contains('views'))) {
          views = t;
        }
      }

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.rouvideo,
          mediaId: id,
          url: SiteParseUtils.absUrl(baseUrl, hrefById[id]!),
          title: title.isEmpty ? id : title,
          coverUrl: cover,
          badgeText: duration,
          viewsText: views,
          coverHeaders: coverHeaders,
        ),
      );
    }

    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: items.length >= 12,
    );
  }

  /// 精确解密 rou.video 的 `ev:$R[...]={d:"<base64>",k:<int>}` 载荷
  static String? decryptEvPayload(String base64Data, int k) {
    try {
      final bytes = base64.decode(base64Data);
      final chars = List<int>.generate(
        bytes.length,
        (i) => ((bytes[i] & 0xFF) - k) & 0xFF,
        growable: false,
      );
      return utf8.decode(chars, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  static String? extractVideoUrlFromHtml(String html) {
    final evMatch =
        RegExp(
          r'ev\s*:\s*\$R\[\d+\]\s*=\s*\{d\s*:\s*"([^"]+)"\s*,\s*k\s*:\s*(\d+)\}',
        ).firstMatch(html) ??
        RegExp(
          r'\{d\s*:\s*"([A-Za-z0-9+/=]{40,})"\s*,\s*k\s*:\s*(\d+)\}',
        ).firstMatch(html);

    if (evMatch != null) {
      final k = int.tryParse(evMatch.group(2) ?? '0') ?? 0;
      final decoded = decryptEvPayload(evMatch.group(1)!, k);
      if (decoded != null) {
        final urlMatch = RegExp(
          r'"videoUrl"\s*:\s*"([^"]+)"',
        ).firstMatch(decoded);
        if (urlMatch != null) {
          return SiteParseUtils.unescapeJsString(urlMatch.group(1)!);
        }
      }
    }

    final direct = RegExp(r'"videoUrl"\s*:\s*"([^"]+)"').firstMatch(html);
    if (direct != null) {
      return SiteParseUtils.unescapeJsString(direct.group(1)!);
    }
    final m3u8 = RegExp(
      r'''(https?://[^'"\s\\]+\.m3u8[^'"\s\\]*)''',
    ).firstMatch(html);
    return m3u8 != null ? SiteParseUtils.unescapeJsString(m3u8.group(1)!) : null;
  }

  static SiteVideoDetail parseDetailHtml(
    String html, {
    required String baseUrl,
    required SiteMediaItem fallbackItem,
    Map<String, String> headers = const {},
  }) {
    final doc = html_parser.parse(html);
    final videoUrl = extractVideoUrlFromHtml(html);
    final streams = <SiteVideoStream>[
      if (videoUrl != null && videoUrl.isNotEmpty)
        SiteVideoStream(label: '原画', url: videoUrl, headers: headers),
    ];
    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1')?.text ?? fallbackItem.title,
    );
    final related = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: 1,
      coverHeaders: headers,
    ).items.where((e) => e.mediaId != fallbackItem.mediaId).take(14).toList();

    return SiteVideoDetail(
      item: fallbackItem.copyWith(
        title: title.isNotEmpty ? title : fallbackItem.title,
      ),
      streams: streams,
      related: related,
    );
  }
}

// =============================================================================
// 5. Pornhub (https://www.pornhub.com)
// =============================================================================
class PornhubAdapter extends MultiSiteAdapter {
  const PornhubAdapter({required super.http})
    : super(siteId: AppSiteId.pornhub);

  static String _buildFilterParams(
    Map<String, String> filters, {
    required String defaultOrder,
    required int page,
    String? searchQuery,
  }) {
    final o = (filters['o'] ?? '').trim().isNotEmpty
        ? filters['o']!.trim()
        : defaultOrder;
    final t = (filters['t'] ?? '').trim();
    final hd = (filters['hd'] ?? '').trim();
    final dur = (filters['duration'] ?? '').trim();
    final params = <String>[
      if (searchQuery != null && searchQuery.isNotEmpty)
        'search=${Uri.encodeQueryComponent(searchQuery)}',
      if (o.isNotEmpty) 'o=$o',
      if (t.isNotEmpty) 't=$t',
      if (hd == '1') 'hd=1',
      if (dur == 'short') 'max_duration=10',
      if (dur == 'medium') ...['min_duration=10', 'max_duration=30'],
      if (dur == 'long') 'min_duration=30',
      'page=$page',
    ];
    return params.join('&');
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final defaultOrder = tabKey == 'ht' ? 'ht' : 'cm';
    final qs = _buildFilterParams(
      filters,
      defaultOrder: defaultOrder,
      page: page,
    );
    final html = await http.getText('$baseUrl/video?$qs', siteId: siteId);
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
    final defaultOrder = switch (tabKey) {
      'tr' => 'tr',
      'ht' => 'ht',
      _ => 'mv',
    };
    final qs = _buildFilterParams(
      filters,
      defaultOrder: defaultOrder,
      page: page,
    );
    final html = await http.getText('$baseUrl/video?$qs', siteId: siteId);
    return parseFeedHtml(
      html,
      baseUrl: baseUrl,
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
    final qs = _buildFilterParams(
      filters,
      defaultOrder: '',
      page: page,
      searchQuery: query.trim(),
    );
    final html = await http.getText(
      '$baseUrl/video/search?$qs',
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
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) async {
    final url = item.url.isNotEmpty
        ? item.url
        : '$baseUrl/view_video.php?viewkey=${item.mediaId}';
    final html = await http.getText(url, siteId: siteId);
    final headers = http.mediaHeadersFor(siteId, referer: url);
    final detail = parseDetailHtml(
      html,
      baseUrl: baseUrl,
      fallbackItem: item,
      headers: headers,
    );

    // 并发展开所有 /video/get_media JSON 清晰度清单，消除串行等待
    final expanded = <SiteVideoStream>[];
    final seen = <String>{};
    final mediaJsonUrls = <String>[];
    for (final s in detail.streams) {
      if (s.url.contains('/video/get_media')) {
        mediaJsonUrls.add(s.url);
      } else if (seen.add(s.url)) {
        expanded.add(s);
      }
    }

    if (mediaJsonUrls.isNotEmpty) {
      final results = await Future.wait(
        mediaJsonUrls.map(
          (u) => http
              .getJson(u, siteId: siteId, referer: url)
              .catchError((_) => null),
        ),
      );
      for (final jsonList in results) {
        if (jsonList is! List) continue;
        for (final entry in jsonList) {
          if (entry is Map && entry['videoUrl'] is String) {
            final u = (entry['videoUrl'] as String).trim();
            final q = entry['quality']?.toString() ?? 'MP4';
            if (u.startsWith('http') && seen.add(u)) {
              final fmt = u.toLowerCase().contains('.m3u8') ? 'HLS' : 'MP4';
              final label = q.endsWith('p') ? '$q $fmt' : '${q}p $fmt';
              expanded.add(
                SiteVideoStream(label: label, url: u, headers: headers),
              );
            }
          }
        }
      }
    }

    if (expanded.isEmpty) return detail;
    expanded.sort(
      (a, b) => _qualityWeight(b.label).compareTo(_qualityWeight(a.label)),
    );
    return SiteVideoDetail(
      item: detail.item,
      streams: expanded,
      description: detail.description,
      tags: detail.tags,
      related: detail.related,
      comments: detail.comments,
    );
  }

  static SiteFeedPage parseFeedHtml(
    String html, {
    required String baseUrl,
    required int page,
    Map<String, String> coverHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    final cards = doc.querySelectorAll('li.pcVideoListItem, li[data-video-vkey]');
    final items = <SiteMediaItem>[];
    final vkRe = RegExp(r'viewkey=([0-9a-zA-Z]+)');

    for (final card in cards) {
      final link = card.querySelector(
        'span.title a[href], div.title a[href], a[href*="view_video.php"]',
      );
      final href = link?.attributes['href'] ?? '';
      final vk =
          card.attributes['data-video-vkey']?.trim() ??
          vkRe.firstMatch(href)?.group(1) ??
          '';
      if (vk.isEmpty) continue;

      final img = card.querySelector('img');
      final title = SiteParseUtils.cleanText(
        link?.attributes['title'] ??
            link?.text ??
            img?.attributes['alt'] ??
            vk,
      );
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      final duration = SiteParseUtils.cleanText(
        card.querySelector('var.duration, span.time')?.text,
      );
      final views = SiteParseUtils.cleanText(
        card.querySelector('span.views var, div.views')?.text,
      );
      final rating = SiteParseUtils.cleanText(
        card.querySelector('.rating-container .value, .rating')?.text,
      );

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.pornhub,
          mediaId: vk,
          url: SiteParseUtils.absUrl(
            baseUrl,
            href.isNotEmpty ? href : '/view_video.php?viewkey=$vk',
          ),
          title: title.isEmpty ? vk : title,
          coverUrl: cover,
          badgeText: duration.isEmpty ? null : duration,
          viewsText: views.isEmpty ? null : views,
          ratingText: rating.isEmpty ? null : rating,
          coverHeaders: coverHeaders,
        ),
      );
    }

    final deduped = SiteParseUtils.dedupeById(items);
    final hasNext =
        doc.querySelector('li.page_next a, a[rel="next"]') != null ||
        deduped.length >= 16;
    return SiteFeedPage(items: deduped, page: page, hasNext: hasNext);
  }

  static SiteVideoDetail parseDetailHtml(
    String html, {
    required String baseUrl,
    required SiteMediaItem fallbackItem,
    Map<String, String> headers = const {},
  }) {
    final doc = html_parser.parse(html);
    final streams = <SiteVideoStream>[];
    final seen = <String>{};

    void addStream(String label, String rawUrl) {
      final u = SiteParseUtils.unescapeJsString(rawUrl.trim());
      if (u.startsWith('http') && seen.add(u)) {
        streams.add(SiteVideoStream(label: label, url: u, headers: headers));
      }
    }

    // 扫描含 mediaDefinitions 的脚本块
    for (final script in doc.querySelectorAll('script')) {
      final text = script.text;
      if (!text.contains('mediaDefinitions')) continue;

      for (final m in RegExp(
        r'"height"\s*:\s*(\d+)[^{}]*?"format"\s*:\s*"(hls|mp4)"[^{}]*?"videoUrl"\s*:\s*"(https?:[^"]+)"',
      ).allMatches(text)) {
        final h = m.group(1)!;
        final fmt = m.group(2)!.toUpperCase();
        addStream('${h}p $fmt', m.group(3)!);
      }
      for (final m in RegExp(
        r'"format"\s*:\s*"(hls|mp4)"[^{}]*?"videoUrl"\s*:\s*"(https?:[^"]+)"[^{}]*?"quality"\s*:\s*"?(\d+)"?',
      ).allMatches(text)) {
        final fmt = m.group(1)!.toUpperCase();
        final q = m.group(3)!;
        addStream('${q}p $fmt', m.group(2)!);
      }
      if (streams.isEmpty) {
        for (final m in RegExp(
          r'"videoUrl"\s*:\s*"(https?:[^"]+)"',
        ).allMatches(text)) {
          final u = SiteParseUtils.unescapeJsString(m.group(1)!);
          if (u.contains('.m3u8') || u.contains('.mp4') || u.contains('get_media')) {
            addStream(u.contains('.m3u8') ? 'HLS' : 'MP4', u);
          }
        }
      }
    }

    streams.sort(
      (a, b) => _qualityWeight(b.label).compareTo(_qualityWeight(a.label)),
    );

    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1.title span, h1')?.text ?? fallbackItem.title,
    );
    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('.tagsWrapper a, a[href*="/video?c="]')) {
      final t = SiteParseUtils.cleanText(a.text);
      if (t.isNotEmpty && t.length <= 28 && t != '+') {
        tags.add(SiteTagLink(name: t, query: t));
      }
      if (tags.length >= 20) break;
    }

    final related = parseFeedHtml(
      html,
      baseUrl: baseUrl,
      page: 1,
      coverHeaders: headers,
    ).items.where((e) => e.mediaId != fallbackItem.mediaId).take(14).toList();

    return SiteVideoDetail(
      item: fallbackItem.copyWith(
        title: title.isNotEmpty ? title : fallbackItem.title,
      ),
      streams: streams,
      tags: tags,
      related: related,
    );
  }
}

int _qualityWeight(String label) {
  final m = RegExp(r'(\d{3,4})').firstMatch(label);
  final numPart = m != null ? int.tryParse(m.group(1)!) ?? 0 : 0;
  // MP4 直链可走 Android NativeVideoProxy（Conscrypt TLS 1.3 + HTTP/2 + 2MB 预热），同清晰度优先于 HLS
  final bonus = label.toUpperCase().contains('MP4') ? 5 : 0;
  return numPart * 10 + bonus;
}

String _extractPath(String url, String fallbackPath) {
  if (url.isEmpty) return fallbackPath;
  final uri = Uri.tryParse(url);
  if (uri == null || uri.path.isEmpty) return fallbackPath;
  return uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
}
