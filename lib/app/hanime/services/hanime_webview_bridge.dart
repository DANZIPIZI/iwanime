import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:i_iwara/app/routes/app_router.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:material_ui/material_ui.dart';

class HanimeRuntimeWatchExtraction {
  final String? renderedHtml;
  final List<({String url, String resolution, String mimeType})> sources;
  final bool isCloudflareChallenge;

  const HanimeRuntimeWatchExtraction({
    this.renderedHtml,
    this.sources = const [],
    this.isCloudflareChallenge = false,
  });
}

class HanimeHttpResult {
  final int statusCode;
  final String body;
  final String finalUrl;
  final String? cfMitigated;

  const HanimeHttpResult({
    required this.statusCode,
    required this.body,
    required this.finalUrl,
    this.cfMitigated,
  });

  bool get isCloudflareChallenge =>
      HanimeWebViewBridge.isCloudflareChallengeResponse(
        statusCode: statusCode,
        body: body,
        cfMitigated: cfMitigated,
      );
}

/// Hanime1 Chromium WebView 精简高速桥接与自动过盾引擎：
/// - 在 Android/iOS 上使用系统真实 WebView UA（不伪造假版本，保证 UA / Sec-CH-UA / cf_clearance 完全对齐）
/// - 无头 Chromium 屏蔽图片、字体与第三方广告脚本，大幅加快首屏停泊速度，并直接复用停泊首屏 HTML
/// - 遇到必须人工点击的 Turnstile 盾时，自动弹出全屏交互式过盾页，过盾后自动回写并续跑原请求
class HanimeWebViewBridge {
  HanimeWebViewBridge._();
  static final HanimeWebViewBridge instance = HanimeWebViewBridge._();

  static const String _tag = 'HanimeWebViewBridge';
  static const String fallbackDesktopUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';

  static final List<String> _blockedAdHosts = <String>[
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
  ];

  static final RegExp _blockedAssetExt = RegExp(
    r'\.(?:jpg|jpeg|png|gif|webp|avif|svg|ico|woff|woff2|ttf|otf|mp4|webm|m3u8|ts)(?:$|\?)',
    caseSensitive: false,
  );

  Future<String>? _uaFuture;
  String? _resolvedUa;

  HeadlessInAppWebView? _headless;
  InAppWebViewController? _controller;
  String? _parkedOrigin;
  String? _lastBootHtml;
  DateTime? _lastBootHtmlAt;
  Completer<bool>? _bootCompleter;
  Completer<bool>? _interactiveCompleter;

  bool get isSupported =>
      io.Platform.isAndroid || io.Platform.isIOS || io.Platform.isMacOS;

  bool get isWarm => _controller != null && _parkedOrigin != null;

  /// 获取设备真实 WebView User-Agent（与系统 WebView 内核及 Sec-CH-UA 100% 一致）
  Future<String> resolveUserAgent() {
    if (_resolvedUa != null && _resolvedUa!.isNotEmpty) {
      return Future.value(_resolvedUa!);
    }
    return _uaFuture ??= () async {
      if (isSupported) {
        try {
          final ua = await InAppWebViewController.getDefaultUserAgent();
          if (ua.isNotEmpty) {
            _resolvedUa = ua;
            return ua;
          }
        } catch (e) {
          LogUtils.w('读取系统 WebView 默认 UA 失败: $e', _tag);
        }
      }
      _resolvedUa = fallbackDesktopUa;
      return fallbackDesktopUa;
    }();
  }

  /// 精准判定响应或 HTML 是否为 Cloudflare 黄盾/人机验证页
  static bool isCloudflareChallengeResponse({
    required int statusCode,
    required String body,
    String? cfMitigated,
  }) {
    if ((cfMitigated ?? '').toLowerCase().contains('challenge')) {
      return true;
    }
    if (statusCode == 403 || statusCode == 503) {
      final lower = body.toLowerCase();
      if (lower.contains('_cf_chl_opt') ||
          lower.contains('challenge-platform') ||
          lower.contains('cf-turnstile') ||
          lower.contains('just a moment') ||
          lower.contains('challenge-form') ||
          lower.contains('attention required') ||
          body.contains('请稍候') ||
          body.contains('驗證您是人類') ||
          body.contains('验证您是真人')) {
        return true;
      }
    }
    return false;
  }

