import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:i_iwara/app/multisite/adapters/photo_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';
import 'package:uuid/uuid.dart';

// =============================================================================
// 1. WordPress REST API 写真通用适配器
//    直接走官方 /wp-json/wp/v2/posts?_embed=wp:term,wp:featuredmedia，
//    并完整支持 CosplayTele 内嵌视频（REST 内容 + 完整文章页兜底提取）。
//    覆盖：CosplayTele、NudeCosplay
// =============================================================================
class WordPressRestPhotoConfig {
  final String domain;
  final String homeUrl;
  final String apiBaseUrl;
  final int eroCategory;
  final int nudeCategory;
  final int videoCategory;
  final List<int> categories;
  final List<int> excludeCategories;
  final List<int> excludeTags;
  final String popularPath;
  final String popularSelector;
  final String monthPath;
  final String weekPath;
  final String titleNoisePattern;
  final bool requireWpUploadsPath;
  final bool checkCossoraVideo;

  const WordPressRestPhotoConfig({
    required this.domain,
    required this.homeUrl,
    required this.apiBaseUrl,
    this.eroCategory = 0,
    this.nudeCategory = 0,
    this.videoCategory = 0,
    this.categories = const [],
    this.excludeCategories = const [],
    this.excludeTags = const [],
    this.popularPath = '/',
    this.popularSelector = '',
    this.monthPath = '',
    this.weekPath = '',
    this.titleNoisePattern = '',
    this.requireWpUploadsPath = true,
    this.checkCossoraVideo = false,
  });

  static const cosplaytele = WordPressRestPhotoConfig(
    domain: 'cosplaytele.com',
    homeUrl: 'https://cosplaytele.com',
    apiBaseUrl: 'https://cosplaytele.com/wp-json/wp/v2',
    eroCategory: 194,
    nudeCategory: 193,
    videoCategory: 850,
    excludeCategories: [589],
    popularPath: '/',
    checkCossoraVideo: true,
  );

  static const nudecosplay = WordPressRestPhotoConfig(
    domain: 'nudecosplay.biz',
    homeUrl: 'https://nudecosplay.biz',
    apiBaseUrl: 'https://nudecosplay.biz/wp-json/wp/v2',
    eroCategory: 1790,
    nudeCategory: 1794,
    excludeCategories: [3373],
    popularPath: '/most-popular/',
    popularSelector: '.jeg_main_content article .jeg_post_title a[href]',
    monthPath: '/popular-this-month/',
    weekPath: '/popular-this-week/',
    titleNoisePattern: r'\s*/nudecosplay\.biz/\s*$',
  );
}

class WordPressRestPhotoAdapter extends MultiSiteAdapter {
  final WordPressRestPhotoConfig config;
  final Map<String, Map<String, dynamic>> _postCache = {};

  WordPressRestPhotoAdapter({
    required super.siteId,
    required super.http,
    required this.config,
  });

  static String _stripHtmlText(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return SiteParseUtils.cleanText(html_parser.parseFragment(raw).text);
  }

  static List<String> extractPostImages(
    Map<String, dynamic> post, {
    required bool requireWpUploadsPath,
  }) {
    final contentHtml = post['content'] is Map
        ? post['content']['rendered']?.toString() ?? ''
        : '';
    if (contentHtml.isEmpty) return const [];
    final doc = html_parser.parseFragment(contentHtml);
    final out = <String>[];
    final seen = <String>{};
    for (final img in doc.querySelectorAll('img')) {
      final raw = (img.attributes['data-src'] ??
              img.attributes['data-lazy-src'] ??
              img.attributes['src'] ??
              '')
          .trim();
      if (!raw.startsWith('https://')) continue;
      final u = Uri.tryParse(raw);
      if (u == null) continue;
      if (!RegExp(r'\.(?:jpe?g|png|webp|gif)$', caseSensitive: false)
          .hasMatch(u.path)) {
        continue;
      }
      if (requireWpUploadsPath && !u.path.contains('/wp-content/uploads/')) {
        continue;
      }
      final w = int.tryParse(img.attributes['width'] ?? '') ?? 0;
      final h = int.tryParse(img.attributes['height'] ?? '') ?? 0;
      if (w > 0 && h > 0 && (w > h ? w : h) < 500) continue;
      if (seen.add(raw)) out.add(raw);
    }
    return out;
  }

