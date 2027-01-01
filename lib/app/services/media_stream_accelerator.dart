import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:i_iwara/utils/proxy/app_proxy_tunnel.dart';

/// 持续流式视频播放加速器（无分片切割、零首字节等待）。
///
/// 架构策略：
/// - **Android 端**（主路径）：桥接原生 [NativeVideoProxy]（基于 AOSP 内置 Conscrypt TLS 1.3
///   + HTTP/2 + Keep-Alive 连接池 + 2 MB 边下边吐头部预热），彻底解决 libmpv/FFmpeg（mbedTLS +
///   HTTP/1.1 + 无连接池）在 Iwara 高 TTFB 源站节点上起播转圈久的问题。
/// - **非 Android / 单元测试**：使用单条连续流回环透传（收到上游数据立即逐包转发，无分片边界等待），
///   任何握手/非 2xx 错误在写出响应头前返回 302 透明回退直连，绝不破坏播放。
/// - **重叠预热**：拿到视频直链的瞬间即可调用 [prewarmUrl]，提前发起上游 TLS 握手与头部拉取；
///   随后 `resetVideoInfo()` 调用 [wrapUrl] 时直接复用同一条正在预热的回环地址，零重复建链。
class MediaStreamAccelerator {
  MediaStreamAccelerator._();

  static final MediaStreamAccelerator instance = MediaStreamAccelerator._();

  static const String _tag = 'MediaStreamAccelerator';
  static const MethodChannel _nativeChannel = MethodChannel(
    'i_iwara/native_video_proxy',
  );
  static const int _maxSessions = 8;
  static const int _maxPrewarmEntries = 2;
  static const Duration _prewarmTtl = Duration(seconds: 30);

  final String _token = _generateToken();
  final LinkedHashMap<String, _ContinuousSession> _sessions =
      LinkedHashMap<String, _ContinuousSession>();
  final Set<String> _nativeProxyUrls = <String>{};
  final LinkedHashMap<String, _PrewarmEntry> _prewarmedEntries =
      LinkedHashMap<String, _PrewarmEntry>();

  HttpServer? _server;
  Future<void>? _startFuture;
  int _sessionSeq = 0;

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  static String _generateToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(12, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _normalizeUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    return trimmed;
  }

