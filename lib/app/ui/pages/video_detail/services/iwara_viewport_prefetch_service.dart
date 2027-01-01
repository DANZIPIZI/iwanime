import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/services/app_zone_service.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/app/services/iwara_file_source_client.dart';
import 'package:i_iwara/app/services/media_stream_accelerator.dart';
import 'package:i_iwara/app/ui/pages/video_detail/services/video_cache_manager.dart';
import 'package:i_iwara/app/ui/pages/video_detail/services/video_detail_prefetcher.dart';

/// Iwara 列表视口分层秒开预热协调器（严格零竞争、绝不拖慢首页与 Hanime1）：
///
/// 分层策略：
/// 1. **阶段 A（停顿 180ms，纯元数据 ~3.4 KB/条）**：
///    对当前屏最近活跃的前 10 张卡片预取 JSON 详情与签名源清单（完整覆盖手机 6–8 卡、平板 10 卡，
///    合计仅 ~34 KB，零视频流量），同时保活 `filesq.iwara.tv` 长连接，消除点播前的两跳 1.5–4.5s 等待；
/// 2. **阶段 B（停顿 450ms，严格单线程串行 768 KB 头部预缓）**：
///    仅在 Iwara 分区且度过启动首屏 2.0s 保护期后，将前 6 张可见卡片送入原生代理的
///    **单线程串行队列**（同一时刻永远最多 1 条后台头预取，绝不堵塞 5G/VPN 与首页封面），
///    逐条把 `ftyp + moov (247–464 KB) + 首 2.5–5 秒画面` 缓入内存 LRU（最多 16 条，6 分钟有效）；
/// 3. **手指按下卡片瞬间（[onCardTapDown]）**：
///    立即清空/中止其它无关卡片的背景预取（把 100% 带宽让给目标视频），并启动 Iwara Turbo
///    活跃流式预热：若已命中 768 KB 内存头，~2ms 喂给 mpv、~200–350ms 秒播；
///    若未命中，则自动启动同分片热节点竞速 + 3×256 KB 并行冷启，冷点也逼近/超越 Hanime1；
/// 4. **分区隔离与多 Tab 排序保护**：
///    切换到 Hanime1 分区时瞬间取消全部 Iwara 背景预取；可见排序按 `fraction DESC, lastSeenSeq DESC`，
///    彻底杜绝多 Tab `keepAlive` 旧卡片霸占名额。
class IwaraViewportPrefetchService {
  IwaraViewportPrefetchService._();

  static final IwaraViewportPrefetchService instance =
      IwaraViewportPrefetchService._();

  static const Duration metadataSettleDelay = Duration(milliseconds: 180);
  static const Duration headPrefetchSettleDelay = Duration(milliseconds: 450);
  static const Duration startupGracePeriod = Duration(seconds: 2);
  static const double minVisibleFraction = 0.50;
  static const int maxMetadataCards = 10;
  static const int maxHeadPrefetchCards = 6;

  final DateTime _createdAt = DateTime.now();
  final Map<int, _VisibleCardEntry> _visibleByToken =
      <int, _VisibleCardEntry>{};
  int _seq = 0;
  int _activeVideoDetailCount = 0;
  bool _pausedForOtherZone = false;
  Timer? _metadataTimer;
  Timer? _headPrefetchTimer;

  @visibleForTesting
  int get activeVideoDetailCount => _activeVideoDetailCount;

  @visibleForTesting
  bool get isPausedForOtherZone => _pausedForOtherZone;

  bool get _isInHanimeZone {
    if (_pausedForOtherZone) return true;
    if (Get.isRegistered<AppZoneService>()) {
      return AppZoneService.to.isHanimeZone;
    }
    return false;
  }

  /// 分区切换联动：切去 Hanime1 时立即暂停并清空所有在途 Iwara 背景预取，切回 Iwara 时自动恢复
  void onZoneChanged({required bool isHanime}) {
    _pausedForOtherZone = isHanime;
    if (isHanime) {
      _metadataTimer?.cancel();
      _headPrefetchTimer?.cancel();
      cancelBackgroundMediaPrefetches();
    } else if (_activeVideoDetailCount == 0 && _visibleByToken.isNotEmpty) {
      IwaraFileSourceClient.instance.warmupConnection();
      _scheduleTimers();
    }
  }

  /// 记录列表卡片可见度变化；快速滑动时持续防抖不发任何请求
  void onCardVisibilityChanged({
    required int token,
    required String videoId,
    required double visibleFraction,
  }) {
    if (videoId.isEmpty) return;
    if (visibleFraction >= minVisibleFraction) {
      _visibleByToken[token] = _VisibleCardEntry(
        videoId: videoId,
        fraction: visibleFraction,
        lastSeenSeq: ++_seq,
      );
    } else {
      _visibleByToken.remove(token);
    }

    if (_activeVideoDetailCount > 0 || _isInHanimeZone) return;
    _scheduleTimers();
  }

  /// 卡片销毁时摘除可见记录
  void onCardDisposed(int token) {
    _visibleByToken.remove(token);
  }