  static List<SiteMediaItem> parsePostsJson(
    List<dynamic> posts, {
    required AppSiteId siteId,
    required WordPressRestPhotoConfig config,
    Map<String, String> coverHeaders = const {},
  }) {
    final items = <SiteMediaItem>[];
    final noiseRe = config.titleNoisePattern.isNotEmpty
        ? RegExp(config.titleNoisePattern, caseSensitive: false)
        : null;

    for (final raw in posts) {
      if (raw is! Map) continue;
      final post = Map<String, dynamic>.from(raw);
      final idNum = post['id'];
      if (idNum == null) continue;
      final id = idNum.toString();

      final pages = extractPostImages(
        post,
        requireWpUploadsPath: config.requireWpUploadsPath,
      );
      var title = _stripHtmlText(
        post['title'] is Map ? post['title']['rendered']?.toString() : null,
      );
      if (noiseRe != null) {
        title = title.replaceAll(noiseRe, '').trim();
      }
      if (title.isEmpty) continue;

      String cover = '';
      final embedded = post['_embedded'];
      if (embedded is Map && embedded['wp:featuredmedia'] is List) {
        final fmList = embedded['wp:featuredmedia'] as List;
        if (fmList.isNotEmpty && fmList.first is Map) {
          final src = fmList.first['source_url']?.toString() ?? '';
          if (src.startsWith('https://')) cover = src;
        }
      }
      if (cover.isEmpty && pages.isNotEmpty) {
        cover = pages.first;
      }
      if (cover.isEmpty && pages.isEmpty) continue;

      String? categoryLabel;
      if (embedded is Map && embedded['wp:term'] is List) {
        final names = <String>[];
        for (final group in embedded['wp:term'] as List) {
          if (group is! List) continue;
          for (final t in group) {
            if (t is Map && t['taxonomy'] == 'category') {
              final n = _stripHtmlText(t['name']?.toString());
              if (n.isNotEmpty) names.add(n);
            }
          }
        }
        if (names.isNotEmpty) categoryLabel = names.take(2).join(' · ');
      }

      final hasVideoHint = config.checkCossoraVideo &&
          RegExp(r'\bvideo|\+\s*\d+\s*vid|<iframe|<video', caseSensitive: false)
              .hasMatch(
                '$title ${post['content'] is Map ? post['content']['rendered'] ?? '' : ''}',
              );
      final badge = pages.isNotEmpty
          ? (hasVideoHint ? '${pages.length}P·视频' : '${pages.length}P')
          : (hasVideoHint ? '视频' : null);

      final dateRaw = post['date']?.toString() ?? '';
      final dateStr = dateRaw.length >= 10 ? dateRaw.substring(0, 10) : dateRaw;
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: id,
          url: post['link']?.toString() ?? '${config.homeUrl}/?p=$id',
          title: title,
          coverUrl: cover,
          badgeText: badge,
          categoryLabel: categoryLabel,
          publishedAt: dateStr.isEmpty ? null : dateStr,
          coverHeaders: coverHeaders,
        ),
      );
    }
    return SiteParseUtils.dedupeById(items);
  }

  void _rememberPosts(List<dynamic> posts) {
    for (final raw in posts) {
      if (raw is! Map) continue;
      final id = raw['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      _postCache.remove(id);
      _postCache[id] = Map<String, dynamic>.from(raw);
      while (_postCache.length > 40) {
        _postCache.remove(_postCache.keys.first);
      }
    }
  }

  Map<String, dynamic> _baseQueryParams({
    String rating = 'all',
    String orderby = '',
  }) {
    final params = <String, dynamic>{'_embed': 'wp:term,wp:featuredmedia'};
    final cats = <int>[...config.categories];
    final exCats = <int>[...config.excludeCategories];
    if (rating == 'video' && config.videoCategory > 0) {
      cats.add(config.videoCategory);
    } else if (config.eroCategory > 0 && config.nudeCategory > 0) {
      if (rating == 'ero') {
        cats.add(config.eroCategory);
        exCats.add(config.nudeCategory);
      } else if (rating == 'nude') {
        cats.add(config.nudeCategory);
      } else {
        cats.addAll([config.eroCategory, config.nudeCategory]);
      }
    }
    if (cats.isNotEmpty) params['categories'] = cats.join(',');
    if (exCats.isNotEmpty) params['categories_exclude'] = exCats.join(',');
    if (config.excludeTags.isNotEmpty) {
      params['tags_exclude'] = config.excludeTags.join(',');
    }
    if (orderby == 'modified' || orderby == 'title') {
      params['orderby'] = orderby;
      if (orderby == 'title') params['order'] = 'asc';
    }
    return params;
  }

  Future<SiteFeedPage> _fetchPostsListing({
    required int page,
    String rating = 'all',
    String orderby = '',
    String? searchQuery,
  }) async {
    final params = {
      ..._baseQueryParams(rating: rating, orderby: orderby),
      'per_page': 20,
      'page': page,
      if (searchQuery != null && searchQuery.isNotEmpty) 'search': searchQuery,
    };
    final resp = await http.requestRaw(
      '${config.apiBaseUrl}/posts',
      siteId: siteId,
      queryParameters: params,
      isJson: true,
    );
    if (resp.statusCode == 400 &&
        resp.body.contains('rest_post_invalid_page_number')) {
      return SiteFeedPage(items: const [], page: page, hasNext: false);
    }
    if (!resp.isOk) {
      final fallbackJson = await http.getJson(
        '${config.apiBaseUrl}/posts',
        siteId: siteId,
        queryParameters: params,
      );
      final list = fallbackJson is List ? fallbackJson : const <dynamic>[];
      _rememberPosts(list);
      final items = parsePostsJson(
        list,
        siteId: siteId,
        config: config,
        coverHeaders: http.mediaHeadersFor(siteId, referer: '${config.homeUrl}/'),
      );
      return SiteFeedPage(items: items, page: page, hasNext: list.length >= 20);
    }
    final data = resp.decodeJson();
    final list = data is List ? data : const <dynamic>[];
    _rememberPosts(list);
    final totalPages = int.tryParse(resp.header('x-wp-totalpages') ?? '');
    final items = parsePostsJson(
      list,
      siteId: siteId,
      config: config,
      coverHeaders: http.mediaHeadersFor(siteId, referer: '${config.homeUrl}/'),
    );
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: totalPages != null ? page < totalPages : list.length >= 20,
      totalPages: totalPages,
    );
  }

  Future<SiteFeedPage> _fetchPopularByPath(
    String path,
    int page, {
    String rating = 'all',
  }) async {
    if (page > 1) {
      return _fetchPostsListing(page: page, rating: rating);
    }
    try {
      final html = await http.getText('${config.homeUrl}$path', siteId: siteId);
      final doc = html_parser.parse(html);
      Iterable<dom.Element> links;
      if (siteId == AppSiteId.cosplaytele) {
        dom.Element? heading;
        for (final h in doc.querySelectorAll('h3')) {
          if (RegExp(r'Popular Cosplay', caseSensitive: false).hasMatch(h.text)) {
            heading = h;
            break;
          }
        }
        final slider = heading?.parent?.nextElementSibling;
        links = slider?.querySelectorAll('.post-title a[href]') ?? const [];
      } else if (config.popularSelector.isNotEmpty) {
        links = doc.querySelectorAll(config.popularSelector);
      } else {
        links = doc.querySelectorAll('article a[href]');
      }

      final slugs = <String>[];
      final seen = <String>{};
      for (final a in links) {
        final href = a.attributes['href'] ?? '';
        final u = Uri.tryParse(href);
        if (u == null || !u.host.endsWith(config.domain)) continue;
        final segs = u.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segs.length != 1) continue;
        final slug = Uri.decodeComponent(segs.first);
        if (slug.isNotEmpty && seen.add(slug)) {
          slugs.add(slug);
          if (slugs.length >= 20) break;
        }
      }

      if (slugs.isNotEmpty) {
        final json = await http.getJson(
          '${config.apiBaseUrl}/posts',
          siteId: siteId,
          queryParameters: {
            ..._baseQueryParams(rating: rating),
            'per_page': 20,
            'slug': slugs.join(','),
          },
        );
        if (json is List && json.isNotEmpty) {
          _rememberPosts(json);
          final bySlug = <String, dynamic>{};
          for (final p in json) {
            if (p is Map && p['slug'] != null) {
              try {
                bySlug[Uri.decodeComponent(p['slug'].toString())] = p;
              } catch (_) {}
            }
          }
          final ordered = <dynamic>[
            for (final s in slugs)
              if (bySlug.containsKey(s)) bySlug[s],
          ];
          final items = parsePostsJson(
            ordered.isNotEmpty ? ordered : json,
            siteId: siteId,
            config: config,
            coverHeaders: http.mediaHeadersFor(
              siteId,
              referer: '${config.homeUrl}/',
            ),
          );
          if (items.isNotEmpty) {
            return SiteFeedPage(items: items, page: 1, hasNext: true);
          }
        }
      }
    } catch (_) {
      // 榜单页受限时平滑回退至官方 WP REST API 列表
    }
    final fallback = await _fetchPostsListing(page: page, rating: rating);
    return SiteFeedPage(
      items: SiteParseUtils.rankItemsByPopularity(fallback.items),
      page: fallback.page,
      hasNext: fallback.hasNext,
    );
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final ratingFilter = (filters['rating'] ?? '').trim();
    final orderby = (filters['orderby'] ?? '').trim();
    final rating = ratingFilter.isNotEmpty
        ? ratingFilter
        : (tabKey == 'ero' || tabKey == 'nude' || tabKey == 'video'
              ? tabKey
              : 'all');
    if (tabKey == 'recommend' && orderby.isEmpty) {
      return _fetchPopularByPath(config.popularPath, page, rating: rating);
    }
    return _fetchPostsListing(page: page, rating: rating, orderby: orderby);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final ratingFilter = (filters['rating'] ?? '').trim();
    final rating = ratingFilter.isNotEmpty ? ratingFilter : 'all';
    if (tabKey == 'month' && config.monthPath.isNotEmpty) {
      return _fetchPopularByPath(config.monthPath, page, rating: rating);
    }
    if (tabKey == 'week' && config.weekPath.isNotEmpty) {
      return _fetchPopularByPath(config.weekPath, page, rating: rating);
    }
    return _fetchPopularByPath(config.popularPath, page, rating: rating);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final ratingFilter = (filters['rating'] ?? '').trim();
    final orderby = (filters['orderby'] ?? '').trim();
    return _fetchPostsListing(
      page: page,
      rating: ratingFilter.isNotEmpty ? ratingFilter : 'all',
      orderby: orderby,
      searchQuery: query.trim(),
    );
  }

  /// 从帖子标题/正文中提取原帖声明的视频数量（如 "76 photos and 31 videos" -> 31）
  static int parseClaimedVideoCount(String text) {
    final m = RegExp(
      r'(?:^|[^\d])(\d{1,3})\s*(?:videos?|vids?|部视频|段视频|个视频)\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (m != null) {
      return int.tryParse(m.group(1) ?? '') ?? 0;
    }
    return 0;
  }

  /// 从正文中提取所有视频直链与内嵌播放器链接（支持多 iframe、多 <video>、常见视频托管页与裸链接）
  static List<SiteVideoStream> extractVideoStreamsFromHtmlFragments({
    required List<String> htmlFragments,
    required String homeUrl,
    required String pageRef,
    required Map<String, String> headers,
    int claimedVideoCount = 0,
  }) {
    final rawEntries = <({String url, bool isDirect})>[];
    final seenUrls = <String>{};

    final bareEmbedRe = RegExp(
      r'''https?://(?:www\.)?(?:cossora\.stream/(?:embed|e|v)/[A-Za-z0-9_-]+|d000d\.com/[ed]/[A-Za-z0-9_-]+|dood(?:stream|s)?\.[a-z]+/[ed]/[A-Za-z0-9_-]+|streamtape\.[a-z]+/[ev]/[A-Za-z0-9_-]+|filemoon\.[a-z]+/[ed]/[A-Za-z0-9_-]+|mixdrop\.[a-z]+/[ef]/[A-Za-z0-9_-]+|vidhide[a-z]*\.[a-z]+/[ev]/[A-Za-z0-9_-]+|voe\.sx/e/[A-Za-z0-9_-]+)''',
      caseSensitive: false,
    );

    for (final html in htmlFragments) {
      if (html.isEmpty) continue;
      final candidates = WordPressPhotoAdapter.extractVideoCandidatesFromHtml(
        html,
        homeUrl,
      );
      for (final direct in candidates.directUrls) {
        if (seenUrls.add(direct)) {
          rawEntries.add((url: direct, isDirect: true));
        }
      }
      final embeds = <String>[...candidates.iframeUrls];
      for (final m in bareEmbedRe.allMatches(html)) {
        embeds.add(m.group(0)!);
      }
      for (final embed in embeds) {
        if (seenUrls.add(embed)) {
          rawEntries.add((url: embed, isDirect: false));
          if (rawEntries.length >= 50) break;
        }
      }
      if (rawEntries.length >= 50) break;
    }

    final total = rawEntries.length;
    return <SiteVideoStream>[
      for (int i = 0; i < total; i++)
        SiteVideoStream(
          label: total == 1 && claimedVideoCount > 1
              ? '合集视频 (原帖 $claimedVideoCount 段合集)'
              : '视频 ${i + 1}',
          url: rawEntries[i].url,
          headers: headers,
        ),
    ];
  }

  Future<({List<SiteVideoStream> streams, int claimedVideoCount})>
  _extractEmbeddedVideos({
    required String contentHtml,
    required String postUrl,
    required String title,
    required String excerpt,
  }) async {
    final claimed = parseClaimedVideoCount('$title $excerpt $contentHtml');
    final fragments = <String>[contentHtml];
    final headers = http.mediaHeadersFor(siteId, referer: postUrl);

    var streams = extractVideoStreamsFromHtmlFragments(
      htmlFragments: fragments,
      homeUrl: config.homeUrl,
      pageRef: postUrl,
      headers: headers,
      claimedVideoCount: claimed,
    );

    // 若 REST 正文未含视频，或原帖标注视频数量多于 REST 中找到的数量（可能存在完整页/分页额外嵌入），
    // 拉取完整文章页与分页子页补全全部视频源
    final looksLikeHasVideo =
        claimed > 0 ||
        RegExp(
          r'video|\+\s*\d+\s*vid|mp4|clips?|cossora|\[video',
          caseSensitive: false,
        ).hasMatch('$title $excerpt $contentHtml');

    final needFullHtml =
        (streams.isEmpty && looksLikeHasVideo) ||
        (claimed > streams.length && streams.length < 50);

    if (needFullHtml && postUrl.startsWith('http')) {
      try {
        final fullHtml = await http.getText(
          postUrl,
          siteId: siteId,
          referer: '${config.homeUrl}/',
          detectChallenge: false,
        );
        if (fullHtml.isNotEmpty) {
          fragments.add(fullHtml);
          // 检查 WordPress 多页文章分页（如 /2/、/3/）中是否还有其余视频嵌入
          final doc = html_parser.parse(fullHtml);
          final extraPages = <String>[];
          for (final a in doc.querySelectorAll(
            'div.page-links a[href], .page-links a.post-page-numbers[href]',
          )) {
            final href = a.attributes['href'] ?? '';
            if (href.isEmpty) continue;
            final abs = SiteParseUtils.absUrl(config.homeUrl, href);
            if (abs != postUrl && !extraPages.contains(abs)) {
              extraPages.add(abs);
            }
          }
          if (extraPages.isNotEmpty) {
            final extraHtmls = await Future.wait(
              extraPages.take(8).map(
                (u) => http
                    .getText(
                      u,
                      siteId: siteId,
                      referer: postUrl,
                      detectChallenge: false,
                    )
                    .then<String?>((v) => v)
                    .catchError((_) => null),
              ),
            );
            for (final h in extraHtmls) {
              if (h != null && h.isNotEmpty) fragments.add(h);
            }
          }
          streams = extractVideoStreamsFromHtmlFragments(
            htmlFragments: fragments,
            homeUrl: config.homeUrl,
            pageRef: postUrl,
            headers: headers,
            claimedVideoCount: claimed,
          );
        }
      } catch (_) {}
    }

    // 后台静默预解析第 1 条内嵌视频（cossora.stream 现已支持本地 AES-256-CBC 毫秒级解密）
    for (final s in streams) {
      if (SiteHttpClient.isVideoEmbedUrl(s.url)) {
        unawaited(
          http
              .resolveVideoEmbedUrl(
                embedUrl: s.url,
                siteId: siteId,
                referer: postUrl,
              )
              .catchError((_) => null),
        );
        break;
      }
    }

    return (streams: streams, claimedVideoCount: claimed);
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    Map<String, dynamic>? post = _postCache[item.mediaId];
    if (post == null) {
      if (RegExp(r'^[1-9]\d{0,14}$').hasMatch(item.mediaId)) {
        final data = await http.getJson(
          '${config.apiBaseUrl}/posts/${item.mediaId}',
          siteId: siteId,
          queryParameters: {'_embed': 'wp:term,wp:featuredmedia'},
        );
        if (data is Map) post = Map<String, dynamic>.from(data);
      } else {
        final data = await http.getJson(
          '${config.apiBaseUrl}/posts',
          siteId: siteId,
          queryParameters: {
            'slug': item.mediaId,
            'per_page': 1,
            '_embed': 'wp:term,wp:featuredmedia',
          },
        );
        if (data is List && data.isNotEmpty && data.first is Map) {
          post = Map<String, dynamic>.from(data.first as Map);
        }
      }
      if (post != null) _postCache[item.mediaId] = post;
    }

    if (post == null) {
      throw SiteAccessException(
        siteId: siteId,
        message: '未找到该图集内容',
        targetUrl: item.url,
      );
    }

    final headers = http.mediaHeadersFor(
      siteId,
      referer: '${config.homeUrl}/',
    );
    final imgUrls = extractPostImages(
      post,
      requireWpUploadsPath: config.requireWpUploadsPath,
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

    final tags = <SiteTagLink>[];
    final embedded = post['_embedded'];
    if (embedded is Map && embedded['wp:term'] is List) {
      for (final group in embedded['wp:term'] as List) {
        if (group is! List) continue;
        for (final t in group) {
          if (t is! Map) continue;
          final name = _stripHtmlText(t['name']?.toString());
          if (name.isEmpty) continue;
          tags.add(
            SiteTagLink(
              name: name,
              query: name,
              group: t['taxonomy'] == 'category' ? '分类' : '标签',
            ),
          );
        }
      }
    }

    final title = _stripHtmlText(
      post['title'] is Map ? post['title']['rendered']?.toString() : item.title,
    );
    final excerpt = _stripHtmlText(
      post['excerpt'] is Map ? post['excerpt']['rendered']?.toString() : '',
    );
    final contentHtml = post['content'] is Map
        ? post['content']['rendered']?.toString() ?? ''
        : '';
    final postUrl = post['link']?.toString() ?? item.url;

    // CosplayTele 内嵌视频提取（REST + 完整文章页/分页兜底 + 多视频完整保留）
    final videoInfo = config.checkCossoraVideo
        ? await _extractEmbeddedVideos(
            contentHtml: contentHtml,
            postUrl: postUrl,
            title: title,
            excerpt: excerpt,
          )
        : (streams: const <SiteVideoStream>[], claimedVideoCount: 0);
    final embeddedVideos = videoInfo.streams;
    final claimedVideos = videoInfo.claimedVideoCount;

    String description = excerpt;
    if (config.checkCossoraVideo && claimedVideos > embeddedVideos.length) {
      final note = embeddedVideos.length == 1
          ? '说明：原帖标注 $claimedVideos 段视频，站方网页端合并为 1 条完整合集视频在线播放。'
          : (embeddedVideos.isEmpty
                ? '说明：原帖标注 $claimedVideos 段视频，但站方未在网页嵌入在线播放器（仅提供网盘压缩包）。'
                : '说明：原帖标注 $claimedVideos 段视频，网页端共嵌入 ${embeddedVideos.length} 条可播视频流。');
      description = description.isEmpty ? note : '$description\n$note';
    }

    final dateRaw = post['date']?.toString() ?? '';

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: imgUrls.isNotEmpty ? imgUrls.first : item.coverUrl,
        badgeText: embeddedVideos.isNotEmpty
            ? '${pages.length}P · ${embeddedVideos.length}视频'
            : '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      tags: tags.take(24).toList(),
      description: description,
      postedOn: dateRaw.length >= 10 ? dateRaw.substring(0, 10) : dateRaw,
      imageHeaders: headers,
      embeddedVideos: embeddedVideos,
    );
  }
}

