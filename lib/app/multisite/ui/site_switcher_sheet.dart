import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/app_zone_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// 极简全站点分组切换面板（视频 / 漫画 / 写真三区 + 自定义拖拽排序 + 共同收藏快捷入口）
class SiteSwitcherSheet extends StatefulWidget {
  final bool asDialog;

  const SiteSwitcherSheet({super.key, this.asDialog = false});

  /// 运行期内存记住切换面板的滚动位置（重启应用时自然重置回顶部 / Iwara）
  static double _sessionScrollOffset = 0.0;

  static Future<void> show(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (TabletLayoutUtils.isTabletLayout(width)) {
      return showDialog<void>(
        context: context,
        builder: (_) => const Dialog(
          insetPadding: EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: SiteSwitcherSheet(asDialog: true),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const SiteSwitcherSheet(),
    );
  }

  @override
  State<SiteSwitcherSheet> createState() => _SiteSwitcherSheetState();
}

class _SiteSwitcherSheetState extends State<SiteSwitcherSheet> {
  bool _editingOrder = false;
  late SiteCategory _editingCategory;
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _editingCategory = AppZoneService.to.currentSiteId.value.category;
    _scrollController = ScrollController(
      initialScrollOffset: SiteSwitcherSheet._sessionScrollOffset,
    );
    _scrollController.addListener(_rememberScrollOffset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final maxExtent = _scrollController.position.maxScrollExtent;
      final clamped = SiteSwitcherSheet._sessionScrollOffset.clamp(
        0.0,
        maxExtent,
      );
      if ((_scrollController.offset - clamped).abs() > 1.0) {
        _scrollController.jumpTo(clamped);
      }
    });
  }

  void _rememberScrollOffset() {
    if (_scrollController.hasClients) {
      SiteSwitcherSheet._sessionScrollOffset = _scrollController.offset;
    }
  }

  @override
  void dispose() {
    _rememberScrollOffset();
    _scrollController.removeListener(_rememberScrollOffset);
    _scrollController.dispose();
    super.dispose();
  }

  List<SiteDefinition> _sitesFor(SiteCategory cat) {
    if (Get.isRegistered<MultiSiteService>()) {
      return MultiSiteService.to.orderedSitesForCategory(cat);
    }
    return SiteCatalog.ofCategory(cat);
  }

  void _enterEditMode([SiteCategory? category]) {
    setState(() {
      _editingOrder = true;
      if (category != null) _editingCategory = category;
    });
  }

