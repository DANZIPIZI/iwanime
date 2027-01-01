import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:i_iwara/app/hanime/models/hanime_models.dart';

/// Hanime1 HTML / JSON 解析器（完整对齐开源 Han1meViewer 选择器与实测 DOM 结构）
class HanimeHtmlParser {
  static final RegExp _videoCodeRegex = RegExp(
    r'(?:(?:https?:)?//[^\s"' "'" r'<>/]+|(?:hanime(?:1|one)|javchu)\.(?:com|me))?(?:/[^/?#\s"' "'" r'<>]+)*/watch\?(?:[^#\s"' "'" r'<>]*&)?v=(\d+)',
    caseSensitive: false,
  );
  static final RegExp _simpleWatchRegex = RegExp(r'watch\?v=(\d+)');
  static final RegExp _userIdRegex = RegExp(r'/user/(\d+)');
  static final RegExp _maxPageSkipRegex = RegExp(
    r'validateNumberInput\(this,\s*\d+,\s*(\d+)\)',
  );
  static final RegExp _pageQueryRegex = RegExp(r'[?&]page=(\d+)');
  static final RegExp _viewAndUploadRegex = RegExp(
    r'(觀看次數|观看次数)[：:]\s*(.+?次)\s*(\d{4}-\d{2}-\d{2})',
  );
  static final RegExp _constSourceRegex = RegExp(
    r'''(?:const|let|var)\s+[a-zA-Z0-9_$]*(?:source|src|video|stream|hls|mp4|url)[a-zA-Z0-9_$]*\s*=\s*(['"])([^'"]+)\1''',
    caseSensitive: false,
  );
  static final RegExp _jsonMediaFieldRegex = RegExp(
    r'''["']?(?:src|file|url|contentUrl|videoUrl|streamUrl|mp4|hls)["']?\s*:\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final RegExp _atobLiteralRegex = RegExp(
    r'''atob\(\s*(['"])([A-Za-z0-9+/=]{16,})\1\s*\)''',
  );
  static final RegExp _rawMediaUrlRegex = RegExp(
    r'''((?:https?:)?//[^\s"'<>\\`]+?(?:\.(?:mp4|m3u8|webm)(?:[?#][^\s"'<>\\`]*)?|(?:vdownload\.hembed\.com|\.rsc\.cdn77\.org|\.cdn2020\.com)/[^\s"'<>\\`]+))''',
    caseSensitive: false,
  );
  static final RegExp _urlResolutionRegex = RegExp(
    r'(?:^|[^0-9])(4320|2160|1440|1080|720|480|360|240)[pP]?(?:[^0-9]|$)',
  );
  static final RegExp _nonPlayableExtRegex = RegExp(
    r'\.(?:vtt|srt|ass|ssa|jpg|jpeg|png|gif|webp|avif|svg|ico|css|js|woff|woff2|ttf|otf|json|xml|txt)(?:$|[?#])',
    caseSensitive: false,
  );
  static final RegExp _avCdnHostRegex = RegExp(
    r'^(\s*(?:https?:)?//)t\d+\.cdn2020\.com(?=[/:]|$)',
    caseSensitive: false,
  );
  static final RegExp _digitsRegex = RegExp(r'\d+');

  static const List<String> _sourceUrlAttrPriority = <String>[
    'data-src',
    'src',
    'data-url',
    'data-video-src',
    'data-file',
    'data-mp4',
    'data-hls',
    'data-stream',
    'data-source',
    'data-href',
  ];

  static String? extractVideoCode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final match = _videoCodeRegex.firstMatch(raw) ?? _simpleWatchRegex.firstMatch(raw);
    return match?.group(1);
  }

  static String resolveUrl(String? raw, String baseUrl) {
    if (raw == null) return '';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) {
      return 'https:$trimmed';
    }
    try {
      return Uri.parse(baseUrl).resolve(trimmed).toString();
    } catch (_) {
      return trimmed;
    }
  }

  static String fixAvCdnHost(String url) {
    return url.replaceFirstMapped(
      _avCdnHostRegex,
      (m) => '${m.group(1)}t33.cdn2020.com',
    );
  }

  static String _ownText(dom.Element? el) {
    if (el == null) return '';
    final buf = StringBuffer();
    for (final node in el.nodes) {
      if (node.nodeType == dom.Node.TEXT_NODE) {
        buf.write(node.text ?? '');
      }
    }
    return buf.toString().trim();
  }

  static String? extractCsrfToken(String html) {
    final doc = html_parser.parse(html);
    return _extractCsrfFromDoc(doc);
  }

  static String? _extractCsrfFromDoc(dom.Document doc) {
    final inputToken = doc.querySelector('input[name=_token]')?.attributes['value'];
    if (inputToken != null && inputToken.isNotEmpty) return inputToken;
    final metaToken = doc.querySelector('meta[name=csrf-token]')?.attributes['content'];
    if (metaToken != null && metaToken.isNotEmpty) return metaToken;
    return null;
  }

  static HanimeHomeData parseHomePage(
    String html,
    String baseUrl, {
    bool isAvSite = false,
  }) {
    final doc = html_parser.parse(html);
    final csrfToken = _extractCsrfFromDoc(doc);

    // 解析登录用户态
    final userWrapper = doc.querySelector('div#user-modal-dp-wrapper');
    final avatarUrl = resolveUrl(
      userWrapper?.querySelector('img')?.attributes['src'],
      baseUrl,
    );
    final username = doc.getElementById('user-modal-name')?.text.trim();
    final userTriggerHref =
        doc.querySelector('#user-modal-trigger')?.attributes['href'] ?? '';
    final userIdMatch = _userIdRegex.firstMatch(userTriggerHref);
    final userId = userIdMatch?.group(1);
    final isLoggedIn =
        username != null &&
        username.isNotEmpty &&
        !userTriggerHref.contains('/login');

    final userInfo = HanimeUserInfo(
      userId: userId,
      username: username,
      avatarUrl: avatarUrl.isEmpty ? null : avatarUrl,
      isLoggedIn: isLoggedIn,
    );

    // 解析顶部 Banner
    HanimeBanner? banner;
    final bannerWrapper = doc.getElementById('home-banner-wrapper');
    if (bannerWrapper != null) {
      final prev = bannerWrapper.previousElementSibling;
      final imgs = prev?.querySelectorAll('img') ?? const <dom.Element>[];
      final picRaw = imgs.length > 1
          ? imgs[1].attributes['src']
          : (imgs.isNotEmpty ? imgs[0].attributes['src'] : null);
      final title = imgs.isNotEmpty
          ? (imgs[0].attributes['alt'] ?? '').trim()
          : '';
      final desc = _ownText(bannerWrapper.querySelector('h4'));
      String? bannerCode;
      for (final script in doc.querySelectorAll('script')) {
        if (script.text.contains('watch?v=')) {
          bannerCode = extractVideoCode(script.text);
          if (bannerCode != null) break;
        }
      }
      if (bannerCode == null) {
        for (final node in bannerWrapper.nodes) {
          if (node.nodeType == dom.Node.COMMENT_NODE) {
            bannerCode = extractVideoCode(node.text);
            if (bannerCode != null) break;
          }
        }
      }
      bannerCode ??= extractVideoCode(
        bannerWrapper.querySelector('a[href*="watch?v="]')?.attributes['href'],
      );
      if (bannerCode != null && bannerCode.isNotEmpty) {
        banner = HanimeBanner(
          title: title.isNotEmpty ? title : '精选推荐',
          description: desc,
          picUrl: resolveUrl(picRaw, baseUrl),
          videoCode: bannerCode,
        );
      }
    }

    // 解析首页各栏目：
    // 优先按网站真实 DOM 结构成对提取 `<a class="horizontal-row-title">` + 相邻 `<div>`，
    // 彻底避免固定下标被 <a> 或广告块错位导致「最新上市」等栏目丢失！
    final rowsWrapper = doc.getElementById('home-rows-wrapper');
    final sections = <HanimeHomeSection>[];
    final usedRowDivs = <dom.Element>{};

    if (rowsWrapper != null) {
      final children = rowsWrapper.children;
      for (int i = 0; i < children.length; i++) {
        final el = children[i];
        if (el.localName == 'a' && el.classes.contains('horizontal-row-title')) {
          final h3 = el.querySelector('h3');
          final rawTitle = _ownText(h3).isNotEmpty
              ? _ownText(h3)
              : el.text.replaceAll(RegExp(r'查看更多|更多|arrow_forward_ios'), '').trim();
          final href = el.attributes['href'] ?? '';
          final filterUri = Uri.tryParse(resolveUrl(href, baseUrl));
          final genre = filterUri?.queryParameters['genre'];
          final sort = filterUri?.queryParameters['sort'];
          final tag = filterUri?.queryParameters['tags[]'] ??
              filterUri?.queryParameters['tags'];

          // 找紧跟在这个标题后面的第一个内容 div
          dom.Element? contentDiv;
          for (int j = i + 1; j < children.length; j++) {
            final next = children[j];
            if (next.localName == 'a' &&
                next.classes.contains('horizontal-row-title')) {
              break;
            }
            if (next.localName == 'div') {
              contentDiv = next;
              break;
            }
          }
          if (contentDiv == null) continue;

          var cards = _parseNormalCards(contentDiv, baseUrl);
          var simplified = false;
          if (cards.isEmpty) {
            cards = _parseSimplifiedCards(contentDiv, baseUrl);
            simplified = true;
          }
          if (cards.isEmpty) continue;
          usedRowDivs.add(contentDiv);
          sections.add(
            HanimeHomeSection(
              id: 'row_${sections.length}',
              title: rawTitle.isNotEmpty ? rawTitle : '推荐栏目 ${sections.length + 1}',
              videos: cards,
              filterGenre: (genre?.isEmpty ?? true) ? null : genre,
              filterSort: (sort?.isEmpty ?? true) ? null : sort,
              filterTag: (tag?.isEmpty ?? true) ? null : tag,
              isSimplified: simplified,
            ),
          );
        }
      }

      // 第二遍：检查是否存在没有 horizontal-row-title 链接的附加栏目（如新番预告简略卡片等）
      final directDivs =
          children.where((c) => c.localName == 'div').toList(growable: false);
      if (sections.isEmpty) {
        // 若站点结构回退为纯 div 列表，严格按 `> div`（不含 <a>）的索引映射解析
        final specs = isAvSite ? _avHomeSpecs : _normalHomeSpecs;
        for (final spec in specs) {
          if (spec.index >= directDivs.length) continue;
          final sectionEl = directDivs[spec.index];
          var cards = _parseNormalCards(sectionEl, baseUrl);
          var simplified = false;
          if (cards.isEmpty) {
            cards = _parseSimplifiedCards(sectionEl, baseUrl);
            simplified = true;
          }
          if (cards.isNotEmpty) {
            usedRowDivs.add(sectionEl);
            sections.add(
              HanimeHomeSection(
                id: spec.id,
                title: spec.title,
                videos: cards,
                filterGenre: spec.genre,
                filterSort: spec.sort,
                filterTag: spec.tag,
                isSimplified: simplified,
              ),
            );
          }
        }
      } else {
        for (int i = 0; i < directDivs.length; i++) {
          final div = directDivs[i];
          if (usedRowDivs.contains(div)) continue;
          var cards = _parseNormalCards(div, baseUrl);
          var simplified = false;
          if (cards.isEmpty) {
            cards = _parseSimplifiedCards(div, baseUrl);
            simplified = true;
          }
          if (cards.isEmpty) continue;
          final heading = _ownText(div.querySelector('h3, h4'))
              .replaceAll(RegExp(r'查看更多|更多|arrow_forward_ios'), '')
              .trim();
          sections.add(
            HanimeHomeSection(
              id: 'extra_$i',
              title: heading.isNotEmpty
                  ? heading
                  : (simplified ? '新番预告' : '更多推荐'),
              videos: cards,
              filterGenre: simplified ? '新番預告' : null,
              isSimplified: simplified,
            ),
          );
        }
      }
    }

    return HanimeHomeData(
      banner: banner,
      sections: sections,
      userInfo: userInfo,
      csrfToken: csrfToken,
    );
  }

  static HanimePagedVideos parseSearchResult(String html, String baseUrl) {
    final doc = html_parser.parse(html);
    final csrfToken = _extractCsrfFromDoc(doc);
    final maxPage = _parseMaxPage(doc);

    final normalContainer = doc.querySelector('.content-padding-new');
    if (normalContainer != null) {
      final cards = _parseNormalCards(normalContainer, baseUrl);
      if (cards.isNotEmpty) {
        return HanimePagedVideos(
          videos: cards,
          maxPage: maxPage,
          csrfToken: csrfToken,
        );
      }
    }

    final simplifiedContainer = doc.querySelector('.home-rows-videos-wrapper');
    if (simplifiedContainer != null) {
      final cards = _parseSimplifiedCards(simplifiedContainer, baseUrl);
      if (cards.isNotEmpty) {
        return HanimePagedVideos(
          videos: cards,
          maxPage: maxPage,
          csrfToken: csrfToken,
        );
      }
    }

    final fallback = _parseNormalCards(doc.body, baseUrl);
    return HanimePagedVideos(
      videos: fallback,
      maxPage: maxPage,
      csrfToken: csrfToken,
    );
  }

  /// 判定候选项是否为有效的可播放视频流 URL（剔除占位符、字幕、图片与无效协议）
  static bool isPlayableMediaUrl(String? raw) {
    if (raw == null) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('blob:') ||
        lower.startsWith('data:') ||
        lower.startsWith('javascript:') ||
        lower.startsWith('about:') ||
        lower.startsWith('#')) {
      return false;
    }
    if (lower.contains('placeholder')) return false;
    if (_nonPlayableExtRegex.hasMatch(lower)) return false;
    if (lower.contains('.mp4') ||
        lower.contains('.m3u8') ||
        lower.contains('.webm') ||
        lower.contains('.mkv') ||
        lower.contains('vdownload.hembed.com') ||
        lower.contains('.rsc.cdn77.org') ||
        lower.contains('.cdn2020.com')) {
      return true;
    }
    return false;
  }