// =============================================================================
// 2. PornPics (https://www.pornpics.com) — 官方 JSON 分页 + 全套原图
// =============================================================================
class PornPicsAdapter extends MultiSiteAdapter {
  PornPicsAdapter({required super.http}) : super(siteId: AppSiteId.pornpics);

  final Map<String, Map<String, String>> _feedParams = {};

  static const Map<String, Map<String, String>> _defaultFeedParams = {
    'popular': {
      'category_id': '2586',
      'period': '3',
      'lang': 'en',
      'orientation': '3',
    },
    'rating': {
      'category_id': '3296',
      'period': '1',
      'lang': 'en',
      'orientation': '3',
    },
    'recent': {
      'category_id': '2587',
      'period': '0',
      'lang': 'en',
      'orientation': '3',
    },
  };

  static List<SiteMediaItem> parseApiItems(
    List<dynamic> data, {
    required String baseUrl,
    Map<String, String> coverHeaders = const {},
  }) {
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    for (final x in data) {
      if (x is! Map || x['outLink'] == true) continue;
      final gUrl = SiteParseUtils.absUrl(baseUrl, x['g_url']?.toString());
      final m = RegExp(r'/galleries/([a-z0-9-]+-\d{1,12})/').firstMatch(gUrl);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final cover = SiteParseUtils.absUrl(
        baseUrl,
        (x['t_url_460'] ?? x['t_url'])?.toString(),
      );
      var title = SiteParseUtils.cleanText(
        html_parser.parseFragment(x['desc']?.toString() ?? '').text,
      );
      if (title.isEmpty) {
        title = m.group(1)!.replaceFirst(RegExp(r'-\d+$'), '').replaceAll('-', ' ');
      }
      items.add(
        SiteMediaItem(
          siteId: AppSiteId.pornpics,
          mediaId: m.group(1)!,
          url: gUrl,
          title: title,
          coverUrl: cover,
          coverHeaders: coverHeaders,
        ),
      );
    }
    return items;
  }

