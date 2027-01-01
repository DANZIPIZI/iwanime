import 'package:get/get.dart';
import 'package:i_iwara/app/models/iwara_site.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/routes/app_router.dart';
import 'package:i_iwara/app/routes/home_shell_navigation.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/ui/pages/video_detail/services/iwara_viewport_prefetch_service.dart';

enum AppZone {
  iwara,
  hanime,
  multiSite,
}

/// 全局分区与全站点切换协调器（Iwara / Iwara.ai / Hanime1 / 多站壳层状态保活切换）
/// - 应用冷启动默认位于 Iwara（iwara.tv），仅在重启应用时重置
/// - 运行期间记录切换保护窗口，防止弹窗关闭或路由过渡帧把当前站点误回弹到 Iwara
class AppZoneService extends GetxService {
  static AppZoneService get to => Get.find<AppZoneService>();

  static const int hanimeBranchIndex = 5;
  static const int multiSiteBranchIndex = 6;

  final Rx<AppZone> currentZone = AppZone.iwara.obs;
  final Rx<AppSiteId> currentSiteId = AppSiteId.iwara.obs;
  final Rx<IwaraSite> currentIwaraSite = IwaraSite.main.obs;
  int _lastIwaraBranchIndex = 0;
  int? _lastSyncedBranchIndex;

  /// 用户主动切区后的目标分支保护窗口：防止旧分支重绘把刚选中的站点冲回 Iwara
  int? _pendingBranchIndex;
  DateTime? _pendingBranchExpiresAt;

  bool get isHanimeZone => currentZone.value == AppZone.hanime;
  bool get isMultiSiteZone => currentZone.value == AppZone.multiSite;
  bool get isIwaraZone => currentZone.value == AppZone.iwara;
  bool get isIwaraAiActive => activeIwaraSiteId == AppSiteId.iwaraAi;

  /// 当前激活的原生 Iwara 站点 ID（iwara.tv 或 iwara.ai）
  AppSiteId get activeIwaraSiteId {
    final site = Get.isRegistered<AppService>()
        ? Get.find<AppService>().currentSiteMode
        : currentIwaraSite.value;
    return site == IwaraSite.ai ? AppSiteId.iwaraAi : AppSiteId.iwara;
  }

  /// 与 AppService.currentSiteMode 保持单向同步（供无重启切站 / 跨站深链 / 301 自动纠正调用）
  void syncIwaraSiteMode(IwaraSite site) {
    if (currentIwaraSite.value != site) {
      currentIwaraSite.value = site;
    }
    if (isIwaraZone) {
      final expected = site == IwaraSite.ai
          ? AppSiteId.iwaraAi
          : AppSiteId.iwara;
      if (currentSiteId.value != expected) {
        currentSiteId.value = expected;
      }
    }
  }

  void _armBranchTransition(int targetBranchIndex) {
    _pendingBranchIndex = targetBranchIndex;
    _pendingBranchExpiresAt = DateTime.now().add(
      const Duration(milliseconds: 900),
    );
  }

  /// 测试用：显式开启分支切换保护窗口，验证旧分支滞后回调不会回弹到 Iwara
  void armBranchTransitionForTest(int targetBranchIndex) {
    _armBranchTransition(targetBranchIndex);
  }

  /// 根据当前壳分支索引同步当前分区状态（安全防回弹，不覆盖刚发起的切区目标）
  void syncFromBranchIndex(int branchIndex) {
    if (_pendingBranchIndex != null) {
      if (branchIndex == _pendingBranchIndex) {
        _pendingBranchIndex = null;
        _pendingBranchExpiresAt = null;
      } else if (_pendingBranchExpiresAt != null &&
          DateTime.now().isBefore(_pendingBranchExpiresAt!)) {
        // 路由尚在过渡到目标分支，忽略旧分支的滞后回调，避免把选中站点重置回 Iwara
        return;
      } else {
        _pendingBranchIndex = null;
        _pendingBranchExpiresAt = null;
      }
    }

    final expectedZone = switch (branchIndex) {
      hanimeBranchIndex => AppZone.hanime,
      multiSiteBranchIndex => AppZone.multiSite,
      _ => AppZone.iwara,
    };

    if (_lastSyncedBranchIndex == branchIndex &&
        currentZone.value == expectedZone) {
      if (branchIndex == multiSiteBranchIndex &&
          Get.isRegistered<MultiSiteService>()) {
        final active = MultiSiteService.to.activeMultiSite.value;
        if (currentSiteId.value != active) {
          currentSiteId.value = active;
        }
      } else if (expectedZone == AppZone.iwara) {
        final activeIwara = activeIwaraSiteId;
        if (currentSiteId.value != activeIwara) {
          currentSiteId.value = activeIwara;
        }
      }
      return;
    }
    _lastSyncedBranchIndex = branchIndex;

    if (branchIndex == hanimeBranchIndex) {
      if (currentZone.value != AppZone.hanime) {
        currentZone.value = AppZone.hanime;
      }
      if (currentSiteId.value != AppSiteId.hanime1) {
        currentSiteId.value = AppSiteId.hanime1;
      }
      IwaraViewportPrefetchService.instance.onZoneChanged(isHanime: true);
    } else if (branchIndex == multiSiteBranchIndex) {
      if (currentZone.value != AppZone.multiSite) {
        currentZone.value = AppZone.multiSite;
      }
      if (Get.isRegistered<MultiSiteService>()) {
        final active = MultiSiteService.to.activeMultiSite.value;
        if (currentSiteId.value != active) {
          currentSiteId.value = active;
        }
      }
      IwaraViewportPrefetchService.instance.onZoneChanged(isHanime: true);
    } else {
      _lastIwaraBranchIndex = branchIndex;
      if (currentZone.value != AppZone.iwara) {
        currentZone.value = AppZone.iwara;
      }
      final activeIwara = activeIwaraSiteId;
      if (currentSiteId.value != activeIwara) {
        currentSiteId.value = activeIwara;
      }
      IwaraViewportPrefetchService.instance.onZoneChanged(isHanime: false);
    }
  }