  /// 是否适合通过本机持续流代理加速（仅在线直链视频；跳过本地文件、回环地址与 HLS/DASH）
  static bool canAccelerate(String url) {
    final normalized = _normalizeUrl(url);
    final uri = Uri.tryParse(normalized);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty ||
        host == '127.0.0.1' ||
        host == 'localhost' ||
        host == '::1') {
      return false;
    }
    final pathLower = uri.path.toLowerCase();
    if (pathLower.endsWith('.m3u8') ||
        pathLower.endsWith('.mpd') ||
        pathLower.endsWith('.ts')) {
      return false;
    }
    return true;
  }

  bool isProxyUrl(String url) {
    if (_nativeProxyUrls.contains(url)) return true;
    final p = _server?.port;
    if (p == null) return false;
    return url.startsWith('http://127.0.0.1:$p/$_token/');
  }

  Future<void> ensureStarted() {
    if (_server != null) return Future.value();
    return _startFuture ??= _start().whenComplete(() => _startFuture = null);
  }

  Future<void> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    server.listen(
      _handleRequest,
      onError: (Object e) {
        LogUtils.w('回环视频流代理异常: $e', _tag);
      },
    );
    _server = server;
    LogUtils.i('Dart 持续流视频代理已启动: 127.0.0.1:${server.port}', _tag);
  }

  /// 应用启动后提前绑定 Android 原生回环 ServerSocket，避免首次点播等待端口初始化
  void warmUpNativeProxy() {
    if (!Platform.isAndroid) return;
    unawaited(_nativeChannel.invokeMethod<void>('warmServer').catchError((_) {}));
  }

  /// 后台静默预取指定直链的前 [maxBytes]（默认 768 KB，覆盖 ftyp + moov + 首 2.5–5 秒），
  /// 严格单线程串行执行，读完 EOF 后把热乎的 TLS 1.3 / HTTP/2 连接归还 AOSP Keep-Alive 连接池。
  void prefetchHead({
    required String url,
    Map<String, String>? headers,
    int maxBytes = 768 * 1024,
    bool turboMode = true,
  }) {
    final normalized = _normalizeUrl(url);
    if (!Platform.isAndroid || !canAccelerate(normalized)) return;
    unawaited(
      _nativeChannel
          .invokeMethod<void>('prefetchHead', <String, dynamic>{
            'url': normalized,
            'headers': headers ?? const <String, String>{},
            'maxBytes': maxBytes,
            'turbo': turboMode,
          })
          .catchError((_) {}),
    );
  }

  /// 对次优可见视频节点仅发 1 字节 Range 预热连接（零视频流量），提前完成 DNS + TLS 1.3 握手。
  void preconnectUrl({
    required String url,
    Map<String, String>? headers,
  }) {
    final normalized = _normalizeUrl(url);
    if (!Platform.isAndroid || !canAccelerate(normalized)) return;
    unawaited(
      _nativeChannel
          .invokeMethod<void>('preconnect', <String, dynamic>{
            'url': normalized,
            'headers': headers ?? const <String, String>{},
          })
          .catchError((_) {}),
    );
  }

  /// 取消除 [keepUrl] 外的在途背景预取，把全部带宽让给当前正在起播的视频。
  void cancelBackgroundPrefetches({String? keepUrl}) {
    if (!Platform.isAndroid) return;
    final normalized =
        keepUrl != null && keepUrl.isNotEmpty ? _normalizeUrl(keepUrl) : null;
    unawaited(
      _nativeChannel
          .invokeMethod<void>('cancelPrefetches', <String, dynamic>{
            'keepUrl': ?normalized,
          })
          .catchError((_) {}),
    );
  }

  /// 拿到在线视频直链后立即提前建链并预热头部（与播放器初始化重叠，不阻塞调用方）。
  /// 随后 [wrapUrl] 收到同一个直链时会直接接管这条预热中的代理地址。
  /// [turboMode] 仅 Iwara 启用（同分片热节点竞速 + 3×256KB 并行冷启）；Hanime1 等外部流保持 false 原样单流。
  void prewarmUrl({
    required String url,
    Map<String, String>? headers,
    bool allowLoopbackForTest = false,
    bool turboMode = false,
  }) {
    final normalized = _normalizeUrl(url);
    if (!allowLoopbackForTest && !canAccelerate(normalized)) return;

    final existing = _prewarmedEntries[normalized];
    if (existing != null &&
        DateTime.now().difference(existing.createdAt) < _prewarmTtl) {
      return;
    }
    if (existing != null) {
      _prewarmedEntries.remove(normalized);
      unawaited(existing.future.then(releaseProxyUrl).catchError((_) {}));
    }

    // 限制同时在途预热条数，避免快速连点浪费流量
    while (_prewarmedEntries.length >= _maxPrewarmEntries) {
      final oldestKey = _prewarmedEntries.keys.first;
      final evicted = _prewarmedEntries.remove(oldestKey);
      if (evicted != null) {
        unawaited(evicted.future.then(releaseProxyUrl).catchError((_) {}));
      }
    }

    final future = _createProxySession(
      url: normalized,
      headers: headers,
      allowLoopbackForTest: allowLoopbackForTest,
      prewarm: true,
      turboMode: turboMode,
    );
    _prewarmedEntries[normalized] = _PrewarmEntry(
      future: future,
      createdAt: DateTime.now(),
    );
  }

  /// 放弃某个尚未消费的预热会话（例如查库发现本地已有完整下载文件时立即止损）
  void releasePrewarmForUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return;
    final normalized = _normalizeUrl(rawUrl);
    final entry = _prewarmedEntries.remove(normalized);
    if (entry != null) {
      unawaited(entry.future.then(releaseProxyUrl).catchError((_) {}));
    }
  }

  /// 注册一个在线视频直链，返回交给 mpv 播放的本机回环加速地址；不可加速时原样返回。
  /// 若此前调用过 [prewarmUrl]，直接复用已建立好的预热会话。
  Future<String> wrapUrl({
    required String url,
    Map<String, String>? headers,
    bool allowLoopbackForTest = false,
    bool prewarm = true,
    bool turboMode = false,
  }) async {
    final normalized = _normalizeUrl(url);
    if (!allowLoopbackForTest && !canAccelerate(normalized)) return url;

    final prewarmed = _prewarmedEntries.remove(normalized);
    if (prewarmed != null) {
      final age = DateTime.now().difference(prewarmed.createdAt);
      if (age < _prewarmTtl) {
        try {
          final reused = await prewarmed.future;
          if (reused != normalized && isProxyUrl(reused)) {
            return reused;
          }
        } catch (_) {}
      } else {
        unawaited(prewarmed.future.then(releaseProxyUrl).catchError((_) {}));
      }
    }

    return _createProxySession(
      url: normalized,
      headers: headers,
      allowLoopbackForTest: allowLoopbackForTest,
      prewarm: prewarm,
      turboMode: turboMode,
    );
  }

  Future<String> _createProxySession({
    required String url,
    Map<String, String>? headers,
    required bool allowLoopbackForTest,
    required bool prewarm,
    required bool turboMode,
  }) async {
    // 1. Android 优先走原生 Conscrypt TLS 1.3 + HTTP/2 + 预热代理
    if (Platform.isAndroid && !allowLoopbackForTest) {
      try {
        final nativeUrl = await _nativeChannel.invokeMethod<String>(
          'wrapAndPrewarm',
          <String, dynamic>{
            'url': url,
            'headers': headers ?? const <String, String>{},
            'prewarm': prewarm,
            'turbo': turboMode,
          },
        );
        if (nativeUrl != null && nativeUrl.isNotEmpty) {
          _nativeProxyUrls.add(nativeUrl);
          return nativeUrl;
        }
      } on MissingPluginException {
        // 单元测试等无原生通道环境静默回退到 Dart 持续流代理
      } catch (e) {
        LogUtils.w('Android 原生视频代理调用失败，回退 Dart 代理: $e', _tag);
      }
    }

    // 2. 非 Android / 兜底：Dart 持续流零等待透传代理
    try {
      await ensureStarted();
      final p = _server?.port;
      if (p == null) return url;

      final id = 'v${++_sessionSeq}';
      final session = _ContinuousSession(
        id: id,
        originalUrl: url,
        headers: headers ?? const <String, String>{},
      );
      _sessions[id] = session;

      while (_sessions.length > _maxSessions) {
        final oldestKey = _sessions.keys.first;
        final evicted = _sessions.remove(oldestKey);
        evicted?.dispose();
      }

      return 'http://127.0.0.1:$p/$_token/$id';
    } catch (e) {
      LogUtils.w('启动视频流代理失败，回退直连播放: $e', _tag);
      return url;
    }
  }

  /// 释放指定代理地址对应的会话，立即中止该视频在途预热与拉流
  void releaseProxyUrl(String? proxyUrl) {
    if (proxyUrl == null || proxyUrl.isEmpty) return;

    if (_nativeProxyUrls.remove(proxyUrl)) {
      unawaited(
        _nativeChannel
            .invokeMethod<void>('release', <String, dynamic>{
              'proxyUrl': proxyUrl,
            })
            .catchError((_) {}),
      );
      return;
    }

    if (!isProxyUrl(proxyUrl)) return;
    final uri = Uri.tryParse(proxyUrl);
    if (uri == null || uri.pathSegments.length < 2) return;
    final id = uri.pathSegments[1];
    final session = _sessions.remove(id);
    session?.dispose();
  }

  Future<void> dispose() async {
    final pendingPrewarms = _prewarmedEntries.values.toList();
    _prewarmedEntries.clear();
    for (final entry in pendingPrewarms) {
      unawaited(entry.future.then(releaseProxyUrl).catchError((_) {}));
    }

    final nativeUrls = _nativeProxyUrls.toList();
    for (final u in nativeUrls) {
      releaseProxyUrl(u);
    }

    for (final s in _sessions.values) {
      s.dispose();
    }
    _sessions.clear();
    final srv = _server;
    _server = null;
    try {
      await srv?.close(force: true);
    } catch (_) {}
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    if (segments.length < 2 || segments[0] != _token) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final session = _sessions[segments[1]];
    if (session == null || session.disposed) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final method = request.method.toUpperCase();
    if (method != 'GET' && method != 'HEAD') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      await request.response.close();
      return;
    }

    await session.serveContinuous(request, isHead: method == 'HEAD');
  }
}

