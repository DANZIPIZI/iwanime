import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:i_iwara/app/models/iwara_site.dart';
import 'package:i_iwara/app/multisite/adapters/aes_ecb_pkcs7.dart';
import 'package:i_iwara/app/multisite/adapters/hp_gallery_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/hp_video_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/jmcomic_api_adapter.dart';
import 'package:i_iwara/app/multisite/adapters/manga_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/photo_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/adapters/video_adapters.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_models.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_service.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multi_site_service.dart';
import 'package:i_iwara/app/multisite/services/multisite_hls_proxy.dart';
import 'package:i_iwara/app/multisite/services/multisite_video_prefetcher.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';
import 'package:i_iwara/app/multisite/ui/jmcomic_x_reader_view.dart';
import 'package:i_iwara/app/services/app_zone_service.dart';
import 'package:i_iwara/app/services/shared_library_service.dart';

void main() {
  group('SiteCatalog & SharedMediaSource 32-site coverage', () {
    test('contains all 32 active sites grouped into 16 video, 9 manga, 7 photo', () {
      expect(SiteCatalog.all.length, 32);
      expect(SiteCatalog.ofCategory(SiteCategory.video).length, 16);
      expect(SiteCatalog.ofCategory(SiteCategory.manga).length, 9);
      expect(SiteCatalog.ofCategory(SiteCategory.photo).length, 7);

      // 确认 Iwara.ai 默认紧跟在 Hanime1 之后，且与原生 Iwara 走同一原生壳层
      final videoIds = SiteCatalog.ofCategory(SiteCategory.video)
          .map((e) => e.id)
          .toList();
      final hanimeIdx = videoIds.indexOf(AppSiteId.hanime1);
      expect(hanimeIdx, greaterThanOrEqualTo(0));
      expect(videoIds[hanimeIdx + 1], AppSiteId.iwaraAi);
      expect(AppSiteId.iwaraAi.isNativeIwara, isTrue);
      expect(AppSiteId.iwaraAi.isMultiSite, isFalse);
      expect(AppSiteId.tryFromKey('iwara_ai'), AppSiteId.iwaraAi);
      expect(AppSiteId.tryFromKey('iwara.ai'), AppSiteId.iwaraAi);

      // 确认已删除的 11 个站点不再注册，原生 Iwara 与 Hanime1 完好保留
      for (final removed in const [
        'kbjfree',
        'hanimetv',
        'xvideos',
        'eporner',
        'porn91',
        'redgifs',
        'fyptt',
        'tikporn',
        'danbooru',
        'pixibb',
        'xiuren',
      ]) {
        expect(AppSiteId.tryFromKey(removed), isNull);
        expect(SharedMediaSource.tryFromValue(removed), isNull);
      }
      expect(AppSiteId.tryFromKey('hanime'), AppSiteId.hanime1);
      expect(AppSiteId.tryFromKey('iwara'), AppSiteId.iwara);

      // 单图站点仅包含 yande.re 与 Gelbooru
      final singleImageSites = AppSiteId.values
          .where((id) => id.isSingleImageSite)
          .toSet();
      expect(singleImageSites, {AppSiteId.yandere, AppSiteId.gelbooru});

      for (final id in AppSiteId.values) {
        final def = SiteCatalog.byId(id);
        expect(def.id, id);
        expect(def.name.isNotEmpty, isTrue);
        if (id.isMultiSite) {
          expect(def.discoverTabs.isNotEmpty, isTrue);
          expect(def.rankingTabs.isNotEmpty, isTrue);
        }
      }
    });

    test('SharedMediaSource preserves iwara/hanime/iwara_ai keys and maps all 32 sites', () {
      expect(SharedMediaSource.iwara.value, 'iwara');
      expect(SharedMediaSource.hanime.value, 'hanime');
      expect(SharedMediaSource.iwaraAi.value, 'iwara_ai');
      expect(SharedMediaSource.fromValue('iwara'), SharedMediaSource.iwara);
      expect(SharedMediaSource.fromValue('hanime'), SharedMediaSource.hanime);
      expect(SharedMediaSource.fromValue('iwara_ai'), SharedMediaSource.iwaraAi);
      expect(SharedMediaSource.fromValue('iwara.ai'), SharedMediaSource.iwaraAi);

      for (final id in AppSiteId.values) {
        final src = SharedMediaSource.fromSiteId(id);
        expect(src.siteId, id);
        expect(SharedMediaSource.fromValue(src.value), src);
      }
    });
  });

  group('Video protocol parsers & decryptors', () {
    test('MissAV Dean Edwards unpacker extracts m3u8 playlist URL', () {
      const sample = r"""
        <script>
        eval(function(p,a,c,k,e,d){return p}('0 1="2://3.4/5-6-7-8-9/a.b";',12,12,'var|source|https|surrit|com|12345678|1234|1234|1234|1234567890ab|playlist|m3u8'.split('|'),0,{}))
        </script>
      """;
      final urls = MissavAdapter.extractM3u8Urls(sample);
      expect(urls, isNotEmpty);
      expect(
        urls.first,
        'https://surrit.com/12345678-1234-1234-1234-1234567890ab/playlist.m3u8',
      );
    });

    test('rou.video ev base64 + byte-offset k decryptor extracts videoUrl', () {
      const plain = '{"videoUrl":"https://cdn.rou.video/hls/abc/index.m3u8"}';
      const k = 7;
      final shifted = Uint8List.fromList(
        utf8.encode(plain).map((b) => (b + k) & 0xFF).toList(),
      );
      final encoded = base64.encode(shifted);
      final html = '<script>ev:\$R[1]={d:"$encoded",k:$k}</script>';

      final extracted = RouVideoAdapter.extractVideoUrlFromHtml(html);
      expect(extracted, 'https://cdn.rou.video/hls/abc/index.m3u8');
    });

    test('Rule34Video detail parser extracts flashvars qualities sorted desc', () {
      const html = '''
        <html><body>
        <h1 class="title_video">Demo Clip</h1>
        <script>
          var flashvars = {
            video_url: 'https://r34.example/480.mp4',
            video_url_text: '480p',
            video_alt_url: 'https://r34.example/1080.mp4',
            video_alt_url_text: '1080p'
          };
        </script>
        </body></html>
      ''';
      const fallback = SiteMediaItem(
        siteId: AppSiteId.rule34video,
        mediaId: '12345',
        url: 'https://rule34video.com/video/12345/',
        title: 'Fallback',
        coverUrl: '',
      );
      final detail = Rule34VideoAdapter.parseDetailHtml(
        html,
        baseUrl: 'https://rule34video.com',
        fallbackItem: fallback,
      );
      expect(detail.item.title, 'Demo Clip');
      expect(detail.streams.length, 2);
      expect(detail.streams.first.label, '1080p');
      expect(detail.streams.first.url, 'https://r34.example/1080.mp4');
    });
  });

  group('Manga & Photo protocol parsers & algorithms', () {
    test('Hitomi gg.js parser and hash routing match exact formula', () {
      const ggJs = '''
        var gg = {
          m: function(g) {
            var o = 0;
            switch (g) {
              case 10: case 2748: o = 1; break;
            }
            return o;
          },
          b: '1740000000/'
        };
      ''';
      final gg = HitomiGgConfig.parse(ggJs);
      expect(gg.prefix, '1740000000/');
      expect(gg.defaultO, 0);
      expect(gg.overrides[2748], 1);

      // 64-char hash ending in ...bc + a -> bucket hex = "abc" = 2748 -> override o=1
      final hashOverride = '${'0' * 61}bca';
      expect(gg.bucketForHash(hashOverride), 0xabc);
      expect(gg.routeO(hashOverride), 1);
      expect(
        gg.imageUrl(hashOverride),
        'https://w2.gold-usergeneratedcontent.net/1740000000/2748/$hashOverride.webp',
      );
      expect(
        gg.thumbUrl(hashOverride),
        'https://btn.gold-usergeneratedcontent.net/webpbigtn/a/bc/$hashOverride.webp',
      );
    });

    test('Hitomi nozomi big-endian int32 decoding', () {
      final bytes = Uint8List.fromList([0, 0, 0, 42, 0, 1, 0, 0]);
      expect(HitomiAdapter.parseNozomiIds(bytes), [42, 65536]);
    });

    test('JMComic stripCount and stripBounds match exact unscrambling math', () {
      expect(
        JmcomicAdapter.computeStripCount(
          aid: 100000,
          pageId: '00001',
          scrambleId: 220980,
          imageUrl: 'https://cdn.example/00001.webp',
          hasScrambleClass: true,
        ),
        0,
      );
      expect(
        JmcomicAdapter.computeStripCount(
          aid: 250000,
          pageId: '00001',
          scrambleId: 220980,
          imageUrl: 'https://cdn.example/00001.webp',
          hasScrambleClass: true,
        ),
        10,
      );
      final strips = JmcomicAdapter.computeStripCount(
        aid: 500000,
        pageId: '00001',
        scrambleId: 220980,
        imageUrl: 'https://cdn.example/00001.webp',
        hasScrambleClass: true,
      );
      expect(strips >= 2 && strips <= 16 && strips.isEven, isTrue);

      final bounds = JmcomicAdapter.computeStripBounds(1003, 10);
      expect(bounds.length, 10);
      expect(bounds.first.height, 103); // base 100 + rem 3
      expect(bounds.first.dstTop, 0);
      expect(bounds.first.srcTop, 900);
      expect(bounds.last.srcTop, 0);
      expect(bounds.last.dstTop + bounds.last.height, 1003);
    });

    test('GalleryEpic UUID image extractor and composite popularity ranking', () {
      const html = r'{\"images\":[\"11111111-2222-3333-4444-555555555555\",\"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\"]}';
      final imgs = GalleryEpicAdapter.extractImageUrls(html);
      expect(imgs, [
        'https://static.galleryepic.xyz/image/11111111-2222-3333-4444-555555555555',
        'https://static.galleryepic.xyz/image/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
      ]);

      final ranked = SiteParseUtils.rankItemsByPopularity(const [
        SiteMediaItem(
          siteId: AppSiteId.rouvideo,
          mediaId: 'a',
          url: '',
          title: 'Low',
          coverUrl: '',
          viewsText: '1.2K 次觀看',
        ),
        SiteMediaItem(
          siteId: AppSiteId.rouvideo,
          mediaId: 'b',
          url: '',
          title: 'High',
          coverUrl: '',
          viewsText: '3.5萬 次觀看',
        ),
      ]);
      expect(ranked.first.mediaId, 'b');
    });

    test('AES-256-ECB PKCS7 & JMComicX mobile API envelope/domain decoding', () {
      // NIST FIPS-197 C.3 AES-256 single-block known answer check via encryptBytes
      final key32 = Uint8List.fromList(List.generate(32, (i) => i));
      final pt16 = Uint8List.fromList([
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
        0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
      ]);
      final ct = AesEcbPkcs7.encryptBytes(pt16, key32);
      // First 16 bytes must equal FIPS-197 C.3 ciphertext 8ea2b7ca516745bfeafc49904b496089
      expect(
        ct.sublist(0, 16),
        [
          0x8e, 0xa2, 0xb7, 0xca, 0x51, 0x67, 0x45, 0xbf,
          0xea, 0xfc, 0x49, 0x90, 0x4b, 0x49, 0x60, 0x89,
        ],
      );
      expect(AesEcbPkcs7.decryptBytes(ct, key32), pt16);

      // JMComicX domain server decryption
      final domainKey = JmcomicApiAdapter.md5Hex(
        JmcomicApiAdapter.domainServerSecret,
      );
      final encDomains = AesEcbPkcs7.encryptStringToBase64(
        '{"Server":["www.cdnhjk.net","https://www.cdngwc.cc/"]}',
        domainKey,
      );
      final hosts = JmcomicApiAdapter.decodeDomainServerPayload(
        '中文噪点$encDomains',
      );
      expect(hosts, ['https://www.cdnhjk.net', 'https://www.cdngwc.cc']);

      // JMComicX API response envelope decryption
      const ts = 1750000000;
      final dataKey = JmcomicApiAdapter.md5Hex(
        '$ts${JmcomicApiAdapter.dataSecret}',
      );
      final encData = AesEcbPkcs7.encryptStringToBase64(
        '{"id":"422866","name":"Test Album"}',
        dataKey,
      );
      final decoded = JmcomicApiAdapter.decodeApiEnvelope(
        '{"code":200,"data":"$encData"}',
        ts,
      );
      expect(decoded, isA<Map>());
      expect((decoded as Map)['id'], '422866');
    });

    test('rou.video feed parser extracts distinct per-card titles without shared heading leak', () {
      const html = '''
        <section>
          <h2>最新精選</h2>
          <div class="grid">
            <div class="card">
              <a href="/v/aaaaaaaaaaaaaaaaaaaa"><img src="https://img.rou.video/1.jpg" alt="Alt One"><span>12:34</span></a>
              <a href="/v/aaaaaaaaaaaaaaaaaaaa"><h3>Unique Video Alpha</h3></a>
              <span>1.2萬 次觀看</span>
            </div>
            <div class="card">
              <a href="/v/bbbbbbbbbbbbbbbbbbbb"><img src="https://img.rou.video/2.jpg" alt="Alt Two"><span>08:10</span></a>
              <a href="/v/bbbbbbbbbbbbbbbbbbbb"><h3>Unique Video Beta</h3></a>
              <span>5.4萬 次觀看</span>
            </div>
          </div>
          <div class="flat-grid">
            <h3>Section Shared Heading</h3>
            <a href="/v/cccccccccccccccccccc"><img src="https://img.rou.video/3.jpg" alt="Flat Card Gamma"><span>05:00</span></a>
            <a href="/v/dddddddddddddddddddd"><img src="https://img.rou.video/4.jpg" alt="Flat Card Delta"><span>06:20</span></a>
          </div>
        </section>
      ''';
      final feed = RouVideoAdapter.parseFeedHtml(
        html,
        baseUrl: 'https://rou.video',
        page: 1,
      );
      expect(feed.items.length, 4);
      expect(feed.items.map((e) => e.title).toList(), [
        'Unique Video Alpha',
        'Unique Video Beta',
        'Flat Card Gamma',
        'Flat Card Delta',
      ]);
      expect(feed.items[0].badgeText, '12:34');
      expect(feed.items[0].coverUrl, 'https://img.rou.video/1.jpg');
    });

    test('SpankBang age-cookie check, Thumbzilla discover URLs & preferred stream selection', () {
      expect(SpankBangAdapter.isAgeCookieAccepted('age_pass=1; av=simple:True'), isTrue);
      expect(SpankBangAdapter.isAgeCookieAccepted('av=advanced:False'), isTrue);
      expect(SpankBangAdapter.isAgeCookieAccepted('av=simple:True'), isFalse);
      expect(SpankBangAdapter.isAgeCookieAccepted(''), isFalse);

      expect(
        ThumbzillaAdapter.buildDiscoverUrl(
          baseUrl: 'https://www.thumbzilla.com',
          tabKey: 'popular',
          page: 1,
        ),
        'https://www.thumbzilla.com/most_viewed/',
      );
      expect(
        ThumbzillaAdapter.buildDiscoverUrl(
          baseUrl: 'https://www.thumbzilla.com',
          tabKey: 'japanese',
          page: 2,
        ),
        'https://www.thumbzilla.com/category/japanese/?page=2',
      );
      expect(
        ThumbzillaAdapter.buildDiscoverUrl(
          baseUrl: 'https://www.thumbzilla.com',
          tabKey: 'popular',
          page: 1,
          filters: const {'category': 'hentai'},
        ),
        'https://www.thumbzilla.com/category/hentai/',
      );

      final preferredIdx = MultiSiteVideoPrefetcher.pickPreferredInitialStreamIndex(
        const [
          SiteVideoStream(label: '4K MP4', url: 'https://cdn/4k.mp4'),
          SiteVideoStream(label: '1080P MP4', url: 'https://cdn/1080.mp4'),
          SiteVideoStream(label: '720P MP4', url: 'https://cdn/720.mp4'),
        ],
      );
      expect(preferredIdx, 1);
    });

    test('WordPress reserved-path filtering & CosplayTele embedded video candidate extraction', () async {
      const wpHtml = '''
        <div class="rt-holder">
          <h3 class="entry-title"><a href="https://everia.club/category/japan/">Cat</a></h3>
        </div>
        <div class="rt-holder">
          <h3 class="entry-title"><a href="https://everia.club/2026/05/01/sample-set/">Sample Set 42P</a></h3>
          <img class="rt-img-responsive" src="https://everia.club/cover.jpg" />
        </div>
      ''';
      final wpFeed = WordPressPhotoAdapter.parseFeedHtml(
        wpHtml,
        siteId: AppSiteId.everia,
        baseUrl: 'https://everia.club',
        page: 1,
        profile: WordPressPhotoProfile.everia,
      );
      expect(wpFeed.items.length, 1);
      expect(wpFeed.items.first.mediaId, 'sample-set');
      expect(wpFeed.items.first.badgeText, '42P');

      const cosPostHtml = '''
        <article>
          <video controls><source src="https://cdn.cosplaytele.com/clip1.mp4" type="video/mp4"></video>
          <iframe data-src="https://cossora.stream/e/xyz123"></iframe>
          <iframe src="https://www.google.com/recaptcha/api2/anchor"></iframe>
        </article>
      ''';
      final candidates = WordPressPhotoAdapter.extractVideoCandidatesFromHtml(
        cosPostHtml,
        'https://cosplaytele.com',
      );
      expect(candidates.directUrls, ['https://cdn.cosplaytele.com/clip1.mp4']);
      expect(candidates.iframeUrls, ['https://cossora.stream/e/xyz123']);

      final iframeVideo = await WordPressPhotoAdapter.extractCossoraM3u8(
        '<script>var cfg = { file: "https://media.cossora.stream/hls/1/master.m3u8" };</script>',
      );
      expect(iframeVideo, 'https://media.cossora.stream/hls/1/master.m3u8');
    });

    test('MultiSiteHlsProxy rewrites playlists and serves prefetched segments over loopback', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      int seg0Hits = 0;
      upstream.listen((req) async {
        final p = req.uri.path;
        if (p == '/master.m3u8') {
          req.response.write('''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
720p/index.m3u8
''');
        } else if (p == '/720p/index.m3u8') {
          req.response.write('''
#EXTM3U
#EXT-X-TARGETDURATION:4
#EXT-X-KEY:METHOD=AES-128,URI="key.bin"
#EXTINF:4.0,
seg0.ts
#EXTINF:4.0,
seg1.ts
#EXT-X-ENDLIST
''');
        } else if (p == '/720p/key.bin') {
          req.response.add(List<int>.filled(16, 7));
        } else if (p == '/720p/seg0.ts') {
          seg0Hits++;
          req.response.add(utf8.encode('SEGMENT_ZERO_BYTES'));
        } else if (p == '/720p/seg1.ts') {
          req.response.add(utf8.encode('SEGMENT_ONE_BYTES'));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final masterUrl = 'http://127.0.0.1:${upstream.port}/master.m3u8';
      final localMaster = await MultiSiteHlsProxy.instance.wrapUrl(
        url: masterUrl,
        allowWhenProxyEnabledForTest: true,
      );
      addTearDown(() => MultiSiteHlsProxy.instance.releaseByLocalUrl(localMaster));
      expect(localMaster, startsWith('http://127.0.0.1:'));
      expect(localMaster, isNot(masterUrl));

      // 等待后台预热拉完主清单 -> 子清单 -> seg0
      await Future<void>.delayed(const Duration(milliseconds: 120));

      final client = HttpClient();
      addTearDown(client.close);

      Future<String> fetchText(String u) async {
        final r = await (await client.getUrl(Uri.parse(u))).close();
        expect(r.statusCode, 200);
        return utf8.decodeStream(r);
      }

      final masterBody = await fetchText(localMaster);
      final variantLine = const LineSplitter()
          .convert(masterBody)
          .firstWhere((l) => l.startsWith('http://127.0.0.1:'));
      final variantBody = await fetchText(variantLine);
      expect(variantBody, contains('URI="http://127.0.0.1:'));

      final segLines = const LineSplitter()
          .convert(variantBody)
          .where((l) => l.startsWith('http://127.0.0.1:'))
          .toList();
      expect(segLines.length, 2);

      final seg0Body = await fetchText(segLines.first);
      expect(seg0Body, 'SEGMENT_ZERO_BYTES');
      // 命中预热内存缓存，上游只应拉取一次
      expect(seg0Hits, 1);
    });

    test('MultiSiteHlsProxy streams first chunk progressively before upstream EOF', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      final finishSegGate = Completer<void>();
      upstream.listen((req) async {
        final p = req.uri.path;
        if (p == '/live.m3u8') {
          req.response.write('''
#EXTM3U
#EXT-X-TARGETDURATION:4
#EXTINF:4.0,
slow.ts
#EXT-X-ENDLIST
''');
          await req.response.close();
        } else if (p == '/slow.ts') {
          req.response.bufferOutput = false;
          req.response.add(utf8.encode('CHUNK_FIRST_'));
          await req.response.flush();
          await finishSegGate.future;
          req.response.add(utf8.encode('CHUNK_SECOND'));
          await req.response.close();
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      });

      final masterUrl = 'http://127.0.0.1:${upstream.port}/live.m3u8';
      final localMaster = await MultiSiteHlsProxy.instance.wrapUrl(
        url: masterUrl,
        allowWhenProxyEnabledForTest: true,
      );
      addTearDown(() => MultiSiteHlsProxy.instance.releaseByLocalUrl(localMaster));

      final client = HttpClient();
      addTearDown(client.close);

      final mResp = await (await client.getUrl(Uri.parse(localMaster))).close();
      final mBody = await utf8.decodeStream(mResp);
      final segUrl = const LineSplitter()
          .convert(mBody)
          .firstWhere((l) => l.startsWith('http://127.0.0.1:'));

      final segResp = await (await client.getUrl(Uri.parse(segUrl))).close();
      expect(segResp.statusCode, 200);

      final chunks = <String>[];
      final firstChunkArrived = Completer<void>();
      final sub = segResp.transform(utf8.decoder).listen((chunk) {
        chunks.add(chunk);
        if (!firstChunkArrived.isCompleted) {
          firstChunkArrived.complete();
        }
      });
      addTearDown(sub.cancel);

      // 首包必须在完成整片 EOF 之前就已流式送达客户端
      await firstChunkArrived.future.timeout(const Duration(seconds: 3));
      expect(chunks.join(), contains('CHUNK_FIRST_'));

      // 放行剩余字节
      finishSegGate.complete();
      await sub.asFuture<void>();
      expect(chunks.join(), 'CHUNK_FIRST_CHUNK_SECOND');
    });

    test('JMComicX models round-trip, URL builders & failover candidates', () {
      final svc = JmcomicService();
      svc.activeImageHost.value = 'https://cdn-msp.jmapiproxy1.cc';

      expect(
        svc.resolveAlbumCover('422866', null),
        'https://cdn-msp.jmapiproxy1.cc/media/albums/422866_3x4.jpg',
      );
      expect(
        svc.resolveAlbumCover('422866', '422866.jpg'),
        'https://cdn-msp.jmapiproxy1.cc/media/albums/422866.jpg',
      );

      const chapter = JmChapterContent(
        chapterId: '500123',
        albumId: '422866',
        title: '第 1 话',
        scrambleId: 220980,
        imageHost: 'https://cdn-msp.jmapiproxy1.cc/',
        pageFileNames: ['00001.webp'],
        cacheSuffix: '?v=1',
      );
      expect(
        svc.buildPageUrl(chapter, '00001.webp'),
        'https://cdn-msp.jmapiproxy1.cc/media/photos/500123/00001.webp?v=1',
      );
      final candidates = svc.candidatePageUrls(chapter, '00001.webp');
      expect(candidates.length, greaterThanOrEqualTo(2));
      expect(candidates.toSet().length, candidates.length);
      expect(candidates.first, contains('cdn-msp.jmapiproxy1.cc'));

      const prog = JmReadingProgress(
        albumId: '422866',
        albumTitle: 'Test',
        coverUrl: 'https://cdn/cover.jpg',
        chapterId: '500123',
        chapterTitle: '第 1 话',
        pageIndex: 7,
        totalPages: 24,
        updatedAt: 1750000000000,
      );
      final prog2 = JmReadingProgress.fromJson(prog.toJson());
      expect(prog2.albumId, '422866');
      expect(prog2.pageIndex, 7);
      expect(prog2.totalPages, 24);

      const off = JmOfflineChapterRecord(
        albumId: '422866',
        albumTitle: 'Test',
        coverUrl: 'https://cdn/cover.jpg',
        chapterId: '500123',
        chapterTitle: '第 1 话',
        dirPath: '/tmp/jm/422866/500123',
        filePaths: ['/tmp/jm/422866/500123/00001.webp'],
        stripsCounts: [10],
        savedAt: 1750000000000,
      );
      final off2 = JmOfflineChapterRecord.fromJson(off.toJson());
      expect(off2.key, '422866:500123');
      expect(off2.stripsCounts, [10]);

      const user = JmUserProfile(
        uid: 1001,
        username: 'tester',
        level: 5,
        coin: 99,
      );
      final user2 = JmUserProfile.fromJson(user.toJson());
      expect(user2.uid, 1001);
      expect(user2.coin, 99);
    });

    test('JmcomicXReaderView tap zones & JMComicX focal-point zoom math', () {
      const w = 1000.0;
      const h = 2000.0;

      // 左半屏任意位置（避开中央菜单盒） -> 上一页
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 120,
          dy: 1000,
          width: w,
          height: h,
          tapZonePagingEnabled: true,
        ),
        ReaderTapAction.previousPage,
      );
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 450,
          dy: 200,
          width: w,
          height: h,
          tapZonePagingEnabled: true,
        ),
        ReaderTapAction.previousPage,
      );

      // 右半屏任意位置（避开中央菜单盒） -> 下一页
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 880,
          dy: 1000,
          width: w,
          height: h,
          tapZonePagingEnabled: true,
        ),
        ReaderTapAction.nextPage,
      );
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 550,
          dy: 1800,
          width: w,
          height: h,
          tapZonePagingEnabled: true,
        ),
        ReaderTapAction.nextPage,
      );

      // 屏幕正中央窄盒 -> 呼出/隐藏工具栏
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 500,
          dy: 1000,
          width: w,
          height: h,
          tapZonePagingEnabled: true,
        ),
        ReaderTapAction.toggleControls,
      );

      // 菜单已展开或关闭点击翻页时 -> 点击任意处切换菜单栏不误翻页
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 100,
          dy: 1000,
          width: w,
          height: h,
          tapZonePagingEnabled: true,
          controlsVisible: true,
        ),
        ReaderTapAction.toggleControls,
      );
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 900,
          dy: 1000,
          width: w,
          height: h,
          tapZonePagingEnabled: false,
        ),
        ReaderTapAction.toggleControls,
      );

      // JMComicX 自由缩放焦点不变性校验：围绕 (350, 700) 放大到 2.5x 时该焦点内容保持原地不动
      const vp = Size(w, h);
      const focus = Offset(350, 700);
      final zoomed = JmcomicXReaderView.computeZoomAfterGesture(
        currentOffset: Offset.zero,
        currentScale: 1.0,
        requestedScale: 2.5,
        focus: focus,
        viewportSize: vp,
      );
      expect(zoomed.scale, closeTo(2.5, 1e-6));
      // 验证与 Transform(alignment: Alignment.center, T(offset) * S(scale)) 的像素投影完全吻合
      final projectedX =
          w / 2 + zoomed.scale * (focus.dx - w / 2) + zoomed.offset.dx;
      final projectedY =
          h / 2 + zoomed.scale * (focus.dy - h / 2) + zoomed.offset.dy;
      expect(projectedX, closeTo(focus.dx, 1e-4));
      expect(projectedY, closeTo(focus.dy, 1e-4));

      // 缩回 1.0x 自动归零，超过 4.0x 被限制在 maxZoom，偏移被严格限制在边界内
      final reset = JmcomicXReaderView.computeZoomAfterGesture(
        currentOffset: zoomed.offset,
        currentScale: zoomed.scale,
        requestedScale: 0.8,
        focus: focus,
        viewportSize: vp,
      );
      expect(reset.scale, JmcomicXReaderView.minZoom);
      expect(reset.offset, Offset.zero);

      final clamped = JmcomicXReaderView.constrainZoomOffset(
        offset: const Offset(9999, -9999),
        scale: 3.0,
        viewportSize: vp,
      );
      expect(clamped.dx, closeTo(w, 1e-6)); // w * (3 - 1) / 2
      expect(clamped.dy, closeTo(-h, 1e-6)); // -h * (3 - 1) / 2

      // 可见比例页码选择
      expect(
        JmcomicXReaderView.selectMostVisiblePage({4: 0.25, 5: 0.85, 6: 0.15}, fallback: 0),
        5,
      );
      expect(
        JmcomicXReaderView.selectMostVisiblePage(const {}, fallback: 12),
        12,
      );
    });

    test('Hentai-Park codecs: xHamster 7-alg decodeHex & Pica HMAC', () {
      // xHamster XOR 字节流解码自洽性：对同一明文经相同字节流异或后必还原原串（覆盖算法 1..7）
      const plain = 'https://cdn.xh.example/master.m3u8';
      for (int alg = 1; alg <= 7; alg++) {
        final seedHex = '${alg.toRadixString(16).padLeft(2, '0')}12345678';
        final zeros = '00' * plain.length;
        final keystream = XHamsterAdapter.decodeHex('$seedHex$zeros');
        expect(keystream.length, plain.length);
        final cipherBuf = StringBuffer(seedHex);
        for (int i = 0; i < plain.length; i++) {
          final x = plain.codeUnitAt(i) ^ keystream.codeUnitAt(i);
          cipherBuf.write(x.toRadixString(16).padLeft(2, '0'));
        }
        expect(XHamsterAdapter.decodeHex(cipherBuf.toString()), plain);
      }

      // PicAcg HMAC-SHA256 签名输出为 64 位小写十六进制且确定性一致
      final sig1 = PicaAdapter.signRequest(
        path: 'comics/leaderboard?tt=H24&ct=VC',
        method: 'GET',
        time: '1700000000',
        nonce: '0123456789abcdef0123456789abcdef',
      );
      final sig2 = PicaAdapter.signRequest(
        path: 'comics/leaderboard?tt=H24&ct=VC',
        method: 'GET',
        time: '1700000000',
        nonce: '0123456789abcdef0123456789abcdef',
      );
      expect(sig1.length, 64);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(sig1), isTrue);
      expect(sig1, sig2);
    });

    test('Gallery parsers: CosplayTele WP REST, yande.re, Gelbooru clean tags, PornPics', () {
      final wpItems = WordPressRestPhotoAdapter.parsePostsJson(
        [
          {
            'id': 9001,
            'link': 'https://cosplaytele.com/sample-album/',
            'date': '2026-05-01T10:00:00',
            'title': {'rendered': 'Sample Coser (2 Photos + 1 Video)'},
            'content': {
              'rendered':
                  '<img src="https://cosplaytele.com/wp-content/uploads/2026/05/01.jpg" width="1200" height="1800">'
                  '<img src="https://cosplaytele.com/wp-content/uploads/2026/05/02.jpg" width="1200" height="1800">'
                  '<img src="https://cosplaytele.com/wp-content/uploads/icon.png" width="64" height="64">',
            },
            '_embedded': {
              'wp:featuredmedia': [
                {'source_url': 'https://cosplaytele.com/wp-content/uploads/2026/05/cover.jpg'},
              ],
              'wp:term': [
                [
                  {'taxonomy': 'category', 'name': 'Cosplay'},
                ],
              ],
            },
          },
        ],
        siteId: AppSiteId.cosplaytele,
        config: WordPressRestPhotoConfig.cosplaytele,
      );
      expect(wpItems.length, 1);
      expect(wpItems.first.title, 'Sample Coser (2 Photos + 1 Video)');
      expect(wpItems.first.badgeText, '2P·视频');
      expect(wpItems.first.categoryLabel, 'Cosplay');

      final yanItems = YandereAdapter.parsePostsJson([
        {
          'id': 778899,
          'preview_url': 'https://assets.yande.re/preview.jpg',
          'sample_url': 'https://assets.yande.re/sample.jpg',
          'file_url': 'https://files.yande.re/original.png',
          'tags': 'original landscape sunset',
          'rating': 's',
          'score': 42,
          'width': 3840,
          'height': 2160,
        },
      ]);
      expect(yanItems.length, 1);
      expect(yanItems.first.viewsText, '★ 42');
      expect(yanItems.first.extra['dimensions'], '3840×2160');

      // Gelbooru alt 清洗 & 详情分类标签提取
      final parsedAlt = GelbooruAdapter.parseThumbAlt(
        'hatsune_miku vocaloid 1girl blue_hair score:128 rating:general',
        '9988',
      );
      expect(parsedAlt.title, 'hatsune miku · vocaloid · 1girl · blue hair');
      expect(parsedAlt.scoreText, '★ 128');
      expect(parsedAlt.ratingText, 'G');

      const gelHtml = '''
        <html><body>
          <img id="image" src="https://img3.gelbooru.com/samples/ab/sample.jpg" />
          <a href="https://img3.gelbooru.com/images/ab/original.png">Original image</a>
          <ul id="tag-list">
            <li class="tag-type-artist"><a href="?page=wiki">?</a> <a href="index.php?page=post&s=list&tags=wlop">wlop</a></li>
            <li class="tag-type-character"><a href="index.php?page=post&s=list&tags=hatsune_miku">hatsune miku</a></li>
            <li class="tag-type-general"><a href="index.php?page=post&s=list&tags=1girl">1girl</a></li>
            <li>Size: 2048x3072</li>
            <li>Score: 128</li>
          </ul>
        </body></html>
      ''';
      final gelDetail = GelbooruAdapter.parseDetailHtml(
        gelHtml,
        baseUrl: 'https://gelbooru.com',
        item: const SiteMediaItem(
          siteId: AppSiteId.gelbooru,
          mediaId: '9988',
          url: 'https://gelbooru.com/index.php?page=post&s=view&id=9988',
          title: 'Gelbooru #9988',
          coverUrl: 'https://img3.gelbooru.com/thumbs/ab/thumb.jpg',
        ),
        headers: const {},
      );
      expect(gelDetail.pages.first.directImageUrl, 'https://img3.gelbooru.com/images/ab/original.png');
      expect(gelDetail.tags.map((t) => '${t.group}:${t.query}').toList(), [
        '画师:wlop',
        '角色:hatsune_miku',
        '标签:1girl',
      ]);
      expect(gelDetail.description, contains('Size: 2048x3072'));

      final ppItems = PornPicsAdapter.parseApiItems(
        [
          {
            'g_url': 'https://www.pornpics.com/galleries/demo-set-123456/',
            't_url_460': 'https://cdni.pornpics.com/460/1.jpg',
            'desc': 'Demo Gallery',
          },
        ],
        baseUrl: 'https://www.pornpics.com',
      );
      expect(ppItems.length, 1);
      expect(ppItems.first.mediaId, 'demo-set-123456');
    });

    test('MultiSiteService.mergeOrderedIds preserves custom order and drops removed sites', () {
      final defaults = SiteCatalog.ofCategory(SiteCategory.photo)
          .map((e) => e.id)
          .toList();
      final merged = MultiSiteService.mergeOrderedIds(
        defaults,
        ['pornpics', 'xiuren', 'cosplaytele', 'nonexistent_key', 'pornpics'],
      );
      expect(merged.length, defaults.length);
      expect(merged[0], AppSiteId.pornpics);
      expect(merged[1], AppSiteId.cosplaytele);
      expect(merged.toSet(), defaults.toSet());
    });

    test('Tablet manga reader double-page spread pairing, wide-spread solo & RTL taps', () {
      // 1. 封面单页对齐：6 页 -> [0], [1,2], [3,4], [5]
      final coverSpreads = JmcomicXReaderView.buildDoublePageSpreads(
        pageCount: 6,
        coverAlone: true,
      );
      expect(coverSpreads.map((s) => s.pages).toList(), [
        [0],
        [1, 2],
        [3, 4],
        [5],
      ]);
      expect(JmcomicXReaderView.spreadIndexForPage(coverSpreads, 0), 0);
      expect(JmcomicXReaderView.spreadIndexForPage(coverSpreads, 1), 1);
      expect(JmcomicXReaderView.spreadIndexForPage(coverSpreads, 2), 1);
      expect(JmcomicXReaderView.spreadIndexForPage(coverSpreads, 4), 2);
      expect(JmcomicXReaderView.spreadIndexForPage(coverSpreads, 5), 3);

      // 2. 关闭封面单页：6 页 -> [0,1], [2,3], [4,5]
      final pairedSpreads = JmcomicXReaderView.buildDoublePageSpreads(
        pageCount: 6,
        coverAlone: false,
      );
      expect(pairedSpreads.map((s) => s.pages).toList(), [
        [0, 1],
        [2, 3],
        [4, 5],
      ]);

      // 3. 检测到第 3 页（索引 2）为横向双页跨图（aspect=1.45 >= 1.15）：自动单独全屏，不与前页挤压
      final wideSpreads = JmcomicXReaderView.buildDoublePageSpreads(
        pageCount: 6,
        coverAlone: true,
        pageAspects: const {0: 0.7, 1: 0.7, 2: 1.45, 3: 0.7, 4: 0.7, 5: 0.7},
      );
      expect(wideSpreads.map((s) => s.pages).toList(), [
        [0],
        [1],
        [2],
        [3, 4],
        [5],
      ]);
      expect(JmcomicXReaderView.spreadIndexForPage(wideSpreads, 2), 2);
      expect(JmcomicXReaderView.spreadIndexForPage(wideSpreads, 3), 3);

      // 4. 自动双页断点判定
      expect(
        JmcomicXReaderView.isEffectiveDoublePage(
          viewportSize: const Size(1280, 800),
          doublePageMode: 'auto',
          isVerticalMode: false,
          tabletModeOverride: 'auto',
        ),
        isTrue,
      );
      expect(
        JmcomicXReaderView.isEffectiveDoublePage(
          viewportSize: const Size(800, 1280),
          doublePageMode: 'auto',
          isVerticalMode: false,
          tabletModeOverride: 'auto',
        ),
        isFalse,
      );
      expect(
        JmcomicXReaderView.isEffectiveDoublePage(
          viewportSize: const Size(1280, 800),
          doublePageMode: 'auto',
          isVerticalMode: true,
          tabletModeOverride: 'auto',
        ),
        isFalse,
      );
      expect(
        JmcomicXReaderView.isEffectiveDoublePage(
          viewportSize: const Size(800, 1280),
          doublePageMode: 'always',
          isVerticalMode: false,
          tabletModeOverride: 'auto',
        ),
        isTrue,
      );
      expect(
        JmcomicXReaderView.isEffectiveDoublePage(
          viewportSize: const Size(1280, 800),
          doublePageMode: 'off',
          isVerticalMode: false,
          tabletModeOverride: 'auto',
        ),
        isFalse,
      );

      // 5. 日漫从右到左 (RTL) 触屏翻页方向：点左半屏下一页，点右半屏上一页
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 150,
          dy: 400,
          width: 1200,
          height: 800,
          tapZonePagingEnabled: true,
          rtl: true,
        ),
        ReaderTapAction.nextPage,
      );
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 1050,
          dy: 400,
          width: 1200,
          height: 800,
          tapZonePagingEnabled: true,
          rtl: true,
        ),
        ReaderTapAction.previousPage,
      );
      expect(
        JmcomicXReaderView.resolveTapZone(
          dx: 600,
          dy: 400,
          width: 1200,
          height: 800,
          tapZonePagingEnabled: true,
          rtl: true,
        ),
        ReaderTapAction.toggleControls,
      );
    });

    test('Gelbooru CDN derivation, yande.re zero-network detail & CosplayTele embed detection', () async {
      // 1. Gelbooru 静态 CDN 缩略图 -> 高清 sample / 原图 jpg / png 推导（0 HTML 请求杜绝 429）
      final derived = GelbooruAdapter.deriveMediaUrlsFromThumb(
        'https://img4.gelbooru.com/thumbnails/08/cb/thumbnail_08cb27e8a91dcdcacae2080d30bb19e8.jpg',
      );
      expect(derived, isNotNull);
      expect(
        derived!.sampleUrl,
        'https://img4.gelbooru.com/samples/08/cb/sample_08cb27e8a91dcdcacae2080d30bb19e8.jpg',
      );
      expect(
        derived.origJpgUrl,
        'https://img4.gelbooru.com/images/08/cb/08cb27e8a91dcdcacae2080d30bb19e8.jpg',
      );
      expect(
        derived.origPngUrl,
        'https://img4.gelbooru.com/images/08/cb/08cb27e8a91dcdcacae2080d30bb19e8.png',
      );

      // 2. yande.re 保留 sample / jpeg / original / fileSize 且 fetchGalleryDetail 零网络即时返回
      final yItems = YandereAdapter.parsePostsJson([
        {
          'id': 1274481,
          'preview_url': 'https://assets.yande.re/preview.jpg',
          'sample_url': 'https://files.yande.re/sample/abc/sample.jpg',
          'jpeg_url': 'https://files.yande.re/jpeg/abc/full.jpg',
          'file_url': 'https://files.yande.re/image/abc/orig.png',
          'file_size': 30377181,
          'sample_file_size': 482304,
          'width': 4480,
          'height': 3360,
          'rating': 's',
          'score': 99,
          'tags': 'original scenery sky',
        },
      ]);
      expect(yItems.length, 1);
      expect(yItems.first.extra['sampleUrl'], contains('/sample/'));
      expect(yItems.first.extra['jpegUrl'], contains('/jpeg/'));
      expect(yItems.first.extra['fileSize'], 30377181);
      final yAdapter = YandereAdapter(http: SiteHttpClient());
      final yDetail = await yAdapter.fetchGalleryDetail(yItems.first);
      expect(yDetail.pages.first.directImageUrl, contains('orig.png'));
      expect(yDetail.description, contains('28.97 MB'));
      expect(yDetail.tags.length, 3);

      // 3. CosplayTele cossora.stream 内嵌播放器链接识别（区分直链流）
      expect(
        SiteHttpClient.isVideoEmbedUrl(
          'https://cossora.stream/embed/9b95a51d-3728-4ce8-ba1c-29728e56ce6d',
        ),
        isTrue,
      );
      expect(
        SiteHttpClient.isVideoEmbedUrl('https://cdn.example.com/hls/master.m3u8'),
        isFalse,
      );
      expect(
        SiteHttpClient.isVideoEmbedUrl('https://cdn.example.com/video/clip.mp4'),
        isFalse,
      );
    });

    test('SiteHttpClient automatically recovers from HTTP 429 and transient connection reset', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      int rateHits = 0;
      int dropHits = 0;
      server.listen((req) async {
        if (req.uri.path == '/rate') {
          rateHits++;
          if (rateHits == 1) {
            req.response.statusCode = 429;
            req.response.headers.set('Retry-After', '1');
            req.response.write('Too Many Requests');
          } else {
            req.response.statusCode = 200;
            req.response.write('RECOVERED_429_OK');
          }
          await req.response.close();
        } else if (req.uri.path == '/drop') {
          dropHits++;
          if (dropHits == 1) {
            // 模拟 PornPics / Angie 在返回响应头前直接切断 TCP 连接
            final sock = await req.response.detachSocket(writeHeaders: false);
            sock.destroy();
            return;
          }
          req.response.statusCode = 200;
          req.response.write('RECOVERED_DROP_OK');
          await req.response.close();
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      });

      final client = SiteHttpClient();
      final rateRes = await client.getText(
        'http://127.0.0.1:${server.port}/rate',
        siteId: AppSiteId.gelbooru,
        detectChallenge: false,
      );
      expect(rateRes, 'RECOVERED_429_OK');
      expect(rateHits, 2);

      final dropRes = await client.getText(
        'http://127.0.0.1:${server.port}/drop',
        siteId: AppSiteId.pornpics,
        detectChallenge: false,
      );
      expect(dropRes, 'RECOVERED_DROP_OK');
      expect(dropHits, 2);
    });

    test('WNACG mobile & desktop HTML feed/detail parsing + quad-slash URL normalization', () {
      // 1. WNACG 移动版首页与搜索列表 (#classify_container / ul.col_2)
      const mobileFeedHtml = '''
        <html><head><title>紳士漫畫移動版</title></head><body>
          <ul class="col_2" id="classify_container">
            <li class="cate-10">
              <a class="ImgA autoHeight" href="/photos-index-aid-414126.html">
                <img src="//t4.qy0.ru/data/t/4141/26/cover.png" />
              </a>
              <a class="txtA" href="/photos-index-aid-414126.html">[Croriin] 移动版测试漫画</a>
              <span class="info">26張圖片，創建於2026-12-16</span>
            </li>
            <li class="cate-37">
              <a class="ImgA autoHeight" href="/photos-index-aid-413999.html">
                <img src="//t4.qy0.ru/data/t/4139/99/search.webp" />
                <span>[搜索测试] 月结晶 [中国翻訳]</span>
              </a>
              <span class="info">28张图片，创建于2026-12-16</span>
            </li>
          </ul>
        </body></html>
      ''';
      final feed = WnacgAdapter.parseFeedHtml(
        mobileFeedHtml,
        baseUrl: 'https://www.wnacg.com',
        page: 1,
      );
      expect(feed.items.length, 2);
      expect(feed.items[0].mediaId, '414126');
      expect(feed.items[0].title, '[Croriin] 移动版测试漫画');
      expect(feed.items[0].coverUrl, 'https://t4.qy0.ru/data/t/4141/26/cover.png');
      expect(feed.items[0].badgeText, '26P');
      expect(feed.items[1].mediaId, '413999');
      expect(feed.items[1].title, '[搜索测试] 月结晶 [中国翻訳]');
      expect(feed.items[1].badgeText, '28P');

      // 2. WNACG 移动版详情页：支持四斜杠封面 ////t4.qy0.ru、#comicName、.introName、.dv-tag
      const mobileDetailHtml = '''
        <html><body>
          <div class="BarTit" id="comicName">[無修正] 漂乳記</div>
          <div class="pic" id="Cover">
            <img src="////t4.qy0.ru/data/t/4141/26/cover.png" />
          </div>
          <div class="sub_r">
            <p class="txtItme"><a class="pd introName" href="/albums-user-uid-1.html">lkmklm</a></p>
            <p class="txtItme"><span class="date">26P · 收藏 182</span></p>
          </div>
          <a class="dv-tag" href="/albums-index-tag-%E5%B7%A8%E4%B9%B3.html">巨乳</a>
          <a class="dv-tag" href="/albums-index-tag-%E7%84%A1%E4%BF%AE%E6%AD%A3.html">無修正</a>
        </body></html>
      ''';
      const galleryJs =
          'var imglist = [{ url: fast_img_host+"//img5.qy0.ru/data/4141/26/000.png", caption: "[000]"},{ url: fast_img_host+"//img5.qy0.ru/data/4141/26/001.jpg", caption: "[001]"}];';
      final detail = WnacgAdapter.parseDetailHtml(
        infoHtml: mobileDetailHtml,
        galleryJs: galleryJs,
        item: feed.items.first,
        baseUrl: 'https://www.wnacg.com',
      );
      expect(detail.item.title, '[無修正] 漂乳記');
      expect(detail.item.coverUrl, 'https://t4.qy0.ru/data/t/4141/26/cover.png');
      expect(detail.item.authorName, 'lkmklm');
      expect(detail.tags.map((t) => t.name).toList(), ['巨乳', '無修正']);
      expect(detail.pages.length, 2);
      expect(detail.pages.first.directImageUrl, 'https://img5.qy0.ru/data/4141/26/000.png');
      expect(AppSiteId.wnacg.def.mirrors, contains('https://www.wnacg.ru'));
    });

    test('CosplayTele cossora AES-256-CBC native decrypt & multi-video extraction', () async {
      // 1. 实测 cossora.stream 真实 AES-256-CBC 加密负载（前 16 字节 IV + 密文）原生毫秒级解密
      const sampleCossoraHtml = '''
        <script>
          const videoURL = '/wjJbOl6Xg90LdxehLsltw8Rd2IrJvnaF67S8KXbUeY0KAxxcRCVjmVRS8Gi7U01d9NWUOCYVbZTFGEs/2tdUXQFgJt9IYpKvUSXK5csYNGhZaQLwVyoLExdg4RzTl+xHNCrfL5KUODI4/peXtJsPcHQj5OI6Pw+A1fOW9MAAeea2b9GkLVERgNy81LwfbPBVq9KilBCOWpZqEyHDHv7g0J80MYmrSw8w1IjpTLUwkLHc9EmRZNG0IfzR5c750bA1L+nvbaPIlt5u12LjfxaqWJAQ3TQl9SMFU9YkkICZpN7hDHlFE2Rv2qVD/564ydMYl3WLdj/cN2A8EFdNzQStWzgeHnjUqXhQx1jwmB/zv9fmOGBTcitqKtsdq0/etECOjYDp6IQQ7VO7aRoHcnO16FHjAByZZs/G5+gB0agyneh9cJjaaxxOIdB5CZa50Ys';
          const videoURLDescrypt = decryptLink(videoURL, 'b6b0dda58c9054bb850c87da7f23c721');
        </script>
      ''';
      final decrypted = await WordPressPhotoAdapter.extractCossoraM3u8(
        sampleCossoraHtml,
        baseUrl: 'https://cossora.stream/embed/43b49d82-317e-47aa-b103-d11a9db3e5f3',
      );
      expect(decrypted, isNotNull);
      expect(
        decrypted,
        startsWith(
          'https://cossora.stream/api-embed/43b49d82-317e-47aa-b103-d11a9db3e5f3/index.m3u8?token=',
        ),
      );

      // 2. 多视频帖子提取：完整保留来自多个 iframe、懒加载属性、<video> 与分页片段的全部视频
      final multiStreams =
          WordPressRestPhotoAdapter.extractVideoStreamsFromHtmlFragments(
            htmlFragments: [
              '''
                <p><iframe src="https://cossora.stream/embed/aaa-111"></iframe></p>
                <p><iframe data-litespeed-src="https://cossora.stream/embed/bbb-222"></iframe></p>
                <video><source data-src="https://cdn.example.com/clip3.mp4"></video>
              ''',
              '''
                <p><a href="https://d000d.com/e/ccc333">Watch Clip 4</a></p>
              ''',
            ],
            homeUrl: 'https://cosplaytele.com',
            pageRef: 'https://cosplaytele.com/multi-test/',
            headers: const {},
            claimedVideoCount: 4,
          );
      expect(multiStreams.length, 4);
      expect(multiStreams.map((s) => s.label).toList(), [
        '视频 1',
        '视频 2',
        '视频 3',
        '视频 4',
      ]);

      // 3. 站方将多段视频合并为 1 条长视频时的精准标注
      expect(
        WordPressRestPhotoAdapter.parseClaimedVideoCount(
          'Byoru cosplay Eris Greyrat "76 photos and 31 videos"',
        ),
        31,
      );
      final mergedStreams =
          WordPressRestPhotoAdapter.extractVideoStreamsFromHtmlFragments(
            htmlFragments: [
              '<iframe src="https://cossora.stream/embed/43b49d82-317e-47aa-b103-d11a9db3e5f3"></iframe>',
            ],
            homeUrl: 'https://cosplaytele.com',
            pageRef: 'https://cosplaytele.com/eris-greyrat/',
            headers: const {},
            claimedVideoCount: 31,
          );
      expect(mergedStreams.length, 1);
      expect(mergedStreams.first.label, '合集视频 (原帖 31 段合集)');
      expect(
        AppSiteId.cosplaytele.def.discoverTabs.any((t) => t.key == 'video'),
        isTrue,
      );
    });

    test('AppZoneService keeps selected site during transition and resets to Iwara only on fresh instance', () {
      final zone = AppZoneService();
      // 冷启动默认在 Iwara
      expect(zone.currentZone.value, AppZone.iwara);
      expect(zone.currentSiteId.value, AppSiteId.iwara);

      // 模拟用户从 Iwara 切向多站分支（如 CosplayTele），设置过渡保护窗口
      zone.currentZone.value = AppZone.multiSite;
      zone.currentSiteId.value = AppSiteId.cosplaytele;
      zone.armBranchTransitionForTest(AppZoneService.multiSiteBranchIndex);

      // 弹窗关闭引发的旧分支 (branch 0 = Iwara) 滞后重绘回调必须被拦截，不得冲回 Iwara
      zone.syncFromBranchIndex(0);
      expect(zone.currentZone.value, AppZone.multiSite);
      expect(zone.currentSiteId.value, AppSiteId.cosplaytele);

      // 目标分支 (branch 6) 到达后正常完成同步并保持在已选站点
      zone.syncFromBranchIndex(AppZoneService.multiSiteBranchIndex);
      expect(zone.currentZone.value, AppZone.multiSite);
      expect(zone.currentSiteId.value, AppSiteId.cosplaytele);

      // 模拟重启应用创建新实例 -> 重置回 Iwara
      final freshAfterRestart = AppZoneService();
      expect(freshAfterRestart.currentZone.value, AppZone.iwara);
      expect(freshAfterRestart.currentSiteId.value, AppSiteId.iwara);
    });

    test('JMComicX /forum comment HTML cleaning, nickname/avatar/level/spoiler/replies & control-char tolerance', () {
      // 1. 解析真实 JMComic /forum 评论载荷（含 HTML div、nickname、photo 头像、expinfo 等级、spoiler=2 剧透、replys 楼中楼与图片表情）
      final page = JmcomicService.parseCommentPage(
        {
          'total': '55',
          'list': [
            {
              'CID': '11358681',
              'UID': '123456',
              'username': 'dr081028',
              'nickname': '永不再回頭丶',
              'likes': '12',
              'addtime': 'Nov 20, 2026',
              'photo': '21572627.jpg',
              'spoiler': '1',
              'expinfo': {'level': 6, 'level_name': '搖曳的金星'},
              'content':
                  "<div style='flex-direction:row;flex-wrap:wrap;'>佳作 &amp; 推薦<br/>第二行<img src='/media/stickers/01.png' /></div>",
              'replys': [
                {
                  'CID': '11456077',
                  'UID': '6790606',
                  'username': '16762365',
                  'nickname': '不笑貓',
                  'photo': 'nopic-Male.gif',
                  'addtime': 'Dec 16, 2026',
                  'content':
                      "<div style='flex-direction:row;flex-wrap:wrap;'>作者新作畫風挺好的</div>",
                },
              ],
            },
            {
              'CID': '10608848',
              'UID': '777',
              'username': 'user777',
              'nickname': '劇透君',
              'photo': 'nopic-Female.gif',
              'spoiler': '2',
              'addtime': 'Dec 01, 2026',
              'content': "<div style='flex-direction:row;'>結局全收</div>",
            },
          ],
        },
        imageHost: 'https://cdn-msp2.jmapiproxy3.cc',
        page: 1,
      );

      expect(page.total, 55);
      expect(page.hasMore, isTrue);
      expect(page.items.length, 2);

      final first = page.items[0];
      expect(first.id, '11358681');
      expect(first.username, '永不再回頭丶');
      expect(
        first.avatarUrl,
        'https://cdn-msp2.jmapiproxy3.cc/media/users/21572627.jpg',
      );
      expect(first.level, 6);
      expect(first.likes, 12);
      expect(first.isSpoiler, isFalse);
      expect(first.content, '佳作 & 推薦\n第二行');
      expect(first.imageUrls, [
        'https://cdn-msp2.jmapiproxy3.cc/media/stickers/01.png',
      ]);
      expect(first.replies.length, 1);
      expect(first.replies.first.username, '不笑貓');
      expect(first.replies.first.avatarUrl, isNull);
      expect(first.replies.first.content, '作者新作畫風挺好的');

      final second = page.items[1];
      expect(second.isSpoiler, isTrue);
      expect(second.avatarUrl, isNull);
      expect(second.content, '結局全收');

      // 2. 解密载荷中存在未转义换行控制字符时，decodeApiEnvelope 仍可容错解析
      const ts = 1797500000;
      const rawWithControlChar = '{"list":[{"CID":"1","content":"line1\nline2"}],"total":"1"}';
      final enc = AesEcbPkcs7.encryptStringToBase64(
        rawWithControlChar,
        JmcomicApiAdapter.md5Hex('$ts${JmcomicApiAdapter.dataSecret}'),
      );
      final envelope = jsonEncode({'code': 200, 'data': enc});
      final decoded = JmcomicApiAdapter.decodeApiEnvelope(envelope, ts);
      expect(decoded, isA<Map>());
      final parsedRecovered = JmcomicService.parseCommentPage(
        decoded,
        imageHost: 'https://cdn-msp2.jmapiproxy3.cc',
      );
      expect(parsedRecovered.items.length, 1);
      expect(parsedRecovered.items.first.content, 'line1\nline2');
    });

    test('Iwara.ai inserts right after Hanime1 for legacy saved orders and persists across Iwara branch syncs', () {
      // 1. 老用户本地存过自定义视频排序（不含 iwara_ai）时，升级后自动紧跟 Hanime1 之后
      final videoDefaults = SiteCatalog.ofCategory(SiteCategory.video)
          .map((e) => e.id)
          .toList();
      final migrated = MultiSiteService.mergeOrderedIds(
        videoDefaults,
        ['iwara', 'hanime', 'missav', 'r34v'],
      );
      final hIdx = migrated.indexOf(AppSiteId.hanime1);
      expect(hIdx, 1);
      expect(migrated[hIdx + 1], AppSiteId.iwaraAi);

      // 2. 一旦用户手动拖动保存了 iwara_ai 顺序，则尊重自定义顺序
      final custom = MultiSiteService.mergeOrderedIds(
        videoDefaults,
        ['iwara_ai', 'iwara', 'hanime'],
      );
      expect(custom[0], AppSiteId.iwaraAi);

      // 3. AppZoneService 切到 Iwara.ai 后，Iwara 内部栏目（视频/图库/订阅等）同步不得把它重置回主站 Iwara
      final zone = AppZoneService();
      zone.syncIwaraSiteMode(IwaraSite.ai);
      expect(zone.currentZone.value, AppZone.iwara);
      expect(zone.currentSiteId.value, AppSiteId.iwaraAi);
      expect(zone.isIwaraAiActive, isTrue);

      zone.syncFromBranchIndex(1); // 图库栏目
      expect(zone.currentSiteId.value, AppSiteId.iwaraAi);
      zone.syncFromBranchIndex(0); // 回到视频栏目
      expect(zone.currentSiteId.value, AppSiteId.iwaraAi);

      // 切回主站 Iwara 后恢复为 AppSiteId.iwara
      zone.syncIwaraSiteMode(IwaraSite.main);
      expect(zone.currentSiteId.value, AppSiteId.iwara);
    });
  });
}
