import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/hanime/ui/widgets/hanime_video_card_widget.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// Hanime1 「我的」页：
/// 保留 Hanime1 账号登录、原生自带喜欢/收藏、稍后再看、片单管理、订阅动态、云端+本地观看历史与线路设置
class HanimeAccountTab extends StatefulWidget {
  const HanimeAccountTab({super.key});

  @override
  State<HanimeAccountTab> createState() => HanimeAccountTabState();
}

class HanimeAccountTabState extends State<HanimeAccountTab>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  final HanimeNetworkService _api = HanimeNetworkService.to;
  final SharedLibraryService _shared = SharedLibraryService.to;
  late final TabController _subTabController;

  List<HanimeVideoCard> _myLikes = [];
  List<HanimeVideoCard> _watchLater = [];
  List<HanimePlaylistSummary> _playlists = [];
  HanimeSubscriptionsData? _subscriptions;
  List<HanimeVideoCard> _onlineHistory = [];
  bool _showOnlineHistory = false;
  bool _loadingList = false;
  String? _listError;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _subTabController = TabController(length: 5, vsync: this);
    _subTabController.addListener(() {
      if (!_subTabController.indexIsChanging) {
        _loadCurrentSubTab();
      }
    });
    if (_api.isLoggedIn) {
      _loadCurrentSubTab();
    }
  }

  @override
  void dispose() {
    _subTabController.dispose();
    super.dispose();
  }

  void selectSubTab(int index) {
    final target = index.clamp(0, 4);
    if (_subTabController.index != target) {
      _subTabController.animateTo(target);
    }
    _loadCurrentSubTab();
  }

  Future<void> _loadCurrentSubTab() async {
    final idx = _subTabController.index;
    if (idx == 4 && !_showOnlineHistory) return;
    if (!_api.isLoggedIn) return;
    setState(() {
      _loadingList = true;
      _listError = null;
    });
    try {
      if (idx == 0) {
        final res = await _api.fetchMyLikes();
        _myLikes = res.videos;
      } else if (idx == 1) {
        final res = await _api.fetchWatchLater();
        _watchLater = res.videos;
      } else if (idx == 2) {
        final res = await _api.fetchMyPlaylists();
        _playlists = res.playlists;
      } else if (idx == 3) {
        _subscriptions = await _api.fetchSubscriptions();
      } else if (idx == 4 && _showOnlineHistory) {
        final res = await _api.fetchOnlineHistory();
        _onlineHistory = res.videos;
      }
      if (mounted) setState(() => _loadingList = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingList = false;
          _listError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _openSettingsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Obx(
          () => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Hanime1 线路与偏好设置',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              const Text('镜像域名', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final host in HanimeSearchOptions.hostPresets)
                    ChoiceChip(
                      label: Text(Uri.parse(host).host),
                      selected: _api.baseUrl.value == host,
                      onSelected: (_) {
                        _api.setBaseUrl(host);
                        showAppToast('已切换域名: $host', type: AppToastType.success);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('强制全程 Chromium 防黄盾'),
                subtitle: const Text('关闭（默认）为极速智能模式：Dio 优先加载，撞黄盾自动秒切精简无图 Chromium'),
                value: _api.preferWebViewEngine.value,
                onChanged: _api.setPreferWebViewEngine,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('简体中文界面 (user_lang=zhs)'),
                subtitle: const Text('关闭则使用繁体中文 (zht)'),
                value: _api.userLang.value == 'zhs',
                onChanged: (v) => _api.setUserLang(v ? 'zhs' : 'zht'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用备用视频 CDN'),
                subtitle: const Text('主线路播放卡顿时切换为 CDN77 备用源'),
                value: _api.useBackupCdn.value,
                onChanged: _api.setUseBackupCdn,
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  final ok = await _api.triggerManualCloudflareVerify();
                  showAppToast(
                    ok ? '安全过盾完成，已同步最新凭证' : '已取消过盾验证',
                    type: ok ? AppToastType.success : AppToastType.info,
                  );
                },
                icon: const Icon(Icons.verified_user_outlined),
                label: const Text('手动触发 Cloudflare 安全过盾'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _createNewPlaylist() async {
    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建 Hanime1 片单'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: '片单标题'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: descCtrl,
              decoration: const InputDecoration(labelText: '简介（可选）'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (ok == true && titleCtrl.text.trim().isNotEmpty) {
      try {
        await _api.createPlaylist(
          title: titleCtrl.text.trim(),
          description: descCtrl.text.trim(),
        );
        showAppToast('片单创建成功', type: AppToastType.success);
        _loadCurrentSubTab();
      } catch (e) {
        showAppToast('创建失败: $e', type: AppToastType.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);

    return Column(
      children: [
        // 账号状态卡片
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Obx(() {
            final user = _api.currentUser.value;
            final loggedIn = _api.isLoggedIn;
            return Card(
              margin: EdgeInsets.zero,
              elevation: 0,
              color: theme.colorScheme.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 22,
                      backgroundImage: (user.avatarUrl?.isNotEmpty ?? false)
                          ? CachedNetworkImageProvider(user.avatarUrl!)
                          : null,
                      child: (user.avatarUrl?.isEmpty ?? true)
                          ? const Icon(Icons.person_outline)
                          : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            loggedIn
                                ? (user.username ?? 'Hanime1 已登录')
                                : '未登录 Hanime1 账号',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '当前线路：${_api.currentHost}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '线路与偏好设置',
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: _openSettingsSheet,
                    ),
                    if (!loggedIn)
                      FilledButton.tonal(
                        onPressed: () async {
                          await NaviService.navigateToHanimeLoginPage();
                          _loadCurrentSubTab();
                        },
                        child: const Text('登录/过盾'),
                      )
                    else
                      OutlinedButton(
                        onPressed: () async {
                          await _api.logout();
                          if (mounted) {
                            setState(() {
                              _myLikes.clear();
                              _watchLater.clear();
                              _playlists.clear();
                              _onlineHistory.clear();
                              _subscriptions = null;
                            });
                          }
                          showAppToast('已退出 Hanime1 账号',
                              type: AppToastType.success);
                        },
                        child: const Text('退出'),
                      ),
                  ],
                ),
              ),
            );
          }),
        ),
        TabBar(
          controller: _subTabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          tabs: const [
            Tab(text: '自带喜欢'),
            Tab(text: '稍后再看'),
            Tab(text: '自带片单'),
            Tab(text: '订阅动态'),
            Tab(text: '观看历史'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _subTabController,
            children: [
              _buildLoginGuardedVideoGrid(
                _myLikes,
                emptyText: 'Hanime1 账号喜欢列表为空',
                onRemove: (v) async {
                  await _api.removeFromMyLikes(v.videoCode);
                  if (mounted) {
                    setState(
                      () => _myLikes.removeWhere(
                        (e) => e.videoCode == v.videoCode,
                      ),
                    );
                  }
                  showAppToast('已取消 Hanime1 喜欢', type: AppToastType.success);
                },
              ),
              _buildLoginGuardedVideoGrid(
                _watchLater,
                emptyText: 'Hanime1 稍后再看为空',
                onRemove: (v) async {
                  await _api.toggleSaveToPlaylist(
                    videoCode: v.videoCode,
                    listCode: 'save',
                    isChecked: false,
                  );
                  if (mounted) {
                    setState(
                      () => _watchLater.removeWhere(
                        (e) => e.videoCode == v.videoCode,
                      ),
                    );
                  }
                  showAppToast('已移出稍后再看', type: AppToastType.success);
                },
              ),
              _buildPlaylistsTab(),
              _buildSubscriptionsTab(),
              _buildHistoryTab(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLoginPrompt() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.lock_outline_rounded, size: 42),
          const SizedBox(height: 10),
          const Text('登录后同步 Hanime1 账号自带喜欢、片单与订阅'),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () async {
              await NaviService.navigateToHanimeLoginPage();
              _loadCurrentSubTab();
            },
            icon: const Icon(Icons.login),
            label: const Text('登录 Hanime1'),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginGuardedVideoGrid(
    List<HanimeVideoCard> list, {
    required String emptyText,
    Future<void> Function(HanimeVideoCard)? onRemove,
  }) {
    if (!_api.isLoggedIn) return _buildLoginPrompt();
    if (_loadingList && list.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_listError != null && list.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_listError!),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: _loadCurrentSubTab,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (list.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadCurrentSubTab,
        child: ListView(
          children: [
            const SizedBox(height: 100),
            Center(child: Text(emptyText)),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        return Obx(() {
          final isTablet = TabletLayoutUtils.isTabletLayout(
            constraints.maxWidth,
          );
          final crossAxisCount = TabletLayoutUtils.gridColumnCount(
            constraints.maxWidth,
          );
          return RefreshIndicator(
            onRefresh: _loadCurrentSubTab,
            child: GridView.builder(
              padding: EdgeInsets.fromLTRB(
                isTablet ? 16 : 12,
                10,
                isTablet ? 16 : 12,
                isTablet ? 40 : 96,
              ),
              itemCount: list.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: isTablet ? 12 : 10,
                crossAxisSpacing: isTablet ? 12 : 10,
                childAspectRatio: 0.92,
              ),
              itemBuilder: (_, idx) {
                final v = list[idx];
                return HanimeVideoCardWidget(
                  video: v,
                  trailingAction: onRemove != null
                      ? IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: () => onRemove(v),
                        )
                      : null,
                );
              },
            ),
          );
        });
      },
    );
  }

  Widget _buildPlaylistsTab() {
    if (!_api.isLoggedIn) return _buildLoginPrompt();
    if (_loadingList && _playlists.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _loadCurrentSubTab,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 96),
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonalIcon(
              onPressed: _createNewPlaylist,
              icon: const Icon(Icons.add),
              label: const Text('新建片单'),
            ),
          ),
          const SizedBox(height: 8),
          if (_playlists.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 80),
              child: Center(child: Text('暂无 Hanime1 自带片单')),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                return Obx(() {
                  final isTablet = TabletLayoutUtils.isTabletLayout(
                    constraints.maxWidth,
                  );
                  if (!isTablet) {
                    return Column(
                      children: [
                        for (final pl in _playlists) _buildPlaylistCard(pl),
                      ],
                    );
                  }
                  final cols = constraints.maxWidth >= 960 ? 3 : 2;
                  return GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _playlists.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      mainAxisExtent: 76,
                    ),
                    itemBuilder: (_, i) =>
                        _buildPlaylistCard(_playlists[i], inGrid: true),
                  );
                });
              },
            ),
        ],
      ),
    );
  }

  Widget _buildPlaylistCard(HanimePlaylistSummary pl, {bool inGrid = false}) {
    return Card(
      margin: inGrid ? EdgeInsets.zero : const EdgeInsets.only(bottom: 10),
      child: Center(
        child: ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 68,
              height: 46,
              child: pl.coverUrl.isNotEmpty
                  ? CachedNetworkImage(
                      imageUrl: pl.coverUrl,
                      fit: BoxFit.cover,
                    )
                  : const Icon(Icons.playlist_play),
            ),
          ),
          title: Text(
            pl.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text('${pl.total} 个视频'),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              try {
                await _api.deletePlaylist(
                  listCode: pl.listCode,
                  title: pl.title,
                );
                showAppToast('已删除片单', type: AppToastType.success);
                _loadCurrentSubTab();
              } catch (e) {
                showAppToast('删除失败: $e', type: AppToastType.error);
              }
            },
          ),
          onTap: () => NaviService.navigateToHanimePlaylistDetailPage(
            pl.listCode,
            pl.title,
          ),
        ),
      ),
    );
  }

  Widget _buildSubscriptionsTab() {
    if (!_api.isLoggedIn) return _buildLoginPrompt();
    if (_loadingList && _subscriptions == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final data = _subscriptions;
    if (data == null || data.videos.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadCurrentSubTab,
        child: ListView(
          children: const [
            SizedBox(height: 100),
            Center(child: Text('暂无订阅更新')),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        return Obx(() {
          final isTablet = TabletLayoutUtils.isTabletLayout(
            constraints.maxWidth,
          );
          final crossAxisCount = TabletLayoutUtils.gridColumnCount(
            constraints.maxWidth,
          );
          return RefreshIndicator(
            onRefresh: _loadCurrentSubTab,
            child: GridView.builder(
              padding: EdgeInsets.fromLTRB(
                isTablet ? 16 : 12,
                10,
                isTablet ? 16 : 12,
                isTablet ? 40 : 96,
              ),
              itemCount: data.videos.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: isTablet ? 12 : 10,
                crossAxisSpacing: isTablet ? 12 : 10,
                childAspectRatio: 0.92,
              ),
              itemBuilder: (_, i) =>
                  HanimeVideoCardWidget(video: data.videos[i]),
            ),
          );
        });
      },
    );
  }

  Widget _buildHistoryTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('本地历史'),
                selected: !_showOnlineHistory,
                onSelected: (_) => setState(() => _showOnlineHistory = false),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: const Text('站点云端历史'),
                selected: _showOnlineHistory,
                onSelected: (_) {
                  setState(() => _showOnlineHistory = true);
                  _loadCurrentSubTab();
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: _showOnlineHistory
              ? _buildLoginGuardedVideoGrid(
                  _onlineHistory,
                  emptyText: 'Hanime1 云端观看历史为空',
                )
              : _buildLocalHistoryList(),
        ),
      ],
    );
  }

  Widget _buildLocalHistoryList() {
    return Obx(() {
      final list = _shared.hanimeHistory;
      if (list.isEmpty) {
        return const Center(child: Text('暂无 Hanime1 本地观看历史'));
      }
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 96),
        itemCount: list.length + 1,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, idx) {
          if (idx == 0) {
            return Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () {
                  _shared.clearHanimeHistory();
                  showAppToast('已清空本地观看历史', type: AppToastType.success);
                },
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('清空历史'),
              ),
            );
          }
          final item = list[idx - 1];
          final progress = item.durationMs > 0
              ? (item.positionMs / item.durationMs).clamp(0.0, 1.0)
              : 0.0;
          return Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 80,
                  height: 48,
                  child: (item.coverUrl?.isNotEmpty ?? false)
                      ? CachedNetworkImage(
                          imageUrl: item.coverUrl!,
                          fit: BoxFit.cover,
                        )
                      : const Icon(Icons.movie_outlined),
                ),
              ),
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (item.artist?.isNotEmpty ?? false) Text(item.artist!),
                  if (progress > 0) ...[
                    const SizedBox(height: 4),
                    LinearProgressIndicator(value: progress, minHeight: 3),
                  ],
                ],
              ),
              trailing: IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => _shared.removeHanimeHistory(item.videoCode),
              ),
              onTap: () => NaviService.navigateToHanimeDetailPage(item.videoCode),
            ),
          );
        },
      );
    });
  }
}
