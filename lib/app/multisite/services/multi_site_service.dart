import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:get/get.dart';
import 'package:i_iwara/app/multisite/adapters/hp_gallery_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/hp_video_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/jmcomic_api_adapter.dart';
import 'package:i_iwara/app/multisite/adapters/manga_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/photo_adapters.dart';
import 'package:i_iwara/app/multisite/adapters/site_adapter.dart';
import 'package:i_iwara/app/multisite/adapters/video_adapters.dart';
import 'package:i_iwara/app/multisite/models/site_models.dart';
import 'package:i_iwara/app/multisite/services/multisite_hls_proxy.dart';
import 'package:i_iwara/app/multisite/services/native_http_bridge.dart';
import 'package:i_iwara/app/multisite/services/site_http_client.dart';

/// 全局多站点调度服务：管理全部 29 个扩展站点适配器、镜像切换、自定义站点顺序与标签跳转
class MultiSiteService extends GetxService {
  static MultiSiteService get to => Get.find<MultiSiteService>();
  static const String _orderKeyPrefix = 'site_order_';

  final SiteHttpClient http = SiteHttpClient();
  late final Map<AppSiteId, MultiSiteAdapter> _adapters;
  final Map<SiteCategory, List<AppSiteId>> _customOrders = {};

  /// 当前在多站壳层中选中的站点（默认 Rule34Video）
  final Rx<AppSiteId> activeMultiSite = AppSiteId.rule34video.obs;

  /// 镜像或凭证刷新版本号，触发界面主动重新拉取
  final RxInt reloadNonce = 0.obs;

  /// 站点自定义排序版本号，触发切换面板实时刷新
  final RxInt siteOrderVersion = 0.obs;

  /// 详情页/单图页点击标签后触发站内搜索的轻量事件通道
  final Rxn<({AppSiteId siteId, String query, int nonce})> pendingTagSearch =
      Rxn<({AppSiteId siteId, String query, int nonce})>();
  int _tagSearchSeq = 0;

  @override
  void onInit() {
    super.onInit();
    http.initStorage().then((_) => _loadSavedOrders());
    // 提前绑定多站点本机 HLS 极速代理与 Android Conscrypt HTTP/2 网络/图片加速桥（纯本地回环，零流量消耗）
    unawaited(MultiSiteHlsProxy.instance.ensureStarted().catchError((_) {}));
    unawaited(NativeHttpBridge.instance.ensureStarted().catchError((_) => null));
    _adapters = <AppSiteId, MultiSiteAdapter>{
      // ==================== 视频 (13 个多站 + 原生 Iwara/Hanime1 = 15) ====================
      AppSiteId.rule34video: Rule34VideoAdapter(http: http),
      AppSiteId.missav: MissavAdapter(http: http),
      AppSiteId.jable: JableAdapter(http: http),
      AppSiteId.rouvideo: RouVideoAdapter(http: http),
      AppSiteId.pornhub: PornhubAdapter(http: http),
      AppSiteId.hentaihaven: HentaiHavenAdapter(http: http),
      AppSiteId.av123: Av123Adapter(http: http),
      AppSiteId.supjav: SupJavAdapter(http: http),
      AppSiteId.xhamster: XHamsterAdapter(http: http),
      AppSiteId.spankbang: SpankBangAdapter(http: http),
      AppSiteId.thumbzilla: ThumbzillaAdapter(http: http),
      AppSiteId.koreanbj: KoreanBjAdapter(http: http),
      AppSiteId.camwhoresbay: CamwhoresBayAdapter(http: http),

      // ==================== 漫画 / 二次元单图 (9) ====================
      AppSiteId.ehentai: EhAdapter(siteId: AppSiteId.ehentai, http: http),
      AppSiteId.exhentai: EhAdapter(siteId: AppSiteId.exhentai, http: http),
      AppSiteId.nhentai: NhentaiAdapter(http: http),
      AppSiteId.hitomi: HitomiAdapter(http: http),
      AppSiteId.wnacg: WnacgAdapter(http: http),
      AppSiteId.jmcomic: JmcomicApiAdapter(http: http),
      AppSiteId.pica: PicaAdapter(http: http),
      AppSiteId.yandere: YandereAdapter(http: http),
      AppSiteId.gelbooru: GelbooruAdapter(http: http),

      // ==================== 写真 (7) ====================
      AppSiteId.fourkhd: FourKhdAdapter(http: http),
      AppSiteId.everia: WordPressPhotoAdapter(
        siteId: AppSiteId.everia,
        http: http,
        profile: WordPressPhotoProfile.everia,
      ),
      AppSiteId.fourkup: WordPressPhotoAdapter(
        siteId: AppSiteId.fourkup,
        http: http,
        profile: WordPressPhotoProfile.fourkup,
      ),
      AppSiteId.galleryepic: GalleryEpicAdapter(http: http),
      AppSiteId.cosplaytele: WordPressRestPhotoAdapter(
        siteId: AppSiteId.cosplaytele,
        http: http,
        config: WordPressRestPhotoConfig.cosplaytele,
      ),
      AppSiteId.nudecosplay: WordPressRestPhotoAdapter(
        siteId: AppSiteId.nudecosplay,
        http: http,
        config: WordPressRestPhotoConfig.nudecosplay,
      ),
      AppSiteId.pornpics: PornPicsAdapter(http: http),
    };
  }

