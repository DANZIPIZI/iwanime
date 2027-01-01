import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/hanime/ui/widgets/hanime_video_card_widget.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// Hanime1 首页（顶部轮播 Banner + 多分区横滑栏目）
class HanimeHomeTab extends StatefulWidget {
  final void Function(HanimeSearchParams params)? onOpenSearchPreset;

  const HanimeHomeTab({super.key, this.onOpenSearchPreset});

  @override
  State<HanimeHomeTab> createState() => HanimeHomeTabState();
}

class HanimeHomeTabState extends State<HanimeHomeTab>
    with AutomaticKeepAliveClientMixin {
  final HanimeNetworkService _api = HanimeNetworkService.to;

  HanimeHomeData? _homeData;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    // 优先使用启动时同步预加载好的内存数据，其次 0ms 秒开本地磁盘缓存
    final preloaded = _api.preloadedHome.value ?? _api.getCachedHome();
    if (preloaded != null) {
      _homeData = preloaded;
      _loading = false;
    }
    if (!_api.isHomeFresh) {
      refresh(forceRefresh: false);
    }
  }

  Future<void> refresh({bool forceRefresh = true}) async {
    if (mounted) {
      setState(() {
        _loading = _homeData == null;
        _refreshing = _homeData != null;
        _error = null;
      });
    }
    try {
      final data = await _api.fetchHome(forceRefresh: forceRefresh);
      if (!mounted) return;
      setState(() {
        _homeData = data;
        _loading = false;
        _refreshing = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _openSectionMore(HanimeHomeSection section) {
    final params = HanimeSearchParams(
      genre: section.filterGenre,
      sort: section.filterSort,
      tags: section.filterTag != null ? {section.filterTag!} : const {},
    );
    if (widget.onOpenSearchPreset != null) {
      widget.onOpenSearchPreset!(params);
    } else {
      NaviService.navigateToHanimeSearchPage(initialParams: params);
    }
  }

  void _showHostPicker(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text(
                  '切换 Hanime1 线路域名',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              for (final host in HanimeSearchOptions.hostPresets)
                ListTile(
                  leading: Icon(
                    _api.baseUrl.value == host
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                  ),
                  title: Text(host),
                  onTap: () {
                    _api.setBaseUrl(host);
                    Navigator.pop(ctx);
                    refresh();
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null && _homeData == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_rounded,
                size: 56,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                'Hanime1 首页加载失败',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: refresh,
                    icon: const Icon(Icons.refresh),
                    label: const Text('重试'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await NaviService.navigateToHanimeLoginPage();
                      refresh();
                    },
                    icon: const Icon(Icons.shield_outlined),
                    label: const Text('过盾 / 登录'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _showHostPicker(context),
                    icon: const Icon(Icons.dns_outlined),
                    label: const Text('切换线路'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final data = _homeData;
    if (data == null || (data.banner == null && data.sections.isEmpty)) {
      return RefreshIndicator(
        onRefresh: refresh,
        child: ListView(
          children: [
            const SizedBox(height: 120),
            const Center(child: Text('暂无首页内容，下拉刷新或点击过盾重试')),
            const SizedBox(height: 16),
            Center(
              child: FilledButton.icon(
                onPressed: () async {
                  await NaviService.navigateToHanimeLoginPage();
                  refresh();
                },
                icon: const Icon(Icons.shield_outlined),
                label: const Text('打开内置浏览器过盾'),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: refresh,
      child: Column(
        children: [
          if (_refreshing) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return Obx(() {
                  final isTablet = TabletLayoutUtils.isTabletLayout(
                    constraints.maxWidth,
                  );
                  final density = TabletLayoutUtils.gridDensity;
                  return ListView(
                    padding: EdgeInsets.only(bottom: isTablet ? 40 : 96),
                    children: [
                      if (data.banner != null)
                        _buildBanner(
                          context,
                          data.banner!,
                          isTablet: isTablet,
                          availableWidth: constraints.maxWidth,
                        ),
                      for (final section in data.sections)
                        _buildSection(
                          context,
                          section,
                          isTablet: isTablet,
                          availableWidth: constraints.maxWidth,
                          gridDensity: density,
                        ),
                    ],
                  );
                });
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBanner(
    BuildContext context,
    HanimeBanner banner, {
    required bool isTablet,
    required double availableWidth,
  }) {
    final theme = Theme.of(context);
    if (isTablet) {
      final bannerHeight = availableWidth >= 960 ? 236.0 : 204.0;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          elevation: 0,
          color: theme.colorScheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: InkWell(
            onTap: () => NaviService.navigateToHanimeDetailPage(
              banner.videoCode,
            ),
            child: SizedBox(
              height: bannerHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: banner.picUrl.isNotEmpty
                        ? CachedNetworkImage(
                            imageUrl: banner.picUrl,
                            fit: BoxFit.cover,
                            errorWidget: (_, __, ___) => Container(
                              color: theme.colorScheme.surfaceContainerHighest,
                            ),
                          )
                        : Container(
                            color: theme.colorScheme.surfaceContainerHighest,
                          ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 16,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFE91E63),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              '推荐精选',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            banner.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (banner.description.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              banner.description,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          const Spacer(),
                          FilledButton.tonalIcon(
                            onPressed: () =>
                                NaviService.navigateToHanimeDetailPage(
                                  banner.videoCode,
                                ),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: const Text('立即播放'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: () => NaviService.navigateToHanimeDetailPage(banner.videoCode),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (banner.picUrl.isNotEmpty)
                  CachedNetworkImage(
                    imageUrl: banner.picUrl,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) => Container(
                      color: theme.colorScheme.surfaceContainerHighest,
                    ),
                  )
                else
                  Container(color: theme.colorScheme.surfaceContainerHighest),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                      stops: [0.45, 1.0],
                    ),
                  ),
                ),
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: 12,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE91E63),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '推荐精选',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        banner.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (banner.description.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          banner.description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSection(
    BuildContext context,
    HanimeHomeSection section, {
    required bool isTablet,
    required double availableWidth,
    required String gridDensity,
  }) {
    final theme = Theme.of(context);
    final hasMore = section.filterGenre != null ||
        section.filterSort != null ||
        section.filterTag != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            isTablet ? 16 : 14,
            isTablet ? 18 : 14,
            isTablet ? 12 : 8,
            8,
          ),
          child: Row(
            children: [
              Container(
                width: 4,
                height: 16,
                decoration: BoxDecoration(
                  color: const Color(0xFFE91E63),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  section.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (hasMore)
                TextButton.icon(
                  onPressed: () => _openSectionMore(section),
                  icon: const Icon(Icons.chevron_right, size: 18),
                  iconAlignment: IconAlignment.end,
                  label: const Text('更多'),
                ),
            ],
          ),
        ),
        if (isTablet) ...[
          Builder(
            builder: (context) {
              final crossAxisCount = TabletLayoutUtils.gridColumnCount(
                (availableWidth - 32).clamp(320.0, double.infinity),
                isPortraitCard: section.isSimplified,
                densityOverride: gridDensity,
              );
              final itemCount = hasMore
                  ? math.min(section.videos.length, crossAxisCount * 2)
                  : section.videos.length;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: itemCount,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: crossAxisCount,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: section.isSimplified ? 0.56 : 0.96,
                  ),
                  itemBuilder: (context, index) {
                    return HanimeVideoCardWidget(video: section.videos[index]);
                  },
                ),
              );
            },
          ),
        ] else ...[
          SizedBox(
            height: section.isSimplified ? 255.0 : 192.0,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: section.videos.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                return SizedBox(
                  width: section.isSimplified ? 136.0 : 210.0,
                  child: HanimeVideoCardWidget(video: section.videos[index]),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}
