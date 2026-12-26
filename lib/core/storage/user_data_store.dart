import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../app/rhodes_theme.dart';
import '../../domain/models/anime_models.dart';
import '../services/bangumi_service.dart';
import '../services/magnet_source_resolver.dart';
import 'legacy_data_migrator.dart';

/// 收藏 / 追番状态枚举
enum CollectionStatus {
  watching('watching', '在看'),
  wish('wish', '想看'),
  watched('watched', '看过');

  const CollectionStatus(this.key, this.label);
  final String key;
  final String label;

  static CollectionStatus fromKey(String? raw) {
    return switch (raw) {
      'wish' => CollectionStatus.wish,
      'watched' => CollectionStatus.watched,
      _ => CollectionStatus.watching,
    };
  }
}

/// 个人资料配置 (`profile.json`)
class UserProfile {
  const UserProfile({
    this.nickname = defaultNickname,
    this.signature = defaultSignature,
    this.avatarPath = '',
    this.bannerPath = '',
    this.bannerAlignY = 0.0,
  });

  static const String defaultNickname = '默认用户';
  static const String defaultSignature = '高清本地动漫播放器';

  final String nickname;
  final String signature;
  final String avatarPath;
  final String bannerPath;

  /// 横幅壁纸纵向构图焦点对齐值：`[-1.0, 1.0]`（`-0.65` 偏上 / `0.0` 居中 / `0.65` 偏下）
  final double bannerAlignY;

  bool get hasCustomAvatar =>
      avatarPath.trim().isNotEmpty && File(avatarPath).existsSync();
  bool get hasCustomBanner =>
      bannerPath.trim().isNotEmpty && File(bannerPath).existsSync();

  UserProfile copyWith({
    String? nickname,
    String? signature,
    String? avatarPath,
    String? bannerPath,
    double? bannerAlignY,
  }) =>
      UserProfile(
        nickname: nickname ?? this.nickname,
        signature: signature ?? this.signature,
        avatarPath: avatarPath ?? this.avatarPath,
        bannerPath: bannerPath ?? this.bannerPath,
        bannerAlignY:
            (bannerAlignY ?? this.bannerAlignY).clamp(-1.0, 1.0).toDouble(),
      );

  Map<String, dynamic> toJson() => {
        'nickname': nickname,
        'signature': signature,
        'avatarPath': avatarPath,
        'bannerPath': bannerPath,
        'bannerAlignY': double.parse(bannerAlignY.clamp(-1.0, 1.0).toStringAsFixed(3)),
      };

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    final rawNick = (json['nickname'] as String? ?? '').trim();
    final rawSig = (json['signature'] as String? ?? '').trim();
    final migratedNick = rawNick.isEmpty || rawNick == '罗德岛博士'
        ? defaultNickname
        : rawNick;
    final migratedSig =
        rawSig.isEmpty || rawSig == '零广告 · 原画直出 · 私人高清动漫终端'
            ? defaultSignature
            : rawSig;
    final alignY = ((json['bannerAlignY'] as num?)?.toDouble() ?? 0.0)
        .clamp(-1.0, 1.0)
        .toDouble();
    return UserProfile(
      nickname: migratedNick,
      signature: migratedSig,
      avatarPath: json['avatarPath'] as String? ?? '',
      bannerPath: json['bannerPath'] as String? ?? '',
      bannerAlignY: alignY,
    );
  }
}

/// 收藏条目 (`collections.json`)
class CollectionEntry {
  const CollectionEntry({
    required this.subjectId,
    this.bangumiId,
    required this.title,
    this.originalTitle = '',
    this.posterUrl = '',
    this.bannerUrl = '',
    this.airDate = '',
    this.score = '暂无',
    this.year = 2026,
    this.totalEpisodes = 12,
    required this.status,
    required this.bookmarkedAt,
  });

  final String subjectId;
  final int? bangumiId;
  final String title;
  final String originalTitle;
  final String posterUrl;
  final String bannerUrl;
  final String airDate;
  final String score;
  final int year;
  final int totalEpisodes;
  final CollectionStatus status;
  final int bookmarkedAt;