  List<SiteMediaItem> _parseCardsHtml(String html) {
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final a in doc.querySelectorAll('a[data-gid][href]')) {
      final gUrl = SiteParseUtils.absUrl(baseUrl, a.attributes['href']);
      final m = RegExp(r'/galleries/([a-z0-9-]+-\d{1,12})/').firstMatch(gUrl);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final img = a.querySelector('img');
      var title = SiteParseUtils.cleanText(
        a.attributes['title'] ?? img?.attributes['alt'] ?? '',
      );
      if (title.isEmpty) {
        title = m.group(1)!.replaceFirst(RegExp(r'-\d+$'), '').replaceAll('-', ' ');
      }
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: m.group(1)!,
          url: gUrl,
          title: title,
          coverUrl: SiteParseUtils.firstImgSrc(img, baseUrl),
          coverHeaders: headers,
        ),
      );
    }
    return items;
  }

  Future<SiteFeedPage> _fetchFeed(String key, int page) async {
    final normalizedKey = switch (key) {
      'rating' => 'rating',
      'recent' => 'recent',
      _ => 'popular',
    };
    if (page == 1 || !_feedParams.containsKey(normalizedKey)) {
      try {
        final html = await http.getText(
          '$baseUrl/$normalizedKey/',
          siteId: siteId,
        );
        final cid = RegExp(r'''var\s+P_CID\s*=\s*['"](\d+)['"]''')
            .firstMatch(html)
            ?.group(1);
        final period = RegExp(r'''var\s+PP_PERIOD\s*=\s*['"](\d+)['"]''')
            .firstMatch(html)
            ?.group(1);
        if (cid != null && period != null) {
          _feedParams[normalizedKey] = {
            'category_id': cid,
            'period': period,
            'lang': 'en',
            'orientation': '3',
          };
        }
        if (page == 1) {
          final items = _parseCardsHtml(html);
          if (items.isNotEmpty) {
            return SiteFeedPage(
              items: items,
              page: 1,
              hasNext:
                  items.length >= 16 &&
                  (_feedParams.containsKey(normalizedKey) ||
                      _defaultFeedParams.containsKey(normalizedKey)),
            );
          }
        }
      } catch (_) {
        // HTML 首页若遇站方断连/限流，无缝切至官方 JSON 分页接口兜底
      }
    }
    final params =
        _feedParams[normalizedKey] ?? _defaultFeedParams[normalizedKey];
    if (params == null) {
      return SiteFeedPage(items: const [], page: page, hasNext: false);
    }
    final data = await http.getJson(
      '$baseUrl/popular/api/galleries/list/',
      siteId: siteId,
      referer: '$baseUrl/$normalizedKey/',
      queryParameters: {
        ...params,
        'offset': (page - 1) * 20,
        'limit': 20,
      },
    );
    final rows = data is List ? data : const <dynamic>[];
    final items = parseApiItems(
      rows,
      baseUrl: baseUrl,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
    return SiteFeedPage(items: items, page: page, hasNext: rows.length >= 20);
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final sort = (filters['sort'] ?? '').trim();
    return _fetchFeed(sort.isNotEmpty ? sort : tabKey, page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final sort = (filters['sort'] ?? '').trim();
    return _fetchFeed(sort.isNotEmpty ? sort : tabKey, page);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final data = await http.getJson(
      '$baseUrl/search/srch.php',
      siteId: siteId,
      queryParameters: {
        'q': query.trim(),
        'offset': (page - 1) * 20,
        'limit': 20,
        'lang': 'en',
      },
    );
    final rows = data is List ? data : const <dynamic>[];
    final items = parseApiItems(
      rows,
      baseUrl: baseUrl,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
    return SiteFeedPage(items: items, page: page, hasNext: rows.length >= 20);
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final url = '$baseUrl/galleries/${item.mediaId}/';
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final headers = http.mediaHeadersFor(siteId, referer: url);

    final pages = <SiteGalleryPageEntry>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('#main a[data-tid][href]')) {
      final imgUrl = SiteParseUtils.absUrl(baseUrl, a.attributes['href']);
      if (imgUrl.startsWith('https://') && seen.add(imgUrl)) {
        pages.add(
          SiteGalleryPageEntry(
            index: pages.length + 1,
            pageUrl: imgUrl,
            directImageUrl: imgUrl,
            headers: headers,
          ),
        );
      }
    }

    final title = SiteParseUtils.cleanText(
      doc.querySelector('h1')?.text ?? item.title,
    );
    final tags = <SiteTagLink>[];
    for (final a in doc.querySelectorAll('.gallery-info .tags a[href]')) {
      final n = SiteParseUtils.cleanText(a.text);
      if (n.isNotEmpty) tags.add(SiteTagLink(name: n, query: n));
    }

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title.isNotEmpty ? title : item.title,
        coverUrl: pages.isNotEmpty ? pages.first.directImageUrl : item.coverUrl,
        badgeText: '${pages.length}P',
      ),
      pageCount: pages.length,
      pages: pages,
      tags: tags,
      imageHeaders: headers,
    );
  }
}

// =============================================================================
// 3. yande.re (https://yande.re) — Moebooru 官方 JSON API（单图模式 + 丰富元数据）
// =============================================================================
class YandereAdapter extends MultiSiteAdapter {
  const YandereAdapter({required super.http})
    : super(siteId: AppSiteId.yandere);

