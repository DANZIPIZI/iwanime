import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart' as d_dio;
import 'package:dio/io.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/models/iwara_site.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/app/services/iwara_site_headers.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:i_iwara/utils/proxy/app_proxy_tunnel.dart';

/// 专用于 `filesq.iwara.tv` / `files.iwara.tv` 视频源清单请求的轻量无鉴权通道（参考 IwaraM `fileHttp`）。
///
/// 关键设计：
/// - `filesq.iwara.tv` 是独立文件签名服务，仅校验 `X-Version` 与查询参数 `expires`/`hash`，
///   **不需要**主站 `Authorization` Bearer 令牌与 Cookie，也不受登录刷新锁阻塞。
/// - **独立短空闲连接池（idleTimeout = 35s）**：不与主站 90s 长空闲池混用，避免 5G+VPN 切换后
///   复用半关闭连接触发 TLS 卡死；空闲超 35s 时自动重新预热，省去 2.5s+ 冷握手。
/// - **1.6s 对冲竞速（Hedged Request）**：若首次请求超过 1.6s 仍未响应（典型移动网丢包长尾），
///   立即在独立连接上并发第二路竞速，谁先返回有效清单就采用谁并立刻取消慢路。
/// - ⛔ **不伪造 Chrome User-Agent**：保持 Dart 默认 UA，避免触发 Cloudflare 延迟或 403 质疑。
/// - 偶发遇到 403/503、非 JSON 清单或网络错误时，无缝回退到 [fallback]（带 Cloudflare 过盾的 `ApiService`）。
class IwaraFileSourceClient {
  IwaraFileSourceClient._();

  static final IwaraFileSourceClient instance = IwaraFileSourceClient._();

  static const String _tag = 'IwaraFileSourceClient';
  static const Duration _rewarmIdleThreshold = Duration(seconds: 35);
  static const Duration _hedgeDelay = Duration(milliseconds: 1600);

  d_dio.Dio? _primaryDio;
  d_dio.Dio? _hedgeDio;
  DateTime? _lastActiveAt;
  bool _warming = false;

  d_dio.Dio get _fileDio => _primaryDio ??= _createDio();
  d_dio.Dio get _backupDio => _hedgeDio ??= _createDio();