  static bool looksLikeChallengeHtml(String? html) {
    if (html == null || html.trim().isEmpty) return true;
    final lower = html.toLowerCase();
    if (lower.contains('_cf_chl_opt') ||
        lower.contains('challenge-platform') ||
        lower.contains('id="challenge-form"') ||
        lower.contains("id='challenge-form'")) {
      return true;
    }
    final titleMatch = RegExp(
      r'<title[^>]*>([\s\S]*?)</title>',
      caseSensitive: false,
    ).firstMatch(html);
    final title = (titleMatch?.group(1) ?? '').trim().toLowerCase();
    if (title.isEmpty) return true;
    if (title.contains('just a moment') ||
        title.contains('cloudflare') ||
        title.contains('attention required') ||
        title.contains('请稍候') ||
        title.contains('請稍候')) {
      return true;
    }
    return false;
  }

  static bool _shouldBlockResourceInHeadless(String url) {
    final lower = url.toLowerCase();
    // 放行 Cloudflare 挑战脚本与主站文档/API
    if (lower.contains('challenges.cloudflare.com') ||
        lower.contains('/cdn-cgi/')) {
      return false;
    }
    for (final host in _blockedAdHosts) {
      if (lower.contains(host)) return true;
    }
    if (_blockedAssetExt.hasMatch(lower)) return true;
    return false;
  }

  static final RegExp _runtimeNonMediaExt = RegExp(
    r'\.(?:jpg|jpeg|png|gif|webp|avif|svg|ico|css|js|woff|woff2|ttf|otf|vtt|srt|ass)(?:$|[?#])',
    caseSensitive: false,
  );

  /// 判定运行时网络请求或资源项是否为真实视频流地址（供无头 Chromium 嗅探兜底使用）
  static bool looksLikeRuntimeMediaUrl(String? rawUrl) {
    if (rawUrl == null) return false;
    final lower = rawUrl.trim().toLowerCase();
    if (lower.isEmpty ||
        lower.startsWith('blob:') ||
        lower.startsWith('data:') ||
        lower.startsWith('javascript:') ||
        lower.contains('placeholder')) {
      return false;
    }
    for (final host in _blockedAdHosts) {
      if (lower.contains(host)) return false;
    }
    if (_runtimeNonMediaExt.hasMatch(lower)) return false;
    return lower.contains('.mp4') ||
        lower.contains('.m3u8') ||
        lower.contains('.webm') ||
        lower.contains('vdownload.hembed.com') ||
        lower.contains('.rsc.cdn77.org') ||
        lower.contains('.cdn2020.com');
  }

