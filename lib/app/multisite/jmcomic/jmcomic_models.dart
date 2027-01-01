import 'package:i_iwara/app/multisite/models/site_models.dart';

class JmAlbumSummary {
  final String id;
  final String name;
  final String? author;
  final int? imageCount;
  final String coverUrl;
  final String? categoryName;

  const JmAlbumSummary({
    required this.id,
    required this.name,
    this.author,
    this.imageCount,
    required this.coverUrl,
    this.categoryName,
  });

  SiteMediaItem toSiteMediaItem(Map<String, String> headers) => SiteMediaItem(
    siteId: AppSiteId.jmcomic,
    mediaId: id,
    url: 'jm://$id',
    title: name,
    coverUrl: coverUrl,
    badgeText: (imageCount != null && imageCount! > 0) ? '${imageCount}P' : null,
    authorName: author,
    categoryLabel: categoryName,
    coverHeaders: headers,
  );
}

class JmPromoteSection {
  final String id;
  final String title;
  final String? slug;
  final String? type;
  final String? filterValue;
  final List<JmAlbumSummary> albums;

  const JmPromoteSection({
    required this.id,
    required this.title,
    this.slug,
    this.type,
    this.filterValue,
    required this.albums,
  });
}

class JmWeekCategory {
  final String id;
  final String title;
  final String? time;

  const JmWeekCategory({
    required this.id,
    required this.title,
    this.time,
  });
}

class JmWeekType {
  final String id;
  final String title;

  const JmWeekType({required this.id, required this.title});
}

class JmWeekInfo {
  final List<JmWeekCategory> categories;
  final List<JmWeekType> types;

  const JmWeekInfo({required this.categories, required this.types});
}

class JmAlbumChapter {
  final String id;
  final String title;
  final String? sort;

  const JmAlbumChapter({
    required this.id,
    required this.title,
    this.sort,
  });
}

class JmAlbumDetail {
  final String id;
  final String name;
  final String description;
  final List<String> authors;
  final int? imageCount;
  final int? totalViews;
  final int? likes;
  final int? commentTotal;
  final List<String> tags;
  final List<String> actors;
  final List<String> works;
  final bool isFavorite;
  final bool isLiked;
  final List<JmAlbumChapter> series;
  final List<JmAlbumSummary> related;
  final String coverUrl;

  const JmAlbumDetail({
    required this.id,
    required this.name,
    this.description = '',
    this.authors = const [],
    this.imageCount,
    this.totalViews,
    this.likes,
    this.commentTotal,
    this.tags = const [],
    this.actors = const [],
    this.works = const [],
    this.isFavorite = false,
    this.isLiked = false,
    this.series = const [],
    this.related = const [],
    required this.coverUrl,
  });

  JmAlbumDetail copyWith({
    bool? isFavorite,
    bool? isLiked,
    int? likes,
  }) {
    return JmAlbumDetail(
      id: id,
      name: name,
      description: description,
      authors: authors,
      imageCount: imageCount,
      totalViews: totalViews,
      likes: likes ?? this.likes,
      commentTotal: commentTotal,
      tags: tags,
      actors: actors,
      works: works,
      isFavorite: isFavorite ?? this.isFavorite,
      isLiked: isLiked ?? this.isLiked,
      series: series,
      related: related,
      coverUrl: coverUrl,
    );
  }

  JmAlbumSummary toSummary() => JmAlbumSummary(
    id: id,
    name: name,
    author: authors.isNotEmpty ? authors.join(', ') : null,
    imageCount: imageCount,
    coverUrl: coverUrl,
  );
}

class JmChapterContent {
  final String chapterId;
  final String albumId;
  final String title;
  final int scrambleId;
  final String imageHost;
  final List<String> pageFileNames;
  final String cacheSuffix;

  const JmChapterContent({
    required this.chapterId,
    required this.albumId,
    required this.title,
    required this.scrambleId,
    required this.imageHost,
    required this.pageFileNames,
    this.cacheSuffix = '',
  });
}

class JmCommentItem {
  final String id;
  final String? userId;
  final String username;
  final String? avatarUrl;
  final int? level;
  final String? levelName;
  final String content;
  final List<String> imageUrls;
  final String createdAt;
  final int likes;
  final bool isSpoiler;
  final List<JmCommentItem> replies;

  const JmCommentItem({
    required this.id,
    this.userId,
    required this.username,
    this.avatarUrl,
    this.level,
    this.levelName,
    required this.content,
    this.imageUrls = const [],
    this.createdAt = '',
    this.likes = 0,
    this.isSpoiler = false,
    this.replies = const [],
  });
}

class JmCommentPage {
  final List<JmCommentItem> items;
  final int? total;
  final int page;
  final bool hasMore;

  const JmCommentPage({
    required this.items,
    this.total,
    this.page = 1,
    this.hasMore = false,
  });
}

class JmUserProfile {
  final int? uid;
  final String username;
  final String? email;
  final int? level;
  final String? levelName;
  final int? currentExp;
  final int? nextExp;
  final int? favCount;
  final int? maxFavCount;
  final int? coin;

