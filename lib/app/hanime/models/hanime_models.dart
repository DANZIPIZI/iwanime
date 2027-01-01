/// Hanime1 数据模型与搜索筛选项定义（对齐开源 Han1meViewer 协议）

class HanimeVideoCard {
  final String videoCode;
  final String title;
  final String coverUrl;
  final String? duration;
  final String? views;
  final String? artist;
  final String? uploadTime;
  final String? reviews;
  final String? playlistItemId;
  final bool isSimplified;
  final bool isPlaying;

  const HanimeVideoCard({
    required this.videoCode,
    required this.title,
    required this.coverUrl,
    this.duration,
    this.views,
    this.artist,
    this.uploadTime,
    this.reviews,
    this.playlistItemId,
    this.isSimplified = false,
    this.isPlaying = false,
  });
}

class HanimeBanner {
  final String title;
  final String description;
  final String picUrl;
  final String videoCode;

  const HanimeBanner({
    required this.title,
    required this.description,
    required this.picUrl,
    required this.videoCode,
  });
}

class HanimeHomeSection {
  final String id;
  final String title;
  final List<HanimeVideoCard> videos;
  final String? filterGenre;
  final String? filterSort;
  final String? filterTag;
  final bool isSimplified;

  const HanimeHomeSection({
    required this.id,
    required this.title,
    required this.videos,
    this.filterGenre,
    this.filterSort,
    this.filterTag,
    this.isSimplified = false,
  });
}

class HanimeUserInfo {
  final String? userId;
  final String? username;
  final String? avatarUrl;
  final bool isLoggedIn;

  const HanimeUserInfo({
    this.userId,
    this.username,
    this.avatarUrl,
    this.isLoggedIn = false,
  });

  static const empty = HanimeUserInfo();
}

class HanimeHomeData {
  final HanimeBanner? banner;
  final List<HanimeHomeSection> sections;
  final HanimeUserInfo userInfo;
  final String? csrfToken;

  const HanimeHomeData({
    this.banner,
    required this.sections,
    this.userInfo = HanimeUserInfo.empty,
    this.csrfToken,
  });
}

class HanimeVideoSource {
  final String resolution;
  final String url;
  final String mimeType;

  const HanimeVideoSource({
    required this.resolution,
    required this.url,
    this.mimeType = 'video/mp4',
  });

  bool get isHls => url.toLowerCase().contains('.m3u8');

  String get fileExtension {
    final lower = mimeType.toLowerCase();
    if (lower.contains('webm')) return 'webm';
    if (lower.contains('mp2t')) return 'ts';
    if (lower.contains('ogg')) return 'ogv';
    if (lower.contains('x-msvideo')) return 'avi';
    if (lower.contains('3gpp2')) return '3g2';
    if (lower.contains('3gpp')) return '3gp';
    return 'mp4';
  }
}

class HanimeVideoPlaylistRef {
  final String code;
  final String title;
  final bool isSelected;

  const HanimeVideoPlaylistRef({
    required this.code,
    required this.title,
    required this.isSelected,
  });

  HanimeVideoPlaylistRef copyWith({bool? isSelected}) {
    return HanimeVideoPlaylistRef(
      code: code,
      title: title,
      isSelected: isSelected ?? this.isSelected,
    );
  }
}

class HanimeArtistInfo {
  final String name;
  final String? avatarUrl;
  final String? genre;
  final String? userId;
  final String? artistId;
  final bool isSubscribed;

  const HanimeArtistInfo({
    required this.name,
    this.avatarUrl,
    this.genre,
    this.userId,
    this.artistId,
    this.isSubscribed = false,
  });

  HanimeArtistInfo copyWith({bool? isSubscribed}) {
    return HanimeArtistInfo(
      name: name,
      avatarUrl: avatarUrl,
      genre: genre,
      userId: userId,
      artistId: artistId,
      isSubscribed: isSubscribed ?? this.isSubscribed,
    );
  }
}

class HanimeVideoDetail {
  final String videoCode;
  final String title;
  final String? chineseTitle;
  final String coverUrl;
  final String? introduction;
  final String? uploadTime;
  final String? views;
  final int likesCount;
  final int unlikesCount;
  final bool isLiked;
  final bool isUnliked;
  final bool isWatchLater;
  final List<String> tags;
  final List<HanimeVideoSource> sources;
  final HanimeArtistInfo? artist;
  final String? seriesName;
  final List<HanimeVideoCard> seriesVideos;
  final List<HanimeVideoCard> relatedVideos;
  final List<HanimeVideoPlaylistRef> myPlaylists;
  final int? commentsCount;
  final String? csrfToken;
  final String? currentUserId;
  final String? comicUrl;