  /// 终极自愈兜底：当静态 HTML/脚本解析均未拿到播放源时（例如未来网站改版、混淆 JS 或动态拉流），
  /// 启动一次短生命周期隔离无头 Chromium 加载观看页，执行页面官方脚本后同步提取：
  /// 1) 渲染后 `<video>`/`<source>` 的真实 DOM 属性（`currentSrc` / `src` / `data-*`）与播放器对象；
  /// 2) 页面实际发出的 `.mp4`/`.m3u8` 网络请求（嗅探捕获后立即拦截 204 省流）；
  /// 3) 执行完 JS 后的完整 HTML，确保元数据与播放源一并自愈。
  Future<HanimeRuntimeWatchExtraction?> extractWatchPageViaChromium(
    String watchUrl, {
    Duration timeout = const Duration(seconds: 11),
  }) async {
    if (!isSupported) return null;

    final completer = Completer<HanimeRuntimeWatchExtraction?>();
    final sniffed = <({String url, String resolution, String mimeType})>[];
    final seenUrls = <String>{};
    HeadlessInAppWebView? extractor;
    InAppWebViewController? ctrl;
    bool probing = false;

    void recordSniffed(
      String? url, {
      String resolution = '',
      String mimeType = '',
    }) {
      if (!looksLikeRuntimeMediaUrl(url)) return;
      final normalized = url!.trim();
      if (seenUrls.add(normalized)) {
        sniffed.add((
          url: normalized,
          resolution: resolution,
          mimeType: mimeType,
        ));
      }
    }

    Future<void> probeRenderedDom() async {
      if (probing || completer.isCompleted || ctrl == null) return;
      probing = true;
      try {
        const jsInspect = r'''
          const results = [];
          const seen = new Set();
          const push = (u, res, mime) => {
            if (!u || typeof u !== 'string') return;
            const t = u.trim();
            if (!t || t.startsWith('blob:') || t.startsWith('data:') || t.startsWith('javascript:')) return;
            if (seen.has(t)) return;
            seen.add(t);
            results.push({ url: t, resolution: String(res || ''), mimeType: String(mime || '') });
          };
          const nodes = document.querySelectorAll('video, video source, source');
          for (const el of nodes) {
            const res = el.getAttribute('size') || el.getAttribute('data-size') || el.getAttribute('label') || el.getAttribute('data-label') || '';
            const mime = el.getAttribute('type') || '';
            if (el.currentSrc) push(el.currentSrc, res, mime);
            if (el.src) push(el.src, res, mime);
            for (const attr of Array.from(el.attributes || [])) {
              const name = (attr.name || '').toLowerCase();
              if (name === 'src' || name === 'data-src' || name.startsWith('data-')) {
                const v = (attr.value || '').trim();
                if (v && (name === 'src' || name === 'data-src' || /\.(mp4|m3u8|webm)|vdownload|cdn77|cdn2020/i.test(v))) {
                  push(v, res, mime);
                }
              }
            }
          }
          try {
            const p = window.player;
            const srcs = p && p.source && Array.isArray(p.source.sources) ? p.source.sources : [];
            for (const s of srcs) {
              if (s && s.src) push(s.src, s.size || s.label || '', s.type || '');
            }
          } catch (_) {}
          try {
            for (const e of performance.getEntriesByType('resource') || []) {
              if (e && e.name && /\.(mp4|m3u8|webm)|vdownload\.hembed\.com|\.rsc\.cdn77\.org|\.cdn2020\.com/i.test(e.name)) {
                push(e.name, '', '');
              }
            }
          } catch (_) {}
          return JSON.stringify({
            html: document.documentElement ? document.documentElement.outerHTML : '',
            sources: results
          });
        ''';

        bool sawChallenge = false;
        String? lastHtml;

        for (int attempt = 0; attempt < 10 && !completer.isCompleted; attempt++) {
          final activeCtrl = ctrl;
          if (activeCtrl == null) break;
          final callRes = await activeCtrl.callAsyncJavaScript(
            functionBody: jsInspect,
          );
          if (callRes != null && callRes.error == null && callRes.value != null) {
            final decoded = jsonDecode(callRes.value.toString());
            if (decoded is Map) {
              final html = decoded['html']?.toString() ?? '';
              lastHtml = html;
              if (looksLikeChallengeHtml(html)) {
                sawChallenge = true;
                await Future<void>.delayed(const Duration(milliseconds: 450));
                continue;
              }
              sawChallenge = false;
              final rawList = decoded['sources'];
              if (rawList is List) {
                for (final item in rawList) {
                  if (item is Map) {
                    recordSniffed(
                      item['url']?.toString(),
                      resolution: item['resolution']?.toString() ?? '',
                      mimeType: item['mimeType']?.toString() ?? '',
                    );
                  }
                }
              }
              if (sniffed.isNotEmpty) {
                if (!completer.isCompleted) {
                  completer.complete(
                    HanimeRuntimeWatchExtraction(
                      renderedHtml: html,
                      sources: List.unmodifiable(sniffed),
                    ),
                  );
                }
                return;
              }
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }

        if (!completer.isCompleted) {
          completer.complete(
            HanimeRuntimeWatchExtraction(
              renderedHtml: lastHtml,
              sources: List.unmodifiable(sniffed),
              isCloudflareChallenge: sawChallenge && sniffed.isEmpty,
            ),
          );
        }
      } catch (e) {
        LogUtils.w('无头 Chromium 提取视频页失败: $e', _tag);
        if (!completer.isCompleted) {
          completer.complete(
            sniffed.isNotEmpty
                ? HanimeRuntimeWatchExtraction(
                    sources: List.unmodifiable(sniffed),
                  )
                : null,
          );
        }
      } finally {
        probing = false;
      }
    }

    extractor = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(watchUrl)),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        domStorageEnabled: true,
        databaseEnabled: true,
        thirdPartyCookiesEnabled: true,
        blockNetworkImage: true,
        loadsImagesAutomatically: false,
        cacheEnabled: true,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        mediaPlaybackRequiresUserGesture: true,
      ),
      shouldInterceptRequest: (controller, request) async {
        final reqUrl = request.url.toString();
        if (looksLikeRuntimeMediaUrl(reqUrl)) {
          recordSniffed(reqUrl);
          // 捕获视频直链后立即返回 204 拦截，防止 WebView 消耗流量拉取视频本体
          return WebResourceResponse(
            contentType: 'text/plain',
            contentEncoding: 'utf-8',
            statusCode: 204,
            reasonPhrase: 'Captured',
            data: Uint8List(0),
          );
        }
        if (_shouldBlockResourceInHeadless(reqUrl)) {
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
      onLoadResource: (controller, resource) {
        final u = resource.url?.toString();
        if (looksLikeRuntimeMediaUrl(u)) {
          recordSniffed(u);
        }
      },
      onWebViewCreated: (controller) {
        ctrl = controller;
      },
      onLoadStop: (controller, url) {
        unawaited(probeRenderedDom());
      },
    );

    try {
      await extractor.run();
      return await completer.future.timeout(
        timeout,
        onTimeout: () => sniffed.isNotEmpty
            ? HanimeRuntimeWatchExtraction(sources: List.unmodifiable(sniffed))
            : null,
      );
    } catch (e) {
      LogUtils.w('启动无头视频提取引擎异常: $e', _tag);
      return sniffed.isNotEmpty
          ? HanimeRuntimeWatchExtraction(sources: List.unmodifiable(sniffed))
          : null;
    } finally {
      ctrl = null;
      try {
        await extractor.dispose();
      } catch (_) {}
    }
  }

  /// 同步关键 Cookie（如 user_lang 或用户导入的 Cookie）到系统 WebView CookieManager
  Future<void> syncCookiesToWebView(
    String baseUrl,
    Map<String, String> cookies,
  ) async {
    if (!isSupported || cookies.isEmpty) return;
    try {
      final cm = CookieManager.instance();
      final uri = WebUri(baseUrl);
      final host = Uri.tryParse(baseUrl)?.host;
      for (final entry in cookies.entries) {
        if (entry.key.isEmpty) continue;
        await cm.setCookie(
          url: uri,
          name: entry.key,
          value: entry.value,
          domain: host != null ? '.$host' : null,
          path: '/',
          isSecure: baseUrl.startsWith('https'),
        );
      }
    } catch (e) {
      LogUtils.w('同步 Cookie 到 WebView 失败: $e', _tag);
    }
  }

  /// 从系统 WebView CookieManager 读取目标域名下的全部 Cookie
  Future<Map<String, String>> readCookiesFromWebView(
    String baseUrl, {
    String? extraUrl,
  }) async {
    final result = <String, String>{};
    if (!isSupported) return result;
    try {
      final cm = CookieManager.instance();
      final urls = <String>{
        baseUrl,
        if (extraUrl != null && extraUrl.startsWith('http')) extraUrl,
      };
      for (final u in urls) {
        try {
          final list = await cm.getCookies(url: WebUri(u));
          for (final c in list) {
            final v = c.value?.toString() ?? '';
            if (c.name.isNotEmpty && v.isNotEmpty) {
              result[c.name] = v;
            }
          }
        } catch (_) {}
      }
    } catch (e) {
      LogUtils.w('读取 WebView Cookie 失败: $e', _tag);
    }
    return result;
  }

  /// 重置常驻无头引擎（切换域名或退出登录时调用）
  Future<void> reset() async {
    final old = _headless;
    _headless = null;
    _controller = null;
    _parkedOrigin = null;
    _lastBootHtml = null;
    _lastBootHtmlAt = null;
    if (_bootCompleter != null && !_bootCompleter!.isCompleted) {
      _bootCompleter!.complete(false);
    }
    _bootCompleter = null;
    try {
      await old?.dispose();
    } catch (_) {}
  }

  /// 后台静默预热常驻无头 Chromium（仅停泊并屏蔽图片与广告，绝不弹任何交互式弹窗）
  Future<bool> warmupOriginSilently(String baseUrl) async {
    if (!isSupported) return false;
    try {
      await resolveUserAgent();
      return await _ensureParkedOnOrigin(baseUrl);
    } catch (e) {
      LogUtils.w('后台静默预热 Hanime 无头桥失败: $e', _tag);
      return false;
    }
  }

  /// 确保常驻无头 Chromium 实例已停泊在目标同源域名上（屏蔽图片与广告脚本，极速启动）
  Future<bool> _ensureParkedOnOrigin(String baseUrl) async {
    if (!isSupported) return false;
    final targetOrigin = Uri.parse(baseUrl).origin;
    if (_controller != null && _parkedOrigin == targetOrigin) {
      return true;
    }
    if (_bootCompleter != null) {
      return _bootCompleter!.future;
    }

    final completer = Completer<bool>();
    _bootCompleter = completer;

    await _disposeHeadlessOnly();

    final headless = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(baseUrl)),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        domStorageEnabled: true,
        databaseEnabled: true,
        thirdPartyCookiesEnabled: true,
        blockNetworkImage: true,
        loadsImagesAutomatically: false,
        cacheEnabled: true,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        mediaPlaybackRequiresUserGesture: true,
      ),
      shouldInterceptRequest: (controller, request) async {
        final reqUrl = request.url.toString();
        if (_shouldBlockResourceInHeadless(reqUrl)) {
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
      onWebViewCreated: (controller) {
        _controller = controller;
      },
      onLoadStop: (controller, url) async {
        if (completer.isCompleted) return;
        try {
          final html = await controller.getHtml();
          if (looksLikeChallengeHtml(html)) {
            return;
          }
          _parkedOrigin = targetOrigin;
          _lastBootHtml = html;
          _lastBootHtmlAt = DateTime.now();
          if (!completer.isCompleted) completer.complete(true);
        } catch (_) {}
      },
      onReceivedError: (controller, request, error) {
        if (request.isForMainFrame == true && !completer.isCompleted) {
          LogUtils.w('无头 WebView 停泊失败: ${error.description}', _tag);
        }
      },
    );

    _headless = headless;
    try {
      await headless.run();
      final ok = await completer.future.timeout(
        const Duration(seconds: 9),
        onTimeout: () => false,
      );
      if (!ok) {
        await _disposeHeadlessOnly();
      }
      return ok;
    } catch (e) {
      LogUtils.w('启动无头 WebView 异常: $e', _tag);
      await _disposeHeadlessOnly();
      return false;
    } finally {
      _bootCompleter = null;
    }
  }

