import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/app/services/version_service.dart';
import 'package:i_iwara/app/ui/pages/settings/widgets/settings_app_bar.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/ui/widgets/media_query_insets_fix.dart';
import 'package:i_iwara/common/constants.dart';
import 'package:i_iwara/i18n/strings.g.dart' as slang;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

class AboutPage extends StatefulWidget {
  final bool isWideScreen;

  const AboutPage({super.key, this.isWideScreen = false});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  final VersionService _versionService = Get.find();
  final ConfigService _configService = Get.find();

  Future<void> _openExternalUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      showAppToast('无法打开链接：$url', type: AppToastType.error);
    }
  }

  void _copyRepoUrl() {
    Clipboard.setData(const ClipboardData(text: CommonConstants.repoUrl));
    showAppToast('已复制项目仓库链接', type: AppToastType.success);
  }

  void _showLicenses() {
    showLicensePage(
      context: context,
      applicationName: CommonConstants.applicationNickname,
      applicationVersion: _versionService.currentVersion.value,
      applicationIcon: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.asset(
          CommonConstants.launcherIconPath,
          width: 48,
          height: 48,
          fit: BoxFit.cover,
        ),
      ),
    );
  }

  Widget _buildAppInfoSection() {
    final t = slang.Translations.of(context);
    final theme = Theme.of(context);

    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.asset(
                CommonConstants.launcherIconPath,
                width: 84,
                height: 84,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              CommonConstants.applicationNickname,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '多站点视频 · 漫画 · 写真聚合客户端',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Obx(
              () => Text(
                '${t.settings.currentVersion} v${_versionService.currentVersion.value} (Build ${CommonConstants.BUILD_NUMBER})',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRepoAndUpdateSection() {
    final theme = Theme.of(context);

    return Card(
      clipBehavior: Clip.hardEdge,
      elevation: 2,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.code_rounded),
            title: const Text('开源项目仓库 (GitHub)'),
            subtitle: const Text(CommonConstants.repoUrl),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '复制仓库链接',
                  icon: const Icon(Icons.copy_rounded, size: 19),
                  onPressed: _copyRepoUrl,
                ),
                const Icon(Icons.open_in_new_rounded, size: 19),
              ],
            ),
            onTap: () => _openExternalUrl(CommonConstants.repoUrl),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          Obx(() {
            final checking = _versionService.isChecking.value;
            final hasUpd = _versionService.hasUpdate.value;
            final latest = _versionService.latestVersion.value;
            return ListTile(
              leading: Icon(
                hasUpd
                    ? Icons.system_update_rounded
                    : Icons.update_rounded,
                color: hasUpd ? theme.colorScheme.primary : null,
              ),
              title: const Text('检查更新'),
              subtitle: Text(
                checking
                    ? '正在连接 GitHub Releases 检查更新...'
                    : (hasUpd
                        ? '发现新版本 v$latest，点击查看更新详情'
                        : '当前已是最新版本 v${_versionService.currentVersion.value}'),
              ),
              trailing: checking
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : (hasUpd
                      ? FilledButton.tonal(
                          onPressed: () => _versionService.checkUpdate(
                            showDialog: true,
                            isManual: true,
                          ),
                          child: const Text('更新'),
                        )
                      : const Icon(Icons.chevron_right)),
              onTap: checking
                  ? null
                  : () => _versionService.checkUpdate(
                        showDialog: true,
                        isManual: true,
                      ),
            );
          }),
          const Divider(height: 1, indent: 16, endIndent: 16),
          Obx(() {
            final autoEnabled =
                _configService[ConfigKey.AUTO_CHECK_UPDATE] as bool? ?? true;
            return SwitchListTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('启动时自动检查更新'),
              subtitle: const Text('发布新版本后在应用内弹出更新提醒'),
              value: autoEnabled,
              onChanged: (v) async {
                await _configService.setSetting(ConfigKey.AUTO_CHECK_UPDATE, v);
              },
            );
          }),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            leading: Icon(
              Icons.bolt_rounded,
              color: theme.colorScheme.primary,
            ),
            title: const Text('GitHub 镜像更新（无需 VPN）'),
            subtitle: Text(
              '自动优选国内加速镜像下载 ${GithubReleaseInfo.platformAssetLabel()}',
            ),
            trailing: const Icon(Icons.download_rounded, size: 19),
            onTap: () => _versionService.openMirrorUpdate(),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            leading: const Icon(Icons.new_releases_outlined),
            title: const Text('全部版本下载 (Releases)'),
            subtitle: const Text('Android / iOS / Windows / Linux 官方发布页'),
            trailing: const Icon(Icons.open_in_new_rounded, size: 19),
            onTap: () => _openExternalUrl(CommonConstants.releasesUrl),
          ),
        ],
      ),
    );
  }

  Widget _buildReferencesSection() {
    final theme = Theme.of(context);
    const refs = <({String name, String desc, String url})>[
      (
        name: 'LoveIwara',
        desc: '上游核心基础架构、Iwara 原生功能与统一播放器（MIT）',
        url: 'https://github.com/FoxSensei001/LoveIwara',
      ),
      (
        name: 'Han1meViewer',
        desc: 'Hanime1 数据模型、筛选项与页面解析协议参考',
        url: 'https://github.com/YenalyLiew/Han1meViewer',
      ),
      (
        name: 'JMComicX',
        desc: 'JMComic 原生 API、图片还原、评论交互与阅读器体验参考',
        url: 'https://github.com/Sakura-TWT/JMComicX',
      ),
      (
        name: 'PiliPlus',
        desc: '平板与桌面大屏响应式布局设计参考',
        url: 'https://github.com/bggRGjQaUbCoE/PiliPlus',
      ),
      (
        name: 'Hentai-Park',
        desc: '多站点聚合目录与排行榜组织方式参考',
        url: 'https://github.com/twobirdsfly/Hentai-Park',
      ),
    ];

    return Card(
      clipBehavior: Clip.hardEdge,
      elevation: 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
            child: Row(
              children: [
                Icon(
                  Icons.auto_awesome_outlined,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  '参考与致谢',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          for (int i = 0; i < refs.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              dense: true,
              title: Text(refs[i].name),
              subtitle: Text(refs[i].desc),
              trailing: const Icon(Icons.open_in_new_rounded, size: 17),
              onTap: () => _openExternalUrl(refs[i].url),
            ),
          ],
          const Divider(height: 1, indent: 16, endIndent: 16),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: Text(
              '同时参考了 Rule34Video / R34V 等社区多站客户端的交互思路，并感谢 Flutter、media_kit (libmpv)、Dio、Conscrypt 等开源生态。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDisclaimerSection() {
    final theme = Theme.of(context);

    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.gavel_rounded,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  '免责声明',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '1. 本应用（iwanime）仅用于个人学习、技术研究与开源交流，严禁用于任何商业用途或违法违规活动；本应用与上述参考项目及任何第三方站点均无隶属、合作或官方授权关系。\n\n'
              '2. 本应用不制作、不上传、不托管、不存储任何网络音视频、漫画、图片或评论资源。所有在线内容均由用户主动访问第三方公开网站实时获取，其版权与合法性均归原网站及原作者所有；如有版权或适配异议，请通过仓库 Issues 联系移除。\n\n'
              '3. 应用内不内置统计追踪，不收集亦不上传任何用户隐私或账号凭证；所有登录 Cookie、本地观看历史、共同收藏与共同下载均仅保存在用户个人设备本地沙盒中。\n\n'
              '4. 部分第三方站点可能包含仅限成年人（18+）浏览的内容。使用者须确保已年满所在国家或地区的法定成年年龄并严格遵守当地法律法规；因访问、浏览、缓存或传播第三方内容产生的一切法律责任与后果均由使用者自行承担。\n\n'
              '5. 下载或使用本应用即表示您已阅读并同意以上全部条款；如不同意其中任何内容，请立即停止使用并卸载本应用。',
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.55,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLicenseSection() {
    final t = slang.Translations.of(context);

    return Card(
      clipBehavior: Clip.hardEdge,
      elevation: 2,
      child: ListTile(
        leading: const Icon(Icons.description_outlined),
        title: Text(t.settings.openSourceLicense),
        subtitle: const Text('Open Source Licenses'),
        trailing: const Icon(Icons.chevron_right),
        onTap: _showLicenses,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = slang.Translations.of(context);
    final bottomInset = computeBottomSafeInset(MediaQuery.of(context));

    return GlassSettingsScaffold(
      title: t.settings.about,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverList(
            delegate: SliverChildListDelegate([
              _buildAppInfoSection(),
              const SizedBox(height: 12),
              _buildRepoAndUpdateSection(),
              const SizedBox(height: 12),
              _buildReferencesSection(),
              const SizedBox(height: 12),
              _buildDisclaimerSection(),
              const SizedBox(height: 12),
              _buildLicenseSection(),
              SizedBox(height: bottomInset),
            ]),
          ),
        ),
      ],
    );
  }
}
