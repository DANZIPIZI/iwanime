import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/services/config_service.dart';

/// 类 PiliPlus 双区统一平板排版判断与网格/分栏参数计算工具。
///
/// - 触发规则：默认 `auto` 下宽度 ≥ 600dp 即启用平板模式；可在「布局设置」里手动切换
///   `auto` / `force_on` / `force_off`。
/// - 网格密度：支持 `spacious`（偏宽）/ `standard`（PiliPlus 经典 3–5 列）/ `compact`（紧凑 4–6 列），
///   统一驱动 Iwara 列表、Hanime1 首页/搜索/账号片单/播放列表以及共享收藏/下载中心的多列排版。
/// - 详情页分屏：横屏平板采用经典 PiliPlus 左右 62% / 38% 分栏；竖屏平板采用顶部限高播放器（≤ 45% 屏高）。
class TabletLayoutUtils {
  const TabletLayoutUtils._();

  static const double tabletBreakpointWidth = 600.0;
  static const double splitDetailMinWidth = 760.0;

  static ConfigService? get _cfg =>
      Get.isRegistered<ConfigService>() ? Get.find<ConfigService>() : null;

  static String get layoutMode =>
      (_cfg?[ConfigKey.TABLET_LAYOUT_MODE] as String?) ?? 'auto';

  static String get gridDensity =>
      (_cfg?[ConfigKey.TABLET_GRID_DENSITY] as String?) ?? 'standard';

  /// 当前宽度是否应启用平板排版（读取响应式 ConfigService，可放进 Obx 中自动刷新）
  static bool isTabletLayout(double width, {String? modeOverride}) {
    final mode = modeOverride ?? layoutMode;
    switch (mode) {
      case 'force_on':
        return true;
      case 'force_off':
        return false;
      default:
        return width >= tabletBreakpointWidth;
    }
  }

  /// 视频详情页是否启用「左播放器 62% + 右简介/评论/相关 38%」横屏双栏分屏
  static bool shouldUseSplitDetailLayout(
    Size size, {
    String? modeOverride,
  }) {
    final mode = modeOverride ?? layoutMode;
    if (mode == 'force_off') return false;
    final isLandscape = size.width > size.height;
    if (mode == 'force_on') {
      return isLandscape && size.width >= 560.0;
    }
    return isLandscape && size.width >= splitDetailMinWidth;
  }

  /// 是否处于平板竖屏状态（上播放器限高 ≤ 45% 屏高，避免 16:9 播放器占掉过大空间）
  static bool isPortraitTablet(Size size, {String? modeOverride}) {
    return isTabletLayout(size.width, modeOverride: modeOverride) &&
        size.height >= size.width;
  }

  /// 类 PiliPlus 详情页右侧信息/评论面板宽度（约 38%，夹在 340..460dp 避免过窄或挤占画面）
  static double detailSidePanelWidth(double totalWidth) {
    return (totalWidth * 0.38).clamp(340.0, 460.0);
  }

  /// 计算网格列数（适用于 Hanime1 首页/搜索/片单/相关、共享收藏、下载任务及平板模式下的 Iwara 列表）
  ///
  /// [isPortraitCard] 为 true 表示竖版封面卡（如 Hanime 简略海报卡），单列宽度更窄、列数更多。
  static int gridColumnCount(
    double availableWidth, {
    bool isPortraitCard = false,
    String? modeOverride,
    String? densityOverride,
  }) {
    if (!availableWidth.isFinite || availableWidth <= 0) return 2;
    final tablet = isTabletLayout(availableWidth, modeOverride: modeOverride);
    if (!tablet) {
      return isPortraitCard ? 3 : 2;
    }

    final density = densityOverride ?? gridDensity;
    final double targetCardWidth = switch ((isPortraitCard, density)) {
      (true, 'spacious') => 176.0,
      (true, 'compact') => 126.0,
      (true, _) => 150.0, // standard
      (false, 'spacious') => 260.0,
      (false, 'compact') => 185.0,
      (false, _) => 218.0, // standard: 竖屏平板(~720dp) 3列，横屏平板(~1050dp) 4-5列
    };

    final minCols = isPortraitCard ? 4 : 3;
    final maxCols = isPortraitCard ? 7 : 6;
    return (availableWidth / targetCardWidth).floor().clamp(minCols, maxCols);
  }
}
