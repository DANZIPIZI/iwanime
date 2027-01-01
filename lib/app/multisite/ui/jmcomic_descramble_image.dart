import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:i_iwara/app/multisite/adapters/manga_adapters.dart';
import 'package:i_iwara/app/multisite/services/site_image_cache_manager.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_x_reader_view.dart';
import 'package:material_ui/material_ui.dart';

/// 漫画 / 写真页面图片渲染组件：
/// - 普通图片使用 CachedNetworkImage 或离线 FileImage（支持自定义 Referer / Cookie）
/// - JMComic 乱序拼图页（stripsCount >= 2）在 GPU 上按精确条带区间零拷贝重组绘制
/// - 支持多图床候选 URL 自动故障转移与单页手动重试
class SiteGalleryImageView extends StatefulWidget {
  final String imageUrl;
  final List<String> fallbackUrls;
  final String? localFilePath;
  final Map<String, String> headers;
  final int stripsCount;
  final BoxFit fit;
  final Alignment? alignment;
  final double? minPlaceholderHeight;
  final void Function(int width, int height)? onImageDimensions;
  final String? pageLabel;

  const SiteGalleryImageView({
    super.key,
    required this.imageUrl,
    this.fallbackUrls = const [],
    this.localFilePath,
    this.headers = const {},
    this.stripsCount = 0,
    this.fit = BoxFit.contain,
    this.alignment,
    this.minPlaceholderHeight,
    this.onImageDimensions,
    this.pageLabel,
  });

  @override
  State<SiteGalleryImageView> createState() => _SiteGalleryImageViewState();
}