  static List<SiteMediaItem> parsePostsJson(
    List<dynamic> rows, {
    Map<String, String> coverHeaders = const {},
  }) {
    final items = <SiteMediaItem>[];
    for (final raw in rows) {
      if (raw is! Map) continue;
      final id = raw['id']?.toString() ?? '';
      final cover = (raw['preview_url'] ?? raw['sample_url'] ?? '').toString();
      final sample = (raw['sample_url'] ?? raw['jpeg_url'] ?? raw['file_url'] ?? '')
          .toString();
      final jpegUrl = (raw['jpeg_url'] ?? '').toString();
      final original = (raw['file_url'] ?? raw['jpeg_url'] ?? sample).toString();
      if (id.isEmpty || cover.isEmpty || original.isEmpty) continue;
      final tags = (raw['tags']?.toString() ?? '')
          .split(RegExp(r'\s+'))
          .where((e) => e.isNotEmpty)
          .toList();
      final title = tags.isNotEmpty
          ? tags.take(5).map((t) => t.replaceAll('_', ' ')).join(' ')
          : 'yande.re #$id';
      final score = (raw['score'] as num?)?.toInt();
      final width = (raw['width'] as num?)?.toInt();
      final height = (raw['height'] as num?)?.toInt();
      final fileSize = (raw['file_size'] as num?)?.toInt();
      final sampleSize = (raw['sample_file_size'] as num?)?.toInt();
      final createdAt = (raw['created_at'] as num?)?.toInt();
      final rating = raw['rating']?.toString() ?? '';
      final author = raw['author']?.toString() ?? '';
      final source = raw['source']?.toString() ?? '';

      items.add(
        SiteMediaItem(
          siteId: AppSiteId.yandere,
          mediaId: id,
          url: 'https://yande.re/post/show/$id',
          title: title,
          coverUrl: cover,
          badgeText: rating.isNotEmpty ? rating.toUpperCase() : null,
          viewsText: score != null ? '★ $score' : null,
          authorName: author.isNotEmpty ? author : null,
          coverHeaders: coverHeaders,
          extra: {
            'sampleUrl': sample,
            if (jpegUrl.isNotEmpty) 'jpegUrl': jpegUrl,
            'originalUrl': original,
            'tags': tags,
            if (width != null && height != null) 'dimensions': '${width}×$height',
            if (fileSize != null && fileSize > 0) 'fileSize': fileSize,
            if (sampleSize != null && sampleSize > 0) 'sampleSize': sampleSize,
            if (createdAt != null && createdAt > 0) 'createdAt': createdAt,
            if (rating.isNotEmpty) 'rating': rating,
            if (score != null) 'score': score,
            if (source.isNotEmpty) 'source': source,
          },
        ),
      );
    }
    return SiteParseUtils.dedupeById(items);
  }

  static String _composeTagQuery({
    required String baseTags,
    Map<String, String> filters = const {},
  }) {
    final words = baseTags
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    final rating = (filters['rating'] ?? '').trim();
    final order = (filters['order'] ?? '').trim();
    final minScore = (filters['min_score'] ?? '').trim();

    if (rating.isNotEmpty) {
      words.removeWhere((w) => w.toLowerCase().startsWith('rating:'));
      words.add('rating:$rating');
    }
    if (order.isNotEmpty) {
      words.removeWhere((w) => w.toLowerCase().startsWith('order:'));
      words.add('order:$order');
    }
    if (minScore.isNotEmpty) {
      words.removeWhere((w) => w.toLowerCase().startsWith('score:'));
      words.add('score:>=$minScore');
    }
    return words.join(' ');
  }

  Future<SiteFeedPage> _fetchPosts(String tags, int page) async {
    final data = await http.getJson(
      '$baseUrl/post.json',
      siteId: siteId,
      referer: '$baseUrl/',
      queryParameters: {
        'limit': 27,
        'page': page,
        if (tags.isNotEmpty) 'tags': tags,
      },
    );
    final rows = data is List ? data : const <dynamic>[];
    final items = parsePostsJson(
      rows,
      coverHeaders: http.mediaHeadersFor(siteId),
    );
    return SiteFeedPage(items: items, page: page, hasNext: rows.length >= 20);
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final baseTags = switch (tabKey) {
      'safe' => 'rating:safe',
      'explicit' => 'rating:explicit',
      _ => '',
    };
    return _fetchPosts(
      _composeTagQuery(baseTags: baseTags, filters: filters),
      page,
    );
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final baseTags = tabKey == 'explicit_score'
        ? 'rating:explicit order:score'
        : 'order:score';
    return _fetchPosts(
      _composeTagQuery(baseTags: baseTags, filters: filters),
      page,
    );
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) => _fetchPosts(
    _composeTagQuery(baseTags: query.trim(), filters: filters),
    page,
  );

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final headers = http.mediaHeadersFor(siteId, referer: '$baseUrl/');
    // 列表接口 post.json 已带全量 sample_url / file_url / tags / 分辨率 / 体积，
    // 非强制刷新时直接零延迟内存构建，省掉多余往返！
    final cachedSample = item.extra['sampleUrl']?.toString() ?? '';
    final cachedOrig = item.extra['originalUrl']?.toString() ?? '';
    final cachedTags = item.extra['tags'];
    if (episodeId != '__force_network__' &&
        cachedSample.isNotEmpty &&
        cachedOrig.isNotEmpty &&
        cachedTags is List &&
        cachedTags.isNotEmpty) {
      final fileSize = (item.extra['fileSize'] as num?)?.toInt();
      final sizeMb = fileSize != null && fileSize > 0
          ? '${(fileSize / (1024 * 1024)).toStringAsFixed(2)} MB'
          : null;
      final createdAt = (item.extra['createdAt'] as num?)?.toInt();
      final postedOn = createdAt != null && createdAt > 0
          ? DateTime.fromMillisecondsSinceEpoch(createdAt * 1000)
              .toIso8601String()
              .substring(0, 10)
          : null;
      final dims = item.extra['dimensions']?.toString();
      final source = item.extra['source']?.toString() ?? '';
      return SiteGalleryDetail(
        item: item,
        pageCount: 1,
        pages: [
          SiteGalleryPageEntry(
            index: 1,
            pageUrl: cachedOrig,
            directImageUrl: cachedOrig,
            headers: headers,
          ),
        ],
        tags: cachedTags
            .take(40)
            .map(
              (t) => SiteTagLink(
                name: t.toString().replaceAll('_', ' '),
                query: t.toString(),
              ),
            )
            .toList(),
        description: [
          '作品 ID：#${item.mediaId}',
          if (dims != null && dims.isNotEmpty)
            '分辨率：$dims${sizeMb != null ? ' ($sizeMb)' : ''}',
          if (item.extra['rating'] != null) '分级：${item.extra['rating']}',
          if (item.extra['score'] != null) '评分：★ ${item.extra['score']}',
          if (item.authorName?.isNotEmpty ?? false) '上传者：${item.authorName}',
          if (source.isNotEmpty) '来源：$source',
        ].join('\n'),
        postedOn: postedOn,
        imageHeaders: headers,
      );
    }

    final data = await http.getJson(
      '$baseUrl/post.json',
      siteId: siteId,
      referer: '$baseUrl/',
      queryParameters: {'tags': 'id:${item.mediaId}', 'limit': 1},
    );
    final post =
        data is List && data.isNotEmpty && data.first is Map ? data.first as Map : const {};
    final sample =
        (post['sample_url'] ?? post['jpeg_url'] ?? item.extra['sampleUrl'] ?? '')
            .toString();
    final jpegUrl = (post['jpeg_url'] ?? item.extra['jpegUrl'] ?? '').toString();
    final original =
        (post['file_url'] ??
                post['jpeg_url'] ??
                item.extra['originalUrl'] ??
                sample)
            .toString();
    final bestUrl = original.isNotEmpty ? original : item.coverUrl;
    final tagNames = (post['tags']?.toString() ?? '')
        .split(RegExp(r'\s+'))
        .where((e) => e.isNotEmpty)
        .take(40)
        .toList();
    final width = (post['width'] as num?)?.toInt();
    final height = (post['height'] as num?)?.toInt();
    final fileSize = (post['file_size'] as num?)?.toInt();
    final sizeMb = fileSize != null && fileSize > 0
        ? '${(fileSize / (1024 * 1024)).toStringAsFixed(2)} MB'
        : null;
    final author = post['author']?.toString() ?? item.authorName ?? '';
    final source = post['source']?.toString() ?? '';
    final createdAt = (post['created_at'] as num?)?.toInt();
    final postedOn = createdAt != null
        ? DateTime.fromMillisecondsSinceEpoch(createdAt * 1000)
            .toIso8601String()
            .substring(0, 10)
        : null;

    final pages = <SiteGalleryPageEntry>[
      if (bestUrl.isNotEmpty)
        SiteGalleryPageEntry(
          index: 1,
          pageUrl: bestUrl,
          directImageUrl: bestUrl,
          headers: headers,
        ),
    ];
    return SiteGalleryDetail(
      item: item.copyWith(
        authorName: author.isNotEmpty ? author : item.authorName,
        badgeText: '原图',
        extra: {
          ...item.extra,
          if (sample.isNotEmpty) 'sampleUrl': sample,
          if (jpegUrl.isNotEmpty) 'jpegUrl': jpegUrl,
          'originalUrl': bestUrl,
          if (fileSize != null && fileSize > 0) 'fileSize': fileSize,
          if (width != null && height != null) 'dimensions': '${width}×$height',
        },
      ),
      pageCount: pages.length,
      pages: pages,
      tags: tagNames
          .map((t) => SiteTagLink(name: t.replaceAll('_', ' '), query: t))
          .toList(),
      description: [
        '作品 ID：#${item.mediaId}',
        if (width != null && height != null)
          '分辨率：$width × $height${sizeMb != null ? ' ($sizeMb)' : ''}',
        if (post['rating'] != null) '分级：${post['rating']}',
        if (post['score'] != null) '评分：★ ${post['score']}',
        if (author.isNotEmpty) '上传者：$author',
        if (source.isNotEmpty) '来源：$source',
      ].join('\n'),
      postedOn: postedOn,
      imageHeaders: headers,
    );
  }
}