  /// 手指刚碰到卡片（比 onTap + 页面转场早 100–350ms）：
  /// 立刻停止其它无关背景预取（若目标视频正在预取中则保留衔接），把 100% 带宽交给目标视频并启动 Turbo 活跃预热
  void onCardTapDown(String videoId) {
    if (videoId.isEmpty) return;
    _headPrefetchTimer?.cancel();
    String? keepUrl;
    final cachedInfo = VideoCacheManager().getVideoInfo(videoId);
    final fileUrl = cachedInfo?.fileUrl;
    if (fileUrl != null && !cachedInfo!.isExternalVideo) {
      final cachedSources = VideoCacheManager().getVideoSources(fileUrl);
      if (cachedSources != null && cachedSources.isNotEmpty) {
        keepUrl = VideoDetailPrefetcher.pickTargetMediaUrl(cachedSources);
      }
    }
    cancelBackgroundMediaPrefetches(keepUrl: keepUrl);
    IwaraFileSourceClient.instance.warmupConnection();
    VideoDetailPrefetcher.instance.prefetch(
      videoId,
      mediaMode: PrefetchMediaMode.fullPrewarm,
    );
  }

  /// 进入视频详情页：暂停列表背景预取，把全部网络管道留给当前播放视频
  void enterVideoDetail(String videoId) {
    _activeVideoDetailCount++;
    _metadataTimer?.cancel();
    _headPrefetchTimer?.cancel();
  }

  /// 离开视频详情页：恢复列表视口分层预热
  void leaveVideoDetail() {
    if (_activeVideoDetailCount > 0) {
      _activeVideoDetailCount--;
    }
    if (_activeVideoDetailCount == 0 &&
        !_isInHanimeZone &&
        _visibleByToken.isNotEmpty) {
      _scheduleTimers();
    }
  }

  /// 从当前可见卡片里按可见度与「最近活跃顺序」挑出去重后的前 [limit] 条 ID
  @visibleForTesting
  List<String> topVisibleVideoIds({int limit = maxMetadataCards}) {
    if (_visibleByToken.isEmpty) return const <String>[];
    final sorted = _visibleByToken.values.toList()
      ..sort((a, b) {
        final byFrac = b.fraction.compareTo(a.fraction);
        if (byFrac != 0) return byFrac;
        // 最近进入/更新可见态的卡片优先，彻底避免 keepAlive 旧 Tab 隐藏卡片挤占名额
        return b.lastSeenSeq.compareTo(a.lastSeenSeq);
      });
    final seen = <String>{};
    final result = <String>[];
    for (final entry in sorted) {
      if (seen.add(entry.videoId)) {
        result.add(entry.videoId);
        if (result.length >= limit) break;
      }
    }
    return result;
  }

  @visibleForTesting
  void resetForTest() {
    _metadataTimer?.cancel();
    _headPrefetchTimer?.cancel();
    _visibleByToken.clear();
    _activeVideoDetailCount = 0;
    _pausedForOtherZone = false;
    _seq = 0;
  }

  void _scheduleTimers() {
    _metadataTimer?.cancel();
    _headPrefetchTimer?.cancel();
    if (_visibleByToken.isEmpty || _isInHanimeZone) return;

    _metadataTimer = Timer(metadataSettleDelay, _runMetadataPrefetch);

    // 启动首屏 2.0s 保护期：避免刚打开软件时与首页封面及 Hanime1 启动预加载争抢管道
    final elapsedSinceStart = DateTime.now().difference(_createdAt);
    final remainingGrace = startupGracePeriod - elapsedSinceStart;
    final headDelay = remainingGrace > headPrefetchSettleDelay
        ? remainingGrace
        : headPrefetchSettleDelay;
    _headPrefetchTimer = Timer(headDelay, _runSerialHeadPrefetch);
  }

  void _runMetadataPrefetch() {
    if (_activeVideoDetailCount > 0 || _isInHanimeZone) return;
    IwaraFileSourceClient.instance.warmupConnection();
    final ids = topVisibleVideoIds(limit: maxMetadataCards);
    for (final id in ids) {
      VideoDetailPrefetcher.instance.prefetch(
        id,
        mediaMode: PrefetchMediaMode.none,
      );
    }
  }

  void _runSerialHeadPrefetch() {
    if (_activeVideoDetailCount > 0 || _isInHanimeZone) return;
    if (!_shouldPrefetchMediaHead()) return;

    final ids = topVisibleVideoIds(limit: maxHeadPrefetchCards);
    for (final id in ids) {
      VideoDetailPrefetcher.instance.prefetch(
        id,
        mediaMode: PrefetchMediaMode.head768k,
      );
    }
  }

  bool _shouldPrefetchMediaHead() {
    if (!Get.isRegistered<ConfigService>()) return true;
    final cfg = Get.find<ConfigService>();
    if (cfg[ConfigKey.USE_PROXY] == true) return false;
    if (cfg[ConfigKey.AUTO_PLAY_VIDEO_ON_FIRST_ENTER] == false) return false;
    return true;
  }

  /// 切换 Iwara 主站 / AI 站时清空当前视口预取记录并取消在途背景预热，防止跨站预取串流
  void resetForSiteChange() {
    _metadataTimer?.cancel();
    _headPrefetchTimer?.cancel();
    _visibleByToken.clear();
    cancelBackgroundMediaPrefetches();
  }

  /// 主动取消背景预取（供点播/切换分区需要立即释放带宽的场景调用）
  void cancelBackgroundMediaPrefetches({String? keepUrl}) {
    MediaStreamAccelerator.instance.cancelBackgroundPrefetches(
      keepUrl: keepUrl,
    );
  }
}

class _VisibleCardEntry {
  const _VisibleCardEntry({
    required this.videoId,
    required this.fraction,
    required this.lastSeenSeq,
  });

  final String videoId;
  final double fraction;
  final int lastSeenSeq;
}
