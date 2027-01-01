import 'dart:convert';
import 'dart:ui' show Color;
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/db/database_service.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:sqlite3/common.dart';

enum SharedMediaSource {
  // 视频 (16)
  iwara('iwara', AppSiteId.iwara),
  hanime('hanime', AppSiteId.hanime1),
  iwaraAi('iwara_ai', AppSiteId.iwaraAi),
  rule34video('r34v', AppSiteId.rule34video),
  missav('missav', AppSiteId.missav),
  jable('jable', AppSiteId.jable),
  rouvideo('rouvideo', AppSiteId.rouvideo),
  pornhub('pornhub', AppSiteId.pornhub),
  hentaihaven('hentaihaven', AppSiteId.hentaihaven),
  av123('av123', AppSiteId.av123),
  supjav('supjav', AppSiteId.supjav),
  xhamster('xhamster', AppSiteId.xhamster),
  spankbang('spankbang', AppSiteId.spankbang),
  thumbzilla('thumbzilla', AppSiteId.thumbzilla),
  koreanbj('koreanbj', AppSiteId.koreanbj),
  camwhoresbay('camwhoresbay', AppSiteId.camwhoresbay),
  // 漫画 / 二次元单图 (9)
  ehentai('ehentai', AppSiteId.ehentai),
  exhentai('exhentai', AppSiteId.exhentai),
  nhentai('nhentai', AppSiteId.nhentai),
  hitomi('hitomi', AppSiteId.hitomi),
  wnacg('wnacg', AppSiteId.wnacg),
  jmcomic('jmcomic', AppSiteId.jmcomic),
  pica('pica', AppSiteId.pica),
  yandere('yandere', AppSiteId.yandere),
  gelbooru('gelbooru', AppSiteId.gelbooru),
  // 写真 (7)
  fourkhd('4khd', AppSiteId.fourkhd),
  everia('everia', AppSiteId.everia),
  fourkup('4kup', AppSiteId.fourkup),
  galleryepic('galleryepic', AppSiteId.galleryepic),
  cosplaytele('cosplaytele', AppSiteId.cosplaytele),
  nudecosplay('nudecosplay', AppSiteId.nudecosplay),
  pornpics('pornpics', AppSiteId.pornpics);

  const SharedMediaSource(this.value, this.siteId);
  final String value;
  final AppSiteId siteId;

  SiteCategory get category => siteId.category;
  String get displayLabel => siteId.def.name;
  Color get accentColor => siteId.def.accentColor;

  static SharedMediaSource? tryFromValue(String raw) {
    final normalized = raw.trim().toLowerCase();
    for (final s in SharedMediaSource.values) {
      if (s.value == normalized || s.name.toLowerCase() == normalized) {
        return s;
      }
    }
    if (normalized == 'hanime1') return SharedMediaSource.hanime;
    if (normalized == 'iwara.ai' || normalized == 'iwaraai') {
      return SharedMediaSource.iwaraAi;
    }
    return null;
  }

  static SharedMediaSource fromValue(String raw) =>
      tryFromValue(raw) ?? SharedMediaSource.iwara;

  static SharedMediaSource fromSiteId(AppSiteId id) {
    for (final s in SharedMediaSource.values) {
      if (s.siteId == id) return s;
    }
    return SharedMediaSource.iwara;
  }
}

class SharedMediaItem {
  final SharedMediaSource source;
  final String mediaId;
  final String title;
  final String? coverUrl;
  final String? authorName;
  final String? authorId;
  final String? durationText;
  final Map<String, dynamic> extra;
  final bool isFavorite;
  final bool isLiked;
  final int? favoritedAt;
  final int? likedAt;
  final int updatedAt;

  const SharedMediaItem({
    required this.source,
    required this.mediaId,
    required this.title,
    this.coverUrl,
    this.authorName,
    this.authorId,
    this.durationText,
    this.extra = const {},
    this.isFavorite = false,
    this.isLiked = false,
    this.favoritedAt,
    this.likedAt,
    this.updatedAt = 0,
  });

