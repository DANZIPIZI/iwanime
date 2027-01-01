import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/ui/site_switcher_sheet.dart';
import 'package:i_iwara/app/services/app_zone_service.dart';
import 'package:material_ui/material_ui.dart';

/// 全局切区胶囊按钮：
/// - 在 Iwara / Hanime1 分区保持原版 [Iwara | Hanime1] 双区外观与一键互切，并附轻量「站点」图标展开全部 19 站点
/// - 在其他扩展站点中显示简洁单胶囊，点击展开全部站点切换面板
class GlobalZoneSwitcherPill extends StatelessWidget {
  final bool compact;

  const GlobalZoneSwitcherPill({super.key, this.compact = false});

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<AppZoneService>()) {
      return const SizedBox.shrink();
    }
    final zoneService = AppZoneService.to;
    final theme = Theme.of(context);

    return Obx(() {
      final isMulti = zoneService.isMultiSiteZone;
      if (isMulti) {
        final def = zoneService.currentSiteId.value.def;
        return Material(
          color: theme.colorScheme.surfaceContainerHighest.withValues(
            alpha: 0.92,
          ),
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => SiteSwitcherSheet.show(context),
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 12,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.6,
                  ),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: def.accentColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: compact ? 86 : 112),
                    child: Text(
                      def.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        );
      }

      // 原版 Iwara ⇄ Hanime1 胶囊外观 100% 保留；切到 Iwara.ai 时仅切换首格标识与主题色
      final isHanime = zoneService.isHanimeZone;
      final isIwaraAi = zoneService.activeIwaraSiteId == AppSiteId.iwaraAi;
      final iwaraLabel = isIwaraAi
          ? 'Iwara.ai'
          : (compact ? 'Iwara' : 'Iwara 区');
      final iwaraColor = isIwaraAi
          ? AppSiteId.iwaraAi.def.accentColor
          : const Color(0xFFF89032);
      return Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(
            alpha: 0.92,
          ),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ZoneChip(
              label: iwaraLabel,
              selected: !isHanime,
              activeColor: iwaraColor,
              onTap: () {
                if (!isHanime) {
                  SiteSwitcherSheet.show(context);
                } else {
                  zoneService.switchZone(AppZone.iwara);
                }
              },
            ),
            const SizedBox(width: 2),
            _ZoneChip(
              label: compact ? 'Hanime1' : 'Hanime1 区',
              selected: isHanime,
              activeColor: const Color(0xFFE91E63),
              onTap: () {
                if (isHanime) {
                  SiteSwitcherSheet.show(context);
                } else {
                  zoneService.switchZone(AppZone.hanime);
                }
              },
            ),
            const SizedBox(width: 2),
            Tooltip(
              message: '切换更多站点',
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => SiteSwitcherSheet.show(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    child: Icon(
                      Icons.apps_rounded,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    });
  }
}

class _ZoneChip extends StatelessWidget {
  final String label;
  final bool selected;
  final Color activeColor;
  final VoidCallback onTap;

  const _ZoneChip({
    required this.label,
    required this.selected,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: selected ? activeColor : Colors.transparent,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: selected
                  ? Colors.white
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
