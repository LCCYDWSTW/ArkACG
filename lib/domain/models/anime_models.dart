import 'dart:convert';

/// 1. 作品表 (works) — V2 全面接入真实番剧元数据（Bangumi + AniList HD Banner）
class Work {
  final String id;
  final String title;
  final String originalTitle;
  final String description;
  final String score;
  final int year;
  final List<String> categories; // ['all', 'seasonal', 'top', 'movie', 'calendar']
  final int airDay; // 0=周日, 1=周一 ... 6=周六
  final String airTime;
  final String posterUrl; // 高清竖版封面
  final String bannerUrl; // 16:9 高清横版剧照/Banner
  final String customWallpaperPath; // 用户手动指定的本地高清壁纸路径
  final int? bangumiId;
  final int? anilistId;
  final int totalEpisodes;
  final bool featured;
  final bool isUserAdded;
  final int createdAt;

  const Work({
    required this.id,
    required this.title,
    this.originalTitle = '',
    required this.description,
    required this.score,
    this.year = 2026,
    required this.categories,
    required this.airDay,
    required this.airTime,
    this.posterUrl = '',
    this.bannerUrl = '',
    this.customWallpaperPath = '',
    this.bangumiId,
    this.anilistId,
    this.totalEpisodes = 12,
    required this.featured,
    this.isUserAdded = false,
    required this.createdAt,
  });

  bool get hasCustomWallpaper => customWallpaperPath.trim().isNotEmpty;
  bool get hasLandscapeBanner => bannerUrl.trim().startsWith('http');
  bool get hasPoster => posterUrl.trim().startsWith('http');

  Work copyWith({String? customWallpaperPath, String? bannerUrl}) => Work(
        id: id,
        title: title,
        originalTitle: originalTitle,
        description: description,
        score: score,
        year: year,
        categories: categories,
        airDay: airDay,
        airTime: airTime,
        posterUrl: posterUrl,
        bannerUrl: bannerUrl ?? this.bannerUrl,
        customWallpaperPath: customWallpaperPath ?? this.customWallpaperPath,
        bangumiId: bangumiId,
        anilistId: anilistId,
        totalEpisodes: totalEpisodes,
        featured: featured,
        isUserAdded: isUserAdded,
        createdAt: createdAt,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'title': title,
        'original_title': originalTitle,
        'description': description,
        'score': score,
        'year': year,
        'categories': jsonEncode(categories),
        'air_day': airDay,
        'air_time': airTime,
        'poster_url': posterUrl,
        'banner_url': bannerUrl,
        'custom_wallpaper_path': customWallpaperPath,
        'bangumi_id': bangumiId,
        'anilist_id': anilistId,
        'total_episodes': totalEpisodes,
        'featured': featured ? 1 : 0,
        'is_user_added': isUserAdded ? 1 : 0,
        'created_at': createdAt,
      };

  factory Work.fromMap(Map<String, Object?> map) {
    final rawCats = map['categories'] as String? ?? '["all"]';
    final decoded = (jsonDecode(rawCats) as List).cast<String>();
    return Work(
      id: map['id'] as String,
      title: map['title'] as String,
      originalTitle: map['original_title'] as String? ?? '',
      description: map['description'] as String? ?? '',
      score: map['score'] as String? ?? '8.0',
      year: map['year'] as int? ?? 2026,
      categories: decoded,
      airDay: map['air_day'] as int? ?? 1,
      airTime: map['air_time'] as String? ?? '23:00',
      posterUrl: map['poster_url'] as String? ?? '',
      bannerUrl: map['banner_url'] as String? ?? '',
      customWallpaperPath: map['custom_wallpaper_path'] as String? ?? '',
      bangumiId: map['bangumi_id'] as int?,
      anilistId: map['anilist_id'] as int?,
      totalEpisodes: map['total_episodes'] as int? ?? 12,
      featured: (map['featured'] as int? ?? 0) == 1,
      isUserAdded: (map['is_user_added'] as int? ?? 0) == 1,
      createdAt: map['created_at'] as int? ?? 0,
    );
  }
}

