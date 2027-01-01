import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:i_iwara/app/multisite/adapters/photo_adapters.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/native_http_bridge.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:i_iwara/utils/proxy/app_proxy_tunnel.dart';

/// 触发站点验证或需要登录时抛出的结构化异常
class SiteAccessException implements Exception {
  final AppSiteId siteId;
  final String message;
  final bool requiresAuth;
  final bool isCloudflare;
  final String? targetUrl;

  const SiteAccessException({
    required this.siteId,
    required this.message,
    this.requiresAuth = false,
    this.isCloudflare = false,
    this.targetUrl,
  });

  @override
  String toString() => message;
}

/// 统一原始 HTTP 响应（支持状态码、重定向最终地址与小写响应头读取）
class SiteHttpResponse {
  final int statusCode;
  final String body;
  final Map<String, String> headers;
  final String finalUrl;

  const SiteHttpResponse({
    required this.statusCode,
    required this.body,
    required this.headers,
    required this.finalUrl,
  });

  bool get isOk => statusCode >= 200 && statusCode < 300;

  String? header(String name) => headers[name.toLowerCase()];

  dynamic decodeJson() => jsonDecode(body);
}

/// 多站点独立 HTTP / 代理 / Cookie / 镜像管理客户端
/// （完全独立于 Iwara 与 Hanime1 的网络栈，互不干扰）
class SiteHttpClient {
  static const String _tag = 'SiteHttpClient';
  static const String _boxName = 'multisite_prefs';
  static const String _mirrorKeyPrefix = 'mirror_';
  static const String _cookieKeyPrefix = 'cookie_';
  static const String _verifiedHostsKey = 'verified_wv_hosts';

  /// 容易触发 429 限流的站点主域最小请求间隔（毫秒）
  static const Map<String, int> _hostMinIntervalMs = {
    'gelbooru.com': 650,
  };

  /// 无头桥接与验证页屏蔽的常见广告/追踪/弹窗域名（不拦截 Cloudflare / Turnstile）
  static const List<String> blockedAdHosts = [
    'exoclick',
    'juicyads',
    'google-analytics',
    'googletagmanager',
    'doubleclick',
    'googlesyndication',
    'realsrv',
    'tsyndicate',
    'popads',
    'trafficjunky',
    'adsterra',
    'mc.yandex',
    'clckd',
    'diagramjawlineunhappy',
    'propellerads',
    'hilltopads',
    'adspyglass',
    'ero-advertising',
    'onclickads',
    'xpopup.js',
    'anti-addblock',
  ];

  static final RegExp _blockedStaticExt = RegExp(
    r'\.(?:jpg|jpeg|png|gif|webp|avif|svg|ico|woff|woff2|ttf|otf)(?:$|\?)',
    caseSensitive: false,
  );

  late final Dio _dio;
  final bool _hasInjectedDio;
  GetStorage? _box;
  final Map<String, String> _memoryCookies = {};
  final Map<AppSiteId, String> _memoryMirrors = {};
  final Map<String, dynamic> _memoryPrefs = {};
  final Set<String> _verifiedWebViewHosts = {};

  // 每域请求节流队列、GET 并发去重与短时响应缓存（根治 Gelbooru 429 与重复拉取）
  final Map<String, Future<void>> _hostPaceTail = {};
  final Map<String, DateTime> _hostLastRequestAt = {};
  final Map<String, Future<SiteHttpResponse>> _inFlightGetRaw = {};
  final LinkedHashMap<String, ({SiteHttpResponse resp, DateTime cachedAt})>
  _getRespCache = LinkedHashMap();
  static const int _maxCachedResponses = 36;
  static const Duration _getCacheTtl = Duration(seconds: 45);

  // 内嵌视频播放器页（如 cossora.stream）直链解析 30 分钟缓存
  final Map<String, ({String streamUrl, Map<String, String> headers, DateTime at})>
  _embedStreamCache = {};
  final Map<String, Future<({String streamUrl, Map<String, String> headers})?>>
  _embedInFlight = {};

  Future<String>? _deviceUaFuture;
  String? _resolvedDeviceUa;

  String get cachedDeviceUserAgent =>
      _resolvedDeviceUa ?? SiteCatalog.desktopChromeUa;

  // 仅用于复用「用户已在可见验证页手动完成确认」的系统 Chromium TLS 会话与 CookieStore。
  // 严禁任何自动点击、等待或绕过人机验证行为：若页面仍返回验证页将立即抛出异常由用户亲自确认。
  HeadlessInAppWebView? _sessionWebView;
  InAppWebViewController? _sessionWebController;
  String _sessionWebOrigin = '';
  Completer<void>? _sessionNavCompleter;
  Future<void> _sessionQueue = Future<void>.value();

  bool get _supportsSystemWebView =>
      io.Platform.isAndroid || io.Platform.isIOS || io.Platform.isMacOS;

