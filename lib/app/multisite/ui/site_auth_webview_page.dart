import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:i_iwara/app/multisite/adapters/hp_gallery_adapters.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 站点可见交互验证 / 登录页：
/// - 哔咔漫画提供原生账号密码登录表单（仅保存登录令牌，不落盘密码）
/// - 其余站点展示可见系统 WebView，由用户亲自完成登录/年龄确认/人机验证后同步会话 Cookie
///   并记录已验证主机以便后续请求复用系统 Chromium TLS 会话
class SiteAuthWebViewPage extends StatefulWidget {
  final AppSiteId siteId;
  final String? initialUrl;

  const SiteAuthWebViewPage({
    super.key,
    required this.siteId,
    this.initialUrl,
  });

  @override
  State<SiteAuthWebViewPage> createState() => _SiteAuthWebViewPageState();
}

class _SiteAuthWebViewPageState extends State<SiteAuthWebViewPage> {
  static bool get _supportsEmbeddedWebView =>
      io.Platform.isAndroid ||
      io.Platform.isIOS ||
      io.Platform.isMacOS ||
      io.Platform.isWindows;

  CookieManager? get _cookieManager =>
      _supportsEmbeddedWebView ? CookieManager.instance() : null;
  InAppWebViewController? _controller;
  Timer? _verifyCheckTimer;
  double _progress = 0;
  String _currentUrl = '';
  bool _closing = false;
  bool _sawChallengePage = false;

  // 哔咔漫画账号登录表单状态
  final TextEditingController _picaEmailCtrl = TextEditingController();
  final TextEditingController _picaPassCtrl = TextEditingController();
  bool _picaSubmitting = false;
  bool _picaObscure = true;

  bool get _isAccountLoginFlow =>
      widget.siteId == AppSiteId.exhentai ||
      widget.siteId == AppSiteId.ehentai ||
      widget.siteId == AppSiteId.pica;

  @override
  void initState() {
    super.initState();
    if (!_isAccountLoginFlow && _supportsEmbeddedWebView) {
      _verifyCheckTimer = Timer.periodic(
        const Duration(milliseconds: 1400),
        (_) => _checkIfVerificationCompleted(),
      );
    }
  }

  @override
  void dispose() {
    _verifyCheckTimer?.cancel();
    _picaEmailCtrl.dispose();
    _picaPassCtrl.dispose();
    super.dispose();
  }

  static bool _isBlockedAdUrl(String rawUrl) {
    final lower = rawUrl.toLowerCase();
    if (lower.contains('challenges.cloudflare.com') ||
        lower.contains('/cdn-cgi/') ||
        lower.contains('hcaptcha.com') ||
        lower.contains('recaptcha')) {
      return false;
    }
    for (final host in SiteHttpClient.blockedAdHosts) {
      if (lower.contains(host)) return true;
    }
    return false;
  }