// =============================================================================
// 4. Gelbooru (https://gelbooru.com) — 单图直看 + 分类标签跳转 + 清晰元数据 + 筛选
// =============================================================================
class GelbooruAdapter extends MultiSiteAdapter {
  const GelbooruAdapter({required super.http})
    : super(siteId: AppSiteId.gelbooru);

  static const _pageSize = 42;

  /// 根据 Gelbooru 静态 CDN 缩略图地址直接推导高清预览图与原图直链：
  /// `https://imgX.gelbooru.com/thumbnails/aa/bb/thumbnail_<hash>.jpg`
  /// -> sample: `.../samples/aa/bb/sample_<hash>.jpg`
  /// -> origJpg: `.../images/aa/bb/<hash>.jpg`
  /// -> origPng: `.../images/aa/bb/<hash>.png`
  /// 浏览大图与上下滑动时 0 次请求 gelbooru.com HTML，彻底杜绝 HTTP 429 限流！
  static ({String sampleUrl, String origJpgUrl, String origPngUrl})?
  deriveMediaUrlsFromThumb(String thumbUrl) {
    final m = RegExp(
      r'^(https?://[^/]+)/thumbnails/([0-9a-f]{2}/[0-9a-f]{2})/thumbnail_([0-9a-f]+)\.[a-z0-9]+',
      caseSensitive: false,
    ).firstMatch(thumbUrl.trim());
    if (m == null) return null;
    final origin = m.group(1)!;
    final shard = m.group(2)!;
    final hash = m.group(3)!;
    return (
      sampleUrl: '$origin/samples/$shard/sample_$hash.jpg',
      origJpgUrl: '$origin/images/$shard/$hash.jpg',
      origPngUrl: '$origin/images/$shard/$hash.png',
    );
  }

  /// 清理 Gelbooru img[alt] 中堆叠的全量标签与 score:/rating: 噪声，提取干净短标题与元信息
  static ({String title, List<String> tags, String? scoreText, String? ratingText})
      parseThumbAlt(String rawAlt, String id) {
    final tokens = SiteParseUtils.cleanText(rawAlt)
        .split(RegExp(r'\s+'))
        .where((e) => e.isNotEmpty)
        .toList();
    String? score;
    String? rating;
    final cleanTags = <String>[];
    for (final tok in tokens) {
      final lower = tok.toLowerCase();
      if (lower.startsWith('score:')) {
        score = tok.substring(6).trim();
      } else if (lower.startsWith('rating:')) {
        rating = tok.substring(7).trim();
      } else if (!lower.startsWith('user:') && !lower.startsWith('id:')) {
        cleanTags.add(tok);
      }
    }
    final shortTitle = cleanTags.isNotEmpty
        ? cleanTags.take(4).map((t) => t.replaceAll('_', ' ')).join(' · ')
        : 'Gelbooru #$id';
    return (
      title: shortTitle,
      tags: cleanTags,
      scoreText: (score != null && score.isNotEmpty) ? '★ $score' : null,
      ratingText: (rating != null && rating.isNotEmpty)
          ? rating.substring(0, 1).toUpperCase()
          : null,
    );
  }

  /// 解析 Gelbooru 详情页 HTML（独立静态纯函数，便于单测验证）
  static SiteGalleryDetail parseDetailHtml(
    String html, {
    required String baseUrl,
    required SiteMediaItem item,
    required Map<String, String> headers,
  }) {
    final doc = html_parser.parse(html);

    String original = '';
    for (final a in doc.querySelectorAll('a[href]')) {
      if (RegExp(r'original image', caseSensitive: false).hasMatch(a.text)) {
        original = SiteParseUtils.absUrl(baseUrl, a.attributes['href']);
        break;
      }
    }
    final sampleImg = SiteParseUtils.firstImgSrc(doc.querySelector('#image'), baseUrl);
    if (original.isEmpty) original = sampleImg;
    if (original.isEmpty) original = item.coverUrl;

    // 检查动图/视频（Gelbooru 含 .mp4 / .webm 作品）
    final embeddedVideos = <SiteVideoStream>[];
    for (final srcEl in doc.querySelectorAll('video source[src], video[src]')) {
      final vUrl = SiteParseUtils.absUrl(baseUrl, srcEl.attributes['src']);
      if (vUrl.startsWith('http')) {
        embeddedVideos.add(
          SiteVideoStream(label: '原画视频', url: vUrl, headers: headers),
        );
      }
    }

    // 分类提取标签（画师 / 作品 / 角色 / 元数据 / 常规标签）
    final tags = <SiteTagLink>[];
    final seenTagQueries = <String>{};
    String groupForLi(dom.Element li) {
      final cls = li.className.toLowerCase();
      if (cls.contains('artist')) return '画师';
      if (cls.contains('copyright')) return '作品';
      if (cls.contains('character')) return '角色';
      if (cls.contains('metadata')) return '元数据';
      return '标签';
    }

    final tagContainers = doc.querySelectorAll('#tag-list li, #tag-sidebar li');
    final stats = <String>[];
    String? postedOn;
    for (final li in tagContainers) {
      final cls = li.className.toLowerCase();
      if (cls.contains('tag-type-')) {
        final grp = groupForLi(li);
        for (final a in li.querySelectorAll('a[href*="tags="]')) {
          final name = SiteParseUtils.cleanText(a.text);
          if (name.isEmpty || name == '?' || name == '+' || name == '-') continue;
          final query = Uri.tryParse(
                SiteParseUtils.absUrl(baseUrl, a.attributes['href']),
              )?.queryParameters['tags']?.trim() ??
              name.replaceAll(' ', '_');
          if (query.isEmpty || !seenTagQueries.add(query.toLowerCase())) continue;
          tags.add(SiteTagLink(name: name, query: query, group: grp));
        }
      } else {
        // 提取清晰统计项（Size / Rating / Score / Posted / Source）
        final txt = SiteParseUtils.cleanText(li.text);
        if (txt.startsWith('Posted:')) {
          postedOn = txt.replaceFirst('Posted:', '').trim();
        } else if (txt.startsWith('Size:') ||
            txt.startsWith('Rating:') ||
            txt.startsWith('Score:') ||
            txt.startsWith('Source:')) {
          stats.add(txt);
        }
      }
    }

    // 兜底：若站点简化了 li class，直接取标签链接
    if (tags.isEmpty) {
      for (final a in doc.querySelectorAll('#tag-list a[href*="tags="], #tag-sidebar a[href*="tags="]')) {
        final n = SiteParseUtils.cleanText(a.text);
        if (n.isEmpty || n == '?' || n == '+' || n == '-') continue;
        final q = n.replaceAll(' ', '_');
        if (seenTagQueries.add(q.toLowerCase())) {
          tags.add(SiteTagLink(name: n, query: q));
        }
      }
    }

    final artists = tags.where((t) => t.group == '画师').map((t) => t.name).toList();
    final chars = tags.where((t) => t.group == '角色').map((t) => t.name).toList();
    final works = tags.where((t) => t.group == '作品').map((t) => t.name).toList();
    final cleanTitle = [
      ...chars.take(2),
      ...works.take(1),
    ].join(' · ');

    final pages = <SiteGalleryPageEntry>[
      if (original.isNotEmpty)
        SiteGalleryPageEntry(
          index: 1,
          pageUrl: original,
          directImageUrl: original,
          headers: headers,
        ),
    ];

    final descLines = <String>[
      '作品 ID：#${item.mediaId}',
      if (artists.isNotEmpty) '画师：${artists.join(', ')}',
      if (works.isNotEmpty) '作品：${works.join(', ')}',
      if (chars.isNotEmpty) '角色：${chars.take(6).join(', ')}',
      ...stats,
    ];

    return SiteGalleryDetail(
      item: item.copyWith(
        title: cleanTitle.isNotEmpty ? cleanTitle : item.title,
        authorName: artists.isNotEmpty ? artists.join(', ') : item.authorName,
        badgeText: embeddedVideos.isNotEmpty ? '视频' : '原图',
        extra: {
          ...item.extra,
          if (sampleImg.isNotEmpty) 'sampleUrl': sampleImg,
          'originalUrl': original,
        },
      ),
      pageCount: pages.length,
      pages: pages,
      tags: tags.take(48).toList(),
      description: descLines.join('\n'),
      postedOn: postedOn,
      imageHeaders: headers,
      embeddedVideos: embeddedVideos,
    );
  }