  Future<void> _disposeHeadlessOnly() async {
    final old = _headless;
    _headless = null;
    _controller = null;
    _parkedOrigin = null;
    _lastBootHtml = null;
    _lastBootHtmlAt = null;
    try {
      await old?.dispose();
    } catch (_) {}
  }

  /// 在真实 Chromium 内核中发起同源 fetch（自动复用刚加载的首屏 HTML，避免二次请求）
  Future<HanimeHttpResult?> fetchViaChromium({
    required String baseUrl,
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    bool allowInteractiveSolve = true,
  }) async {
    if (!isSupported) return null;

    var ready = await _ensureParkedOnOrigin(baseUrl);
    if (!ready) {
      if (!allowInteractiveSolve) return null;
      final solved = await solveCloudflareInteractively(url);
      if (!solved) return null;
      ready = await _ensureParkedOnOrigin(baseUrl);
      if (!ready) return null;
    }

    // 刚完成冷启动或后台预热且目标正好是首页 GET：直接复用停泊首屏 HTML，省掉一次完整往返！
    if (method.toUpperCase() == 'GET' &&
        _isSameBaseHomeUrl(url, baseUrl) &&
        _lastBootHtml != null &&
        _lastBootHtmlAt != null &&
        DateTime.now().difference(_lastBootHtmlAt!).inSeconds < 60) {
      final html = _lastBootHtml!;
      _lastBootHtml = null;
      return HanimeHttpResult(
        statusCode: 200,
        body: html,
        finalUrl: baseUrl,
      );
    }

    final controller = _controller;
    if (controller == null) return null;

    var result = await _execJsFetch(
      controller: controller,
      url: url,
      method: method,
      headers: headers,
      body: body,
    );

    if (result != null &&
        result.isCloudflareChallenge &&
        allowInteractiveSolve) {
      final solved = await solveCloudflareInteractively(url);
      if (solved) {
        await _disposeHeadlessOnly();
        final rebooted = await _ensureParkedOnOrigin(baseUrl);
        if (rebooted && _controller != null) {
          result = await _execJsFetch(
            controller: _controller!,
            url: url,
            method: method,
            headers: headers,
            body: body,
          );
        }
      }
    }

    return result;
  }

