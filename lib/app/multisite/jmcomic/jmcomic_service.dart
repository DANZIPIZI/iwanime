import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:i_iwara/app/multisite/adapters/jmcomic_api_adapter.dart';
import 'package:i_iwara/app/multisite/adapters/manga_adapters.dart';
import 'package:i_iwara/app/multisite/jmcomic/jmcomic_models.dart';
import 'package:i_iwara/app/multisite/services/native_http_bridge.dart';
import 'package:i_iwara/app/services/config_service.dart';
import 'package:i_iwara/utils/logger_utils.dart';
import 'package:i_iwara/utils/proxy/app_proxy_tunnel.dart';
import 'package:path_provider/path_provider.dart';

/// 完整 JMComicX 能力调度服务（覆盖动态域名、线路/图源测速、登录会话、收藏夹、
/// 观看历史、每日签到、评论发布、每周必看、分类排行、本地搜索历史、阅读进度与离线下载；
/// 已彻底剔除所有 GitHub 更新检查与外链）。
class JmcomicService extends GetxService {
  static JmcomicService get to => Get.find<JmcomicService>();

  static const String _tag = 'JmcomicService';
  static const String _boxName = 'jmcomic_x_prefs';
  static const String _kAvs = 'jm_avs';
  static const String _kSessionHost = 'jm_session_host';
  static const String _kProfile = 'jm_profile_json';
  static const String _kManualApiHost = 'jm_manual_api_host';
  static const String _kManualImageHost = 'jm_manual_img_host';
  static const String _kSearchHistory = 'jm_search_history';
  static const String _kReadingProgress = 'jm_reading_progress';
  static const String _kOfflineRecords = 'jm_offline_records';
  static const String _kReaderVertical = 'jm_reader_vertical';
  static const String _kReaderVolumeKey = 'jm_reader_volume_key';
  static const String _kReaderTapZone = 'jm_reader_tap_zone';
  static const String _kReaderShowBattery = 'jm_reader_show_battery';
  static const String _kReaderShowPage = 'jm_reader_show_page';
  static const String _kReaderContinuousFlip = 'jm_reader_continuous_flip';
  static const String _kReaderDoublePageMode = 'jm_reader_double_page_mode';
  static const String _kReaderRtl = 'jm_reader_rtl';
  static const String _kReaderCoverAlone = 'jm_reader_cover_alone';
  static const String _kReaderTabletCenteredStrip =
      'jm_reader_tablet_centered_strip';

  static const List<({String code, String label})> categories = [
    (code: '0', label: '全部'),
    (code: 'doujin', label: '同人志'),
    (code: 'single', label: '单本'),
    (code: 'short', label: '短篇'),
    (code: 'hanman', label: '韩漫'),
    (code: 'meiman', label: '美漫'),
    (code: 'doujin_cosplay', label: 'Cosplay'),
    (code: '3D', label: '3D'),
    (code: 'another', label: '其他'),
  ];

  static const List<({String code, String label})> sortOptions = [
    (code: 'mr', label: '最新'),
    (code: 'mv', label: '最多观看'),
    (code: 'mp', label: '最多图片'),
    (code: 'tf', label: '最多喜欢'),
    (code: 'tr', label: '最高评分'),
    (code: 'md', label: '最多评论'),
  ];

  static const List<({String code, String label})> timeOptions = [
    (code: 'a', label: '全部'),
    (code: 't', label: '今日'),
    (code: 'w', label: '本周'),
    (code: 'm', label: '本月'),
  ];

  static const List<({String code, String label})> rankingTabs = [
    (code: 'mv_t', label: '日榜'),
    (code: 'mv_w', label: '周榜'),
    (code: 'mv_m', label: '月榜'),
    (code: 'mv', label: '总观看榜'),
    (code: 'tf', label: '最多收藏'),
    (code: 'tr', label: '高分榜'),
  ];

  late final Dio _dio;
  GetStorage? _box;

  final RxList<String> apiHosts = <String>[
    ...JmcomicApiAdapter.defaultApiHosts,
  ].obs;
  final RxList<String> imageHosts = <String>[
    ...JmcomicApiAdapter.defaultImageHosts,
  ].obs;

  final RxString activeApiHost = JmcomicApiAdapter.defaultApiHosts.first.obs;
  final RxString activeImageHost = JmcomicApiAdapter.defaultImageHosts.first.obs;
  final RxnString manualApiHost = RxnString();
  final RxnString manualImageHost = RxnString();
  final RxString apiVersion = JmcomicApiAdapter.defaultApiVersion.obs;

  // 账号与会话状态（AVS 绑定登录签发节点，遵循 JMComicX 会话亲和规则）
  final RxString avsToken = ''.obs;
  final RxString sessionHost = ''.obs;
  final Rxn<JmUserProfile> userProfile = Rxn<JmUserProfile>();

  // 本地状态：搜索历史 / 阅读进度 / 离线章节 / 阅读器偏好
  final RxList<String> searchHistory = <String>[].obs;
  final RxMap<String, JmReadingProgress> readingProgress =
      <String, JmReadingProgress>{}.obs;
  final RxMap<String, JmOfflineChapterRecord> offlineChapters =
      <String, JmOfflineChapterRecord>{}.obs;
  final RxMap<String, double> downloadProgress = <String, double>{}.obs;
  final RxBool readerVerticalMode = true.obs;
  final RxBool readerVolumeKeyTurn = true.obs;
  final RxBool readerTapZonePaging = true.obs;
  final RxBool readerShowBatteryTime = true.obs;
  final RxBool readerShowPageNumber = true.obs;
  final RxBool readerContinuousChapterFlip = true.obs;
  /// 双页对开模式（仅翻页模式下生效）：'auto'（平板横屏自动双页）| 'always'（始终双页）| 'off'（始终单页）
  final RxString readerDoublePageMode = 'auto'.obs;
  /// 翻页阅读方向：false = 从左到右 (LTR)，true = 日漫从右到左 (RTL)
  final RxBool readerRtl = false.obs;
  /// 双页对开时封面（第 1 页）单独显示，保证内页跨页对齐
  final RxBool readerCoverAlone = true.obs;
  /// 平板宽屏条漫模式下居中适宽显示（避免单页拉伸过高）
  final RxBool readerTabletCenteredStrip = true.obs;

  bool _bootstrapped = false;
  Future<void>? _bootstrapFuture;

  bool get isLoggedIn =>
      avsToken.value.isNotEmpty && userProfile.value != null;

  Map<String, String> get imageHeaders => const {
    'User-Agent': JmcomicApiAdapter.mobileUserAgent,
    'Accept': 'image/webp,image/apng,image/*,*/*;q=0.8',
  };