  CollectionEntry copyWith({
    CollectionStatus? status,
    int? bookmarkedAt,
    String? posterUrl,
    String? airDate,
  }) =>
      CollectionEntry(
        subjectId: subjectId,
        bangumiId: bangumiId,
        title: title,
        originalTitle: originalTitle,
        posterUrl: posterUrl ?? this.posterUrl,
        bannerUrl: bannerUrl,
        airDate: airDate ?? this.airDate,
        score: score,
        year: year,
        totalEpisodes: totalEpisodes,
        status: status ?? this.status,
        bookmarkedAt: bookmarkedAt ?? this.bookmarkedAt,
      );

  AnimeShowcaseItem toShowcaseItem() {
    final work = Work(
      id: subjectId,
      title: title,
      originalTitle: originalTitle,
      description: '',
      score: score,
      year: year,
      categories: const ['all'],
      airDay: 1,
      airTime: airDate.isNotEmpty ? airDate : '$year',
      posterUrl: posterUrl,
      bannerUrl: bannerUrl,
      bangumiId: bangumiId,
      totalEpisodes: totalEpisodes > 0 ? totalEpisodes : 12,
      featured: false,
      createdAt: bookmarkedAt,
    );
    final epCount = work.totalEpisodes.clamp(1, 36);
    return AnimeShowcaseItem(
      work: work,
      releases: const [],
      episodes: List.generate(
        epCount,
        (i) => Episode(
          id: '${work.id}_ep_${i + 1}',
          workId: work.id,
          episodeNumber: i + 1,
          title: '第 ${(i + 1).toString().padLeft(2, '0')} 集',
          durationSeconds: 1440,
        ),
      ),
    );
  }

  Map<String, dynamic> toJson() => {
        'subjectId': subjectId,
        'bangumiId': bangumiId,
        'title': title,
        'originalTitle': originalTitle,
        'posterUrl': posterUrl,
        'bannerUrl': bannerUrl,
        'airDate': airDate,
        'score': score,
        'year': year,
        'totalEpisodes': totalEpisodes,
        'status': status.key,
        'bookmarkedAt': bookmarkedAt,
      };

  factory CollectionEntry.fromJson(Map<String, dynamic> json) =>
      CollectionEntry(
        subjectId: json['subjectId'] as String? ?? '',
        bangumiId: json['bangumiId'] as int?,
        title: json['title'] as String? ?? '',
        originalTitle: json['originalTitle'] as String? ?? '',
        posterUrl: json['posterUrl'] as String? ?? '',
        bannerUrl: json['bannerUrl'] as String? ?? '',
        airDate: json['airDate'] as String? ?? '',
        score: json['score'] as String? ?? '暂无',
        year: (json['year'] as num?)?.toInt() ?? 2026,
        totalEpisodes: (json['totalEpisodes'] as num?)?.toInt() ?? 12,
        status: CollectionStatus.fromKey(json['status'] as String?),
        bookmarkedAt: (json['bookmarkedAt'] as num?)?.toInt() ?? 0,
      );

