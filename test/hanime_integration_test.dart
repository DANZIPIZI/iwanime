import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_html_parser.dart';
import 'package:i_iwara/app/hanime/services/hanime_webview_bridge.dart';
import 'package:i_iwara/app/models/download/download_task_ext_data.model.dart';
import 'package:i_iwara/app/models/video_source.model.dart';
import 'package:i_iwara/app/services/media_stream_accelerator.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';
import 'package:i_iwara/app/services/version_service.dart';
import 'package:i_iwara/app/ui/pages/video_detail/controllers/my_video_state_controller.dart';
import 'package:i_iwara/app/ui/pages/video_detail/services/iwara_viewport_prefetch_service.dart';
import 'package:i_iwara/app/ui/pages/video_detail/services/video_detail_prefetcher.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:i_iwara/common/constants.dart';
import 'package:i_iwara/db/migration_manager.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('HanimeHtmlParser', () {
    test('extractVideoCode handles full and relative watch URLs', () {
      expect(
        HanimeHtmlParser.extractVideoCode('https://hanime1.me/watch?v=12345'),
        '12345',
      );
      expect(
        HanimeHtmlParser.extractVideoCode('/watch?v=98765&foo=bar'),
        '98765',
      );
      expect(
        HanimeHtmlParser.extractVideoCode('https://javchu.com/watch?a=1&v=555'),
        '555',
      );
      expect(HanimeHtmlParser.extractVideoCode('https://example.com/'), isNull);
    });

    test('parseVideoDetail extracts multi-quality sources, metadata, and native forms', () {
      const sampleHtml = '''
      <html>
        <body>
          <input name="_token" value="csrf_abc123" />
          <input name="like-user-id" value="42" />
          <input name="like-status" value="1" />
          <input name="unlike-status" value="" />
          <input name="likes-count" value="321" />
          <input name="unlikes-count" value="5" />
          <h3 id="shareBtn-title">测试番剧 Ep.1</h3>
          <video id="player" poster="https://cdn.example.com/poster.jpg">
            <source src="https://vdownload.hembed.com/480.mp4" size="480" type="video/mp4" />
            <source src="https://vdownload.hembed.com/1080.mp4" size="1080" type="video/mp4" />
            <source src="https://vdownload.hembed.com/720.mp4" size="720" type="video/mp4" />
          </video>
          <div class="video-details-wrapper">
            <div><div><div>觀看次數：12.3萬次 2026-11-01</div></div></div>
            <div>中文译名标题</div>
            <div class="video-caption-text">这是视频简介内容</div>
            <a id="video-artist-name">某制作社</a>
            <span>裏番</span>
          </div>
          <form id="video-subscribe-form">
            <input name="subscribe-user-id" value="42" />
            <input name="subscribe-artist-id" value="99" />
            <input name="subscribe-status" value="1" />
          </form>
          <div class="single-video-tag"><a href="/search?tags[]=中文字幕">#中文字幕 (18)</a></div>
          <div class="single-video-tag"><a href="/search?tags[]=1080p">1080p (5)</a></div>
          <div id="playlist-save-checkbox"><input id="save" checked /></div>
          <div class="playlist-checkbox-wrapper"><input id="pl001" checked /><span>我的里番片单</span></div>
          <span id="tab-comments-count">27</span>
        </body>
      </html>
      ''';

      final detail = HanimeHtmlParser.parseVideoDetail(
        sampleHtml,
        '12345',
        'https://hanime1.me/',
      );

      expect(detail.videoCode, '12345');
      expect(detail.title, '测试番剧 Ep.1');
      expect(detail.chineseTitle, '中文译名标题');
      expect(detail.introduction, '这是视频简介内容');
      expect(detail.views, '12.3萬次');
      expect(detail.uploadTime, '2026-11-01');
      expect(detail.csrfToken, 'csrf_abc123');
      expect(detail.currentUserId, '42');
      expect(detail.isLiked, isTrue);
      expect(detail.likesCount, 321);
      expect(detail.isWatchLater, isTrue);
      expect(detail.commentsCount, 27);
      expect(detail.tags, ['中文字幕', '1080p']);
      expect(detail.sources.map((s) => s.resolution).toList(), [
        '1080P',
        '720P',
        '480P',
      ]);
      expect(detail.artist?.name, '某制作社');
      expect(detail.artist?.isSubscribed, isTrue);
      expect(detail.myPlaylists.length, 1);
      expect(detail.myPlaylists.first.code, 'pl001');
      expect(detail.myPlaylists.first.isSelected, isTrue);
    });

    test('parseVideoDetail handles 2026-12 data-src, 4K sorting, wildcard data-*, JS/JSON/atob fallbacks & runtime merge', () {
      // 1. 2026-12 改版真实结构：data-src 优先于占位 src，支持 4K(2160)、相对协议与忽略 <track> 字幕、千分位评论数
      const newMarkupHtml = '''
      <html><body>
        <h3 id="shareBtn-title">新版 data-src 番剧</h3>
        <video id="player" data-poster="//img.example.com/p.jpg">
          <source data-src="//vdownload.hembed.com/vid-720p.mp4?secure=a&amp;e=1" type="video/mp4" size="720" />
          <source data-src="" src="/fallback-480.mp4" size="480" />
          <source data-src="https://vdownload.hembed.com/vid-2160p.mp4?secure=b" src="https://cdn.example/placeholder.mp4" size="2160" />
          <source data-src="https://vdownload.hembed.com/vid-1080p.mp4?secure=c" label="1080p" />
          <track src="/sub.vtt" />
        </video>
        <span id="tab-comments-count">1,234</span>
      </body></html>
      ''';
      final d1 = HanimeHtmlParser.parseVideoDetail(
        newMarkupHtml,
        '9001',
        'https://hanime1.me/',
      );
      expect(d1.coverUrl, 'https://img.example.com/p.jpg');
      expect(d1.commentsCount, 1234);
      expect(d1.sources.map((s) => s.resolution).toList(), [
        '4K',
        '1080P',
        '720P',
        '480P',
      ]);
      expect(d1.sources[0].url, 'https://vdownload.hembed.com/vid-2160p.mp4?secure=b');
      expect(d1.sources[2].url, 'https://vdownload.hembed.com/vid-720p.mp4?secure=a&e=1');
      expect(d1.sources[3].url, 'https://hanime1.me/fallback-480.mp4');

      // 2. 未来改名通配 data-* 属性自愈
      const renamedAttrHtml = '''
      <html><body>
        <video id="player">
          <source data-real-stream="https://vdownload.hembed.com/future-1080p.mp4" />
        </video>
      </body></html>
      ''';
      final d2 = HanimeHtmlParser.parseVideoDetail(
        renamedAttrHtml,
        '9002',
        'https://hanime1.me/',
      );
      expect(d2.sources.length, 1);
      expect(d2.sources.first.resolution, '1080P');
      expect(d2.sources.first.url, 'https://vdownload.hembed.com/future-1080p.mp4');

      // 3. 第二重脚本 JSON / 转义斜杠 + atob Base64 自愈
      final b64Url = base64.encode(
        utf8.encode('https://1497203185.rsc.cdn77.org/demo-720p.m3u8?k=1'),
      );
      final scriptOnlyHtml = '''
      <html><body>
        <div id="player-div-wrapper">
          <script>
            const cfg = {"hls": "https:\\/\\/vdownload.hembed.com\\/stream-1080p.m3u8?t=9"};
            const backup = atob('$b64Url');
          </script>
        </div>
      </body></html>
      ''';
      final d3 = HanimeHtmlParser.parseVideoDetail(
        scriptOnlyHtml,
        '9003',
        'https://hanime1.me/',
      );
      expect(d3.sources.map((s) => s.resolution).toList(), ['1080P', '720P']);
      expect(d3.sources.first.mimeType, 'application/x-mpegURL');

      // 4. 第三重运行时 Chromium 嗅探结果合并与过滤器校验
      final emptyDetail = HanimeHtmlParser.parseVideoDetail(
        '<html><body><h3 id="shareBtn-title">动态脚本加载</h3></body></html>',
        '9004',
        'https://hanime1.me/',
      );
      expect(emptyDetail.sources, isEmpty);
      final merged = HanimeHtmlParser.mergeRuntimeSources(
        emptyDetail,
        const [
          HanimeVideoSource(
            resolution: '',
            url: 'https://vdownload.hembed.com/live-720p.mp4',
          ),
          HanimeVideoSource(
            resolution: '2160',
            url: 'https://vdownload.hembed.com/live-4k.mp4',
          ),
        ],
        'https://hanime1.me/',
      );
      expect(merged.sources.map((s) => s.resolution).toList(), ['4K', '720P']);

      expect(
        HanimeWebViewBridge.looksLikeRuntimeMediaUrl(
          'https://vdownload.hembed.com/abc-1080p.mp4?secure=1',
        ),
        isTrue,
      );
      expect(
        HanimeWebViewBridge.looksLikeRuntimeMediaUrl(
          'https://cdn.example.com/poster.jpg',
        ),
        isFalse,
      );
      expect(
        HanimeWebViewBridge.looksLikeRuntimeMediaUrl('blob:https://hanime1.me/123'),
        isFalse,
      );
    });

    test('parseHomePage preserves 最新上市 and subsequent sections with row-title anchors', () {
      const homeHtml = '''
      <html><body>
        <input name="_token" value="tok_home" />
        <div id="home-rows-wrapper">
          <a class="horizontal-row-title" href="https://hanime1.me/search?sort=%E6%9C%80%E6%96%B0%E4%B8%8A%E5%B8%82">
            <h3>最新上市<div>查看更多<span>arrow_forward_ios</span></div></h3>
          </a>
          <div>
            <div class="horizontal-card">
              <a href="https://hanime1.me/watch?v=409575">
                <div class="thumb-container">
                  <img src="https://img.example.com/409575.jpg" />
                  <div class="duration">02:06</div>
                </div>
                <div class="title">最新上市番剧A</div>
              </a>
            </div>
          </div>
          <a class="horizontal-row-title" href="https://hanime1.me/search?genre=%E8%A3%8F%E7%95%AA">
            <h3>里番<div>查看更多</div></h3>
          </a>
          <div>
            <div class="horizontal-card">
              <a href="https://hanime1.me/watch?v=409576">
                <div class="thumb-container">
                  <img src="https://img.example.com/409576.jpg" />
                  <div class="duration">18:00</div>
                </div>
                <div class="title">里番作品B</div>
              </a>
            </div>
          </div>
        </div>
      </body></html>
      ''';
      final home = HanimeHtmlParser.parseHomePage(
        homeHtml,
        'https://hanime1.me/',
      );
      expect(home.csrfToken, 'tok_home');
      expect(home.sections.length, 2);
      expect(home.sections[0].title, '最新上市');
      expect(home.sections[0].filterSort, '最新上市');
      expect(home.sections[0].videos.first.videoCode, '409575');
      expect(home.sections[1].title, '里番');
      expect(home.sections[1].filterGenre, '裏番');
      expect(home.sections[1].videos.first.videoCode, '409576');
    });

    test('parseSearchResult extracts cards and max page', () {
      const html = '''
      <html><body>
        <div class="content-padding-new">
          <div class="horizontal-card-wrapper">
            <a href="/watch?v=777"></a>
            <img src="https://img.example.com/777.jpg" />
            <div class="title">搜索结果视频</div>
            <div class="thumb-container">
              <div class="duration">18:20</div>
              <div class="stat-item">95%</div>
              <div class="stat-item">8.8萬</div>
            </div>
            <div class="subtitle">作者A • 2天前</div>
          </div>
        </div>
        <input id="skip-page-input" oninput="validateNumberInput(this, 1, 42)" />
      </body></html>
      ''';
      final res = HanimeHtmlParser.parseSearchResult(
        html,
        'https://hanime1.me/',
      );
      expect(res.maxPage, 42);
      expect(res.videos.length, 1);
      expect(res.videos.first.videoCode, '777');
      expect(res.videos.first.title, '搜索结果视频');
      expect(res.videos.first.duration, '18:20');
      expect(res.videos.first.views, '8.8萬');
      expect(res.videos.first.artist, '作者A');
    });
  });

  group('Unified Download & DB Migration v50', () {
    test('HanimeVideoDownloadExtData round-trips cleanly', () {
      final original = DownloadTaskExtData(
        type: DownloadTaskExtDataType.hanimeVideo,
        data: HanimeVideoDownloadExtData(
          id: '12345',
          title: '测试下载',
          thumbnail: 'https://img.example.com/1.jpg',
          authorName: '作者',
          quality: '1080P',
          sourceUrl: 'https://vdownload.hembed.com/1080.mp4',
        ).toJson(),
      );
      final parsed = DownloadTaskExtData.fromJson(original.toJson());
      expect(parsed.type, DownloadTaskExtDataType.hanimeVideo);
      final ext = HanimeVideoDownloadExtData.fromJson(parsed.data);
      expect(ext.id, '12345');
      expect(ext.quality, '1080P');
    });

    test('MigrationManager validates migrations through v50', () {
      final migrations = MigrationManager.defaultMigrations();
      expect(MigrationManager.validateVersions(migrations), isNull);
      expect(migrations.last.version, 50);
    });

    test('SharedLibraryService.migrateLegacyLikesToFavorites merges old shared likes cleanly and idempotently', () {
      final db = sqlite3.openInMemory();
      try {
        db.execute('''
          CREATE TABLE shared_media_items (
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
            PRIMARY KEY (source, media_id)
          )
        ''');

        // 1. 仅点赞未收藏 -> 应并入收藏，favorited_at 继承 liked_at
        db.execute('''
          INSERT INTO shared_media_items
          (source, media_id, title, is_favorite, is_liked, favorited_at, liked_at, updated_at)
          VALUES ('iwara', 'v1', 'Only Liked', 0, 1, NULL, 1000, 1000)
        ''');
        // 2. 既收藏又点赞 -> 保持原 favorited_at，清除 is_liked
        db.execute('''
          INSERT INTO shared_media_items
          (source, media_id, title, is_favorite, is_liked, favorited_at, liked_at, updated_at)
          VALUES ('hanime', 'h1', 'Both Fav And Liked', 1, 1, 2000, 3000, 3000)
        ''');
        // 3. 仅收藏 -> 不受影响
        db.execute('''
          INSERT INTO shared_media_items
          (source, media_id, title, is_favorite, is_liked, favorited_at, liked_at, updated_at)
          VALUES ('jmcomic', 'j1', 'Only Fav', 1, 0, 4000, NULL, 4000)
        ''');

        final migrated = SharedLibraryService.migrateLegacyLikesToFavorites(db);
        expect(migrated, 2);

        final rows = db.select(
          'SELECT source, media_id, is_favorite, is_liked, favorited_at FROM shared_media_items ORDER BY media_id',
        );
        expect(rows.length, 3);
        final byId = {for (final r in rows) r['media_id']: r};
        expect(byId['v1']!['is_favorite'], 1);
        expect(byId['v1']!['is_liked'], 0);
        expect(byId['v1']!['favorited_at'], 1000);

        expect(byId['h1']!['is_favorite'], 1);
        expect(byId['h1']!['is_liked'], 0);
        expect(byId['h1']!['favorited_at'], 2000);

        expect(byId['j1']!['is_favorite'], 1);
        expect(byId['j1']!['is_liked'], 0);
        expect(byId['j1']!['favorited_at'], 4000);

        // 幂等验证：再次运行返回 0
        expect(SharedLibraryService.migrateLegacyLikesToFavorites(db), 0);
      } finally {
        db.close();
      }
    });

    test('VersionService parses GitHub Releases, selects platform asset, and honors 不再提醒', () {
      final rel = GithubReleaseInfo.fromApiJson({
        'tag_name': 'v0.9.1',
        'name': 'iwanime v0.9.1',
        'body': '## 更新说明\n- 修复问题',
        'html_url': 'https://github.com/DANZIPIZI/iwanime/releases/tag/v0.9.1',
        'published_at': '2027-01-05T08:00:00Z',
        'assets': [
          {
            'name': 'iwanime_v0.9.1_android_arm64.apk',
            'browser_download_url': 'https://example.com/android.apk',
          },
          {
            'name': 'iwanime_v0.9.1_windows_x64.zip',
            'browser_download_url': 'https://example.com/win.zip',
          },
          {
            'name': 'iwanime_v0.9.1_linux_x64.tar.gz',
            'browser_download_url': 'https://example.com/linux.tar.gz',
          },
          {
            'name': 'iwanime_v0.9.1_ios_unsigned.ipa',
            'browser_download_url': 'https://example.com/ios.ipa',
          },
        ],
      });

      expect(rel.normalizedVersion, '0.9.1');
      expect(rel.bestDownloadUrl(platformOverride: 'android'), 'https://example.com/android.apk');
      expect(rel.bestDownloadUrl(platformOverride: 'windows'), 'https://example.com/win.zip');
      expect(rel.bestDownloadUrl(platformOverride: 'linux'), 'https://example.com/linux.tar.gz');
      expect(rel.bestDownloadUrl(platformOverride: 'ios'), 'https://example.com/ios.ipa');
      expect(rel.bestDownloadUrl(platformOverride: 'unknown'), rel.htmlUrl);

      // 相同版本不弹
      expect(
        VersionService.shouldPromptUpdate(
          currentFullVersion: '0.9.0+30',
          latestVersion: 'v0.9.0',
          ignoredVersion: '',
          isManual: false,
        ),
        isFalse,
      );
      // 更新版本自动弹
      expect(
        VersionService.shouldPromptUpdate(
          currentFullVersion: '0.9.0+30',
          latestVersion: 'v0.9.1',
          ignoredVersion: '',
          isManual: false,
        ),
        isTrue,
      );
      // 点了「不再提醒」后自动检查不再弹该版本，但手动检查仍弹
      expect(
        VersionService.shouldPromptUpdate(
          currentFullVersion: '0.9.0+30',
          latestVersion: 'v0.9.1',
          ignoredVersion: '0.9.1',
          isManual: false,
        ),
        isFalse,
      );
      expect(
        VersionService.shouldPromptUpdate(
          currentFullVersion: '0.9.0+30',
          latestVersion: 'v0.9.1',
          ignoredVersion: '0.9.1',
          isManual: true,
        ),
        isTrue,
      );
      // 发布更新的版本 v0.9.2 时，之前的 0.9.1 不再提醒不影响新版本提醒
      expect(
        VersionService.shouldPromptUpdate(
          currentFullVersion: '0.9.0+30',
          latestVersion: 'v0.9.2',
          ignoredVersion: '0.9.1',
          isManual: false,
        ),
        isTrue,
      );

      // GitHub 镜像更新（无需 VPN）链接拼接与去重防重复前缀
      expect(
        rel.mirrorDownloadUrl(
          'https://hk.gh-proxy.org',
          platformOverride: 'android',
        ),
        'https://hk.gh-proxy.org/https://example.com/android.apk',
      );
      expect(
        GithubReleaseInfo.buildMirroredUrl(
          'https://hk.gh-proxy.org/',
          'https://hk.gh-proxy.org/https://example.com/android.apk',
        ),
        'https://hk.gh-proxy.org/https://example.com/android.apk',
      );

      // 当经由 302 兜底仅拿到 tag（assets 为空）时，能按命名规范推导各平台安装包直链并拼接镜像
      const fallbackRel = GithubReleaseInfo(
        tagName: 'v0.9.1',
        normalizedVersion: '0.9.1',
        title: 'iwanime v0.9.1',
        body: '',
        htmlUrl: 'https://github.com/DANZIPIZI/iwanime/releases/tag/v0.9.1',
      );
      expect(
        fallbackRel.platformAssetUrl(platformOverride: 'android'),
        'https://github.com/DANZIPIZI/iwanime/releases/download/v0.9.1/iwanime_v0.9.1_android_arm64.apk',
      );
      expect(
        fallbackRel.platformAssetUrl(platformOverride: 'windows'),
        'https://github.com/DANZIPIZI/iwanime/releases/download/v0.9.1/iwanime_v0.9.1_windows_x64.zip',
      );
      expect(
        fallbackRel.platformAssetUrl(platformOverride: 'linux'),
        'https://github.com/DANZIPIZI/iwanime/releases/download/v0.9.1/iwanime_v0.9.1_linux_x64.tar.gz',
      );
      expect(
        fallbackRel.platformAssetUrl(platformOverride: 'ios'),
        'https://github.com/DANZIPIZI/iwanime/releases/download/v0.9.1/iwanime_v0.9.1_ios_unsigned.ipa',
      );
      expect(
        fallbackRel.mirrorDownloadUrl(
          'https://cdn.gh-proxy.org/',
          platformOverride: 'windows',
        ),
        'https://cdn.gh-proxy.org/https://github.com/DANZIPIZI/iwanime/releases/download/v0.9.1/iwanime_v0.9.1_windows_x64.zip',
      );

      // 内置免 VPN 镜像节点列表均有效
      expect(CommonConstants.githubApiMirrors, isNotEmpty);
      expect(CommonConstants.githubDownloadMirrors, isNotEmpty);
      for (final m in [
        ...CommonConstants.githubApiMirrors,
        ...CommonConstants.githubDownloadMirrors,
      ]) {
        expect(m.startsWith('https://'), isTrue);
        expect(m.endsWith('/'), isTrue);
      }
    });

    test('HanimeWebViewBridge detects Cloudflare challenge pages accurately', () {
      expect(
        HanimeWebViewBridge.isCloudflareChallengeResponse(
          statusCode: 403,
          body: '<html><title>Just a moment...</title></html>',
          cfMitigated: 'challenge',
        ),
        isTrue,
      );
      expect(
        HanimeWebViewBridge.looksLikeChallengeHtml(
          '<html><head><title>Just a moment...</title></head><body><form id="challenge-form"></form></body></html>',
        ),
        isTrue,
      );
      expect(
        HanimeWebViewBridge.looksLikeChallengeHtml(
          '<html><head><title>Hanime1.me</title></head><body><div id="home-rows-wrapper"></div></body></html>',
        ),
        isFalse,
      );
    });

    test('MediaStreamAccelerator filters URLs, reuses prewarm, and streams ranges continuously', () async {
      expect(
        MediaStreamAccelerator.canAccelerate('https://mikoto.iwara.tv/view?id=abc'),
        isTrue,
      );
      expect(
        MediaStreamAccelerator.canAccelerate('//hook.iwara.tv/view?id=abc'),
        isTrue,
      );
      expect(
        MediaStreamAccelerator.canAccelerate('https://cdn.example.com/playlist.m3u8'),
        isFalse,
      );
      expect(
        MediaStreamAccelerator.canAccelerate('file:///storage/emulated/0/a.mp4'),
        isFalse,
      );
      expect(
        MediaStreamAccelerator.canAccelerate('http://127.0.0.1:8080/a.mp4'),
        isFalse,
      );

      // 构造 1.3 MB 合成媒体载荷验证连续零等待流式转发、预热复用、随机 Seek 与异常回退
      final payload = Uint8List.fromList(
        List<int>.generate(1300000, (i) => (i * 31 + 7) & 0xFF),
      );
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        if (req.uri.path == '/forbidden') {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts[1].isEmpty
              ? payload.length - 1
              : int.parse(parts[1]).clamp(start, payload.length - 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${payload.length}',
          );
          req.response.headers.set(
            HttpHeaders.contentLengthHeader,
            end - start + 1,
          );
          req.response.add(payload.sublist(start, end + 1));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(HttpHeaders.contentLengthHeader, payload.length);
        req.response.add(payload);
        await req.response.close();
      });

      final client = HttpClient();
      try {
        final rangeUrl = 'http://127.0.0.1:${upstream.port}/video.mp4';
        // 1. 提前 prewarmUrl（Iwara turboMode）后，wrapUrl 应直接复用同一个回环代理地址
        MediaStreamAccelerator.instance.prewarmUrl(
          url: rangeUrl,
          allowLoopbackForTest: true,
          turboMode: true,
        );
        final proxyUrl = await MediaStreamAccelerator.instance.wrapUrl(
          url: rangeUrl,
          allowLoopbackForTest: true,
          turboMode: true,
        );
        expect(MediaStreamAccelerator.instance.isProxyUrl(proxyUrl), isTrue);

        // 2. 完整连续流式读取，验证逐字节一致
        final req1 = await client.getUrl(Uri.parse(proxyUrl));
        final resp1 = await req1.close();
        expect(resp1.statusCode, HttpStatus.ok);
        final body1 = (await resp1.fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (b, d) => b..add(d),
        )).takeBytes();
        expect(body1.length, payload.length);
        expect(body1, orderedEquals(payload));

        // 3. 随机 Range Seek（模拟拖动进度或读取尾部 moov）
        final req2 = await client.getUrl(Uri.parse(proxyUrl));
        req2.headers.set(HttpHeaders.rangeHeader, 'bytes=1000000-1299999');
        final resp2 = await req2.close();
        expect(resp2.statusCode, HttpStatus.partialContent);
        expect(
          resp2.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 1000000-1299999/${payload.length}',
        );
        final body2 = (await resp2.fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (b, d) => b..add(d),
        )).takeBytes();
        expect(body2, orderedEquals(payload.sublist(1000000, 1300000)));

        MediaStreamAccelerator.instance.releaseProxyUrl(proxyUrl);

        // 4. 上游返回非 2xx（如 403）时，应在写出响应头前返回 302 透明回退直连
        final forbiddenUrl = 'http://127.0.0.1:${upstream.port}/forbidden';
        final forbiddenProxy = await MediaStreamAccelerator.instance.wrapUrl(
          url: forbiddenUrl,
          allowLoopbackForTest: true,
        );
        final req3 = await client.getUrl(Uri.parse(forbiddenProxy));
        req3.followRedirects = false;
        final resp3 = await req3.close();
        expect(resp3.statusCode, HttpStatus.found);
        expect(resp3.headers.value(HttpHeaders.locationHeader), forbiddenUrl);
        await resp3.drain<void>();
        MediaStreamAccelerator.instance.releaseProxyUrl(forbiddenProxy);
      } finally {
        client.close(force: true);
        await MediaStreamAccelerator.instance.dispose();
        await upstream.close(force: true);
      }
    });

    test('IwaraViewportPrefetchService ranks recently visible cards first and picks preferred resolution', () {
      final svc = IwaraViewportPrefetchService.instance;
      svc.resetForTest();
      try {
        svc.onCardVisibilityChanged(token: 1, videoId: 'vid_a', visibleFraction: 0.30); // below 0.50 threshold
        svc.onCardVisibilityChanged(token: 2, videoId: 'vid_b', visibleFraction: 0.70);
        svc.onCardVisibilityChanged(token: 3, videoId: 'vid_c', visibleFraction: 1.00);
        svc.onCardVisibilityChanged(token: 4, videoId: 'vid_d', visibleFraction: 1.00);
        svc.onCardVisibilityChanged(token: 5, videoId: 'vid_c', visibleFraction: 0.90); // duplicate across tabs

        // 同可见度时最近活跃的卡片优先（vid_d 晚于 vid_c），避免 keepAlive 旧 Tab 隐藏卡片挤占名额
        expect(svc.topVisibleVideoIds(limit: 4), ['vid_d', 'vid_c', 'vid_b']);

        svc.onCardVisibilityChanged(token: 6, videoId: 'vid_e', visibleFraction: 1.00);
        expect(svc.topVisibleVideoIds(limit: 4), ['vid_e', 'vid_d', 'vid_c', 'vid_b']);

        svc.enterVideoDetail('vid_e');
        expect(svc.activeVideoDetailCount, 1);
        svc.leaveVideoDetail();
        expect(svc.activeVideoDetailCount, 0);

        // 切换到 Hanime1 分区时必须立即暂停 Iwara 视口预取，切回 Iwara 时恢复
        svc.onZoneChanged(isHanime: true);
        expect(svc.isPausedForOtherZone, isTrue);
        svc.onZoneChanged(isHanime: false);
        expect(svc.isPausedForOtherZone, isFalse);

        // 验证默认视口元数据覆盖上限已扩展至 10 张（覆盖手机/平板全屏卡片）
        expect(IwaraViewportPrefetchService.maxMetadataCards, 10);
        expect(IwaraViewportPrefetchService.maxHeadPrefetchCards, 6);

        svc.onCardDisposed(6);
        svc.onCardDisposed(3);
        expect(svc.topVisibleVideoIds(limit: 4), ['vid_d', 'vid_c', 'vid_b']);

        // 验证清晰度筛选与协议补全（默认优先 540，跳过 preview）
        final sources = <VideoSource>[
          VideoSource(
            id: '1',
            name: 'preview',
            src: VideoSrc(view: '//hook.iwara.tv/preview.mp4'),
          ),
          VideoSource(
            id: '2',
            name: 'Source',
            src: VideoSrc(view: '//acheron.iwara.tv/source.mp4'),
          ),
          VideoSource(
            id: '3',
            name: '540',
            src: VideoSrc(view: '//hook.iwara.tv/540.mp4'),
          ),
        ];
        expect(
          VideoDetailPrefetcher.pickTargetMediaUrl(sources),
          'https://hook.iwara.tv/540.mp4',
        );
      } finally {
        svc.resetForTest();
      }
    });

    test('computeInternalMpvVolume keeps 1% whisper-quiet, 20% gentle, and 100% full', () {
      final v0 = MyVideoStateController.computeInternalMpvVolume(0.0);
      final v1 = MyVideoStateController.computeInternalMpvVolume(0.01);
      final v5 = MyVideoStateController.computeInternalMpvVolume(0.05);
      final v20 = MyVideoStateController.computeInternalMpvVolume(0.20);
      final v50 = MyVideoStateController.computeInternalMpvVolume(0.50);
      final v100 = MyVideoStateController.computeInternalMpvVolume(1.0);

      expect(v0, 0.0);
      expect(v1, greaterThan(12.0));
      expect(v1, lessThan(19.0));
      expect(v5, greaterThan(v1));
      expect(v20, greaterThan(40.0));
      expect(v20, lessThan(54.0));
      expect(v50, greaterThan(v20));
      expect(v100, closeTo(100.0, 0.001));
    });

    test('TabletLayoutUtils adapts breakpoints, split-screen ratio, and grid density', () {
      // 自动模式：>= 600dp 触发平板
      expect(TabletLayoutUtils.isTabletLayout(412, modeOverride: 'auto'), isFalse);
      expect(TabletLayoutUtils.isTabletLayout(600, modeOverride: 'auto'), isTrue);
      expect(TabletLayoutUtils.isTabletLayout(412, modeOverride: 'force_on'), isTrue);
      expect(TabletLayoutUtils.isTabletLayout(1024, modeOverride: 'force_off'), isFalse);

      // 类 PiliPlus 详情页横屏双栏与竖屏限高判断
      expect(
        TabletLayoutUtils.shouldUseSplitDetailLayout(
          const Size(1024, 768),
          modeOverride: 'auto',
        ),
        isTrue,
      );
      expect(
        TabletLayoutUtils.shouldUseSplitDetailLayout(
          const Size(768, 1024),
          modeOverride: 'auto',
        ),
        isFalse,
      );
      expect(
        TabletLayoutUtils.shouldUseSplitDetailLayout(
          const Size(1024, 768),
          modeOverride: 'force_off',
        ),
        isFalse,
      );
      expect(
        TabletLayoutUtils.isPortraitTablet(
          const Size(768, 1024),
          modeOverride: 'auto',
        ),
        isTrue,
      );
      expect(
        TabletLayoutUtils.isPortraitTablet(
          const Size(1024, 768),
          modeOverride: 'auto',
        ),
        isFalse,
      );

      // 右侧栏宽度约 38%，夹在 340..460dp
      expect(TabletLayoutUtils.detailSidePanelWidth(760), 340.0);
      expect(TabletLayoutUtils.detailSidePanelWidth(1080), closeTo(410.4, 0.1));
      expect(TabletLayoutUtils.detailSidePanelWidth(1600), 460.0);

      // 手机 2/3 列，平板按密度 3–6 列
      expect(
        TabletLayoutUtils.gridColumnCount(390, modeOverride: 'auto'),
        2,
      );
      expect(
        TabletLayoutUtils.gridColumnCount(
          390,
          isPortraitCard: true,
          modeOverride: 'auto',
        ),
        3,
      );
      final spacious = TabletLayoutUtils.gridColumnCount(
        1080,
        modeOverride: 'auto',
        densityOverride: 'spacious',
      );
      final standard = TabletLayoutUtils.gridColumnCount(
        1080,
        modeOverride: 'auto',
        densityOverride: 'standard',
      );
      final compact = TabletLayoutUtils.gridColumnCount(
        1080,
        modeOverride: 'auto',
        densityOverride: 'compact',
      );
      expect(spacious, greaterThanOrEqualTo(3));
      expect(standard, greaterThanOrEqualTo(spacious));
      expect(compact, greaterThanOrEqualTo(standard));
      expect(compact, lessThanOrEqualTo(6));
    });
  });
}