  HttpClient _createDedicatedHttpClient() {
    final client = HttpClient()
      ..idleTimeout = const Duration(seconds: 35)
      ..connectionTimeout = const Duration(seconds: 7)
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

  d_dio.Dio _createDio() {
    final dio = d_dio.Dio(
      d_dio.BaseOptions(
        connectTimeout: const Duration(seconds: 7),
        receiveTimeout: const Duration(seconds: 10),
        persistentConnection: true,
        responseType: d_dio.ResponseType.json,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: _createDedicatedHttpClient,
    );
    return dio;
  }

  /// 代理设置变化时可重置连接池
  void resetClients() {
    _primaryDio?.close(force: true);
    _hedgeDio?.close(force: true);
    _primaryDio = null;
    _hedgeDio = null;
    _lastActiveAt = null;
  }

  /// 启动或空闲超过 35s 后静默预热 `filesq.iwara.tv` 的 Keep-Alive TLS 连接（零业务体、不报错）。
  void warmupConnection({bool force = false}) {
    final now = DateTime.now();
    if (!force &&
        (_warming ||
            (_lastActiveAt != null &&
                now.difference(_lastActiveAt!) < _rewarmIdleThreshold))) {
      return;
    }
    _warming = true;
    _lastActiveAt = now;
    unawaited(
      _fileDio
          .head<void>(
            'https://filesq.iwara.tv/',
            options: d_dio.Options(
              receiveTimeout: const Duration(seconds: 6),
              validateStatus: (_) => true,
            ),
          )
          .then((_) {
            _lastActiveAt = DateTime.now();
          })
          .catchError((_) {})
          .whenComplete(() {
            _warming = false;
          }),
    );
  }

  /// 优先用无鉴权快通道拉取视频源清单（带 1.6s 对冲竞速）；非 200 / 非 List / 异常时透明回退 [fallback]。
  Future<d_dio.Response<dynamic>> getFileSources(
    String fileUrl, {
    required Map<String, dynamic> headers,
    IwaraSite? site,
    d_dio.CancelToken? cancelToken,
    required Future<d_dio.Response<dynamic>> Function() fallback,
  }) async {
    final normalized = fileUrl.trim().startsWith('//')
        ? 'https:${fileUrl.trim()}'
        : fileUrl.trim();
    final uri = Uri.tryParse(normalized);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return fallback();
    }

    final effectiveSite = site ?? currentIwaraSiteOrMain();
    final requestHeaders = <String, dynamic>{
      'Accept': 'application/json',
      'Referer': '${effectiveSite.baseUrl}/',
      'Origin': effectiveSite.baseUrl,
      ...headers,
    };

    try {
      final response = await _getWithHedge(
        uri,
        requestHeaders: requestHeaders,
        externalCancelToken: cancelToken,
      );
      if (response != null && response.statusCode == 200 && response.data is List) {
        _lastActiveAt = DateTime.now();
        return response;
      }
      if (response != null) {
        LogUtils.d(
          '文件源快通道返回非清单响应 (status=${response.statusCode})，回退 ApiService',
          _tag,
        );
      }
    } on d_dio.DioException catch (e) {
      if (d_dio.CancelToken.isCancel(e)) rethrow;
      LogUtils.d('文件源快通道异常，回退 ApiService: ${e.type}', _tag);
    } catch (e) {
      LogUtils.d('文件源快通道异常，回退 ApiService: $e', _tag);
    }

    return fallback();
  }

  Future<d_dio.Response<dynamic>?> _getWithHedge(
    Uri uri, {
    required Map<String, dynamic> requestHeaders,
    d_dio.CancelToken? externalCancelToken,
  }) async {
    final primaryCancel = d_dio.CancelToken();
    final hedgeCancel = d_dio.CancelToken();
    externalCancelToken?.whenCancel.then((_) {
      if (!primaryCancel.isCancelled) primaryCancel.cancel('caller_cancelled');
      if (!hedgeCancel.isCancelled) hedgeCancel.cancel('caller_cancelled');
    });

    final completer = Completer<d_dio.Response<dynamic>?>();
    int remaining = 1;
    d_dio.Response<dynamic>? fallbackNon200;
    Object? lastError;

    void finishIfAllDone() {
      if (completer.isCompleted) return;
      if (remaining > 0) return;
      if (externalCancelToken?.isCancelled == true && lastError is d_dio.DioException) {
        completer.completeError(lastError!);
      } else {
        completer.complete(fallbackNon200);
      }
    }

    void runAttempt(d_dio.Dio dio, d_dio.CancelToken token, d_dio.CancelToken otherToken) {
      unawaited(
        dio
            .getUri<dynamic>(
              uri,
              options: d_dio.Options(headers: requestHeaders),
              cancelToken: token,
            )
            .then((resp) {
              remaining--;
              if (resp.statusCode == 200 && resp.data is List) {
                if (!completer.isCompleted) {
                  if (!otherToken.isCancelled) otherToken.cancel('hedge_won');
                  completer.complete(resp);
                }
              } else {
                fallbackNon200 ??= resp;
                finishIfAllDone();
              }
            })
            .catchError((Object e) {
              remaining--;
              lastError = e;
              finishIfAllDone();
            }),
      );
    }

    runAttempt(_fileDio, primaryCancel, hedgeCancel);

    final hedgeTimer = Timer(_hedgeDelay, () {
      if (completer.isCompleted || externalCancelToken?.isCancelled == true) {
        return;
      }
      remaining++;
      runAttempt(_backupDio, hedgeCancel, primaryCancel);
    });

    try {
      return await completer.future;
    } finally {
      hedgeTimer.cancel();
    }
  }
}
