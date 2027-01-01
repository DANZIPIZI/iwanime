import 'package:html/dom.dart' as dom;
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';

/// 全部 29 个扩展站点的统一适配器协议
abstract class MultiSiteAdapter {
  final AppSiteId siteId;
  final SiteHttpClient http;

  const MultiSiteAdapter({
    required this.siteId,
    required this.http,
  });

  SiteDefinition get def => siteId.def;
  String get baseUrl => http.activeBaseUrl(siteId);

  /// 获取「发现」页列表（支持可选站点筛选条件 [filters]）
  Future<SiteFeedPage> fetchDiscover({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  });

  /// 获取「排行榜」列表（原生榜单或综合热度榜，支持可选筛选条件 [filters]）
  Future<SiteFeedPage> fetchRanking({
    required String tabKey,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  });

  /// 关键词搜索（支持可选站点筛选条件 [filters]）
  Future<SiteFeedPage> search({
    required String query,
    int page = 1,
    String? cursor,
    Map<String, String> filters = const {},
  });

  /// 视频类站点：拉取详情与直链流
  Future<SiteVideoDetail> fetchVideoDetail(SiteMediaItem item) {
    throw UnsupportedError('${def.name} 不是视频站点');
  }

  /// 漫画/写真类站点：拉取画廊详情与页列表
  Future<SiteGalleryDetail> fetchGalleryDetail(
    SiteMediaItem item, {
    String? episodeId,
  }) {
    throw UnsupportedError('${def.name} 不是画廊站点');
  }

  /// 懒加载单页图片解析（如 E-Hentai / ExHentai 的 /s/... 页面）
  Future<SiteGalleryPageEntry> resolveLazyPage(SiteGalleryPageEntry entry) async {
    return entry;
  }
}

/// 站点解析通用工具集
class SiteParseUtils {
  SiteParseUtils._();

  static String absUrl(String baseUrl, String? raw) {
    if (raw == null) return '';
    var s = raw.trim();
    if (s.isEmpty || s.startsWith('data:') || s.startsWith('javascript:')) {
      return '';
    }
    if (s.startsWith('//')) {
      return 'https://${s.replaceFirst(RegExp(r'^/+'), '')}';
    }
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    try {
      return Uri.parse(baseUrl).resolve(s).toString();
    } catch (_) {
      final b = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
      return s.startsWith('/') ? '$b$s' : '$b/$s';
    }
  }

  static String cleanText(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String firstImgSrc(dom.Element? img, String baseUrl) {
    if (img == null) return '';
    const attrs = [
      'data-original',
      'data-rd-src',
      'data-src',
      'data-lazy-src',
      'data-image',
      'data-thumb_url',
      'data-mediumthumb',
      'data-rd-jpg',
      'src',
    ];
    for (final attr in attrs) {
      final v = img.attributes[attr]?.trim();
      if (v != null &&
          v.isNotEmpty &&
          !v.startsWith('data:') &&
          !v.contains('blank.gif') &&
          !v.contains('placeholder') &&
          !v.contains('/template/')) {
        return absUrl(baseUrl, v);
      }
    }
    final srcset = img.attributes['srcset'] ?? img.attributes['data-srcset'];
    if (srcset != null && srcset.trim().isNotEmpty) {
      final first = srcset.split(',').first.trim().split(' ').first;
      if (first.isNotEmpty && !first.startsWith('data:')) {
        return absUrl(baseUrl, first);
      }
    }
    return '';
  }

  /// 将诸如 "1.2M" / "34.5K" / "12,345" / "5.2萬" 解析为数值，用于自制排行榜排序
  static double parseCompactNumber(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    final cleaned = raw.replaceAll(',', '').trim().toUpperCase();
    final m = RegExp(r'([\d.]+)\s*([KMB萬万千]?)').firstMatch(cleaned);
    if (m == null) return 0;
    final n = double.tryParse(m.group(1) ?? '') ?? 0;
    switch (m.group(2)) {
      case 'K':
      case '千':
        return n * 1e3;
      case '万':
      case '萬':
        return n * 1e4;
      case 'M':
        return n * 1e6;
      case 'B':
        return n * 1e9;
      default:
        return n;
    }
  }

  /// 将秒数格式化为 mm:ss 或 hh:mm:ss
  static String formatSeconds(int totalSeconds) {
    if (totalSeconds <= 0) return '';
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }

  /// 解析 ISO-8601 时长（如 PT12M34S）
  static String parseIsoDuration(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    final m = RegExp(
      r'PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?',
      caseSensitive: false,
    ).firstMatch(iso);
    if (m == null) return '';
    final h = int.tryParse(m.group(1) ?? '0') ?? 0;
    final min = int.tryParse(m.group(2) ?? '0') ?? 0;
    final sec = int.tryParse(m.group(3) ?? '0') ?? 0;
    return formatSeconds(h * 3600 + min * 60 + sec);
  }

  /// 反转义 JSON 字符串中的 \/ \" \\ \uXXXX
  static String unescapeJsString(String raw) {
    var s = raw
        .replaceAll(r'\/', '/')
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', '\\')
        .replaceAll(r'\n', ' ')
        .replaceAll(r'\t', ' ');
    s = s.replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    return s;
  }

  /// 通用自制排行榜：按播放数/页数/评分倒序重排（保持稳定性）
  static List<SiteMediaItem> rankItemsByPopularity(List<SiteMediaItem> items) {
    final indexed = items.asMap().entries.toList();
    indexed.sort((a, b) {
      final scoreA = _scoreItem(a.value);
      final scoreB = _scoreItem(b.value);
      final cmp = scoreB.compareTo(scoreA);
      return cmp != 0 ? cmp : a.key.compareTo(b.key);
    });
    return indexed.map((e) => e.value).toList(growable: false);
  }

  static double _scoreItem(SiteMediaItem item) {
    final views = parseCompactNumber(item.viewsText);
    if (views > 0) return views;
    final badgeNum = parseCompactNumber(item.badgeText);
    final rating = parseCompactNumber(item.ratingText);
    return rating * 1000 + badgeNum;
  }

  /// 合并多页条目并按 mediaId 去重
  static List<SiteMediaItem> dedupeById(Iterable<SiteMediaItem> items) {
    final seen = <String>{};
    final out = <SiteMediaItem>[];
    for (final it in items) {
      if (it.mediaId.isEmpty) continue;
      if (seen.add(it.mediaId)) {
        out.add(it);
      }
    }
    return out;
  }
}
