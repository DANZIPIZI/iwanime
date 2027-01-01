import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/models/update_info.model.dart';
import 'package:i_iwara/app/routes/app_router.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/app/services/http_client_factory.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/common/constants.dart';
import 'package:i_iwara/utils/app_version.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// GitHub Release 远端版本信息模型
class GithubReleaseInfo {
  final String tagName;
  final String normalizedVersion;
  final String title;
  final String body;
  final String htmlUrl;
  final String? publishedAt;
  final List<({String name, String downloadUrl})> assets;

  const GithubReleaseInfo({
    required this.tagName,
    required this.normalizedVersion,
    required this.title,
    required this.body,
    required this.htmlUrl,
    this.publishedAt,
    this.assets = const [],
  });

  static String normalizeTag(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length > 1 &&
        (trimmed.startsWith('v') || trimmed.startsWith('V'))) {
      return trimmed.substring(1);
    }
    return trimmed;
  }

  factory GithubReleaseInfo.fromApiJson(Map<String, dynamic> json) {
    final tag = (json['tag_name']?.toString() ?? '').trim();
    final name = (json['name']?.toString() ?? '').trim();
    final body = (json['body']?.toString() ?? '').trim();
    final htmlUrl = (json['html_url']?.toString() ?? '').trim();
    final publishedAt = json['published_at']?.toString();

    final assets = <({String name, String downloadUrl})>[];
    final rawAssets = json['assets'];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is Map) {
          final aName = item['name']?.toString().trim() ?? '';
          final aUrl = item['browser_download_url']?.toString().trim() ?? '';
          if (aName.isNotEmpty && aUrl.isNotEmpty) {
            assets.add((name: aName, downloadUrl: aUrl));
          }
        }
      }
    }

    return GithubReleaseInfo(
      tagName: tag,
      normalizedVersion: normalizeTag(tag),
      title: name.isNotEmpty ? name : tag,
      body: body,
      htmlUrl: htmlUrl.isNotEmpty ? htmlUrl : CommonConstants.releasesUrl,
      publishedAt: publishedAt,
      assets: assets,
    );
  }

  /// 按当前运行平台匹配对应安装包直链，未命中时回退至 Release 网页
  String bestDownloadUrl({String? platformOverride}) {
    final platform = platformOverride ?? _currentPlatformName();
    for (final a in assets) {
      final lower = a.name.toLowerCase();
      switch (platform) {
        case 'android':
          if (lower.endsWith('.apk')) return a.downloadUrl;
          break;
        case 'windows':
          if (lower.contains('win') &&
              (lower.endsWith('.zip') || lower.endsWith('.exe'))) {
            return a.downloadUrl;
          }
          break;
        case 'linux':
          if (lower.contains('linux') &&
              (lower.endsWith('.tar.gz') || lower.endsWith('.appimage'))) {
            return a.downloadUrl;
          }
          break;
        case 'ios':
          if (lower.endsWith('.ipa')) return a.downloadUrl;
          break;
      }
    }
    return htmlUrl;
  }

  /// 返回当前平台对应的 GitHub Release 原始安装包直链（供免 VPN 镜像代理拼接）
  /// 当 assets 列表为空（例如经由 302 兜底获取版本号）时，按固定命名规则推导直链
  String platformAssetUrl({String? platformOverride}) {
    final matched = bestDownloadUrl(platformOverride: platformOverride);
    if (matched != htmlUrl && matched.isNotEmpty) {
      return matched;
    }

    final platform = platformOverride ?? _currentPlatformName();
    final ver = normalizedVersion.isNotEmpty
        ? normalizedVersion
        : normalizeTag(tagName);
    if (ver.isEmpty) return htmlUrl;

    final tag = tagName.isNotEmpty ? tagName : 'v$ver';
    final fileName = switch (platform) {
      'android' => 'iwanime_v${ver}_android_arm64.apk',
      'windows' => 'iwanime_v${ver}_windows_x64.zip',
      'linux' => 'iwanime_v${ver}_linux_x64.tar.gz',
      'ios' => 'iwanime_v${ver}_ios_unsigned.ipa',
      _ => '',
    };
    if (fileName.isEmpty) return htmlUrl;
    return '${CommonConstants.releasesUrl}/download/$tag/$fileName';
  }

  /// 生成指定 GitHub 加速镜像前缀下的安装包下载链接（无需 VPN）
  String mirrorDownloadUrl(String mirrorPrefix, {String? platformOverride}) {
    final rawUrl = platformAssetUrl(platformOverride: platformOverride);
    return buildMirroredUrl(mirrorPrefix, rawUrl);
  }

  /// 安全拼接镜像前缀与 GitHub 目标链接，避免重复斜杠或重复前缀
  static String buildMirroredUrl(String mirrorPrefix, String targetUrl) {
    final cleanTarget = targetUrl.trim();
    if (cleanTarget.isEmpty) return cleanTarget;
    final cleanPrefix = mirrorPrefix.trim();
    if (cleanPrefix.isEmpty) return cleanTarget;
    final normalizedPrefix = cleanPrefix.endsWith('/')
        ? cleanPrefix
        : '$cleanPrefix/';
    if (cleanTarget.startsWith(normalizedPrefix)) {
      return cleanTarget;
    }
    return '$normalizedPrefix$cleanTarget';
  }

  /// 当前平台安装包的可读描述
  static String platformAssetLabel({String? platformOverride}) {
    final platform = platformOverride ?? _currentPlatformName();
    return switch (platform) {
      'android' => 'Android ARM64 安装包 (.apk)',
      'windows' => 'Windows x64 便携包 (.zip)',
      'linux' => 'Linux x64 安装包 (.tar.gz)',
      'ios' => 'iOS 未签名安装包 (.ipa)',
      _ => '全平台安装包',
    };
  }

  static String _currentPlatformName() {
    if (kIsWeb) return 'web';
    if (io.Platform.isAndroid) return 'android';
    if (io.Platform.isIOS) return 'ios';
    if (io.Platform.isWindows) return 'windows';
    if (io.Platform.isLinux) return 'linux';
    if (io.Platform.isMacOS) return 'macos';
    return 'unknown';
  }
}