/// 2. 集数表 (episodes)
class Episode {
  final String id;
  final String workId;
  final int episodeNumber;
  final String title;
  final int durationSeconds;

  const Episode({
    required this.id,
    required this.workId,
    required this.episodeNumber,
    required this.title,
    required this.durationSeconds,
  });

  Map<String, Object?> toMap() => {
        'id': id,
        'work_id': workId,
        'episode_number': episodeNumber,
        'title': title,
        'duration_seconds': durationSeconds,
      };

  factory Episode.fromMap(Map<String, Object?> map) => Episode(
        id: map['id'] as String,
        workId: map['work_id'] as String,
        episodeNumber: map['episode_number'] as int,
        title: map['title'] as String? ?? '',
        durationSeconds: map['duration_seconds'] as int? ?? 1440,
      );
}

/// 3. 发行版本表 (releases) — 严格区分 BD 原画 / WEB-DL / TV / LOCAL，不与线路混用
class Release {
  final String id;
  final String workId;
  final String releaseType; // 'BD 原画' | 'WEB-DL' | 'TV' | 'LOCAL'
  final String label;
  final String videoSpec;
  final String subGroup;

  const Release({
    required this.id,
    required this.workId,
    required this.releaseType,
    required this.label,
    required this.videoSpec,
    required this.subGroup,
  });

  Map<String, Object?> toMap() => {
        'id': id,
        'work_id': workId,
        'release_type': releaseType,
        'label': label,
        'video_spec': videoSpec,
        'sub_group': subGroup,
      };

  factory Release.fromMap(Map<String, Object?> map) => Release(
        id: map['id'] as String,
        workId: map['work_id'] as String,
        releaseType: map['release_type'] as String,
        label: map['label'] as String? ?? '',
        videoSpec: map['video_spec'] as String? ?? '1080p · HEVC 10bit',
        subGroup: map['sub_group'] as String? ?? '简中 ASS',
      );
}

/// 4. 实际媒体流表 (media_streams)
class MediaStream {
  final String id;
  final String episodeId;
  final String releaseId;
  final String sourceSlotId;
  final String uri;
  final String streamType; // 'local_file' | 'rss_magnet' | 'official_stream'
  final bool isLocal;
  final int createdAt;

  const MediaStream({
    required this.id,
    required this.episodeId,
    required this.releaseId,
    required this.sourceSlotId,
    required this.uri,
    required this.streamType,
    required this.isLocal,
    required this.createdAt,
  });

  Map<String, Object?> toMap() => {
        'id': id,
        'episode_id': episodeId,
        'release_id': releaseId,
        'source_slot_id': sourceSlotId,
        'uri': uri,
        'stream_type': streamType,
        'is_local': isLocal ? 1 : 0,
        'created_at': createdAt,
      };

  factory MediaStream.fromMap(Map<String, Object?> map) => MediaStream(
        id: map['id'] as String,
        episodeId: map['episode_id'] as String,
        releaseId: map['release_id'] as String,
        sourceSlotId: map['source_slot_id'] as String? ?? 'local_direct',
        uri: map['uri'] as String,
        streamType: map['stream_type'] as String? ?? 'local_file',
        isLocal: (map['is_local'] as int? ?? 1) == 1,
        createdAt: map['created_at'] as int? ?? 0,
      );
}

/// 5. 字幕轨表 (subtitle_tracks)
class SubtitleTrackModel {
  final String id;
  final String episodeId;
  final String? releaseId;
  final String label;
  final String language; // 'chs' | 'cht' | 'bilingual' | 'jp' | 'external'
  final String format; // 'ass' | 'ssa' | 'srt' | 'vtt' | 'embedded'
  final String filePath;
  final bool isEmbedded;
  final int? embeddedIndex;
  final bool isConvertedT2s;
  final String sourceSlotId;

