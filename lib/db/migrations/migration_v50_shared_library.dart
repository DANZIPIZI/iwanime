import 'package:i_iwara/utils/logger_utils.dart';
import 'package:sqlite3/common.dart';

import 'migration.dart';

/// v50：跨区共享收藏与点赞表 (`shared_media_items`) + Hanime1 本地观看进度/历史 (`hanime_watch_history`)。
///
/// 与 Iwara 自带的 `favorite_folders`/`favorite_items` 以及 Hanime1 账号端收藏/点赞完全解耦，
/// 互不干扰，同时支持在统一的共享收藏点赞区域展示与管理两区视频。
class MigrationV50SharedLibrary extends Migration {
  @override
  int get version => 50;

  @override
  String get description => '跨区共享收藏点赞与 Hanime1 本地观看历史';

  @override
  void up(CommonDatabase db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS shared_media_items(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        source TEXT NOT NULL,
        media_id TEXT NOT NULL,
        title TEXT NOT NULL,
        cover_url TEXT,
        author_name TEXT,
        author_id TEXT,
        duration_text TEXT,
        extra_json TEXT,
        is_favorite INTEGER NOT NULL DEFAULT 0,
        is_liked INTEGER NOT NULL DEFAULT 0,
        favorited_at INTEGER,
        liked_at INTEGER,
        updated_at INTEGER NOT NULL,
        UNIQUE(source, media_id)
      );
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_shared_media_items_fav
      ON shared_media_items(is_favorite, favorited_at DESC);
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_shared_media_items_like
      ON shared_media_items(is_liked, liked_at DESC);
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_shared_media_items_source
      ON shared_media_items(source);
    ''');

    db.execute('''
      CREATE TABLE IF NOT EXISTS hanime_watch_history(
        video_code TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        cover_url TEXT,
        artist TEXT,
        duration_text TEXT,
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        watched_at INTEGER NOT NULL
      );
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_hanime_watch_history_watched_at
      ON hanime_watch_history(watched_at DESC);
    ''');

    LogUtils.i(
      '已应用迁移 v50: 创建 shared_media_items 与 hanime_watch_history 表',
      'MigrationV50',
    );
  }
}