  /// 按收藏时间分组：今天 / 近 7 天 / 更早（组内按最新收藏倒序）
  static Map<String, List<CollectionEntry>> groupByTime(
    List<CollectionEntry> entries, {
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final todayStart = DateTime(ref.year, ref.month, ref.day);
    final weekStart = todayStart.subtract(const Duration(days: 6));

    final sorted = List<CollectionEntry>.from(entries)
      ..sort((a, b) => b.bookmarkedAt.compareTo(a.bookmarkedAt));

    final today = <CollectionEntry>[];
    final recent7 = <CollectionEntry>[];
    final earlier = <CollectionEntry>[];

    for (final e in sorted) {
      final dt = DateTime.fromMillisecondsSinceEpoch(e.bookmarkedAt);
      if (!dt.isBefore(todayStart)) {
        today.add(e);
      } else if (!dt.isBefore(weekStart)) {
        recent7.add(e);
      } else {
        earlier.add(e);
      }
    }

    final result = <String, List<CollectionEntry>>{};
    if (today.isNotEmpty) result['今天'] = today;
    if (recent7.isNotEmpty) result['近 7 天'] = recent7;
    if (earlier.isNotEmpty) result['更早'] = earlier;
    return result;
  }

  /// 按放送季度分组：2026年秋 / 2026年夏 / ... / 更早 / 未知季度
  static Map<String, List<CollectionEntry>> groupBySeason(
    List<CollectionEntry> entries, {
    int earliestNamedYear = 2022,
  }) {
    final sorted = List<CollectionEntry>.from(entries)
      ..sort((a, b) => b.bookmarkedAt.compareTo(a.bookmarkedAt));

    final buckets = <String, List<CollectionEntry>>{};
    final orderKeys = <String, int>{};

    for (final e in sorted) {
      final parsed = DateTime.tryParse(e.airDate.trim());
      if (parsed != null && parsed.year >= earliestNamedYear) {
        final q = AnimeSeasonQuarter.current(parsed);
        final label = q.shortLabel;
        buckets.putIfAbsent(label, () => <CollectionEntry>[]).add(e);
        orderKeys[label] = parsed.year * 10 + q.quarter;
      } else if (parsed != null && parsed.year > 1960) {
        buckets.putIfAbsent('更早', () => <CollectionEntry>[]).add(e);
        orderKeys['更早'] = 1;
      } else {
        buckets.putIfAbsent('未知季度', () => <CollectionEntry>[]).add(e);
        orderKeys['未知季度'] = 0;
      }
    }

    final orderedLabels = buckets.keys.toList()
      ..sort((a, b) => (orderKeys[b] ?? 0).compareTo(orderKeys[a] ?? 0));

    return {
      for (final label in orderedLabels) label: buckets[label]!,
    };
  }
}

/// 单番播放断点与片源记忆 (`playback_history.json`)
class PlaybackMemoryEntry {
  const PlaybackMemoryEntry({
    required this.subjectId,
    this.bangumiId,
    required this.title,
    this.originalTitle = '',
    this.posterUrl = '',
    this.bannerUrl = '',
    this.score = '暂无',
    this.year = 2026,
    this.totalEpisodes = 12,
    required this.episodeNumber,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.sourceMode, // 'online' | 'bt' | 'local'
    this.routeName = '', // 在线站点名或 BT 字幕组名
    this.roadIndex = 0,
    this.localVideoPath = '',
    required this.updatedAt,
  });

  final String subjectId;
  final int? bangumiId;
  final String title;
  final String originalTitle;
  final String posterUrl;
  final String bannerUrl;
  final String score;
  final int year;
  final int totalEpisodes;
  final int episodeNumber;
  final int positionSeconds;
  final int durationSeconds;
  final String sourceMode;
  final String routeName;
  final int roadIndex;
  final String localVideoPath;
  final int updatedAt;

  double get progressRatio {
    if (durationSeconds <= 0) return 0.0;
    return (positionSeconds / durationSeconds).clamp(0.0, 1.0);
  }

  /// 是否满足自动断点续播条件：已播超过 10 秒且未接近片尾（距离片尾 > 30 秒）
  bool get shouldAutoResume {
    if (positionSeconds <= 10) return false;
    if (durationSeconds > 60 && positionSeconds >= durationSeconds - 30) {
      return false;
    }
    return true;
  }

  String get sourceRouteBadge {
    final modeTag = switch (sourceMode) {
      'bt' => 'BT',
      'local' => '本地',
      _ => '在线',
    };
    if (routeName.trim().isEmpty) return modeTag;
    return '$modeTag · ${routeName.trim()}';
  }

  AnimeShowcaseItem toShowcaseItem() {
    final work = Work(
      id: subjectId,
      title: title,
      originalTitle: originalTitle,
      description: '',
      score: score,
      year: year,
      categories: const ['all'],
      airDay: 1,
      airTime: '$year',
      posterUrl: posterUrl,
      bannerUrl: bannerUrl,
      bangumiId: bangumiId,
      totalEpisodes: totalEpisodes > 0 ? totalEpisodes : 12,
      featured: false,
      createdAt: updatedAt,
    );
    final epCount = work.totalEpisodes.clamp(1, 36);
    return AnimeShowcaseItem(
      work: work,
      releases: const [],
      episodes: List.generate(
        epCount,
        (i) => Episode(
          id: '${work.id}_ep_${i + 1}',
          workId: work.id,
          episodeNumber: i + 1,
          title: '第 ${(i + 1).toString().padLeft(2, '0')} 集',
          durationSeconds: durationSeconds > 0 ? durationSeconds : 1440,
        ),
      ),
      latestProgress: WatchProgress(
        workId: subjectId,
        episodeNumber: episodeNumber,
        positionSeconds: positionSeconds,
        durationSeconds: durationSeconds > 0 ? durationSeconds : 1440,
        lastReleaseType: sourceRouteBadge,
        updatedAt: updatedAt,
      ),
    );
  }