  SiteHttpClient({Dio? dio}) : _hasInjectedDio = dio != null {
    _dio =
        dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 25),
            sendTimeout: const Duration(seconds: 15),
            followRedirects: true,
            maxRedirects: 6,
            persistentConnection: true,
            validateStatus: (status) => status != null && status < 500,
          ),
        );
    if (dio == null) {
      _dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: _createDedicatedHttpClient,
      );
    }
  }

  /// 为多站点 HTTP 客户端同步应用内代理设置（缩短空闲池至 15s，杜绝 Angie/Nginx 断连复用到死连接）
  io.HttpClient _createDedicatedHttpClient() {
    final client = io.HttpClient()
      ..idleTimeout = const Duration(seconds: 15)
      ..connectionTimeout = const Duration(seconds: 10)
      ..maxConnectionsPerHost = 12;
    try {
      if (Get.isRegistered<ConfigService>()) {
        final cfg = Get.find<ConfigService>();
        final useProxy = cfg[ConfigKey.USE_PROXY] as bool? ?? false;
        final proxyUrl = (cfg[ConfigKey.PROXY_URL] as String? ?? '').trim();
        if (useProxy && proxyUrl.isNotEmpty) {
          final parsed = AppProxyTunnel.parseAddress(proxyUrl);
          AppProxyTunnel(parsed.$1, parsed.$2).install(client);
        }
      }
    } catch (e) {
      LogUtils.w('配置多站点 HttpClient 代理失败: $e', _tag);
    }
    return client;
  }

  /// 获取设备真实系统 WebView User-Agent，确保与用户在可见验证页中获得的会话 Cookie 严格一致
  Future<String> resolveDeviceUserAgent() {
    if (_resolvedDeviceUa != null && _resolvedDeviceUa!.isNotEmpty) {
      return Future.value(_resolvedDeviceUa!);
    }
    return _deviceUaFuture ??= () async {
      if (_supportsSystemWebView) {
        try {
          final ua = await InAppWebViewController.getDefaultUserAgent();
          if (ua.isNotEmpty) {
            _resolvedDeviceUa = ua;
            return ua;
          }
        } catch (e) {
          LogUtils.w('读取系统 WebView UA 失败: $e', _tag);
        }
      }
      _resolvedDeviceUa = SiteCatalog.desktopChromeUa;
      return SiteCatalog.desktopChromeUa;
    }();
  }

  Future<void> initStorage() async {
    try {
      await GetStorage.init(_boxName);
      _box = GetStorage(_boxName);
      final savedHosts = _box?.read<List<dynamic>>(_verifiedHostsKey);
      if (savedHosts != null) {
        for (final h in savedHosts) {
          final s = h?.toString().trim().toLowerCase() ?? '';
          if (s.isNotEmpty) _verifiedWebViewHosts.add(s);
        }
      }
    } catch (e) {
      LogUtils.w('初始化 multisite_prefs 失败，将使用内存模式: $e', _tag);
    }
  }

  T? readPref<T>(String key) {
    if (_memoryPrefs.containsKey(key)) {
      final v = _memoryPrefs[key];
      if (v is T) return v;
    }
    try {
      final v = _box?.read(key);
      if (v is T) {
        _memoryPrefs[key] = v;
        return v;
      }
    } catch (_) {}
    return null;
  }

  Future<void> writePref(String key, dynamic value) async {
    _memoryPrefs[key] = value;
    try {
      await _box?.write(key, value);
    } catch (_) {}
  }

  Future<void> removePref(String key) async {
    _memoryPrefs.remove(key);
    try {
      await _box?.remove(key);
    } catch (_) {}
  }

  /// 清除指定主机的短时 GET 缓存（站点重新验证或手动刷新时调用）
  void clearResponseCacheForHost(String host) {
    final norm = _normalizeHost(host);
    if (norm.isEmpty) return;
    _getRespCache.removeWhere((k, _) => k.contains(norm));
  }

  /// 提前预热目标站点的 Android Conscrypt TLS 1.3 + HTTP/2 连接
  void preconnect(String url) {
    if (!_hasInjectedDio) {
      NativeHttpBridge.instance.preconnect(url);
    }
  }

  /// 标记某主机已由用户在可见页面完成会话确认，后续允许通过系统 Chromium 会话复用其 TLS 指纹与 Cookie
  Future<void> markHostWebViewVerified(String host) async {
    final normalized = _normalizeHost(host);
    if (normalized.isEmpty) return;
    clearResponseCacheForHost(normalized);
    _verifiedWebViewHosts.add(normalized);
    final root = _rootDomain(normalized);
    if (root.isNotEmpty) _verifiedWebViewHosts.add(root);
    try {
      await _box?.write(_verifiedHostsKey, _verifiedWebViewHosts.toList());
    } catch (_) {}
  }

  Future<void> clearHostWebViewVerified(String host) async {
    final normalized = _normalizeHost(host);
    if (normalized.isEmpty) return;
    _verifiedWebViewHosts.remove(normalized);
    final root = _rootDomain(normalized);
    if (root.isNotEmpty) _verifiedWebViewHosts.remove(root);
    try {
      await _box?.write(_verifiedHostsKey, _verifiedWebViewHosts.toList());
    } catch (_) {}
  }

  bool isHostWebViewVerified(String host) {
    final normalized = _normalizeHost(host);
    if (normalized.isEmpty) return false;
    if (_verifiedWebViewHosts.contains(normalized)) return true;
    final root = _rootDomain(normalized);
    return root.isNotEmpty && _verifiedWebViewHosts.contains(root);
  }

  /// 获取某站点当前生效的基础域名
  String activeBaseUrl(AppSiteId siteId) {
    final mem = _memoryMirrors[siteId];
    if (mem != null && mem.isNotEmpty) return _stripTrailingSlash(mem);
    final saved = _box?.read<String>('$_mirrorKeyPrefix${siteId.key}');
    if (saved != null && saved.isNotEmpty) {
      _memoryMirrors[siteId] = saved;
      return _stripTrailingSlash(saved);
    }
    return _stripTrailingSlash(siteId.def.baseUrl);
  }

  /// 切换并持久化站点镜像
  Future<void> setActiveMirror(AppSiteId siteId, String baseUrl) async {
    final clean = _stripTrailingSlash(baseUrl);
    _memoryMirrors[siteId] = clean;
    try {
      await _box?.write('$_mirrorKeyPrefix${siteId.key}', clean);
    } catch (_) {}
  }

  /// 读取某主机（及其根域）已保存的 Cookie 字符串
  String cookieForHost(String host, {AppSiteId? siteId}) {
    final normalizedHost = host.toLowerCase();
    final parts = <String, String>{};

    if (normalizedHost.endsWith('e-hentai.org') ||
        normalizedHost.endsWith('exhentai.org')) {
      parts['nw'] = '1';
    }

    final root = _rootDomain(normalizedHost);
    final candidates = <String>{
      normalizedHost,
      if (normalizedHost.startsWith('www.')) normalizedHost.substring(4),
      if (root.isNotEmpty) root,
      if (siteId == AppSiteId.exhentai) 'e-hentai.org',
      if (siteId == AppSiteId.ehentai) 'exhentai.org',
    };
    for (final h in candidates) {
      final raw =
          _memoryCookies[h] ?? _box?.read<String>('$_cookieKeyPrefix$h') ?? '';
      if (raw.isNotEmpty) {
        _mergeCookieString(parts, raw);
      }
    }

    if (parts.isEmpty) return '';
    return parts.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// 从系统 WebView CookieManager 读取并合并当前 URL 对应的用户会话 Cookie
  Future<String> _resolveCombinedCookie(Uri uri, AppSiteId siteId) async {
    final parts = <String, String>{};
    final stored = cookieForHost(uri.host, siteId: siteId);
    if (stored.isNotEmpty) _mergeCookieString(parts, stored);

    if (_supportsSystemWebView) {
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(uri.toString()),
        );
        if (cookies.isNotEmpty) {
          for (final c in cookies) {
            final name = c.name.trim();
            final val = c.value?.toString().trim() ?? '';
            if (name.isNotEmpty && val.isNotEmpty) {
              parts[name] = val;
            }
          }
        }
      } catch (_) {}
    }

    if (parts.isEmpty) return '';
    return parts.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// 保存主机 Cookie（与旧值按 key 合并，同时写入根域以便 www/子域共享）
  Future<void> saveCookiesForHost(String host, String cookieHeader) async {
    final h = _normalizeHost(host);
    if (h.isEmpty || cookieHeader.trim().isEmpty) return;
    final targets = <String>{h};
    final root = _rootDomain(h);
    if (root.isNotEmpty) targets.add(root);

    for (final target in targets) {
      final merged = <String, String>{};
      final existing =
          _memoryCookies[target] ??
          _box?.read<String>('$_cookieKeyPrefix$target') ??
          '';
      _mergeCookieString(merged, existing);
      _mergeCookieString(merged, cookieHeader);
      final combined = merged.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
      _memoryCookies[target] = combined;
      try {
        await _box?.write('$_cookieKeyPrefix$target', combined);
      } catch (_) {}
    }
  }

  Future<void> clearCookiesForHost(String host) async {
    final h = _normalizeHost(host);
    _memoryCookies.remove(h);
    try {
      await _box?.remove('$_cookieKeyPrefix$h');
    } catch (_) {}
  }

  bool hasExHentaiCookies() {
    final c = cookieForHost('exhentai.org', siteId: AppSiteId.exhentai);
    return c.contains('ipb_member_id=') && c.contains('ipb_pass_hash=');
  }

  /// 构造站点的图片/媒体请求头（带 Referer / 真实 UA / Cookie）
  Map<String, String> mediaHeadersFor(
    AppSiteId siteId, {
    String? referer,
    String? targetUrl,
  }) {
    final def = siteId.def;
    final ref = referer ?? def.mediaReferer ?? '${activeBaseUrl(siteId)}/';
    final ua =
        def.userAgent ?? _resolvedDeviceUa ?? SiteCatalog.desktopChromeUa;
    final headers = <String, String>{
      'User-Agent': ua,
      if (ref.isNotEmpty) 'Referer': ref,
    };
    final host = Uri.tryParse(targetUrl ?? ref)?.host ?? '';
    if (host.isNotEmpty) {
      final cookie = cookieForHost(host, siteId: siteId);
      if (cookie.isNotEmpty) {
        headers['Cookie'] = cookie;
      }
    }
    return headers;
  }

  Future<void> _waitForHostSlot(String host) async {
    final norm = _normalizeHost(host);
    final minMs = _hostMinIntervalMs[norm] ?? _hostMinIntervalMs[_rootDomain(norm)];
    if (minMs == null || minMs <= 0) return;

    final prev = _hostPaceTail[norm] ?? Future<void>.value();
    final gate = Completer<void>();
    _hostPaceTail[norm] = gate.future;
    try {
      await prev;
      final last = _hostLastRequestAt[norm];
      if (last != null) {
        final elapsed = DateTime.now().difference(last).inMilliseconds;
        if (elapsed < minMs) {
          await Future<void>.delayed(Duration(milliseconds: minMs - elapsed));
        }
      }
      _hostLastRequestAt[norm] = DateTime.now();
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
  }

  static Duration _computeRetryAfterDelay(String? retryAfterHeader, int retryIndex) {
    if (retryAfterHeader != null && retryAfterHeader.trim().isNotEmpty) {
      final secs = int.tryParse(retryAfterHeader.trim());
      if (secs != null && secs > 0) {
        return Duration(seconds: secs.clamp(1, 4));
      }
    }
    return retryIndex == 0
        ? const Duration(milliseconds: 1100)
        : const Duration(milliseconds: 2300);
  }

  static bool _isTransientConnectionError(Object error) {
    if (error is DioException) {
      if (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.connectionTimeout) {
        return true;
      }
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('connection closed before full header') ||
        msg.contains('connection reset') ||
        msg.contains('broken pipe') ||
        msg.contains('handshake') ||
        msg.contains('unexpected eof') ||
        msg.contains('socketexception');
  }

  /// 通用底层请求（Android 优先走 Conscrypt TLS 1.3 + HTTP/2，带每域防 429 节流、
  /// GET 并发去重、短时缓存、429 退避重试与断连自动恢复）
  Future<SiteHttpResponse> requestRaw(
    String url, {
    required AppSiteId siteId,
    String method = 'GET',
    Map<String, dynamic>? queryParameters,
    Object? data,
    String? contentType,
    Map<String, String>? extraHeaders,
    String? referer,
    bool followRedirects = true,
    bool includeDefaultReferer = false,
    bool isJson = false,
    bool bypassCache = false,
    Duration? receiveTimeout,
  }) async {
    final uri = queryParameters != null && queryParameters.isNotEmpty
        ? Uri.parse(url).replace(
            queryParameters: {
              ...Uri.parse(url).queryParameters,
              for (final e in queryParameters.entries)
                if (e.value != null) e.key: e.value.toString(),
            },
          )
        : Uri.parse(url);
    final upperMethod = method.toUpperCase();
    final cacheableGet =
        upperMethod == 'GET' &&
        data == null &&
        followRedirects &&
        !bypassCache &&
        (extraHeaders == null || extraHeaders.isEmpty);
    final cacheKey = '${siteId.key}|${isJson ? 'j' : 't'}|${uri.toString()}';

    if (cacheableGet) {
      final cached = _getRespCache[cacheKey];
      if (cached != null &&
          DateTime.now().difference(cached.cachedAt) <= _getCacheTtl) {
        return cached.resp;
      }
      final inflight = _inFlightGetRaw[cacheKey];
      if (inflight != null) {
        return inflight;
      }
    }

    final future = _executeRequestWithResilience(
      uri: uri,
      siteId: siteId,
      method: upperMethod,
      data: data,
      contentType: contentType,
      extraHeaders: extraHeaders,
      referer: referer,
      followRedirects: followRedirects,
      includeDefaultReferer: includeDefaultReferer,
      isJson: isJson,
      receiveTimeout: receiveTimeout,
    );

    if (cacheableGet) {
      _inFlightGetRaw[cacheKey] = future;
    }

    try {
      final resp = await future;
      if (cacheableGet &&
          resp.isOk &&
          resp.body.isNotEmpty &&
          !looksLikeChallengeBody(resp.body)) {
        _getRespCache.remove(cacheKey);
        _getRespCache[cacheKey] = (resp: resp, cachedAt: DateTime.now());
        while (_getRespCache.length > _maxCachedResponses) {
          _getRespCache.remove(_getRespCache.keys.first);
        }
      }
      return resp;
    } finally {
      if (cacheableGet) {
        _inFlightGetRaw.remove(cacheKey);
      }
    }
  }

  Future<SiteHttpResponse> _executeRequestWithResilience({
    required Uri uri,
    required AppSiteId siteId,
    required String method,
    Object? data,
    String? contentType,
    Map<String, String>? extraHeaders,
    String? referer,
    required bool followRedirects,
    required bool includeDefaultReferer,
    required bool isJson,
    Duration? receiveTimeout,
  }) async {
    final max429Retries = method == 'GET' ? 2 : 0;
    for (int rateAttempt = 0; rateAttempt <= max429Retries; rateAttempt++) {
      await _waitForHostSlot(uri.host);
      final headers = await _buildRequestHeaders(
        uri: uri,
        siteId: siteId,
        referer: referer,
        extraHeaders: extraHeaders,
        includeDefaultReferer: includeDefaultReferer,
        isJson: isJson,
      );

      final resp = await _executeSingleTransportAttempt(
        uri: uri,
        method: method,
        headers: headers,
        data: data,
        contentType: contentType,
        followRedirects: followRedirects,
        receiveTimeout: receiveTimeout,
      );

      if (resp.statusCode == 429 && rateAttempt < max429Retries) {
        final delay = _computeRetryAfterDelay(
          resp.header('retry-after'),
          rateAttempt,
        );
        LogUtils.w(
          '站点 ${siteId.key} (${uri.host}) 触发 HTTP 429，${delay.inMilliseconds}ms 后自动重试 (${rateAttempt + 1}/$max429Retries)',
          _tag,
        );
        await Future<void>.delayed(delay);
        continue;
      }
      return resp;
    }

    throw SiteAccessException(
      siteId: siteId,
      message: '${siteId.def.name} 请求过于频繁 (HTTP 429)，请稍候片刻重试',
      targetUrl: uri.toString(),
    );
  }

  Future<SiteHttpResponse> _executeSingleTransportAttempt({
    required Uri uri,
    required String method,
    required Map<String, String> headers,
    Object? data,
    String? contentType,
    required bool followRedirects,
    Duration? receiveTimeout,
  }) async {
    // 1. Android 原生 Conscrypt TLS 1.3 + HTTP/2 主引擎（免于 Dart BoringSSL HTTP/1.1 断连与误判黄盾）
    final canUseNative =
        !_hasInjectedDio &&
        NativeHttpBridge.instance.isSupported &&
        (data == null || data is String || data is List<int> || data is Map);
    if (canUseNative) {
      try {
        final nativeHeaders = Map<String, String>.from(headers);
        String? bodyStr;
        Uint8List? bodyBytes;
        if (data is String) {
          bodyStr = data;
        } else if (data is Uint8List) {
          bodyBytes = data;
        } else if (data is List<int>) {
          bodyBytes = Uint8List.fromList(data);
        } else if (data is Map) {
          if (contentType != null &&
              contentType.contains('x-www-form-urlencoded')) {
            bodyStr = data.entries
                .map(
                  (e) =>
                      '${Uri.encodeQueryComponent(e.key.toString())}=${Uri.encodeQueryComponent(e.value.toString())}',
                )
                .join('&');
          } else {
            bodyStr = jsonEncode(data);
          }
        }
        if (contentType != null && contentType.isNotEmpty) {
          nativeHeaders['Content-Type'] = contentType;
        }
        final res = await NativeHttpBridge.instance.request(
          url: uri.toString(),
          method: method,
          headers: nativeHeaders,
          body: bodyStr,
          bodyBytes: bodyBytes,
          followRedirects: followRedirects,
          timeout: receiveTimeout ?? const Duration(seconds: 22),
        );
        if (res != null) {
          _captureSetCookies(uri.host, res.setCookies);
          final finalHost = Uri.tryParse(res.finalUrl)?.host ?? '';
          if (finalHost.isNotEmpty && finalHost != uri.host) {
            _captureSetCookies(finalHost, res.setCookies);
          }
          return SiteHttpResponse(
            statusCode: res.statusCode,
            body: res.body,
            headers: res.headers,
            finalUrl: res.finalUrl.isNotEmpty ? res.finalUrl : uri.toString(),
          );
        }
      } catch (e) {
        LogUtils.w('NativeHttpBridge 请求异常，自动回退 Dart 重试 ($uri): $e', _tag);
      }
    }

    // 2. Dart Dio 路径（含瞬时断连 / Connection closed before full header 自动新连接重试）
    Object? lastErr;
    final maxConnRetries = (method == 'GET' || method == 'HEAD') ? 1 : 0;
    for (int attempt = 0; attempt <= maxConnRetries; attempt++) {
      try {
        final attemptHeaders = attempt > 0
            ? {...headers, 'Connection': 'close'}
            : headers;
        final resp = await _dio.request<String>(
          uri.toString(),
          data: data,
          options: Options(
            method: method,
            headers: attemptHeaders,
            contentType: contentType,
            responseType: ResponseType.plain,
            followRedirects: followRedirects,
            receiveTimeout: receiveTimeout,
            validateStatus: (status) => status != null && status < 600,
          ),
        );

        _captureSetCookies(uri.host, resp.headers['set-cookie']);

        final flatHeaders = <String, String>{};
        resp.headers.forEach((k, values) {
          if (values.isNotEmpty) {
            flatHeaders[k.toLowerCase()] = values.join(', ');
          }
        });

        return SiteHttpResponse(
          statusCode: resp.statusCode ?? 0,
          body: resp.data ?? '',
          headers: flatHeaders,
          finalUrl: resp.realUri.toString().isNotEmpty
              ? resp.realUri.toString()
              : uri.toString(),
        );
      } catch (e) {
        lastErr = e;
        if (attempt < maxConnRetries && _isTransientConnectionError(e)) {
          await Future<void>.delayed(const Duration(milliseconds: 220));
          continue;
        }
        rethrow;
      }
    }
    throw lastErr ?? io.HttpException('Request failed', uri: uri);
  }

  /// 发起 POST JSON 请求并返回原始响应（用于 Hanime.tv / SupJav / PicAcg / PornPics 等）
  Future<SiteHttpResponse> postJson(
    String url, {
    required AppSiteId siteId,
    required Object body,
    Map<String, dynamic>? queryParameters,
    Map<String, String>? extraHeaders,
    String? referer,
    bool followRedirects = true,
    Duration? receiveTimeout,
  }) {
    return requestRaw(
      url,
      siteId: siteId,
      method: 'POST',
      queryParameters: queryParameters,
      data: body is String ? body : jsonEncode(body),
      contentType: 'application/json; charset=UTF-8',
      extraHeaders: extraHeaders,
      referer: referer,
      followRedirects: followRedirects,
      isJson: true,
      receiveTimeout: receiveTimeout,
    );
  }

  /// 发起 GET 文本请求（HTML / JS / JSON 字符串）
  Future<String> getText(
    String url, {
    required AppSiteId siteId,
    Map<String, String>? extraHeaders,
    String? referer,
    bool detectChallenge = true,
    bool includeDefaultReferer = false,
    Duration? receiveTimeout,
  }) async {
    final uri = Uri.parse(url);

    // 若用户已在可见页面手动完成验证，直接复用系统 Chromium 会话（同一 TLS JA4 + CookieStore）
    if (_supportsSystemWebView &&
        detectChallenge &&
        isHostWebViewVerified(uri.host) &&
        siteId != AppSiteId.pica) {
      final wvResp = await _fetchViaVerifiedWebView(
        url: url,
        siteId: siteId,
        accept:
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      );
      if (wvResp != null) {
        if (detectChallenge) {
          _checkAccessIssues(
            siteId: siteId,
            url: url,
            status: wvResp.statusCode,
            body: wvResp.body,
            contentType: wvResp.header('content-type') ?? '',
            cfMitigated: wvResp.header('cf-mitigated'),
            clearVerifiedOnChallenge: true,
          );
        }
        if (wvResp.isOk && wvResp.body.isNotEmpty) {
          return wvResp.body;
        }
      }
    }

    final raw = await requestRaw(
      url,
      siteId: siteId,
      extraHeaders: extraHeaders,
      referer: referer,
      includeDefaultReferer: includeDefaultReferer,
      receiveTimeout: receiveTimeout,
    );

    final status = raw.statusCode;
    final body = raw.body;

    // 若因 TLS 指纹被拒 (403/503)，但系统 WebView 已保存该域有效会话 Cookie
    // （由用户先前手动确认获得），重试一次同源 Chromium fetch 复用已有凭证（绝不自动解盾）。
    if (detectChallenge &&
        (status == 403 || status == 503) &&
        _supportsSystemWebView &&
        siteId != AppSiteId.pica &&
        await _hasSystemWebViewClearanceCookie(uri)) {
      final wvResp = await _fetchViaVerifiedWebView(
        url: url,
        siteId: siteId,
        accept:
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      );
      if (wvResp != null && wvResp.isOk && !_looksLikeChallenge(wvResp.body)) {
        await markHostWebViewVerified(uri.host);
        return wvResp.body;
      }
    }

    if (detectChallenge) {
      _checkAccessIssues(
        siteId: siteId,
        url: url,
        status: status,
        body: body,
        contentType: raw.header('content-type') ?? '',
        cfMitigated: raw.header('cf-mitigated'),
      );
    }

    if (status == 429) {
      throw SiteAccessException(
        siteId: siteId,
        message: '${siteId.def.name} 请求过于频繁 (HTTP 429)，已自动限流，请稍候片刻重试',
        targetUrl: url,
      );
    }
    if (status >= 400) {
      throw SiteAccessException(
        siteId: siteId,
        message: status == 403 || status == 503
            ? '${siteId.def.name} 访问受限 (HTTP $status)，可点击「前往验证」完成站点确认或切换网络'
            : '请求失败 (HTTP $status)',
        isCloudflare: status == 403 || status == 503,
        targetUrl: url,
      );
    }
    return body;
  }

  /// 发起 GET JSON 请求
  Future<dynamic> getJson(
    String url, {
    required AppSiteId siteId,
    Map<String, dynamic>? queryParameters,
    Map<String, String>? extraHeaders,
    String? referer,
  }) async {
    final uri = queryParameters != null && queryParameters.isNotEmpty
        ? Uri.parse(url).replace(
            queryParameters: {
              ...Uri.parse(url).queryParameters,
              for (final e in queryParameters.entries)
                if (e.value != null) e.key: e.value.toString(),
            },
          )
        : Uri.parse(url);

    if (_supportsSystemWebView &&
        isHostWebViewVerified(uri.host) &&
        siteId != AppSiteId.pica) {
      final wvResp = await _fetchViaVerifiedWebView(
        url: uri.toString(),
        siteId: siteId,
        accept: 'application/json, text/plain, */*',
      );
      if (wvResp != null) {
        if (wvResp.isOk && wvResp.body.trim().isNotEmpty) {
          try {
            return jsonDecode(wvResp.body);
          } catch (_) {}
        }
        if (wvResp.statusCode == 403 ||
            wvResp.statusCode == 503 ||
            _looksLikeChallenge(wvResp.body)) {
          await clearHostWebViewVerified(uri.host);
          throw SiteAccessException(
            siteId: siteId,
            message: '${siteId.def.name} 会话验证已过期，请点击「前往验证」重新确认后返回',
            isCloudflare: true,
            targetUrl: activeBaseUrl(siteId),
          );
        }
      }
    }

    final raw = await requestRaw(
      uri.toString(),
      siteId: siteId,
      extraHeaders: extraHeaders,
      referer: referer,
      isJson: true,
    );

    final status = raw.statusCode;
    if ((status == 403 || status == 503) &&
        _supportsSystemWebView &&
        siteId != AppSiteId.pica &&
        await _hasSystemWebViewClearanceCookie(uri)) {
      final wvResp = await _fetchViaVerifiedWebView(
        url: uri.toString(),
        siteId: siteId,
        accept: 'application/json, text/plain, */*',
      );
      if (wvResp != null && wvResp.isOk && wvResp.body.trim().isNotEmpty) {
        try {
          final parsed = jsonDecode(wvResp.body);
          await markHostWebViewVerified(uri.host);
          return parsed;
        } catch (_) {}
      }
    }

    if (status == 429) {
      throw SiteAccessException(
        siteId: siteId,
        message: '${siteId.def.name} 接口请求过于频繁 (HTTP 429)，请稍候片刻重试',
        targetUrl: uri.toString(),
      );
    }

    if (status == 403 || status == 503) {
      final isApiPath =
          uri.path.startsWith('/api/') || uri.path.startsWith('/wp-json/');
      throw SiteAccessException(
        siteId: siteId,
        message: '访问受限 (HTTP $status)，可点击「前往验证」完成站点人机验证或切换网络',
        isCloudflare: true,
        targetUrl: isApiPath ? activeBaseUrl(siteId) : uri.toString(),
      );
    }
    if (status >= 400) {
      throw SiteAccessException(
        siteId: siteId,
        message: '接口请求失败 (HTTP $status)',
        targetUrl: uri.toString(),
      );
    }
    return jsonDecode(raw.body);
  }

  /// 发起 GET 二进制请求（支持 Range 分片，用于 Hitomi .nozomi）
  Future<Uint8List> getBytes(
    String url, {
    required AppSiteId siteId,
    Map<String, String>? extraHeaders,
    String? referer,
    String? rangeHeader,
  }) async {
    final uri = Uri.parse(url);
    final headers = await _buildRequestHeaders(
      uri: uri,
      siteId: siteId,
      referer: referer,
      extraHeaders: {
        if (rangeHeader != null && rangeHeader.isNotEmpty) 'Range': rangeHeader,
        ...?extraHeaders,
      },
      includeDefaultReferer: true,
    );

    if (!_hasInjectedDio && NativeHttpBridge.instance.isSupported) {
      try {
        final nativeRes = await NativeHttpBridge.instance.request(
          url: url,
          method: 'GET',
          headers: headers,
          binary: true,
        );
        if (nativeRes != null &&
            nativeRes.statusCode >= 200 &&
            nativeRes.statusCode < 400 &&
            nativeRes.bytes != null) {
          return nativeRes.bytes!;
        }
      } catch (_) {}
    }

    final resp = await _dio.get<List<int>>(
      url,
      options: Options(
        headers: headers,
        responseType: ResponseType.bytes,
      ),
    );
    final status = resp.statusCode ?? 0;
    if (status >= 400 || resp.data == null) {
      throw SiteAccessException(
        siteId: siteId,
        message: '二进制资源请求失败 (HTTP $status)',
        targetUrl: url,
      );
    }
    return Uint8List.fromList(resp.data!);
  }

  /// 带多镜像自动故障转移的 GET 文本请求（用于 MissAV / Jable 等多镜像站点）
  Future<({String body, String baseUrl})> getTextWithMirrorFallback({
    required AppSiteId siteId,
    required String pathAndQuery,
    Map<String, String>? extraHeaders,
    bool autoPersistWorkingMirror = true,
  }) async {
    final active = activeBaseUrl(siteId);
    final candidates = <String>[
      active,
      ...siteId.def.mirrors
          .map(_stripTrailingSlash)
          .where((m) => m != active),
    ];

    Object? lastError;
    for (final base in candidates) {
      final url =
          pathAndQuery.startsWith('http') ? pathAndQuery : '$base$pathAndQuery';
      try {
        final body = await getText(
          url,
          siteId: siteId,
          extraHeaders: extraHeaders,
          receiveTimeout: candidates.length > 1
              ? const Duration(seconds: 10)
              : null,
        );
        if (autoPersistWorkingMirror && base != active) {
          await setActiveMirror(siteId, base);
        }
        return (body: body, baseUrl: base);
      } catch (e) {
        lastError = e;
        LogUtils.w('站点 ${siteId.key} 镜像 $base 请求失败，尝试下一个: $e', _tag);
      }
    }

    if (lastError is SiteAccessException) {
      throw lastError;
    }
    throw SiteAccessException(
      siteId: siteId,
      message: '所有镜像均无法连接，请检查网络/代理或在右上角切换镜像',
      targetUrl: '$active$pathAndQuery',
    );
  }

  Future<bool> _hasSystemWebViewClearanceCookie(Uri uri) async {
    if (!_supportsSystemWebView) return false;
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(uri.toString()),
      );
      return cookies.any(
        (c) =>
            c.name == 'cf_clearance' ||
            c.name == 'av' ||
            c.name == 'age_pass' ||
            c.name == '__cf_bm',
      );
    } catch (_) {
      return false;
    }
  }

  /// 使用用户已在可见验证页中亲自确认的系统 WebView 会话执行单次同源 fetch。
  /// 不执行任何点击、等待或验证求解逻辑；若目标返回验证页立即交由上层提示用户前往可见验证页确认。
  Future<SiteHttpResponse?> _fetchViaVerifiedWebView({
    required String url,
    required AppSiteId siteId,
    required String accept,
  }) {
    final completer = Completer<SiteHttpResponse?>();
    _sessionQueue = _sessionQueue
        .catchError((_) {})
        .then((_) async {
          try {
            final res = await _runSerializedWebViewFetch(
              url: url,
              accept: accept,
            );
            if (!completer.isCompleted) completer.complete(res);
          } catch (e) {
            LogUtils.w('已验证 WebView 会话请求回退普通客户端: $e', _tag);
            if (!completer.isCompleted) completer.complete(null);
          }
        });
    return completer.future;
  }

  Future<SiteHttpResponse?> _runSerializedWebViewFetch({
    required String url,
    required String accept,
  }) async {
    final uri = Uri.parse(url);
    final origin = '${uri.scheme}://${uri.host}';
    final controller = await _ensureSessionWebViewOnOrigin(origin);
    if (controller == null) return null;

    final result = await controller
        .callAsyncJavaScript(
          functionBody: '''
            try {
              let reqUrl = targetUrl;
              try {
                const u = new URL(targetUrl);
                const loc = new URL(window.location.href);
                if (u.hostname.replace(/^www\\./, '') === loc.hostname.replace(/^www\\./, '')) {
                  reqUrl = u.pathname + u.search;
                }
              } catch (_) {}
              const resp = await fetch(reqUrl, {
                method: 'GET',
                credentials: 'include',
                redirect: 'follow',
                headers: { 'Accept': acceptHeader }
              });
              const text = await resp.text();
              return {
                status: resp.status,
                body: text,
                url: resp.url || targetUrl,
                contentType: resp.headers.get('content-type') || '',
                cfMitigated: resp.headers.get('cf-mitigated') || ''
              };
            } catch (e) {
              return { error: String(e) };
            }
          ''',
          arguments: {'targetUrl': url, 'acceptHeader': accept},
        )
        .timeout(const Duration(seconds: 18), onTimeout: () => null);

    final val = result?.value;
    if (val is! Map || val['error'] != null) return null;
    final status = (val['status'] as num?)?.toInt() ?? 0;
    final body = val['body']?.toString() ?? '';
    final finalUrl = val['url']?.toString() ?? url;
    final headers = <String, String>{};
    final ct = val['contentType']?.toString() ?? '';
    if (ct.isNotEmpty) headers['content-type'] = ct;
    final cf = val['cfMitigated']?.toString() ?? '';
    if (cf.isNotEmpty) headers['cf-mitigated'] = cf;

    return SiteHttpResponse(
      statusCode: status,
      body: body,
      headers: headers,
      finalUrl: finalUrl,
    );
  }

  /// 判断给定 URL 是否属于待解析的嵌入式视频播放器页（如 cossora.stream/embed/...）
  static bool isVideoEmbedUrl(String url) {
    final lower = url.toLowerCase();
    if (!lower.startsWith('http')) return false;
    if (RegExp(r'\.(?:m3u8|mp4|webm|mkv|mov)(?:\?|$)').hasMatch(lower)) {
      return false;
    }
    return lower.contains('cossora.stream') ||
        lower.contains('/embed/') ||
        lower.contains('/e/') ||
        lower.contains('d000d.') ||
        lower.contains('ds2play') ||
        lower.contains('streamtape') ||
        lower.contains('filemoon') ||
        lower.contains('mixdrop') ||
        lower.contains('vidhide') ||
        lower.contains('voe.sx') ||
        lower.contains('dood');
  }

  /// 从内嵌视频播放器页（如 CosplayTele 的 cossora.stream）解析真实可播 .m3u8 / .mp4 直链：
  /// 1. 优先静态提取（毫秒级，内置 cossora.stream AES-256-CBC 直接解密）
  /// 2. 遇到混淆 JS（非 AES 直解播放器）时，在屏蔽广告的轻量无头 WebView 中捕获播放器拉流地址
  Future<({String streamUrl, Map<String, String> headers})?>
  resolveVideoEmbedUrl({
    required String embedUrl,
    required AppSiteId siteId,
    String? referer,
  }) async {
    final cached = _embedStreamCache[embedUrl];
    if (cached != null &&
        DateTime.now().difference(cached.at) < const Duration(minutes: 30)) {
      return (streamUrl: cached.streamUrl, headers: cached.headers);
    }
    final existing = _embedInFlight[embedUrl];
    if (existing != null) return existing;

    final future = () async {
      // 1. 静态快通道
      try {
        final raw = await requestRaw(
          embedUrl,
          siteId: siteId,
          referer: referer ?? activeBaseUrl(siteId),
          receiveTimeout: const Duration(seconds: 12),
        );
        if (raw.isOk && raw.body.isNotEmpty) {
          final direct = await WordPressPhotoAdapter.extractCossoraM3u8(
            raw.body,
            baseUrl: embedUrl,
          );
          if (direct != null && direct.isNotEmpty) {
            final origin = Uri.tryParse(embedUrl)?.origin ?? embedUrl;
            final hdrs = {
              ...mediaHeadersFor(siteId, referer: '$origin/'),
              'Origin': origin,
            };
            _embedStreamCache[embedUrl] = (
              streamUrl: direct,
              headers: hdrs,
              at: DateTime.now(),
            );
            return (streamUrl: direct, headers: hdrs);
          }
        }
      } catch (_) {}

      // 2. 无头播放器流嗅探（专解 cossora.stream 等混淆 JS 播放器，严禁涉及任何验证/绕盾）
      if (!_supportsSystemWebView) return null;
      final sniffed = await _sniffStreamFromEmbedWebView(
        embedUrl: embedUrl,
        referer: referer ?? '${activeBaseUrl(siteId)}/',
      );
      if (sniffed != null && sniffed.isNotEmpty) {
        final origin = Uri.tryParse(embedUrl)?.origin ?? embedUrl;
        final hdrs = {
          ...mediaHeadersFor(siteId, referer: '$origin/'),
          'Origin': origin,
        };
        _embedStreamCache[embedUrl] = (
          streamUrl: sniffed,
          headers: hdrs,
          at: DateTime.now(),
        );
        return (streamUrl: sniffed, headers: hdrs);
      }
      return null;
    }();

    _embedInFlight[embedUrl] = future;
    try {
      return await future;
    } finally {
      _embedInFlight.remove(embedUrl);
    }
  }

  static bool _isPlayableStreamUrl(String raw) {
    final lower = raw.trim().toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    if (lower.contains('no_video') ||
        lower.contains('anti-addblock') ||
        lower.contains('analytics') ||
        lower.contains('doubleclick')) {
      return false;
    }
    return RegExp(
      r'\.(?:m3u8|mp4|webm)(?:\?|$|#)|/hls/|/manifest\.m3u8|master\.m3u8|playlist\.m3u8',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  Future<String?> _sniffStreamFromEmbedWebView({
    required String embedUrl,
    required String referer,
  }) async {
    final found = Completer<String?>();
    HeadlessInAppWebView? headless;
    InAppWebViewController? ctrl;
    Timer? pollTimer;

    void reportHit(String candidate) {
      if (found.isCompleted) return;
      final clean = candidate.trim();
      if (_isPlayableStreamUrl(clean)) {
        found.complete(clean);
      }
    }

    const hookScript = '''
      (function() {
        if (window.__iwaraMediaHooked) return;
        window.__iwaraMediaHooked = true;
        function notify(u) {
          try {
            if (typeof u === 'string' && u.length > 10 && /\\.(m3u8|mp4|webm)(\\?|#|\$)|master\\.m3u8|playlist\\.m3u8/i.test(u)) {
              window.flutter_inappwebview && window.flutter_inappwebview.callHandler('onEmbedMediaUrl', u);
            }
          } catch (_) {}
        }
        try {
          const origFetch = window.fetch;
          if (origFetch) {
            window.fetch = function(input) {
              try {
                const u = typeof input === 'string' ? input : (input && input.url);
                if (u) notify(u);
              } catch (_) {}
              return origFetch.apply(this, arguments);
            };
          }
        } catch (_) {}
        try {
          const origOpen = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function(m, url) {
            try { if (url) notify(String(url)); } catch (_) {}
            return origOpen.apply(this, arguments);
          };
        } catch (_) {}
        try {
          const desc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
          if (desc && desc.set) {
            Object.defineProperty(HTMLMediaElement.prototype, 'src', {
              set: function(v) { notify(String(v)); return desc.set.call(this, v); },
              get: desc.get
            });
          }
        } catch (_) {}
        // 拦截 jwplayer().setup(cfg) 直接拿到解密后的 m3u8 / mp4 地址
        let _jwp;
        try {
          Object.defineProperty(window, 'jwplayer', {
            configurable: true,
            get: function() { return _jwp; },
            set: function(fn) {
              if (typeof fn === 'function') {
                const wrapped = function() {
                  const inst = fn.apply(this, arguments);
                  if (inst && typeof inst.setup === 'function' && !inst.__iwaraHooked) {
                    inst.__iwaraHooked = true;
                    const origSetup = inst.setup.bind(inst);
                    inst.setup = function(cfg) {
                      try {
                        if (cfg) {
                          if (cfg.file) notify(cfg.file);
                          if (Array.isArray(cfg.sources)) cfg.sources.forEach(s => s && s.file && notify(s.file));
                          if (Array.isArray(cfg.playlist)) {
                            cfg.playlist.forEach(p => {
                              if (p && p.file) notify(p.file);
                              if (p && Array.isArray(p.sources)) p.sources.forEach(s => s && s.file && notify(s.file));
                            });
                          }
                        }
                      } catch (_) {}
                      return origSetup(cfg);
                    };
                  }
                  return inst;
                };
                Object.assign(wrapped, fn);
                _jwp = wrapped;
              } else {
                _jwp = fn;
              }
            }
          });
        } catch (_) {}
      })();
    ''';

    try {
      headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(
          url: WebUri(embedUrl),
          headers: {'Referer': referer},
        ),
        initialUserScripts: UnmodifiableListView([
          UserScript(
            source: hookScript,
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          ),
        ]),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          databaseEnabled: true,
          thirdPartyCookiesEnabled: true,
          blockNetworkImage: true,
          loadsImagesAutomatically: false,
          mediaPlaybackRequiresUserGesture: false,
          mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        ),
        onWebViewCreated: (c) {
          ctrl = c;
          c.addJavaScriptHandler(
            handlerName: 'onEmbedMediaUrl',
            callback: (args) {
              if (args.isNotEmpty) {
                reportHit(args.first.toString());
              }
              return null;
            },
          );
        },
        shouldInterceptRequest: (c, req) async {
          final reqUrl = req.url.toString();
          if (_isPlayableStreamUrl(reqUrl)) {
            reportHit(reqUrl);
            // 已拿到直链，直接返回 204 避免在 WebView 内白耗视频流量
            return WebResourceResponse(
              contentType: 'text/plain',
              contentEncoding: 'utf-8',
              statusCode: 204,
              reasonPhrase: 'Captured',
              data: Uint8List(0),
            );
          }
          if (_shouldBlockInHeadless(reqUrl)) {
            return WebResourceResponse(
              contentType: 'text/plain',
              contentEncoding: 'utf-8',
              statusCode: 204,
              reasonPhrase: 'Blocked',
              data: Uint8List(0),
            );
          }
          return null;
        },
      );

      await headless.run();

      pollTimer = Timer.periodic(const Duration(milliseconds: 900), (_) async {
        if (found.isCompleted || ctrl == null) return;
        try {
          final jsRes = await ctrl!.evaluateJavascript(
            source: '''
              (function() {
                try {
                  if (typeof jwplayer === 'function') {
                    const p = jwplayer();
                    const pl = p && p.getPlaylist && p.getPlaylist();
                    if (pl && pl.length) {
                      if (pl[0].file) return pl[0].file;
                      if (pl[0].sources && pl[0].sources[0] && pl[0].sources[0].file) return pl[0].sources[0].file;
                    }
                  }
                } catch (_) {}
                try {
                  const v = document.querySelector('video');
                  if (v && (v.currentSrc || v.src)) return v.currentSrc || v.src;
                  const s = document.querySelector('video source[src]');
                  if (s && s.src) return s.src;
                } catch (_) {}
                return '';
              })();
            ''',
          );
          final hit = jsRes?.toString().trim() ?? '';
          if (hit.isNotEmpty) reportHit(hit);
        } catch (_) {}
      });

      return await found.future.timeout(
        const Duration(seconds: 9),
        onTimeout: () => null,
      );
    } catch (e) {
      LogUtils.w('内嵌视频播放器嗅探失败 ($embedUrl): $e', _tag);
      return null;
    } finally {
      pollTimer?.cancel();
      try {
        await headless?.dispose();
      } catch (_) {}
    }
  }

  static bool _shouldBlockInHeadless(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('challenges.cloudflare.com') ||
        lower.contains('/cdn-cgi/') ||
        lower.contains('jwplayer') ||
        lower.contains('crypto-js')) {
      return false;
    }
    for (final host in blockedAdHosts) {
      if (lower.contains(host)) return true;
    }
    if (_blockedStaticExt.hasMatch(lower)) return true;
    return false;
  }

  Future<InAppWebViewController?> _ensureSessionWebViewOnOrigin(
    String origin,
  ) async {
    if (_sessionWebView == null) {
      final ready = Completer<InAppWebViewController?>();
      final headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(url: WebUri('$origin/')),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          databaseEnabled: true,
          thirdPartyCookiesEnabled: true,
          cacheEnabled: true,
          mediaPlaybackRequiresUserGesture: true,
          blockNetworkImage: true,
          loadsImagesAutomatically: false,
        ),
        shouldInterceptRequest: (c, req) async {
          if (_shouldBlockInHeadless(req.url.toString())) {
            return WebResourceResponse(
              contentType: 'text/plain',
              contentEncoding: 'utf-8',
              statusCode: 204,
              reasonPhrase: 'Blocked',
              data: Uint8List(0),
            );
          }
          return null;
        },
        onWebViewCreated: (c) {
          _sessionWebController = c;
        },
        onLoadStop: (c, u) {
          final loadedUri = Uri.tryParse(u?.toString() ?? '');
          if (loadedUri != null && loadedUri.host.isNotEmpty) {
            _sessionWebOrigin = '${loadedUri.scheme}://${loadedUri.host}';
          } else {
            _sessionWebOrigin = origin;
          }
          if (!ready.isCompleted) ready.complete(c);
          final nav = _sessionNavCompleter;
          if (nav != null && !nav.isCompleted) nav.complete();
        },
        onReceivedError: (c, req, err) {
          if (req.isForMainFrame == true) {
            if (!ready.isCompleted) ready.complete(_sessionWebController);
            final nav = _sessionNavCompleter;
            if (nav != null && !nav.isCompleted) nav.complete();
          }
        },
      );
      _sessionWebView = headless;
      await headless.run();
      return ready.future.timeout(
        const Duration(seconds: 9),
        onTimeout: () => _sessionWebController,
      );
    }

    final controller = _sessionWebController;
    if (controller == null) return null;
    final targetHost = (Uri.tryParse(origin)?.host ?? '').toLowerCase();
    final curHost = (Uri.tryParse(_sessionWebOrigin)?.host ?? '').toLowerCase();
    if (curHost != targetHost) {
      final nav = Completer<void>();
      _sessionNavCompleter = nav;
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri('$origin/')));
      await nav.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () {},
      );
      if (_sessionNavCompleter == nav) _sessionNavCompleter = null;
    }
    return controller;
  }

  Future<Map<String, String>> _buildRequestHeaders({
    required Uri uri,
    required AppSiteId siteId,
    String? referer,
    Map<String, String>? extraHeaders,
    bool includeDefaultReferer = false,
    bool isJson = false,
  }) async {
    final def = siteId.def;
    final ua = def.userAgent ?? await resolveDeviceUserAgent();
    final headers = <String, String>{
      'User-Agent': ua,
      'Accept': isJson
          ? 'application/json, text/plain, */*'
          : 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7',
      if (!isJson) ...{
        'Upgrade-Insecure-Requests': '1',
        'Sec-Fetch-Dest': 'document',
        'Sec-Fetch-Mode': 'navigate',
        'Sec-Fetch-Site': referer != null ? 'same-origin' : 'none',
        'Sec-Fetch-User': '?1',
      } else ...{
        'Sec-Fetch-Dest': 'empty',
        'Sec-Fetch-Mode': 'cors',
        'Sec-Fetch-Site': 'same-origin',
      },
    };
    final effectiveRef =
        referer ?? (includeDefaultReferer ? def.mediaReferer : null);
    if (effectiveRef != null && effectiveRef.isNotEmpty) {
      headers['Referer'] = effectiveRef;
    }
    final cookie = await _resolveCombinedCookie(uri, siteId);
    if (cookie.isNotEmpty) {
      headers['Cookie'] = cookie;
    }
    if (extraHeaders != null) {
      headers.addAll(extraHeaders);
    }
    return headers;
  }

  void _captureSetCookies(String host, List<String>? setCookies) {
    if (setCookies == null || setCookies.isEmpty) return;
    final pairs = <String>[];
    for (final line in setCookies) {
      final first = line.split(';').first.trim();
      if (first.contains('=')) {
        pairs.add(first);
      }
    }
    if (pairs.isNotEmpty) {
      saveCookiesForHost(host, pairs.join('; '));
    }
  }

  static bool looksLikeChallengeBody(String body) => _looksLikeChallenge(body);

  static bool _looksLikeChallenge(String body) {
    final lower = body.length > 6000
        ? body.substring(0, 6000).toLowerCase()
        : body.toLowerCase();
    return lower.contains('_cf_chl_opt') ||
        lower.contains('just a moment') ||
        lower.contains('cf-browser-verification') ||
        lower.contains('challenge-platform') ||
        lower.contains('cf-turnstile') ||
        lower.contains('attention required') ||
        body.contains('请稍候') ||
        body.contains('驗證您是人類') ||
        body.contains('验证您是真人');
  }

  void _checkAccessIssues({
    required AppSiteId siteId,
    required String url,
    required int status,
    required String body,
    required String contentType,
    String? cfMitigated,
    bool clearVerifiedOnChallenge = false,
  }) {
    if (siteId == AppSiteId.exhentai &&
        (contentType.startsWith('image/') ||
            body.isEmpty ||
            (body.length < 400 && !body.contains('<html')))) {
      throw SiteAccessException(
        siteId: siteId,
        message: 'ExHentai 需要已授权账号的 Cookie，请点击右上角登录/配置 Cookie',
        requiresAuth: true,
        targetUrl: 'https://forums.e-hentai.org/index.php?act=Login',
      );
    }

    final hasCfHeader = (cfMitigated ?? '').toLowerCase().contains('challenge');
    final hasCfBody = _looksLikeChallenge(body);

    if (hasCfHeader || ((status == 403 || status == 503) && hasCfBody)) {
      if (clearVerifiedOnChallenge) {
        final host = Uri.tryParse(url)?.host ?? '';
        if (host.isNotEmpty) {
          unawaited(clearHostWebViewVerified(host));
        }
      }
      throw SiteAccessException(
        siteId: siteId,
        message: '${siteId.def.name} 需要完成人机验证，请点击「前往验证」在页面中手动确认后返回',
        isCloudflare: true,
        targetUrl: url,
      );
    }
  }

  static String _normalizeHost(String host) =>
      host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

  static String _rootDomain(String host) {
    final parts = host.split('.');
    if (parts.length <= 2) return host;
    return parts.sublist(parts.length - 2).join('.');
  }

  static void _mergeCookieString(Map<String, String> target, String raw) {
    for (final segment in raw.split(';')) {
      final trimmed = segment.trim();
      if (trimmed.isEmpty) continue;
      final idx = trimmed.indexOf('=');
      if (idx <= 0) continue;
      final k = trimmed.substring(0, idx).trim();
      final v = trimmed.substring(idx + 1).trim();
      if (k.isNotEmpty) {
        target[k] = v;
      }
    }
  }

  static String _stripTrailingSlash(String url) {
    return url.endsWith('/') ? url.substring(0, url.length - 1) : url;
  }
}