  /// 纯函数：合并已持久化的自定义顺序与默认列表，自动剔除失效项并追加新增站点
  static List<AppSiteId> mergeOrderedIds(
    List<AppSiteId> defaults,
    List<String>? savedKeys,
  ) {
    if (savedKeys == null || savedKeys.isEmpty) {
      return List<AppSiteId>.from(defaults);
    }
    final allowed = defaults.toSet();
    final byKey = {for (final id in defaults) id.key: id};
    final out = <AppSiteId>[];
    final seen = <AppSiteId>{};
    for (final raw in savedKeys) {
      final id = byKey[raw.trim().toLowerCase()];
      if (id != null && allowed.contains(id) && seen.add(id)) {
        out.add(id);
      }
    }
    for (final id in defaults) {
      if (seen.add(id)) {
        // 新增的 Iwara.ai 在老用户已有自定义排序时默认紧贴 Hanime1 后面插入
        if (id == AppSiteId.iwaraAi) {
          final hanimeIdx = out.indexOf(AppSiteId.hanime1);
          if (hanimeIdx >= 0) {
            out.insert(hanimeIdx + 1, id);
            continue;
          }
        }
        out.add(id);
      }
    }
    return out;
  }

  void _loadSavedOrders() {
    for (final cat in SiteCategory.values) {
      final raw = http.readPref<List<dynamic>>('$_orderKeyPrefix${cat.value}');
      if (raw != null && raw.isNotEmpty) {
        final defaults = SiteCatalog.ofCategory(cat).map((e) => e.id).toList();
        _customOrders[cat] = mergeOrderedIds(
          defaults,
          raw.map((e) => e.toString()).toList(),
        );
      }
    }
    siteOrderVersion.value++;
  }

  /// 按用户自定义顺序返回某分类下的全部站点
  List<SiteDefinition> orderedSitesForCategory(SiteCategory category) {
    final defaults = SiteCatalog.ofCategory(category).map((e) => e.id).toList();
    final saved = _customOrders[category];
    final orderedIds = saved != null
        ? mergeOrderedIds(defaults, saved.map((e) => e.key).toList())
        : defaults;
    return orderedIds.map(SiteCatalog.byId).toList(growable: false);
  }

  /// 拖拽排序（适配 Flutter ReorderableListView 的 oldIndex/newIndex 约定）
  Future<void> reorderSite(
    SiteCategory category,
    int oldIndex,
    int newIndex,
  ) async {
    final list = orderedSitesForCategory(category).map((e) => e.id).toList();
    if (oldIndex < 0 || oldIndex >= list.length) return;
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) targetIndex -= 1;
    targetIndex = targetIndex.clamp(0, list.length - 1);
    if (oldIndex == targetIndex) return;

    final moved = list.removeAt(oldIndex);
    list.insert(targetIndex, moved);
    await _saveCategoryOrder(category, list);
  }

  /// 直接移动到指定下标（用于置顶 / 上移 / 下移快捷操作）
  Future<void> moveSiteToIndex(
    SiteCategory category,
    int fromIndex,
    int toIndex,
  ) async {
    final list = orderedSitesForCategory(category).map((e) => e.id).toList();
    if (fromIndex < 0 || fromIndex >= list.length) return;
    final clamped = toIndex.clamp(0, list.length - 1);
    if (fromIndex == clamped) return;

    final moved = list.removeAt(fromIndex);
    list.insert(clamped, moved);
    await _saveCategoryOrder(category, list);
  }

  Future<void> _saveCategoryOrder(
    SiteCategory category,
    List<AppSiteId> ids,
  ) async {
    _customOrders[category] = List<AppSiteId>.from(ids);
    siteOrderVersion.value++;
    await http.writePref(
      '$_orderKeyPrefix${category.value}',
      ids.map((e) => e.key).toList(),
    );
  }

  /// 恢复所有分类的默认站点顺序
  Future<void> resetSiteOrder() async {
    _customOrders.clear();
    siteOrderVersion.value++;
    for (final cat in SiteCategory.values) {
      await http.removePref('$_orderKeyPrefix${cat.value}');
    }
  }

  MultiSiteAdapter adapterFor(AppSiteId siteId) {
    final adapter = _adapters[siteId];
    if (adapter == null) {
      throw StateError('站点 ${siteId.key} 未注册多站适配器');
    }
    return adapter;
  }

  void selectSite(AppSiteId siteId) {
    if (!siteId.isMultiSite) return;
    if (activeMultiSite.value != siteId) {
      // 跨站切换时若图片内存缓存超过 60MB，及时释放旧站点位图，降低内存占用与卡顿
      try {
        final cache = PaintingBinding.instance.imageCache;
        if (cache.currentSizeBytes > (60 << 20)) {
          cache.clear();
        }
      } catch (_) {}
      activeMultiSite.value = siteId;
      http.preconnect(http.activeBaseUrl(siteId));
    }
  }

  /// 跳转到指定站点的搜索页并立刻按标签/关键词搜索
  void requestTagSearch(AppSiteId siteId, String query) {
    final q = query.trim();
    if (!siteId.isMultiSite || q.isEmpty) return;
    selectSite(siteId);
    pendingTagSearch.value = (
      siteId: siteId,
      query: q,
      nonce: ++_tagSearchSeq,
    );
  }

  Future<void> switchMirror(AppSiteId siteId, String mirrorUrl) async {
    await http.setActiveMirror(siteId, mirrorUrl);
    reloadNonce.value++;
  }

  void triggerReload() {
    reloadNonce.value++;
  }
}
