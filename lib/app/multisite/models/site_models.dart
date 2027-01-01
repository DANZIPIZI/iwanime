import 'package:material_ui/material_ui.dart';

/// 站点大分类（与站点切换面板分组一一对应）
enum SiteCategory {
  video('video', '视频', Icons.play_circle_outline_rounded),
  manga('manga', '漫画', Icons.menu_book_rounded),
  photo('photo', '写真', Icons.photo_library_outlined);

  const SiteCategory(this.value, this.label, this.icon);
  final String value;
  final String label;
  final IconData icon;
}

/// 全部 32 个内置站点 ID（覆盖视频 / 漫画 / 写真三大区；原生 Iwara、Iwara.ai 与 Hanime1 保持零改动）
enum AppSiteId {
  // 视频 (16 = 3 原生 + 13 扩展)
  rule34video('r34v', SiteCategory.video),
  hanime1('hanime', SiteCategory.video),
  iwaraAi('iwara_ai', SiteCategory.video),
  iwara('iwara', SiteCategory.video),
  missav('missav', SiteCategory.video),
  jable('jable', SiteCategory.video),
  rouvideo('rouvideo', SiteCategory.video),
  pornhub('pornhub', SiteCategory.video),
  hentaihaven('hentaihaven', SiteCategory.video),
  av123('av123', SiteCategory.video),
  supjav('supjav', SiteCategory.video),
  xhamster('xhamster', SiteCategory.video),
  spankbang('spankbang', SiteCategory.video),
  thumbzilla('thumbzilla', SiteCategory.video),
  koreanbj('koreanbj', SiteCategory.video),
  camwhoresbay('camwhoresbay', SiteCategory.video),

  // 漫画 / 二次元单图 (9)
  ehentai('ehentai', SiteCategory.manga),
  exhentai('exhentai', SiteCategory.manga),
  nhentai('nhentai', SiteCategory.manga),
  hitomi('hitomi', SiteCategory.manga),
  wnacg('wnacg', SiteCategory.manga),
  jmcomic('jmcomic', SiteCategory.manga),
  pica('pica', SiteCategory.manga),
  yandere('yandere', SiteCategory.manga),
  gelbooru('gelbooru', SiteCategory.manga),

  // 写真 (7)
  fourkhd('4khd', SiteCategory.photo),
  everia('everia', SiteCategory.photo),
  fourkup('4kup', SiteCategory.photo),
  galleryepic('galleryepic', SiteCategory.photo),
  cosplaytele('cosplaytele', SiteCategory.photo),
  nudecosplay('nudecosplay', SiteCategory.photo),
  pornpics('pornpics', SiteCategory.photo);

  const AppSiteId(this.key, this.category);

  /// 持久化与共享收藏数据库主键中的 source 字段值
  final String key;
  final SiteCategory category;

  bool get isNativeIwara =>
      this == AppSiteId.iwara || this == AppSiteId.iwaraAi;
  bool get isIwaraAi => this == AppSiteId.iwaraAi;
  bool get isNativeHanime => this == AppSiteId.hanime1;
  bool get isMultiSite => !isNativeIwara && !isNativeHanime;
  bool get isVideoSite => category == SiteCategory.video;
  bool get isGallerySite =>
      category == SiteCategory.manga || category == SiteCategory.photo;

  /// 是否为单张美图站点（点击直接进全屏大图，支持上下滑 / 左右点按切作品 + 详情弹窗）
  bool get isSingleImageSite =>
      this == AppSiteId.yandere || this == AppSiteId.gelbooru;

  SiteDefinition get def => SiteCatalog.byId(this);

  static AppSiteId? tryFromKey(String raw) {
    final normalized = raw.trim().toLowerCase();
    for (final id in AppSiteId.values) {
      if (id.key == normalized || id.name.toLowerCase() == normalized) {
        return id;
      }
    }
    if (normalized == 'hanime1') return AppSiteId.hanime1;
    if (normalized == 'iwara.ai' || normalized == 'iwaraai') {
      return AppSiteId.iwaraAi;
    }
    if (normalized == 'rule34video') return AppSiteId.rule34video;
    return null;
  }

  static AppSiteId fromKey(String raw) => tryFromKey(raw) ?? AppSiteId.iwara;
}

/// 列表/排行榜子频道定义
class SiteTabSpec {
  final String key;
  final String label;

  const SiteTabSpec(this.key, this.label);
}

/// 单个筛选选项
class SiteFilterOption {
  final String value;
  final String label;

  const SiteFilterOption(this.value, this.label);
}

/// 单个筛选维度（如 排序 / 分类 / 语言 / 分级 / 时长 / 清晰度）
class SiteFilterGroup {
  final String key;
  final String label;
  final List<SiteFilterOption> options;
  final String defaultValue;

  const SiteFilterGroup({
    required this.key,
    required this.label,
    required this.options,
    this.defaultValue = '',
  });
}

/// 单个站点的静态元信息与能力配置
class SiteDefinition {
  final AppSiteId id;
  final String name;
  final String? subtitle;
  final String baseUrl;
  final List<String> mirrors;
  final Color accentColor;
  final String? mediaReferer;
  final String? userAgent;
  final bool supportsLogin;
  final List<SiteTabSpec> discoverTabs;
  final List<SiteTabSpec> rankingTabs;
  final List<SiteFilterGroup> filterGroups;

  const SiteDefinition({
    required this.id,
    required this.name,
    this.subtitle,
    required this.baseUrl,
    this.mirrors = const [],
    required this.accentColor,
    this.mediaReferer,
    this.userAgent,
    this.supportsLogin = false,
    this.discoverTabs = const [SiteTabSpec('latest', '最新')],
    this.rankingTabs = const [SiteTabSpec('popular', '热门榜')],
    this.filterGroups = const [],
  });