  bool _isAllowedTopNavigation(String rawUrl) {
    if (_isBlockedAdUrl(rawUrl)) return false;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || uri.host.isEmpty) return true;
    final host = uri.host.toLowerCase();
    if (host.contains('cloudflare') ||
        host.contains('hcaptcha') ||
        host.contains('recaptcha') ||
        host.contains('e-hentai.org') ||
        host.contains('exhentai.org')) {
      return true;
    }
    final allowedBases = <String>[
      _startUrl,
      MultiSiteService.to.http.activeBaseUrl(widget.siteId),
      ...widget.siteId.def.mirrors,
    ];
    for (final b in allowedBases) {
      final bh = Uri.tryParse(b)?.host.toLowerCase() ?? '';
      if (bh.isEmpty) continue;
      final bRoot = bh.split('.').length >= 2
          ? bh.split('.').sublist(bh.split('.').length - 2).join('.')
          : bh;
      if (host == bh || host.endsWith('.$bRoot') || host == bRoot) {
        return true;
      }
    }
    // 拦截成人站常见跨站弹窗广告跳转，防止点选 Turnstile 时跳走丢失会话
    return false;
  }

  Future<void> _checkIfVerificationCompleted() async {
    if (_closing || _isAccountLoginFlow || _controller == null || !mounted) {
      return;
    }
    try {
      final html = await _controller!.getHtml();
      if (html == null || html.length < 400) return;
      final isChallenge = SiteHttpClient.looksLikeChallengeBody(html);
      if (isChallenge) {
        _sawChallengePage = true;
        return;
      }
      final titleMatch = RegExp(
        r'<title[^>]*>([\s\S]*?)</title>',
        caseSensitive: false,
      ).firstMatch(html);
      final title = (titleMatch?.group(1) ?? '').trim().toLowerCase();
      if (title.isEmpty ||
          title.contains('just a moment') ||
          title.contains('cloudflare') ||
          title.contains('attention required') ||
          title.contains('请稍候') ||
          title.contains('請稍候')) {
        _sawChallengePage = true;
        return;
      }
      // 检测是否仍在站点年龄确认弹窗（未点「已满 18 岁」）
      final lowerHtml = html.length > 4000
          ? html.substring(0, 4000).toLowerCase()
          : html.toLowerCase();
      if (lowerHtml.contains('age_verification') &&
          lowerHtml.contains('are you 18')) {
        return;
      }
      // 当页面已经进入真实正文（或刚从验证页跳转通过），自动同步 Cookie 并返回刷新
      final hasClearance = await _hasVerifiedCookieNow();
      if (html.length > 1600 && (_sawChallengePage || hasClearance)) {
        _verifyCheckTimer?.cancel();
        await Future<void>.delayed(const Duration(milliseconds: 550));
        if (mounted && !_closing) {
          await _syncCookiesAndClose(popOnDone: true, autoCompleted: true);
        }
      }
    } catch (_) {}
  }

  Future<bool> _hasVerifiedCookieNow() async {
    final cm = _cookieManager;
    if (cm == null) return false;
    final target = _currentUrl.isNotEmpty ? _currentUrl : _startUrl;
    try {
      final cookies = await cm.getCookies(url: WebUri(target));
      if (cookies.any(
        (c) =>
            c.name == 'cf_clearance' ||
            c.name == 'av' ||
            c.name == 'age_pass' ||
            c.name == '__cf_bm',
      )) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  String get _startUrl {
    final init = widget.initialUrl?.trim() ?? '';
    if (init.isNotEmpty) {
      final parsed = Uri.tryParse(init);
      // 若触发验证的是纯 API/JSON 端点（如 /api/manga/、/wp-json/），打开站点主页以便正常渲染验证页
      if (parsed != null &&
          (parsed.path.startsWith('/api/') ||
              parsed.path.startsWith('/wp-json/'))) {
        return '${parsed.scheme}://${parsed.host}/';
      }
      return init;
    }
    if (widget.siteId == AppSiteId.exhentai ||
        widget.siteId == AppSiteId.ehentai) {
      return 'https://forums.e-hentai.org/index.php?act=Login';
    }
    return MultiSiteService.to.http.activeBaseUrl(widget.siteId);
  }

  Future<void> _syncCookiesAndClose({
    bool popOnDone = true,
    bool autoCompleted = false,
  }) async {
    if (_closing) return;
    _closing = true;
    _verifyCheckTimer?.cancel();
    final http = MultiSiteService.to.http;
    // 确保设备真实 UA 已解析并与当前系统 WebView 保持一致
    await http.resolveDeviceUserAgent();

    final urlsToSync = <String>{
      _startUrl,
      if (_currentUrl.isNotEmpty) _currentUrl,
      http.activeBaseUrl(widget.siteId),
      ...widget.siteId.def.mirrors,
      if (widget.siteId == AppSiteId.exhentai ||
          widget.siteId == AppSiteId.ehentai) ...[
        'https://e-hentai.org/',
        'https://exhentai.org/',
        'https://forums.e-hentai.org/',
      ],
    };

    // 同时覆盖带 www. 与不带 www. 的同源根地址，确保 Cookie 不遗漏
    final expandedUrls = <String>{...urlsToSync};
    for (final u in urlsToSync) {
      final parsed = Uri.tryParse(u);
      if (parsed == null || parsed.host.isEmpty) continue;
      if (parsed.host.startsWith('www.')) {
        expandedUrls.add(
          parsed.replace(host: parsed.host.substring(4), path: '/').toString(),
        );
      } else {
        expandedUrls.add(
          parsed.replace(host: 'www.${parsed.host}', path: '/').toString(),
        );
      }
    }

    int synced = 0;
    final verifiedHosts = <String>{};
    final cm = _cookieManager;
    for (final rawUrl in expandedUrls) {
      if (cm == null) break;
      final uri = Uri.tryParse(rawUrl);
      if (uri == null || uri.host.isEmpty) continue;
      try {
        final cookies = await cm.getCookies(url: WebUri(rawUrl));
        if (cookies.isNotEmpty) {
          final header = cookies
              .map((c) => '${c.name}=${c.value}')
              .join('; ');
          await http.saveCookiesForHost(uri.host, header);
          verifiedHosts.add(uri.host);
          if (widget.siteId == AppSiteId.exhentai &&
              (uri.host.contains('e-hentai.org') ||
                  uri.host.contains('exhentai.org'))) {
            await http.saveCookiesForHost('exhentai.org', header);
            await http.saveCookiesForHost('e-hentai.org', header);
          }
          synced += cookies.length;
        }
      } catch (_) {}
    }

    // 额外读取当前文档 document.cookie，补齐刚由 JS 写入（如 age_pass=1 / av=...）尚未落盘的凭证
    try {
      final jsCookie = await _controller?.evaluateJavascript(
        source: 'document.cookie',
      );
      final rawCookie = jsCookie?.toString().trim() ?? '';
      final activeUri = Uri.tryParse(
        _currentUrl.isNotEmpty ? _currentUrl : _startUrl,
      );
      if (rawCookie.isNotEmpty &&
          activeUri != null &&
          activeUri.host.isNotEmpty) {
        await http.saveCookiesForHost(activeUri.host, rawCookie);
        verifiedHosts.add(activeUri.host);
        if (synced == 0) synced = rawCookie.split(';').length;
      }
    } catch (_) {}

    // 即使站点只通过 Chromium 内部会话/HttpOnly 状态确认，也标记当前站点主机已由用户亲自确认
    final baseUri = Uri.tryParse(http.activeBaseUrl(widget.siteId));
    if (baseUri != null && baseUri.host.isNotEmpty) {
      verifiedHosts.add(baseUri.host);
    }

    for (final host in verifiedHosts) {
      await http.markHostWebViewVerified(host);
    }

    if (!mounted) return;
    showAppToast(
      autoCompleted
          ? '验证已通过，已自动同步会话并刷新'
          : (synced > 0 ? '已同步 $synced 条会话凭证，正在刷新' : '已返回并重试加载'),
      type: AppToastType.success,
    );
    if (popOnDone) {
      Navigator.of(context).pop(true);
    } else {
      _closing = false;
    }
  }

  Future<void> _showManualCookieDialog() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('手动填入 ${widget.siteId.def.name} Cookie'),
        content: TextField(
          controller: controller,
          maxLines: 4,
          decoration: const InputDecoration(
            hintText: '例如：ipb_member_id=...; ipb_pass_hash=...; igneous=...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (confirmed == true && controller.text.trim().isNotEmpty) {
      final uri = Uri.parse(
        MultiSiteService.to.http.activeBaseUrl(widget.siteId),
      );
      await MultiSiteService.to.http.saveCookiesForHost(
        uri.host,
        controller.text.trim(),
      );
      if (widget.siteId == AppSiteId.exhentai) {
        await MultiSiteService.to.http.saveCookiesForHost(
          'e-hentai.org',
          controller.text.trim(),
        );
      }
      if (!mounted) return;
      showAppToast('Cookie 已保存', type: AppToastType.success);
      Navigator.of(context).pop(true);
    }
    controller.dispose();
  }

  Future<void> _submitPicaLogin() async {
    final email = _picaEmailCtrl.text.trim();
    final password = _picaPassCtrl.text;
    if (email.isEmpty || password.isEmpty) {
      showAppToast('请输入哔咔账号和密码', type: AppToastType.warning);
      return;
    }
    setState(() => _picaSubmitting = true);
    try {
      final adapter = MultiSiteService.to.adapterFor(AppSiteId.pica);
      if (adapter is PicaAdapter) {
        final name = await adapter.signIn(email, password);
        if (!mounted) return;
        showAppToast('已登录哔咔账号：$name', type: AppToastType.success);
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (!mounted) return;
      showAppToast(
        e.toString().replaceFirst('Exception: ', ''),
        type: AppToastType.error,
      );
    } finally {
      if (mounted) setState(() => _picaSubmitting = false);
    }
  }

  Widget _buildPicaLoginScaffold(BuildContext context) {
    final theme = Theme.of(context);
    final adapter = MultiSiteService.to.adapterFor(AppSiteId.pica);
    final pica = adapter is PicaAdapter ? adapter : null;
    final loggedIn = pica?.isLoggedIn ?? false;
    final userName = pica?.savedUserName ?? '';

    return Scaffold(
      appBar: AppBar(title: const Text('哔咔漫画账号登录')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (loggedIn) ...[
            Card(
              elevation: 0,
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
              child: ListTile(
                leading: const Icon(Icons.verified_user_rounded),
                title: Text('当前已登录：${userName.isEmpty ? '哔咔用户' : userName}'),
                subtitle: const Text('仅保存登录令牌，密码不会写入本地存储'),
                trailing: TextButton(
                  onPressed: () async {
                    await pica?.logout();
                    if (mounted) {
                      setState(() {});
                      showAppToast('已退出哔咔账号', type: AppToastType.info);
                    }
                  },
                  child: const Text('退出登录'),
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Text(
            '使用你的哔咔漫画账号登录。应用仅在本地保存登录令牌，不保存密码；令牌过期后重新登录即可。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _picaEmailCtrl,
            decoration: const InputDecoration(
              labelText: '用户名 / 邮箱',
              prefixIcon: Icon(Icons.person_outline_rounded),
              border: OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _picaPassCtrl,
            obscureText: _picaObscure,
            onSubmitted: (_) => _submitPicaLogin(),
            decoration: InputDecoration(
              labelText: '密码',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(
                  _picaObscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setState(() => _picaObscure = !_picaObscure),
              ),
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _picaSubmitting ? null : _submitPicaLogin,
            icon: _picaSubmitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.login_rounded),
            label: Text(_picaSubmitting ? '登录中...' : '登录哔咔漫画'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.siteId == AppSiteId.pica) {
      return _buildPicaLoginScaffold(context);
    }

    final siteName = widget.siteId.def.name;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('$siteName 验证 / 登录'),
        actions: [
          IconButton(
            tooltip: '手动输入 Cookie',
            icon: const Icon(Icons.key_outlined),
            onPressed: _showManualCookieDialog,
          ),
          TextButton.icon(
            onPressed: _syncCookiesAndClose,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('完成'),
          ),
        ],
        bottom: _progress < 1.0
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(value: _progress),
              )
            : null,
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: theme.colorScheme.surfaceContainerHigh,
            child: Text(
              '如页面出现人机验证或年龄确认，请在下方手动完成（已自动拦截弹窗广告）；正文加载后会自动返回刷新，也可点击右上角「完成」。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: _supportsEmbeddedWebView
                ? InAppWebView(
                    initialUrlRequest: URLRequest(url: WebUri(_startUrl)),
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      databaseEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      useHybridComposition: true,
                      javaScriptCanOpenWindowsAutomatically: true,
                      supportMultipleWindows: false,
                      mixedContentMode:
                          MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
                      // 不强行覆写假桌面 UA，保持系统 WebView 真实 UA 与 Client-Hints 完全对齐
                      userAgent: widget.siteId.def.userAgent,
                    ),
                    onWebViewCreated: (c) => _controller = c,
                    shouldOverrideUrlLoading: (_, navAction) async {
                      final target = navAction.request.url?.toString() ?? '';
                      if (navAction.isForMainFrame == true &&
                          target.startsWith('http') &&
                          !_isAllowedTopNavigation(target)) {
                        return NavigationActionPolicy.CANCEL;
                      }
                      return NavigationActionPolicy.ALLOW;
                    },
                    shouldInterceptRequest: (_, req) async {
                      if (_isBlockedAdUrl(req.url.toString())) {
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
                    onProgressChanged: (_, p) {
                      if (mounted) setState(() => _progress = p / 100.0);
                    },
                    onLoadStop: (controller, url) async {
                      _currentUrl = url?.toString() ?? '';
                      if (!_isAccountLoginFlow) {
                        unawaited(_checkIfVerificationCompleted());
                      }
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
                            '当前桌面平台暂不支持内置浏览器验证',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            '请先在系统浏览器完成站点验证或登录，然后点击右上角钥匙图标导入 Cookie。',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 10,
                            children: [
                              FilledButton.icon(
                                onPressed: () {
                                  final uri = Uri.tryParse(_startUrl);
                                  if (uri != null) {
                                    launchUrl(
                                      uri,
                                      mode: LaunchMode.externalApplication,
                                    );
                                  }
                                },
                                icon: const Icon(Icons.open_in_new_rounded),
                                label: const Text('在浏览器打开'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _showManualCookieDialog,
                                icon: const Icon(Icons.key_outlined),
                                label: const Text('输入 Cookie'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.small(
        tooltip: '刷新页面',
        onPressed: () => _controller?.reload(),
        child: const Icon(Icons.refresh_rounded),
      ),
    );
  }
}