  String get key => '${source.value}:$mediaId';

  SharedMediaItem copyWith({
    String? title,
    String? coverUrl,
    String? authorName,
    String? authorId,
    String? durationText,
    Map<String, dynamic>? extra,
    bool? isFavorite,
    bool? isLiked,
    int? favoritedAt,
    int? likedAt,
    int? updatedAt,
  }) {
    return SharedMediaItem(
      source: source,
      mediaId: mediaId,
      title: title ?? this.title,
      coverUrl: coverUrl ?? this.coverUrl,
      authorName: authorName ?? this.authorName,
      authorId: authorId ?? this.authorId,
      durationText: durationText ?? this.durationText,
      extra: extra ?? this.extra,
      isFavorite: isFavorite ?? this.isFavorite,
      isLiked: isLiked ?? this.isLiked,
      favoritedAt: favoritedAt ?? this.favoritedAt,
      likedAt: likedAt ?? this.likedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory SharedMediaItem.fromRow(Row row) {
    Map<String, dynamic> parsedExtra = const {};
    final rawExtra = row['extra_json'] as String?;
    if (rawExtra != null && rawExtra.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawExtra);
        if (decoded is Map<String, dynamic>) {
          parsedExtra = decoded;
        }
      } catch (_) {}
    }
    return SharedMediaItem(
      source: SharedMediaSource.fromValue((row['source'] as String?) ?? 'iwara'),
      mediaId: (row['media_id'] as String?) ?? '',
      title: (row['title'] as String?) ?? '',
      coverUrl: row['cover_url'] as String?,
      authorName: row['author_name'] as String?,
      authorId: row['author_id'] as String?,
      durationText: row['duration_text'] as String?,
      extra: parsedExtra,
      isFavorite: ((row['is_favorite'] as int?) ?? 0) == 1,
      isLiked: ((row['is_liked'] as int?) ?? 0) == 1,
      favoritedAt: row['favorited_at'] as int?,
      likedAt: row['liked_at'] as int?,
      updatedAt: (row['updated_at'] as int?) ?? 0,
    );
  }

  factory SharedMediaItem.fromSiteItem(SiteMediaItem item) {
    return SharedMediaItem(
      source: SharedMediaSource.fromSiteId(item.siteId),
      mediaId: item.mediaId,
      title: item.title,
      coverUrl: item.coverUrl,
      authorName: item.authorName,
      durationText: item.badgeText,
      extra: {
        'url': item.url,
        'category': item.siteId.category.value,
        if (item.coverHeaders.isNotEmpty) 'coverHeaders': item.coverHeaders,
        if (item.categoryLabel != null) 'categoryLabel': item.categoryLabel,
        if (item.extra.isNotEmpty) 'siteExtra': item.extra,
      },
    );
  }

  SiteMediaItem toSiteMediaItem() {
    final headersRaw = extra['coverHeaders'];
    final headers = <String, String>{};
    if (headersRaw is Map) {
      headersRaw.forEach((k, v) {
        if (k != null && v != null) {
          headers[k.toString()] = v.toString();
        }
      });
    }
    final siteExtraRaw = extra['siteExtra'];
    return SiteMediaItem(
      siteId: source.siteId,
      mediaId: mediaId,
      url: (extra['url'] as String?) ?? '',
      title: title,
      coverUrl: coverUrl ?? '',
      badgeText: durationText,
      authorName: authorName,
      categoryLabel: extra['categoryLabel'] as String?,
      coverHeaders: headers,
      extra: siteExtraRaw is Map<String, dynamic> ? siteExtraRaw : const {},
    );
  }
}

class HanimeWatchHistoryEntry {
  final String videoCode;
  final String title;
  final String? coverUrl;
  final String? artist;
  final String? durationText;
  final int positionMs;
  final int durationMs;
  final int watchedAt;