  const HanimeVideoDetail({
    required this.videoCode,
    required this.title,
    this.chineseTitle,
    required this.coverUrl,
    this.introduction,
    this.uploadTime,
    this.views,
    this.likesCount = 0,
    this.unlikesCount = 0,
    this.isLiked = false,
    this.isUnliked = false,
    this.isWatchLater = false,
    this.tags = const [],
    this.sources = const [],
    this.artist,
    this.seriesName,
    this.seriesVideos = const [],
    this.relatedVideos = const [],
    this.myPlaylists = const [],
    this.commentsCount,
    this.csrfToken,
    this.currentUserId,
    this.comicUrl,
  });

  HanimeVideoDetail copyWith({
    int? likesCount,
    int? unlikesCount,
    bool? isLiked,
    bool? isUnliked,
    bool? isWatchLater,
    HanimeArtistInfo? artist,
    List<HanimeVideoPlaylistRef>? myPlaylists,
  }) {
    return HanimeVideoDetail(
      videoCode: videoCode,
      title: title,
      chineseTitle: chineseTitle,
      coverUrl: coverUrl,
      introduction: introduction,
      uploadTime: uploadTime,
      views: views,
      likesCount: likesCount ?? this.likesCount,
      unlikesCount: unlikesCount ?? this.unlikesCount,
      isLiked: isLiked ?? this.isLiked,
      isUnliked: isUnliked ?? this.isUnliked,
      isWatchLater: isWatchLater ?? this.isWatchLater,
      tags: tags,
      sources: sources,
      artist: artist ?? this.artist,
      seriesName: seriesName,
      seriesVideos: seriesVideos,
      relatedVideos: relatedVideos,
      myPlaylists: myPlaylists ?? this.myPlaylists,
      commentsCount: commentsCount,
      csrfToken: csrfToken,
      currentUserId: currentUserId,
      comicUrl: comicUrl,
    );
  }
}

class HanimePlaylistSummary {
  final String listCode;
  final String title;
  final int total;
  final String coverUrl;

  const HanimePlaylistSummary({
    required this.listCode,
    required this.title,
    required this.total,
    required this.coverUrl,
  });
}

class HanimePagedVideos {
  final List<HanimeVideoCard> videos;
  final int maxPage;
  final String? description;
  final String? csrfToken;

  const HanimePagedVideos({
    required this.videos,
    this.maxPage = 1,
    this.description,
    this.csrfToken,
  });
}

class HanimePagedPlaylists {
  final List<HanimePlaylistSummary> playlists;
  final int maxPage;
  final String? csrfToken;

  const HanimePagedPlaylists({
    required this.playlists,
    this.maxPage = 1,
    this.csrfToken,
  });
}

class HanimeSubscriptionArtist {
  final String name;
  final String avatarUrl;

  const HanimeSubscriptionArtist({
    required this.name,
    required this.avatarUrl,
  });
}

class HanimeSubscriptionsData {
  final List<HanimeSubscriptionArtist> artists;
  final List<HanimeVideoCard> videos;
  final int maxPage;

  const HanimeSubscriptionsData({
    required this.artists,
    required this.videos,
    this.maxPage = 1,
  });
}

class HanimeCommentItem {
  final String id;
  final String username;
  final String? avatarUrl;
  final String date;
  final String content;
  final int thumbUp;
  final int replyCount;
  final bool hasMoreReplies;
  final String? foreignId;
  final bool isLiked;
  final bool isUnliked;
  final int likesCount;
  final int likesSum;
  final List<HanimeCommentItem> replies;

  const HanimeCommentItem({
    required this.id,
    required this.username,
    this.avatarUrl,
    required this.date,
    required this.content,
    this.thumbUp = 0,
    this.replyCount = 0,
    this.hasMoreReplies = false,
    this.foreignId,
    this.isLiked = false,
    this.isUnliked = false,
    this.likesCount = 0,
    this.likesSum = 0,
    this.replies = const [],
  });

  HanimeCommentItem copyWith({
    int? thumbUp,
    bool? isLiked,
    bool? isUnliked,
    int? likesCount,
    int? likesSum,
    List<HanimeCommentItem>? replies,
    bool? hasMoreReplies,
  }) {
    return HanimeCommentItem(
      id: id,
      username: username,
      avatarUrl: avatarUrl,
      date: date,
      content: content,
      thumbUp: thumbUp ?? this.thumbUp,
      replyCount: replyCount,
      hasMoreReplies: hasMoreReplies ?? this.hasMoreReplies,
      foreignId: foreignId,
      isLiked: isLiked ?? this.isLiked,
      isUnliked: isUnliked ?? this.isUnliked,
      likesCount: likesCount ?? this.likesCount,
      likesSum: likesSum ?? this.likesSum,
      replies: replies ?? this.replies,
    );
  }
}

