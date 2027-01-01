import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/ui/pages/hanime_account_tab.dart';
import 'package:i_iwara/app/hanime/ui/pages/hanime_home_tab.dart';
import 'package:i_iwara/app/hanime/ui/pages/hanime_search_page.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/download_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/pages/home_page.dart';
import 'package:i_iwara/app/ui/widgets/global_zone_switcher_pill.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// Hanime1 专区主容器（挂在 StatefulShellRoute 分支中与 Iwara 同时保活）
class HanimeZoneShellPage extends StatefulWidget {
  static final GlobalKey<HanimeZoneShellPageState> globalKey =
      GlobalKey<HanimeZoneShellPageState>();

  /// 供平板左侧 NavigationRail 同步显示当前 Hanime1 子页签（0: 首页, 1: 筛选搜索, 2: 账号片单）
  static final RxInt activeSubIndex = 0.obs;

  const HanimeZoneShellPage({super.key});

  @override
  State<HanimeZoneShellPage> createState() => HanimeZoneShellPageState();
}

class HanimeZoneShellPageState extends State<HanimeZoneShellPage>
    implements HomeWidgetInterface {
  final GlobalKey<HanimeHomeTabState> _homeTabKey =
      GlobalKey<HanimeHomeTabState>();
  final GlobalKey<HanimeSearchPageState> _searchTabKey =
      GlobalKey<HanimeSearchPageState>();
  final GlobalKey<HanimeAccountTabState> _accountTabKey =
      GlobalKey<HanimeAccountTabState>();

  int _subIndex = 0;

  void _setSubIndex(int index) {
    final target = index.clamp(0, 2);
    if (HanimeZoneShellPage.activeSubIndex.value != target) {
      HanimeZoneShellPage.activeSubIndex.value = target;
    }
    if (mounted && _subIndex != target) {
      setState(() => _subIndex = target);
    }
  }

  @override
  void refreshCurrent() {
    if (_subIndex == 0) {
      _homeTabKey.currentState?.refresh();
    }
  }

  void openTab(int mainTab, {int? accountSubTab}) {
    _setSubIndex(mainTab);
    if (mainTab.clamp(0, 2) == 2 && accountSubTab != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _accountTabKey.currentState?.selectSubTab(accountSubTab);
      });
    }
  }

  void openSearchWithParams(HanimeSearchParams params) {
    _setSubIndex(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _searchTabKey.currentState?.applyParams(params);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;
    final downloadStore = Get.isRegistered<DownloadService>()
        ? DownloadService.to.store
        : null;
    final screenWidth = MediaQuery.sizeOf(context).width;

    return Obx(() {
      final isTablet = TabletLayoutUtils.isTabletLayout(screenWidth);
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: isTablet
              ? null
              : IconButton(
                  tooltip: '打开全局菜单',
                  icon: const Icon(Icons.menu_rounded),
                  onPressed: AppService.switchGlobalDrawer,
                ),
          titleSpacing: isTablet ? 16 : 0,
          title: isTablet
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const GlobalZoneSwitcherPill(compact: true),
                    const SizedBox(width: 12),
                    Text(
                      switch (_subIndex) {
                        1 => '筛选搜索',
                        2 => '账号与片单',
                        _ => 'Hanime1 首页',
                      },
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                )
              : const GlobalZoneSwitcherPill(compact: true),
          actions: [
            if (shared != null)
              Obx(() {
                final count = shared.totalUniqueCount;
                return IconButton(
                  tooltip: '共同收藏',
                  onPressed: () => NaviService.navigateToSharedLibraryPage(),
                  icon: Badge(
                    isLabelVisible: count > 0,
                    label: Text('$count'),
                    child: const Icon(Icons.bookmarks_outlined),
                  ),
                );
              }),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                ),
                onPressed: () => NaviService.navigateToDownloadTaskListPage(),
                icon: const Icon(Icons.download_rounded, size: 17),
                label: downloadStore != null
                    ? Obx(() {
                        final active =
                            downloadStore.downloadingIds.length +
                            downloadStore.pendingIds.length;
                        return Text(
                          active > 0 ? '下载($active)' : '我的下载',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        );
                      })
                    : const Text(
                        '我的下载',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
            ),
          ],
          bottom: isTablet
              ? null
              : PreferredSize(
                  preferredSize: const Size.fromHeight(44),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                    child: SegmentedButton<int>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment<int>(
                          value: 0,
                          icon: Icon(Icons.home_outlined, size: 17),
                          label: Text(
                            '首页',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        ButtonSegment<int>(
                          value: 1,
                          icon: Icon(Icons.search_rounded, size: 17),
                          label: Text(
                            '筛选搜索',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        ButtonSegment<int>(
                          value: 2,
                          icon: Icon(Icons.person_outline, size: 17),
                          label: Text(
                            '账号片单',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      selected: {_subIndex},
                      onSelectionChanged: (s) {
                        if (s.isNotEmpty) {
                          _setSubIndex(s.first);
                        }
                      },
                      style: ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        backgroundColor: WidgetStateProperty.resolveWith((
                          states,
                        ) {
                          if (states.contains(WidgetState.selected)) {
                            return const Color(
                              0xFFE91E63,
                            ).withValues(alpha: 0.16);
                          }
                          return theme.colorScheme.surfaceContainerLow;
                        }),
                      ),
                    ),
                  ),
                ),
        ),
        body: IndexedStack(
          index: _subIndex,
          children: [
            HanimeHomeTab(
              key: _homeTabKey,
              onOpenSearchPreset: openSearchWithParams,
            ),
            HanimeSearchPage(
              key: _searchTabKey,
              embedded: true,
            ),
            HanimeAccountTab(key: _accountTabKey),
          ],
        ),
      );
    });
  }
}