class _SiteGalleryImageViewState extends State<SiteGalleryImageView> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ImageInfo? _imageInfo;
  Object? _error;
  int _urlIndex = 0;
  int _retryNonce = 0;

  ui.Image? get _decodedImage => _imageInfo?.image;

  void _clearImageInfo() {
    _imageInfo?.dispose();
    _imageInfo = null;
  }

  bool get _needsDescramble => widget.stripsCount >= 2;

  bool get _hasLocalFile {
    final p = widget.localFilePath;
    return p != null && p.isNotEmpty && File(p).existsSync();
  }

  List<String> get _allUrls {
    final out = <String>[
      if (widget.imageUrl.isNotEmpty) widget.imageUrl,
      ...widget.fallbackUrls.where((u) => u.isNotEmpty),
    ];
    final seen = <String>{};
    return out.where(seen.add).toList(growable: false);
  }

  String get _currentUrl {
    final list = _allUrls;
    if (list.isEmpty) return widget.imageUrl;
    return list[_urlIndex.clamp(0, list.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    if (_needsDescramble) _resolveImage();
  }

  @override
  void didUpdateWidget(covariant SiteGalleryImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.localFilePath != widget.localFilePath ||
        oldWidget.stripsCount != widget.stripsCount) {
      _detachListener();
      _clearImageInfo();
      _error = null;
      _urlIndex = 0;
      if (_needsDescramble) _resolveImage();
    }
  }

  ImageProvider _buildProvider() {
    final ImageProvider base = _hasLocalFile
        ? FileImage(File(widget.localFilePath!))
        : CachedNetworkImageProvider(
            _currentUrl,
            cacheManager: SiteImageCacheManager.instance,
            headers: widget.headers.isEmpty ? null : widget.headers,
          );
    // 封面预览缩略图与超宽原图按目标分辨率限幅解码，显著降低 GPU 纹理内存占用
    if (widget.fit == BoxFit.cover) {
      return ResizeImage.resizeIfNeeded(380, null, base);
    }
    return ResizeImage.resizeIfNeeded(2000, null, base);
  }

  void _resolveImage() {
    _detachListener();
    final provider = _buildProvider();
    final stream = provider.resolve(const ImageConfiguration());
    final listener = ImageStreamListener(
      (info, _) {
        if (!mounted) {
          info.dispose();
          return;
        }
        widget.onImageDimensions?.call(info.image.width, info.image.height);
        setState(() {
          _clearImageInfo();
          _imageInfo = info;
          _error = null;
        });
      },
      onError: (err, _) {
        if (!mounted) return;
        final urls = _allUrls;
        if (!_hasLocalFile && _urlIndex + 1 < urls.length) {
          setState(() {
            _urlIndex++;
            _error = null;
          });
          _resolveImage();
          return;
        }
        setState(() => _error = err);
      },
    );
    _stream = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  void _retry() {
    JmcomicXReaderView.suppressNextCanvasTap();
    setState(() {
      _urlIndex = 0;
      _error = null;
      _clearImageInfo();
      _retryNonce++;
    });
    if (_needsDescramble) _resolveImage();
  }

  void _detachListener() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _detachListener();
    _clearImageInfo();
    super.dispose();
  }

  Widget _buildErrorWidget() {
    final h = widget.minPlaceholderHeight ?? 240;
    return SizedBox(
      height: h,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.broken_image_outlined,
              size: 36,
              color: Colors.white54,
            ),
            const SizedBox(height: 8),
            if (widget.pageLabel != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '${widget.pageLabel} 加载失败',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
            FilledButton.tonalIcon(
              onPressed: _retry,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('重试加载'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoadingWidget() {
    final h = widget.minPlaceholderHeight ?? 280;
    return SizedBox(
      height: h,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(strokeWidth: 2),
            if (widget.pageLabel != null) ...[
              const SizedBox(height: 10),
              Text(
                '正在加载 ${widget.pageLabel}',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final effectiveAlignment =
        widget.alignment ?? JmcomicXReaderView.pageAlignmentOf(context);

    if (!_needsDescramble) {
      if (_hasLocalFile) {
        final provider = ResizeImage.resizeIfNeeded(
          widget.fit == BoxFit.cover ? 380 : 2000,
          null,
          FileImage(File(widget.localFilePath!)),
        );
        if (widget.onImageDimensions != null) {
          return _DimensionReportingImage(
            provider: provider,
            fit: widget.fit,
            alignment: effectiveAlignment,
            onDimensions: widget.onImageDimensions!,
            errorBuilder: (_, _, _) => _buildErrorWidget(),
          );
        }
        return Image(
          image: provider,
          fit: widget.fit,
          alignment: effectiveAlignment,
          errorBuilder: (_, _, _) => _buildErrorWidget(),
        );
      }
      final urls = _allUrls;
      return CachedNetworkImage(
        key: ValueKey('img_${_currentUrl}_$_retryNonce'),
        cacheManager: SiteImageCacheManager.instance,
        imageUrl: _currentUrl,
        httpHeaders: widget.headers.isEmpty ? null : widget.headers,
        memCacheWidth: widget.fit == BoxFit.cover ? 380 : 2000,
        fadeInDuration: const Duration(milliseconds: 110),
        fit: widget.fit,
        alignment: effectiveAlignment,
        imageBuilder: widget.onImageDimensions != null
            ? (_, provider) => _DimensionReportingImage(
                provider: provider,
                fit: widget.fit,
                alignment: effectiveAlignment,
                onDimensions: widget.onImageDimensions!,
              )
            : null,
        placeholder: (_, _) => _buildLoadingWidget(),
        errorWidget: (_, _, _) {
          if (_urlIndex + 1 < urls.length) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _urlIndex + 1 < urls.length) {
                setState(() => _urlIndex++);
              }
            });
            return _buildLoadingWidget();
          }
          return _buildErrorWidget();
        },
      );
    }

    if (_error != null) {
      return _buildErrorWidget();
    }

    final img = _decodedImage;
    if (img == null) {
      return _buildLoadingWidget();
    }

    final painter = _JmcomicDescramblePainter(
      image: img,
      stripsCount: widget.stripsCount,
    );

    if (widget.fit == BoxFit.cover) {
      return ClipRect(
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: img.width.toDouble(),
            height: img.height.toDouble(),
            child: CustomPaint(painter: painter),
          ),
        ),
      );
    }

    final painted = AspectRatio(
      aspectRatio: img.width / img.height,
      child: CustomPaint(painter: painter),
    );
    if (effectiveAlignment != Alignment.center) {
      return Align(alignment: effectiveAlignment, child: painted);
    }
    return painted;
  }
}

class _DimensionReportingImage extends StatefulWidget {
  final ImageProvider provider;
  final BoxFit fit;
  final Alignment alignment;
  final void Function(int width, int height) onDimensions;
  final ImageErrorWidgetBuilder? errorBuilder;

  const _DimensionReportingImage({
    required this.provider,
    required this.fit,
    required this.alignment,
    required this.onDimensions,
    this.errorBuilder,
  });

  @override
  State<_DimensionReportingImage> createState() =>
      _DimensionReportingImageState();
}

class _DimensionReportingImageState extends State<_DimensionReportingImage> {
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void initState() {
    super.initState();
    _probeDimensions();
  }

  @override
  void didUpdateWidget(covariant _DimensionReportingImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.provider != widget.provider) {
      _detach();
      _probeDimensions();
    }
  }

  void _probeDimensions() {
    final stream = widget.provider.resolve(const ImageConfiguration());
    final listener = ImageStreamListener((info, _) {
      final w = info.image.width;
      final h = info.image.height;
      info.dispose();
      _detach();
      if (mounted && w > 0 && h > 0) {
        widget.onDimensions(w, h);
      }
    }, onError: (_, _) => _detach());
    _stream = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  void _detach() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Image(
      image: widget.provider,
      fit: widget.fit,
      alignment: widget.alignment,
      errorBuilder: widget.errorBuilder,
    );
  }
}

class _JmcomicDescramblePainter extends CustomPainter {
  final ui.Image image;
  final int stripsCount;

  _JmcomicDescramblePainter({
    required this.image,
    required this.stripsCount,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = image.width.toDouble();
    final h = image.height;
    final scaleX = size.width / w;
    final scaleY = size.height / h.toDouble();
    final paint = Paint()..filterQuality = FilterQuality.medium;

    final bounds = JmcomicAdapter.computeStripBounds(h, stripsCount);
    for (final b in bounds) {
      final src = Rect.fromLTWH(0, b.srcTop.toDouble(), w, b.height.toDouble());
      final dst = Rect.fromLTWH(
        0,
        b.dstTop * scaleY,
        w * scaleX,
        b.height * scaleY,
      );
      canvas.drawImageRect(image, src, dst, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _JmcomicDescramblePainter oldDelegate) {
    return oldDelegate.image != image || oldDelegate.stripsCount != stripsCount;
  }
}