  /// 从分辨率字符串或 URL 中解析规范高度（如 2160 / 4K -> 2160，1080p -> 1080）
  static int? parseResolutionHeight(String? raw, {String? fallbackUrl}) {
    if (raw != null && raw.trim().isNotEmpty) {
      final upper = raw.trim().toUpperCase();
      if (upper == '4K' || upper.contains('4K') || upper.contains('UHD')) {
        return 2160;
      }
      if (upper == '8K' || upper.contains('8K')) {
        return 4320;
      }
      final cleaned = upper.replaceAll(RegExp(r'P$'), '').trim();
      final m = RegExp(r'^(\d{3,4})').firstMatch(cleaned);
      final h = int.tryParse(m?.group(1) ?? '');
      if (h != null && h >= 144 && h <= 8640) return h;
    }
    if (fallbackUrl != null && fallbackUrl.isNotEmpty) {
      final lower = fallbackUrl.toLowerCase();
      if (RegExp(r'(?:^|[^a-z0-9])4k(?:[^a-z0-9]|$)').hasMatch(lower)) {
        return 2160;
      }
      final m = _urlResolutionRegex.firstMatch(lower);
      final h = int.tryParse(m?.group(1) ?? '');
      if (h != null && h >= 144 && h <= 8640) return h;
    }
    return null;
  }