  bool _isSameBaseHomeUrl(String url, String baseUrl) {
    final a = url.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');
    final b = baseUrl.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');
    return a == b;
  }

  Future<HanimeHttpResult?> _execJsFetch({
    required InAppWebViewController controller,
    required String url,
    required String method,
    Map<String, String>? headers,
    String? body,
  }) async {
    try {
      const jsBody = '''
        const opts = {
          method: method,
          credentials: 'include',
          redirect: 'follow',
          headers: headers || {},
        };
        if (body !== null && body !== undefined && method !== 'GET' && method !== 'HEAD') {
          opts.body = body;
        }
        const resp = await fetch(url, opts);
        const text = await resp.text();
        return JSON.stringify({
          status: resp.status,
          body: text,
          finalUrl: resp.url || url,
          cfMitigated: resp.headers.get('cf-mitigated') || ''
        });
      ''';

      final callRes = await controller.callAsyncJavaScript(
        functionBody: jsBody,
        arguments: <String, dynamic>{
          'url': url,
          'method': method.toUpperCase(),
          'headers': headers ?? <String, String>{},
          'body': body,
        },
      );

      if (callRes == null || callRes.error != null || callRes.value == null) {
        LogUtils.w('Chromium fetch 返回错误: ${callRes?.error}', _tag);
        return null;
      }

      final decoded = jsonDecode(callRes.value.toString());
      if (decoded is! Map) return null;
      return HanimeHttpResult(
        statusCode: (decoded['status'] as num?)?.toInt() ?? 0,
        body: decoded['body']?.toString() ?? '',
        finalUrl: decoded['finalUrl']?.toString() ?? url,
        cfMitigated: decoded['cfMitigated']?.toString(),
      );
    } catch (e) {
      LogUtils.w('Chromium fetch 异常: $e', _tag);
      return null;
    }
  }