  const HanimeWatchHistoryEntry({
    required this.videoCode,
    required this.title,
    this.coverUrl,
    this.artist,
    this.durationText,
    this.positionMs = 0,
    this.durationMs = 0,
    required this.watchedAt,
  });

  factory HanimeWatchHistoryEntry.fromRow(Row row) {
    return HanimeWatchHistoryEntry(
      videoCode: (row['video_code'] as String?) ?? '',
      title: (row['title'] as String?) ?? '',
      coverUrl: row['cover_url'] as String?,
      artist: row['artist'] as String?,
      durationText: row['duration_text'] as String?,
      positionMs: (row['position_ms'] as int?) ?? 0,
      durationMs: (row['duration_ms'] as int?) ?? 0,
      watchedAt: (row['watched_at'] as int?) ?? 0,
    );
  }
}

/// 跨区共享收藏服务（同时收录全部内置站点，升级时自动将旧版「共同喜欢」并入「共同收藏」）
class SharedLibraryService extends GetxService {
  static SharedLibraryService get to => Get.find<SharedLibraryService>();

  static const String _tag = 'SharedLibraryService';

  late final CommonDatabase _db;

  /// key = "${source.value}:$mediaId"
  final RxMap<String, SharedMediaItem> itemsByKey =
      <String, SharedMediaItem>{}.obs;
  final RxList<HanimeWatchHistoryEntry> hanimeHistory =
      <HanimeWatchHistoryEntry>[].obs;

  @override
  void onInit() {
    super.onInit();
    _db = DatabaseService().database;
    migrateLegacyLikesToFavorites(_db);
    reload();
    reloadHanimeHistory();
  }

  /// 幂等迁移：升级软件后自动把旧版 `is_liked = 1` 的「共同喜欢」记录全部并入「共同收藏」，
  /// 保留原有收藏时间（若原先未收藏则沿用点赞时间/更新时间），不丢失任何条目。
  static int migrateLegacyLikesToFavorites(CommonDatabase db) {
    try {
      final rows = db.select(
        'SELECT COUNT(*) AS cnt FROM shared_media_items WHERE is_liked = 1',
      );
      final count = (rows.isNotEmpty ? (rows.first['cnt'] as int?) : 0) ?? 0;
      if (count <= 0) return 0;
      db.execute(
        '''
        UPDATE shared_media_items
        SET is_favorite = 1,
            favorited_at = COALESCE(favorited_at, liked_at, updated_at),
            is_liked = 0
        WHERE is_liked = 1
        ''',
      );
      LogUtils.i('已自动将 $count 条旧版共同喜欢记录合并至共同收藏', _tag);
      return count;
    } catch (e) {
      LogUtils.e('合并旧版共同喜欢至共同收藏失败', tag: _tag, error: e);
      return 0;
    }
  }

  static String buildKey(SharedMediaSource source, String mediaId) =>
      '${source.value}:$mediaId';

  void reload() {
    try {
      final result = _db.select(
        '''
        SELECT * FROM shared_media_items
        WHERE is_favorite = 1
        ORDER BY updated_at DESC
        ''',
      );
      final map = <String, SharedMediaItem>{};
      for (final row in result) {
        final rawSource = (row['source'] as String?) ?? '';
        if (SharedMediaSource.tryFromValue(rawSource) == null) {
          continue;
        }
        final item = SharedMediaItem.fromRow(row);
        if (item.mediaId.isNotEmpty) {
          map[item.key] = item;
        }
      }
      itemsByKey.assignAll(map);
    } catch (e) {
      LogUtils.e('加载共享收藏失败', tag: _tag, error: e);
    }
  }

  bool isFavorited(SharedMediaSource source, String mediaId) {
    return itemsByKey[buildKey(source, mediaId)]?.isFavorite ?? false;
  }

  int get totalFavoritesCount =>
      itemsByKey.values.where((e) => e.isFavorite).length;