  const SubtitleTrackModel({
    required this.id,
    required this.episodeId,
    this.releaseId,
    required this.label,
    required this.language,
    required this.format,
    required this.filePath,
    required this.isEmbedded,
    this.embeddedIndex,
    this.isConvertedT2s = false,
    this.sourceSlotId = 'local_subtitle',
  });

  Map<String, Object?> toMap() => {
        'id': id,
        'episode_id': episodeId,
        'release_id': releaseId,
        'label': label,
        'language': language,
        'format': format,
        'file_path': filePath,
        'is_embedded': isEmbedded ? 1 : 0,
        'embedded_index': embeddedIndex,
        'is_converted_t2s': isConvertedT2s ? 1 : 0,
        'source_slot_id': sourceSlotId,
      };

  factory SubtitleTrackModel.fromMap(Map<String, Object?> map) =>
      SubtitleTrackModel(
        id: map['id'] as String,
        episodeId: map['episode_id'] as String,
        releaseId: map['release_id'] as String?,
        label: map['label'] as String,
        language: map['language'] as String? ?? 'chs',
        format: map['format'] as String? ?? 'ass',
        filePath: map['file_path'] as String? ?? '',
        isEmbedded: (map['is_embedded'] as int? ?? 0) == 1,
        embeddedIndex: map['embedded_index'] as int?,
        isConvertedT2s: (map['is_converted_t2s'] as int? ?? 0) == 1,
        sourceSlotId: map['source_slot_id'] as String? ?? 'local_subtitle',
      );
}

/// 6. 防归零续播进度表 (watch_progress) — 主键为 (work_id, episode_number)，与片源解耦
class WatchProgress {
  final String workId;
  final int episodeNumber;
  final int positionSeconds;
  final int durationSeconds;
  final String lastReleaseType;
  final int updatedAt;

  const WatchProgress({
    required this.workId,
    required this.episodeNumber,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.lastReleaseType,
    required this.updatedAt,
  });

  double get progressRatio {
    if (durationSeconds <= 0) return 0;
    return (positionSeconds / durationSeconds).clamp(0.0, 1.0);
  }

  Map<String, Object?> toMap() => {
        'work_id': workId,
        'episode_number': episodeNumber,
        'position_seconds': positionSeconds,
        'duration_seconds': durationSeconds,
        'last_release_type': lastReleaseType,
        'updated_at': updatedAt,
      };

  factory WatchProgress.fromMap(Map<String, Object?> map) => WatchProgress(
        workId: map['work_id'] as String,
        episodeNumber: map['episode_number'] as int,
        positionSeconds: map['position_seconds'] as int? ?? 0,
        durationSeconds: map['duration_seconds'] as int? ?? 1440,
        lastReleaseType: map['last_release_type'] as String? ?? 'BD 原画',
        updatedAt: map['updated_at'] as int? ?? 0,
      );
}

/// 聚合展示对象（首页/排行/周表/续播共用）
class AnimeShowcaseItem {
  final Work work;
  final List<Release> releases;
  final List<Episode> episodes;
  final WatchProgress? latestProgress;

  const AnimeShowcaseItem({
    required this.work,
    required this.releases,
    required this.episodes,
    this.latestProgress,
  });

  String get primaryEdition {
    if (latestProgress != null && latestProgress!.lastReleaseType.isNotEmpty) {
      return latestProgress!.lastReleaseType;
    }
    return releases.isNotEmpty ? releases.first.releaseType : 'BD 原画';
  }

  String get primarySubGroup {
    return releases.isNotEmpty ? releases.first.subGroup : '简中 ASS';
  }

  int get lastEpisodeNumber => latestProgress?.episodeNumber ?? 1;
  int get lastPositionSeconds => latestProgress?.positionSeconds ?? 0;
  int get lastDurationSeconds => latestProgress?.durationSeconds ?? 1440;
  double get progressRatio => latestProgress?.progressRatio ?? 0.0;
}