class HanimeCommentsPage {
  final List<HanimeCommentItem> comments;
  final bool hasMore;
  final int? nextOffset;
  final String? csrfToken;
  final String? currentUserId;

  const HanimeCommentsPage({
    required this.comments,
    this.hasMore = false,
    this.nextOffset,
    this.csrfToken,
    this.currentUserId,
  });
}

class HanimeSearchParams {
  final int page;
  final String? query;
  final String? genre;
  final String? sort;
  final bool broad;
  final String? date;
  final String? duration;
  final Set<String> tags;
  final Set<String> brands;

  const HanimeSearchParams({
    this.page = 1,
    this.query,
    this.genre,
    this.sort,
    this.broad = false,
    this.date,
    this.duration,
    this.tags = const {},
    this.brands = const {},
  });

  HanimeSearchParams copyWith({
    int? page,
    String? query,
    String? genre,
    String? sort,
    bool? broad,
    String? date,
    String? duration,
    Set<String>? tags,
    Set<String>? brands,
    bool clearGenre = false,
    bool clearSort = false,
    bool clearDate = false,
    bool clearDuration = false,
  }) {
    return HanimeSearchParams(
      page: page ?? this.page,
      query: query ?? this.query,
      genre: clearGenre ? null : (genre ?? this.genre),
      sort: clearSort ? null : (sort ?? this.sort),
      broad: broad ?? this.broad,
      date: clearDate ? null : (date ?? this.date),
      duration: clearDuration ? null : (duration ?? this.duration),
      tags: tags ?? this.tags,
      brands: brands ?? this.brands,
    );
  }
}

/// Hanime1 官方筛选项（与 Han1meViewer search_options 一致）
class HanimeSearchOptions {
  static const List<String> hostPresets = [
    'https://hanime1.me/',
    'https://hanime1.com/',
    'https://hanimeone.me/',
    'https://javchu.com/',
  ];

  static const List<String> genres = [
    '全部',
    '裏番',
    '泡麵番',
    'Motion Anime',
    '3DCG',
    '2.5D',
    '2D動畫',
    'AI生成',
    'MMD',
    'Cosplay',
    '新番預告',
  ];

  static const List<String> avGenres = [
    '全部',
    '日本AV',
    '素人業餘',
    '高清無碼',
    'AI解碼',
    '國產AV',
    '國產素人',
  ];

  static const List<String> sortOptions = [
    '最新上市',
    '最新上傳',
    '本日排行',
    '本週排行',
    '本月排行',
    '觀看次數',
    '讚好比例',
    '他們在看',
    '時長最長',
  ];

  static const List<String> durations = [
    '全部',
    '1 分鐘 +',
    '5 分鐘 +',
    '10 分鐘 +',
    '20 分鐘 +',
    '30 分鐘 +',
    '60 分鐘 +',
    '0 - 10 分鐘',
    '0 - 20 分鐘',
  ];

  static const List<String> releaseDates = [
    '全部',
    '過去 24 小時',
    '過去 2 天',
    '過去 1 週',
    '過去 1 個月',
    '過去 3 個月',
    '過去 1 年',
  ];

  static const Map<String, List<String>> tagGroups = {
    '影片屬性': [
      '無碼',
      'AI解碼',
      '中文字幕',
      '中文配音',
      '同人作品',
      '斷面圖',
      'ASMR',
      '1080p',
      '60FPS',
    ],
    '人物關係': [
      '近親',
      '姐',
      '妹',
      '母',
      '女兒',
      '師生',
      '情侶',
      '青梅竹馬',
      '同事',
    ],
    '熱門特徵': [
      '巨乳',
      '貧乳',
      '蘿莉',
      '人妻',
      '御姐',
      '黑絲',
      '白絲',
      '制服',
      '女僕',
      '泳裝',
      '眼鏡娘',
      '雙馬尾',
      '獸耳',
      '精靈',
      '魅魔',
      '辣妹',
    ],
    '劇情題材': [
      '純愛',
      '後宮',
      'NTR',
      '催眠',
      '時間停止',
      '痴女',
      '傲嬌',
      '校園',
      '溫泉',
      '異世界',
      '觸手',
      '調教',
      '逆推',
      '百合',
    ],
  };
}