  int get totalUniqueCount => totalFavoritesCount;

  List<SharedMediaItem> queryFavorites({
    SharedMediaSource? source,
    SiteCategory? category,
    String query = '',
  }) {
    final normalized = query.trim().toLowerCase();
    final list = itemsByKey.values.where((item) {
      if (!item.isFavorite) return false;
      if (category != null && item.source.category != category) return false;
      if (source != null && item.source != source) return false;
      if (normalized.isNotEmpty) {
        final hay =
            '${item.title} ${item.authorName ?? ''} ${item.mediaId} ${item.source.displayLabel}'
                .toLowerCase();
        if (!hay.contains(normalized)) return false;
      }
      return true;
    }).toList();
    list.sort(
      (a, b) => (b.favoritedAt ?? b.updatedAt).compareTo(
        a.favoritedAt ?? a.updatedAt,
      ),
    );
    return list;
  }

  /// 当前已收藏过的来源列表（用于共同收藏页简洁筛选）
  List<SharedMediaSource> availableSources({
    SiteCategory? category,
  }) {
    final seen = <SharedMediaSource>{};
    for (final item in itemsByKey.values) {
      if (!item.isFavorite) continue;
      if (category != null && item.source.category != category) continue;
      seen.add(item.source);
    }
    return SharedMediaSource.values.where(seen.contains).toList(growable: false);
  }

  /// 切换共享收藏状态，返回切换后的状态（true = 已收藏）
  bool toggleFavorite(SharedMediaItem metadata) {
    final key = metadata.key;
    final existing = itemsByKey[key];
    final nextFav = !(existing?.isFavorite ?? false);
    final now = DateTime.now().millisecondsSinceEpoch;

    final updated = (existing ?? metadata).copyWith(
      title: metadata.title.isNotEmpty ? metadata.title : existing?.title,
      coverUrl: (metadata.coverUrl?.isNotEmpty ?? false)
          ? metadata.coverUrl
          : existing?.coverUrl,
      authorName: (metadata.authorName?.isNotEmpty ?? false)
          ? metadata.authorName
          : existing?.authorName,
      authorId: (metadata.authorId?.isNotEmpty ?? false)
          ? metadata.authorId
          : existing?.authorId,
      durationText: (metadata.durationText?.isNotEmpty ?? false)
          ? metadata.durationText
          : existing?.durationText,
      extra: metadata.extra.isNotEmpty ? metadata.extra : existing?.extra,
      isFavorite: nextFav,
      isLiked: false,
      favoritedAt: nextFav ? now : existing?.favoritedAt,
      updatedAt: now,
    );

    _persistItem(updated);
    return nextFav;
  }

  /// 自动修复并持久化缺失或失效的封面 URL（供共同收藏页回填调用）
  void updateCoverUrl(
    SharedMediaSource source,
    String mediaId,
    String newCoverUrl,
  ) {
    final trimmed = newCoverUrl.trim();
    if (trimmed.isEmpty) return;
    final key = buildKey(source, mediaId);
    final existing = itemsByKey[key];
    if (existing == null || existing.coverUrl == trimmed) return;
    _persistItem(
      existing.copyWith(
        coverUrl: trimmed,
        updatedAt: existing.updatedAt,
      ),
    );
  }