  /// 一键切换到全部内置站点中的任意一个（单次点击即时生效，并自动关闭壳内覆盖详情页）
  void switchToSite(AppSiteId target) {
    if (target == AppSiteId.iwara || target == AppSiteId.iwaraAi) {
      final targetIwaraSite = target == AppSiteId.iwaraAi
          ? IwaraSite.ai
          : IwaraSite.main;
      final siteChanged = currentIwaraSite.value != targetIwaraSite;
      currentIwaraSite.value = targetIwaraSite;
      if (Get.isRegistered<AppService>()) {
        Get.find<AppService>().switchIwaraSiteSeamless(targetIwaraSite);
      }
      currentSiteId.value = target;
      switchZone(AppZone.iwara, forcePopToRoot: siteChanged);
      return;
    }
    if (target == AppSiteId.hanime1) {
      switchZone(AppZone.hanime);
      return;
    }
    if (Get.isRegistered<MultiSiteService>()) {
      MultiSiteService.to.selectSite(target);
    }
    currentSiteId.value = target;
    switchZone(AppZone.multiSite);
  }

  /// 手动切换到指定分区（Iwara / Hanime1 / 多站壳层同时在 StatefulShellRoute 中保活）
  void switchZone(AppZone target, {bool forcePopToRoot = false}) {
    // 若通过全局抽屉触发切站，切换同时自动收起抽屉，避免遮挡目标页面
    try {
      if (AppService.globalDrawerKey.currentState?.isDrawerOpen ?? false) {
        AppService.hideGlobalDrawer();
      }
    } catch (_) {}

    final appService = Get.find<AppService>();
    final shell = appService.navigationShell;
    final hasCoveringShellRoute =
        shellNavigatorKey.currentState?.canPop() ?? false;

    if (target == AppZone.hanime) {
      if (appService.currentIndex != hanimeBranchIndex &&
          appService.currentIndex != multiSiteBranchIndex) {
        _lastIwaraBranchIndex = appService.currentIndex;
      }
      _armBranchTransition(hanimeBranchIndex);
      currentZone.value = AppZone.hanime;
      currentSiteId.value = AppSiteId.hanime1;
      IwaraViewportPrefetchService.instance.onZoneChanged(isHanime: true);
      if (hasCoveringShellRoute || shell == null) {
        appRouter.go('/hanime');
      } else if (shell.currentIndex != hanimeBranchIndex) {
        shell.goBranch(hanimeBranchIndex, initialLocation: false);
      }
      appService.currentIndex = hanimeBranchIndex;
    } else if (target == AppZone.multiSite) {
      if (appService.currentIndex != hanimeBranchIndex &&
          appService.currentIndex != multiSiteBranchIndex) {
        _lastIwaraBranchIndex = appService.currentIndex;
      }
      _armBranchTransition(multiSiteBranchIndex);
      currentZone.value = AppZone.multiSite;
      if (Get.isRegistered<MultiSiteService>()) {
        currentSiteId.value = MultiSiteService.to.activeMultiSite.value;
      }
      IwaraViewportPrefetchService.instance.onZoneChanged(isHanime: true);
      if (hasCoveringShellRoute || shell == null) {
        appRouter.go('/multisite');
      } else if (shell.currentIndex != multiSiteBranchIndex) {
        shell.goBranch(multiSiteBranchIndex, initialLocation: false);
      }
      appService.currentIndex = multiSiteBranchIndex;
    } else {
      final destBranch =
          (_lastIwaraBranchIndex == hanimeBranchIndex ||
                  _lastIwaraBranchIndex == multiSiteBranchIndex)
              ? 0
              : _lastIwaraBranchIndex;
      _armBranchTransition(destBranch);
      currentZone.value = AppZone.iwara;
      currentSiteId.value = activeIwaraSiteId;
      IwaraViewportPrefetchService.instance.onZoneChanged(isHanime: false);
      if (hasCoveringShellRoute || forcePopToRoot || shell == null) {
        appRouter.go(HomeShellNavigation.pathForBranchIndex(destBranch));
      } else if (shell.currentIndex != destBranch) {
        shell.goBranch(destBranch, initialLocation: false);
      }
      appService.currentIndex = destBranch;
    }
  }

  void toggleZone() {
    switchZone(isHanimeZone ? AppZone.iwara : AppZone.hanime);
  }
}
