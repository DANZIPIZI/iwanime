import 'dart:async';
import 'dart:collection';

import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/multisite_hls_proxy.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/app/services/media_stream_accelerator.dart';

/// 多站点视频极速预取与首帧预热协调器：
/// - 手指按下卡片 (`onCardTapDown`) 瞬间即发起详情解析，与页面转场动画完全重叠
/// - 智能优选起播线路（当同时提供 4K 与 1080p/720p 时默认优选 <=1080p 实现秒开，4K 仍保留在清晰度菜单中）
/// - 拿到直链瞬间自动预热：
///   - `.m3u8` → [MultiSiteHlsProxy] 提前拉取主/子清单 + AES 密钥 + 前 2 片（VPN 与应用内代理双模式均生效）
///   - `.mp4`  → VPN/直连走原生 Conscrypt `MediaStreamAccelerator` 提前建链预缓头部
/// - 3 分钟内存缓存 + 在途去重，零重复请求
class MultiSiteVideoPrefetcher {
  MultiSiteVideoPrefetcher._();
  static final MultiSiteVideoPrefetcher instance = MultiSiteVideoPrefetcher._();

  static const int _maxCacheEntries = 20;
  static const Duration _cacheTtl = Duration(minutes: 3);

  final LinkedHashMap<String, _CacheEntry> _cache = LinkedHashMap();
  final Map<String, Future<SiteVideoDetail>> _inFlight = {};

  static String _keyOf(SiteMediaItem item) =>
      '${item.siteId.key}:${item.mediaId}';

  static bool isAppProxyEnabled() {
    try {
      if (Get.isRegistered<ConfigService>()) {
        return Get.find<ConfigService>()[ConfigKey.USE_PROXY] == true;
      }
    } catch (_) {}
    return false;
  }

  /// 选择最优起播流下标：若存在 <=1080p 的高清流优先用于首帧秒开（避免 4K 在 VPN 下首包等待过久），
  /// 同时 4K 线路依然保留在清晰度切换列表中供随时手动切回。
  static int pickPreferredInitialStreamIndex(List<SiteVideoStream> streams) {
    if (streams.length <= 1) return 0;
    int bestIdx = -1;
    int bestQ = -1;
    for (int i = 0; i < streams.length; i++) {
      final label = streams[i].label.toLowerCase();
      int q = 0;
      if (label.contains('4k') || label.contains('2160')) {
        q = 2160;
      } else {
        final m = RegExp(r'(\d{3,4})p?').firstMatch(label);
        if (m != null) q = int.tryParse(m.group(1)!) ?? 0;
      }
      if (q > 0 && q <= 1080 && q > bestQ) {
        bestQ = q;
        bestIdx = i;
      }
    }
    return bestIdx >= 0 ? bestIdx : 0;
  }

  /// 手指按下视频卡片时静默触发预取 + 优选主线路预热
  void onCardTapDown(SiteMediaItem item) {
    if (!item.siteId.isVideoSite || !item.siteId.isMultiSite) return;
    unawaited(
      getOrFetch(item, prewarmStream: true).catchError((_) => SiteVideoDetail(
        item: item,
        streams: const [],
      )),
    );
  }

  /// 获取或复用缓存/在途的视频详情
  Future<SiteVideoDetail> getOrFetch(
    SiteMediaItem item, {
    bool forceRefresh = false,
    bool prewarmStream = true,
  }) {
    final key = _keyOf(item);
    if (!forceRefresh) {
      final cached = _cache[key];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt) < _cacheTtl &&
          cached.detail.streams.isNotEmpty) {
        if (prewarmStream) _prewarmPrimaryStream(cached.detail);
        return Future.value(cached.detail);
      }
      final existing = _inFlight[key];
      if (existing != null) return existing;
    }

    final future = _fetchAndCache(item, key, prewarmStream: prewarmStream)
        .whenComplete(() {
          _inFlight.remove(key);
        });
    _inFlight[key] = future;
    return future;
  }

  Future<SiteVideoDetail> _fetchAndCache(
    SiteMediaItem item,
    String key, {
    required bool prewarmStream,
  }) async {
    final adapter = MultiSiteService.to.adapterFor(item.siteId);
    final detail = await adapter.fetchVideoDetail(item);
    if (detail.streams.isNotEmpty) {
      _cache[key] = _CacheEntry(detail: detail, fetchedAt: DateTime.now());
      while (_cache.length > _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      if (prewarmStream) {
        _prewarmPrimaryStream(detail);
      }
    }
    return detail;
  }

  void _prewarmPrimaryStream(SiteVideoDetail detail) {
    if (detail.streams.isEmpty) return;
    final idx = pickPreferredInitialStreamIndex(detail.streams);
    final primary = detail.streams[idx];
    final headers = primary.headers.isNotEmpty
        ? primary.headers
        : MultiSiteService.to.http.mediaHeadersFor(detail.item.siteId);

    if (MultiSiteHlsProxy.isHlsUrl(primary.url)) {
      // HLS 代理已原生接入 AppProxyTunnel，VPN 与应用内代理双模式均立即预热
      MultiSiteHlsProxy.instance.prewarm(
        url: primary.url,
        headers: headers,
      );
    } else if (!isAppProxyEnabled() &&
        MediaStreamAccelerator.canAccelerate(primary.url)) {
      MediaStreamAccelerator.instance.prewarmUrl(
        url: primary.url,
        headers: headers,
        turboMode: false,
      );
    }
  }
}

class _CacheEntry {
  final SiteVideoDetail detail;
  final DateTime fetchedAt;

  const _CacheEntry({required this.detail, required this.fetchedAt});
}
