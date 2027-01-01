import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_html_parser.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/hanime/services/hanime_webview_bridge.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// Hanime1 认证与过盾页：
/// 1. 内置浏览器登录：使用设备原生 WebView UA（与 Sec-CH-UA / cf_clearance 完全对齐），
///    通过「重定向拦截 + onLoadStop + 1.2s DOM 登录态轮询」三重自动检测，
///    登录完成后直接从页面 DOM 读取用户信息并回写完整 Cookie，彻底避免登录完不自动生效或被 Dio 黄盾误杀！
/// 2. 账号密码直接登录
/// 3. 手动粘贴浏览器 Cookie 导入
class HanimeLoginPage extends StatefulWidget {
  const HanimeLoginPage({super.key});

  @override
  State<HanimeLoginPage> createState() => _HanimeLoginPageState();
}

class _HanimeLoginPageState extends State<HanimeLoginPage>
    with SingleTickerProviderStateMixin {
  final HanimeNetworkService _api = HanimeNetworkService.to;
  final HanimeWebViewBridge _bridge = HanimeWebViewBridge.instance;
  late final TabController _tabController;

  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _cookieController = TextEditingController();

  InAppWebViewController? _webController;
  Timer? _loginPollTimer;
  bool _submitting = false;
  bool _capturing = false;
  bool _completed = false;
  double _webProgress = 0;
  String _statusTip = '请在下方页面完成登录或人机验证，登录成功后将自动识别并返回';

  static final RegExp _userIdRegex = RegExp(r'/user/(\d+)');

  static bool get _supportsEmbeddedWebView =>
      io.Platform.isAndroid ||
      io.Platform.isIOS ||
      io.Platform.isMacOS ||
      io.Platform.isWindows;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    if (_supportsEmbeddedWebView) {
      // 每 1.2 秒静默探测 WebView 内是否已登录成功（兼容各种重定向与 CF 过渡页）
      _loginPollTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) {
        if (_tabController.index == 0 && !_completed && !_capturing) {
          _probeAndCaptureIfLoggedIn(manualTrigger: false);
        }
      });
    }
  }

  @override
  void dispose() {
    _loginPollTimer?.cancel();
    _tabController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _cookieController.dispose();
    super.dispose();
  }

  /// 在 WebView DOM 中探测当前页面是否已处于 Hanime1 登录态，直接提取用户名/UID/头像/CSRF
  Future<_WebLoginProbe?> _probeWebViewDom() async {
    final ctrl = _webController;
    if (ctrl == null) return null;
    try {
      const js = '''
      (function() {
        try {
          var title = (document.title || '').toLowerCase();
          var isChallenge = !!(
            document.getElementById('challenge-form') ||
            document.querySelector('.cf-turnstile') ||
            title.indexOf('just a moment') !== -1 ||
            title.indexOf('attention required') !== -1
          );
          var nameEl = document.getElementById('user-modal-name');
          var trigger = document.getElementById('user-modal-trigger');
          var avatarEl = document.querySelector('#user-modal-dp-wrapper img');
          var tokenInput = document.querySelector('input[name="_token"]');
          var tokenMeta = document.querySelector('meta[name="csrf-token"]');
          var name = nameEl ? (nameEl.innerText || nameEl.textContent || '').trim() : '';
          var href = trigger ? (trigger.getAttribute('href') || '') : '';
          var avatar = avatarEl ? (avatarEl.getAttribute('src') || avatarEl.src || '') : '';
          var token = (tokenInput && tokenInput.value) ? tokenInput.value : (tokenMeta ? (tokenMeta.getAttribute('content') || '') : '');
          var isLoginPage = location.pathname.indexOf('/login') === 0;
          var hasUserHref = /\\/user\\/\\d+/.test(href);
          return JSON.stringify({
            url: location.href,
            isChallenge: isChallenge,
            isLoginPage: isLoginPage,
            name: name,
            href: href,
            avatar: avatar,
            token: token,
            loggedIn: !isChallenge && !isLoginPage && name.length > 0 && hasUserHref
          });
        } catch (e) {
          return '';
        }
      })();
      ''';
      final raw = await ctrl.evaluateJavascript(source: js);
      if (raw == null) return null;
      final str = raw.toString().trim();
      if (str.isEmpty || str == 'null') return null;
      final decoded = jsonDecode(str);
      if (decoded is! Map) return null;
      final url = decoded['url']?.toString() ?? '';
      final href = decoded['href']?.toString() ?? '';
      final name = decoded['name']?.toString().trim() ?? '';
      final avatarRaw = decoded['avatar']?.toString().trim() ?? '';
      final token = decoded['token']?.toString().trim() ?? '';
      final userId = _userIdRegex.firstMatch(href)?.group(1);
      final loggedIn = decoded['loggedIn'] == true;
      final isChallenge = decoded['isChallenge'] == true;
      final isLoginPage = decoded['isLoginPage'] == true;

      return _WebLoginProbe(
        url: url,
        isChallenge: isChallenge,
        isLoginPage: isLoginPage,
        loggedIn: loggedIn,
        userInfo: loggedIn
            ? HanimeUserInfo(
                userId: userId,
                username: name,
                avatarUrl: avatarRaw.isEmpty
                    ? null
                    : HanimeHtmlParser.resolveUrl(avatarRaw, _api.baseUrl.value),
                isLoggedIn: true,
              )
            : null,
        csrfToken: token.isEmpty ? null : token,
      );
    } catch (_) {
      return null;
    }
  }

  Future<String> _collectAllWebViewCookies(String? currentUrl) async {
    final merged = await _bridge.readCookiesFromWebView(
      _api.baseUrl.value,
      extraUrl: currentUrl,
    );
    try {
      final jsCookies = await _webController?.evaluateJavascript(
        source: 'document.cookie',
      );
      if (jsCookies is String && jsCookies.isNotEmpty) {
        for (final part in jsCookies.split(';')) {
          final idx = part.indexOf('=');
          if (idx <= 0) continue;
          final k = part.substring(0, idx).trim();
          final v = part.substring(idx + 1).trim();
          if (k.isNotEmpty) merged.putIfAbsent(k, () => v);
        }
      }
    } catch (_) {}
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  Future<void> _probeAndCaptureIfLoggedIn({required bool manualTrigger}) async {
    if (_capturing || _completed) return;
    _capturing = true;
    try {
      final probe = await _probeWebViewDom();

      // 若是自动轮询且尚未检测到已登录，则安静等待
      if (!manualTrigger && (probe == null || !probe.loggedIn)) {
        if (probe != null && mounted) {
          if (probe.isChallenge) {
            setState(() => _statusTip = '正在通过 Cloudflare 安全验证，请稍候或点击勾选框...');
          } else if (probe.isLoginPage) {
            setState(() => _statusTip = '请输入账号密码登录，登录成功后将自动识别并跳转返回');
          }
        }
        return;
      }

      // 如果用户手动点了「同步并返回」，但当前停在登录页且没登上去，先试着切回首页检查一次 Cookie 是否其实已生效
      if (manualTrigger && (probe == null || !probe.loggedIn)) {
        final cookieStr = await _collectAllWebViewCookies(probe?.url);
        if (cookieStr.isEmpty) {
          showAppToast('尚未检测到有效 Cookie，请先完成登录或验证', type: AppToastType.warning);
          return;
        }
        final ok = await _api.saveLoginCookies(cookieStr);
        if (!mounted) return;
        _completed = true;
        _loginPollTimer?.cancel();
        showAppToast(
          ok
              ? 'Hanime1 登录成功：${_api.currentUser.value.username ?? ""}'
              : '已同步过盾凭证（暂未识别到登录态，如已登录请先点进首页再点同步）',
          type: ok ? AppToastType.success : AppToastType.info,
        );
        Navigator.of(context).pop(true);
        return;
      }

      // 确认 DOM 已登录：直接采集全部 Cookie 并直写解析好的用户信息（绝不被 Dio 黄盾误杀！）
      final cookieStr = await _collectAllWebViewCookies(probe!.url);
      await _api.applyWebViewLoginResult(
        rawCookie: cookieStr,
        parsedUser: probe.userInfo,
        parsedCsrfToken: probe.csrfToken,
      );
      if (!mounted) return;
      _completed = true;
      _loginPollTimer?.cancel();
      showAppToast(
        'Hanime1 登录成功：${probe.userInfo?.username ?? ""}',
        type: AppToastType.success,
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (manualTrigger) {
        showAppToast('同步凭证失败: $e', type: AppToastType.error);
      }
    } finally {
      _capturing = false;
    }
  }

  Future<void> _clearWebCookiesAndReload() async {
    try {
      await CookieManager.instance().deleteAllCookies();
      await _bridge.reset();
      await _webController?.loadUrl(
        urlRequest: URLRequest(url: WebUri('${_api.baseUrl.value}login')),
      );
      if (mounted) {
        setState(() => _statusTip = '已清空缓存并重新加载登录页');
      }
      showAppToast('已清空内置浏览器缓存并重新加载', type: AppToastType.info);
    } catch (_) {}
  }

  Future<void> _submitFormLogin() async {
    if (_emailController.text.trim().isEmpty ||
        _passwordController.text.isEmpty) {
      showAppToast('请输入邮箱和密码', type: AppToastType.warning);
      return;
    }
    setState(() => _submitting = true);
    try {
      await _api.loginWithCredentials(
        _emailController.text.trim(),
        _passwordController.text,
      );
      if (!mounted) return;
      _completed = true;
      showAppToast(
        'Hanime1 登录成功：${_api.currentUser.value.username ?? ""}',
        type: AppToastType.success,
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      showAppToast(
        e.toString().replaceFirst('Exception: ', ''),
        type: AppToastType.error,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitManualCookie() async {
    final raw = _cookieController.text.trim();
    if (raw.length < 10) {
      showAppToast('请粘贴完整的 Cookie 字符串', type: AppToastType.warning);
      return;
    }
    setState(() => _submitting = true);
    try {
      final ok = await _api.saveLoginCookies(raw);
      if (!mounted) return;
      showAppToast(
        ok
            ? '登录成功：${_api.currentUser.value.username ?? ""}'
            : 'Cookie 已保存，但未能识别到已登录账号（请检查是否包含 hanime1_session）',
        type: ok ? AppToastType.success : AppToastType.warning,
      );
      if (ok) {
        _completed = true;
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      showAppToast('导入失败: $e', type: AppToastType.error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loginUrl = '${_api.baseUrl.value}login';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Hanime1 登录与过盾'),
        actions: [
          IconButton(
            tooltip: '清除缓存重载',
            icon: const Icon(Icons.cleaning_services_outlined, size: 20),
            onPressed: _clearWebCookiesAndReload,
          ),
          TextButton.icon(
            onPressed: () => _probeAndCaptureIfLoggedIn(manualTrigger: true),
            icon: const Icon(Icons.check_circle_outline, size: 18),
            label: const Text('同步并返回'),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: '浏览器登录'),
            Tab(text: '账号密码'),
            Tab(text: '导入 Cookie'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          // Tab 1: 内置 WebView（使用系统原生真实 UA，不伪造假版本，与 Sec-CH-UA 完全一致）
          Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: Row(
                  children: [
                    const Icon(Icons.info_outline, size: 16),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _statusTip,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                  ],
                ),
              ),
              if (_webProgress < 1.0)
                LinearProgressIndicator(value: _webProgress),
              Expanded(
                child: _supportsEmbeddedWebView
                    ? InAppWebView(
                        initialUrlRequest: URLRequest(url: WebUri(loginUrl)),
                        initialSettings: InAppWebViewSettings(
                          // 刻意不写死假 Chrome 版本号，沿用系统真实 WebView UA 对齐 Sec-CH-UA 与 cf_clearance
                          javaScriptEnabled: true,
                          domStorageEnabled: true,
                          databaseEnabled: true,
                          thirdPartyCookiesEnabled: true,
                          useShouldOverrideUrlLoading: true,
                          javaScriptCanOpenWindowsAutomatically: true,
                          mixedContentMode:
                              MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                          clearCache: false,
                        ),
                        onWebViewCreated: (controller) {
                          _webController = controller;
                        },
                        onProgressChanged: (_, progress) {
                          if (mounted) {
                            setState(() => _webProgress = progress / 100.0);
                          }
                        },
                        shouldOverrideUrlLoading:
                            (controller, navigationAction) async {
                          return NavigationActionPolicy.ALLOW;
                        },
                        onLoadStop: (controller, url) async {
                          await _probeAndCaptureIfLoggedIn(
                            manualTrigger: false,
                          );
                        },
                      )
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.public_rounded, size: 48),
                              const SizedBox(height: 12),
                              const Text(
                                '当前桌面平台请使用「账号密码」或「导入 Cookie」登录',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: () {
                                  final uri = Uri.tryParse(loginUrl);
                                  if (uri != null) {
                                    launchUrl(
                                      uri,
                                      mode: LaunchMode.externalApplication,
                                    );
                                  }
                                },
                                icon: const Icon(Icons.open_in_new_rounded),
                                label: const Text('在浏览器中打开登录页'),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
            ],
          ),
          // Tab 2: 表单登录
          ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Text(
                '提示：推荐优先使用「浏览器登录」标签页，会自动兼容 Cloudflare 验证并在登录成功后自动同步返回。',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: '邮箱 / 账号',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passwordController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '密码',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _submitting ? null : _submitFormLogin,
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('登录 Hanime1'),
              ),
            ],
          ),
          // Tab 3: 手动导入 Cookie
          ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Text(
                '如果你已在同设备浏览器中登录了 hanime1.me，也可复制浏览器完整 Cookie（包含 hanime1_session / remember_web_* / cf_clearance）粘贴到此一键登录。',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _cookieController,
                maxLines: 6,
                decoration: const InputDecoration(
                  hintText:
                      'hanime1_session=...; XSRF-TOKEN=...; cf_clearance=...;',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _submitting ? null : _submitManualCookie,
                child: const Text('保存并验证 Cookie'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WebLoginProbe {
  final String url;
  final bool isChallenge;
  final bool isLoginPage;
  final bool loggedIn;
  final HanimeUserInfo? userInfo;
  final String? csrfToken;

  const _WebLoginProbe({
    required this.url,
    required this.isChallenge,
    required this.isLoginPage,
    required this.loggedIn,
    this.userInfo,
    this.csrfToken,
  });
}