  const JmUserProfile({
    this.uid,
    required this.username,
    this.email,
    this.level,
    this.levelName,
    this.currentExp,
    this.nextExp,
    this.favCount,
    this.maxFavCount,
    this.coin,
  });

  Map<String, dynamic> toJson() => {
    'uid': uid,
    'username': username,
    'email': email,
    'level': level,
    'levelName': levelName,
    'currentExp': currentExp,
    'nextExp': nextExp,
    'favCount': favCount,
    'maxFavCount': maxFavCount,
    'coin': coin,
  };

  factory JmUserProfile.fromJson(Map<String, dynamic> m) => JmUserProfile(
    uid: m['uid'] as int?,
    username: (m['username'] as String?) ?? '',
    email: m['email'] as String?,
    level: m['level'] as int?,
    levelName: m['levelName'] as String?,
    currentExp: m['currentExp'] as int?,
    nextExp: m['nextExp'] as int?,
    favCount: m['favCount'] as int?,
    maxFavCount: m['maxFavCount'] as int?,
    coin: m['coin'] as int?,
  );
}

class JmFavoriteFolder {
  final String id;
  final String name;

  const JmFavoriteFolder({required this.id, required this.name});
}

class JmFavoritePage {
  final int? total;
  final List<JmAlbumSummary> albums;
  final List<JmFavoriteFolder> folders;

  const JmFavoritePage({
    this.total,
    required this.albums,
    required this.folders,
  });
}

class JmDailyCheckInfo {
  final String? dailyId;
  final String eventName;
  final String progressText;
  final int? threeDaysCoin;
  final int? sevenDaysCoin;

  const JmDailyCheckInfo({
    this.dailyId,
    required this.eventName,
    this.progressText = '',
    this.threeDaysCoin,
    this.sevenDaysCoin,
  });
}

class JmHostProbeResult {
  final String host;
  final int? latencyMs;
  final bool ok;
  final bool isImageHost;

  const JmHostProbeResult({
    required this.host,
    required this.latencyMs,
    required this.ok,
    required this.isImageHost,
  });
}

class JmReadingProgress {
  final String albumId;
  final String albumTitle;
  final String coverUrl;
  final String chapterId;
  final String chapterTitle;
  final int pageIndex;
  final int totalPages;
  final int updatedAt;

  const JmReadingProgress({
    required this.albumId,
    required this.albumTitle,
    required this.coverUrl,
    required this.chapterId,
    required this.chapterTitle,
    required this.pageIndex,
    required this.totalPages,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
    'albumId': albumId,
    'albumTitle': albumTitle,
    'coverUrl': coverUrl,
    'chapterId': chapterId,
    'chapterTitle': chapterTitle,
    'pageIndex': pageIndex,
    'totalPages': totalPages,
    'updatedAt': updatedAt,
  };

  factory JmReadingProgress.fromJson(Map<String, dynamic> m) =>
      JmReadingProgress(
        albumId: (m['albumId'] as String?) ?? '',
        albumTitle: (m['albumTitle'] as String?) ?? '',
        coverUrl: (m['coverUrl'] as String?) ?? '',
        chapterId: (m['chapterId'] as String?) ?? '',
        chapterTitle: (m['chapterTitle'] as String?) ?? '',
        pageIndex: (m['pageIndex'] as int?) ?? 0,
        totalPages: (m['totalPages'] as int?) ?? 0,
        updatedAt: (m['updatedAt'] as int?) ?? 0,
      );
}

class JmOfflineChapterRecord {
  final String albumId;
  final String albumTitle;
  final String coverUrl;
  final String chapterId;
  final String chapterTitle;
  final String dirPath;
  final List<String> filePaths;
  final List<int> stripsCounts;
  final int savedAt;

  const JmOfflineChapterRecord({
    required this.albumId,
    required this.albumTitle,
    required this.coverUrl,
    required this.chapterId,
    required this.chapterTitle,
    required this.dirPath,
    required this.filePaths,
    required this.stripsCounts,
    required this.savedAt,
  });

  String get key => '$albumId:$chapterId';

  Map<String, dynamic> toJson() => {
    'albumId': albumId,
    'albumTitle': albumTitle,
    'coverUrl': coverUrl,
    'chapterId': chapterId,
    'chapterTitle': chapterTitle,
    'dirPath': dirPath,
    'filePaths': filePaths,
    'stripsCounts': stripsCounts,
    'savedAt': savedAt,
  };

  factory JmOfflineChapterRecord.fromJson(Map<String, dynamic> m) =>
      JmOfflineChapterRecord(
        albumId: (m['albumId'] as String?) ?? '',
        albumTitle: (m['albumTitle'] as String?) ?? '',
        coverUrl: (m['coverUrl'] as String?) ?? '',
        chapterId: (m['chapterId'] as String?) ?? '',
        chapterTitle: (m['chapterTitle'] as String?) ?? '',
        dirPath: (m['dirPath'] as String?) ?? '',
        filePaths: ((m['filePaths'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(growable: false),
        stripsCounts: ((m['stripsCounts'] as List?) ?? const [])
            .map((e) => e is num ? e.toInt() : 0)
            .toList(growable: false),
        savedAt: (m['savedAt'] as int?) ?? 0,
      );
}