  SiteCategory get category => id.category;
  bool get hasMirrors => mirrors.length > 1;
  bool get hasFilters => filterGroups.isNotEmpty;
}

/// 全局 32 站点目录
class SiteCatalog {
  SiteCatalog._();

  static const String desktopChromeUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';

  static final List<SiteDefinition> all = <SiteDefinition>[
    // ==================== 视频 (16) ====================
    const SiteDefinition(
      id: AppSiteId.rule34video,
      name: 'Rule34Video',
      baseUrl: 'https://rule34video.com',
      accentColor: Color(0xFF8E24AA),
      mediaReferer: 'https://rule34video.com/',
      discoverTabs: [
        SiteTabSpec('latest', '最新更新'),
        SiteTabSpec('foryou', '为你推荐'),
      ],
      rankingTabs: [
        SiteTabSpec('popular', '热门榜'),
        SiteTabSpec('rated', '高分榜'),
        SiteTabSpec('views', '播放榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'sort_by',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('post_date', '最新发布'),
            SiteFilterOption('video_viewed', '最多观看'),
            SiteFilterOption('rating', '评分最高'),
            SiteFilterOption('duration', '时长最长'),
            SiteFilterOption('most_favourited', '最多收藏'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.hanime1,
      name: 'Hanime1',
      baseUrl: 'https://hanime1.me',
      accentColor: Color(0xFFE91E63),
      mediaReferer: 'https://hanime1.me/',
    ),
    const SiteDefinition(
      id: AppSiteId.iwaraAi,
      name: 'Iwara.ai',
      baseUrl: 'https://www.iwara.ai',
      accentColor: Color(0xFF7C4DFF),
    ),
    const SiteDefinition(
      id: AppSiteId.iwara,
      name: 'Iwara',
      baseUrl: 'https://www.iwara.tv',
      accentColor: Color(0xFFF89032),
    ),
    const SiteDefinition(
      id: AppSiteId.missav,
      name: 'MissAV',
      subtitle: '受限时切换镜像',
      baseUrl: 'https://missav.ws',
      mirrors: [
        'https://missav.ws',
        'https://missav.ai',
        'https://missav.live',
        'https://missav123.com',
        'https://missav.media',
      ],
      accentColor: Color(0xFFEC407A),
      mediaReferer: 'https://missav.ws/',
      discoverTabs: [
        SiteTabSpec('new', '最近更新'),
        SiteTabSpec('release', '新作上市'),
        SiteTabSpec('chinese-subtitle', '中文字幕'),
        SiteTabSpec('uncensored-leak', '无码流出'),
      ],
      rankingTabs: [
        SiteTabSpec('today-hot', '今日热门'),
        SiteTabSpec('weekly-hot', '本周热门'),
        SiteTabSpec('monthly-hot', '本月热门'),
        SiteTabSpec('popular', '人气排行'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'sort',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('released_at', '发行日期'),
            SiteFilterOption('published_at', '最近更新'),
            SiteFilterOption('saved', '最多收藏'),
            SiteFilterOption('today_views', '今日浏览'),
            SiteFilterOption('weekly_views', '本周浏览'),
            SiteFilterOption('monthly_views', '本月浏览'),
            SiteFilterOption('views', '总浏览数'),
          ],
        ),
        SiteFilterGroup(
          key: 'filters',
          label: '内容筛选',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('individual', '单体作品'),
            SiteFilterOption('multiple', '多个女优'),
            SiteFilterOption('chinese-subtitle', '中文字幕'),
            SiteFilterOption('english-subtitle', '英文字幕'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.jable,
      name: 'Jable',
      baseUrl: 'https://jable.vip',
      mirrors: [
        'https://jable.vip',
        'https://jable.tv',
      ],
      accentColor: Color(0xFFFF7043),
      mediaReferer: 'https://jable.vip/',
      discoverTabs: [
        SiteTabSpec('new', '最近更新'),
        SiteTabSpec('c28', '中文字幕'),
        SiteTabSpec('c21', '日本有码'),
        SiteTabSpec('c22', '日本无码'),
        SiteTabSpec('c20', '国产'),
        SiteTabSpec('c24', '动漫'),
      ],
      rankingTabs: [
        SiteTabSpec('hot', '最高人气'),
        SiteTabSpec('c28_hot', '中字热门'),
        SiteTabSpec('c22_hot', '无码热门'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'sort',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('time', '最新更新'),
            SiteFilterOption('hits', '最多播放'),
            SiteFilterOption('score', '评分最高'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.rouvideo,
      name: 'rou.video',
      baseUrl: 'https://rou.video',
      accentColor: Color(0xFFEF5350),
      mediaReferer: 'https://rou.video/',
      discoverTabs: [
        SiteTabSpec('home', '精选推荐'),
        SiteTabSpec('v', '全部影片'),
      ],
      rankingTabs: [
        SiteTabSpec('views_rank', '播放热度榜'),
        SiteTabSpec('home_rank', '首页精选榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'tag',
          label: '分区标签',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('國產AV', '国产AV'),
            SiteFilterOption('探花', '探花'),
            SiteFilterOption('自拍流出', '自拍流出'),
            SiteFilterOption('麻豆傳媒', '麻豆传媒'),
            SiteFilterOption('OnlyFans', 'OnlyFans'),
            SiteFilterOption('日本', '日本'),
          ],
        ),
        SiteFilterGroup(
          key: 'order',
          label: '排序',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('createdAt', '最新'),
            SiteFilterOption('views', '热门'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.pornhub,
      name: 'Pornhub',
      baseUrl: 'https://www.pornhub.com',
      accentColor: Color(0xFFFF9800),
      mediaReferer: 'https://www.pornhub.com/',
      discoverTabs: [
        SiteTabSpec('cm', '最新上传'),
        SiteTabSpec('ht', '热度飙升'),
      ],
      rankingTabs: [
        SiteTabSpec('mv', '最多播放'),
        SiteTabSpec('tr', '评分最高'),
        SiteTabSpec('ht', '热门趋势'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'o',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('mv', '最多播放'),
            SiteFilterOption('tr', '评分最高'),
            SiteFilterOption('ht', '热门趋势'),
            SiteFilterOption('cm', '最新上传'),
            SiteFilterOption('lg', '时长最长'),
          ],
        ),
        SiteFilterGroup(
          key: 't',
          label: '时间范围',
          options: [
            SiteFilterOption('', '全部时间'),
            SiteFilterOption('t', '今日'),
            SiteFilterOption('w', '本周'),
            SiteFilterOption('m', '本月'),
            SiteFilterOption('y', '今年'),
          ],
        ),
        SiteFilterGroup(
          key: 'hd',
          label: '画质',
          options: [
            SiteFilterOption('', '全部画质'),
            SiteFilterOption('1', '仅高清 HD'),
          ],
        ),
        SiteFilterGroup(
          key: 'duration',
          label: '时长',
          options: [
            SiteFilterOption('', '全部时长'),
            SiteFilterOption('short', '10 分钟以内'),
            SiteFilterOption('medium', '10–30 分钟'),
            SiteFilterOption('long', '30 分钟以上'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.hentaihaven,
      name: 'HentaiHaven',
      baseUrl: 'https://hentaihaven.xxx',
      accentColor: Color(0xFF9C4DCC),
      mediaReferer: 'https://hentaihaven.xxx/',
      discoverTabs: [
        SiteTabSpec('monthly', '本月热门'),
        SiteTabSpec('weekly', '本周热门'),
        SiteTabSpec('latest', '最新更新'),
      ],
      rankingTabs: [
        SiteTabSpec('monthly', '月度排行'),
        SiteTabSpec('weekly', '周度排行'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'period',
          label: '榜单周期',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('monthly', '本月热门'),
            SiteFilterOption('weekly', '本周热门'),
            SiteFilterOption('daily', '今日热门'),
            SiteFilterOption('all', '全部最新'),
          ],
        ),
        SiteFilterGroup(
          key: 'orderby',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('date', '最新发布'),
            SiteFilterOption('views', '最多观看'),
            SiteFilterOption('rating', '评分最高'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.av123,
      name: '123AV',
      baseUrl: 'https://123av.com',
      accentColor: Color(0xFFEF4444),
      mediaReferer: 'https://123av.com/',
      discoverTabs: [
        SiteTabSpec('recent', '最近更新'),
        SiteTabSpec('new', '最新上市'),
        SiteTabSpec('hot', '热门推荐'),
      ],
      rankingTabs: [
        SiteTabSpec('hot', '热门排行'),
        SiteTabSpec('new', '新作排行'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'sort',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('relevant', '相关度'),
            SiteFilterOption('recent', '最近更新'),
            SiteFilterOption('most_viewed', '最多观看'),
            SiteFilterOption('today_viewed', '今日最热'),
          ],
        ),
        SiteFilterGroup(
          key: 'type',
          label: '分类筛选',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('chinese-subtitle', '中文字幕'),
            SiteFilterOption('uncensored', '无码'),
            SiteFilterOption('censored', '有码'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.supjav,
      name: 'SupJav',
      baseUrl: 'https://supjav.com',
      accentColor: Color(0xFFF59E0B),
      mediaReferer: 'https://supjav.com/',
      discoverTabs: [
        SiteTabSpec('new', '最近更新'),
        SiteTabSpec('chinese', '中文字幕'),
        SiteTabSpec('uncensored', '无码'),
      ],
      rankingTabs: [
        SiteTabSpec('today-hot', '今日热门'),
        SiteTabSpec('hot', '本周热门'),
        SiteTabSpec('monthly-hot', '本月热门'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'cat',
          label: '分类',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('chinese-subtitles', '中文字幕'),
            SiteFilterOption('uncensored-jav', '无码 JAV'),
            SiteFilterOption('censored-jav', '有码 JAV'),
          ],
        ),
        SiteFilterGroup(
          key: 'sort',
          label: '热度周期',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('day', '今日热门'),
            SiteFilterOption('week', '本周热门'),
            SiteFilterOption('month', '本月热门'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.xhamster,
      name: 'xHamster',
      baseUrl: 'https://xhamster.com',
      accentColor: Color(0xFFF15B2A),
      mediaReferer: 'https://xhamster.com/',
      discoverTabs: [
        SiteTabSpec('recommended', '精选推荐'),
        SiteTabSpec('latest', '最新发布'),
      ],
      rankingTabs: [
        SiteTabSpec('recommended', '热门排行'),
        SiteTabSpec('views_rank', '播放热度榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'sort',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('best', '热门精选'),
            SiteFilterOption('newest', '最新发布'),
            SiteFilterOption('views', '最多观看'),
            SiteFilterOption('longest', '时长最长'),
          ],
        ),
        SiteFilterGroup(
          key: 'quality',
          label: '清晰度',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('hd', 'HD 高清'),
            SiteFilterOption('4k', '4K 超清'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.spankbang,
      name: 'SpankBang',
      baseUrl: 'https://spankbang.com',
      accentColor: Color(0xFFF99B1C),
      mediaReferer: 'https://spankbang.com/',
      discoverTabs: [
        SiteTabSpec('recommended', '首页推荐'),
        SiteTabSpec('new', '最新视频'),
      ],
      rankingTabs: [
        SiteTabSpec('trending', '热度飙升'),
        SiteTabSpec('popular', '人气总榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'o',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('trending', '热度飙升'),
            SiteFilterOption('popular', '最多播放'),
            SiteFilterOption('new', '最新发布'),
            SiteFilterOption('top', '评分最高'),
          ],
        ),
        SiteFilterGroup(
          key: 'q',
          label: '清晰度',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('hd', '720p/1080p'),
            SiteFilterOption('4k', '4K'),
          ],
        ),
        SiteFilterGroup(
          key: 'd',
          label: '时长',
          options: [
            SiteFilterOption('', '全部时长'),
            SiteFilterOption('10', '10 分钟以上'),
            SiteFilterOption('20', '20 分钟以上'),
            SiteFilterOption('40', '40 分钟以上'),
          ],
        ),
        SiteFilterGroup(
          key: 'p',
          label: '时间范围',
          options: [
            SiteFilterOption('', '全部时间'),
            SiteFilterOption('d', '今日'),
            SiteFilterOption('w', '本周'),
            SiteFilterOption('m', '本月'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.thumbzilla,
      name: 'Thumbzilla',
      baseUrl: 'https://www.thumbzilla.com',
      accentColor: Color(0xFFFF9900),
      mediaReferer: 'https://www.thumbzilla.com/',
      discoverTabs: [
        SiteTabSpec('popular', '热门推荐'),
        SiteTabSpec('hd-porn', '高清 HD'),
        SiteTabSpec('japanese', '日系'),
        SiteTabSpec('amateur', '素人'),
        SiteTabSpec('hentai', '动漫'),
      ],
      rankingTabs: [
        SiteTabSpec('most_viewed', '最多观看'),
        SiteTabSpec('top_rated', '评分最高'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'category',
          label: '分类频道',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('hd-porn', '高清 HD'),
            SiteFilterOption('japanese', '日系 Japanese'),
            SiteFilterOption('asian', '亚洲 Asian'),
            SiteFilterOption('amateur', '素人 Amateur'),
            SiteFilterOption('hentai', '动漫 Hentai'),
            SiteFilterOption('cosplay', 'Cosplay'),
            SiteFilterOption('milf', '熟女 MILF'),
          ],
        ),
        SiteFilterGroup(
          key: 'sort',
          label: '搜索排序',
          options: [
            SiteFilterOption('', '相关度'),
            SiteFilterOption('views', '最多观看'),
            SiteFilterOption('rating', '评分最高'),
            SiteFilterOption('date', '最新发布'),
            SiteFilterOption('duration', '时长最长'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.koreanbj,
      name: 'KoreanBJ',
      baseUrl: 'https://ww1.koreanbj.club',
      accentColor: Color(0xFF8D2738),
      mediaReferer: 'https://ww1.koreanbj.club/',
      discoverTabs: [
        SiteTabSpec('latest', '最新录播'),
        SiteTabSpec('popular', '热门录播'),
      ],
      rankingTabs: [
        SiteTabSpec('popular', '最多观看榜'),
        SiteTabSpec('latest_rank', '近期热度榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'filter',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('latest', '最新上传'),
            SiteFilterOption('most-viewed', '最多观看'),
            SiteFilterOption('popular', '最多点赞'),
            SiteFilterOption('longest', '时长最长'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.camwhoresbay,
      name: 'CamwhoresBay',
      baseUrl: 'https://www.camwhoresbay.com',
      accentColor: Color(0xFFC93443),
      mediaReferer: 'https://www.camwhoresbay.com/',
      discoverTabs: [
        SiteTabSpec('korean', '韩国主播'),
        SiteTabSpec('japanese', '日本主播'),
        SiteTabSpec('chinese', '中国主播'),
      ],
      rankingTabs: [
        SiteTabSpec('korean_hot', '韩国热榜'),
        SiteTabSpec('japanese_hot', '日本热榜'),
        SiteTabSpec('chinese_hot', '中国热榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'region',
          label: '地区标签',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('korean', '韩国主播'),
            SiteFilterOption('japanese', '日本主播'),
            SiteFilterOption('chinese', '中国主播'),
            SiteFilterOption('taiwan', '台湾主播'),
            SiteFilterOption('asian', '亚洲综合'),
          ],
        ),
        SiteFilterGroup(
          key: 'sort_by',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('post_date', '最新发布'),
            SiteFilterOption('video_viewed', '最多观看'),
            SiteFilterOption('rating', '评分最高'),
            SiteFilterOption('duration', '时长最长'),
          ],
        ),
      ],
    ),

    // ==================== 漫画 / 二次元单图 (9) ====================
    const SiteDefinition(
      id: AppSiteId.ehentai,
      name: 'E-Hentai',
      baseUrl: 'https://e-hentai.org',
      accentColor: Color(0xFF66BB6A),
      mediaReferer: 'https://e-hentai.org/',
      supportsLogin: true,
      discoverTabs: [
        SiteTabSpec('latest', '最新画廊'),
        SiteTabSpec('cat_2', '同人志'),
        SiteTabSpec('cat_4', '漫画'),
        SiteTabSpec('cat_8', '画师CG'),
        SiteTabSpec('cat_16', '游戏CG'),
      ],
      rankingTabs: [
        SiteTabSpec('popular', '热门画廊'),
        SiteTabSpec('tl_15', '昨日排行'),
        SiteTabSpec('tl_13', '月度排行'),
        SiteTabSpec('tl_12', '年度排行'),
        SiteTabSpec('tl_11', '历史总榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'f_cats',
          label: '分类',
          options: [
            SiteFilterOption('', '全部分类'),
            SiteFilterOption('1021', '同人志 Doujinshi'),
            SiteFilterOption('1019', '漫画 Manga'),
            SiteFilterOption('1015', '画师CG Artist CG'),
            SiteFilterOption('1007', '游戏CG Game CG'),
            SiteFilterOption('991', '图像集 Image Set'),
            SiteFilterOption('959', 'Cosplay'),
            SiteFilterOption('767', '非H Non-H'),
          ],
        ),
        SiteFilterGroup(
          key: 'lang',
          label: '语言',
          options: [
            SiteFilterOption('', '全部语言'),
            SiteFilterOption('language:chinese\$', '中文汉化'),
            SiteFilterOption('language:japanese\$', '日文原版'),
            SiteFilterOption('language:english\$', '英文'),
          ],
        ),
        SiteFilterGroup(
          key: 'f_srdd',
          label: '最低评分',
          options: [
            SiteFilterOption('', '不限'),
            SiteFilterOption('2', '≥ 2 星'),
            SiteFilterOption('3', '≥ 3 星'),
            SiteFilterOption('4', '≥ 4 星'),
            SiteFilterOption('5', '5 星精选'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.exhentai,
      name: 'ExHentai',
      subtitle: '需登录及账号权限',
      baseUrl: 'https://exhentai.org',
      accentColor: Color(0xFF5C6BC0),
      mediaReferer: 'https://exhentai.org/',
      supportsLogin: true,
      discoverTabs: [
        SiteTabSpec('latest', '最新画廊'),
        SiteTabSpec('cat_2', '同人志'),
        SiteTabSpec('cat_4', '漫画'),
        SiteTabSpec('cat_8', '画师CG'),
      ],
      rankingTabs: [
        SiteTabSpec('popular', '热门画廊'),
        SiteTabSpec('tl_15', '昨日排行'),
        SiteTabSpec('tl_13', '月度排行'),
        SiteTabSpec('tl_12', '年度排行'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'f_cats',
          label: '分类',
          options: [
            SiteFilterOption('', '全部分类'),
            SiteFilterOption('1021', '同人志 Doujinshi'),
            SiteFilterOption('1019', '漫画 Manga'),
            SiteFilterOption('1015', '画师CG Artist CG'),
            SiteFilterOption('1007', '游戏CG Game CG'),
            SiteFilterOption('991', '图像集 Image Set'),
            SiteFilterOption('959', 'Cosplay'),
          ],
        ),
        SiteFilterGroup(
          key: 'lang',
          label: '语言',
          options: [
            SiteFilterOption('', '全部语言'),
            SiteFilterOption('language:chinese\$', '中文汉化'),
            SiteFilterOption('language:japanese\$', '日文原版'),
            SiteFilterOption('language:english\$', '英文'),
          ],
        ),
        SiteFilterGroup(
          key: 'f_srdd',
          label: '最低评分',
          options: [
            SiteFilterOption('', '不限'),
            SiteFilterOption('3', '≥ 3 星'),
            SiteFilterOption('4', '≥ 4 星'),
            SiteFilterOption('5', '5 星精选'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.nhentai,
      name: 'nhentai',
      baseUrl: 'https://nhentai.net',
      accentColor: Color(0xFFED2553),
      mediaReferer: 'https://nhentai.net/',
      discoverTabs: [
        SiteTabSpec('latest', '最新画廊'),
        SiteTabSpec('chinese', '中文汉化'),
        SiteTabSpec('doujinshi', '同人志'),
        SiteTabSpec('manga', '漫画'),
      ],
      rankingTabs: [
        SiteTabSpec('popular-today', '今日热门'),
        SiteTabSpec('popular-week', '本周热门'),
        SiteTabSpec('popular', '总人气榜'),
        SiteTabSpec('popular-cn', '中文热门'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'lang',
          label: '语言',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('language:chinese', '中文'),
            SiteFilterOption('language:japanese', '日文'),
            SiteFilterOption('language:english', '英文'),
          ],
        ),
        SiteFilterGroup(
          key: 'cat',
          label: '分类',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('category:doujinshi', '同人志'),
            SiteFilterOption('category:manga', '漫画'),
            SiteFilterOption('category:artistcg', '画师CG'),
            SiteFilterOption('category:imageset', '图像集'),
          ],
        ),
        SiteFilterGroup(
          key: 'sort',
          label: '排序方式',
          options: [
            SiteFilterOption('', '最新'),
            SiteFilterOption('popular', '总人气'),
            SiteFilterOption('popular-today', '今日热门'),
            SiteFilterOption('popular-week', '本周热门'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.hitomi,
      name: 'Hitomi',
      baseUrl: 'https://hitomi.la',
      accentColor: Color(0xFF42A5F5),
      mediaReferer: 'https://hitomi.la/',
      discoverTabs: [
        SiteTabSpec('latest', '最新画廊'),
        SiteTabSpec('chinese', '中文'),
        SiteTabSpec('doujinshi', '同人志'),
        SiteTabSpec('manga', '漫画'),
        SiteTabSpec('artistcg', '画师CG'),
      ],
      rankingTabs: [
        SiteTabSpec('today', '日榜'),
        SiteTabSpec('week', '周榜'),
        SiteTabSpec('month', '月榜'),
        SiteTabSpec('year', '年榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'lang',
          label: '语言',
          options: [
            SiteFilterOption('', '全部语言'),
            SiteFilterOption('chinese', '中文'),
            SiteFilterOption('japanese', '日文'),
            SiteFilterOption('english', '英文'),
            SiteFilterOption('korean', '韩文'),
          ],
        ),
        SiteFilterGroup(
          key: 'type',
          label: '类型',
          options: [
            SiteFilterOption('', '全部类型'),
            SiteFilterOption('doujinshi', '同人志'),
            SiteFilterOption('manga', '漫画'),
            SiteFilterOption('artistcg', '画师CG'),
            SiteFilterOption('gamecg', '游戏CG'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.wnacg,
      name: 'WNACG',
      baseUrl: 'https://www.wnacg.com',
      mirrors: [
        'https://www.wnacg.com',
        'https://www.wnacg.ru',
      ],
      accentColor: Color(0xFF26A69A),
      mediaReferer: 'https://www.wnacg.com/',
      discoverTabs: [
        SiteTabSpec('latest', '最新画廊'),
        SiteTabSpec('cate_1', '同人志'),
        SiteTabSpec('cate_5', '单行本'),
        SiteTabSpec('cate_9', '杂志短篇'),
        SiteTabSpec('cate_12', 'CG画集'),
      ],
      rankingTabs: [
        SiteTabSpec('hot_pages', '精选人气榜'),
        SiteTabSpec('hot_doujin', '同人热榜'),
        SiteTabSpec('hot_tankoubon', '单行本榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'cate',
          label: '分区分类',
          options: [
            SiteFilterOption('', '全部分区'),
            SiteFilterOption('1', '同人志·汉化'),
            SiteFilterOption('12', '同人志·日语'),
            SiteFilterOption('6', '单行本·汉化'),
            SiteFilterOption('5', '单行本·全部'),
            SiteFilterOption('10', '杂志短篇·汉化'),
            SiteFilterOption('2', 'CG画集'),
            SiteFilterOption('3', 'Cosplay'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.jmcomic,
      name: 'JMComic',
      subtitle: '自动选择镜像',
      baseUrl: 'https://www.cdnhjk.net',
      mirrors: [
        'https://www.cdnhjk.net',
        'https://www.cdngwc.cc',
        'https://www.cdngwc.net',
        'https://www.cdngwc.club',
      ],
      accentColor: Color(0xFFFFA726),
      discoverTabs: [
        SiteTabSpec('mr', '最新更新'),
        SiteTabSpec('promote', '首页推荐'),
        SiteTabSpec('doujin', '同人志'),
        SiteTabSpec('single', '单本'),
        SiteTabSpec('hanman', '韩漫'),
      ],
      rankingTabs: [
        SiteTabSpec('mv_t', '日榜'),
        SiteTabSpec('mv_w', '周榜'),
        SiteTabSpec('mv_m', '月榜'),
        SiteTabSpec('mv', '总观看榜'),
        SiteTabSpec('tf', '最多收藏'),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.pica,
      name: '哔咔漫画',
      subtitle: '需登录账号',
      baseUrl: 'https://picaapi.picacomic.com',
      accentColor: Color(0xFFEC97B6),
      userAgent: 'okhttp/3.8.1',
      supportsLogin: true,
      discoverTabs: [
        SiteTabSpec('cat_全彩', '全彩'),
        SiteTabSpec('cat_嗶咔漢化', '哔咔汉化'),
        SiteTabSpec('cat_同人', '同人'),
        SiteTabSpec('cat_單行本', '单行本'),
        SiteTabSpec('random', '随便看看'),
      ],
      rankingTabs: [
        SiteTabSpec('H24', '24小时榜'),
        SiteTabSpec('D7', '7日榜'),
        SiteTabSpec('D30', '30日榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'sort',
          label: '排序方式',
          options: [
            SiteFilterOption('', '新到旧'),
            SiteFilterOption('dd', '新到旧'),
            SiteFilterOption('da', '旧到新'),
            SiteFilterOption('ld', '最多爱心'),
            SiteFilterOption('vd', '最多观看'),
          ],
        ),
        SiteFilterGroup(
          key: 'cat',
          label: '分区',
          options: [
            SiteFilterOption('', '默认分区'),
            SiteFilterOption('全彩', '全彩'),
            SiteFilterOption('嗶咔漢化', '哔咔汉化'),
            SiteFilterOption('同人', '同人'),
            SiteFilterOption('單行本', '单行本'),
            SiteFilterOption('短篇', '短篇'),
            SiteFilterOption('純愛', '纯爱'),
            SiteFilterOption('長篇', '长篇'),
            SiteFilterOption('CG雜圖', 'CG杂图'),
            SiteFilterOption('Cosplay', 'Cosplay'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.yandere,
      name: 'yande.re',
      baseUrl: 'https://yande.re',
      accentColor: Color(0xFF6B7EA8),
      mediaReferer: 'https://yande.re/',
      discoverTabs: [
        SiteTabSpec('latest', '最新插画'),
        SiteTabSpec('safe', 'Safe'),
        SiteTabSpec('explicit', 'Explicit'),
      ],
      rankingTabs: [
        SiteTabSpec('score', '高分排行'),
        SiteTabSpec('explicit_score', 'R18 高分榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'rating',
          label: '分级',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('safe', 'Safe'),
            SiteFilterOption('questionable', 'Questionable'),
            SiteFilterOption('explicit', 'Explicit'),
          ],
        ),
        SiteFilterGroup(
          key: 'order',
          label: '排序',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('id_desc', '最新上传'),
            SiteFilterOption('score', '评分最高'),
            SiteFilterOption('landscape', '横屏壁纸'),
            SiteFilterOption('portrait', '竖屏美图'),
          ],
        ),
        SiteFilterGroup(
          key: 'min_score',
          label: '最低评分',
          options: [
            SiteFilterOption('', '不限'),
            SiteFilterOption('20', '≥ 20 分'),
            SiteFilterOption('50', '≥ 50 分'),
            SiteFilterOption('100', '≥ 100 分'),
            SiteFilterOption('200', '≥ 200 分'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.gelbooru,
      name: 'Gelbooru',
      baseUrl: 'https://gelbooru.com',
      accentColor: Color(0xFF657B83),
      mediaReferer: 'https://gelbooru.com/',
      discoverTabs: [
        SiteTabSpec('latest', '最新美图'),
        SiteTabSpec('general', 'General'),
        SiteTabSpec('explicit', 'Explicit'),
      ],
      rankingTabs: [
        SiteTabSpec('score', '高分排行'),
        SiteTabSpec('explicit_score', 'R18 高分榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'rating',
          label: '站点分级',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('general', 'General'),
            SiteFilterOption('sensitive', 'Sensitive'),
            SiteFilterOption('questionable', 'Questionable'),
            SiteFilterOption('explicit', 'Explicit'),
          ],
        ),
        SiteFilterGroup(
          key: 'sort',
          label: '排序方式',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('score', '评分最高'),
            SiteFilterOption('date', '最新上传'),
          ],
        ),
        SiteFilterGroup(
          key: 'min_score',
          label: '最低评分',
          options: [
            SiteFilterOption('', '不限'),
            SiteFilterOption('20', '≥ 20 分'),
            SiteFilterOption('50', '≥ 50 分'),
            SiteFilterOption('100', '≥ 100 分'),
            SiteFilterOption('300', '≥ 300 分'),
          ],
        ),
      ],
    ),

    // ==================== 写真 (7) ====================
    const SiteDefinition(
      id: AppSiteId.fourkhd,
      name: '4KHD',
      baseUrl: 'https://www.4khd.com',
      accentColor: Color(0xFF29B6F6),
      mediaReferer: 'https://www.4khd.com/',
      discoverTabs: [
        SiteTabSpec('latest', '最新写真'),
        SiteTabSpec('cosplay', 'Cosplay'),
        SiteTabSpec('album', '写真集'),
      ],
      rankingTabs: [
        SiteTabSpec('popular', '热门写真榜'),
        SiteTabSpec('views_rank', '浏览热度榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'cat',
          label: '分类频道',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('cosplay', 'Cosplay'),
            SiteFilterOption('album', '写真集'),
            SiteFilterOption('popular', '热门精选'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.everia,
      name: 'Everia',
      baseUrl: 'https://everia.club',
      accentColor: Color(0xFF7E57C2),
      mediaReferer: 'https://everia.club/',
      discoverTabs: [
        SiteTabSpec('latest', '最新写真'),
        SiteTabSpec('japan', '日系写真'),
        SiteTabSpec('korea', '韩系写真'),
        SiteTabSpec('cosplay', 'Cosplay'),
      ],
      rankingTabs: [
        SiteTabSpec('hot_rank', '精选热门榜'),
        SiteTabSpec('cosplay_rank', 'Cosplay榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'cat',
          label: '地区 / 分类',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('japan', '日系'),
            SiteFilterOption('korea', '韩系'),
            SiteFilterOption('cosplay', 'Cosplay'),
            SiteFilterOption('thailand', '泰系'),
            SiteFilterOption('chinese', '华语'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.fourkup,
      name: '4KUp',
      baseUrl: 'https://4kup.net',
      accentColor: Color(0xFF26C6DA),
      mediaReferer: 'https://4kup.net/',
      discoverTabs: [
        SiteTabSpec('latest', '最新写真'),
      ],
      rankingTabs: [
        SiteTabSpec('hot_rank', '热门精选榜'),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.galleryepic,
      name: 'GalleryEpic',
      baseUrl: 'https://galleryepic.com',
      accentColor: Color(0xFFFF5252),
      mediaReferer: 'https://galleryepic.com/',
      discoverTabs: [
        SiteTabSpec('latest', '最新图集'),
      ],
      rankingTabs: [
        SiteTabSpec('photos_rank', '高产热榜'),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.cosplaytele,
      name: 'CosplayTele',
      baseUrl: 'https://cosplaytele.com',
      accentColor: Color(0xFFFF4081),
      mediaReferer: 'https://cosplaytele.com/',
      discoverTabs: [
        SiteTabSpec('latest', '最新Cosplay'),
        SiteTabSpec('video', '视频专区'),
        SiteTabSpec('ero', '常规分类'),
        SiteTabSpec('nude', '大尺度分类'),
      ],
      rankingTabs: [
        SiteTabSpec('popular', '人气Cos榜'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'rating',
          label: '站点分级',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('video', '仅视频专区'),
            SiteFilterOption('ero', '常规非裸露'),
            SiteFilterOption('nude', '大尺度分类'),
          ],
        ),
        SiteFilterGroup(
          key: 'orderby',
          label: '排序方式',
          options: [
            SiteFilterOption('', '最新发布'),
            SiteFilterOption('modified', '最近更新'),
            SiteFilterOption('title', '标题排序'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.nudecosplay,
      name: 'NudeCosplay',
      baseUrl: 'https://nudecosplay.biz',
      accentColor: Color(0xFFC957CE),
      mediaReferer: 'https://nudecosplay.biz/',
      discoverTabs: [
        SiteTabSpec('latest', '最新Cosplay'),
        SiteTabSpec('ero', '常规分类'),
        SiteTabSpec('nude', '大尺度分类'),
      ],
      rankingTabs: [
        SiteTabSpec('popular', '总热门榜'),
        SiteTabSpec('month', '本月热门'),
        SiteTabSpec('week', '本周热门'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'rating',
          label: '站点分级',
          options: [
            SiteFilterOption('', '全部'),
            SiteFilterOption('ero', '常规非裸露'),
            SiteFilterOption('nude', '大尺度分类'),
          ],
        ),
        SiteFilterGroup(
          key: 'orderby',
          label: '排序方式',
          options: [
            SiteFilterOption('', '最新发布'),
            SiteFilterOption('modified', '最近更新'),
            SiteFilterOption('title', '标题排序'),
          ],
        ),
      ],
    ),
    const SiteDefinition(
      id: AppSiteId.pornpics,
      name: 'PornPics',
      baseUrl: 'https://www.pornpics.com',
      accentColor: Color(0xFFF16E24),
      mediaReferer: 'https://www.pornpics.com/',
      discoverTabs: [
        SiteTabSpec('popular', '热门写真'),
        SiteTabSpec('rating', '评分精选'),
      ],
      rankingTabs: [
        SiteTabSpec('rating', '高分排行'),
        SiteTabSpec('popular', '人气排行'),
      ],
      filterGroups: [
        SiteFilterGroup(
          key: 'sort',
          label: '榜单排序',
          options: [
            SiteFilterOption('', '默认'),
            SiteFilterOption('popular', '热门人气'),
            SiteFilterOption('rating', '评分最高'),
            SiteFilterOption('recent', '最新上传'),
          ],
        ),
      ],
    ),
  ];

  static final Map<AppSiteId, SiteDefinition> _byId = {
    for (final s in all) s.id: s,
  };

  static SiteDefinition byId(AppSiteId id) => _byId[id]!;

  static List<SiteDefinition> ofCategory(SiteCategory category) =>
      all.where((s) => s.category == category).toList(growable: false);
}

/// 统一的列表条目模型（视频 / 漫画 / 写真通用）
class SiteMediaItem {
  final AppSiteId siteId;
  final String mediaId;
  final String url;
  final String title;
  final String coverUrl;
  final String? badgeText; // 视频时长 或 漫画/写真页数
  final String? viewsText;
  final String? ratingText;
  final String? authorName;
  final String? categoryLabel;
  final String? publishedAt;
  final Map<String, String> coverHeaders;
  final Map<String, dynamic> extra;

  const SiteMediaItem({
    required this.siteId,
    required this.mediaId,
    required this.url,
    required this.title,
    required this.coverUrl,
    this.badgeText,
    this.viewsText,
    this.ratingText,
    this.authorName,
    this.categoryLabel,
    this.publishedAt,
    this.coverHeaders = const {},
    this.extra = const {},
  });

  SiteMediaItem copyWith({
    String? title,
    String? coverUrl,
    String? badgeText,
    String? viewsText,
    String? ratingText,
    String? authorName,
    String? categoryLabel,
    String? publishedAt,
    Map<String, String>? coverHeaders,
    Map<String, dynamic>? extra,
  }) {
    return SiteMediaItem(
      siteId: siteId,
      mediaId: mediaId,
      url: url,
      title: title ?? this.title,
      coverUrl: coverUrl ?? this.coverUrl,
      badgeText: badgeText ?? this.badgeText,
      viewsText: viewsText ?? this.viewsText,
      ratingText: ratingText ?? this.ratingText,
      authorName: authorName ?? this.authorName,
      categoryLabel: categoryLabel ?? this.categoryLabel,
      publishedAt: publishedAt ?? this.publishedAt,
      coverHeaders: coverHeaders ?? this.coverHeaders,
      extra: extra ?? this.extra,
    );
  }
}

/// 列表分页结果
class SiteFeedPage {
  final List<SiteMediaItem> items;
  final int page;
  final bool hasNext;
  final String? nextCursor;
  final int? totalPages;
  final String title;

  const SiteFeedPage({
    required this.items,
    required this.page,
    required this.hasNext,
    this.nextCursor,
    this.totalPages,
    this.title = '',
  });
}

/// 单个可播放清晰度/线路
class SiteVideoStream {
  final String label;
  final String url;
  final Map<String, String> headers;

  const SiteVideoStream({
    required this.label,
    required this.url,
    this.headers = const {},
  });
}

/// 标签/作者跳转项
class SiteTagLink {
  final String name;
  final String query;
  final String group;

  const SiteTagLink({
    required this.name,
    required this.query,
    this.group = '标签',
  });
}

/// 评论项
class SiteComment {
  final String author;
  final String content;
  final String date;

  const SiteComment({
    required this.author,
    required this.content,
    this.date = '',
  });
}

/// 外部视频站点详情
class SiteVideoDetail {
  final SiteMediaItem item;
  final List<SiteVideoStream> streams;
  final String description;
  final List<SiteTagLink> tags;
  final List<SiteMediaItem> related;
  final List<SiteComment> comments;

  const SiteVideoDetail({
    required this.item,
    required this.streams,
    this.description = '',
    this.tags = const [],
    this.related = const [],
    this.comments = const [],
  });
}

/// 漫画/写真单页记录
class SiteGalleryPageEntry {
  final int index; // 1-based
  final String pageUrl;
  final String? directImageUrl;
  final String? referer;
  final int stripsCount; // > 1 时表示 JMComic 分条拼图还原
  final Map<String, String> headers;

  const SiteGalleryPageEntry({
    required this.index,
    required this.pageUrl,
    this.directImageUrl,
    this.referer,
    this.stripsCount = 0,
    this.headers = const {},
  });

  SiteGalleryPageEntry copyWith({
    String? directImageUrl,
    String? referer,
    int? stripsCount,
    Map<String, String>? headers,
  }) {
    return SiteGalleryPageEntry(
      index: index,
      pageUrl: pageUrl,
      directImageUrl: directImageUrl ?? this.directImageUrl,
      referer: referer ?? this.referer,
      stripsCount: stripsCount ?? this.stripsCount,
      headers: headers ?? this.headers,
    );
  }
}

/// 多章节漫画的章节入口（如 JMComic / 哔咔）
class SiteGalleryEpisode {
  final String id;
  final String title;
  final String url;

  const SiteGalleryEpisode({
    required this.id,
    required this.title,
    required this.url,
  });
}

/// 漫画/写真详情
class SiteGalleryDetail {
  final SiteMediaItem item;
  final int pageCount;
  final List<SiteGalleryPageEntry> pages;
  final List<SiteGalleryEpisode> episodes;
  final List<SiteTagLink> tags;
  final String description;
  final String? postedOn;
  final Map<String, String> imageHeaders;
  final bool needsLazyImageResolve;
  final List<SiteVideoStream> embeddedVideos;

  const SiteGalleryDetail({
    required this.item,
    required this.pageCount,
    required this.pages,
    this.episodes = const [],
    this.tags = const [],
    this.description = '',
    this.postedOn,
    this.imageHeaders = const {},
    this.needsLazyImageResolve = false,
    this.embeddedVideos = const [],
  });
}
