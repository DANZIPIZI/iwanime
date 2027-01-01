import 'dart:async';
import 'dart:io' as io;

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/native_http_bridge.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/utils/proxy/app_proxy_tunnel.dart';

/// 全站多站点高速图片缓存引擎（替代慢速 HTTP/1.1 DefaultCacheManager）：
/// - Android 上经由 NativeHttpBridge（AOSP Conscrypt TLS 1.3 + HTTP/2 多路复用 + 20 并发工作池）
///   流式拉图，彻底消除 HTTP/1.1 队头阻塞与 6 连接握手排队
/// - 自动补齐已验证站点 Cookie 与真实设备 UA，Cloudflare 保护的图床同步生效
/// - 瞬时断连自动重试 1 次，并原生透传应用内代理设置
/// - 1800 张 / 14 天磁盘缓存，二次浏览零网络等待
class SiteImageCacheManager extends CacheManager with ImageCacheManager {
  static const String cacheKey = 'iwanime_fast_img_v1';

  static final SiteImageCacheManager instance = SiteImageCacheManager._();

  SiteImageCacheManager._()
    : super(
        Config(
          cacheKey,
          stalePeriod: const Duration(days: 14),
          maxNrOfCacheObjects: 1800,
          fileService: _AcceleratedImageFileService(),
        ),
      );

  /// 清理全部图片磁盘缓存（高速缓存 + 默认缓存）
  static Future<void> clearAll() async {
    await Future.wait([
      instance.emptyCache().catchError((_) {}),
      DefaultCacheManager().emptyCache().catchError((_) {}),
    ]);
  }
}

class _AcceleratedImageFileService extends FileService {
  io.HttpClient? _loopbackClient;
  io.HttpClient? _directFallbackClient;
  String _directProxySignature = '';

  io.HttpClient _getLoopbackClient() {
    return _loopbackClient ??= io.HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 6)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 24;
  }

  io.HttpClient _getDirectClient() {
    String sig = 'direct';
    String? proxyUrl;
    try {
      if (Get.isRegistered<ConfigService>()) {
        final cfg = Get.find<ConfigService>();
        final useProxy = cfg[ConfigKey.USE_PROXY] as bool? ?? false;
        final raw = (cfg[ConfigKey.PROXY_URL] as String? ?? '').trim();
        if (useProxy && raw.isNotEmpty) {
          proxyUrl = raw;
          sig = raw;
        }
      }
    } catch (_) {}

    if (_directFallbackClient != null && _directProxySignature == sig) {
      return _directFallbackClient!;
    }
    _directFallbackClient?.close(force: false);
    _directProxySignature = sig;
    final client = io.HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 16;
    if (proxyUrl != null) {
      try {
        final parsed = AppProxyTunnel.parseAddress(proxyUrl);
        AppProxyTunnel(parsed.$1, parsed.$2).install(client);
      } catch (_) {}
    }
    _directFallbackClient = client;
    return client;
  }

  Map<String, String> _enrichHeaders(String url, Map<String, String>? raw) {
    final merged = <String, String>{};
    if (raw != null) {
      raw.forEach((k, v) {
        if (k.trim().isNotEmpty && v.trim().isNotEmpty) {
          merged[k] = v;
        }
      });
    }
    bool hasKey(String lower) =>
        merged.keys.any((k) => k.toLowerCase() == lower);

    if (!hasKey('accept')) {
      merged['Accept'] = 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8';
    }
    if (!hasKey('user-agent')) {
      String ua = SiteCatalog.desktopChromeUa;
      try {
        if (Get.isRegistered<MultiSiteService>()) {
          ua = MultiSiteService.to.http.cachedDeviceUserAgent;
        }
      } catch (_) {}
      merged['User-Agent'] = ua;
    }
    if (!hasKey('cookie')) {
      try {
        if (Get.isRegistered<MultiSiteService>()) {
          final host = Uri.tryParse(url)?.host ?? '';
          if (host.isNotEmpty) {
            final cookie = MultiSiteService.to.http.cookieForHost(host);
            if (cookie.isNotEmpty) {
              merged['Cookie'] = cookie;
            }
          }
        }
      } catch (_) {}
    }
    return merged;
  }

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    final targetHeaders = _enrichHeaders(url, headers);

    // Android 优先走原生 Conscrypt TLS 1.3 + HTTP/2 回环图片加速通道（多路复用，零 UI 线程拷贝）
    if (NativeHttpBridge.instance.isSupported) {
      final ep = await NativeHttpBridge.instance.ensureStarted();
      if (ep != null) {
        try {
          final client = _getLoopbackClient();
          final localUri = Uri.parse('http://127.0.0.1:${ep.port}/img');
          final req = await client.getUrl(localUri);
          req.headers.set('X-Bridge-Token', ep.token);
          req.headers.set('X-Target-Url', url);
          final proxy = NativeHttpBridge.currentAppProxyHostPort();
          if (proxy != null) {
            req.headers.set('X-App-Proxy', proxy);
          }
          targetHeaders.forEach((k, v) => req.headers.set(k, v));
          final resp = await req.close().timeout(const Duration(seconds: 26));
          return _IoHttpFileServiceResponse(resp, url);
        } catch (_) {
          // 极少见异常时无缝回退至直连高并发客户端
        }
      }
    }

    return _fetchDirectWithRetry(url, targetHeaders);
  }

  Future<FileServiceResponse> _fetchDirectWithRetry(
    String url,
    Map<String, String> headers,
  ) async {
    Object? lastError;
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final client = _getDirectClient();
        final req = await client.getUrl(Uri.parse(url));
        headers.forEach((k, v) => req.headers.set(k, v));
        if (attempt > 0) {
          req.headers.set('Connection', 'close');
        }
        final resp = await req.close().timeout(const Duration(seconds: 24));
        return _IoHttpFileServiceResponse(resp, url);
      } catch (e) {
        lastError = e;
        if (attempt == 1) rethrow;
      }
    }
    throw lastError ?? io.HttpException('Image fetch failed', uri: Uri.tryParse(url));
  }
}

