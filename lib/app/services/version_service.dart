import 'dart:async';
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
/// - 每次应用启动时自动检查 `DANZIPIZI/iwanime` 最新 Release（带 API 限流 HTML 重定向兜底）
/// - 发现新版本后在应用内弹出简洁提示，提供「前往更新」「取消」「不再提醒」三个选项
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
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 12),
        sendTimeout: const Duration(seconds: 10),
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

  /// 从 GitHub Releases 拉取最新版本信息；若匿名 API 撞 403 限流则自动降级走网页 302 Location 解析
  Future<GithubReleaseInfo?> fetchLatestRelease() async {
    final dio = _getDio();

    try {
      final resp = await dio.get<dynamic>(CommonConstants.latestReleaseApiUrl);
      if (resp.statusCode == 200 && resp.data is Map) {
        final map = Map<String, dynamic>.from(resp.data as Map);
        if (map['draft'] != true && map['prerelease'] != true) {
          final info = GithubReleaseInfo.fromApiJson(map);
          if (info.normalizedVersion.isNotEmpty) return info;
        }
      }
    } catch (e) {
      LogUtils.d('GitHub Releases API 检查失败，尝试网页重定向兜底: $e', _tag);
    }

    // 兜底：HEAD /releases/latest（无 GitHub API 60次/小时限流）
    try {
      final resp = await dio.head<dynamic>(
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
          body: '请点击「前往更新」查看完整更新内容并下载安装包。',
          htmlUrl: location.startsWith('http')
              ? location
              : '${CommonConstants.releasesUrl}/tag/$tag',
        );
      }
    } catch (e) {
      LogUtils.w('检查更新失败: $e', _tag);
      rethrow;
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
          showAppToast('当前已是最新版本 v${currentVersion.value}', type: AppToastType.info);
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
      errorMessage.value = '检查更新失败，请检查网络或代理后重试';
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

  Future<void> openReleasePage([GithubReleaseInfo? release]) async {
    final url = (release ?? latestRelease.value)?.htmlUrl ??
        CommonConstants.releasesUrl;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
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
        : '发现新版本 ${release.tagName}，点击「前往更新」查看更新说明并下载对应平台安装包。';

    showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) {
        final theme = Theme.of(dialogCtx);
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
            constraints: const BoxConstraints(maxWidth: 440, maxHeight: 340),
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
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      notesText,
                      style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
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
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                openReleasePage(release);
              },
              icon: const Icon(Icons.open_in_new_rounded, size: 17),
              label: const Text('前往更新'),
            ),
          ],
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

  /// 拉取最近若干个 GitHub Releases 作为历史更新日志展示
  Future<List<UpdateInfo>> fetchAllUpdateLogs() async {
    try {
      final resp = await _getDio().get<dynamic>(
        'https://api.github.com/repos/DANZIPIZI/iwanime/releases?per_page=10',
      );
      if (resp.statusCode != 200 || resp.data is! List) return const [];
      final logs = <UpdateInfo>[];
      for (final item in resp.data as List) {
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
    } catch (_) {
      return const [];
    }
  }
}
