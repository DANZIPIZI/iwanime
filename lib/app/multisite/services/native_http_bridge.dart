import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:i_iwara/utils/proxy/app_proxy_tunnel.dart';

class NativeHttpRelayResult {
  final int statusCode;
  final String finalUrl;
  final Map<String, String> headers;
  final List<String> setCookies;
  final String body;
  final Uint8List? bytes;

  const NativeHttpRelayResult({
    required this.statusCode,
    required this.finalUrl,
    required this.headers,
    required this.setCookies,
    this.body = '',
    this.bytes,
  });
}

/// Dart <-> Android 原生 Conscrypt TLS 1.3 + HTTP/2 回环桥客户端：
/// - 为多站点 HTML/JSON 请求和全站图片缓存提供真实 Android TLS 1.3 + HTTP/2 多路复用
/// - 本地 127.0.0.1 回环强制直连（绝不被应用内 HTTP 代理劫持），上游按需透传代理配置
/// - 非 Android 平台或单测环境下自动静默降级为 null，不报错
class NativeHttpBridge {
  NativeHttpBridge._();

  static final NativeHttpBridge instance = NativeHttpBridge._();

  static const String _tag = 'NativeHttpBridge';
  static const MethodChannel _channel = MethodChannel('i_iwara/native_http');

  ({int port, String token})? _endpoint;
  Future<({int port, String token})?>? _startFuture;
  io.HttpClient? _loopbackClient;

  bool get isSupported => io.Platform.isAndroid;

  ({int port, String token})? get endpointOrNull => _endpoint;

  io.HttpClient _getLoopbackClient() {
    return _loopbackClient ??= io.HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 24;
  }

  /// 读取当前应用内代理配置（格式 host:port；未启用时返回 null）
  static String? currentAppProxyHostPort() {
    try {
      if (Get.isRegistered<ConfigService>()) {
        final cfg = Get.find<ConfigService>();
        final useProxy = cfg[ConfigKey.USE_PROXY] as bool? ?? false;
        final raw = (cfg[ConfigKey.PROXY_URL] as String? ?? '').trim();
        if (useProxy && raw.isNotEmpty) {
          final parsed = AppProxyTunnel.parseAddress(raw);
          return '${parsed.$1}:${parsed.$2}';
        }
      }
    } catch (_) {}
    return null;
  }

  /// 确保 Android 原生回环服务已启动
  Future<({int port, String token})?> ensureStarted() async {
    if (!isSupported) return null;
    if (_endpoint != null) return _endpoint;
    return _startFuture ??= () async {
      try {
        final res = await _channel.invokeMapMethod<String, dynamic>(
          'ensureStarted',
        );
        final port = (res?['port'] as num?)?.toInt() ?? 0;
        final token = res?['token']?.toString() ?? '';
        if (port > 0 && token.isNotEmpty) {
          _endpoint = (port: port, token: token);
          return _endpoint;
        }
      } catch (e) {
        LogUtils.d('NativeHttpBridge 不可用，自动回退 Dart 网络栈: $e', _tag);
      } finally {
        _startFuture = null;
      }
      return null;
    }();
  }

  /// 提前热身目标域名的 TLS 1.3 + HTTP/2 连接（零阻塞、30 秒同域去重）
  void preconnect(String url) {
    if (!isSupported || !url.startsWith('http')) return;
    final proxy = currentAppProxyHostPort();
    unawaited(
      _channel
          .invokeMethod<void>('preconnect', {
            'url': url,
            if (proxy != null) 'proxy': proxy,
          })
          .catchError((_) {}),
    );
  }

  /// 通过 Android Conscrypt TLS 1.3 + HTTP/2 发起通用 HTTP 请求（POST /req）
  Future<NativeHttpRelayResult?> request({
    required String url,
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    Uint8List? bodyBytes,
    bool followRedirects = true,
    bool binary = false,
    Duration timeout = const Duration(seconds: 22),
  }) async {
    final ep = await ensureStarted();
    if (ep == null) return null;

    final proxy = currentAppProxyHostPort();
    final payload = <String, dynamic>{
      'url': url,
      'method': method.toUpperCase(),
      'headers': headers,
      'followRedirects': followRedirects,
      'binary': binary,
      'timeoutMs': timeout.inMilliseconds,
      if (proxy != null) 'proxy': proxy,
      if (bodyBytes != null)
        'bodyBase64': base64Encode(bodyBytes)
      else if (body != null)
        'body': body,
    };

    final reqBytes = utf8.encode(jsonEncode(payload));
    final client = _getLoopbackClient();
    final uri = Uri.parse('http://127.0.0.1:${ep.port}/req');

    try {
      final req = await client
          .postUrl(uri)
          .timeout(const Duration(seconds: 5));
      req.headers.set('X-Bridge-Token', ep.token);
      req.headers.set('Content-Type', 'application/json; charset=utf-8');
      req.contentLength = reqBytes.length;
      req.add(reqBytes);

      final resp = await req.close().timeout(
        timeout + const Duration(seconds: 4),
      );
      final rawText = await utf8.decoder.bind(resp).join();
      final decoded = jsonDecode(rawText);
      if (decoded is! Map) return null;
      if (resp.statusCode >= 500 || decoded['error'] != null) {
        throw io.HttpException(
          decoded['error']?.toString() ?? 'Native HTTP error',
          uri: Uri.tryParse(url),
        );
      }

      final respHeaders = <String, String>{};
      final rawHdr = decoded['headers'];
      if (rawHdr is Map) {
        rawHdr.forEach((k, v) {
          if (k != null && v != null) {
            respHeaders[k.toString().toLowerCase()] = v.toString();
          }
        });
      }
      final setCookies = <String>[];
      final rawSc = decoded['setCookies'];
      if (rawSc is List) {
        for (final item in rawSc) {
          final s = item?.toString() ?? '';
          if (s.isNotEmpty) setCookies.add(s);
        }
      }

      Uint8List? bytes;
      String textBody = '';
      if (binary) {
        final b64 = decoded['bodyBase64']?.toString() ?? '';
        bytes = b64.isNotEmpty ? base64Decode(b64) : Uint8List(0);
      } else {
        textBody = decoded['body']?.toString() ?? '';
      }

      return NativeHttpRelayResult(
        statusCode: (decoded['statusCode'] as num?)?.toInt() ?? 0,
        finalUrl: decoded['finalUrl']?.toString() ?? url,
        headers: respHeaders,
        setCookies: setCookies,
        body: textBody,
        bytes: bytes,
      );
    } on io.SocketException {
      // 回环端口异常（极少见），重置端口缓存以便下次自愈
      _endpoint = null;
      return null;
    }
  }
}