/// 版本与 GitHub Releases 自动检查更新服务：
/// - 每次应用启动时自动检查 `DANZIPIZI/iwanime` 最新 Release（直连失败或无 VPN 时自动回退国内 GitHub 镜像 API）
/// - 发现新版本后在应用内弹出简洁提示，提供「GitHub 镜像更新（无需 VPN）」「前往更新」「取消」「不再提醒」
/// - 「不再提醒」仅忽略当前远端版本，后续发布更高版本时仍会自动提醒
class VersionService extends GetxService {
  static const String _tag = 'VersionService';

  final currentVersion = ''.obs;
  final latestVersion = ''.obs;
  final hasUpdate = false.obs;
  final isChecking = false.obs;
  final errorMessage = ''.obs;
  final updateInfo = Rxn<UpdateInfo>();
  final latestRelease = Rxn<GithubReleaseInfo>();

  bool _autoCheckScheduled = false;
  bool _dialogShowing = false;
  Dio? _dio;

  Future<VersionService> init() async {
    currentVersion.value = CommonConstants.VERSION;
    latestVersion.value = CommonConstants.VERSION;
    hasUpdate.value = false;
    return this;
  }

  @override
  void onClose() {
    _dio?.close(force: true);
    _dio = null;
    super.onClose();
  }

  static const Duration autoCheckInterval = Duration(hours: 24);