  @override
  void onInit() {
    super.onInit();
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 18),
        sendTimeout: const Duration(seconds: 12),
        followRedirects: true,
        persistentConnection: true,
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: _createHttpClient,
    );
    unawaited(_initStorage());
  }

  HttpClient _createHttpClient() {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 12;
    try {
      if (Get.isRegistered<ConfigService>()) {
        final cfg = Get.find<ConfigService>();
        final useProxy = cfg[ConfigKey.USE_PROXY] as bool? ?? false;
        final proxyUrl = (cfg[ConfigKey.PROXY_URL] as String? ?? '').trim();
        if (useProxy && proxyUrl.isNotEmpty) {
          final parsed = AppProxyTunnel.parseAddress(proxyUrl);
          AppProxyTunnel(parsed.$1, parsed.$2).install(client);
        }
      }
    } catch (_) {}
    return client;
  }

  Future<void> _initStorage() async {
    try {
      await GetStorage.init(_boxName);
      _box = GetStorage(_boxName);
      avsToken.value = _box?.read<String>(_kAvs) ?? '';
      sessionHost.value = _box?.read<String>(_kSessionHost) ?? '';

      final mApi = _box?.read<String>(_kManualApiHost);
      if (mApi != null && mApi.isNotEmpty) {
        manualApiHost.value = mApi;
        activeApiHost.value = mApi;
      }
      final mImg = _box?.read<String>(_kManualImageHost);
      if (mImg != null && mImg.isNotEmpty) {
        manualImageHost.value = mImg;
        activeImageHost.value = mImg;
      }

      final profileRaw = _box?.read<String>(_kProfile);
      if (profileRaw != null && profileRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(profileRaw);
          if (decoded is Map<String, dynamic>) {
            userProfile.value = JmUserProfile.fromJson(decoded);
          }
        } catch (_) {}
      }

      final histRaw = _box?.read<List<dynamic>>(_kSearchHistory);
      if (histRaw != null) {
        searchHistory.assignAll(histRaw.map((e) => e.toString()));
      }

      final progRaw = _box?.read<String>(_kReadingProgress);
      if (progRaw != null && progRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(progRaw);
          if (decoded is Map<String, dynamic>) {
            final map = <String, JmReadingProgress>{};
            decoded.forEach((k, v) {
              if (v is Map<String, dynamic>) {
                map[k] = JmReadingProgress.fromJson(v);
              }
            });
            readingProgress.assignAll(map);
          }
        } catch (_) {}
      }

      final offRaw = _box?.read<String>(_kOfflineRecords);
      if (offRaw != null && offRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(offRaw);
          if (decoded is Map<String, dynamic>) {
            final map = <String, JmOfflineChapterRecord>{};
            decoded.forEach((k, v) {
              if (v is Map<String, dynamic>) {
                map[k] = JmOfflineChapterRecord.fromJson(v);
              }
            });
            offlineChapters.assignAll(map);
          }
        } catch (_) {}
      }

      readerVerticalMode.value = _box?.read<bool>(_kReaderVertical) ?? true;
      readerVolumeKeyTurn.value = _box?.read<bool>(_kReaderVolumeKey) ?? true;
      readerTapZonePaging.value = _box?.read<bool>(_kReaderTapZone) ?? true;
      readerShowBatteryTime.value =
          _box?.read<bool>(_kReaderShowBattery) ?? true;
      readerShowPageNumber.value = _box?.read<bool>(_kReaderShowPage) ?? true;
      readerContinuousChapterFlip.value =
          _box?.read<bool>(_kReaderContinuousFlip) ?? true;
      final savedDoubleMode =
          _box?.read<String>(_kReaderDoublePageMode) ?? 'auto';
      readerDoublePageMode.value =
          (savedDoubleMode == 'auto' ||
                  savedDoubleMode == 'always' ||
                  savedDoubleMode == 'off')
              ? savedDoubleMode
              : 'auto';
      readerRtl.value = _box?.read<bool>(_kReaderRtl) ?? false;
      readerCoverAlone.value = _box?.read<bool>(_kReaderCoverAlone) ?? true;
      readerTabletCenteredStrip.value =
          _box?.read<bool>(_kReaderTabletCenteredStrip) ?? true;
    } catch (e) {
      LogUtils.w('初始化 JMComicX 本地存储失败: $e', _tag);
    }
  }

  // ===========================================================================
  // 1. 动态域名刷新、/setting 对齐与线路/图源测速
  // ===========================================================================

  Future<void> ensureBootstrapped({bool force = false}) {
    if (_bootstrapped && !force) return Future.value();
    return _bootstrapFuture ??= _doBootstrap().whenComplete(() {
      _bootstrapFuture = null;
    });
  }

  Future<void> _doBootstrap() async {
    await refreshDomains();
    try {
      final data = await _requestJson('/setting', cacheBuster: true);
      if (data is Map) {
        final ver = _str(data, ['jm3_version', 'version', 'api_version']);
        if (ver != null && ver.isNotEmpty) {
          apiVersion.value = ver;
        }
        final imgHost = _str(data, ['img_host', 'imgHost']);
        if (imgHost != null && imgHost.isNotEmpty) {
          final norm = _normalizeHost(imgHost);
          if (!imageHosts.contains(norm)) {
            imageHosts.insert(0, norm);
          }
          if (manualImageHost.value == null) {
            activeImageHost.value = norm;
          }
        }
      }
    } catch (e) {
      LogUtils.w('JMComic /setting 同步失败，继续使用当前配置: $e', _tag);
    }
    _bootstrapped = true;
  }

  Future<List<String>> refreshDomains() async {
    final completer = Completer<List<String>>();
    int remaining = JmcomicApiAdapter.domainServerUrls.length;
    for (final url in JmcomicApiAdapter.domainServerUrls) {
      _dio
          .get<String>(
            url,
            options: Options(
              headers: const {'User-Agent': JmcomicApiAdapter.mobileUserAgent},
              responseType: ResponseType.plain,
              receiveTimeout: const Duration(seconds: 7),
            ),
          )
          .then((resp) {
            final hosts = JmcomicApiAdapter.decodeDomainServerPayload(
              resp.data ?? '',
            );
            if (hosts.isNotEmpty && !completer.isCompleted) {
              completer.complete(hosts);
            }
          })
          .catchError((_) {})
          .whenComplete(() {
            remaining--;
            if (remaining <= 0 && !completer.isCompleted) {
              completer.complete(const []);
            }
          });
    }
    final discovered = await completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => const [],
    );
    if (discovered.isNotEmpty) {
      final merged = <String>[
        ...discovered,
        ...apiHosts.where((h) => !discovered.contains(h)),
      ];
      apiHosts.assignAll(merged);
      if (manualApiHost.value == null) {
        activeApiHost.value = merged.first;
      }
    }
    return discovered;
  }

  Future<List<JmHostProbeResult>> probeAllApiHosts() async {
    final hosts = List<String>.from(apiHosts);
    final results = await Future.wait(hosts.map(_probeApiHost));
    results.sort((a, b) {
      if (a.ok != b.ok) return a.ok ? -1 : 1;
      return (a.latencyMs ?? 999999).compareTo(b.latencyMs ?? 999999);
    });
    if (manualApiHost.value == null &&
        results.isNotEmpty &&
        results.first.ok) {
      activeApiHost.value = results.first.host;
    }
    return results;
  }

  Future<JmHostProbeResult> _probeApiHost(String host) async {
    final sw = Stopwatch()..start();
    try {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final token = JmcomicApiAdapter.md5Hex(
        '$ts${JmcomicApiAdapter.appTokenSecret}',
      );
      final resp = await _dio.get<String>(
        '$host/setting?t=$ts',
        options: Options(
          headers: {
            'User-Agent': JmcomicApiAdapter.mobileUserAgent,
            'token': token,
            'tokenparam': '$ts,${apiVersion.value}',
          },
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 6),
        ),
      );
      sw.stop();
      final ok = (resp.statusCode ?? 500) < 400 &&
          (resp.data?.contains('"code":200') == true ||
              resp.data?.contains('"data"') == true);
      return JmHostProbeResult(
        host: host,
        latencyMs: ok ? sw.elapsedMilliseconds : null,
        ok: ok,
        isImageHost: false,
      );
    } catch (_) {
      sw.stop();
      return JmHostProbeResult(
        host: host,
        latencyMs: null,
        ok: false,
        isImageHost: false,
      );
    }
  }

  Future<List<JmHostProbeResult>> probeAllImageHosts() async {
    final hosts = List<String>.from(imageHosts);
    final results = await Future.wait(hosts.map(_probeImageHost));
    results.sort((a, b) {
      if (a.ok != b.ok) return a.ok ? -1 : 1;
      return (a.latencyMs ?? 999999).compareTo(b.latencyMs ?? 999999);
    });
    if (manualImageHost.value == null &&
        results.isNotEmpty &&
        results.first.ok) {
      activeImageHost.value = results.first.host;
    }
    return results;
  }

  Future<JmHostProbeResult> _probeImageHost(String host) async {
    final sw = Stopwatch()..start();
    try {
      final resp = await _dio.head<void>(
        '$host/media/albums/422866_3x4.jpg',
        options: Options(
          headers: imageHeaders,
          receiveTimeout: const Duration(seconds: 6),
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      sw.stop();
      final ok = (resp.statusCode ?? 500) < 404;
      return JmHostProbeResult(
        host: host,
        latencyMs: ok ? sw.elapsedMilliseconds : null,
        ok: ok,
        isImageHost: true,
      );
    } catch (_) {
      sw.stop();
      return JmHostProbeResult(
        host: host,
        latencyMs: null,
        ok: false,
        isImageHost: true,
      );
    }
  }

  void setManualApiHost(String? host) {
    manualApiHost.value = host;
    if (host != null && host.isNotEmpty) {
      activeApiHost.value = host;
      _box?.write(_kManualApiHost, host);
    } else {
      _box?.remove(_kManualApiHost);
    }
  }

  void setManualImageHost(String? host) {
    manualImageHost.value = host;
    if (host != null && host.isNotEmpty) {
      activeImageHost.value = host;
      _box?.write(_kManualImageHost, host);
    } else {
      _box?.remove(_kManualImageHost);
    }
  }

  // ===========================================================================
  // 2. 统一加密 API 请求引擎（GET / POST、AVS 会话亲和、自动容灾）
  // ===========================================================================

  Future<dynamic> _requestJson(
    String path, {
    String method = 'GET',
    Map<String, String> query = const {},
    Map<String, String> form = const {},
    String tokenSecret = JmcomicApiAdapter.appTokenSecret,
    bool cacheBuster = false,
    bool requireSessionAffinity = false,
    bool includeAvs = true,
  }) async {
    final candidates = <String>{
      if (requireSessionAffinity && sessionHost.value.isNotEmpty)
        sessionHost.value,
      if (manualApiHost.value != null && manualApiHost.value!.isNotEmpty)
        manualApiHost.value!,
      activeApiHost.value,
      ...apiHosts,
    }.toList(growable: false);

    Object? lastErr;
    for (final host in candidates) {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final token = JmcomicApiAdapter.md5Hex('$ts$tokenSecret');
      final tokenParam = '$ts,${apiVersion.value}';
      final q = <String, String>{
        ...query,
        if (cacheBuster && !query.containsKey('t')) 't': '$ts',
      };
      final uri = Uri.parse('$host$path').replace(
        queryParameters: q.isEmpty ? null : q,
      );

      final headers = <String, String>{
        'User-Agent': JmcomicApiAdapter.mobileUserAgent,
        'Accept': 'application/json, text/plain, */*',
        'token': token,
        'tokenparam': tokenParam,
        if (includeAvs && avsToken.value.isNotEmpty)
          'Cookie': 'AVS=${avsToken.value}',
      };

      try {
        String? rawBody;
        int statusCode = 500;

        // Android 优先走原生 Conscrypt TLS 1.3 + HTTP/2 回环桥，显著降低 VPN 下的断连与评论超时
        if (NativeHttpBridge.instance.isSupported) {
          try {
            final postHeaders = method == 'POST'
                ? <String, String>{
                    ...headers,
                    'Content-Type': 'application/x-www-form-urlencoded',
                  }
                : headers;
            final postBody = method == 'POST'
                ? form.entries
                    .map(
                      (e) =>
                          '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
                    )
                    .join('&')
                : null;
            final nativeResp = await NativeHttpBridge.instance.request(
              url: uri.toString(),
              method: method,
              headers: postHeaders,
              body: postBody,
              timeout: const Duration(seconds: 16),
            );
            if (nativeResp != null) {
              statusCode = nativeResp.statusCode;
              rawBody = nativeResp.body;
            }
          } catch (_) {
            // 原生桥异常时平滑回退到 Dio
          }
        }

        if (rawBody == null) {
          final Response<String> resp;
          if (method == 'POST') {
            resp = await _dio.post<String>(
              uri.toString(),
              data: form,
              options: Options(
                contentType: Headers.formUrlEncodedContentType,
                headers: headers,
                responseType: ResponseType.plain,
              ),
            );
          } else {
            resp = await _dio.get<String>(
              uri.toString(),
              options: Options(
                headers: headers,
                responseType: ResponseType.plain,
              ),
            );
          }
          statusCode = resp.statusCode ?? 500;
          rawBody = resp.data ?? '';
        }

        if (statusCode >= 400) {
          throw Exception('HTTP $statusCode');
        }

        final decoded = JmcomicApiAdapter.decodeApiEnvelope(rawBody, ts);

        if (manualApiHost.value == null && !requireSessionAffinity) {
          activeApiHost.value = host;
        }
        return decoded;
      } catch (e) {
        lastErr = e;
        // 业务错误（如 401 请先登录）或单节点固定会话时不盲目换节点
        final msg = e.toString();
        if (msg.contains('請先登入') ||
            msg.contains('请先登录') ||
            msg.contains('帳號') ||
            msg.contains('密碼')) {
          rethrow;
        }
        if (requireSessionAffinity && host == sessionHost.value) {
          rethrow;
        }
      }
    }
    throw lastErr ?? Exception('JMComic API 请求失败，请在右上角测速切换线路');
  }

  // ===========================================================================
  // 3. 发现 / 分类 / 排行榜 / 每周必看 / 搜索
  // ===========================================================================

  Future<List<JmPromoteSection>> fetchPromoteSections() async {
    await ensureBootstrapped();
    final data = await _requestJson(
      '/promote',
      query: {'_': '${DateTime.now().millisecondsSinceEpoch}'},
    );
    final rawList = data is List ? data : (data is Map ? [data] : const []);
    final sections = <JmPromoteSection>[];
    for (final raw in rawList) {
      if (raw is! Map) continue;
      final albums = _extractAlbums(
        raw['content'] ?? raw['list'] ?? raw['albums'],
      );
      if (albums.isEmpty) continue;
      sections.add(
        JmPromoteSection(
          id: _str(raw, ['id']) ?? '',
          title: _str(raw, ['title', 'name']) ?? '精选推荐',
          slug: _str(raw, ['slug']),
          type: _str(raw, ['type']),
          filterValue: _str(raw, ['filter_val', 'filterValue', 'filter']),
          albums: albums,
        ),
      );
    }
    return sections;
  }

  Future<List<JmAlbumSummary>> fetchCategoriesFilter({
    String category = '0',
    String order = 'mr',
    String time = 'a',
    int page = 1,
  }) async {
    await ensureBootstrapped();
    final orderParam = time == 'a' || order.contains('_')
        ? order
        : '${order}_$time';
    final data = await _requestJson(
      '/categories/filter',
      query: {
        'page': '$page',
        'order': '',
        'c': category,
        'o': orderParam,
      },
    );
    return _extractAlbums(data);
  }

  Future<JmWeekInfo> fetchWeekInfo() async {
    await ensureBootstrapped();
    final data = await _requestJson('/week');
    if (data is! Map) {
      return const JmWeekInfo(categories: [], types: []);
    }
    final cats = <JmWeekCategory>[];
    final rawCats = data['categories'] ?? data['category'];
    if (rawCats is List) {
      for (final c in rawCats) {
        if (c is! Map) continue;
        final id = _str(c, ['id']);
        if (id == null) continue;
        cats.add(
          JmWeekCategory(
            id: id,
            title: _str(c, ['title', 'name']) ?? id,
            time: _str(c, ['time']),
          ),
        );
      }
    }
    final types = <JmWeekType>[];
    final rawTypes = data['type'] ?? data['types'];
    if (rawTypes is List) {
      for (final t in rawTypes) {
        if (t is! Map) continue;
        final id = _str(t, ['id']);
        if (id == null) continue;
        types.add(JmWeekType(id: id, title: _str(t, ['title', 'name']) ?? id));
      }
    }
    return JmWeekInfo(categories: cats, types: types);
  }

  Future<List<JmAlbumSummary>> fetchWeekFilter({
    required String categoryId,
    required String typeId,
    int page = 1,
  }) async {
    await ensureBootstrapped();
    final data = await _requestJson(
      '/week/filter',
      query: {
        'page': '$page',
        'id': categoryId,
        'type': typeId,
      },
    );
    return _extractAlbums(data);
  }

  Future<({List<JmAlbumSummary> albums, String? redirectAlbumId})> search({
    required String query,
    int page = 1,
    String order = 'mr',
    String time = 'a',
    int mainTag = 0,
  }) async {
    await ensureBootstrapped();
    final q = query.trim();
    if (q.isEmpty) return (albums: const <JmAlbumSummary>[], redirectAlbumId: null);
    if (page == 1) _recordSearchHistory(q);

    final numericId = q.toUpperCase().startsWith('JM') ? q.substring(2) : q;
    if (RegExp(r'^\d{4,10}$').hasMatch(numericId)) {
      try {
        final detail = await fetchAlbumDetail(numericId);
        return (albums: [detail.toSummary()], redirectAlbumId: numericId);
      } catch (_) {}
    }

    final data = await _requestJson(
      '/search',
      query: {
        'search_query': q,
        'page': '$page',
        'o': order,
        'main_tag': '$mainTag',
        't': time,
      },
    );
    String? redirectId;
    if (data is Map) {
      redirectId = _str(data, ['redirect_aid', 'redirectAid', 'redirect_album_id']);
      if (redirectId != null && redirectId.isNotEmpty) {
        try {
          final detail = await fetchAlbumDetail(redirectId);
          return (albums: [detail.toSummary()], redirectAlbumId: redirectId);
        } catch (_) {}
      }
    }
    return (albums: _extractAlbums(data), redirectAlbumId: redirectId);
  }

  void _recordSearchHistory(String query) {
    final clean = query.trim();
    if (clean.isEmpty) return;
    searchHistory.remove(clean);
    searchHistory.insert(0, clean);
    if (searchHistory.length > 30) {
      searchHistory.removeRange(30, searchHistory.length);
    }
    _box?.write(_kSearchHistory, searchHistory.toList());
  }

  void removeSearchHistoryItem(String query) {
    searchHistory.remove(query);
    _box?.write(_kSearchHistory, searchHistory.toList());
  }

  void clearSearchHistory() {
    searchHistory.clear();
    _box?.remove(_kSearchHistory);
  }

  // ===========================================================================
  // 4. 漫画详情、章节内容、评论与互动（原站喜欢/收藏/收藏夹移动）
  // ===========================================================================

  Future<JmAlbumDetail> fetchAlbumDetail(String albumId) async {
    await ensureBootstrapped();
    final data = await _requestJson('/album', query: {'id': albumId});
    if (data is! Map) throw Exception('无法解析漫画详情');
    final id = _str(data, ['id', 'album_id', 'aid']) ?? albumId;
    final name = _str(data, ['name', 'title']) ?? 'JM$id';
    final authors = _strList(data, ['author', 'authors']);
    final tags = _strList(data, ['tags']);
    final actors = _strList(data, ['actors', 'roles']);
    final works = _strList(data, ['works']);

    final series = <JmAlbumChapter>[];
    final rawSeries = data['series'] ?? data['chapters'];
    if (rawSeries is List) {
      for (int i = 0; i < rawSeries.length; i++) {
        final s = rawSeries[i];
        if (s is! Map) continue;
        final cid = _str(s, ['id', 'chapter_id', 'photo_id']);
        if (cid == null || cid.isEmpty) continue;
        final sort = _str(s, ['sort']);
        final epName = _str(s, ['name', 'title']) ?? '';
        series.add(
          JmAlbumChapter(
            id: cid,
            sort: sort,
            title: epName.isNotEmpty
                ? epName
                : (sort != null ? '第 $sort 话' : '第 ${i + 1} 话'),
          ),
        );
      }
    }

    final related = _extractAlbums(data['related_list'] ?? data['related']);

    return JmAlbumDetail(
      id: id,
      name: name,
      description: _str(data, ['description', 'desc']) ?? '',
      authors: authors,
      imageCount: _int(data, ['total_photo', 'total_photos', 'page_count']),
      totalViews: _int(data, ['total_views', 'views']),
      likes: _int(data, ['likes', 'like_count']),
      commentTotal: _int(data, ['comment_total', 'comment_count']),
      tags: tags,
      actors: actors,
      works: works,
      isFavorite: _bool(data, ['is_favorite', 'favorite']),
      isLiked: _bool(data, ['liked', 'is_liked']),
      series: series,
      related: related,
      coverUrl: resolveAlbumCover(id, _str(data, ['image', 'cover'])),
    );
  }

  Future<JmChapterContent> fetchChapterContent(
    String chapterId, {
    required String albumId,
  }) async {
    await ensureBootstrapped();
    final data = await _requestJson('/chapter', query: {'id': chapterId});
    if (data is! Map) throw Exception('无法解析章节数据');
    final rawPages = data['images'] ?? data['page_arr'];
    final files = <String>[];
    if (rawPages is List) {
      for (final p in rawPages) {
        final s = p?.toString().trim() ?? '';
        if (s.isNotEmpty) files.add(s);
      }
    }

    int? scrambleId = _int(data, ['scramble_id', 'scrambleId']);
    String cacheSuffix = '';
    String? imgHost = _str(data, ['domain', 'img_host', 'imgHost']);

    // 若 /chapter 未携带 scramble_id，走官方 /chapter_view_template 校验真实 scramble_id
    if (scrambleId == null) {
      try {
        final tpl = await _fetchChapterTemplate(chapterId);
        if (tpl != null) {
          scrambleId = tpl.scrambleId;
          cacheSuffix = tpl.cacheSuffix;
          imgHost ??= tpl.imageHost;
        }
      } catch (_) {}
    }

    final effectiveImgHost =
        manualImageHost.value ??
        (imgHost != null && imgHost.isNotEmpty
            ? _normalizeHost(imgHost)
            : activeImageHost.value);

    return JmChapterContent(
      chapterId: chapterId,
      albumId: albumId,
      title: _str(data, ['name', 'title']) ?? '第 $chapterId 话',
      scrambleId: scrambleId ?? 220980,
      imageHost: effectiveImgHost,
      pageFileNames: files,
      cacheSuffix: cacheSuffix,
    );
  }

  Future<({int scrambleId, String imageHost, String cacheSuffix})?>
  _fetchChapterTemplate(String chapterId) async {
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final token = JmcomicApiAdapter.md5Hex(
      '$ts${JmcomicApiAdapter.chapterTokenSecret}',
    );
    final uri = Uri.parse('${activeApiHost.value}/chapter_view_template')
        .replace(
          queryParameters: {
            'id': chapterId,
            'app_img_shunt': '1',
            'mode': 'vertical',
            'page': '0',
            'express': 'off',
            'v': '$ts',
          },
        );
    final resp = await _dio.get<String>(
      uri.toString(),
      options: Options(
        headers: {
          'User-Agent': JmcomicApiAdapter.mobileUserAgent,
          'token': token,
          'tokenparam': '$ts,${apiVersion.value}',
        },
        responseType: ResponseType.plain,
      ),
    );
    final html = resp.data ?? '';
    final sid = int.tryParse(
      RegExp(r'\bscramble_id\s*=\s*(\d+)').firstMatch(html)?.group(1) ?? '',
    );
    if (sid == null) return null;
    final host =
        RegExp(r'"imghost"\s*:\s*"([^"]+)"').firstMatch(html)?.group(1) ?? '';
    final cache =
        RegExp(r'"cache"\s*:\s*"([^"]*)"').firstMatch(html)?.group(1) ?? '';
    return (
      scrambleId: sid,
      imageHost: host.replaceAll(r'\/', '/'),
      cacheSuffix: cache,
    );
  }

  String buildPageUrl(
    JmChapterContent chapter,
    String fileName, {
    String? overrideHost,
  }) {
    final host = _normalizeHost(overrideHost ?? chapter.imageHost);
    final cleanFile = fileName.replaceFirst(RegExp(r'^/+'), '');
    final suffix = chapter.cacheSuffix;
    return '$host/media/photos/${chapter.chapterId}/$cleanFile$suffix';
  }

  /// 获取某页的备用图床候选 URL（主图床失败时自动故障转移）
  List<String> candidatePageUrls(JmChapterContent chapter, String fileName) {
    final hosts = <String>{
      _normalizeHost(chapter.imageHost),
      _normalizeHost(activeImageHost.value),
      ...imageHosts.map(_normalizeHost),
    }.toList(growable: false);
    return hosts
        .map((h) => buildPageUrl(chapter, fileName, overrideHost: h))
        .toList(growable: false);
  }

  Future<JmCommentPage> fetchAlbumCommentsPage(
    String albumId, {
    int page = 1,
    int? expectedTotal,
  }) async {
    await ensureBootstrapped();
    final cleanId = albumId
        .trim()
        .replaceFirst(RegExp(r'^jm', caseSensitive: false), '');
    final queries = <Map<String, String>>[
      {'aid': cleanId, 'mode': 'manhua', 'page': '$page'},
      {'aid': cleanId, 'mode': 'all', 'page': '$page'},
      {'aid': cleanId, 'page': '$page'},
    ];

    Object? lastErr;
    JmCommentPage? bestEmpty;
    for (int i = 0; i < queries.length; i++) {
      try {
        // 公开评论读接口不携带可能过期/跨节点的 AVS Cookie，避免被边缘节点误判会话异常
        final data = await _requestJson(
          '/forum',
          query: queries[i],
          includeAvs: false,
        );
        final parsed = parseCommentPage(
          data,
          imageHost: activeImageHost.value,
          page: page,
        );
        if (parsed.items.isNotEmpty) return parsed;
        bestEmpty ??= parsed;
        // 若预期本子存在评论但 mode=manhua 第 1 页为空，继续尝试 mode=all / 无 mode 兜底
        final serverSaysHas =
            (parsed.total ?? expectedTotal ?? 0) > 0 && page == 1;
        if (!serverSaysHas) return parsed;
      } catch (e) {
        lastErr = e;
      }
    }
    if (bestEmpty != null) return bestEmpty;
    throw lastErr ?? Exception('加载评论失败，请重试或切换线路');
  }

  Future<List<JmCommentItem>> fetchAlbumComments(
    String albumId, {
    int page = 1,
  }) async {
    final res = await fetchAlbumCommentsPage(albumId, page: page);
    return res.items;
  }

  Future<String> postComment(
    String albumId,
    String content, {
    String? replyCommentId,
  }) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号后再发表评论');
    final data = await _requestJson(
      '/comment',
      method: 'POST',
      requireSessionAffinity: true,
      form: {
        'aid': albumId,
        'comment': content.trim(),
        'status': '',
        if (replyCommentId != null && replyCommentId.isNotEmpty)
          'comment_id': replyCommentId,
      },
    );
    if (data is Map) {
      return _str(data, ['msg', 'message']) ?? '评论已提交';
    }
    return '评论已提交';
  }

  Future<String> likeAlbum(String albumId) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号后再进行原站喜欢');
    final data = await _requestJson(
      '/like',
      method: 'POST',
      requireSessionAffinity: true,
      form: {'id': albumId},
    );
    if (data is Map) {
      return _str(data, ['msg', 'message']) ?? '操作成功';
    }
    return '操作成功';
  }

  Future<String> toggleNativeFavorite(String albumId) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号后再使用原站收藏');
    final data = await _requestJson(
      '/favorite',
      method: 'POST',
      requireSessionAffinity: true,
      form: {'aid': albumId},
    );
    if (data is Map) {
      return _str(data, ['msg', 'message']) ?? '已更新原站收藏';
    }
    return '已更新原站收藏';
  }

  Future<String> moveFavoritesToFolder(
    List<String> albumIds,
    String folderId,
  ) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号');
    final data = await _requestJson(
      '/favorite_folder',
      method: 'POST',
      requireSessionAffinity: true,
      form: {
        'type': 'move',
        'folder_id': folderId,
        'aid': albumIds.join(','),
      },
    );
    if (data is Map) {
      return _str(data, ['msg', 'message']) ?? '已移动收藏夹';
    }
    return '已移动收藏夹';
  }

  // ===========================================================================
  // 5. JM 账号登录、原站收藏、观看历史、每日签到
  // ===========================================================================

  Future<JmUserProfile> login(String username, String password) async {
    await ensureBootstrapped();
    final candidates = <String>{
      if (manualApiHost.value != null && manualApiHost.value!.isNotEmpty)
        manualApiHost.value!,
      activeApiHost.value,
      ...apiHosts,
    }.toList(growable: false);

    Object? lastErr;
    for (final host in candidates) {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final token = JmcomicApiAdapter.md5Hex(
        '$ts${JmcomicApiAdapter.appTokenSecret}',
      );
      try {
        final resp = await _dio.post<String>(
          '$host/login',
          data: {'username': username.trim(), 'password': password},
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            headers: {
              'User-Agent': JmcomicApiAdapter.mobileUserAgent,
              'Accept': 'application/json, text/plain, */*',
              'token': token,
              'tokenparam': '$ts,${apiVersion.value}',
            },
            responseType: ResponseType.plain,
          ),
        );
        final decoded = JmcomicApiAdapter.decodeApiEnvelope(
          resp.data ?? '',
          ts,
        );
        if (decoded is! Map) throw Exception('登录响应格式异常');

        String avs = _str(decoded, ['s', 'AVS', 'avs']) ?? '';
        if (avs.isEmpty) {
          final setCookies = resp.headers['set-cookie'] ?? const [];
          for (final line in setCookies) {
            final m = RegExp(r'AVS=([^;\s]+)').firstMatch(line);
            if (m != null) {
              avs = m.group(1)!;
              break;
            }
          }
        }
        if (avs.isEmpty) throw Exception('登录未返回有效会话凭证');

        final profile = JmUserProfile(
          uid: _int(decoded, ['uid', 'id', 'user_id']),
          username:
              _str(decoded, ['username', 'user_name', 'name']) ?? username.trim(),
          email: _str(decoded, ['email']),
          level: _int(decoded, ['level']),
          levelName: _str(decoded, ['level_name', 'levelName']),
          currentExp: _int(decoded, ['exp', 'currentLevelExp']),
          nextExp: _int(decoded, ['nextLevelExp', 'next_level_exp']),
          favCount: _int(decoded, ['album_favorites', 'favorite_count']),
          maxFavCount: _int(decoded, ['album_favorites_max', 'max_favorite_count']),
          coin: _int(decoded, ['coin', 'jcoin', 'j_coin']),
        );

        avsToken.value = avs;
        sessionHost.value = host;
        userProfile.value = profile;
        _box?.write(_kAvs, avs);
        _box?.write(_kSessionHost, host);
        _box?.write(_kProfile, jsonEncode(profile.toJson()));
        return profile;
      } catch (e) {
        lastErr = e;
        final msg = e.toString();
        if (msg.contains('密碼') ||
            msg.contains('密码') ||
            msg.contains('帳號') ||
            msg.contains('账号') ||
            msg.contains('不存在')) {
          rethrow;
        }
      }
    }
    throw lastErr ?? Exception('登录失败，请检查账号密码或网络线路');
  }

  void logout() {
    avsToken.value = '';
    sessionHost.value = '';
    userProfile.value = null;
    _box?.remove(_kAvs);
    _box?.remove(_kSessionHost);
    _box?.remove(_kProfile);
  }

  Future<JmFavoritePage> fetchNativeFavorites({
    int page = 1,
    String order = 'mr',
    String folderId = '0',
  }) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号');
    final data = await _requestJson(
      '/favorite',
      requireSessionAffinity: true,
      query: {'page': '$page', 'o': order, 'folder_id': folderId},
    );
    if (data is! Map) {
      return const JmFavoritePage(albums: [], folders: []);
    }
    final folders = <JmFavoriteFolder>[
      const JmFavoriteFolder(id: '0', name: '全部收藏'),
    ];
    final rawFolders = data['folder_list'] ?? data['folders'] ?? data['folder'];
    if (rawFolders is List) {
      for (final f in rawFolders) {
        if (f is! Map) continue;
        final fid = _str(f, ['FID', 'fid', 'id', '0']);
        final fname = _str(f, ['name', 'title', '2']);
        if (fid != null && fid.isNotEmpty && fid != '0') {
          folders.add(JmFavoriteFolder(id: fid, name: fname ?? '收藏夹 $fid'));
        }
      }
    }
    return JmFavoritePage(
      total: _int(data, ['total']),
      albums: _extractAlbums(data),
      folders: folders,
    );
  }

  Future<List<JmAlbumSummary>> fetchWatchHistory({int page = 1}) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号');
    final data = await _requestJson(
      '/watch_list',
      requireSessionAffinity: true,
      query: {'page': '$page'},
    );
    return _extractAlbums(data);
  }

  Future<void> deleteWatchHistory(String albumId) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号');
    await _requestJson(
      '/watch_list',
      method: 'POST',
      requireSessionAffinity: true,
      form: {'id': albumId},
    );
  }

  Future<JmDailyCheckInfo> fetchDailyInfo() async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号');
    final uid = userProfile.value?.uid;
    if (uid == null) throw Exception('缺少账号 UID，请重新登录');
    final data = await _requestJson(
      '/daily',
      requireSessionAffinity: true,
      query: {'user_id': '$uid'},
    );
    if (data is! Map) {
      return const JmDailyCheckInfo(eventName: '每日签到');
    }
    return JmDailyCheckInfo(
      dailyId: _str(data, ['daily_id', 'dailyId']),
      eventName: _str(data, ['event_name', 'eventName']) ?? '每日签到',
      progressText: _str(data, ['currentProgress', 'current_progress']) ?? '',
      threeDaysCoin: _int(data, ['three_days_coin', 'threeDaysCoin']),
      sevenDaysCoin: _int(data, ['seven_days_coin', 'sevenDaysCoin']),
    );
  }

  Future<String> performDailyCheck(String dailyId) async {
    if (!isLoggedIn) throw Exception('请先登录 JM 账号');
    final uid = userProfile.value?.uid;
    if (uid == null) throw Exception('缺少账号 UID，请重新登录');
    final data = await _requestJson(
      '/daily_chk',
      method: 'POST',
      requireSessionAffinity: true,
      form: {'user_id': '$uid', 'daily_id': dailyId},
    );
    if (data is Map) {
      return _str(data, ['msg', 'message']) ?? '签到成功';
    }
    return '签到成功';
  }

  // ===========================================================================
  // 6. 本地阅读进度、阅读偏好与离线下载管理
  // ===========================================================================

  void saveReadingProgress(JmReadingProgress progress) {
    readingProgress[progress.albumId] = progress;
    final map = readingProgress.map((k, v) => MapEntry(k, v.toJson()));
    _box?.write(_kReadingProgress, jsonEncode(map));
  }

  void setReaderVerticalMode(bool vertical) {
    readerVerticalMode.value = vertical;
    _box?.write(_kReaderVertical, vertical);
  }

  void setReaderVolumeKeyTurn(bool enabled) {
    readerVolumeKeyTurn.value = enabled;
    _box?.write(_kReaderVolumeKey, enabled);
  }

  void setReaderTapZonePaging(bool enabled) {
    readerTapZonePaging.value = enabled;
    _box?.write(_kReaderTapZone, enabled);
  }

  void setReaderShowBatteryTime(bool enabled) {
    readerShowBatteryTime.value = enabled;
    _box?.write(_kReaderShowBattery, enabled);
  }

  void setReaderShowPageNumber(bool enabled) {
    readerShowPageNumber.value = enabled;
    _box?.write(_kReaderShowPage, enabled);
  }

  void setReaderContinuousChapterFlip(bool enabled) {
    readerContinuousChapterFlip.value = enabled;
    _box?.write(_kReaderContinuousFlip, enabled);
  }

  void setReaderDoublePageMode(String mode) {
    final normalized = (mode == 'auto' || mode == 'always' || mode == 'off')
        ? mode
        : 'auto';
    readerDoublePageMode.value = normalized;
    _box?.write(_kReaderDoublePageMode, normalized);
  }

  void setReaderRtl(bool rtl) {
    readerRtl.value = rtl;
    _box?.write(_kReaderRtl, rtl);
  }

  void setReaderCoverAlone(bool coverAlone) {
    readerCoverAlone.value = coverAlone;
    _box?.write(_kReaderCoverAlone, coverAlone);
  }

  void setReaderTabletCenteredStrip(bool centered) {
    readerTabletCenteredStrip.value = centered;
    _box?.write(_kReaderTabletCenteredStrip, centered);
  }

  Future<JmOfflineChapterRecord> downloadChapterOffline({
    required JmAlbumDetail album,
    required JmChapterContent chapter,
  }) async {
    final key = '${album.id}:${chapter.chapterId}';
    if (downloadProgress.containsKey(key)) {
      throw Exception('该章节正在缓存中');
    }

    final supportDir = await getApplicationSupportDirectory();
    final targetDir = Directory(
      '${supportDir.path}/jmcomic_offline/${album.id}/${chapter.chapterId}',
    );
    if (!targetDir.existsSync()) {
      targetDir.createSync(recursive: true);
    }

    final total = chapter.pageFileNames.length;
    if (total == 0) throw Exception('章节无图片可缓存');

    downloadProgress[key] = 0.01;
    final savedFiles = List<String>.filled(total, '');
    final stripsList = List<int>.filled(total, 0);
    int completed = 0;

    try {
      // 3 并发下载图片并带图床自动容灾
      const concurrency = 3;
      int nextIndex = 0;
      Future<void> worker() async {
        while (true) {
          final idx = nextIndex++;
          if (idx >= total) break;
          final fileName = chapter.pageFileNames[idx];
          final candidates = candidatePageUrls(chapter, fileName);
          List<int>? bytes;
          for (final url in candidates) {
            try {
              final resp = await _dio.get<List<int>>(
                url,
                options: Options(
                  headers: imageHeaders,
                  responseType: ResponseType.bytes,
                  receiveTimeout: const Duration(seconds: 20),
                ),
              );
              if ((resp.statusCode ?? 500) < 400 &&
                  resp.data != null &&
                  resp.data!.isNotEmpty) {
                bytes = resp.data;
                break;
              }
            } catch (_) {}
          }
          if (bytes == null) {
            throw Exception('第 ${idx + 1} 页下载失败');
          }
          final ext = fileName.contains('.') ? fileName.split('.').last : 'webp';
          final filePath =
              '${targetDir.path}/${(idx + 1).toString().padLeft(5, '0')}.$ext';
          await File(filePath).writeAsBytes(bytes, flush: true);
          savedFiles[idx] = filePath;
          stripsList[idx] = JmcomicAdapter.computeStripCount(
            aid: int.tryParse(chapter.chapterId) ?? 0,
            pageId: fileName.split('.').first,
            scrambleId: chapter.scrambleId,
            imageUrl: fileName,
            hasScrambleClass: true,
          );
          completed++;
          downloadProgress[key] = completed / total;
        }
      }

      await Future.wait(List.generate(concurrency, (_) => worker()));

      final record = JmOfflineChapterRecord(
        albumId: album.id,
        albumTitle: album.name,
        coverUrl: album.coverUrl,
        chapterId: chapter.chapterId,
        chapterTitle: chapter.title,
        dirPath: targetDir.path,
        filePaths: savedFiles,
        stripsCounts: stripsList,
        savedAt: DateTime.now().millisecondsSinceEpoch,
      );
      offlineChapters[key] = record;
      _persistOfflineRecords();
      return record;
    } finally {
      downloadProgress.remove(key);
    }
  }

  Future<void> deleteOfflineChapter(String key) async {
    final rec = offlineChapters.remove(key);
    if (rec != null) {
      try {
        final dir = Directory(rec.dirPath);
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
      _persistOfflineRecords();
    }
  }

  void _persistOfflineRecords() {
    final map = offlineChapters.map((k, v) => MapEntry(k, v.toJson()));
    _box?.write(_kOfflineRecords, jsonEncode(map));
  }

  // ===========================================================================
  // 内部数据映射辅助
  // ===========================================================================

  String resolveAlbumCover(String albumId, String? rawImage) {
    final host = _normalizeHost(activeImageHost.value);
    final raw = rawImage?.trim() ?? '';
    if (raw.isEmpty) return '$host/media/albums/${albumId}_3x4.jpg';
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    if (raw.startsWith('//')) return 'https:$raw';
    if (raw.startsWith('/')) return '$host$raw';
    if (raw.contains('/')) return '$host/${raw.replaceFirst(RegExp(r'^/+'), '')}';
    final fileName = raw.contains('.')
        ? raw
        : (raw.toLowerCase().endsWith('_3x4') ? '$raw.jpg' : '${raw}_3x4.jpg');
    return '$host/media/albums/$fileName';
  }

  List<JmAlbumSummary> _extractAlbums(dynamic data) {
    final rawList = <dynamic>[];
    if (data is List) {
      rawList.addAll(data);
    } else if (data is Map) {
      for (final key in const ['content', 'list', 'data', 'albums', 'photos']) {
        if (data[key] is List) {
          rawList.addAll(data[key] as List);
          break;
        }
      }
    }
    final seen = <String>{};
    final out = <JmAlbumSummary>[];
    for (final raw in rawList) {
      if (raw is! Map) continue;
      final id = _str(raw, ['id', 'album_id', 'aid', 'photo_id']) ?? '';
      if (id.isEmpty || !seen.add(id)) continue;
      final name = _str(raw, ['name', 'title']) ?? 'JM$id';
      final authors = _strList(raw, ['author', 'authors']);
      final cat = raw['category'];
      final catName = cat is Map
          ? _str(cat, ['title', 'name'])
          : _str(raw, ['category_name']);
      out.add(
        JmAlbumSummary(
          id: id,
          name: name,
          author: authors.isNotEmpty ? authors.join(', ') : null,
          imageCount: _int(raw, ['total_photo', 'total_photos', 'page_count']),
          coverUrl: resolveAlbumCover(
            id,
            _str(raw, ['image', 'cover', 'photo', 'thumb']),
          ),
          categoryName: catName,
        ),
      );
    }
    return out;
  }

  /// 解析 JMComic `/forum` 评论分页载荷（支持 Map/List、HTML 清洗、昵称/头像/等级/剧透与楼中楼回复）
  static JmCommentPage parseCommentPage(
    dynamic data, {
    required String imageHost,
    int page = 1,
  }) {
    final normHost = _normalizeHost(imageHost);
    List<dynamic>? rawList;
    int? total;
    if (data is List) {
      rawList = data;
    } else if (data is Map) {
      total = _int(data, ['total', 'count', 'comment_total']);
      for (final key in const ['list', 'comments', 'content', 'data']) {
        final candidate = data[key];
        if (candidate is List) {
          rawList = candidate;
          if (candidate.isNotEmpty) break;
        }
      }
    }
    if (rawList == null) {
      return JmCommentPage(items: const [], total: total, page: page);
    }
    final items = rawList
        .whereType<Map>()
        .map((m) => parseCommentMap(m, imageHost: normHost))
        .where((c) => c.content.isNotEmpty || c.imageUrls.isNotEmpty)
        .toList(growable: false);
    final hasMore = total != null
        ? (page * 10 < total && items.isNotEmpty)
        : items.length >= 10;
    return JmCommentPage(
      items: items,
      total: total,
      page: page,
      hasMore: hasMore,
    );
  }

  /// 清洗 JMComic 评论 HTML（去除 `<div style='...'>` 壳、将 `<br>`/`<div>` 转为换行、提取表情图片）
  static ({String text, List<String> imageUrls}) parseCommentContentHtml(
    String rawHtml, {
    required String imageHost,
  }) {
    if (rawHtml.trim().isEmpty) {
      return (text: '', imageUrls: const []);
    }
    final normHost = _normalizeHost(imageHost);
    final pre = rawHtml
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</(?:p|div|li)>', caseSensitive: false), '\n');
    final fragment = html_parser.parseFragment(pre);
    final imgs = <String>[];
    final seenImgs = <String>{};
    for (final img in fragment.querySelectorAll('img')) {
      final rawSrc =
          (img.attributes['src'] ?? img.attributes['data-src'] ?? '').trim();
      if (rawSrc.isEmpty || rawSrc.startsWith('data:')) continue;
      final resolved = rawSrc.startsWith('http://') ||
              rawSrc.startsWith('https://')
          ? rawSrc
          : (rawSrc.startsWith('//')
                ? 'https://${rawSrc.replaceFirst(RegExp(r'^/+'), '')}'
                : '$normHost/${rawSrc.replaceFirst(RegExp(r'^/+'), '')}');
      if (seenImgs.add(resolved)) imgs.add(resolved);
    }
    final decoded = (fragment.text ?? '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(RegExp(r'[ \t]+\n'), '\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return (text: decoded, imageUrls: imgs);
  }

  static JmCommentItem parseCommentMap(
    Map raw, {
    required String imageHost,
  }) {
    final normHost = _normalizeHost(imageHost);
    final rawReplies = raw['replys'] ?? raw['replies'];
    final replies = rawReplies is List
        ? rawReplies
              .whereType<Map>()
              .map((r) => parseCommentMap(r, imageHost: normHost))
              .where((c) => c.content.isNotEmpty || c.imageUrls.isNotEmpty)
              .toList(growable: false)
        : const <JmCommentItem>[];

    final exp = raw['expinfo'];
    final level = exp is Map ? _int(exp, ['level']) : null;
    final levelName = exp is Map
        ? _str(exp, ['level_name', 'levelName'])
        : null;

    String? avatarUrl;
    final photo = _str(raw, ['photo', 'avatar']);
    if (photo != null &&
        photo.isNotEmpty &&
        !photo.toLowerCase().startsWith('nopic')) {
      if (photo.startsWith('http://') || photo.startsWith('https://')) {
        avatarUrl = photo;
      } else if (photo.startsWith('//')) {
        avatarUrl = 'https://${photo.replaceFirst(RegExp(r'^/+'), '')}';
      } else if (photo.startsWith('/')) {
        avatarUrl = '$normHost$photo';
      } else {
        avatarUrl = '$normHost/media/users/$photo';
      }
    }

    final parsedBody = parseCommentContentHtml(
      _str(raw, ['content', 'comment']) ?? '',
      imageHost: normHost,
    );

    final spoilerRaw = _str(raw, ['spoiler']);
    final isSpoiler =
        spoilerRaw == '2' ||
        spoilerRaw?.toLowerCase() == 'true' ||
        raw['spoiler'] == true;

    return JmCommentItem(
      id: _str(raw, ['id', 'comment_id', 'CID']) ?? '',
      userId: _str(raw, ['uid', 'user_id', 'UID']),
      username:
          _str(raw, ['nickname', 'username', 'user_name', 'name']) ?? '匿名',
      avatarUrl: avatarUrl,
      level: level,
      levelName: levelName,
      content: parsedBody.text,
      imageUrls: parsedBody.imageUrls,
      createdAt: _str(raw, ['addtime', 'created_at', 'time']) ?? '',
      likes: _int(raw, ['likes', 'like']) ?? 0,
      isSpoiler: isSpoiler,
      replies: replies,
    );
  }

  static String _normalizeHost(String raw) {
    var s = raw.trim();
    if (s.endsWith('/')) s = s.substring(0, s.length - 1);
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    return s;
  }

  static String? _str(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
      if (v is num) return v.toString();
    }
    return null;
  }

  static int? _int(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) {
        final p = int.tryParse(v.trim());
        if (p != null) return p;
      }
    }
    return null;
  }

  static bool _bool(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is bool) return v;
      if (v is num) return v != 0;
      if (v is String) {
        final l = v.trim().toLowerCase();
        if (l == 'true' || l == '1' || l == 'yes') return true;
      }
    }
    return false;
  }

  static List<String> _strList(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is List) {
        final list = v
            .map((e) => e?.toString().trim() ?? '')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
        if (list.isNotEmpty) return list;
      } else if (v is String && v.trim().isNotEmpty) {
        return [v.trim()];
      }
    }
    return const [];
  }
}