  /// 弹出交互式 Cloudflare 过盾验证页（支持人工点选 Turnstile 复选框），通过后自动关闭
  Future<bool> solveCloudflareInteractively(String targetUrl) async {
    if (!isSupported) return false;
    if (_interactiveCompleter != null) {
      return _interactiveCompleter!.future;
    }

    final context = rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) return false;

    final completer = Completer<bool>();
    _interactiveCompleter = completer;

    try {
      final passed = await Navigator.of(context, rootNavigator: true).push<bool>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => _HanimeCloudflareVerifyPage(targetUrl: targetUrl),
        ),
      );
      final ok = passed == true;
      if (ok) {
        await _disposeHeadlessOnly();
      }
      if (!completer.isCompleted) completer.complete(ok);
      return ok;
    } catch (e) {
      LogUtils.w('打开交互式过盾页失败: $e', _tag);
      if (!completer.isCompleted) completer.complete(false);
      return false;
    } finally {
      _interactiveCompleter = null;
    }
  }
}

class _HanimeCloudflareVerifyPage extends StatefulWidget {
  final String targetUrl;

  const _HanimeCloudflareVerifyPage({required this.targetUrl});

  @override
  State<_HanimeCloudflareVerifyPage> createState() =>
      _HanimeCloudflareVerifyPageState();
}

class _HanimeCloudflareVerifyPageState
    extends State<_HanimeCloudflareVerifyPage> {
  InAppWebViewController? _controller;
  Timer? _pollTimer;
  double _progress = 0;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1000), (_) {
      _checkIfPassed();
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _checkIfPassed() async {
    if (_finished || _controller == null) return;
    try {
      final html = await _controller!.getHtml();
      if (html == null || HanimeWebViewBridge.looksLikeChallengeHtml(html)) {
        return;
      }
      if (html.length > 1200) {
        _complete(true);
      }
    } catch (_) {}
  }

  void _complete(bool ok) {
    if (_finished || !mounted) return;
    _finished = true;
    _pollTimer?.cancel();
    Navigator.of(context).pop(ok);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Hanime1 安全验证（过盾）'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => _complete(false),
        ),
        actions: [
          TextButton(
            onPressed: () => _complete(true),
            child: const Text('我已通过'),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: Text(
              '请等待页面自动完成或手动勾选人机验证，通过后将自动返回继续加载。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (_progress < 1.0) LinearProgressIndicator(value: _progress),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(widget.targetUrl)),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                domStorageEnabled: true,
                databaseEnabled: true,
                thirdPartyCookiesEnabled: true,
                javaScriptCanOpenWindowsAutomatically: true,
                mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
              ),
              onWebViewCreated: (c) => _controller = c,
              onProgressChanged: (_, p) {
                if (mounted) setState(() => _progress = p / 100.0);
              },
              onLoadStop: (_, _) => _checkIfPassed(),
            ),
          ),
        ],
      ),
    );
  }
}