  Future<void> _resetOrder() async {
    if (!Get.isRegistered<MultiSiteService>()) return;
    await MultiSiteService.to.resetSiteOrder();
    showAppToast('已恢复默认站点顺序', type: AppToastType.success);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final zoneService = AppZoneService.to;
    final hasShared = Get.isRegistered<SharedLibraryService>();
    final hasMulti = Get.isRegistered<MultiSiteService>();

    final screenSize = MediaQuery.sizeOf(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: widget.asDialog
            ? BorderRadius.circular(24)
            : const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      constraints: BoxConstraints(
        maxWidth: widget.asDialog ? 720 : double.infinity,
        maxHeight: screenSize.height * (widget.asDialog ? 0.84 : 0.88),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.asDialog) ...[
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: theme.colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 10, 10),
            child: Row(
              children: [
                Text(
                  _editingOrder ? '调整站点顺序' : '切换站点',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (_editingOrder) ...[
                  TextButton(
                    onPressed: _resetOrder,
                    child: const Text('重置'),
                  ),
                  const SizedBox(width: 4),
                  FilledButton.tonal(
                    onPressed: () => setState(() => _editingOrder = false),
                    child: const Text('完成'),
                  ),
                ] else ...[
                  if (hasShared)
                    Obx(() {
                      final favCount =
                          SharedLibraryService.to.totalFavoritesCount;
                      return TextButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          NaviService.navigateToSharedLibraryPage(
                            initialTab: 0,
                          );
                        },
                        icon: const Icon(Icons.star_rounded, size: 18),
                        label: Text(
                          favCount > 0 ? '共同收藏 ($favCount)' : '共同收藏',
                        ),
                      );
                    }),
                  if (hasMulti)
                    TextButton.icon(
                      onPressed: () => _enterEditMode(),
                      icon: const Icon(Icons.swap_vert_rounded, size: 18),
                      label: const Text('排序'),
                    ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          if (_editingOrder && hasMulti)
            Expanded(child: _buildReorderBody(theme))
          else
            Flexible(
              child: SingleChildScrollView(
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                child: Obx(() {
                  final currentId = zoneService.currentSiteId.value;
                  if (hasMulti) {
                    // 订阅自定义排序版本，调整后立即反映
                    MultiSiteService.to.siteOrderVersion.value;
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (int i = 0; i < SiteCategory.values.length; i++) ...[
                        if (i > 0) ...[
                          const SizedBox(height: 18),
                          Divider(
                            height: 1,
                            color: theme.colorScheme.outlineVariant.withValues(
                              alpha: 0.45,
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],
                        _CategorySection(
                          category: SiteCategory.values[i],
                          sites: _sitesFor(SiteCategory.values[i]),
                          currentSiteId: currentId,
                          onSelect: (siteId) {
                            _rememberScrollOffset();
                            Navigator.of(context).pop();
                            zoneService.switchToSite(siteId);
                          },
                          onLongPressEdit: hasMulti
                              ? () => _enterEditMode(SiteCategory.values[i])
                              : null,
                        ),
                      ],
                    ],
                  );
                }),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildReorderBody(ThemeData theme) {
    final multi = MultiSiteService.to;
    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          color: theme.colorScheme.surfaceContainerLow,
          child: Text(
            '按住右侧手柄拖动调整顺序，或使用置顶/箭头微调，修改立即自动保存',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Row(
            children: [
              for (final cat in SiteCategory.values) ...[
                ChoiceChip(
                  avatar: Icon(cat.icon, size: 16),
                  label: Text('${cat.label} (${_sitesFor(cat).length})'),
                  selected: _editingCategory == cat,
                  onSelected: (_) => setState(() => _editingCategory = cat),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
        Expanded(
          child: Obx(() {
            multi.siteOrderVersion.value;
            final sites = multi.orderedSitesForCategory(_editingCategory);
            return ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              buildDefaultDragHandles: false,
              itemCount: sites.length,
              onReorderItem: (oldIndex, newIndex) {
                multi.moveSiteToIndex(_editingCategory, oldIndex, newIndex);
              },
              itemBuilder: (context, index) {
                final def = sites[index];
                return Card(
                  key: ValueKey('reorder_${def.id.key}'),
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  elevation: 0,
                  color: theme.colorScheme.surfaceContainerLow,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: theme.colorScheme.outlineVariant.withValues(
                        alpha: 0.45,
                      ),
                    ),
                  ),
                  child: ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.fromLTRB(12, 2, 6, 2),
                    leading: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 22,
                          child: Text(
                            '${index + 1}',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: def.accentColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ),
                    title: Text(
                      def.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: (def.subtitle?.isNotEmpty ?? false)
                        ? Text(
                            def.subtitle!,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          )
                        : null,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (index > 0)
                          IconButton(
                            tooltip: '置顶',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.vertical_align_top_rounded,
                              size: 18,
                            ),
                            onPressed: () => multi.moveSiteToIndex(
                              _editingCategory,
                              index,
                              0,
                            ),
                          ),
                        IconButton(
                          tooltip: '上移',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(
                            Icons.keyboard_arrow_up_rounded,
                            size: 20,
                          ),
                          onPressed: index > 0
                              ? () => multi.moveSiteToIndex(
                                  _editingCategory,
                                  index,
                                  index - 1,
                                )
                              : null,
                        ),
                        IconButton(
                          tooltip: '下移',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 20,
                          ),
                          onPressed: index < sites.length - 1
                              ? () => multi.moveSiteToIndex(
                                  _editingCategory,
                                  index,
                                  index + 1,
                                )
                              : null,
                        ),
                        ReorderableDragStartListener(
                          index: index,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                            child: Icon(
                              Icons.drag_handle_rounded,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          }),
        ),
      ],
    );
  }
}

class _CategorySection extends StatelessWidget {
  final SiteCategory category;
  final List<SiteDefinition> sites;
  final AppSiteId currentSiteId;
  final ValueChanged<AppSiteId> onSelect;
  final VoidCallback? onLongPressEdit;

  const _CategorySection({
    required this.category,
    required this.sites,
    required this.currentSiteId,
    required this.onSelect,
    this.onLongPressEdit,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 10),
          child: Row(
            children: [
              Icon(
                category.icon,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                '${category.label} (${sites.length})',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final cols = constraints.maxWidth >= 620
                ? 5
                : (constraints.maxWidth >= 460 ? 4 : 3);
            const spacing = 10.0;
            final tileWidth =
                (constraints.maxWidth - spacing * (cols - 1)) / cols;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: sites.map((def) {
                final selected = def.id == currentSiteId;
                return SizedBox(
                  width: tileWidth,
                  child: _SiteTile(
                    def: def,
                    selected: selected,
                    onTap: () => onSelect(def.id),
                    onLongPress: onLongPressEdit,
                  ),
                );
              }).toList(growable: false),
            );
          },
        ),
      ],
    );
  }
}

class _SiteTile extends StatelessWidget {
  final SiteDefinition def;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _SiteTile({
    required this.def,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bgColor = selected
        ? theme.colorScheme.primaryContainer
        : theme.colorScheme.surfaceContainerLow;
    final fgColor = selected
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurface;
    final borderColor = selected
        ? theme.colorScheme.primary
        : theme.colorScheme.outlineVariant.withValues(alpha: 0.55);

    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          constraints: const BoxConstraints(minHeight: 54),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor, width: selected ? 1.4 : 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: def.accentColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      def.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                        color: fgColor,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: fgColor,
                    ),
                ],
              ),
              if (def.subtitle != null && def.subtitle!.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  def.subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 10.5,
                    height: 1.2,
                    color: selected
                        ? fgColor.withValues(alpha: 0.85)
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