/// 个人与网络设置（V3.6 新增实验性首页氛围模糊背景参数与追番收藏持久化）
class AppSettings {
  final double cacheLimitGb; // 2.0 ~ 5.0, default 4.0
  final bool autoClearCacheOnExit;
  final String hwdecMode; // 'd3d11va' | 'd3d11va-copy' | 'auto-safe' | 'no'
  final String preferredGpuHint; // 'NVIDIA'
  final bool defaultT2sEnabled;
  final String proxyMode; // 'smart' | 'direct' | 'system' | 'custom'
  final String customProxyUrl; // e.g. 'http://127.0.0.1:7890'
  final String bangumiBaseUrl; // default 'https://api.bgm.tv'
  final String anilistEndpoint; // default 'https://graphql.anilist.co'
  final String torrServerCustomPath;
  final String customTrackers; // 换行分隔的自定义 BT Tracker，留空使用内置高速公开列表
  // V3.6 实验性功能：首页 Hero 氛围模糊背景
  final bool heroAmbientBlurEnabled;
  final double heroAmbientBlurSigma; // 0.0 ~ 60.0, default 30.0
  final double heroAmbientOpacity; // 0.0 ~ 1.0, default 0.62 (背景通透度)
  // V3.6.2 更新表列数偏好与实验性羽化融合卡片
  final int scheduleColumns; // 5 | 6 | 7 | 8, default 6
  final bool seamlessFadeCardEnabled;
  final double seamlessFadeHeightRatio; // 0.10 ~ 0.35, default 0.22
  // V3.8 实验性功能 #3：排行页画廊风格 ('stacked' 层叠纵深 | 'flat' 平铺分离)
  final String rankingGalleryStyle;
  // V4.4.1 排行榜数据源与年代筛选持久化（默认 Bangumi 近 3 年现代热播，1 秒纯中文直出）
  final String rankingSource; // 'bangumi' (默认) | 'anilist'
  final String anilistAllSubMode; // 'trending' (当下热播) | 'popularity' (人气总榜)
  final String bangumiEraFilter; // 'recent3' (默认近3年) | 'recent10' | 'all'
  final int rankingPrefsVersion; // 2 = V4.4.1 默认迁移标记
  final List<String> favoriteWorkIds;

  const AppSettings({
    this.cacheLimitGb = 4.0,
    this.autoClearCacheOnExit = true,
    this.hwdecMode = 'd3d11va',
    this.preferredGpuHint = 'NVIDIA',
    this.defaultT2sEnabled = false,
    this.proxyMode = 'smart',
    this.customProxyUrl = 'http://127.0.0.1:7890',
    this.bangumiBaseUrl = 'https://api.bgm.tv',
    this.anilistEndpoint = 'https://graphql.anilist.co',
    this.torrServerCustomPath = '',
    this.customTrackers = '',
    this.heroAmbientBlurEnabled = true,
    this.heroAmbientBlurSigma = 30.0,
    this.heroAmbientOpacity = 0.62,
    this.scheduleColumns = 6,
    this.seamlessFadeCardEnabled = false,
    this.seamlessFadeHeightRatio = 0.22,
    this.rankingGalleryStyle = 'stacked',
    this.rankingSource = 'bangumi',
    this.anilistAllSubMode = 'trending',
    this.bangumiEraFilter = 'recent3',
    this.rankingPrefsVersion = 2,
    this.favoriteWorkIds = const [],
  });

