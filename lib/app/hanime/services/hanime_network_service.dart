import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_html_parser.dart';
import 'package:i_iwara/app/hanime/services/hanime_webview_bridge.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:i_iwara/utils/proxy/app_proxy_tunnel.dart';

/// Hanime1 网络、认证、自带收藏/点赞/片单/订阅/评论与双引擎防黄盾服务
///
/// 核心架构：
/// 1. UA 与手机系统 WebView 真实 UA 完全一致，避免伪造版本号触发 Cloudflare Client-Hints 校验失败
/// 2. 移动端默认开启「Chromium WebView 同源 fetch 内核」防黄盾模式：
///    所有页面与登录态操作直接走真实 Chromium TLS + 系统 CookieManager，彻底消除登录后反复黄盾
/// 3. 任何路径遇到 Cloudflare Turnstile 挑战时，自动弹出交互式过盾页，过盾后无感续跑原请求
class HanimeNetworkService extends GetxService {
  static HanimeNetworkService get to => Get.find<HanimeNetworkService>();

  static const String _tag = 'HanimeNetworkService';
  static const String _kBaseUrl = 'hanime_base_url';
  static const String _kCookieMap = 'hanime_cookie_store_v2';
  static const String _kLegacyLoginCookie = 'hanime_login_cookie';
  static const String _kLegacyCfCookie = 'hanime_cf_cookie';
  static const String _kUserLang = 'hanime_user_lang';
  static const String _kUseBackupCdn = 'hanime_use_backup_cdn';
  static const String _kPreferWebViewEngine = 'hanime_prefer_webview_engine_v2';
  static const String _kCachedUser = 'hanime_cached_user_v1';
  static const String _kCachedHomeHtml = 'hanime_cached_home_html_v1';

  static const String defaultUserAgent = HanimeWebViewBridge.fallbackDesktopUa;

  static const String _primaryMediaCdn = 'vdownload.hembed.com';
  static const String _backupMediaCdn = '1497203185.rsc.cdn77.org';

  final GetStorage _box = GetStorage();
  final HanimeWebViewBridge _bridge = HanimeWebViewBridge.instance;
  late final Dio _dio;

  final Map<String, String> _cookieStore = <String, String>{};
  bool _sessionForceChromium = false;
  int _dioCfHits = 0;
  DateTime? _lastCookieSyncAt;

  // 双区同时启动预加载 + 内存缓存 + 在途去重
  final Rxn<HanimeHomeData> preloadedHome = Rxn<HanimeHomeData>();
  DateTime? _preloadedHomeAt;
  Future<HanimeHomeData>? _homeInFlight;
  bool _startupWarmupTriggered = false;

  final Map<String, ({HanimeVideoDetail detail, DateTime fetchedAt})>
      _detailCache = {};
  final Map<String, Future<HanimeVideoDetail>> _detailInFlight = {};

  final RxString baseUrl = 'https://hanime1.me/'.obs;
  final RxString userLang = 'zhs'.obs;
  final RxBool useBackupCdn = false.obs;
  /// false = 智能极速模式（Dio Keep-Alive 优先，撞黄盾自动秒切精简无图 Chromium 并自适应）；
  /// true = 强制全程使用 Chromium 内核
  final RxBool preferWebViewEngine = false.obs;
  final Rx<HanimeUserInfo> currentUser = HanimeUserInfo.empty.obs;
  final RxString csrfToken = ''.obs;

  bool get isLoggedIn => currentUser.value.isLoggedIn;
  bool get isAvSite => baseUrl.value.toLowerCase().contains('javchu.com');
  String get currentHost => Uri.tryParse(baseUrl.value)?.host ?? 'hanime1.me';

