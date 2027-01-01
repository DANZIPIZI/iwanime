import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:i_iwara/app/multisite/adapters/aes_ecb_pkcs7.dart';
import 'package:i_iwara/app/multisite/adapters/manga_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';
import 'package:i_iwara/utils/logger_utils.dart';

/// 基于开源 JMComicX 协议的 JMComic 移动端官方 JSON API 适配器：
/// - 直接走 JMComic 移动端加密 JSON API（不走网页 Cloudflare 页面）
/// - 并发竞速刷新动态 API 域名（newsvr-2025.txt）并自动故障转移
/// - 已彻底移除所有版本更新检查与外链
class JmcomicApiAdapter extends MultiSiteAdapter {
  JmcomicApiAdapter({required super.http}) : super(siteId: AppSiteId.jmcomic);

  static const String _tag = 'JmcomicApiAdapter';
  static const String defaultApiVersion = '2.1.15';
  static const String appTokenSecret = '185Hcomic3PAPP7R';
  static const String chapterTokenSecret = '18comicAPPContent';
  static const String dataSecret = '185Hcomic3PAPP7R';
  static const String domainServerSecret = 'diosfjckwpqpdfjkvnqQjsik';

  static const String mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 9; V1938CT Build/PQ3A.190705.11211812; wv) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 '
      'Chrome/91.0.4472.114 Safari/537.36';

  static const List<String> defaultApiHosts = [
    'https://www.cdnutc.club',
    'https://www.cdnutc.cc',
    'https://www.cdngwc.net',
    'https://www.cdngwc.club',
    'https://www.cdnhjk.net',
    'https://www.cdngwc.cc',
  ];

  static const List<String> defaultImageHosts = [
    'https://cdn-msp2.jmapiproxy3.cc',
    'https://cdn-msp.jmapiproxy1.cc',
    'https://cdn-msp.jmapiproxy2.cc',
    'https://cdn-msp2.jmapiproxy2.cc',
    'https://cdn-msp3.jmapiproxy2.cc',
    'https://cdn-msp.jmapinodeudzn.net',
    'https://cdn-msp3.jmapinodeudzn.net',
  ];

  static const List<String> domainServerUrls = [
    'https://rup4a04-c01.tos-ap-southeast-1.bytepluses.com/newsvr-2025.txt',
    'https://rup4a04-c02.tos-cn-hongkong.bytepluses.com/newsvr-2025.txt',
    'https://rup4a04-c03.tos-cn-beijing.bytepluses.com.cn/newsvr-2025.txt',
  ];

  final List<String> _apiHosts = List<String>.from(defaultApiHosts);
  String _apiVersion = defaultApiVersion;
  String _imageHost = defaultImageHosts.first;
  bool _bootstrapped = false;
  Future<void>? _bootstrapInFlight;

  static String md5Hex(String input) =>
      md5.convert(utf8.encode(input)).toString();

  /// 解密域名服务器下发的加密主机列表
  static List<String> decodeDomainServerPayload(String rawText) {
    var start = 0;
    while (start < rawText.length && rawText.codeUnitAt(start) > 127) {
      start++;
    }
    final clean = rawText.substring(start).trim();
    if (clean.isEmpty) return const [];
    final key = md5Hex(domainServerSecret);
    final jsonStr = AesEcbPkcs7.decryptBase64ToString(clean, key);
    final root = jsonDecode(jsonStr);
    if (root is! Map || root['Server'] is! List) return const [];
    final out = <String>[];
    for (final entry in root['Server'] as List) {
      final host = entry?.toString().trim() ?? '';
      if (host.isEmpty) continue;
      final normalized = host.startsWith('http://') || host.startsWith('https://')
          ? host
          : 'https://$host';
      final trimmed = normalized.endsWith('/')
          ? normalized.substring(0, normalized.length - 1)
          : normalized;
      if (!out.contains(trimmed)) out.add(trimmed);
    }
    return out;
  }

  /// 解密移动端 API 响应信封 `{code: 200, data: "<base64>"}`
  static dynamic decodeApiEnvelope(String rawBody, int timestampSeconds) {
    final trimmed = _trimLeadingNoise(rawBody);
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      throw const FormatException('JMComic API 响应格式异常');
    }
    final codeRaw = decoded['code'] ?? decoded['status'] ?? decoded['status_code'];
    final code = codeRaw is num ? codeRaw.toInt() : int.tryParse('$codeRaw') ?? 0;
    if (code != 200) {
      final err = decoded['errorMsg'] ?? decoded['msg'] ?? decoded['message'] ?? '接口返回 $code';
      throw SiteAccessException(siteId: AppSiteId.jmcomic, message: 'JMComic 接口错误：$err');
    }
    final data = decoded['data'];
    if (data == null) return null;
    if (data is Map || data is List) return data;
    if (data is String && data.trim().isNotEmpty) {
      final key = md5Hex('$timestampSeconds$dataSecret');
      final plain = _trimLeadingNoise(
        AesEcbPkcs7.decryptBase64ToString(data, key),
      );
      try {
        return jsonDecode(plain);
      } on FormatException {
        return jsonDecode(_sanitizeJsonControlChars(plain));
      }
    }
    return data;
  }

  /// 仅在严格 jsonDecode 失败时兜底转义字符串内部的裸控制字符（防止用户评论含未转义换行/制表符导致整页解析失败）
  static String _sanitizeJsonControlChars(String raw) {
    final buf = StringBuffer();
    bool inString = false;
    bool escaped = false;
    for (int i = 0; i < raw.length; i++) {
      final code = raw.codeUnitAt(i);
      if (escaped) {
        buf.writeCharCode(code);
        escaped = false;
        continue;
      }
      if (inString) {
        if (code == 0x5C) {
          buf.writeCharCode(code);
          escaped = true;
        } else if (code == 0x22) {
          buf.writeCharCode(code);
          inString = false;
        } else if (code == 0x0A) {
          buf.write(r'\n');
        } else if (code == 0x0D) {
          buf.write(r'\r');
        } else if (code == 0x09) {
          buf.write(r'\t');
        } else if (code < 0x20) {
          buf.write(' ');
        } else {
          buf.writeCharCode(code);
        }
      } else {
        if (code == 0x22) inString = true;
        buf.writeCharCode(code);
      }
    }
    return buf.toString();
  }

  static String _trimLeadingNoise(String raw) {
    final idxObj = raw.indexOf('{');
    final idxArr = raw.indexOf('[');
    if (idxObj < 0 && idxArr < 0) return raw.trim();
    if (idxObj >= 0 && (idxArr < 0 || idxObj < idxArr)) {
      return raw.substring(idxObj).trim();
    }
    return raw.substring(idxArr).trim();
  }

  Future<void> _ensureBootstrapped() {
    if (_bootstrapped) return Future.value();
    return _bootstrapInFlight ??= _doBootstrap().whenComplete(() {
      _bootstrapInFlight = null;
    });
  }

  Future<void> _doBootstrap() async {
    // 1. 并发竞速拉取最新官方 API 域名列表（失败则保留内置节点）
    try {
      final discovered = await _raceDomainServers();
      if (discovered.isNotEmpty) {
        final merged = <String>[
          ...discovered,
          ..._apiHosts.where((h) => !discovered.contains(h)),
        ];
        _apiHosts
          ..clear()
          ..addAll(merged);
      }
    } catch (e) {
      LogUtils.w('JMComic 域名刷新未成功，将使用内置 API 线路: $e', _tag);
    }

    // 2. 拉取 /setting 同步最新 API 版本号与图片主域（不检查任何 App 更新）
    try {
      final data = await _requestApiJson('/setting', cacheBuster: true);
      if (data is Map) {
        final ver = _firstString(data, ['jm3_version', 'version', 'api_version']);
        if (ver != null && ver.isNotEmpty) {
          _apiVersion = ver;
        }
        final imgHost = _firstString(data, ['img_host', 'imgHost']);
        if (imgHost != null && imgHost.isNotEmpty) {
          _imageHost = _normalizeHost(imgHost);
        }
      }
    } catch (e) {
      LogUtils.w('JMComic /setting 初始化失败，将使用默认参数继续: $e', _tag);
    }

    _bootstrapped = true;
  }

  Future<List<String>> _raceDomainServers() async {
    final completer = Completer<List<String>>();
    int remaining = domainServerUrls.length;
    for (final url in domainServerUrls) {
      http
          .getText(
            url,
            siteId: siteId,
            extraHeaders: const {'User-Agent': mobileUserAgent},
            detectChallenge: false,
            includeDefaultReferer: false,
          )
          .then((body) {
            final hosts = decodeDomainServerPayload(body);
            if (hosts.isNotEmpty && !completer.isCompleted) {
              completer.complete(hosts);
            }
          })
          .catchError((_) {})
          .whenComplete(() {
            remaining--;
            if (remaining <= 0 && !completer.isCompleted) {
              completer.complete(const []);
            }
          });
    }
    return completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => const [],
    );
  }

  Future<dynamic> _requestApiJson(
    String path, {
    Map<String, String> query = const {},
    String tokenSecret = appTokenSecret,
    bool cacheBuster = false,
  }) async {
    final userSelected = http.activeBaseUrl(siteId);
    final candidates = <String>[
      if (userSelected.startsWith('http') &&
          !userSelected.contains('jmcomic-zzz') &&
          !userSelected.contains('18comic.'))
        userSelected,
      ..._apiHosts,
    ].toSet().toList();

    Object? lastErr;
    for (final host in candidates) {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final token = md5Hex('$ts$tokenSecret');
      final tokenParam = '$ts,$_apiVersion';
      final params = <String, String>{
        ...query,
        if (cacheBuster && !query.containsKey('t')) 't': '$ts',
      };
      final uri = Uri.parse('$host$path').replace(
        queryParameters: params.isEmpty ? null : params,
      );

      try {
        final raw = await http.getText(
          uri.toString(),
          siteId: siteId,
          extraHeaders: {
            'User-Agent': mobileUserAgent,
            'Accept': 'application/json, text/plain, */*',
            'token': token,
            'tokenparam': tokenParam,
          },
          detectChallenge: false,
          includeDefaultReferer: false,
        );
        final decoded = decodeApiEnvelope(raw, ts);
        // 把可用线路置顶，后续请求秒开
        if (_apiHosts.isNotEmpty && _apiHosts.first != host) {
          _apiHosts.remove(host);
          _apiHosts.insert(0, host);
        }
        return decoded;
      } catch (e) {
        lastErr = e;
        LogUtils.w('JMComic API 线路 $host 请求 $path 失败: $e', _tag);
      }
    }

    if (lastErr is SiteAccessException) throw lastErr;
    throw SiteAccessException(
      siteId: siteId,
      message: 'JMComic API 全部线路连接失败，请检查网络或代理设置后重试',
    );
  }

  @override
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    await _ensureBootstrapped();
    if (tabKey == 'promote') {
      final data = await _requestApiJson(
        '/promote',
        query: {'_': '${DateTime.now().millisecondsSinceEpoch}'},
      );
      final items = _extractPromoteItems(data);
      return SiteFeedPage(items: items, page: 1, hasNext: false);
    }

    final category = switch (tabKey) {
      'doujin' => 'doujin',
      'single' => 'single',
      'hanman' => 'hanman',
      _ => '0',
    };
    final order = tabKey == 'mp' ? 'mp' : 'mr';
    final data = await _requestApiJson(
      '/categories/filter',
      query: {
        'page': '$page',
        'order': '',
        'c': category,
        'o': order,
      },
    );
    final items = _extractAlbumList(data);
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: items.length >= 20,
    );
  }

  @override
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    await _ensureBootstrapped();
    final order = switch (tabKey) {
      'mv_t' => 'mv_t',
      'mv_w' => 'mv_w',
      'mv_m' => 'mv_m',
      'tf' => 'tf',
      _ => 'mv',
    };
    final data = await _requestApiJson(
      '/categories/filter',
      query: {
        'page': '$page',
        'order': '',
        'c': '0',
        'o': order,
      },
    );
    final items = _extractAlbumList(data);
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: items.length >= 20,
    );
  }

  @override
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  }) async {
    await _ensureBootstrapped();
    final q = query.trim();
    // 纯数字 JM 车牌直达本子详情卡片
    final cleanId = q.toUpperCase().startsWith('JM') ? q.substring(2) : q;
    if (RegExp(r'^\d{4,10}$').hasMatch(cleanId)) {
      try {
        final album = await _requestApiJson('/album', query: {'id': cleanId});
        if (album is Map) {
          final item = _mapAlbumObject(album);
          if (item != null) {
            return SiteFeedPage(items: [item], page: 1, hasNext: false);
          }
        }
      } catch (_) {}
    }

    final data = await _requestApiJson(
      '/search',
      query: {
        'search_query': q,
        'page': '$page',
        'o': 'mr',
        'main_tag': '0',
        't': 'a',
      },
    );
    if (data is Map) {
      final redirectAid = _firstString(
        data,
        ['redirect_aid', 'redirectAid', 'redirect_album_id'],
      );
      if (redirectAid != null && redirectAid.isNotEmpty) {
        final album = await _requestApiJson('/album', query: {'id': redirectAid});
        if (album is Map) {
          final item = _mapAlbumObject(album);
          if (item != null) {
            return SiteFeedPage(items: [item], page: 1, hasNext: false);
          }
        }
      }
    }

    final items = _extractAlbumList(data);
    return SiteFeedPage(
      items: items,
      page: page,
      hasNext: items.length >= 20,
    );
  }

  @override
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) async {
    await _ensureBootstrapped();
    final albumData = await _requestApiJson(
      '/album',
      query: {'id': item.mediaId},
    );
    final albumMap = albumData is Map ? albumData : const {};

    final title = _firstString(albumMap, ['name', 'title']) ?? item.title;
    final desc = _firstString(albumMap, ['description', 'desc']) ?? '';
    final authors = _extractStringList(albumMap, ['author', 'authors']);
    final tags = _extractStringList(albumMap, ['tags'])
        .map((t) => SiteTagLink(name: t, query: t))
        .toList(growable: false);

    final episodes = <SiteGalleryEpisode>[];
    final rawSeries = albumMap['series'] ?? albumMap['chapters'];
    if (rawSeries is List) {
      for (int i = 0; i < rawSeries.length; i++) {
        final s = rawSeries[i];
        if (s is! Map) continue;
        final cid = _firstString(s, ['id', 'chapter_id', 'photo_id']) ?? '';
        if (cid.isEmpty) continue;
        final sortLabel = _firstString(s, ['sort']);
        final epName = _firstString(s, ['name', 'title']) ?? '';
        final display = epName.isNotEmpty
            ? epName
            : (sortLabel != null && sortLabel.isNotEmpty
                  ? '第 $sortLabel 话'
                  : '第 ${i + 1} 话');
        episodes.add(
          SiteGalleryEpisode(
            id: cid,
            title: display,
            url: cid,
          ),
        );
      }
    }

    final targetChapterId =
        episodeId ?? (episodes.isNotEmpty ? episodes.first.id : item.mediaId);

    final chapterData = await _requestApiJson(
      '/chapter',
      query: {'id': targetChapterId},
    );
    final chapterMap = chapterData is Map ? chapterData : const {};

    final scrambleId =
        _firstInt(chapterMap, ['scramble_id', 'scrambleId']) ?? 220980;
    final chapterAid = int.tryParse(targetChapterId) ?? 0;
    final rawImgHost = _firstString(chapterMap, ['domain', 'img_host', 'imgHost']);
    final imgHost = (rawImgHost != null && rawImgHost.isNotEmpty)
        ? _normalizeHost(rawImgHost)
        : _imageHost;

    final rawPages = chapterMap['images'] ?? chapterMap['page_arr'];
    final headers = _imageHeaders();
    final pages = <SiteGalleryPageEntry>[];
    if (rawPages is List) {
      for (int i = 0; i < rawPages.length; i++) {
        final fileName = rawPages[i]?.toString().trim() ?? '';
        if (fileName.isEmpty) continue;
        final imgUrl = '$imgHost/media/photos/$targetChapterId/${fileName.replaceFirst(RegExp(r'^/+'), '')}';
        final pageId = fileName.split('.').first;
        final strips = JmcomicAdapter.computeStripCount(
          aid: chapterAid,
          pageId: pageId,
          scrambleId: scrambleId,
          imageUrl: imgUrl,
          hasScrambleClass: true,
        );
        pages.add(
          SiteGalleryPageEntry(
            index: i + 1,
            pageUrl: imgUrl,
            directImageUrl: imgUrl,
            stripsCount: strips,
            headers: headers,
          ),
        );
      }
    }

    final cover = _resolveAlbumCover(
      item.mediaId,
      _firstString(albumMap, ['image', 'cover']),
    );

    return SiteGalleryDetail(
      item: item.copyWith(
        title: title,
        coverUrl: cover,
        authorName: authors.isNotEmpty ? authors.join(', ') : item.authorName,
        badgeText: '${pages.length}P',
        coverHeaders: headers,
      ),
      pageCount: pages.length,
      pages: pages,
      episodes: episodes,
      tags: tags,
      description: desc,
      imageHeaders: headers,
    );
  }

  List<SiteMediaItem> _extractPromoteItems(dynamic data) {
    final items = <SiteMediaItem>[];
    if (data is List) {
      for (final section in data) {
        if (section is! Map) continue;
        final content = section['content'] ?? section['list'] ?? section['albums'];
        if (content is List) {
          for (final raw in content) {
            if (raw is Map) {
              final mapped = _mapAlbumObject(raw);
              if (mapped != null) items.add(mapped);
            }
          }
        } else {
          final mapped = _mapAlbumObject(section);
          if (mapped != null) items.add(mapped);
        }
      }
    } else if (data is Map) {
      return _extractAlbumList(data);
    }
    return SiteParseUtils.dedupeById(items);
  }

  List<SiteMediaItem> _extractAlbumList(dynamic data) {
    final rawList = <dynamic>[];
    if (data is List) {
      rawList.addAll(data);
    } else if (data is Map) {
      for (final key in const ['content', 'list', 'data', 'albums', 'photos']) {
        if (data[key] is List) {
          rawList.addAll(data[key] as List);
          break;
        }
      }
    }
    final items = <SiteMediaItem>[];
    for (final raw in rawList) {
      if (raw is Map) {
        final mapped = _mapAlbumObject(raw);
        if (mapped != null) items.add(mapped);
      }
    }
    return SiteParseUtils.dedupeById(items);
  }

  SiteMediaItem? _mapAlbumObject(Map raw) {
    final id = _firstString(raw, ['id', 'album_id', 'aid', 'photo_id']) ?? '';
    if (id.isEmpty) return null;
    final title = _firstString(raw, ['name', 'title']) ?? 'JM$id';
    final authors = _extractStringList(raw, ['author', 'authors']);
    final imgCount = _firstInt(
      raw,
      ['total_photo', 'total_photos', 'page_count', 'images'],
    );
    final rawCover = _firstString(raw, ['image', 'cover', 'photo', 'thumb']);
    final catMap = raw['category'];
    final catLabel = catMap is Map
        ? _firstString(catMap, ['title', 'name'])
        : _firstString(raw, ['category_name']);

    return SiteMediaItem(
      siteId: AppSiteId.jmcomic,
      mediaId: id,
      url: 'jm://$id',
      title: title,
      coverUrl: _resolveAlbumCover(id, rawCover),
      badgeText: (imgCount != null && imgCount > 0) ? '${imgCount}P' : null,
      authorName: authors.isNotEmpty ? authors.join(', ') : null,
      categoryLabel: catLabel,
      coverHeaders: _imageHeaders(),
    );
  }

  String _resolveAlbumCover(String albumId, String? rawImage) {
    final host = _normalizeHost(_imageHost);
    final raw = rawImage?.trim() ?? '';
    if (raw.isEmpty) {
      return '$host/media/albums/${albumId}_3x4.jpg';
    }
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    if (raw.startsWith('//')) return 'https:$raw';
    if (raw.startsWith('/')) return '$host$raw';
    if (raw.contains('/')) return '$host/${raw.replaceFirst(RegExp(r'^/+'), '')}';
    final fileName = raw.contains('.')
        ? raw
        : (raw.toLowerCase().endsWith('_3x4') ? '$raw.jpg' : '${raw}_3x4.jpg');
    return '$host/media/albums/$fileName';
  }

  Map<String, String> _imageHeaders() => const {
    'User-Agent': mobileUserAgent,
    'Accept': 'image/webp,image/apng,image/*,*/*;q=0.8',
  };

  static String _normalizeHost(String raw) {
    var s = raw.trim();
    if (s.endsWith('/')) s = s.substring(0, s.length - 1);
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    return s;
  }

  static String? _firstString(Map map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
      if (v is num) return v.toString();
    }
    return null;
  }

  static int? _firstInt(Map map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) {
        final parsed = int.tryParse(v.trim());
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  static List<String> _extractStringList(Map map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v is List) {
        final list = v
            .map((e) => e?.toString().trim() ?? '')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
        if (list.isNotEmpty) return list;
      } else if (v is String && v.trim().isNotEmpty) {
        return [v.trim()];
      }
    }
    return const [];
  }
}