  AppSettings copyWith({
    double? cacheLimitGb,
    bool? autoClearCacheOnExit,
    String? hwdecMode,
    String? preferredGpuHint,
    bool? defaultT2sEnabled,
    String? proxyMode,
    String? customProxyUrl,
    String? bangumiBaseUrl,
    String? anilistEndpoint,
    String? torrServerCustomPath,
    String? customTrackers,
    bool? heroAmbientBlurEnabled,
    double? heroAmbientBlurSigma,
    double? heroAmbientOpacity,
    int? scheduleColumns,
    bool? seamlessFadeCardEnabled,
    double? seamlessFadeHeightRatio,
    String? rankingGalleryStyle,
    String? rankingSource,
    String? anilistAllSubMode,
    String? bangumiEraFilter,
    int? rankingPrefsVersion,
    List<String>? favoriteWorkIds,
  }) {
    final normalizedStyle =
        (rankingGalleryStyle ?? this.rankingGalleryStyle) == 'flat'
            ? 'flat'
            : 'stacked';
    final normalizedSource =
        (rankingSource ?? this.rankingSource) == 'anilist'
            ? 'anilist'
            : 'bangumi';
    final normalizedSubMode =
        (anilistAllSubMode ?? this.anilistAllSubMode) == 'popularity'
            ? 'popularity'
            : 'trending';
    final rawEra = bangumiEraFilter ?? this.bangumiEraFilter;
    final normalizedEra = (rawEra == 'all' || rawEra == 'recent10')
        ? rawEra
        : 'recent3';
    return AppSettings(
      cacheLimitGb: (cacheLimitGb ?? this.cacheLimitGb).clamp(2.0, 5.0),
      autoClearCacheOnExit: autoClearCacheOnExit ?? this.autoClearCacheOnExit,
      hwdecMode: hwdecMode ?? this.hwdecMode,
      preferredGpuHint: preferredGpuHint ?? this.preferredGpuHint,
      defaultT2sEnabled: defaultT2sEnabled ?? this.defaultT2sEnabled,
      proxyMode: proxyMode ?? this.proxyMode,
      customProxyUrl: customProxyUrl ?? this.customProxyUrl,
      bangumiBaseUrl: bangumiBaseUrl ?? this.bangumiBaseUrl,
      anilistEndpoint: anilistEndpoint ?? this.anilistEndpoint,
      torrServerCustomPath: torrServerCustomPath ?? this.torrServerCustomPath,
      customTrackers: customTrackers ?? this.customTrackers,
      heroAmbientBlurEnabled:
          heroAmbientBlurEnabled ?? this.heroAmbientBlurEnabled,
      heroAmbientBlurSigma:
          (heroAmbientBlurSigma ?? this.heroAmbientBlurSigma).clamp(0.0, 60.0),
      heroAmbientOpacity:
          (heroAmbientOpacity ?? this.heroAmbientOpacity).clamp(0.0, 1.0),
      scheduleColumns:
          (scheduleColumns ?? this.scheduleColumns).clamp(5, 8).toInt(),
      seamlessFadeCardEnabled:
          seamlessFadeCardEnabled ?? this.seamlessFadeCardEnabled,
      seamlessFadeHeightRatio:
          (seamlessFadeHeightRatio ?? this.seamlessFadeHeightRatio)
              .clamp(0.10, 0.35),
      rankingGalleryStyle: normalizedStyle,
      rankingSource: normalizedSource,
      anilistAllSubMode: normalizedSubMode,
      bangumiEraFilter: normalizedEra,
      rankingPrefsVersion: rankingPrefsVersion ?? this.rankingPrefsVersion,
      favoriteWorkIds: favoriteWorkIds ?? this.favoriteWorkIds,
    );
  }