class _IoHttpFileServiceResponse implements FileServiceResponse {
  final io.HttpClientResponse _response;
  final String _url;
  final DateTime _receivedTime = DateTime.now();

  _IoHttpFileServiceResponse(this._response, this._url);

  @override
  Stream<List<int>> get content => _response;

  @override
  int? get contentLength =>
      _response.contentLength >= 0 ? _response.contentLength : null;

  @override
  int get statusCode => _response.statusCode;

  @override
  DateTime get validTill {
    var ageDuration = const Duration(days: 7);
    final cc = _response.headers.value(io.HttpHeaders.cacheControlHeader);
    if (cc != null) {
      for (final setting in cc.split(',')) {
        final trimmed = setting.trim().toLowerCase();
        if (trimmed == 'no-cache') {
          ageDuration = Duration.zero;
        } else if (trimmed.startsWith('max-age=')) {
          final secs = int.tryParse(trimmed.substring(8)) ?? 0;
          if (secs > 0) {
            ageDuration = Duration(seconds: secs);
          }
        }
      }
    }
    return _receivedTime.add(ageDuration);
  }

  @override
  String? get eTag => _response.headers.value(io.HttpHeaders.etagHeader);

  @override
  String get fileExtension {
    final ct = _response.headers.contentType;
    if (ct != null) {
      switch (ct.subType.toLowerCase()) {
        case 'jpeg':
        case 'jpg':
          return '.jpg';
        case 'png':
          return '.png';
        case 'webp':
          return '.webp';
        case 'gif':
          return '.gif';
        case 'avif':
          return '.avif';
      }
    }
    final path = Uri.tryParse(_url)?.path.toLowerCase() ?? '';
    for (final ext in const ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.avif']) {
      if (path.endsWith(ext)) return ext;
    }
    return '.jpg';
  }
}