  Dio _getDio() {
    if (_dio != null) return _dio!;
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 6),
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'iwanime/${CommonConstants.VERSION}',
        },
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: HttpClientFactory.instance.createHttpClient,
    );
    _dio = dio;
    return dio;
  }

  /// 纯函数判定：当前环境下是否应触发更新弹窗（便于单元测试）
  @visibleForTesting
  static bool shouldPromptUpdate({
    required String currentFullVersion,
    required String latestVersion,
    required String ignoredVersion,
    required bool isManual,
  }) {
    final normalizedLatest = GithubReleaseInfo.normalizeTag(latestVersion);
    if (normalizedLatest.isEmpty) return false;
    if (!AppVersion.isNewer(
      current: currentFullVersion,
      latest: normalizedLatest,
    )) {
      return false;
    }
    if (isManual) return true;
    final normalizedIgnored = GithubReleaseInfo.normalizeTag(ignoredVersion);
    return normalizedIgnored != normalizedLatest;
  }

  @visibleForTesting
  static bool shouldAutoCheck({
    required bool autoCheckEnabled,
    required bool firstTimeSetupCompleted,
    required int lastCheckMs,
    required int nowMs,
  }) {
    if (!autoCheckEnabled || !firstTimeSetupCompleted) return false;
    return nowMs >= lastCheckMs;
  }

  /// 启动后静默检查一次更新（延迟 2.5s 避开首屏渲染与预热竞争）
  void doAutoCheckUpdate() {
    if (_autoCheckScheduled) return;
    _autoCheckScheduled = true;

    if (Get.isRegistered<ConfigService>()) {
      final cfg = Get.find<ConfigService>();
      final enabled = cfg[ConfigKey.AUTO_CHECK_UPDATE] as bool? ?? true;
      if (!enabled) return;
    }

    Future<void>.delayed(const Duration(milliseconds: 2500), () {
      unawaited(checkUpdate(showDialog: true, isManual: false));
    });
  }

  Map<String, dynamic>? _decodeJsonMap(dynamic data) {
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String) {
      final trimmed = data.trim();
      if (trimmed.startsWith('{')) {
        try {
          final parsed = jsonDecode(trimmed);
          if (parsed is Map) return Map<String, dynamic>.from(parsed);
        } catch (_) {}
      }
    }
    return null;
  }

  Future<GithubReleaseInfo?> _tryFetchReleaseApiUrl(String url) async {
    final dio = _getDio();
    final resp = await dio.get<dynamic>(
      url,
      options: Options(
        sendTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 6),
      ),
    );
    if (resp.statusCode != 200) return null;
    final map = _decodeJsonMap(resp.data);
    if (map == null || map['draft'] == true || map['prerelease'] == true) {
      return null;
    }
    final info = GithubReleaseInfo.fromApiJson(map);
    return info.normalizedVersion.isNotEmpty ? info : null;
  }

  /// 从 GitHub Releases 拉取最新版本信息：
  /// 1. 优先尝试官方 GitHub API；
  /// 2. 无 VPN / 超时 / 403 限流时自动回退国内实测可用的 GitHub 加速镜像 API；
  /// 3. 最后兜底走官方 `/releases/latest` 302 Location 解析。
  Future<GithubReleaseInfo?> fetchLatestRelease() async {
    Object? lastError;

    // 1) 官方 GitHub Releases API
    try {
      final info = await _tryFetchReleaseApiUrl(
        CommonConstants.latestReleaseApiUrl,
      );
      if (info != null) return info;
    } catch (e) {
      lastError = e;
      LogUtils.d('GitHub 官方 API 暂不可用，切换免 VPN 镜像检查更新: $e', _tag);
    }

    // 2) 国内免 VPN GitHub 镜像 API 兜底（无需 VPN 也能收到版本更新提醒）
    for (final mirror in CommonConstants.githubApiMirrors) {
      final mirroredApi = GithubReleaseInfo.buildMirroredUrl(
        mirror,
        CommonConstants.latestReleaseApiUrl,
      );
      try {
        final info = await _tryFetchReleaseApiUrl(mirroredApi);
        if (info != null) {
          LogUtils.i('已通过免 VPN 镜像 ($mirror) 获取最新版本 ${info.tagName}', _tag);
          return info;
        }
      } catch (e) {
        lastError = e;
        LogUtils.d('镜像 API ($mirror) 检查失败: $e', _tag);
      }
    }

    // 3) 终极兜底：HEAD /releases/latest（无 GitHub API 60次/小时限流）
    try {
      final resp = await _getDio().head<dynamic>(
        CommonConstants.latestReleaseWebUrl,
        options: Options(
          followRedirects: false,
          validateStatus: (s) => s != null && s < 400,
        ),
      );
      final location = resp.headers.value('location') ?? '';
      final match = RegExp(
        r'/releases/tag/([^/?#]+)',
        caseSensitive: false,
      ).firstMatch(location);
      final tag = match != null ? Uri.decodeComponent(match.group(1)!) : '';
      if (tag.isNotEmpty) {
        return GithubReleaseInfo(
          tagName: tag,
          normalizedVersion: GithubReleaseInfo.normalizeTag(tag),
          title: 'iwanime $tag',
          body: '发现新版本 $tag，可点击「GitHub 镜像更新（无需 VPN）」直接高速下载，或前往 GitHub 官方页查看详情。',
          htmlUrl: location.startsWith('http')
              ? location
              : '${CommonConstants.releasesUrl}/tag/$tag',
        );
      }
    } catch (e) {
      lastError = e;
      LogUtils.w('检查更新失败: $e', _tag);
    }

    if (lastError != null) {
      throw lastError;
    }
    return null;
  }

  /// 检查更新（[isManual] 为 true 时来自关于页手动点击，会提示已是最新或报错并忽略“不再提醒”）
  Future<void> checkUpdate({
    bool showDialog = false,
    bool isManual = false,
  }) async {
    if (isChecking.value) return;
    isChecking.value = true;
    errorMessage.value = '';

    try {
      final release = await fetchLatestRelease();
      if (Get.isRegistered<ConfigService>()) {
        await Get.find<ConfigService>().setSetting(
          ConfigKey.LAST_CHECK_UPDATE_TIME,
          DateTime.now().millisecondsSinceEpoch,
        );
      }

      if (release == null || release.normalizedVersion.isEmpty) {
        hasUpdate.value = false;
        latestVersion.value = currentVersion.value;
        if (isManual) {
          showAppToast(
            '当前已是最新版本 v${currentVersion.value}',
            type: AppToastType.info,
          );
        }
        return;
      }

      latestRelease.value = release;
      latestVersion.value = release.normalizedVersion;
      final isNewer = AppVersion.isNewer(
        current: CommonConstants.FULL_VERSION,
        latest: release.normalizedVersion,
      );
      hasUpdate.value = isNewer;

      final ignored = Get.isRegistered<ConfigService>()
          ? (Get.find<ConfigService>()[ConfigKey.IGNORED_VERSION] as String? ??
                '')
          : '';

      if (showDialog &&
          shouldPromptUpdate(
            currentFullVersion: CommonConstants.FULL_VERSION,
            latestVersion: release.normalizedVersion,
            ignoredVersion: ignored,
            isManual: isManual,
          )) {
        _presentUpdateDialog(release);
      } else if (isManual && !isNewer) {
        showAppToast(
          '当前已是最新版本 v${currentVersion.value}',
          type: AppToastType.success,
        );
      }
    } catch (e) {
      errorMessage.value = '检查更新失败，请检查网络连接后重试';
      if (isManual) {
        showAppToast(errorMessage.value, type: AppToastType.error);
      }
    } finally {
      isChecking.value = false;
    }
  }

  /// 标记指定版本不再提醒（下次发布更新版本时仍会自动提醒）
  Future<void> ignoreVersion(String version) async {
    final normalized = GithubReleaseInfo.normalizeTag(version);
    if (normalized.isEmpty || !Get.isRegistered<ConfigService>()) return;
    await Get.find<ConfigService>().setSetting(
      ConfigKey.IGNORED_VERSION,
      normalized,
    );
  }

  /// 打开官方 GitHub Releases 页面
  Future<void> openReleasePage([GithubReleaseInfo? release]) async {
    final url =
        (release ?? latestRelease.value)?.htmlUrl ?? CommonConstants.releasesUrl;
    await _launchExternal(url);
  }

  /// 并发探测最快可用国内 GitHub 镜像节点（拒绝 HTML 错误页，确保指向真实二进制安装包）
  Future<String> resolveFastestMirrorUrl(String rawGithubUrl) async {
    final mirrors = CommonConstants.githubDownloadMirrors;
    if (mirrors.isEmpty) return rawGithubUrl;

    Future<String?> probeOne(String prefix) async {
      final candidate = GithubReleaseInfo.buildMirroredUrl(
        prefix,
        rawGithubUrl,
      );
      try {
        final resp = await _getDio().head<dynamic>(
          candidate,
          options: Options(
            sendTimeout: const Duration(seconds: 3),
            receiveTimeout: const Duration(seconds: 4),
            validateStatus: (s) => s != null && s < 400,
          ),
        );
        final status = resp.statusCode ?? 0;
        final contentType =
            (resp.headers.value('content-type') ?? '').toLowerCase();
        // 拒绝返回代理首页 HTML 的无效节点
        if ((status == 200 || status == 302 || status == 301) &&
            !contentType.contains('text/html')) {
          return candidate;
        }
      } catch (_) {}
      return null;
    }

    // 第一梯队并发竞速（最快 250ms 返回）
    final primaryBatch = mirrors.take(3).toList(growable: false);
    final winner = await _raceFirstNonNull(
      primaryBatch.map(probeOne).toList(growable: false),
    );
    if (winner != null) return winner;

    // 第二梯队并发兜底
    if (mirrors.length > 3) {
      final backupBatch = mirrors.skip(3).toList(growable: false);
      final backupWinner = await _raceFirstNonNull(
        backupBatch.map(probeOne).toList(growable: false),
      );
      if (backupWinner != null) return backupWinner;
    }

    // 探测均受限时回退首选实测稳定节点，交由系统浏览器直接拉取
    return GithubReleaseInfo.buildMirroredUrl(mirrors.first, rawGithubUrl);
  }

  static Future<String?> _raceFirstNonNull(List<Future<String?>> tasks) async {
    if (tasks.isEmpty) return null;
    final completer = Completer<String?>();
    var remaining = tasks.length;
    for (final task in tasks) {
      task.then((value) {
        if (value != null && !completer.isCompleted) {
          completer.complete(value);
          return;
        }
        remaining--;
        if (remaining == 0 && !completer.isCompleted) {
          completer.complete(null);
        }
      }).catchError((_) {
        remaining--;
        if (remaining == 0 && !completer.isCompleted) {
          completer.complete(null);
        }
      });
    }
    return completer.future;
  }

  /// 通过国内 GitHub 镜像加速直接下载对应平台最新版安装包（无需 VPN）
  Future<void> openMirrorUpdate([GithubReleaseInfo? release]) async {
    var target = release ?? latestRelease.value;
    if (target == null) {
      try {
        target = await fetchLatestRelease();
        if (target != null) {
          latestRelease.value = target;
          latestVersion.value = target.normalizedVersion;
        }
      } catch (_) {}
    }

    // 若尚未获取到远端版本信息，按当前版本号兜底或打开 Releases
    final rawUrl = target != null
        ? target.platformAssetUrl()
        : GithubReleaseInfo(
            tagName: 'v${currentVersion.value}',
            normalizedVersion: currentVersion.value,
            title: 'iwanime v${currentVersion.value}',
            body: '',
            htmlUrl: CommonConstants.releasesUrl,
          ).platformAssetUrl();

    if (!rawUrl.contains('/releases/download/')) {
      await _launchExternal(target?.htmlUrl ?? CommonConstants.releasesUrl);
      return;
    }

    final mirrorUrl = await resolveFastestMirrorUrl(rawUrl);
    showAppToast(
      '正在通过 GitHub 镜像加速下载（无需 VPN）',
      type: AppToastType.success,
    );
    await _launchExternal(mirrorUrl);
  }

  Future<void> _launchExternal(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      showAppToast('无法打开浏览器: $url', type: AppToastType.error);
    }
  }

  void _presentUpdateDialog(GithubReleaseInfo release) {
    if (_dialogShowing) return;
    final context = rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    _dialogShowing = true;

    final notesText = release.body.trim().isNotEmpty
        ? _formatReleaseNotes(release.body)
        : '发现新版本 ${release.tagName}，推荐使用「GitHub 镜像更新（无需 VPN）」高速下载，或前往 GitHub 官方页面下载对应平台安装包。';
    final assetLabel = GithubReleaseInfo.platformAssetLabel();

    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) {
        final theme = Theme.of(dialogCtx);
        var resolvingMirror = false;

        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: Row(
                children: [
                  Icon(
                    Icons.system_update_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '发现新版本 ${release.tagName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440, maxHeight: 380),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer.withValues(
                          alpha: 0.5,
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '当前版本 v${currentVersion.value}  →  最新版本 ${release.tagName}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '目标安装包：$assetLabel',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Flexible(
                      child: SingleChildScrollView(
                        child: SelectableText(
                          notesText,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.5,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: resolvingMirror
                            ? null
                            : () async {
                                setDialogState(() => resolvingMirror = true);
                                try {
                                  await openMirrorUpdate(release);
                                } finally {
                                  if (dialogCtx.mounted) {
                                    Navigator.of(dialogCtx).pop();
                                  }
                                }
                              },
                        icon: resolvingMirror
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: theme.colorScheme.onPrimary,
                                ),
                              )
                            : const Icon(Icons.bolt_rounded, size: 18),
                        label: Text(
                          resolvingMirror
                              ? '正在优选最快镜像节点...'
                              : 'GitHub 镜像更新（无需 VPN）',
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: resolvingMirror
                            ? null
                            : () {
                                Navigator.of(dialogCtx).pop();
                                openReleasePage(release);
                              },
                        icon: const Icon(Icons.open_in_new_rounded, size: 17),
                        label: const Text('前往更新（GitHub 官方）'),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: resolvingMirror
                      ? null
                      : () async {
                          await ignoreVersion(release.normalizedVersion);
                          if (dialogCtx.mounted) Navigator.of(dialogCtx).pop();
                          showAppToast(
                            '已忽略 ${release.tagName} 更新提醒（后续新版本仍会提示）',
                            type: AppToastType.info,
                          );
                        },
                  child: const Text('不再提醒'),
                ),
                TextButton(
                  onPressed: resolvingMirror
                      ? null
                      : () => Navigator.of(dialogCtx).pop(),
                  child: const Text('取消'),
                ),
              ],
            );
          },
        );
      },
    ).whenComplete(() {
      _dialogShowing = false;
    });
  }

  /// 简化 Release Notes 中的 Markdown 噪音，便于原生弹窗清爽阅读
  static String _formatReleaseNotes(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'\r\n'), '\n')
        .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
        .replaceAll(RegExp(r'\*\*([^*]+)\*\*'), r'$1')
        .replaceAll(RegExp(r'`([^`]+)`'), r'$1')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    if (cleaned.length <= 1200) return cleaned;
    return '${cleaned.substring(0, 1200)}…';
  }

  /// 拉取最近若干个 GitHub Releases 作为历史更新日志展示（含免 VPN 镜像回退）
  Future<List<UpdateInfo>> fetchAllUpdateLogs() async {
    const rawListUrl =
        'https://api.github.com/repos/DANZIPIZI/iwanime/releases?per_page=10';
    final urls = <String>[
      rawListUrl,
      ...CommonConstants.githubApiMirrors.map(
        (m) => GithubReleaseInfo.buildMirroredUrl(m, rawListUrl),
      ),
    ];

    for (final url in urls) {
      try {
        final resp = await _getDio().get<dynamic>(url);
        if (resp.statusCode != 200) continue;
        dynamic payload = resp.data;
        if (payload is String && payload.trim().startsWith('[')) {
          payload = jsonDecode(payload);
        }
        if (payload is! List) continue;
        final logs = <UpdateInfo>[];
        for (final item in payload) {
          if (item is! Map) continue;
          final rel = GithubReleaseInfo.fromApiJson(
            Map<String, dynamic>.from(item),
          );
          final lines = _formatReleaseNotes(rel.body)
              .split('\n')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false);
          logs.add(
            UpdateInfo(
              version: rel.tagName,
              date: (rel.publishedAt ?? '').split('T').first,
              changes: {'zh-CN': lines, 'en': lines},
            ),
          );
        }
        return logs;
      } catch (_) {}
    }
    return const [];
  }
}