  Map<String, Object?> toJson() => {
        'cacheLimitGb': cacheLimitGb,
        'autoClearCacheOnExit': autoClearCacheOnExit,
        'hwdecMode': hwdecMode,
        'preferredGpuHint': preferredGpuHint,
        'defaultT2sEnabled': defaultT2sEnabled,
        'proxyMode': proxyMode,
        'customProxyUrl': customProxyUrl,
        'bangumiBaseUrl': bangumiBaseUrl,
        'anilistEndpoint': anilistEndpoint,
        'torrServerCustomPath': torrServerCustomPath,
        'customTrackers': customTrackers,
        'heroAmbientBlurEnabled': heroAmbientBlurEnabled,
        'heroAmbientBlurSigma': heroAmbientBlurSigma,
        'heroAmbientOpacity': heroAmbientOpacity,
        'scheduleColumns': scheduleColumns,
        'seamlessFadeCardEnabled': seamlessFadeCardEnabled,
        'seamlessFadeHeightRatio': seamlessFadeHeightRatio,
        'rankingGalleryStyle': rankingGalleryStyle,
        'rankingSource': rankingSource,
        'anilistAllSubMode': anilistAllSubMode,
        'bangumiEraFilter': bangumiEraFilter,
        'rankingPrefsVersion': rankingPrefsVersion,
        'favoriteWorkIds': favoriteWorkIds,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final prefsVer = (json['rankingPrefsVersion'] as num?)?.toInt() ?? 1;
    final rawSource = json['rankingSource'] as String?;
    final rawEra = json['bangumiEraFilter'] as String?;
    // V4.4.1 一次性轻量迁移：旧版 V4.4.0 默认落在 anilist/all，升级后自动切回 Bangumi 近3年纯中文默认体验
    final migratedSource = prefsVer < 2
        ? 'bangumi'
        : (rawSource == 'anilist' ? 'anilist' : 'bangumi');
    final migratedEra = prefsVer < 2
        ? 'recent3'
        : ((rawEra == 'all' || rawEra == 'recent10') ? rawEra! : 'recent3');

    return AppSettings(
      cacheLimitGb: ((json['cacheLimitGb'] as num?)?.toDouble() ?? 4.0)
          .clamp(2.0, 5.0),
      autoClearCacheOnExit: json['autoClearCacheOnExit'] as bool? ?? true,
      hwdecMode: json['hwdecMode'] as String? ?? 'd3d11va',
      preferredGpuHint: json['preferredGpuHint'] as String? ?? 'NVIDIA',
      defaultT2sEnabled: json['defaultT2sEnabled'] as bool? ?? false,
      proxyMode: json['proxyMode'] as String? ?? 'smart',
      customProxyUrl:
          json['customProxyUrl'] as String? ?? 'http://127.0.0.1:7890',
      bangumiBaseUrl:
          json['bangumiBaseUrl'] as String? ?? 'https://api.bgm.tv',
      anilistEndpoint:
          json['anilistEndpoint'] as String? ?? 'https://graphql.anilist.co',
      torrServerCustomPath: json['torrServerCustomPath'] as String? ?? '',
      customTrackers: json['customTrackers'] as String? ?? '',
      heroAmbientBlurEnabled: json['heroAmbientBlurEnabled'] as bool? ?? true,
      heroAmbientBlurSigma:
          ((json['heroAmbientBlurSigma'] as num?)?.toDouble() ?? 30.0)
              .clamp(0.0, 60.0),
      heroAmbientOpacity:
          ((json['heroAmbientOpacity'] as num?)?.toDouble() ?? 0.62)
              .clamp(0.0, 1.0),
      scheduleColumns:
          ((json['scheduleColumns'] as num?)?.toInt() ?? 6).clamp(5, 8),
      seamlessFadeCardEnabled: json['seamlessFadeCardEnabled'] as bool? ?? false,
      seamlessFadeHeightRatio:
          ((json['seamlessFadeHeightRatio'] as num?)?.toDouble() ?? 0.22)
              .clamp(0.10, 0.35),
      rankingGalleryStyle:
          (json['rankingGalleryStyle'] as String?) == 'flat'
              ? 'flat'
              : 'stacked',
      rankingSource: migratedSource,
      anilistAllSubMode:
          (json['anilistAllSubMode'] as String?) == 'popularity'
              ? 'popularity'
              : 'trending',
      bangumiEraFilter: migratedEra,
      rankingPrefsVersion: 2,
      favoriteWorkIds: (json['favoriteWorkIds'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
    );
  }
}