  /// 将高度统一格式化为展示标签（4320 -> 8K，2160 -> 4K，其余 -> `${h}P`）
  static String formatResolutionLabel(String? raw, {String? fallbackUrl}) {
    final h = parseResolutionHeight(raw, fallbackUrl: fallbackUrl);
    if (h != null) {
      if (h >= 4320) return '8K';
      if (h >= 2160) return '4K';
      return '${h}P';
    }
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isNotEmpty && trimmed.toLowerCase() != 'auto') {
      return trimmed;
    }
    return '默认';
  }

  static String _inferMimeType(String url, String? declaredType) {
    final declared = declaredType?.trim() ?? '';
    if (declared.isNotEmpty) return declared;
    final lower = url.toLowerCase();
    if (lower.contains('.m3u8')) return 'application/x-mpegURL';
    if (lower.contains('.webm')) return 'video/webm';
    return 'video/mp4';
  }

  static String _unescapeScriptText(String raw) {
    return raw
        .replaceAll(r'\/', '/')
        .replaceAll(r'\u002F', '/')
        .replaceAll(r'\u002f', '/')
        .replaceAll(r'\u0026', '&')
        .replaceAll('&amp;', '&');
  }

  /// 从 `<source>` 或 `<video>` 元素提取真实媒体 URL：
  /// 优先读取 2026-12 改版后的 `data-src`，再依次回退 `src`、常见 `data-*` 及任意含媒体链接的 `data-*` 属性。
  static String? _extractElementVideoUrl(dom.Element el, String baseUrl) {
    for (final attr in _sourceUrlAttrPriority) {
      final raw = el.attributes[attr]?.trim();
      if (raw == null || raw.isEmpty) continue;
      final resolved = resolveUrl(raw, baseUrl);
      if (resolved.isEmpty) continue;
      final lower = resolved.toLowerCase();
      if (lower.startsWith('blob:') ||
          lower.startsWith('data:') ||
          lower.startsWith('javascript:') ||
          lower.startsWith('about:') ||
          lower.contains('placeholder') ||
          _nonPlayableExtRegex.hasMatch(lower)) {
        continue;
      }
      return fixAvCdnHost(resolved);
    }
    // 兜底通配扫描：未来网站哪怕把 data-src 改名为任意 data-xxx 也能自动识别
    for (final entry in el.attributes.entries) {
      final key = entry.key.toString().toLowerCase();
      if (!key.startsWith('data-')) continue;
      final raw = entry.value.trim();
      if (raw.isEmpty) continue;
      final resolved = resolveUrl(raw, baseUrl);
      if (isPlayableMediaUrl(resolved)) {
        return fixAvCdnHost(resolved);
      }
    }
    return null;
  }

  static List<HanimeVideoSource> sortAndDedupeSources(
    Iterable<HanimeVideoSource> rawSources,
  ) {
    final byResolution = <String, HanimeVideoSource>{};
    final seenUrls = <String>{};
    for (final src in rawSources) {
      final url = src.url.trim();
      if (url.isEmpty || !seenUrls.add(url)) continue;
      final label = formatResolutionLabel(src.resolution, fallbackUrl: url);
      byResolution.putIfAbsent(
        label,
        () => HanimeVideoSource(
          resolution: label,
          url: url,
          mimeType: _inferMimeType(url, src.mimeType),
        ),
      );
    }
    final list = byResolution.values.toList();
    list.sort((a, b) {
      final ha = parseResolutionHeight(a.resolution, fallbackUrl: a.url) ?? -1;
      final hb = parseResolutionHeight(b.resolution, fallbackUrl: b.url) ?? -1;
      if (ha != hb) return hb.compareTo(ha);
      return a.resolution.compareTo(b.resolution);
    });
    return list;
  }

  /// 将运行时（如无头 Chromium DOM / 网络嗅探）捕获的视频源合并进详情对象
  static HanimeVideoDetail mergeRuntimeSources(
    HanimeVideoDetail detail,
    Iterable<HanimeVideoSource> runtimeSources,
    String baseUrl,
  ) {
    final normalized = <HanimeVideoSource>[
      ...detail.sources,
      for (final s in runtimeSources)
        if (s.url.trim().isNotEmpty)
          HanimeVideoSource(
            resolution: formatResolutionLabel(
              s.resolution,
              fallbackUrl: s.url,
            ),
            url: fixAvCdnHost(resolveUrl(s.url, baseUrl)),
            mimeType: _inferMimeType(s.url, s.mimeType),
          ),
    ];
    final merged = sortAndDedupeSources(normalized);
    if (merged.isEmpty) return detail;
    return HanimeVideoDetail(
      videoCode: detail.videoCode,
      title: detail.title,
      chineseTitle: detail.chineseTitle,
      coverUrl: detail.coverUrl,
      introduction: detail.introduction,
      uploadTime: detail.uploadTime,
      views: detail.views,
      likesCount: detail.likesCount,
      unlikesCount: detail.unlikesCount,
      isLiked: detail.isLiked,
      isUnliked: detail.isUnliked,
      isWatchLater: detail.isWatchLater,
      tags: detail.tags,
      sources: merged,
      artist: detail.artist,
      seriesName: detail.seriesName,
      seriesVideos: detail.seriesVideos,
      relatedVideos: detail.relatedVideos,
      myPlaylists: detail.myPlaylists,
      commentsCount: detail.commentsCount,
      csrfToken: detail.csrfToken,
      currentUserId: detail.currentUserId,
      comicUrl: detail.comicUrl,
    );
  }

  static List<HanimeVideoSource> _extractVideoSourcesFromDoc(
    dom.Document doc,
    String baseUrl,
  ) {
    final collected = <HanimeVideoSource>[];
    final seenUrls = <String>{};

    void addSource(String? rawUrl, {String? resHint, String? mimeType}) {
      if (rawUrl == null || rawUrl.trim().isEmpty) return;
      final resolved = fixAvCdnHost(resolveUrl(rawUrl, baseUrl));
      if (resolved.isEmpty || !seenUrls.add(resolved)) return;
      collected.add(
        HanimeVideoSource(
          resolution: formatResolutionLabel(resHint, fallbackUrl: resolved),
          url: resolved,
          mimeType: _inferMimeType(resolved, mimeType),
        ),
      );
    }

    // ==================== 第一重：DOM <video> / <source> 全属性扫描 ====================
    final wrapper = doc.getElementById('player-div-wrapper');
    final videoCandidates = <dom.Element>[
      if (doc.querySelector('video#player') != null)
        doc.querySelector('video#player')!,
      ...?wrapper?.querySelectorAll('video'),
      ...doc.querySelectorAll('video'),
    ];
    final visitedVideos = <dom.Element>{};

    for (final videoEl in videoCandidates) {
      if (!visitedVideos.add(videoEl)) continue;
      for (final sourceEl in videoEl.querySelectorAll('source')) {
        final url = _extractElementVideoUrl(sourceEl, baseUrl);
        if (url == null) continue;
        final resHint =
            sourceEl.attributes['size']?.trim().isNotEmpty == true
                ? sourceEl.attributes['size']
                : (sourceEl.attributes['data-size']?.trim().isNotEmpty == true
                    ? sourceEl.attributes['data-size']
                    : (sourceEl.attributes['label']?.trim().isNotEmpty == true
                        ? sourceEl.attributes['label']
                        : (sourceEl.attributes['data-label']?.trim().isNotEmpty ==
                                true
                            ? sourceEl.attributes['data-label']
                            : sourceEl.attributes['data-res'])));
        addSource(
          url,
          resHint: resHint,
          mimeType: sourceEl.attributes['type'],
        );
      }
      if (collected.isEmpty) {
        final directVideoUrl = _extractElementVideoUrl(videoEl, baseUrl);
        if (directVideoUrl != null) {
          addSource(
            directVideoUrl,
            resHint: videoEl.attributes['size'] ?? videoEl.attributes['data-size'],
            mimeType: videoEl.attributes['type'],
          );
        }
      }
      if (collected.isNotEmpty) break;
    }

    // 兜底独立 <source>（若模板将 source 置于非标准容器）
    if (collected.isEmpty) {
      final looseSources = wrapper?.querySelectorAll('source') ??
          doc.querySelectorAll('source');
      for (final sourceEl in looseSources) {
        final url = _extractElementVideoUrl(sourceEl, baseUrl);
        if (url == null) continue;
        addSource(
          url,
          resHint: sourceEl.attributes['size'] ??
              sourceEl.attributes['data-size'] ??
              sourceEl.attributes['label'],
          mimeType: sourceEl.attributes['type'],
        );
      }
    }

    // ==================== 第二重：脚本 / JSON / Base64 / 隐藏表单与下载链深度提取 ====================
    if (collected.isEmpty) {
      final scriptEls = <dom.Element>[
        ...?wrapper?.querySelectorAll('script'),
        ...doc.querySelectorAll('script'),
      ];
      final visitedScripts = <dom.Element>{};

      for (final script in scriptEls) {
        if (!visitedScripts.add(script)) continue;
        final rawText = script.text;
        if (rawText.trim().isEmpty) continue;
        final text = _unescapeScriptText(rawText);

        // 2a. const / let / var source = '...'
        for (final m in _constSourceRegex.allMatches(text)) {
          final candidate = m.group(2)?.trim();
          if (candidate != null &&
              (isPlayableMediaUrl(candidate) ||
                  candidate.startsWith('http://') ||
                  candidate.startsWith('https://') ||
                  candidate.startsWith('//'))) {
            if (!_nonPlayableExtRegex.hasMatch(candidate.toLowerCase())) {
              addSource(candidate);
            }
          }
        }

        // 2b. JSON / 播放器配置对象（Plyr / HLS / JSON-LD contentUrl 等）
        for (final m in _jsonMediaFieldRegex.allMatches(text)) {
          final candidate = m.group(1)?.trim();
          if (candidate != null && isPlayableMediaUrl(candidate)) {
            addSource(candidate);
          }
        }

        // 2c. Base64 atob('...') 中的媒体地址
        for (final m in _atobLiteralRegex.allMatches(text)) {
          final b64 = m.group(2);
          if (b64 == null) continue;
          try {
            final decoded = utf8.decode(base64.decode(b64), allowMalformed: true);
            if (isPlayableMediaUrl(decoded)) {
              addSource(decoded);
            } else {
              for (final um in _rawMediaUrlRegex.allMatches(decoded)) {
                final u = um.group(1);
                if (u != null && isPlayableMediaUrl(u)) {
                  addSource(u);
                }
              }
            }
          } catch (_) {}
        }

        // 2d. 通用媒体直链扫描（.mp4 / .m3u8 / .webm / hembed / cdn77 / cdn2020）
        if (collected.isEmpty) {
          for (final m in _rawMediaUrlRegex.allMatches(text)) {
            final u = m.group(1);
            if (u != null && isPlayableMediaUrl(u)) {
              addSource(u);
            }
          }
        }

        if (collected.isNotEmpty) break;
      }
    }

    // 2e. 隐藏 input 与直接下载链接兜底
    if (collected.isEmpty) {
      for (final input in doc.querySelectorAll('input[value]')) {
        final val = input.attributes['value']?.trim();
        if (val != null && isPlayableMediaUrl(val)) {
          addSource(val);
        }
      }
      for (final a in doc.querySelectorAll('a[href]')) {
        final href = a.attributes['href']?.trim();
        if (href != null && isPlayableMediaUrl(href)) {
          addSource(href, resHint: a.text.trim());
        }
      }
    }

    return sortAndDedupeSources(collected);
  }

  static HanimeVideoDetail parseVideoDetail(
    String html,
    String videoCode,
    String baseUrl,
  ) {
    final doc = html_parser.parse(html);
    final csrfToken = _extractCsrfFromDoc(doc);
    final currentUserId =
        doc.querySelector('input[name=like-user-id]')?.attributes['value'];

    final title =
        doc.querySelector('#shareBtn-title')?.text.trim() ??
        doc.querySelector('h1, h3.video-title')?.text.trim() ??
        '视频 #$videoCode';

    // 解析视频播放源（支持 2026-12 data-src 改版、旧版 src、4K/8K 及脚本/JSON/下载链多重自愈）
    final videoEl = doc.querySelector('video#player') ?? doc.querySelector('video');
    final coverUrl = resolveUrl(
      videoEl?.attributes['poster'] ?? videoEl?.attributes['data-poster'],
      baseUrl,
    );
    final sources = _extractVideoSourcesFromDoc(doc, baseUrl);

    final likeStatus = doc.querySelector('[name=like-status]')?.attributes['value'] ?? '';
    final unlikeStatus =
        doc.querySelector('[name=unlike-status]')?.attributes['value'] ?? '';
    final likesCount =
        int.tryParse(
          doc.querySelector('input[name=likes-count]')?.attributes['value'] ?? '',
        ) ??
        0;
    final unlikesCount =
        int.tryParse(
          doc.querySelector('input[name=unlikes-count]')?.attributes['value'] ?? '',
        ) ??
        0;

    final detailsWrapper = doc.querySelector('div.video-details-wrapper');
    final captionEl = detailsWrapper?.querySelector('div[class^=video-caption-text]');
    final chineseTitle = _ownText(captionEl?.previousElementSibling);
    final introduction = _ownText(captionEl);

    String? views;
    String? uploadTime;
    final metaText = detailsWrapper?.querySelector('div > div > div')?.text ??
        detailsWrapper?.text ??
        '';
    final viewMatch = _viewAndUploadRegex.firstMatch(metaText);
    if (viewMatch != null) {
      views = viewMatch.group(2)?.trim();
      uploadTime = viewMatch.group(3)?.trim();
    }

    final tags = <String>[];
    for (final tagEl in doc.querySelectorAll('div.single-video-tag')) {
      final a = tagEl.querySelector('a[href]');
      if (a == null) continue;
      var text = a.text.trim();
      final idx = text.indexOf(' (');
      if (idx > 0) text = text.substring(0, idx);
      if (text.startsWith('#')) text = text.substring(1);
      text = text.trim();
      if (text.isNotEmpty && !tags.contains(text)) {
        tags.add(text);
      }
    }

    final myPlaylists = <HanimeVideoPlaylistRef>[];
    for (final el in doc.querySelectorAll('div[class~=playlist-checkbox-wrapper]')) {
      final input = el.querySelector('input');
      final code = input?.attributes['id']?.trim() ?? '';
      final spanTitle = _ownText(el.querySelector('span'));
      if (code.isEmpty || code == 'save') continue;
      myPlaylists.add(
        HanimeVideoPlaylistRef(
          code: code,
          title: spanTitle.isNotEmpty ? spanTitle : code,
          isSelected: input?.attributes.containsKey('checked') ?? false,
        ),
      );
    }
    final isWatchLater =
        doc
            .querySelector('#playlist-save-checkbox input')
            ?.attributes
            .containsKey('checked') ??
        false;

    HanimeArtistInfo? artist;
    final artistName = doc.querySelector('#video-artist-name')?.text.trim();
    if (artistName != null && artistName.isNotEmpty) {
      final artistGenre =
          doc.querySelector('#video-artist-name')?.nextElementSibling?.text.trim();
      final artistAvatar = resolveUrl(
        doc
            .querySelector(
              'div.video-details-wrapper img[style*="border-radius: 50%"]',
            )
            ?.attributes['src'],
        baseUrl,
      );
      final subForm = doc.querySelector('#video-subscribe-form');
      artist = HanimeArtistInfo(
        name: artistName,
        avatarUrl: artistAvatar.isEmpty ? null : artistAvatar,
        genre: artistGenre,
        userId: subForm
            ?.querySelector('input[name=subscribe-user-id]')
            ?.attributes['value'],
        artistId: subForm
            ?.querySelector('input[name=subscribe-artist-id]')
            ?.attributes['value'],
        isSubscribed:
            subForm
                ?.querySelector('input[name=subscribe-status]')
                ?.attributes['value'] ==
            '1',
      );
    }

    String? seriesName;
    final seriesVideos = <HanimeVideoCard>[];
    final playlistWrapper =
        doc.querySelector('div.video-playlist-wrapper') ??
        doc.getElementById('video-playlist-wrapper');
    final playlistScroll = playlistWrapper?.querySelector('#playlist-scroll');
    if (playlistScroll != null && playlistScroll.children.isNotEmpty) {
      final firstChild = playlistScroll.children.first;
      if (firstChild.classes.contains('playlist-hover-wrap')) {
        seriesName =
            doc.querySelector('#playlist-top-block h4 a')?.text.trim() ??
            doc.querySelector('#playlist-top-block h4')?.text.trim();
        for (final child in playlistScroll.children) {
          final code =
              extractVideoCode(child.attributes['data-href']) ??
              extractVideoCode(child.querySelector('a[href]')?.attributes['href']);
          if (code == null) continue;
          final sTitle =
              child.querySelector('h4.video-title a')?.text.trim() ??
              child.querySelector('h4.video-title')?.text.trim() ??
              '';
          final sCover = resolveUrl(
            child.querySelector('.thumb-container img.main-thumb')?.attributes['src'] ??
                child.querySelector('img')?.attributes['src'],
            baseUrl,
          );
          final duration = child.querySelector('.thumb-container .duration')?.text.trim();
          final stats = child.querySelectorAll('.thumb-container .stat-item');
          final reviews = stats.isNotEmpty ? _ownText(stats[0]) : null;
          final sViews = stats.length > 1 ? stats[1].text.trim() : null;
          final sArtist = child.querySelector('.meta-author a')?.text.trim();
          final sTime = child.querySelector('.meta-stats span')?.text.trim();
          seriesVideos.add(
            HanimeVideoCard(
              videoCode: code,
              title: sTitle,
              coverUrl: sCover,
              duration: duration,
              views: sViews,
              reviews: reviews,
              artist: sArtist,
              uploadTime: sTime,
              isPlaying: child.classes.contains('videos-scroll') || code == videoCode,
            ),
          );
        }
      } else {
        seriesName = playlistWrapper?.querySelector('h4')?.text.trim();
        seriesVideos.addAll(_parseNormalCards(playlistScroll, baseUrl));
      }
    }

    final relatedVideos = <HanimeVideoCard>[];
    final relatedTab = doc.getElementById('related-tabcontent');
    if (relatedTab != null) {
      final normalRelated = _parseNormalCards(relatedTab, baseUrl);
      if (normalRelated.isNotEmpty) {
        relatedVideos.addAll(normalRelated);
      } else {
        relatedVideos.addAll(_parseSimplifiedCards(relatedTab, baseUrl));
      }
    }

    final comicHref = doc.querySelector('a.video-comic-btn')?.attributes['href'];
    final commentsCount = int.tryParse(
      (doc.querySelector('#tab-comments-count')?.text.trim() ?? '')
          .replaceAll(',', ''),
    );

    return HanimeVideoDetail(
      videoCode: videoCode,
      title: title,
      chineseTitle: chineseTitle.isEmpty ? null : chineseTitle,
      coverUrl: coverUrl,
      introduction: introduction.isEmpty ? null : introduction,
      uploadTime: uploadTime,
      views: views,
      likesCount: likesCount,
      unlikesCount: unlikesCount,
      isLiked: likeStatus == '1',
      isUnliked: unlikeStatus == '1',
      isWatchLater: isWatchLater,
      tags: tags,
      sources: sources,
      artist: artist,
      seriesName: seriesName,
      seriesVideos: seriesVideos,
      relatedVideos: relatedVideos,
      myPlaylists: myPlaylists,
      commentsCount: commentsCount,
      csrfToken: csrfToken,
      currentUserId: currentUserId,
      comicUrl: comicHref != null && comicHref.isNotEmpty
          ? resolveUrl(comicHref, baseUrl)
          : null,
    );
  }

  static HanimePagedVideos parseMyListPage(String html, String baseUrl) {
    final doc = html_parser.parse(html);
    final csrfToken = _extractCsrfFromDoc(doc);
    final desc = _ownText(doc.querySelector('#playlist-show-description'));
    final row = doc.querySelector('.horizontal-row') ?? doc.body;
    final wrappers =
        row?.querySelectorAll('div[class^=user-tab-item-wrapper]') ??
        const <dom.Element>[];
    final cards = <HanimeVideoCard>[];
    for (final el in wrappers) {
      final card = _parseSingleNormalCard(el, baseUrl);
      if (card != null) cards.add(card);
    }
    if (cards.isEmpty) {
      cards.addAll(_parseNormalCards(row, baseUrl));
    }
    return HanimePagedVideos(
      videos: cards,
      maxPage: _parseMaxPage(doc),
      description: desc.isEmpty ? null : desc,
      csrfToken: csrfToken,
    );
  }

  static HanimePagedPlaylists parsePlaylistsPage(String html, String baseUrl) {
    final doc = html_parser.parse(html);
    final csrfToken = _extractCsrfFromDoc(doc);
    final items = doc.querySelectorAll('.user-tab-item-wrapper');
    final playlists = <HanimePlaylistSummary>[];
    for (final el in items) {
      final href = el.querySelector('a.video-link')?.attributes['href'] ?? '';
      final eqIdx = href.lastIndexOf('=');
      if (eqIdx < 0 || eqIdx + 1 >= href.length) continue;
      final listCode = href.substring(eqIdx + 1).trim();
      final title = _ownText(el.querySelector('div.title'));
      final totalText = el.querySelector('div.stat-item')?.text ?? '';
      final totalMatch = _digitsRegex.firstMatch(totalText);
      final total = int.tryParse(totalMatch?.group(0) ?? '') ?? 0;
      final coverUrl = resolveUrl(
        el.querySelector('img.main-thumb')?.attributes['src'] ??
            el.querySelector('img')?.attributes['src'],
        baseUrl,
      );
      playlists.add(
        HanimePlaylistSummary(
          listCode: listCode,
          title: title.isNotEmpty ? title : '片单 #$listCode',
          total: total,
          coverUrl: coverUrl,
        ),
      );
    }
    return HanimePagedPlaylists(
      playlists: playlists,
      maxPage: _parseMaxPage(doc),
      csrfToken: csrfToken,
    );
  }

  static HanimePagedVideos parsePlaylistDetailPage(String html, String baseUrl) {
    final doc = html_parser.parse(html);
    final csrfToken = _extractCsrfFromDoc(doc);
    final desc = doc.querySelector('p.playlist-description')?.text.trim();
    final container = doc.querySelector('.playlist-video-list') ?? doc.body;
    final wrappers =
        container?.querySelectorAll('div[class^=user-tab-item-wrapper]') ??
        const <dom.Element>[];
    final cards = <HanimeVideoCard>[];
    for (final el in wrappers) {
      final card = _parseSingleNormalCard(el, baseUrl);
      if (card != null) cards.add(card);
    }
    if (cards.isEmpty) {
      cards.addAll(_parseNormalCards(container, baseUrl));
    }
    return HanimePagedVideos(
      videos: cards,
      maxPage: _parseMaxPage(doc),
      description: (desc?.isEmpty ?? true) ? null : desc,
      csrfToken: csrfToken,
    );
  }

  static HanimeSubscriptionsData parseSubscriptionsPage(
    String html,
    String baseUrl,
  ) {
    final doc = html_parser.parse(html);
    final artists = <HanimeSubscriptionArtist>[];
    for (final card in doc.querySelectorAll(
      'div.subscriptions-nav div.subscriptions-artist-card',
    )) {
      final imgs = card.querySelectorAll('img');
      final avatarRaw = imgs.length > 1
          ? imgs[1].attributes['src']
          : (imgs.isNotEmpty ? imgs[0].attributes['src'] : null);
      final name = card.querySelector('div.card-mobile-title')?.text.trim() ?? '';
      if (name.isNotEmpty) {
        artists.add(
          HanimeSubscriptionArtist(
            name: name,
            avatarUrl: resolveUrl(avatarRaw, baseUrl),
          ),
        );
      }
    }

    final videos = <HanimeVideoCard>[];
    final container = doc.querySelector('div.content-padding-new') ?? doc.body;
    final itemEls =
        container?.querySelectorAll('div[class^=video-item-container]') ??
        const <dom.Element>[];
    for (final el in itemEls) {
      final link = el.querySelector('a[class^=video-link]')?.attributes['href'];
      final code = extractVideoCode(link);
      if (code == null) continue;
      final cover = resolveUrl(
        el.querySelector('img[class^=main-thumb]')?.attributes['src'] ??
            el.querySelector('img')?.attributes['src'],
        baseUrl,
      );
      final title =
          (el.attributes['title']?.trim().isNotEmpty ?? false)
              ? el.attributes['title']!.trim()
              : (el.querySelector('div.title, h4.video-title')?.text.trim() ?? '');
      final card = _parseSingleNormalCard(
        el,
        baseUrl,
        overrideCode: code,
        overrideTitle: title,
        overrideCover: cover,
      );
      if (card != null) videos.add(card);
    }
    if (videos.isEmpty) {
      videos.addAll(_parseNormalCards(container, baseUrl));
    }

    return HanimeSubscriptionsData(
      artists: artists,
      videos: videos,
      maxPage: _parseMaxPage(doc),
    );
  }

  static HanimeCommentsPage parseCommentsFirstBatch(
    dynamic rawBody,
    String baseUrl,
  ) {
    final map = _asJsonMap(rawBody);
    final htmlStr = map['comments']?.toString() ?? '';
    if (htmlStr.isEmpty) {
      return const HanimeCommentsPage(comments: []);
    }
    final doc = html_parser.parse(htmlStr);
    final csrfToken = _extractCsrfFromDoc(doc);
    final currentUserId =
        doc.querySelector('input[name=comment-user-id]')?.attributes['value'];
    final start = doc.getElementById('comment-start') ?? doc.body;
    final blocks = start?.querySelectorAll('.comment-item-block') ?? const [];
    final comments = <HanimeCommentItem>[];
    for (final block in blocks) {
      final item = _parseCommentBlock(block, baseUrl);
      if (item != null) comments.add(item);
    }
    final sentinel = doc.getElementById('comment-scroll-sentinel');
    final hasMore = sentinel?.attributes['data-has-more'] == '1';
    final nextOffset = int.tryParse(
      sentinel?.attributes['data-next-offset'] ?? '',
    );
    return HanimeCommentsPage(
      comments: comments,
      hasMore: hasMore,
      nextOffset: nextOffset,
      csrfToken: csrfToken,
      currentUserId: currentUserId,
    );
  }

  static HanimeCommentsPage parseCommentsNextBatch(
    dynamic rawBody,
    String baseUrl,
  ) {
    final map = _asJsonMap(rawBody);
    final htmlStr = map['items_html']?.toString() ?? '';
    final doc = html_parser.parse(htmlStr);
    final blocks = doc.querySelectorAll('.comment-item-block');
    final comments = <HanimeCommentItem>[];
    for (final block in blocks) {
      final item = _parseCommentBlock(block, baseUrl);
      if (item != null) comments.add(item);
    }
    return HanimeCommentsPage(
      comments: comments,
      hasMore: map['has_more'] == true,
      nextOffset: map['next_offset'] is int
          ? map['next_offset'] as int
          : int.tryParse(map['next_offset']?.toString() ?? ''),
    );
  }

  static List<HanimeCommentItem> parseReplies(dynamic rawBody, String baseUrl) {
    final map = _asJsonMap(rawBody);
    final htmlStr = map['replies']?.toString() ?? '';
    if (htmlStr.isEmpty) return const [];
    final doc = html_parser.parse(htmlStr);
    final container = doc.querySelector('div[id^=reply-start]') ?? doc.body;
    final children = container?.children ?? const <dom.Element>[];
    final replies = <HanimeCommentItem>[];
    for (int i = 0; i + 1 < children.length; i += 2) {
      final basic = children[i];
      final post = children[i + 1];
      final texts = basic.querySelectorAll('.comment-index-text');
      if (texts.length < 2) continue;
      final username = _ownText(texts[0].querySelector('a'));
      final date = _ownText(texts[0].querySelector('span'));
      final content = texts[1].text.trim();
      final avatar = resolveUrl(
        basic.querySelector('img')?.attributes['src'],
        baseUrl,
      );
      final spans = post.querySelectorAll('span[style]');
      final thumbUp = spans.length > 1
          ? (int.tryParse(spans[1].text.trim()) ?? 0)
          : 0;
      final foreignId = post.querySelector('#foreign_id')?.attributes['value'];
      replies.add(
        HanimeCommentItem(
          id: foreignId ?? 'reply_$i',
          username: username.isNotEmpty ? username : '匿名用户',
          avatarUrl: avatar.isEmpty ? null : avatar,
          date: date,
          content: content,
          thumbUp: thumbUp,
          foreignId: foreignId,
          isLiked:
              post
                  .querySelector('input[name=like-comment-status]')
                  ?.attributes['value'] ==
              '1',
          isUnliked:
              post
                  .querySelector('input[name=unlike-comment-status]')
                  ?.attributes['value'] ==
              '1',
          likesCount:
              int.tryParse(
                post
                        .querySelector('input[name=comment-likes-count]')
                        ?.attributes['value'] ??
                    '',
              ) ??
              0,
          likesSum:
              int.tryParse(
                post
                        .querySelector('input[name=comment-likes-sum]')
                        ?.attributes['value'] ??
                    '',
              ) ??
              0,
        ),
      );
    }
    return replies;
  }

  static HanimeCommentItem? parsePostedComment(dynamic rawBody, String baseUrl) {
    final map = _asJsonMap(rawBody);
    final htmlStr = map['single_video_comment']?.toString() ?? '';
    if (htmlStr.isEmpty) return null;
    final doc = html_parser.parse(htmlStr);
    final block = doc.querySelector('.comment-item-block') ?? doc.body;
    if (block == null) return null;
    return _parseCommentBlock(block, baseUrl);
  }

  static HanimeCommentItem? _parseCommentBlock(
    dom.Element block,
    String baseUrl,
  ) {
    final texts = block.querySelectorAll('.comment-index-text');
    if (texts.length < 2) return null;
    final username = _ownText(texts[0].querySelector('a'));
    final date = _ownText(texts[0].querySelector('span'));
    final content = texts[1].text.trim();
    if (content.isEmpty) return null;

    final avatar = resolveUrl(
      block.querySelector('img')?.attributes['src'],
      baseUrl,
    );
    final loadRepliesBtn = block.querySelector('div[class^=load-replies-btn]');
    final hasMoreReplies = loadRepliesBtn != null;
    final replyCount = loadRepliesBtn != null
        ? (int.tryParse(
                _digitsRegex.firstMatch(loadRepliesBtn.text)?.group(0) ?? '',
              ) ??
              0)
        : 0;
    final likeWrapper = block.querySelector('#comment-like-form-wrapper') ?? block;
    final spans = likeWrapper.querySelectorAll('span[style]');
    final thumbUp = spans.length > 1
        ? (int.tryParse(spans[1].text.trim()) ?? 0)
        : 0;

    var id = block.attributes['data-comment-id'] ?? '';
    if (id.isEmpty) {
      final replySecId =
          block.querySelector('div[id^=reply-section-wrapper]')?.id ?? '';
      if (replySecId.contains('-')) {
        id = replySecId.split('-').last;
      }
    }
    final foreignId = block.querySelector('#foreign_id')?.attributes['value'];
    if (id.isEmpty) id = foreignId ?? '${username}_${date.hashCode}';

    return HanimeCommentItem(
      id: id,
      username: username.isNotEmpty ? username : '匿名用户',
      avatarUrl: avatar.isEmpty ? null : avatar,
      date: date,
      content: content,
      thumbUp: thumbUp,
      replyCount: replyCount,
      hasMoreReplies: hasMoreReplies,
      foreignId: foreignId,
      isLiked:
          block
              .querySelector('input[name=like-comment-status]')
              ?.attributes['value'] ==
          '1',
      isUnliked:
          block
              .querySelector('input[name=unlike-comment-status]')
              ?.attributes['value'] ==
          '1',
      likesCount:
          int.tryParse(
            block
                    .querySelector('input[name=comment-likes-count]')
                    ?.attributes['value'] ??
                '',
          ) ??
          0,
      likesSum:
          int.tryParse(
            block
                    .querySelector('input[name=comment-likes-sum]')
                    ?.attributes['value'] ??
                '',
          ) ??
          0,
    );
  }

  static List<HanimeVideoCard> _parseNormalCards(
    dom.Element? root,
    String baseUrl,
  ) {
    if (root == null) return const [];
    final elements = root.querySelectorAll('div[class^=horizontal-card]');
    final seen = <String>{};
    final result = <HanimeVideoCard>[];
    for (final el in elements) {
      final card = _parseSingleNormalCard(el, baseUrl);
      if (card != null && seen.add(card.videoCode)) {
        result.add(card);
      }
    }
    return result;
  }

  static HanimeVideoCard? _parseSingleNormalCard(
    dom.Element el,
    String baseUrl, {
    String? overrideCode,
    String? overrideTitle,
    String? overrideCover,
  }) {
    final linkHref = el.querySelector('a')?.attributes['href'];
    final videoCode = overrideCode ?? extractVideoCode(linkHref);
    if (videoCode == null || videoCode.isEmpty) return null;

    final title =
        (overrideTitle != null && overrideTitle.isNotEmpty)
            ? overrideTitle
            : (el.querySelector('div.title, h4.video-title')?.text.trim() ??
                el.querySelector('img')?.attributes['alt']?.trim() ??
                '视频 #$videoCode');
    final coverUrl =
        (overrideCover != null && overrideCover.isNotEmpty)
            ? overrideCover
            : resolveUrl(
                el.querySelector('img')?.attributes['src'],
                baseUrl,
              );

    final thumbContainer = el.querySelector('div[class^=thumb-container]');
    final duration = thumbContainer?.querySelector('div[class^=duration]')?.text.trim();
    final statItems =
        thumbContainer?.querySelectorAll('div[class^=stat-item]') ??
        const <dom.Element>[];
    final views = statItems.length > 1 ? statItems[1].text.trim() : null;

    String? artist;
    String? uploadTime;
    final subtitleEl = el.querySelector('div.subtitle, div.video-meta-data');
    if (subtitleEl != null) {
      final subText = subtitleEl.text.trim();
      if (subText.contains('•')) {
        final parts = subText.split('•');
        artist = parts[0].trim();
        if (parts.length > 1) uploadTime = parts[1].trim();
      } else {
        artist = subtitleEl.querySelector('a')?.text.trim();
        uploadTime = subtitleEl
            .querySelector('span.subtitle-time, span')
            ?.text
            .trim();
      }
    }

    final reviews = _ownText(el.querySelector('.stats-container .stat-item'));
    String? playlistItemId;
    if (el.id.startsWith('playlist-item-')) {
      playlistItemId = el.id.substring('playlist-item-'.length);
    }

    return HanimeVideoCard(
      videoCode: videoCode,
      title: title,
      coverUrl: coverUrl,
      duration: (duration?.isEmpty ?? true) ? null : duration,
      views: (views?.isEmpty ?? true) ? null : views,
      artist: (artist?.isEmpty ?? true) ? null : artist,
      uploadTime: (uploadTime?.isEmpty ?? true) ? null : uploadTime,
      reviews: reviews.isEmpty ? null : reviews,
      playlistItemId: playlistItemId,
    );
  }

  static List<HanimeVideoCard> _parseSimplifiedCards(
    dom.Element? root,
    String baseUrl,
  ) {
    if (root == null) return const [];
    final wrapper = root.classes.contains('home-rows-videos-wrapper')
        ? root
        : (root.querySelector('.home-rows-videos-wrapper') ?? root);
    final anchors = wrapper.querySelectorAll('a[href*="watch?v="]');
    final seen = <String>{};
    final result = <HanimeVideoCard>[];
    for (final a in anchors) {
      final code = extractVideoCode(a.attributes['href']);
      if (code == null || !seen.add(code)) continue;
      final cover = resolveUrl(a.querySelector('img')?.attributes['src'], baseUrl);
      final title =
          a.querySelector('div.home-rows-videos-title')?.text.trim() ??
          a.querySelector('div[class\$=title]')?.text.trim() ??
          a.querySelector('img')?.attributes['alt']?.trim() ??
          '视频 #$code';
      final releaseDate = a
          .querySelector('div.video-card-inner > div.hidden-xs')
          ?.text
          .trim();
      result.add(
        HanimeVideoCard(
          videoCode: code,
          title: title,
          coverUrl: cover,
          uploadTime: (releaseDate?.isEmpty ?? true) ? null : releaseDate,
          isSimplified: true,
        ),
      );
    }
    return result;
  }

  static int _parseMaxPage(dom.Document doc) {
    final skipInput = doc.querySelector('input#skip-page-input');
    final oninput = skipInput?.attributes['oninput'] ?? '';
    final m = _maxPageSkipRegex.firstMatch(oninput);
    if (m != null) {
      final parsed = int.tryParse(m.group(1) ?? '');
      if (parsed != null && parsed > 0) return parsed;
    }

    int maxPage = 1;
    final paginations = doc.querySelectorAll('ul.pagination');
    if (paginations.isNotEmpty) {
      for (final a in paginations.last.querySelectorAll('a.page-link[href]')) {
        final href = a.attributes['href'] ?? '';
        final pm = _pageQueryRegex.firstMatch(href);
        final p = int.tryParse(pm?.group(1) ?? '');
        if (p != null && p > maxPage) maxPage = p;
      }
    }
    return maxPage;
  }

  static Map<String, dynamic> _asJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {}
    }
    return const {};
  }
}