  static String _composeTagQuery({
    required String baseTags,
    Map<String, String> filters = const {},
  }) {
    final words = baseTags
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    final rating = (filters['rating'] ?? '').trim();
    final sort = (filters['sort'] ?? '').trim();
    final minScore = (filters['min_score'] ?? '').trim();

    if (rating.isNotEmpty) {
      words.removeWhere((w) => w.toLowerCase().startsWith('rating:'));
      words.add('rating:$rating');
    }
    if (sort.isNotEmpty) {
      words.removeWhere((w) => w.toLowerCase().startsWith('sort:'));
      words.add(sort == 'score' ? 'sort:score:desc' : 'sort:id:desc');
    }
    if (minScore.isNotEmpty) {
      words.removeWhere((w) => w.toLowerCase().startsWith('score:'));
      words.add('score:>=$minScore');
    }
    return words.join(' ');
  }

  Future<SiteFeedPage> _listing(String tags, int page) async {
    final pid = (page - 1) * _pageSize;
    final url =
        '$baseUrl/index.php?page=post&s=list&tags=${Uri.encodeQueryComponent(tags)}&pid=$pid';
    final html = await http.getText(url, siteId: siteId);
    final doc = html_parser.parse(html);
    final items = <SiteMediaItem>[];
    final seen = <String>{};
    final headers = http.mediaHeadersFor(siteId);
    for (final a in doc.querySelectorAll('a[href*="page=post"][href*="s=view"][href*="id="]')) {
      final abs = SiteParseUtils.absUrl(baseUrl, a.attributes['href']);
      final id = Uri.tryParse(abs)?.queryParameters['id'] ?? '';
      final img = a.querySelector('img');
      if (id.isEmpty || img == null || !seen.add(id)) continue;
      final cover = SiteParseUtils.firstImgSrc(img, baseUrl);
      if (cover.isEmpty) continue;
      final parsedAlt = parseThumbAlt(img.attributes['alt'] ?? '', id);
      final derived = deriveMediaUrlsFromThumb(cover);
      items.add(
        SiteMediaItem(
          siteId: siteId,
          mediaId: id,
          url: '$baseUrl/index.php?page=post&s=view&id=$id',
          title: parsedAlt.title,
          coverUrl: cover,
          badgeText: parsedAlt.ratingText,
          viewsText: parsedAlt.scoreText,
          coverHeaders: headers,
          extra: {
            if (parsedAlt.tags.isNotEmpty) 'tags': parsedAlt.tags,
            if (derived != null) ...{
              'sampleUrl': derived.sampleUrl,
              'fallbackUrls': [derived.origJpgUrl, derived.origPngUrl],
              'derivedMedia': true,
            },
          },
        ),
      );
    }
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: items.length >= _pageSize,
    );
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final baseTags = switch (tabKey) {
      'general' => 'rating:general',
      'explicit' => 'rating:explicit',
      _ => 'sort:id:desc',
    };
    return _listing(
      _composeTagQuery(baseTags: baseTags, filters: filters),
      page,
    );
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) {
    final baseTags = tabKey == 'explicit_score'
        ? 'rating:explicit sort:score:desc'
        : 'sort:score:desc';
    return _listing(
      _composeTagQuery(baseTags: baseTags, filters: filters),
      page,
    );
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) => _listing(
    _composeTagQuery(baseTags: query.trim(), filters: filters),
    page,
  );

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final url = '$baseUrl/index.php?page=post&s=view&id=${item.mediaId}';
    final html = await http.getText(url, siteId: siteId);
    final headers = http.mediaHeadersFor(siteId, referer: url);
    return parseDetailHtml(
      html,
      baseUrl: baseUrl,
      item: item,
      headers: headers,
    );
  }
}

// =============================================================================
// 5. 哔咔漫画 PicACG (https://picaapi.picacomic.com/) — HMAC-SHA256 App API
// =============================================================================
class PicaAdapter extends MultiSiteAdapter {
  PicaAdapter({required super.http}) : super(siteId: AppSiteId.pica);

  static const String apiBase = 'https://picaapi.picacomic.com/';
  static const String apiKey = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
  static const String apiSecret =
      r'~d}$Q7$eIni=V)9\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';
  static const String _tokenPrefKey = 'pica_token';
  static const String _userPrefKey = 'pica_user_name';
  static const Uuid _uuid = Uuid();

  static String signRequest({
    required String path,
    required String method,
    required String time,
    required String nonce,
  }) {
    final raw = '$path$time$nonce$method$apiKey'.toLowerCase();
    final hmac = crypto.Hmac(crypto.sha256, utf8.encode(apiSecret));
    return hmac.convert(utf8.encode(raw)).toString();
  }

  String? get savedToken => http.readPref<String>(_tokenPrefKey);
  String get savedUserName => http.readPref<String>(_userPrefKey) ?? '';
  bool get isLoggedIn => (savedToken ?? '').isNotEmpty;

  Map<String, String> _buildPicaHeaders({
    required String method,
    required String path,
    String? token,
  }) {
    final time = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final nonce = _uuid.v4().replaceAll('-', '');
    final sig = signRequest(
      path: path,
      method: method,
      time: time,
      nonce: nonce,
    );
    return {
      'api-key': apiKey,
      'accept': 'application/vnd.picacomic.com.v1+json',
      'app-channel': '1',
      'time': time,
      'nonce': nonce,
      'signature': sig,
      'app-version': '2.2.1.3.3.4',
      'app-uuid': 'defaultUuid',
      'image-quality': 'original',
      'app-platform': 'android',
      'app-build-version': '45',
      'User-Agent': 'okhttp/3.8.1',
      'Content-Type': 'application/json; charset=UTF-8',
      if (token != null && token.isNotEmpty) 'authorization': token,
    };
  }

  Future<String> signIn(String email, String password) async {
    const path = 'auth/sign-in';
    final resp = await http.postJson(
      '$apiBase$path',
      siteId: siteId,
      body: {'email': email.trim(), 'password': password},
      extraHeaders: _buildPicaHeaders(method: 'POST', path: path),
      followRedirects: false,
    );
    Map<String, dynamic> json = const {};
    try {
      final d = resp.decodeJson();
      if (d is Map) json = Map<String, dynamic>.from(d);
    } catch (_) {}
    final token =
        (json['data'] is Map ? json['data']['token'] : null)?.toString() ?? '';
    if (resp.statusCode != 200 || token.isEmpty) {
      final msg =
          json['message']?.toString() ??
          json['error']?.toString() ??
          'HTTP ${resp.statusCode}';
      throw SiteAccessException(
        siteId: siteId,
        message: '哔咔登录失败：$msg',
        requiresAuth: true,
      );
    }
    await http.writePref(_tokenPrefKey, token);
    String displayName = email.trim();
    try {
      final prof = await _request('users/profile');
      final n = prof['user'] is Map ? prof['user']['name']?.toString() : null;
      if (n != null && n.isNotEmpty) displayName = n;
    } catch (_) {}
    await http.writePref(_userPrefKey, displayName);
    return displayName;
  }

  Future<void> logout() async {
    await http.removePref(_tokenPrefKey);
    await http.removePref(_userPrefKey);
  }