  void removeFavorite(SharedMediaSource source, String mediaId) {
    final existing = itemsByKey[buildKey(source, mediaId)];
    if (existing == null || !existing.isFavorite) return;
    _persistItem(
      existing.copyWith(
        isFavorite: false,
        isLiked: false,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  void _persistItem(SharedMediaItem item) {
    try {
      if (!item.isFavorite && !item.isLiked) {
        _db.execute(
          'DELETE FROM shared_media_items WHERE source = ? AND media_id = ?',
          [item.source.value, item.mediaId],
        );
        itemsByKey.remove(item.key);
        return;
      }

      _db.execute(
        '''
        INSERT INTO shared_media_items(
          source, media_id, title, cover_url, author_name, author_id,
          duration_text, extra_json, is_favorite, is_liked,
          favorited_at, liked_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source, media_id) DO UPDATE SET
          title = excluded.title,
          cover_url = excluded.cover_url,
          author_name = excluded.author_name,
          author_id = excluded.author_id,
          duration_text = excluded.duration_text,
          extra_json = excluded.extra_json,
          is_favorite = excluded.is_favorite,
          is_liked = excluded.is_liked,
          favorited_at = excluded.favorited_at,
          liked_at = excluded.liked_at,
          updated_at = excluded.updated_at
        ''',
        [
          item.source.value,
          item.mediaId,
          item.title,
          item.coverUrl,
          item.authorName,
          item.authorId,
          item.durationText,
          item.extra.isEmpty ? null : jsonEncode(item.extra),
          item.isFavorite ? 1 : 0,
          item.isLiked ? 1 : 0,
          item.favoritedAt,
          item.likedAt,
          item.updatedAt,
        ],
      );
      itemsByKey[item.key] = item;
    } catch (e) {
      LogUtils.e('保存共享收藏点赞记录失败', tag: _tag, error: e);
    }
  }

  // -------------------- Hanime1 本地观看历史与断点续播 --------------------

  void reloadHanimeHistory() {
    try {
      final rows = _db.select(
        'SELECT * FROM hanime_watch_history ORDER BY watched_at DESC LIMIT 200',
      );
      hanimeHistory.assignAll(
        rows.map(HanimeWatchHistoryEntry.fromRow).toList(),
      );
    } catch (e) {
      LogUtils.e('加载 Hanime1 观看历史失败', tag: _tag, error: e);
    }
  }

  int getHanimeResumePositionMs(String videoCode) {
    try {
      final rows = _db.select(
        'SELECT position_ms, duration_ms FROM hanime_watch_history WHERE video_code = ?',
        [videoCode],
      );
      if (rows.isEmpty) return 0;
      final pos = (rows.first['position_ms'] as int?) ?? 0;
      final dur = (rows.first['duration_ms'] as int?) ?? 0;
      if (dur > 0 && pos >= dur - 5000) return 0;
      return pos;
    } catch (_) {
      return 0;
    }
  }

  void recordHanimeWatchProgress({
    required String videoCode,
    required String title,
    String? coverUrl,
    String? artist,
    String? durationText,
    required int positionMs,
    required int durationMs,
  }) {
    if (videoCode.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      _db.execute(
        '''
        INSERT INTO hanime_watch_history(
          video_code, title, cover_url, artist, duration_text,
          position_ms, duration_ms, watched_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(video_code) DO UPDATE SET
          title = excluded.title,
          cover_url = COALESCE(excluded.cover_url, hanime_watch_history.cover_url),
          artist = COALESCE(excluded.artist, hanime_watch_history.artist),
          duration_text = COALESCE(excluded.duration_text, hanime_watch_history.duration_text),
          position_ms = excluded.position_ms,
          duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE hanime_watch_history.duration_ms END,
          watched_at = excluded.watched_at
        ''',
        [
          videoCode,
          title,
          coverUrl,
          artist,
          durationText,
          positionMs,
          durationMs,
          now,
        ],
      );
      reloadHanimeHistory();
    } catch (e) {
      LogUtils.e('记录 Hanime1 观看历史失败', tag: _tag, error: e);
    }
  }

  void removeHanimeHistory(String videoCode) {
    try {
      _db.execute(
        'DELETE FROM hanime_watch_history WHERE video_code = ?',
        [videoCode],
      );
      hanimeHistory.removeWhere((e) => e.videoCode == videoCode);
    } catch (_) {}
  }

  void clearHanimeHistory() {
    try {
      _db.execute('DELETE FROM hanime_watch_history');
      hanimeHistory.clear();
    } catch (_) {}
  }
}
