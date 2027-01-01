import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/services/app_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:material_ui/material_ui.dart';

/// Hanime1 视频卡片（支持普通横版卡片与简略竖版卡片，带共享收藏/点赞状态徽标）
class HanimeVideoCardWidget extends StatelessWidget {
  final HanimeVideoCard video;
  final VoidCallback? onTap;
  final Widget? trailingAction;

  const HanimeVideoCardWidget({
    super.key,
    required this.video,
    this.onTap,
    this.trailingAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final aspectRatio = video.isSimplified ? 0.72 : (16 / 9);
    final shared = Get.isRegistered<SharedLibraryService>()
        ? SharedLibraryService.to
        : null;

    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: InkWell(
        onTapDown: (_) {
          if (Get.isRegistered<HanimeNetworkService>()) {
            HanimeNetworkService.to.prefetchVideoDetail(video.videoCode);
          }
        },
        onTap: onTap ?? () => NaviService.navigateToHanimeDetailPage(video.videoCode),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: aspectRatio,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (video.coverUrl.isNotEmpty)
                    CachedNetworkImage(
                      imageUrl: video.coverUrl,
                      fit: BoxFit.cover,
                      memCacheWidth: video.isSimplified ? 280 : 440,
                      fadeInDuration: const Duration(milliseconds: 120),
                      placeholder: (_, _) => Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Center(
                          child: Icon(Icons.movie_outlined, size: 28),
                        ),
                      ),
                      errorWidget: (_, _, _) => Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Center(
                          child: Icon(Icons.broken_image_outlined, size: 28),
                        ),
                      ),
                    )
                  else
                    Container(
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: const Center(
                        child: Icon(Icons.movie_outlined, size: 28),
                      ),
                    ),
                  // 共同收藏状态角标
                  if (shared != null)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Obx(() {
                        final isFav = shared.isFavorited(
                          SharedMediaSource.hanime,
                          video.videoCode,
                        );
                        if (!isFav) return const SizedBox.shrink();
                        return _MiniBadge(
                          icon: Icons.star_rounded,
                          color: Colors.amber.shade700,
                        );
                      }),
                    ),
                  if (video.isPlaying)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '播放中',
                          style: TextStyle(
                            color: theme.colorScheme.onPrimary,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  if (video.duration != null && video.duration!.isNotEmpty)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: _TextOverlayPill(video.duration!),
                    ),
                  if (video.views != null && video.views!.isNotEmpty)
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: _TextOverlayPill(video.views!),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          video.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                        ),
                      ),
                      if (trailingAction != null) trailingAction!,
                    ],
                  ),
                  if ((video.artist?.isNotEmpty ?? false) ||
                      (video.uploadTime?.isNotEmpty ?? false)) ...[
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (video.artist?.isNotEmpty ?? false) video.artist!,
                        if (video.uploadTime?.isNotEmpty ?? false)
                          video.uploadTime!,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TextOverlayPill extends StatelessWidget {
  final String text;
  const _TextOverlayPill(this.text);

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  const _MiniBadge({required this.icon, required this.color});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Icon(icon, size: 12, color: Colors.white),
      ),
    );
  }
}