class _HomeSectionSpec {
  final int index;
  final String id;
  final String title;
  final String? genre;
  final String? sort;
  final String? tag;

  const _HomeSectionSpec({
    required this.index,
    required this.id,
    required this.title,
    this.genre,
    this.sort,
    this.tag,
  });
}

const List<_HomeSectionSpec> _normalHomeSpecs = [
  _HomeSectionSpec(index: 0, id: 'latest_release', title: '最新上市', sort: '最新上市'),
  _HomeSectionSpec(index: 1, id: 'latest_upload', title: '最新上传', sort: '最新上傳'),
  _HomeSectionSpec(index: 2, id: 'ecchi_anime', title: '里番', genre: '裏番'),
  _HomeSectionSpec(
    index: 3,
    id: 'short_episode',
    title: '泡面番',
    genre: '泡麵番',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(
    index: 5,
    id: 'motion_anime',
    title: 'Motion Anime',
    genre: 'Motion Anime',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(
    index: 6,
    id: 'three_dcg',
    title: '3DCG',
    genre: '3DCG',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(
    index: 7,
    id: 'two_point_five_d',
    title: '2.5D动画',
    genre: '2.5D',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(
    index: 8,
    id: 'two_d_anime',
    title: '2D动画',
    genre: '2D動畫',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(
    index: 10,
    id: 'ai_generated',
    title: 'AI生成',
    genre: 'AI生成',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(
    index: 11,
    id: 'mmd',
    title: 'MMD',
    genre: 'MMD',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(
    index: 12,
    id: 'cosplay',
    title: 'Cosplay',
    genre: 'Cosplay',
    sort: '最新上傳',
  ),
  _HomeSectionSpec(index: 13, id: 'watching_now', title: '他们在看', sort: '他們在看'),
];

const List<_HomeSectionSpec> _avHomeSpecs = [
  _HomeSectionSpec(index: 0, id: 'av_latest', title: '最新上市', sort: '最新上市'),
  _HomeSectionSpec(index: 1, id: 'av_upload', title: '最新上传', sort: '最新上傳'),
  _HomeSectionSpec(index: 2, id: 'av_jp', title: '日本AV', genre: '日本AV'),
  _HomeSectionSpec(index: 3, id: 'av_amateur', title: '素人业余', genre: '素人業餘'),
  _HomeSectionSpec(index: 5, id: 'av_uncensored', title: '高清无码', genre: '高清無碼'),
  _HomeSectionSpec(index: 6, id: 'av_ai', title: 'AI解码', genre: 'AI解碼'),
  _HomeSectionSpec(index: 7, id: 'av_cn', title: '国产AV', genre: '國產AV'),
  _HomeSectionSpec(index: 8, id: 'av_cn_amateur', title: '国产素人', genre: '國產素人'),
  _HomeSectionSpec(index: 10, id: 'av_sub', title: '中文字幕', tag: '中文字幕'),
  _HomeSectionSpec(index: 11, id: 'av_daily', title: '本日排行', sort: '本日排行'),
  _HomeSectionSpec(index: 12, id: 'av_monthly', title: '本月排行', sort: '本月排行'),
  _HomeSectionSpec(index: 13, id: 'av_watching', title: '他们在看', sort: '他們在看'),
];