  Map<String, dynamic> toJson() => {
        'subjectId': subjectId,
        'bangumiId': bangumiId,
        'title': title,
        'originalTitle': originalTitle,
        'posterUrl': posterUrl,
        'bannerUrl': bannerUrl,
        'score': score,
        'year': year,
        'totalEpisodes': totalEpisodes,
        'episodeNumber': episodeNumber,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'sourceMode': sourceMode,
        'routeName': routeName,
        'roadIndex': roadIndex,
        'localVideoPath': localVideoPath,
        'updatedAt': updatedAt,
      };

  factory PlaybackMemoryEntry.fromJson(Map<String, dynamic> json) =>
      PlaybackMemoryEntry(
        subjectId: json['subjectId'] as String? ?? '',
        bangumiId: json['bangumiId'] as int?,
        title: json['title'] as String? ?? '',
        originalTitle: json['originalTitle'] as String? ?? '',
        posterUrl: json['posterUrl'] as String? ?? '',
        bannerUrl: json['bannerUrl'] as String? ?? '',
        score: json['score'] as String? ?? '暂无',
        year: (json['year'] as num?)?.toInt() ?? 2026,
        totalEpisodes: (json['totalEpisodes'] as num?)?.toInt() ?? 12,
        episodeNumber: (json['episodeNumber'] as num?)?.toInt() ?? 1,
        positionSeconds: (json['positionSeconds'] as num?)?.toInt() ?? 0,
        durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 1440,
        sourceMode: json['sourceMode'] as String? ?? 'online',
        routeName: json['routeName'] as String? ?? '',
        roadIndex: (json['roadIndex'] as num?)?.toInt() ?? 0,
        localVideoPath: json['localVideoPath'] as String? ?? '',
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

/// V4.0 模块 A：统一持久化用户数据底座（ApplicationSupportDirectory/ArkACG/）
/// 独立于编译产物目录，升级/重编译 `anime_client.exe` 绝不覆盖丢失用户数据。
class UserDataStore {
  UserDataStore._({
    required this.rootDir,
    required this.profileDir,
    required this.backdropsDir,
    required this.screenshotsDir,
  });

  static const Set<String> imageExtensions = {'.png', '.jpg', '.jpeg', '.webp'};
  static const int maxSearchHistoryCount = 20;

  final Directory rootDir;
  final Directory profileDir;
  final Directory backdropsDir;
  final Directory screenshotsDir;

  UserProfile _profile = const UserProfile();
  AppThemeConfig _themeConfig = AppThemeConfig.defaultConfig;
  BtSourcePriority _btSourcePriority = BtSourcePriority.balanced;
  final Map<String, CollectionEntry> _collections = {};
  final Map<String, PlaybackMemoryEntry> _playbackHistory = {};
  List<String> _searchHistory = [];

  UserProfile get profile => _profile;
  AppThemeConfig get themeConfig => _themeConfig;
  BtSourcePriority get btSourcePriority => _btSourcePriority;
  List<CollectionEntry> get collections {
    final list = _collections.values.toList()
      ..sort((a, b) => b.bookmarkedAt.compareTo(a.bookmarkedAt));
    return list;
  }

  List<PlaybackMemoryEntry> get playbackHistory {
    final list = _playbackHistory.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  List<String> get searchHistory => List.unmodifiable(_searchHistory);

  File get _profileFile => File(p.join(rootDir.path, 'profile.json'));
  File get _themeFile => File(p.join(rootDir.path, 'theme.json'));
  File get _btPrefsFile => File(p.join(rootDir.path, 'bt_preferences.json'));
  File get _collectionsFile => File(p.join(rootDir.path, 'collections.json'));
  File get _playbackFile =>
      File(p.join(rootDir.path, 'playback_history.json'));
  File get _searchFile => File(p.join(rootDir.path, 'search_history.json'));

  static Future<UserDataStore> open({
    Directory? customRootDir,
    List<Directory>? legacySupportDirs,
  }) async {
    Directory? supportDir;
    final Directory root;
    if (customRootDir != null) {
      root = customRootDir;
      supportDir = customRootDir.parent;
    } else {
      supportDir = await getApplicationSupportDirectory();
      root = Directory(p.join(supportDir.path, 'ArkACG'));
    }

    final profileDir = Directory(p.join(root.path, 'profile'));
    final backdropsDir = Directory(p.join(root.path, 'player_backdrops'));
    final screenshotsDir = Directory(p.join(root.path, 'screenshots'));

    for (final d in [root, profileDir, backdropsDir, screenshotsDir]) {
      if (!d.existsSync()) {
        await d.create(recursive: true);
      }
    }

    if (customRootDir == null || legacySupportDirs != null) {
      await LegacyDataMigrator.migrateLegacyUserDataIfNeeded(
        targetArkDir: root,
        currentSupportDir: supportDir,
        customLegacySupportDirs: legacySupportDirs,
      );
    }

    final store = UserDataStore._(
      rootDir: root,
      profileDir: profileDir,
      backdropsDir: backdropsDir,
      screenshotsDir: screenshotsDir,
    );
    await store._loadAll();
    return store;
  }

  Future<void> _loadAll() async {
    // 1. profile.json
    try {
      if (_profileFile.existsSync()) {
        final decoded =
            jsonDecode(await _profileFile.readAsString()) as Map<String, dynamic>;
        _profile = UserProfile.fromJson(decoded);
      }
    } catch (_) {}

    // 2. collections.json
    try {
      if (_collectionsFile.existsSync()) {
        final decoded =
            jsonDecode(await _collectionsFile.readAsString()) as List<dynamic>;
        _collections.clear();
        for (final raw in decoded) {
          if (raw is Map<String, dynamic>) {
            final entry = CollectionEntry.fromJson(raw);
            if (entry.subjectId.isNotEmpty) {
              _collections[entry.subjectId] = entry;
            }
          }
        }
      }
    } catch (_) {}

    // 3. playback_history.json
    try {
      if (_playbackFile.existsSync()) {
        final decoded =
            jsonDecode(await _playbackFile.readAsString()) as List<dynamic>;
        _playbackHistory.clear();
        for (final raw in decoded) {
          if (raw is Map<String, dynamic>) {
            final entry = PlaybackMemoryEntry.fromJson(raw);
            if (entry.subjectId.isNotEmpty) {
              _playbackHistory[entry.subjectId] = entry;
            }
          }
        }
      }
    } catch (_) {}

    // 4. search_history.json
    try {
      if (_searchFile.existsSync()) {
        final decoded =
            jsonDecode(await _searchFile.readAsString()) as List<dynamic>;
        _searchHistory = decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toSet()
            .take(maxSearchHistoryCount)
            .toList();
      }
    } catch (_) {}

    // 5. theme.json (V4.3 全站调色盘与明暗基调)
    try {
      if (_themeFile.existsSync()) {
        final decoded =
            jsonDecode(await _themeFile.readAsString()) as Map<String, dynamic>;
        _themeConfig = AppThemeConfig.fromJson(decoded);
      }
    } catch (_) {}

    // 6. bt_preferences.json (V4.3.3 BT 优先级记忆)
    try {
      if (_btPrefsFile.existsSync()) {
        final decoded =
            jsonDecode(await _btPrefsFile.readAsString()) as Map<String, dynamic>;
        _btSourcePriority =
            BtSourcePriority.fromKey(decoded['priority'] as String?);
      }
    } catch (_) {}
  }

  Future<void> _writeJsonAtomic(File file, Object data) async {
    final tmp = File('${file.path}.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(data);
    await tmp.writeAsString(encoded, flush: true);
    if (file.existsSync()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  // ==================== 1. Profile ====================

  Future<void> updateProfile({
    String? nickname,
    String? signature,
    double? bannerAlignY,
  }) async {
    _profile = _profile.copyWith(
      nickname: nickname?.trim().isNotEmpty == true ? nickname!.trim() : null,
      signature:
          signature?.trim().isNotEmpty == true ? signature!.trim() : null,
      bannerAlignY: bannerAlignY,
    );
    await _writeJsonAtomic(_profileFile, _profile.toJson());
  }

  Future<String> importAvatarFile(String sourcePath) async {
    final ext = p.extension(sourcePath).toLowerCase();
    final safeExt = imageExtensions.contains(ext) ? ext : '.png';
    final destPath = p.join(
      profileDir.path,
      'avatar_${DateTime.now().millisecondsSinceEpoch}$safeExt',
    );
    await File(sourcePath).copy(destPath);
    // 清理旧头像副本防冗余堆积
    final oldPath = _profile.avatarPath;
    _profile = _profile.copyWith(avatarPath: destPath);
    await _writeJsonAtomic(_profileFile, _profile.toJson());
    if (oldPath.isNotEmpty &&
        oldPath != destPath &&
        p.isWithin(profileDir.path, oldPath)) {
      try {
        final f = File(oldPath);
        if (f.existsSync()) await f.delete();
      } catch (_) {}
    }
    return destPath;
  }

  Future<String> importBannerFile(String sourcePath) async {
    final ext = p.extension(sourcePath).toLowerCase();
    final safeExt = imageExtensions.contains(ext) ? ext : '.jpg';
    final destPath = p.join(
      profileDir.path,
      'banner_${DateTime.now().millisecondsSinceEpoch}$safeExt',
    );
    await File(sourcePath).copy(destPath);
    final oldPath = _profile.bannerPath;
    _profile = _profile.copyWith(bannerPath: destPath);
    await _writeJsonAtomic(_profileFile, _profile.toJson());
    if (oldPath.isNotEmpty &&
        oldPath != destPath &&
        p.isWithin(profileDir.path, oldPath)) {
      try {
        final f = File(oldPath);
        if (f.existsSync()) await f.delete();
      } catch (_) {}
    }
    return destPath;
  }

  Future<void> clearCustomBanner() async {
    final oldPath = _profile.bannerPath;
    _profile = _profile.copyWith(bannerPath: '');
    await _writeJsonAtomic(_profileFile, _profile.toJson());
    if (oldPath.isNotEmpty && p.isWithin(profileDir.path, oldPath)) {
      try {
        final f = File(oldPath);
        if (f.existsSync()) await f.delete();
      } catch (_) {}
    }
  }

  // ==================== 2. Player Backdrops ====================

  List<File> listUserBackdropFiles() {
    if (!backdropsDir.existsSync()) return const [];
    final files = backdropsDir
        .listSync(followLinks: false)
        .whereType<File>()
        .where((f) => imageExtensions.contains(p.extension(f.path).toLowerCase()))
        .toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return files;
  }

  Future<List<File>> importBackdropFiles(Iterable<String> sourcePaths) async {
    final imported = <File>[];
    int seq = 0;
    for (final src in sourcePaths) {
      final f = File(src);
      if (!f.existsSync()) continue;
      final ext = p.extension(src).toLowerCase();
      if (!imageExtensions.contains(ext)) continue;
      final ts = DateTime.now().millisecondsSinceEpoch;
      final destPath = p.join(backdropsDir.path, 'backdrop_${ts}_${seq++}$ext');
      final copied = await f.copy(destPath);
      imported.add(copied);
    }
    return imported;
  }

  Future<void> deleteBackdropFile(String filePath) async {
    if (!p.isWithin(backdropsDir.path, filePath)) return;
    final f = File(filePath);
    if (f.existsSync()) {
      await f.delete();
    }
  }

  // ==================== 3. Screenshots ====================

  Future<File> saveScreenshotBytes(
    Uint8List pngBytes, {
    required String animeTitle,
    required int episodeNumber,
  }) async {
    final safeTitle = animeTitle
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim()
        .replaceAll(RegExp(r'\s+'), '_');
    final prefix = safeTitle.isEmpty
        ? 'ArkACG'
        : (safeTitle.length > 28 ? safeTitle.substring(0, 28) : safeTitle);
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    final epStr = 'EP${episodeNumber.toString().padLeft(2, '0')}';
    final filePath =
        p.join(screenshotsDir.path, '${prefix}_${epStr}_$stamp.png');
    final file = File(filePath);
    await file.writeAsBytes(pngBytes, flush: true);
    return file;
  }

  Future<File?> copyScreenshotToBackdrops(String screenshotPath) async {
    final imported = await importBackdropFiles([screenshotPath]);
    return imported.isNotEmpty ? imported.first : null;
  }

  // ==================== 4. Collections ====================

  CollectionEntry? getCollection(String subjectId) => _collections[subjectId];

  Future<void> setCollection(
    AnimeShowcaseItem item,
    CollectionStatus? status,
  ) async {
    final id = item.work.id;
    if (status == null) {
      _collections.remove(id);
    } else {
      final existing = _collections[id];
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final airDateCandidate =
          RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(item.work.airTime.trim())
              ? item.work.airTime.trim()
              : (existing?.airDate ?? '');
      _collections[id] = CollectionEntry(
        subjectId: id,
        bangumiId: item.work.bangumiId ?? existing?.bangumiId,
        title: item.work.title,
        originalTitle: item.work.originalTitle,
        posterUrl: item.work.posterUrl.isNotEmpty
            ? item.work.posterUrl
            : (existing?.posterUrl ?? ''),
        bannerUrl: item.work.bannerUrl.isNotEmpty
            ? item.work.bannerUrl
            : (existing?.bannerUrl ?? ''),
        airDate: airDateCandidate,
        score: item.work.score,
        year: item.work.year,
        totalEpisodes: item.work.totalEpisodes,
        status: status,
        bookmarkedAt: existing?.bookmarkedAt ?? nowMs,
      );
    }
    await _writeJsonAtomic(
      _collectionsFile,
      collections.map((e) => e.toJson()).toList(),
    );
  }

  Future<void> removeCollection(String subjectId) async {
    if (_collections.remove(subjectId) != null) {
      await _writeJsonAtomic(
        _collectionsFile,
        collections.map((e) => e.toJson()).toList(),
      );
    }
  }

  int countByStatus(CollectionStatus status) =>
      _collections.values.where((e) => e.status == status).length;

  // ==================== 5. Playback History & Source Memory ====================

  PlaybackMemoryEntry? getPlaybackMemory(String subjectId) =>
      _playbackHistory[subjectId];

  Future<void> savePlaybackMemory(PlaybackMemoryEntry entry) async {
    if (entry.subjectId.isEmpty) return;
    _playbackHistory[entry.subjectId] = entry;
    await _writeJsonAtomic(
      _playbackFile,
      playbackHistory.map((e) => e.toJson()).toList(),
    );
  }

  Future<void> removePlaybackMemory(String subjectId) async {
    if (_playbackHistory.remove(subjectId) != null) {
      await _writeJsonAtomic(
        _playbackFile,
        playbackHistory.map((e) => e.toJson()).toList(),
      );
    }
  }

  // ==================== 6. Search History ====================

  Future<void> addSearchHistory(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return;
    _searchHistory.removeWhere((e) => e.toLowerCase() == q.toLowerCase());
    _searchHistory.insert(0, q);
    if (_searchHistory.length > maxSearchHistoryCount) {
      _searchHistory = _searchHistory.take(maxSearchHistoryCount).toList();
    }
    await _writeJsonAtomic(_searchFile, _searchHistory);
  }

  Future<void> removeSearchHistory(String keyword) async {
    _searchHistory.remove(keyword);
    await _writeJsonAtomic(_searchFile, _searchHistory);
  }

  Future<void> clearSearchHistory() async {
    _searchHistory = [];
    await _writeJsonAtomic(_searchFile, _searchHistory);
  }

  // ==================== 7. V4.3 Theme & Palette ====================

  Future<void> saveThemeConfig(AppThemeConfig config) async {
    _themeConfig = config;
    await _writeJsonAtomic(_themeFile, _themeConfig.toJson());
  }

  // ==================== 8. V4.3.3 BT Priority Preference ====================

  Future<void> saveBtSourcePriority(BtSourcePriority priority) async {
    _btSourcePriority = priority;
    await _writeJsonAtomic(_btPrefsFile, {'priority': priority.key});
  }
}