  Future<Map<String, dynamic>> _request(String path, {Object? body}) async {
    final token = savedToken;
    if (token == null || token.isEmpty) {
      throw SiteAccessException(
        siteId: siteId,
        message: '哔咔漫画需要登录账号后浏览，请点击「去登录」输入账号密码',
        requiresAuth: true,
      );
    }
    final method = body == null ? 'GET' : 'POST';
    final headers = _buildPicaHeaders(method: method, path: path, token: token);
    final resp = body == null
        ? await http.requestRaw(
            '$apiBase$path',
            siteId: siteId,
            extraHeaders: headers,
            followRedirects: false,
            isJson: true,
          )
        : await http.postJson(
            '$apiBase$path',
            siteId: siteId,
            body: body,
            extraHeaders: headers,
            followRedirects: false,
          );
    if (resp.statusCode == 401) {
      await logout();
      throw SiteAccessException(
        siteId: siteId,
        message: '哔咔登录令牌已过期，请点击「去登录」重新登录',
        requiresAuth: true,
      );
    }
    if (!resp.isOk) {
      throw SiteAccessException(
        siteId: siteId,
        message: '哔咔接口请求失败 (HTTP ${resp.statusCode})',
      );
    }
    final decoded = resp.decodeJson();
    if (decoded is Map && decoded['data'] is Map) {
      return Map<String, dynamic>.from(decoded['data'] as Map);
    }
    return const {};
  }

  static String _imageUrl(dynamic media) {
    if (media is! Map) return '';
    final path = media['path']?.toString() ?? '';
    if (path.isEmpty) return '';
    if (path.startsWith('http')) return path;
    final server = (media['fileServer']?.toString() ??
            'https://storage1.picacomic.com')
        .replaceFirst(RegExp(r'/$'), '');
    return '$server/static/$path';
  }

  SiteMediaItem _toItem(Map<String, dynamic> c) {
    final id = c['_id']?.toString() ?? '';
    final pages = (c['pagesCount'] as num?)?.toInt() ?? 0;
    final likes = (c['totalLikes'] ?? c['likesCount']) as num?;
    final cats = c['categories'] is List ? c['categories'] as List : const [];
    return SiteMediaItem(
      siteId: siteId,
      mediaId: id,
      url: 'https://manhuabika.com/pcomicview/?cid=$id',
      title: SiteParseUtils.cleanText(c['title']?.toString()),
      coverUrl: _imageUrl(c['thumb']),
      badgeText: pages > 0 ? '${pages}P' : (c['finished'] == true ? '完结' : null),
      viewsText: likes != null && likes > 0 ? '♥ ${likes.toInt()}' : null,
      authorName: SiteParseUtils.cleanText(c['author']?.toString()),
      categoryLabel: cats.isNotEmpty ? cats.first.toString() : null,
    );
  }

  SiteFeedPage _pageOfComics(dynamic comicsObj, int page) {
    final map = comicsObj is Map ? comicsObj : const {};
    final docs = map['docs'] is List ? map['docs'] as List : const [];
    final items = docs
        .whereType<Map>()
        .map((e) => _toItem(Map<String, dynamic>.from(e)))
        .where((e) => e.mediaId.isNotEmpty)
        .toList();
    final totalPages = (map['pages'] as num?)?.toInt();
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: totalPages != null ? page < totalPages : items.length >= 20,
      totalPages: totalPages,
    );
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final catFilter = (filters['cat'] ?? '').trim();
    final sort = (filters['sort'] ?? '').trim();
    final effSort = sort.isNotEmpty ? sort : 'dd';
    if (tabKey == 'random' && catFilter.isEmpty && sort.isEmpty) {
      final data = await _request('comics/random');
      final rows = data['comics'] is List ? data['comics'] as List : const [];
      final items = rows
          .whereType<Map>()
          .map((e) => _toItem(Map<String, dynamic>.from(e)))
          .toList();
      return SiteFeedPage(items: items, page: page, hasNext: true);
    }
    final cat = catFilter.isNotEmpty
        ? catFilter
        : (tabKey.startsWith('cat_') ? tabKey.substring(4) : '全彩');
    final data = await _request(
      'comics?page=$page&c=${Uri.encodeComponent(cat)}&s=$effSort',
    );
    return _pageOfComics(data['comics'], page);
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    if (page > 1) return SiteFeedPage(items: const [], page: page, hasNext: false);
    final tt = const {'H24', 'D7', 'D30'}.contains(tabKey) ? tabKey : 'H24';
    final data = await _request('comics/leaderboard?tt=$tt&ct=VC');
    final rows = data['comics'] is List ? data['comics'] as List : const [];
    final items = rows
        .whereType<Map>()
        .map((e) => _toItem(Map<String, dynamic>.from(e)))
        .toList();
    return SiteFeedPage(items: items, page: 1, hasNext: false);
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    final sort = (filters['sort'] ?? '').trim();
    final cat = (filters['cat'] ?? '').trim();
    final body = <String, dynamic>{
      'keyword': query.trim(),
      'sort': sort.isNotEmpty ? sort : 'dd',
      if (cat.isNotEmpty) 'categories': [cat],
    };
    final data = await _request('comics/advanced-search?page=$page', body: body);
    return _pageOfComics(data['comics'], page);
  }

  Future<List<SiteGalleryEpisode>> _fetchEpisodes(String id) async {
    final all = <({int order, String title})>[];
    int page = 1;
    int totalPages = 1;
    do {
      final data = await _request('comics/$id/eps?page=$page');
      final eps = data['eps'] is Map ? data['eps'] as Map : const {};
      totalPages = (eps['pages'] as num?)?.toInt() ?? 1;
      final docs = eps['docs'] is List ? eps['docs'] as List : const [];
      for (final d in docs) {
        if (d is! Map) continue;
        final order = (d['order'] as num?)?.toInt() ?? 0;
        if (order <= 0) continue;
        final title = SiteParseUtils.cleanText(d['title']?.toString());
        all.add((order: order, title: title.isNotEmpty ? title : '第 $order 话'));
      }
      page++;
    } while (page <= totalPages && page <= 20);
    all.sort((a, b) => a.order.compareTo(b.order));
    return all
        .map(
          (e) => SiteGalleryEpisode(
            id: e.order.toString(),
            title: e.title,
            url: '${apiBase}comics/$id/order/${e.order}/pages?page=1',
          ),
        )
        .toList();
  }

  Future<List<SiteGalleryPageEntry>> _fetchChapterPages(
    String id,
    String order,
  ) async {
    final pages = <SiteGalleryPageEntry>[];
    int page = 1;
    int totalPages = 1;
    do {
      final data = await _request('comics/$id/order/$order/pages?page=$page');
      final pObj = data['pages'] is Map ? data['pages'] as Map : const {};
      totalPages = (pObj['pages'] as num?)?.toInt() ?? 1;
      final docs = pObj['docs'] is List ? pObj['docs'] as List : const [];
      for (final d in docs) {
        if (d is! Map) continue;
        final imgUrl = _imageUrl(d['media']);
        if (imgUrl.isEmpty) continue;
        pages.add(
          SiteGalleryPageEntry(
            index: pages.length + 1,
            pageUrl: imgUrl,
            directImageUrl: imgUrl,
          ),
        );
      }
      page++;
    } while (page <= totalPages && page <= 50);
    return pages;
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    final info = await _request('comics/${item.mediaId}');
    final c = info['comic'] is Map
        ? Map<String, dynamic>.from(info['comic'] as Map)
        : const <String, dynamic>{};
    final episodes = await _fetchEpisodes(item.mediaId);
    final activeOrder = episodeId ??
        (episodes.isNotEmpty ? episodes.first.id : '1');
    final pages = await _fetchChapterPages(item.mediaId, activeOrder);

    final tags = <SiteTagLink>[];
    if (c['categories'] is List) {
      for (final cat in c['categories'] as List) {
        final s = cat.toString().trim();
        if (s.isNotEmpty) tags.add(SiteTagLink(name: s, query: s, group: '分区'));
      }
    }
    if (c['tags'] is List) {
      for (final t in c['tags'] as List) {
        final s = t.toString().trim();
        if (s.isNotEmpty) tags.add(SiteTagLink(name: s, query: s, group: '标签'));
      }
    }

    final updated = (c['updated_at'] ?? c['created_at'])?.toString() ?? '';
    return SiteGalleryDetail(
      item: item.copyWith(
        title: SiteParseUtils.cleanText(c['title']?.toString() ?? item.title),
        coverUrl: _imageUrl(c['thumb']).isNotEmpty
            ? _imageUrl(c['thumb'])
            : item.coverUrl,
        badgeText: '${pages.length}P',
        authorName: SiteParseUtils.cleanText(c['author']?.toString()),
      ),
      pageCount: pages.length,
      pages: pages,
      episodes: episodes,
      tags: tags,
      description: SiteParseUtils.cleanText(c['description']?.toString()),
      postedOn: updated.length >= 10 ? updated.substring(0, 10) : updated,
    );
  }
}