class _PrewarmEntry {
  const _PrewarmEntry({required this.future, required this.createdAt});

  final Future<String> future;
  final DateTime createdAt;
}

/// 单条持续流零等待透传会话（非 Android 与单元测试兜底）。
/// 绝不切割 512KB 分片，也不攒满整块才写出——上游每吐出一帧网络包立即 flush 给播放器。
class _ContinuousSession {
  _ContinuousSession({
    required this.id,
    required this.originalUrl,
    required this.headers,
  }) : resolvedUrl = originalUrl {
    _client = _createClient();
  }

  final String id;
  final String originalUrl;
  final Map<String, String> headers;

  String resolvedUrl;
  bool disposed = false;
  late HttpClient _client;

  static HttpClient _createClient() {
    final client = HttpClient()
      ..idleTimeout = const Duration(seconds: 25)
      ..connectionTimeout = const Duration(seconds: 12)
      ..maxConnectionsPerHost = 6;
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
    } catch (_) {}
    return client;
  }

  Future<void> serveContinuous(
    HttpRequest request, {
    required bool isHead,
  }) async {
    final resp = request.response;
    resp.bufferOutput = false;
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    bool headersWritten = false;
    bool clientDisconnected = false;

    unawaited(
      resp.done.then(
        (_) => clientDisconnected = true,
        onError: (_) => clientDisconnected = true,
      ),
    );

    HttpClientResponse? upstream;
    try {
      upstream = await _openUpstream(rangeHeader: rangeHeader, isHead: isHead);
      if (upstream == null || disposed || clientDisconnected) {
        _redirectToOriginal(resp, resolvedUrl);
        return;
      }

      final status = upstream.statusCode;
      if (status < 200 || status >= 300) {
        await upstream.drain<void>().catchError((_) {});
        _redirectToOriginal(resp, resolvedUrl);
        return;
      }

      resp.statusCode = status;
      final contentType = upstream.headers.contentType?.toString();
      resp.headers.set(
        HttpHeaders.contentTypeHeader,
        (contentType != null && contentType.isNotEmpty)
            ? contentType
            : 'video/mp4',
      );
      final acceptRanges = upstream.headers.value(HttpHeaders.acceptRangesHeader);
      if (acceptRanges != null && acceptRanges.isNotEmpty) {
        resp.headers.set(HttpHeaders.acceptRangesHeader, acceptRanges);
      } else if (status == HttpStatus.partialContent) {
        resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      }
      final contentRange = upstream.headers.value(HttpHeaders.contentRangeHeader);
      if (contentRange != null && contentRange.isNotEmpty) {
        resp.headers.set(HttpHeaders.contentRangeHeader, contentRange);
      }
      if (upstream.contentLength >= 0) {
        resp.headers.set(HttpHeaders.contentLengthHeader, upstream.contentLength);
      }
      headersWritten = true;

      if (isHead) {
        await upstream.drain<void>().catchError((_) {});
        await resp.close();
        return;
      }

      await for (final chunk in upstream.timeout(const Duration(seconds: 25))) {
        if (disposed || clientDisconnected) break;
        resp.add(chunk);
        await resp.flush();
      }
    } catch (_) {
      if (!headersWritten && !clientDisconnected) {
        _redirectToOriginal(resp, resolvedUrl);
        return;
      }
    } finally {
      try {
        await resp.close();
      } catch (_) {}
    }
  }

  Future<HttpClientResponse?> _openUpstream({
    required String? rangeHeader,
    required bool isHead,
  }) async {
    Uri target = Uri.parse(resolvedUrl);
    for (int hop = 0; hop < 5; hop++) {
      if (disposed) return null;
      final req = await (isHead
              ? _client.headUrl(target)
              : _client.getUrl(target))
          .timeout(const Duration(seconds: 12));
      req.followRedirects = false;
      req.persistentConnection = true;
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      headers.forEach((k, v) {
        final lower = k.toLowerCase();
        if (lower != 'range' &&
            lower != 'host' &&
            lower != 'accept-encoding') {
          req.headers.set(k, v);
        }
      });
      if (rangeHeader != null && rangeHeader.trim().isNotEmpty) {
        req.headers.set(HttpHeaders.rangeHeader, rangeHeader);
      }

      final r = await req.close().timeout(const Duration(seconds: 15));
      final code = r.statusCode;
      if (code == 301 ||
          code == 302 ||
          code == 303 ||
          code == 307 ||
          code == 308) {
        final loc = r.headers.value(HttpHeaders.locationHeader);
        await r.drain<void>().catchError((_) {});
        if (loc == null || loc.isEmpty) return null;
        target = target.resolve(loc);
        resolvedUrl = target.toString();
        continue;
      }
      return r;
    }
    return null;
  }

  static void _redirectToOriginal(HttpResponse response, String targetUrl) {
    try {
      response.statusCode = HttpStatus.found;
      response.headers.set(HttpHeaders.locationHeader, targetUrl);
      response.close();
    } catch (_) {}
  }

  void dispose() {
    if (disposed) return;
    disposed = true;
    try {
      _client.close(force: true);
    } catch (_) {}
  }
}