  @override
  void onInit() {
    super.onInit();
    baseUrl.value = _normalizeBaseUrl(
      _box.read<String>(_kBaseUrl) ?? 'https://hanime1.me/',
    );
    userLang.value = _box.read<String>(_kUserLang) ?? 'zhs';
    useBackupCdn.value = _box.read<bool>(_kUseBackupCdn) ?? false;
    preferWebViewEngine.value = _box.read<bool>(_kPreferWebViewEngine) ?? false;
    _restoreCookies();
    _restoreCachedUser();

    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 15),
        followRedirects: true,
        maxRedirects: 5,
        // 开启 HTTP Keep-Alive 连接复用，减少每次请求的 TCP+TLS 握手耗时
        persistentConnection: true,
        responseType: ResponseType.plain,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: _createDedicatedHttpClient,
    );

    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          options.headers['User-Agent'] = await resolveUserAgent();
          options.headers.putIfAbsent(
            'Accept',
            () =>
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          );
          options.headers['Accept-Language'] =
              'zh-CN,zh;q=0.9,zh-TW;q=0.8,en;q=0.7';
          final cookieHeader = _buildCookieHeader();
          if (cookieHeader.isNotEmpty) {
            options.headers['Cookie'] = cookieHeader;
          }
          handler.next(options);
        },
        onResponse: (response, handler) {
          final setCookies = response.headers.map['set-cookie'];
          if (setCookies != null && setCookies.isNotEmpty) {
            _absorbSetCookies(setCookies);
          }
          handler.next(response);
        },
      ),
    );

    // 同步语言 Cookie 到 WebView，确保内核切换后繁简一致
    _bridge.syncCookiesToWebView(baseUrl.value, {'user_lang': userLang.value});
  }

  @override
  void onClose() {
    _bridge.reset();
    _dio.close();
    super.onClose();
  }

  Future<String> resolveUserAgent() => _bridge.resolveUserAgent();

  /// Hanime1 专用 HttpClient：不与 Iwara 共用长空闲连接池，空闲超时收紧到 20s，
  /// 降低移动 5G + VPN 切换时因过期 Keep-Alive 触发 HandshakeException 的概率。
  io.HttpClient _createDedicatedHttpClient() {
    final client = io.HttpClient()
      ..idleTimeout = const Duration(seconds: 20)
      ..connectionTimeout = const Duration(seconds: 12);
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
      LogUtils.w('配置 Hanime HttpClient 代理失败: $e', _tag);
    }
    return client;
  }

  bool get isHomeFresh =>
      preloadedHome.value != null &&
      _preloadedHomeAt != null &&
      DateTime.now().difference(_preloadedHomeAt!).inMinutes < 3;

  bool get isHomeLoading => _homeInFlight != null;

  /// 启动软件时与 Iwara 同步在后台预加载 Hanime1（绝不弹过盾页打扰用户）：
  /// 1. 立即加载磁盘缓存进内存（0ms 可用）
  /// 2. 静默预热无头无图 Chromium 桥 + 拉取最新首页 HTML（<100KB，不含图片）
  /// 3. 切换到 Hanime1 分区时直接秒开，点视频/搜索也免去冷启动等待
  void startBackgroundWarmup() {
    if (_startupWarmupTriggered) return;
    _startupWarmupTriggered = true;

    final cached = getCachedHome();
    if (cached != null && preloadedHome.value == null) {
      preloadedHome.value = cached;
    }

    unawaited(() async {
      try {
        // 先静默预热无头桥（同时顺便拿到停泊页 HTML），再拉取首页以复用首屏 HTML
        if (_bridge.isSupported) {
          await _bridge.warmupOriginSilently(baseUrl.value);
        }
        await fetchHome(
          forceRefresh: true,
          allowInteractiveChallenge: false,
        );
        LogUtils.i('Hanime1 启动同步预加载完成', _tag);
      } catch (e) {
        LogUtils.w('Hanime1 启动后台预加载未完成（切换到专区时将自动重试）: $e', _tag);
      }
    }());
  }

  void _restoreCookies() {
    _cookieStore.clear();
    final savedJson = _box.read<String>(_kCookieMap);
    if (savedJson != null && savedJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(savedJson);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final k = entry.key.toString().trim();
            final v = entry.value.toString().trim();
            if (k.isNotEmpty && _isPrintableAscii(k) && _isPrintableAscii(v)) {
              _cookieStore[k] = v;
            }
          }
        }
      } catch (_) {}
    }
    final legacyCf = _box.read<String>(_kLegacyCfCookie) ?? '';
    final legacyLogin = _box.read<String>(_kLegacyLoginCookie) ?? '';
    if (legacyCf.isNotEmpty) _mergeRawCookieString(legacyCf);
    if (legacyLogin.isNotEmpty) _mergeRawCookieString(legacyLogin);
  }

  void _restoreCachedUser() {
    final raw = _box.read<String>(_kCachedUser);
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw);
      if (map is Map) {
        final username = map['username']?.toString();
        final userId = map['userId']?.toString();
        final avatarUrl = map['avatarUrl']?.toString();
        if (username != null && username.isNotEmpty) {
          currentUser.value = HanimeUserInfo(
            userId: userId,
            username: username,
            avatarUrl: avatarUrl,
            isLoggedIn: true,
          );
        }
      }
    } catch (_) {}
  }

  void _persistUser(HanimeUserInfo user) {
    currentUser.value = user;
    if (user.isLoggedIn && (user.username?.isNotEmpty ?? false)) {
      _box.write(
        _kCachedUser,
        jsonEncode({
          'userId': user.userId,
          'username': user.username,
          'avatarUrl': user.avatarUrl,
        }),
      );
    } else if (!user.isLoggedIn) {
      _box.remove(_kCachedUser);
    }
  }

  void _persistCookies() {
    _box.write(_kCookieMap, jsonEncode(_cookieStore));
  }

  void _mergeRawCookieString(String raw) {
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final k = part.substring(0, idx).trim();
      final v = part.substring(idx + 1).trim();
      if (k.isEmpty || !_isPrintableAscii(k) || !_isPrintableAscii(v)) continue;
      final lower = k.toLowerCase();
      if (lower == 'path' ||
          lower == 'domain' ||
          lower == 'expires' ||
          lower == 'max-age' ||
          lower == 'samesite' ||
          lower == 'secure' ||
          lower == 'httponly') {
        continue;
      }
      _cookieStore[k] = v;
    }
  }

  void _absorbSetCookies(List<String> setCookies) {
    bool changed = false;
    for (final raw in setCookies) {
      final pair = raw.split(';').first.trim();
      final idx = pair.indexOf('=');
      if (idx <= 0) continue;
      final k = pair.substring(0, idx).trim();
      final v = pair.substring(idx + 1).trim();
      if (k.isEmpty || !_isPrintableAscii(k) || !_isPrintableAscii(v)) continue;
      if (v.toLowerCase() == 'deleted' ||
          raw.toLowerCase().contains('max-age=0')) {
        if (_cookieStore.remove(k) != null) changed = true;
      } else {
        if (_cookieStore[k] != v) {
          _cookieStore[k] = v;
          changed = true;
        }
      }
    }
    if (changed) {
      _persistCookies();
    }
  }

  String _buildCookieHeader() {
    final merged = Map<String, String>.from(_cookieStore);
    merged['user_lang'] = userLang.value;
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  bool _isPrintableAscii(String s) {
    for (final code in s.codeUnits) {
      if (code < 0x20 || code > 0x7E) return false;
    }
    return true;
  }

  String _normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return 'https://hanime1.me/';
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'https://$trimmed';
    }
    if (!trimmed.endsWith('/')) trimmed = '$trimmed/';
    return trimmed;
  }

  void setBaseUrl(String newUrl) {
    final normalized = _normalizeBaseUrl(newUrl);
    baseUrl.value = normalized;
    _box.write(_kBaseUrl, normalized);
    _box.remove(_kCachedHomeHtml);
    preloadedHome.value = null;
    _preloadedHomeAt = null;
    _detailCache.clear();
    _sessionForceChromium = false;
    _dioCfHits = 0;
    _bridge.reset();
    _bridge.syncCookiesToWebView(normalized, {'user_lang': userLang.value});
  }

  /// 读取本地缓存的上一次首页数据，实现进入 Hanime1 专区 0ms 秒开
  HanimeHomeData? getCachedHome() {
    final raw = _box.read<String>(_kCachedHomeHtml);
    if (raw == null || raw.isEmpty) return null;
    try {
      final parsed = HanimeHtmlParser.parseHomePage(
        _applyMediaCdnPolicy(raw),
        baseUrl.value,
        isAvSite: isAvSite,
      );
      if (parsed.sections.isNotEmpty) return parsed;
    } catch (_) {}
    return null;
  }

  void setUserLang(String lang) {
    userLang.value = lang == 'zht' ? 'zht' : 'zhs';
    _box.write(_kUserLang, userLang.value);
    _bridge.syncCookiesToWebView(baseUrl.value, {'user_lang': userLang.value});
  }

  void setUseBackupCdn(bool enabled) {
    useBackupCdn.value = enabled;
    _box.write(_kUseBackupCdn, enabled);
  }

  void setPreferWebViewEngine(bool enabled) {
    preferWebViewEngine.value = enabled;
    _box.write(_kPreferWebViewEngine, enabled);
    if (!enabled) {
      _sessionForceChromium = false;
    }
  }

  /// 直接应用内置浏览器登录结果（不再依赖容易被黄盾误杀的 Dio 复验）
  Future<void> applyWebViewLoginResult({
    required String rawCookie,
    HanimeUserInfo? parsedUser,
    String? parsedCsrfToken,
  }) async {
    if (rawCookie.trim().isNotEmpty) {
      _mergeRawCookieString(rawCookie);
      _persistCookies();
    }
    if (parsedCsrfToken != null && parsedCsrfToken.isNotEmpty) {
      csrfToken.value = parsedCsrfToken;
    }
    if (parsedUser != null && parsedUser.isLoggedIn) {
      _persistUser(parsedUser);
    }
    // 登录后同步最新 Cookie 并重置停泊页；优先用高速 Dio 携带真实 WebView UA+Cookie，
    // 若当前网络仍拦截 Dio 则自动切到精简无图 Chromium 桥接
    _dioCfHits = 0;
    if (_bridge.isSupported) {
      await _bridge.reset();
      await _bridge.syncCookiesToWebView(baseUrl.value, {
        'user_lang': userLang.value,
      });
    }
  }

  /// 保存手动粘贴的 Cookie，并同步到 WebView + 校验登录态
  Future<bool> saveLoginCookies(String rawCookie) async {
    final cleaned = rawCookie.trim();
    if (cleaned.isNotEmpty) {
      _mergeRawCookieString(cleaned);
      _persistCookies();
      await _bridge.syncCookiesToWebView(baseUrl.value, {
        ..._cookieStore,
        'user_lang': userLang.value,
      });
      await _bridge.reset();
    }
    try {
      final home = await fetchHome();
      return home.userInfo.isLoggedIn;
    } catch (e) {
      LogUtils.w('保存 Cookie 后刷新首页用户信息失败: $e', _tag);
      return currentUser.value.isLoggedIn;
    }
  }

  Future<bool> triggerManualCloudflareVerify() async {
    final ok = await _bridge.solveCloudflareInteractively(baseUrl.value);
    if (ok) {
      final cookies = await _bridge.readCookiesFromWebView(baseUrl.value);
      if (cookies.isNotEmpty) {
        _cookieStore.addAll(cookies);
        _persistCookies();
      }
      _sessionForceChromium = true;
    }
    return ok;
  }

  /// 账号密码直接登录（优先在统一防黄盾管线下执行）
  Future<void> loginWithCredentials(String email, String password) async {
    final origin = Uri.parse(baseUrl.value).origin;
    final loginUrl = '${baseUrl.value}login';

    final getRes = await _sendRequest(url: loginUrl, method: 'GET');
    final token = HanimeHtmlParser.extractCsrfToken(getRes.body);
    if (token == null || token.isEmpty) {
      throw Exception('登录页触发了人机验证，请使用「浏览器登录」标签页完成登录');
    }

    final postRes = await _sendRequest(
      url: loginUrl,
      method: 'POST',
      formData: {
        '_token': token,
        'email': email.trim(),
        'password': password,
        'remember': 'on',
      },
      extraHeaders: {
        'X-CSRF-TOKEN': token,
        'Referer': loginUrl,
        'Origin': origin,
      },
      allowedStatuses: const [302],
      followRedirects: false,
    );

    if (postRes.statusCode == 419) {
      throw Exception('会话校验过期 (419)，请重试或改用「浏览器登录」');
    }
    if (postRes.isCloudflareChallenge) {
      throw Exception('触发 Cloudflare 人机验证，请改用「浏览器登录」标签页');
    }

    final home = await fetchHome();
    if (!home.userInfo.isLoggedIn) {
      throw Exception('账号密码错误或网站要求 Turnstile 验证，请改用「浏览器登录」标签页');
    }
  }

  Future<void> logout() async {
    _cookieStore.clear();
    _sessionForceChromium = false;
    await _box.remove(_kCookieMap);
    await _box.remove(_kLegacyLoginCookie);
    await _box.remove(_kLegacyCfCookie);
    await _box.remove(_kCachedUser);
    currentUser.value = HanimeUserInfo.empty;
    csrfToken.value = '';
    await _bridge.reset();
    try {
      await CookieManager.instance().deleteAllCookies();
      await _bridge.syncCookiesToWebView(baseUrl.value, {
        'user_lang': userLang.value,
      });
    } catch (_) {}
  }

  String _applyMediaCdnPolicy(String body) {
    if (!useBackupCdn.value) return body;
    return body.replaceAll(
      RegExp(_primaryMediaCdn, caseSensitive: false),
      _backupMediaCdn,
    );
  }

  Future<Map<String, String>> buildMediaHeaders(String mediaUrl) async {
    final ua = await resolveUserAgent();
    return {'User-Agent': ua};
  }

  // -------------------- 统一双引擎防黄盾请求层 --------------------

  String _buildFullUrl(String pathOrUrl, Map<String, dynamic>? queryParameters) {
    final raw = pathOrUrl.startsWith('http')
        ? pathOrUrl
        : '${baseUrl.value}$pathOrUrl';
    if (queryParameters == null || queryParameters.isEmpty) return raw;
    final parts = <String>[];
    for (final entry in queryParameters.entries) {
      final k = Uri.encodeQueryComponent(entry.key);
      final v = entry.value;
      if (v == null) continue;
      if (v is Iterable) {
        for (final item in v) {
          parts.add('$k=${Uri.encodeQueryComponent(item.toString())}');
        }
      } else {
        parts.add('$k=${Uri.encodeQueryComponent(v.toString())}');
      }
    }
    if (parts.isEmpty) return raw;
    final sep = raw.contains('?') ? '&' : '?';
    return '$raw$sep${parts.join('&')}';
  }

  String _encodeFormBody(Map<String, String> formData) {
    return formData.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
  }

  Future<void> _syncCookiesFromBridgeThrottled({bool force = false}) async {
    final now = DateTime.now();
    if (!force &&
        _lastCookieSyncAt != null &&
        now.difference(_lastCookieSyncAt!).inSeconds < 60) {
      return;
    }
    _lastCookieSyncAt = now;
    final latestCookies = await _bridge.readCookiesFromWebView(baseUrl.value);
    if (latestCookies.isNotEmpty) {
      _cookieStore.addAll(latestCookies);
      _persistCookies();
    }
  }

  Future<HanimeHttpResult> _sendRequest({
    required String url,
    String method = 'GET',
    Map<String, dynamic>? queryParameters,
    Map<String, String>? formData,
    Map<String, String>? extraHeaders,
    List<int> allowedStatuses = const [],
    bool followRedirects = true,
    bool allowInteractiveChallenge = true,
  }) async {
    final fullUrl = _buildFullUrl(url, queryParameters);
    final upperMethod = method.toUpperCase();
    // 优先使用已预热的 Chromium（真实浏览器 TLS/HTTP2/HTTP3，彻底避免 VPN 下 Dart HandshakeException 与黄盾）
    final useChromiumFirst =
        _bridge.isSupported &&
        (preferWebViewEngine.value || _sessionForceChromium || _bridge.isWarm);

    Map<String, String> buildJsHeaders() {
      final jsHeaders = <String, String>{
        if (extraHeaders != null) ...extraHeaders,
        if (formData != null)
          'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      };
      jsHeaders.removeWhere(
        (k, _) => k.toLowerCase() == 'origin' || k.toLowerCase() == 'referer',
      );
      return jsHeaders;
    }

    Future<HanimeHttpResult?> tryChromium() async {
      if (!_bridge.isSupported) return null;
      final r = await _bridge.fetchViaChromium(
        baseUrl: baseUrl.value,
        url: fullUrl,
        method: upperMethod,
        headers: buildJsHeaders(),
        body: formData != null ? _encodeFormBody(formData) : null,
        allowInteractiveSolve: allowInteractiveChallenge,
      );
      if (r != null) {
        await _syncCookiesFromBridgeThrottled(force: upperMethod != 'GET');
      }
      return r;
    }

    HanimeHttpResult? res;

    // 路径 A：已预热 / 自适应 Chromium 同源 fetch（~150ms，抗 VPN TLS 重置 & 防黄盾）
    if (useChromiumFirst) {
      res = await tryChromium();
    }

    // 路径 B：Dio Keep-Alive 极速通道（任何 TLS 握手终止 / 断连 / CF 挑战自动无缝切换 Chromium）
    if (res == null) {
      Object? dioError;
      try {
        res = await _sendViaDio(
          fullUrl: fullUrl,
          method: upperMethod,
          formData: formData,
          extraHeaders: extraHeaders,
          followRedirects: followRedirects,
        );
      } catch (e) {
        dioError = e;
        LogUtils.w('Dio 请求 Hanime1 网络/TLS 异常，切换 Chromium 通道重试: $e', _tag);
        // 遇到 HandshakeException / TLS 终止后，本会话直接固定走 Chromium 避免反复等待失败
        final lowerErr = e.toString().toLowerCase();
        if (lowerErr.contains('handshake') ||
            lowerErr.contains('terminated') ||
            lowerErr.contains('connection reset')) {
          _sessionForceChromium = true;
        }
        final fallback = await tryChromium();
        if (fallback != null) {
          res = fallback;
          dioError = null;
        } else {
          // Chromium 不可用时，使用全新短连接重试一次（清除可能已失效的 Keep-Alive 连接）
          try {
            res = await _sendViaDio(
              fullUrl: fullUrl,
              method: upperMethod,
              formData: formData,
              extraHeaders: extraHeaders,
              followRedirects: followRedirects,
              forceFreshConnection: true,
            );
            dioError = null;
          } catch (retryErr) {
            dioError = retryErr;
          }
        }
      }

      if (res == null) {
        throw Exception(_formatNetworkError(dioError));
      }

      // Dio 撞上 Cloudflare 黄盾 -> 自动秒切精简无图 Chromium 桥接并同步新鲜 cf_clearance！
      if (res.isCloudflareChallenge && _bridge.isSupported) {
        _dioCfHits++;
        if (_dioCfHits >= 1) {
          _sessionForceChromium = true;
        }
        LogUtils.w(
          'Dio 命中 Cloudflare 黄盾(#$_dioCfHits)，秒切精简 Chromium 内核重试: $fullUrl',
          _tag,
        );
        final fallback = await tryChromium();
        if (fallback != null) {
          res = fallback;
          await _syncCookiesFromBridgeThrottled(force: true);
        }
      } else if (!res.isCloudflareChallenge) {
        _dioCfHits = 0;
      }
    }

    _validateHttpResult(res, allowed: allowedStatuses);
    return res;
  }

  String _formatNetworkError(Object? error) {
    final msg = (error?.toString() ?? '').toLowerCase();
    if (msg.contains('handshake') || msg.contains('terminated')) {
      return 'TLS 安全握手被中断（多见于 VPN 节点抖动），请点击重试或切换线路节点';
    }
    if (msg.contains('timeout') || msg.contains('timed out')) {
      return '连接 Hanime1 超时，请检查网络或代理后重试';
    }
    if (msg.contains('socketexception') ||
        msg.contains('failed host lookup') ||
        msg.contains('connection refused')) {
      return '无法连接 Hanime1 服务器，请检查网络/VPN 或尝试切换镜像域名';
    }
    return '网络请求失败，请点击重试';
  }

  Future<HanimeHttpResult> _sendViaDio({
    required String fullUrl,
    required String method,
    Map<String, String>? formData,
    Map<String, String>? extraHeaders,
    bool followRedirects = true,
    bool forceFreshConnection = false,
  }) async {
    final options = Options(
      method: method,
      contentType:
          formData != null ? Headers.formUrlEncodedContentType : null,
      headers: {
        if (extraHeaders != null) ...extraHeaders,
        if (forceFreshConnection) 'Connection': 'close',
      },
      persistentConnection: !forceFreshConnection,
      followRedirects: followRedirects,
      validateStatus: (s) => s != null && s <= 503,
    );
    final resp = await _dio.request<String>(
      fullUrl,
      data: formData,
      options: options,
    );
    return HanimeHttpResult(
      statusCode: resp.statusCode ?? 0,
      body: resp.data ?? '',
      finalUrl: resp.realUri.toString(),
      cfMitigated: resp.headers.value('cf-mitigated'),
    );
  }

  void _validateHttpResult(
    HanimeHttpResult res, {
    List<int> allowed = const [],
  }) {
    final code = res.statusCode;
    if ((code >= 200 && code < 300) || allowed.contains(code)) {
      if (!res.isCloudflareChallenge) return;
    }
    if (res.isCloudflareChallenge) {
      throw Exception('触发 Cloudflare 安全验证，请点击「过盾 / 登录」完成验证后重试');
    }
    if (code == 403) {
      if (res.body.toLowerCase().contains('you have been blocked')) {
        throw Exception('当前网络 IP 已被 Hanime1 拦截，请切换线路/代理或镜像域名');
      }
      throw Exception('访问被拒绝 (403)，请尝试重新过盾或切换域名');
    }
    if (code == 404) {
      throw Exception('内容不存在或需要登录 Hanime1 账号 (404)');
    }
    throw Exception('请求失败 (HTTP $code)');
  }

  // -------------------- 首页 / 搜索 / 视频详情 --------------------

  Future<HanimeHomeData> fetchHome({
    bool forceRefresh = false,
    bool allowInteractiveChallenge = true,
  }) async {
    if (!forceRefresh && isHomeFresh) {
      return preloadedHome.value!;
    }
    if (!forceRefresh && _homeInFlight != null) {
      return _homeInFlight!;
    }

    final future = () async {
      final res = await _sendRequest(
        url: baseUrl.value,
        allowInteractiveChallenge: allowInteractiveChallenge,
      );
      final raw = _applyMediaCdnPolicy(res.body);
      final parsed = HanimeHtmlParser.parseHomePage(
        raw,
        baseUrl.value,
        isAvSite: isAvSite,
      );
      if (parsed.sections.isNotEmpty && res.body.length > 5000) {
        _box.write(_kCachedHomeHtml, res.body);
        preloadedHome.value = parsed;
        _preloadedHomeAt = DateTime.now();
      }
      if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
        csrfToken.value = parsed.csrfToken!;
      }
      if (parsed.userInfo.isLoggedIn) {
        _persistUser(parsed.userInfo);
      } else if (raw.contains('user-modal-trigger')) {
        // 仅在确认拿到了完整页面 DOM 且页面显示未登录时，才清空已缓存的登录态
        _persistUser(HanimeUserInfo.empty);
      }
      return parsed;
    }();

    _homeInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_homeInFlight, future)) {
        _homeInFlight = null;
      }
    }
  }

  Future<HanimePagedVideos> search(HanimeSearchParams params) async {
    final queryMap = <String, dynamic>{'page': params.page};
    if (params.query != null && params.query!.trim().isNotEmpty) {
      queryMap['query'] = params.query!.trim();
    }
    if (params.genre != null && params.genre!.isNotEmpty && params.genre != '全部') {
      queryMap['genre'] = params.genre;
    }
    if (params.sort != null && params.sort!.isNotEmpty) {
      queryMap['sort'] = params.sort;
    }
    if (params.broad) {
      queryMap['broad'] = 'on';
    }
    if (params.date != null && params.date!.isNotEmpty && params.date != '全部') {
      queryMap['date'] = params.date;
    }
    if (params.duration != null &&
        params.duration!.isNotEmpty &&
        params.duration != '全部') {
      queryMap['duration'] = params.duration;
    }
    if (params.tags.isNotEmpty) {
      queryMap['tags[]'] = params.tags.toList();
    }
    if (params.brands.isNotEmpty) {
      queryMap['brands[]'] = params.brands.toList();
    }

    final res = await _sendRequest(url: 'search', queryParameters: queryMap);
    final raw = _applyMediaCdnPolicy(res.body);
    final parsed = HanimeHtmlParser.parseSearchResult(raw, baseUrl.value);
    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      csrfToken.value = parsed.csrfToken!;
    }
    return parsed;
  }

  /// 轻触卡片时静默预取详情 HTML（利用手指抬起 + 路由转场的 300-500ms 窗口提速，绝不弹过盾页）
  void prefetchVideoDetail(String videoCode) {
    final code = videoCode.trim();
    if (code.isEmpty) return;
    final cached = _detailCache[code];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt).inMinutes < 4) {
      return;
    }
    if (_detailInFlight.containsKey(code)) return;
    unawaited(
      fetchVideoDetail(code, allowInteractiveChallenge: false).then<void>(
        (_) {},
        onError: (_) {},
      ),
    );
  }

  Future<HanimeVideoDetail> fetchVideoDetail(
    String videoCode, {
    bool forceRefresh = false,
    bool allowInteractiveChallenge = true,
  }) async {
    final code = videoCode.trim();
    if (!forceRefresh) {
      final cached = _detailCache[code];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt).inMinutes < 4 &&
          cached.detail.sources.isNotEmpty) {
        return cached.detail;
      }
      final pending = _detailInFlight[code];
      if (pending != null) {
        try {
          final result = await pending;
          if (result.sources.isNotEmpty) return result;
        } catch (_) {
          // 预取失败时由前台重新发起（允许过盾）
        }
      }
    }

    final future = () async {
      final res = await _sendRequest(
        url: 'watch',
        queryParameters: {'v': code},
        allowInteractiveChallenge: allowInteractiveChallenge,
      );
      final raw = _applyMediaCdnPolicy(res.body);
      var detail = HanimeHtmlParser.parseVideoDetail(
        raw,
        code,
        baseUrl.value,
      );

      // 第三重自愈兜底：静态 HTML/脚本均未解析出播放源时（例如站点后续再次改版或 JS 动态解密），
      // 自动使用无头 Chromium 跑完页面官方脚本并同步提取 DOM 与网络嗅探到的真实视频流地址
      if (detail.sources.isEmpty && _bridge.isSupported) {
        final watchUrl = _buildFullUrl('watch', {'v': code});
        LogUtils.w(
          'Hanime1 静态解析未找到播放源 (v=$code)，自动启用 Chromium 运行时 DOM/网络嗅探自愈',
          _tag,
        );
        var runtime = await _bridge.extractWatchPageViaChromium(watchUrl);
        if (runtime != null &&
            runtime.isCloudflareChallenge &&
            allowInteractiveChallenge) {
          final solved = await _bridge.solveCloudflareInteractively(watchUrl);
          if (solved) {
            runtime = await _bridge.extractWatchPageViaChromium(watchUrl);
          }
        }
        if (runtime != null) {
          await _syncCookiesFromBridgeThrottled(force: true);
          final renderedHtml = runtime.renderedHtml;
          if (renderedHtml != null &&
              renderedHtml.isNotEmpty &&
              !HanimeWebViewBridge.looksLikeChallengeHtml(renderedHtml)) {
            final reparsed = HanimeHtmlParser.parseVideoDetail(
              _applyMediaCdnPolicy(renderedHtml),
              code,
              baseUrl.value,
            );
            if (reparsed.sources.isNotEmpty ||
                detail.title.startsWith('视频 #')) {
              detail = reparsed;
            }
          }
          if (runtime.sources.isNotEmpty) {
            final runtimeModels = runtime.sources.map(
              (s) => HanimeVideoSource(
                resolution: s.resolution,
                url: _applyMediaCdnPolicy(s.url),
                mimeType: s.mimeType,
              ),
            );
            detail = HanimeHtmlParser.mergeRuntimeSources(
              detail,
              runtimeModels,
              baseUrl.value,
            );
          }
        }
      }

      if (detail.csrfToken != null && detail.csrfToken!.isNotEmpty) {
        csrfToken.value = detail.csrfToken!;
      }
      if (detail.sources.isNotEmpty) {
        if (_detailCache.length > 24) {
          _detailCache.remove(_detailCache.keys.first);
        }
        _detailCache[code] = (detail: detail, fetchedAt: DateTime.now());
      }
      return detail;
    }();

    _detailInFlight[code] = future;
    try {
      return await future;
    } finally {
      if (identical(_detailInFlight[code], future)) {
        _detailInFlight.remove(code);
      }
    }
  }

  // -------------------- Hanime1 原生自带收藏 / 点赞 / 稍后再看 / 片单 / 订阅 --------------------

  String _requireToken([String? preferred]) {
    final tok = (preferred != null && preferred.isNotEmpty)
        ? preferred
        : csrfToken.value;
    if (tok.isEmpty) {
      throw Exception('缺少 CSRF Token，请刷新页面后重试');
    }
    return tok;
  }

  String _requireUserId([String? preferred]) {
    final uid = (preferred != null && preferred.isNotEmpty)
        ? preferred
        : (currentUser.value.userId ?? '');
    if (uid.isEmpty) {
      throw Exception('请先登录 Hanime1 账号');
    }
    return uid;
  }

  Future<HanimeVideoDetail> toggleNativeLike(
    HanimeVideoDetail detail, {
    bool isPositive = true,
  }) async {
    final token = _requireToken(detail.csrfToken);
    final uid = _requireUserId(detail.currentUserId);
    await _sendRequest(
      url: 'like',
      method: 'POST',
      formData: {
        'like-foreign-id': detail.videoCode,
        'like-is-positive': isPositive ? '1' : '0',
        'like-status': detail.isLiked ? '1' : '',
        'unlike-status': detail.isUnliked ? '1' : '',
        'likes-count': detail.likesCount.toString(),
        'unlikes-count': detail.unlikesCount.toString(),
        '_token': token,
        'like-user-id': uid,
      },
      extraHeaders: {
        'X-CSRF-TOKEN': token,
        'X-Requested-With': 'XMLHttpRequest',
      },
    );

    if (isPositive) {
      final nextLiked = !detail.isLiked;
      final nextUnliked = nextLiked ? false : detail.isUnliked;
      final nextLikesCount = detail.likesCount + (nextLiked ? 1 : -1);
      final nextUnlikesCount = (nextLiked && detail.isUnliked)
          ? (detail.unlikesCount > 0 ? detail.unlikesCount - 1 : 0)
          : detail.unlikesCount;
      return detail.copyWith(
        isLiked: nextLiked,
        isUnliked: nextUnliked,
        likesCount: nextLikesCount < 0 ? 0 : nextLikesCount,
        unlikesCount: nextUnlikesCount,
      );
    } else {
      final nextUnliked = !detail.isUnliked;
      final nextLiked = nextUnliked ? false : detail.isLiked;
      final nextUnlikesCount = detail.unlikesCount + (nextUnliked ? 1 : -1);
      final nextLikesCount = (nextUnliked && detail.isLiked)
          ? (detail.likesCount > 0 ? detail.likesCount - 1 : 0)
          : detail.likesCount;
      return detail.copyWith(
        isLiked: nextLiked,
        isUnliked: nextUnliked,
        likesCount: nextLikesCount,
        unlikesCount: nextUnlikesCount < 0 ? 0 : nextUnlikesCount,
      );
    }
  }

  Future<void> removeFromMyLikes(String videoCode) async {
    final token = _requireToken();
    final uid = _requireUserId();
    await _sendRequest(
      url: 'like',
      method: 'POST',
      formData: {
        'like-foreign-id': videoCode,
        'like-status': '1',
        '_token': token,
        'like-user-id': uid,
        'like-is-positive': '1',
      },
      extraHeaders: {
        'X-CSRF-TOKEN': token,
        'X-Requested-With': 'XMLHttpRequest',
      },
    );
  }

  Future<void> toggleSaveToPlaylist({
    required String videoCode,
    required String listCode,
    required bool isChecked,
    String? tokenOverride,
  }) async {
    final token = _requireToken(tokenOverride);
    await _sendRequest(
      url: 'save',
      method: 'POST',
      formData: {
        '_token': token,
        'input_id': listCode,
        'video_id': videoCode,
        'is_checked': isChecked.toString(),
        'user_id': '',
      },
      extraHeaders: {
        'X-CSRF-TOKEN': token,
        'X-Requested-With': 'XMLHttpRequest',
      },
    );
  }

  Future<void> createPlaylist({
    required String title,
    String description = '',
    String videoCode = '',
  }) async {
    final token = _requireToken();
    await _sendRequest(
      url: 'createPlaylist',
      method: 'POST',
      formData: {
        '_token': token,
        'create-playlist-video-id': videoCode,
        'playlist-title': title.trim(),
        'playlist-description': description.trim(),
      },
      extraHeaders: {'X-CSRF-TOKEN': token},
      allowedStatuses: const [302, 500],
    );
  }

  Future<void> deletePlaylist({
    required String listCode,
    required String title,
    String description = '',
  }) async {
    final token = _requireToken();
    await _sendRequest(
      url: 'playlist/$listCode',
      method: 'POST',
      formData: {
        '_method': 'PUT',
        '_token': token,
        'playlist-title': title,
        'playlist-description': description,
        'playlist-delete': 'on',
      },
      extraHeaders: {'X-CSRF-TOKEN': token},
      allowedStatuses: const [302],
      followRedirects: false,
    );
  }

  Future<void> removePlaylistItem(String playlistItemId) async {
    final token = _requireToken();
    await _sendRequest(
      url: 'playlist/items/$playlistItemId',
      method: 'DELETE',
      extraHeaders: {
        'Accept': 'application/json',
        'X-CSRF-TOKEN': token,
        'X-Requested-With': 'XMLHttpRequest',
      },
    );
  }

  Future<HanimeArtistInfo> toggleSubscribe(
    HanimeArtistInfo artist, {
    String? tokenOverride,
  }) async {
    final token = _requireToken(tokenOverride);
    final uid = _requireUserId(artist.userId);
    final aid = artist.artistId;
    if (aid == null || aid.isEmpty) {
      throw Exception('该作者暂不支持订阅');
    }
    await _sendRequest(
      url: 'subscribe',
      method: 'POST',
      formData: {
        '_token': token,
        'subscribe-user-id': uid,
        'subscribe-artist-id': aid,
        'subscribe-status': artist.isSubscribed ? '1' : '',
      },
      extraHeaders: {
        'X-CSRF-TOKEN': token,
        'X-Requested-With': 'XMLHttpRequest',
      },
    );
    return artist.copyWith(isSubscribed: !artist.isSubscribed);
  }

  Future<HanimePagedVideos> fetchMyLikes({int page = 1}) async {
    final uid = _requireUserId();
    final res = await _sendRequest(
      url: 'user/$uid/likes',
      queryParameters: {'page': page},
    );
    final parsed = HanimeHtmlParser.parseMyListPage(res.body, baseUrl.value);
    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      csrfToken.value = parsed.csrfToken!;
    }
    return parsed;
  }

  Future<HanimePagedVideos> fetchWatchLater({int page = 1}) async {
    final uid = _requireUserId();
    final res = await _sendRequest(
      url: 'user/$uid/saves',
      queryParameters: {'page': page},
    );
    final parsed = HanimeHtmlParser.parseMyListPage(res.body, baseUrl.value);
    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      csrfToken.value = parsed.csrfToken!;
    }
    return parsed;
  }

  Future<HanimePagedVideos> fetchOnlineHistory({
    int page = 1,
    String sort = 'latest',
  }) async {
    final uid = _requireUserId();
    final res = await _sendRequest(
      url: 'user/$uid/histories',
      queryParameters: {'sort': sort, 'page': page},
    );
    final parsed = HanimeHtmlParser.parseMyListPage(res.body, baseUrl.value);
    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      csrfToken.value = parsed.csrfToken!;
    }
    return parsed;
  }

  Future<HanimePagedPlaylists> fetchMyPlaylists({int page = 1}) async {
    final uid = _requireUserId();
    final res = await _sendRequest(
      url: 'user/$uid/playlists',
      queryParameters: {'page': page},
    );
    final parsed = HanimeHtmlParser.parsePlaylistsPage(res.body, baseUrl.value);
    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      csrfToken.value = parsed.csrfToken!;
    }
    return parsed;
  }

  Future<HanimePagedVideos> fetchPlaylistVideos(
    String listCode, {
    int page = 1,
  }) async {
    final res = await _sendRequest(
      url: 'playlist',
      queryParameters: {'list': listCode, 'page': page},
    );
    final parsed = HanimeHtmlParser.parsePlaylistDetailPage(
      res.body,
      baseUrl.value,
    );
    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      csrfToken.value = parsed.csrfToken!;
    }
    return parsed;
  }

  Future<HanimeSubscriptionsData> fetchSubscriptions({int page = 1}) async {
    final res = await _sendRequest(
      url: 'subscriptions',
      queryParameters: {'page': page},
    );
    return HanimeHtmlParser.parseSubscriptionsPage(res.body, baseUrl.value);
  }

  // -------------------- 评论 --------------------

  Future<HanimeCommentsPage> fetchComments(
    String videoCode, {
    int? offset,
  }) async {
    final res = await _sendRequest(
      url: 'loadComment',
      queryParameters: {'type': 'video', 'id': videoCode, 'offset': ?offset},
      extraHeaders: {'Accept': 'application/json'},
    );
    final parsed = offset == null
        ? HanimeHtmlParser.parseCommentsFirstBatch(res.body, baseUrl.value)
        : HanimeHtmlParser.parseCommentsNextBatch(res.body, baseUrl.value);
    if (parsed.csrfToken != null && parsed.csrfToken!.isNotEmpty) {
      csrfToken.value = parsed.csrfToken!;
    }
    return parsed;
  }

  Future<List<HanimeCommentItem>> fetchReplies(String commentId) async {
    final res = await _sendRequest(
      url: 'loadReplies',
      queryParameters: {'id': commentId},
      extraHeaders: {'Accept': 'application/json'},
    );
    return HanimeHtmlParser.parseReplies(res.body, baseUrl.value);
  }

  Future<HanimeCommentItem?> postComment({
    required String videoCode,
    required String text,
    String? tokenOverride,
    String? userIdOverride,
  }) async {
    final token = _requireToken(tokenOverride);
    final uid = _requireUserId(userIdOverride);
    final res = await _sendRequest(
      url: 'createComment',
      method: 'POST',
      formData: {
        '_token': token,
        'comment-user-id': uid,
        'comment-type': 'video',
        'comment-foreign-id': videoCode,
        'comment-text': text.trim(),
        'comment-count': '1',
      },
      extraHeaders: {
        'X-CSRF-TOKEN': token,
        'Accept': 'application/json',
        'X-Requested-With': 'XMLHttpRequest',
      },
    );
    return HanimeHtmlParser.parsePostedComment(res.body, baseUrl.value);
  }
}
