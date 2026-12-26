import 'dart:async';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/cache/temp_cache_manager.dart';
import '../core/database/app_database.dart';
import '../core/kazumi/kazumi_engine.dart';
import '../core/kazumi/kazumi_rule.dart';
import '../core/kazumi/webview_sniffer.dart';
import '../core/network/cached_image_provider.dart';
import '../core/network/proxy_http_client.dart';
import '../core/player/gpu_detector.dart';
import '../core/player/mpv_player_service.dart';
import '../core/services/anilist_service.dart';
import '../core/services/bangumi_service.dart';
import '../core/services/magnet_source_resolver.dart';
import '../core/storage/user_data_store.dart';
import '../core/streaming/torrserver_manager.dart';
import '../domain/models/anime_models.dart';
import '../domain/slots/provider_slots.dart';
import 'rhodes_theme.dart';
import '../plugins/builtin_slots.dart';

/// 全局应用核心控制器（V2.1）：
/// - 严格锁死 Bangumi 简体中文元数据（name_cn + 中文 summary），绝对禁止 AniList 覆盖文本
/// - AniList 仅用于按原名匹配高清 16:9 横版 bannerImage URL
/// - 首屏 5 部严格筛选“已开播 + 高分 + 拥有完整中文标题与中文简介”的热门番剧
/// - 支持用户为任意番剧手动指定本地高清壁纸并持久化到 SQLite
class AppController extends ChangeNotifier {
  AppController._({
    required this.db,
    required this.userDataStore,
    required this.cacheManager,
    required this._gpuInfo,
    required this.mpvService,
    required this.bangumiService,
    required this.anilistService,
    required this.torrServer,
    required this._settings,
    required this._dbItems,
    required this._cacheStats,
    required this._slots,
    required this._kazumiRules,
  }) : themeConfigNotifier = ValueNotifier<AppThemeConfig>(
          userDataStore.themeConfig,
        );

  @visibleForTesting
  static AppController createForTest({
    required AppDatabase db,
    required UserDataStore userDataStore,
    required TempCacheManager cacheManager,
    AppSettings settings = const AppSettings(),
  }) {
    final bgm = BangumiService(cacheManager: cacheManager);
    final ani = AniListService(
      cacheManager: cacheManager,
      endpoint: settings.anilistEndpoint,
    );
    final torr = TorrServerManager(cacheManager: cacheManager);
    final mpv = MpvPlayerService(
      cacheManager: cacheManager,
      gpuInfo: GpuEnvironmentInfo.unknown,
      hwdecMode: settings.hwdecMode,
      enableNativePlayer: false,
    );
    return AppController._(
      db: db,
      userDataStore: userDataStore,
      cacheManager: cacheManager,
      gpuInfo: GpuEnvironmentInfo.unknown,
      mpvService: mpv,
      bangumiService: bgm,
      anilistService: ani,
      torrServer: torr,
      settings: settings,
      dbItems: const [],
      cacheStats: const CacheStats(
        usedBytes: 0,
        limitBytes: 4 * 1024 * 1024 * 1024,
        fileCount: 0,
      ),
      slots: const [],
      kazumiRules: const [],
    );
  }

  final AppDatabase db;
  final UserDataStore userDataStore;
  final TempCacheManager cacheManager;
  GpuEnvironmentInfo _gpuInfo;
  final MpvPlayerService mpvService;
  final BangumiService bangumiService;
  final AniListService anilistService;
  final TorrServerManager torrServer;
  final ValueNotifier<AppThemeConfig> themeConfigNotifier;
  Timer? _themePersistDebounce;
  AppThemeConfig? _pendingThemeConfig;

  AppSettings _settings;
  List<AnimeShowcaseItem> _dbItems;
  CacheStats _cacheStats;
  List<SlotConfig> _slots;
  List<KazumiRule> _kazumiRules;
  String? _attachedLocalSubPath;

  bool _isLoadingCatalog = true;
  String _catalogSourceStatus = '正在同步番剧库...';
  List<AnimeShowcaseItem> _heroItems = const [];
  final Map<String, List<AnimeShowcaseItem>> _bangumiRankingBuckets = {};
  final Map<String, List<AniListMediaEntry>> _anilistMediaBuckets = {};
  final Map<String, List<AnimeShowcaseItem>> _anilistShowcaseBuckets = {};
  final Map<String, DateTime> _rankingBucketFetchedAt = {};
  final Set<String> _anilistEnrichingKeys = <String>{};
  static const Duration rankingCacheTtl = Duration(minutes: 15);

  /// 15 分钟有效期的排行内存缓存命中判断
  bool isRankingBucketFresh(String bucketKey, {DateTime? now}) {
    final ts = _rankingBucketFetchedAt[bucketKey];
    if (ts == null) return false;
    final ref = now ?? DateTime.now();
    return ref.difference(ts) < rankingCacheTtl;
  }

  @visibleForTesting
  void seedRankingBucketForTest(
    String tab,
    List<AnimeShowcaseItem> items, {
    String source = 'bangumi',
    DateTime? fetchedAt,
  }) {
    final key = source == 'anilist'
        ? _anilistBucketKey(tab)
        : _bangumiBucketKey(tab);
    if (source == 'anilist') {
      _anilistShowcaseBuckets[key] = items;
    } else {
      _bangumiRankingBuckets[key] = items;
    }
    _rankingBucketFetchedAt[key] = fetchedAt ?? DateTime.now();
  }
  String _rankingSortMode = 'heat'; // 'heat' | 'rank'
  bool _isLoadingRankingMode = false;
  String? _rankingError;
  List<AnimeShowcaseItem> _calendarItemsJapanese = const [];
  List<AnimeShowcaseItem> _calendarItemsAll = const [];
  final Map<String, List<AnimeShowcaseItem>> _seasonScheduleCache = {};
  AnimeSeasonQuarter _selectedPastQuarter =
      AnimeSeasonQuarter.latestCompleted();
  bool _isLoadingPastQuarter = false;

  GpuEnvironmentInfo get gpuInfo => _gpuInfo;
  AppSettings get settings => _settings;
  List<AnimeShowcaseItem> get dbItems => _dbItems;
  CacheStats get cacheStats => _cacheStats;
  List<SlotConfig> get slots => _slots;
  List<KazumiRule> get kazumiRules => _kazumiRules;
  List<KazumiRule> get enabledKazumiRules =>
      _kazumiRules.where((r) => r.enabled).toList();
  String? get attachedLocalSubPath => _attachedLocalSubPath;

  bool get isLoadingCatalog => _isLoadingCatalog;
  String get catalogSourceStatus => _catalogSourceStatus;
  List<AnimeShowcaseItem> get featuredItems => _heroItems;
  List<AnimeShowcaseItem> get calendarItems => _calendarItemsJapanese;
  List<AnimeShowcaseItem> get calendarItemsAll => _calendarItemsAll;
  AnimeSeasonQuarter get selectedPastQuarter => _selectedPastQuarter;
  bool get isLoadingPastQuarter => _isLoadingPastQuarter;
  String get rankingSortMode => _rankingSortMode;
  String get rankingSource => _settings.rankingSource;
  String get anilistAllSubMode => _settings.anilistAllSubMode;
  String get bangumiEraFilter => _settings.bangumiEraFilter;
  bool get isLoadingRankingMode => _isLoadingRankingMode;
  String? get rankingError => _rankingError;

  String _bangumiBucketKey(
    String tab, {
    String? mode,
    String? era,
    AnimeSeasonQuarter? pastQuarter,
  }) {
    final m = mode ?? _rankingSortMode;
    if (tab == 'past') {
      final pq = pastQuarter ?? _selectedPastQuarter;
      return 'bgm_${m}_past_${pq.key}';
    }
    final e = (tab == 'all' || tab == 'movie')
        ? (era ?? _settings.bangumiEraFilter)
        : 'all';
    return 'bgm_${m}_${e}_$tab';
  }

  String _anilistBucketKey(
    String tab, {
    String? mode,
    String? allSubMode,
    AnimeSeasonQuarter? pastQuarter,
  }) {
    final m = mode ?? _rankingSortMode;
    if (tab == 'past') {
      final pq = pastQuarter ?? _selectedPastQuarter;
      return 'ani_${m}_past_${pq.key}';
    }
    if (tab == 'all') {
      final sub = allSubMode ?? _settings.anilistAllSubMode;
      return 'ani_${m}_all_$sub';
    }
    return 'ani_${m}_$tab';
  }

  List<AnimeShowcaseItem> rankingForTab(String tab) {
    if (_settings.rankingSource == 'anilist') {
      final key = _anilistBucketKey(tab);
      return _anilistShowcaseBuckets[key] ?? const [];
    }
    final key = _bangumiBucketKey(tab);
    final primary = _bangumiRankingBuckets[key] ?? const [];
    if (primary.isNotEmpty) return primary;
    if (tab != 'past') {
      final fallback = _bangumiRankingBuckets[_bangumiBucketKey(tab, mode: 'rank', era: 'all')];
      if (fallback != null && fallback.isNotEmpty) return fallback;
    }
    return const [];
  }

  /// V3.8 按任意历史季度获取「更新表」真实番剧（当季新番用清洗后的 /calendar，历史季按 YYYY + 季度动态拉取并缓存）
  Future<List<AnimeShowcaseItem>> loadSeasonSchedule(
    AnimeSeasonQuarter? quarter, {
    bool onlyJapanese = true,
  }) async {
    if (quarter == null) {
      return onlyJapanese ? _calendarItemsJapanese : _calendarItemsAll;
    }
    final cacheKey = '${quarter.key}_${onlyJapanese ? 'jp' : 'all'}';
    if (_seasonScheduleCache.containsKey(cacheKey)) {
      return _seasonScheduleCache[cacheKey]!;
    }
    final list = await bangumiService.fetchSeasonAnime(
      year: quarter.year,
      startMonth: quarter.startMonth,
      endMonth: quarter.endMonth,
      onlyJapanese: onlyJapanese,
    );
    final mapped = list.map(_entryToShowcase).toList();
    if (mapped.isNotEmpty) {
      _seasonScheduleCache[cacheKey] = mapped;
      notifyListeners();
    }
    return mapped;
  }

  /// 后台优先级队列非阻塞全量补全 AniList 50 条中文标题、简介与 subjectId（先 Top 5 -> 再 6..20 -> 最后 21..50，并发 6）
  void _scheduleAniListChineseEnrich(
    String bucketKey,
    List<AniListMediaEntry> mediaList,
  ) {
    if (mediaList.isEmpty || _anilistEnrichingKeys.contains(bucketKey)) return;
    _anilistEnrichingKeys.add(bucketKey);
    unawaited(() async {
      try {
        await anilistService.enrichWithBangumiChinese(
          entries: mediaList,
          bangumiService: bangumiService,
          maxItems: 50,
          concurrency: 6,
          onBatchUpdated: (_) {
            final latest = _anilistMediaBuckets[bucketKey];
            if (latest == null) return;
            _anilistShowcaseBuckets[bucketKey] = anilistService
                .applyCnMappings(latest)
                .map(_entryToShowcase)
                .toList();
            notifyListeners();
          },
        );
      } finally {
        _anilistEnrichingKeys.remove(bucketKey);
      }
    }());
  }

  /// V4.4.1 切换排行榜数据源（`bangumi` 默认 | `anilist`）并持久化记忆
  Future<void> setRankingSource(String source) async {
    final normalized = source == 'anilist' ? 'anilist' : 'bangumi';
    final alreadyFresh = _settings.rankingSource == normalized &&
        rankingForTab('all').isNotEmpty &&
        isRankingBucketFresh(
          normalized == 'anilist'
              ? _anilistBucketKey('all')
              : _bangumiBucketKey('all'),
        );
    if (alreadyFresh) return;
    _settings = _settings.copyWith(rankingSource: normalized);
    notifyListeners();
    unawaited(db.saveSettings(_settings));
    await _loadActiveRankingSuite(forceRefresh: false);
  }

  /// V4.4 AniList 总排行子维度切换（`trending` 当下热播 | `popularity` 人气总榜）
  Future<void> setAniListAllSubMode(String subMode) async {
    final normalized = subMode == 'popularity' ? 'popularity' : 'trending';
    if (_settings.anilistAllSubMode == normalized &&
        rankingForTab('all').isNotEmpty &&
        isRankingBucketFresh(_anilistBucketKey('all', allSubMode: normalized))) {
      return;
    }
    _settings = _settings.copyWith(anilistAllSubMode: normalized);
    notifyListeners();
    unawaited(db.saveSettings(_settings));
    await _loadActiveRankingSuite(forceRefresh: false, onlyTabs: const ['all']);
  }

  /// V4.4.1 Bangumi 榜单年代快选（`recent3` 近3年默认 | `recent10` 近10年 | `all` 全历史）
  Future<void> setBangumiEraFilter(String era) async {
    final normalized =
        (era == 'all' || era == 'recent10') ? era : 'recent3';
    if (_settings.bangumiEraFilter == normalized &&
        rankingForTab('all').isNotEmpty &&
        isRankingBucketFresh(_bangumiBucketKey('all', era: normalized))) {
      return;
    }
    _settings = _settings.copyWith(bangumiEraFilter: normalized);
    notifyListeners();
    unawaited(db.saveSettings(_settings));
    await _loadActiveRankingSuite(
      forceRefresh: false,
      onlyTabs: const ['all', 'movie'],
    );
  }

  /// V4.2 / V4.4.1 排行页切换「人气热度 (`heat`) / 口碑评分 (`rank`)」双维度并实时拉取四榜（15 分钟缓存秒开）
  Future<void> setRankingSortMode(String mode) async {
    final normalized = mode == 'heat' ? 'heat' : 'rank';
    final src = _settings.rankingSource;
    final allKey = src == 'anilist'
        ? _anilistBucketKey('all', mode: normalized)
        : _bangumiBucketKey('all', mode: normalized);
    final movieKey = src == 'anilist'
        ? _anilistBucketKey('movie', mode: normalized)
        : _bangumiBucketKey('movie', mode: normalized);
    if (_rankingSortMode == normalized &&
        rankingForTab('all').isNotEmpty &&
        rankingForTab('movie').isNotEmpty &&
        isRankingBucketFresh(allKey) &&
        isRankingBucketFresh(movieKey)) {
      return;
    }
    _rankingSortMode = normalized;
    await _loadActiveRankingSuite(forceRefresh: false);
  }

  /// 统一加载当前激活数据源（Bangumi 或 AniList）的四榜数据（15 分钟内存+磁盘双缓存秒开，过期再拉网）
  Future<void> _loadActiveRankingSuite({
    bool forceRefresh = false,
    List<String> onlyTabs = const ['season', 'past', 'all', 'movie'],
  }) async {
    final source = _settings.rankingSource;
    final mode = _rankingSortMode;
    final subMode = _settings.anilistAllSubMode;
    final era = _settings.bangumiEraFilter;
    final pastQ = _selectedPastQuarter;

    if (!forceRefresh) {
      final allFresh = onlyTabs.every((t) {
        final key = source == 'anilist'
            ? _anilistBucketKey(t, mode: mode, allSubMode: subMode, pastQuarter: pastQ)
            : _bangumiBucketKey(t, mode: mode, era: era, pastQuarter: pastQ);
        final list = source == 'anilist'
            ? _anilistShowcaseBuckets[key]
            : _bangumiRankingBuckets[key];
        return (list?.isNotEmpty ?? false) && isRankingBucketFresh(key);
      });
      if (allFresh) {
        _isLoadingRankingMode = false;
        _rankingError = null;
        notifyListeners();
        return;
      }
    }

    _isLoadingRankingMode = true;
    _rankingError = null;
    notifyListeners();

    Object? firstErr;
    int nonEmptyCount = 0;

    if (source == 'anilist') {
      await Future.wait(
        onlyTabs.map((tab) async {
          final bKey = _anilistBucketKey(
            tab,
            mode: mode,
            allSubMode: subMode,
            pastQuarter: pastQ,
          );
          if (!forceRefresh &&
              (_anilistShowcaseBuckets[bKey]?.isNotEmpty ?? false) &&
              isRankingBucketFresh(bKey)) {
            nonEmptyCount++;
            return;
          }
          // 优先命中 15 分钟内的新鲜磁盘缓存，立即秒开渲染不转圈
          if (!forceRefresh) {
            final freshDisk = await anilistService.readCachedRanking(
              tab,
              sortMode: mode,
              allSubMode: subMode,
              pastQuarter: pastQ,
              maxAge: rankingCacheTtl,
            );
            if (freshDisk != null && freshDisk.isNotEmpty) {
              nonEmptyCount++;
              _anilistMediaBuckets[bKey] = freshDisk;
              _anilistShowcaseBuckets[bKey] = anilistService
                  .applyCnMappings(freshDisk)
                  .map(_entryToShowcase)
                  .toList();
              _rankingBucketFetchedAt[bKey] = DateTime.now();
              _scheduleAniListChineseEnrich(bKey, freshDisk);
              return;
            }
          }
          List<AniListMediaEntry> media = const [];
          try {
            media = await anilistService.fetchRanking(
              tab,
              sortMode: mode,
              allSubMode: subMode,
              pastQuarter: pastQ,
            );
          } catch (e) {
            firstErr ??= e;
            media = (await anilistService.readCachedRanking(
                  tab,
                  sortMode: mode,
                  allSubMode: subMode,
                  pastQuarter: pastQ,
                )) ??
                const [];
          }
          if (media.isNotEmpty) {
            nonEmptyCount++;
            _anilistMediaBuckets[bKey] = media;
            _anilistShowcaseBuckets[bKey] = anilistService
                .applyCnMappings(media)
                .map(_entryToShowcase)
                .toList();
            _rankingBucketFetchedAt[bKey] = DateTime.now();
            // 非阻塞立刻渲染卡片，后台按 Top 5 -> 6..20 -> 21..50 优先级队列补全中文
            notifyListeners();
            _scheduleAniListChineseEnrich(bKey, media);
          }
        }),
      );
    } else {
      await Future.wait(
        onlyTabs.map((tab) async {
          final bKey = _bangumiBucketKey(
            tab,
            mode: mode,
            era: era,
            pastQuarter: pastQ,
          );
          if (!forceRefresh &&
              (_bangumiRankingBuckets[bKey]?.isNotEmpty ?? false) &&
              isRankingBucketFresh(bKey)) {
            nonEmptyCount++;
            return;
          }
          if (!forceRefresh) {
            final freshDisk = await bangumiService.readCachedRanking(
              tab,
              pastQuarter: pastQ,
              sortMode: mode,
              eraFilter: era,
              maxAge: rankingCacheTtl,
            );
            if (freshDisk != null && freshDisk.isNotEmpty) {
              nonEmptyCount++;
              _bangumiRankingBuckets[bKey] =
                  freshDisk.map(_entryToShowcase).toList();
              _rankingBucketFetchedAt[bKey] = DateTime.now();
              return;
            }
          }
          List<RemoteAnimeEntry> entries = const [];
          try {
            entries = await bangumiService.fetchRanking(
              tab,
              pastQuarter: pastQ,
              sortMode: mode,
              eraFilter: era,
            );
          } catch (e) {
            firstErr ??= e;
            entries = (await bangumiService.readCachedRanking(
                  tab,
                  pastQuarter: pastQ,
                  sortMode: mode,
                  eraFilter: era,
                )) ??
                const [];
          }
          if (entries.isNotEmpty) {
            nonEmptyCount++;
            _bangumiRankingBuckets[bKey] =
                entries.map(_entryToShowcase).toList();
            _rankingBucketFetchedAt[bKey] = DateTime.now();
          }
        }),
      );
    }

    if (nonEmptyCount == 0 && firstErr != null) {
      _rankingError = ProxyHttpClient.formatErrorSummary(firstErr!);
    } else {
      _rankingError = null;
    }

    _isLoadingRankingMode = false;
    notifyListeners();
  }

  /// V3.8 / V4.2 / V4.4.1 排行页「过去季度」切换任意历史年份/季度（15 分钟缓存秒开）
  Future<void> loadPastQuarterRanking(AnimeSeasonQuarter quarter) async {
    _selectedPastQuarter = quarter;
    final source = _settings.rankingSource;
    final mode = _rankingSortMode;

    if (source == 'anilist') {
      final key = _anilistBucketKey('past', mode: mode, pastQuarter: quarter);
      if ((_anilistShowcaseBuckets[key]?.isNotEmpty ?? false) &&
          isRankingBucketFresh(key)) {
        _isLoadingPastQuarter = false;
        _rankingError = null;
        notifyListeners();
        return;
      }
      final freshDisk = await anilistService.readCachedRanking(
        'past',
        sortMode: mode,
        pastQuarter: quarter,
        maxAge: rankingCacheTtl,
      );
      if (freshDisk != null && freshDisk.isNotEmpty) {
        _anilistMediaBuckets[key] = freshDisk;
        _anilistShowcaseBuckets[key] = anilistService
            .applyCnMappings(freshDisk)
            .map(_entryToShowcase)
            .toList();
        _rankingBucketFetchedAt[key] = DateTime.now();
        _isLoadingPastQuarter = false;
        _rankingError = null;
        notifyListeners();
        _scheduleAniListChineseEnrich(key, freshDisk);
        return;
      }
      _isLoadingPastQuarter = true;
      _rankingError = null;
      notifyListeners();

      List<AniListMediaEntry> media = const [];
      Object? pastErr;
      try {
        media = await anilistService.fetchRanking(
          'past',
          sortMode: mode,
          pastQuarter: quarter,
        );
      } catch (e) {
        pastErr = e;
        media = (await anilistService.readCachedRanking(
              'past',
              sortMode: mode,
              pastQuarter: quarter,
            )) ??
            const [];
      }
      if (_selectedPastQuarter != quarter || _rankingSortMode != mode) return;
      if (media.isNotEmpty) {
        _anilistMediaBuckets[key] = media;
        _anilistShowcaseBuckets[key] = anilistService
            .applyCnMappings(media)
            .map(_entryToShowcase)
            .toList();
        _rankingBucketFetchedAt[key] = DateTime.now();
        _rankingError = null;
        _scheduleAniListChineseEnrich(key, media);
      } else if (pastErr != null) {
        _rankingError = ProxyHttpClient.formatErrorSummary(pastErr);
      }
      _isLoadingPastQuarter = false;
      notifyListeners();
      return;
    }

    final key = _bangumiBucketKey('past', mode: mode, pastQuarter: quarter);
    if ((_bangumiRankingBuckets[key]?.isNotEmpty ?? false) &&
        isRankingBucketFresh(key)) {
      _isLoadingPastQuarter = false;
      _rankingError = null;
      notifyListeners();
      return;
    }
    final freshDisk = await bangumiService.readCachedRanking(
      'past',
      pastQuarter: quarter,
      sortMode: mode,
      maxAge: rankingCacheTtl,
    );
    if (freshDisk != null && freshDisk.isNotEmpty) {
      _bangumiRankingBuckets[key] = freshDisk.map(_entryToShowcase).toList();
      _rankingBucketFetchedAt[key] = DateTime.now();
      _isLoadingPastQuarter = false;
      _rankingError = null;
      notifyListeners();
      return;
    }

    _isLoadingPastQuarter = true;
    _rankingError = null;
    notifyListeners();

    List<RemoteAnimeEntry> fetched = const [];
    Object? pastErr;
    try {
      fetched = await bangumiService.fetchRanking(
        'past',
        pastQuarter: quarter,
        sortMode: mode,
      );
    } catch (e) {
      pastErr = e;
      fetched = (await bangumiService.readCachedRanking(
            'past',
            pastQuarter: quarter,
            sortMode: mode,
          )) ??
          const [];
    }

    if (_selectedPastQuarter != quarter || _rankingSortMode != mode) return;

    final mapped = fetched.map(_entryToShowcase).toList();
    if (mapped.isNotEmpty) {
      _bangumiRankingBuckets[key] = mapped;
      _rankingBucketFetchedAt[key] = DateTime.now();
      _rankingError = null;
    } else if (pastErr != null) {
      _rankingError = ProxyHttpClient.formatErrorSummary(pastErr);
    }
    _isLoadingPastQuarter = false;
    notifyListeners();
  }

  /// V4.4 详情页按需为 AniList 条目解析 Bangumi subjectId，无缝接管 CV/Staff/关联与简介
  Future<int?> resolveBangumiIdForWork(Work work) async {
    if (work.bangumiId != null && work.bangumiId! > 0) return work.bangumiId;
    final m = RegExp(r'^bgm_(\d+)$').firstMatch(work.id);
    if (m != null) return int.tryParse(m.group(1)!);

    final mapping = await anilistService.resolveSingleMapping(
      anilistId: work.anilistId,
      originalTitle: work.originalTitle,
      fallbackTitle: work.title,
      year: work.year,
      bangumiService: bangumiService,
    );
    return (mapping != null && mapping.bangumiId > 0) ? mapping.bangumiId : null;
  }

  List<AnimeShowcaseItem> get continueWatchingItems {
    final withProg = _dbItems
        .where((e) => e.latestProgress != null || e.work.isUserAdded)
        .toList();
    withProg.sort((a, b) {
      final ta = a.latestProgress?.updatedAt ?? a.work.createdAt;
      final tb = b.latestProgress?.updatedAt ?? b.work.createdAt;
      return tb.compareTo(ta);
    });
    return withProg;
  }

  static Future<AppController> bootstrap() async {
    // 1. 并发打开 SQLite 与独立用户数据底座，显著缩短冷启动耗时
    final (db, userDataStore) = await (
      AppDatabase.open(),
      UserDataStore.open(),
    ).wait;
    final settings = await db.loadSettings();

    final (_, cacheManager) = await (
      ProxyHttpClient.applyConfig(
        NetworkProxyConfig(
          mode: settings.proxyMode,
          customProxyUrl: settings.customProxyUrl,
        ),
      ),
      TempCacheManager.init(limitGb: settings.cacheLimitGb),
    ).wait;
    await cacheManager.cleanupOrphanedOnStartup();

    final bangumiService = BangumiService(
      cacheManager: cacheManager,
      baseUrl: settings.bangumiBaseUrl,
    );
    final anilistService = AniListService(
      cacheManager: cacheManager,
      endpoint: settings.anilistEndpoint,
    );
    final torrServer = TorrServerManager(cacheManager: cacheManager)
      ..setCustomBinaryPath(settings.torrServerCustomPath);

    final mpvService = MpvPlayerService(
      cacheManager: cacheManager,
      gpuInfo: GpuEnvironmentInfo.unknown,
      hwdecMode: settings.hwdecMode,
    );

    // 2. 并发执行硬件渲染初始化与数据库全表预载
    final (
      _,
      _,
      dbItems,
      stats,
      slots,
      kazumiRules,
    ) = await (
      torrServer.detectBinary(),
      mpvService.configureHardwareAndAss(),
      db.loadShowcaseItems(),
      cacheManager.inspectStats(),
      db.loadPluginSlots(),
      db.loadKazumiRules(),
    ).wait;

    final ctrl = AppController._(
      db: db,
      userDataStore: userDataStore,
      cacheManager: cacheManager,
      gpuInfo: GpuEnvironmentInfo.unknown,
      mpvService: mpvService,
      bangumiService: bangumiService,
      anilistService: anilistService,
      torrServer: torrServer,
      settings: settings,
      dbItems: dbItems,
      cacheStats: stats,
      slots: slots,
      kazumiRules: kazumiRules,
    );

    GpuDetector.detect().then((detected) async {
      ctrl._gpuInfo = detected;
      mpvService.updateGpuInfo(detected);
      await mpvService.configureHardwareAndAss();
      ctrl.notifyListeners();
    });

    await ctrl._hydrateCatalogFromDiskCache();
    ctrl.refreshRemoteCatalog();

    return ctrl;
  }

  /// 秒读本地磁盘缓存（Bangumi 首页/周表 + 当前数据源排行）
  Future<void> _hydrateCatalogFromDiskCache() async {
    final mode = _rankingSortMode;
    final era = _settings.bangumiEraFilter;
    final subMode = _settings.anilistAllSubMode;
    final pastQ = _selectedPastQuarter;

    final cal = (await bangumiService.readCachedCalendar()) ?? const [];
    final season = (await bangumiService.readCachedRanking('season', sortMode: mode)) ??
        (await bangumiService.readCachedRanking('season', sortMode: 'rank')) ??
        const [];
    final past = (await bangumiService.readCachedRanking(
          'past',
          pastQuarter: pastQ,
          sortMode: mode,
        )) ??
        const [];
    final all = (await bangumiService.readCachedRanking(
          'all',
          sortMode: mode,
          eraFilter: era,
        )) ??
        (await bangumiService.readCachedRanking('all', sortMode: 'rank')) ??
        const [];
    final movie = (await bangumiService.readCachedRanking(
          'movie',
          sortMode: mode,
          eraFilter: era,
        )) ??
        (await bangumiService.readCachedRanking('movie', sortMode: 'rank')) ??
        const [];

    // 同时秒读 AniList 排行本地缓存
    if (_settings.rankingSource == 'anilist') {
      for (final tab in const ['season', 'past', 'all', 'movie']) {
        final cached = await anilistService.readCachedRanking(
          tab,
          sortMode: mode,
          allSubMode: subMode,
          pastQuarter: pastQ,
        );
        if (cached != null && cached.isNotEmpty) {
          final bKey = _anilistBucketKey(
            tab,
            mode: mode,
            allSubMode: subMode,
            pastQuarter: pastQ,
          );
          _anilistMediaBuckets[bKey] = cached;
          _anilistShowcaseBuckets[bKey] = anilistService
              .applyCnMappings(cached)
              .map(_entryToShowcase)
              .toList();
        }
      }
    }

    if (cal.isNotEmpty || season.isNotEmpty || all.isNotEmpty) {
      final verifiedJpIds = <String>{
        ...season.map((e) => e.id),
        ...past.map((e) => e.id),
      };
      final cleanedCalJp = AnimeContentFilter.cleanScheduleEntries(
        cal,
        onlyJapanese: true,
        verifiedJapaneseIds: verifiedJpIds,
      );
      final cleanedCalAll = AnimeContentFilter.cleanScheduleEntries(
        cal,
        onlyJapanese: false,
      );

      _calendarItemsJapanese = cleanedCalJp.map(_entryToShowcase).toList();
      _calendarItemsAll = cleanedCalAll.map(_entryToShowcase).toList();
      if (season.isNotEmpty) {
        _bangumiRankingBuckets[_bangumiBucketKey('season', mode: mode)] =
            season.map(_entryToShowcase).toList();
      }
      if (past.isNotEmpty) {
        _bangumiRankingBuckets[
                _bangumiBucketKey('past', mode: mode, pastQuarter: pastQ)] =
            past.map(_entryToShowcase).toList();
      }
      if (all.isNotEmpty) {
        _bangumiRankingBuckets[
                _bangumiBucketKey('all', mode: mode, era: era)] =
            all.map(_entryToShowcase).toList();
      }
      if (movie.isNotEmpty) {
        _bangumiRankingBuckets[
                _bangumiBucketKey('movie', mode: mode, era: era)] =
            movie.map(_entryToShowcase).toList();
      }
      final selectedHeroes = selectQualifiedHeroEntries(
        seasonal: season,
        past: past,
        top: all,
        calendar: cleanedCalJp,
      );
      if (selectedHeroes.isNotEmpty) {
        _rebuildHeroList(selectedHeroes);
      }
      _catalogSourceStatus = '已读取本地缓存 · 后台更新中';
      _isLoadingCatalog = false;
      notifyListeners();
    }
  }

  /// V3.8 严格首屏 Hero 选片规则（彻底杜绝 2009 老番、国漫/美漫、未播新番与低分垃圾）：
  /// 1. 必须通过「纯正日番精选过滤器」 (`AnimeContentFilter.isPureJapaneseAnime`)
  /// 2. 必须已开播且开播日期硬性限定在近 1 年内 (`isWithinRecentOneYear`)，绝不混入历史老番
  /// 3. 必须有真实简体中文标题与中文简介 (`hasValidChineseHeroMetadata`)
  /// 4. 仅从当季高热日番（优先）与近期过往季/更新表新番中按热度精选 5–6 部
  static List<RemoteAnimeEntry> selectQualifiedHeroEntries({
    required List<RemoteAnimeEntry> seasonal,
    List<RemoteAnimeEntry> past = const [],
    List<RemoteAnimeEntry> top = const [],
    required List<RemoteAnimeEntry> calendar,
    DateTime? referenceDate,
  }) {
    final now = referenceDate ?? DateTime.now();
    final picked = <RemoteAnimeEntry>[];
    final seenIds = <String>{};

    void tryAddFrom(
      List<RemoteAnimeEntry> pool, {
      required double minScore,
      required int minRatingTotal,
      int maxTotal = 6,
    }) {
      for (final e in pool) {
        if (picked.length >= maxTotal) break;
        if (seenIds.contains(e.id)) continue;
        if (!AnimeContentFilter.isPureJapaneseAnime(e)) continue;
        if (!e.isWithinRecentOneYear(referenceDate: now)) continue;
        if (!e.hasValidChineseHeroMetadata) continue;
        if (e.numericScore < minScore) continue;
        if (e.ratingTotal > 0 && e.ratingTotal < minRatingTotal) continue;
        seenIds.add(e.id);
        picked.add(e);
      }
    }

    // 1. 首选当季高热日番 TV（热度已由 Bangumi sort=heat 排好）
    tryAddFrom(seasonal, minScore: 6.2, minRatingTotal: 25);
    // 2. 不足 6 部时，补充近期 1 年内完结/播出的高热日番
    if (picked.length < 6) {
      tryAddFrom(past, minScore: 6.5, minRatingTotal: 30);
    }
    // 3. 适度放宽当季门槛（如新季刚开播前 2 周）
    if (picked.length < 5) {
      tryAddFrom(seasonal, minScore: 5.5, minRatingTotal: 10);
    }
    // 4. 兜底从近期 1 年内高分日番（含 calendar / top 中近 1 年开播者，老番依然被 isWithinRecentOneYear 严格拦截）
    if (picked.length < 5) {
      tryAddFrom(calendar, minScore: 6.0, minRatingTotal: 10);
      tryAddFrom(top, minScore: 7.0, minRatingTotal: 30);
    }
    return picked;
  }

  /// V3.8 独立容错拉取 Bangumi 纯正日番数据（含指定历史季度榜单）
  Future<void> refreshRemoteCatalog() async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    _isLoadingCatalog = _heroItems.isEmpty;
    notifyListeners();

    Object? firstCatalogErr;
    Future<List<RemoteAnimeEntry>> safeFetch(
      Future<List<RemoteAnimeEntry>> Function() fn,
      Future<List<RemoteAnimeEntry>?> Function() cacheFallback,
    ) async {
      try {
        final live = await fn();
        if (live.isNotEmpty) return live;
      } catch (e) {
        firstCatalogErr ??= e;
      }
      return (await cacheFallback()) ?? const [];
    }

    final pastQ = _selectedPastQuarter;
    final activeMode = _rankingSortMode;
    final era = _settings.bangumiEraFilter;
    final results = await Future.wait([
      safeFetch(bangumiService.fetchCalendar, bangumiService.readCachedCalendar),
      safeFetch(
        () => bangumiService.fetchRanking('season', sortMode: activeMode),
        () => bangumiService.readCachedRanking('season', sortMode: activeMode),
      ),
      safeFetch(
        () => bangumiService.fetchRanking(
          'past',
          pastQuarter: pastQ,
          sortMode: activeMode,
        ),
        () => bangumiService.readCachedRanking(
          'past',
          pastQuarter: pastQ,
          sortMode: activeMode,
        ),
      ),
      safeFetch(
        () => bangumiService.fetchRanking(
          'all',
          sortMode: activeMode,
          eraFilter: era,
        ),
        () => bangumiService.readCachedRanking(
          'all',
          sortMode: activeMode,
          eraFilter: era,
        ),
      ),
      safeFetch(
        () => bangumiService.fetchRanking(
          'movie',
          sortMode: activeMode,
          eraFilter: era,
        ),
        () => bangumiService.readCachedRanking(
          'movie',
          sortMode: activeMode,
          eraFilter: era,
        ),
      ),
    ]);

    final calendarRaw = results[0];
    final season = results[1];
    final past = results[2];
    final all = results[3];
    final movie = results[4];

    final verifiedJpIds = <String>{
      ...season.map((e) => e.id),
      ...past.map((e) => e.id),
    };
    final calendarJp = AnimeContentFilter.cleanScheduleEntries(
      calendarRaw,
      onlyJapanese: true,
      verifiedJapaneseIds: verifiedJpIds,
    );
    final calendarAll = AnimeContentFilter.cleanScheduleEntries(
      calendarRaw,
      onlyJapanese: false,
    );

    final nowTs = DateTime.now();
    if (season.isNotEmpty) {
      final k = _bangumiBucketKey('season', mode: activeMode);
      _bangumiRankingBuckets[k] = season.map(_entryToShowcase).toList();
      _rankingBucketFetchedAt[k] = nowTs;
    }
    if (past.isNotEmpty && _selectedPastQuarter == pastQ) {
      final k = _bangumiBucketKey('past', mode: activeMode, pastQuarter: pastQ);
      _bangumiRankingBuckets[k] = past.map(_entryToShowcase).toList();
      _rankingBucketFetchedAt[k] = nowTs;
    }
    if (all.isNotEmpty) {
      final k = _bangumiBucketKey('all', mode: activeMode, era: era);
      _bangumiRankingBuckets[k] = all.map(_entryToShowcase).toList();
      _rankingBucketFetchedAt[k] = nowTs;
    }
    if (movie.isNotEmpty) {
      final k = _bangumiBucketKey('movie', mode: activeMode, era: era);
      _bangumiRankingBuckets[k] = movie.map(_entryToShowcase).toList();
      _rankingBucketFetchedAt[k] = nowTs;
    }
    if (calendarRaw.isNotEmpty) {
      _calendarItemsJapanese = calendarJp.map(_entryToShowcase).toList();
      _calendarItemsAll = calendarAll.map(_entryToShowcase).toList();
    }

    // 精选 5–6 部近 1 年内已开播的高热纯正日番进入首屏
    final heroCandidates = selectQualifiedHeroEntries(
      seasonal: season,
      past: past,
      top: all,
      calendar: calendarJp,
    );

    if (heroCandidates.isNotEmpty) {
      _rebuildHeroList(heroCandidates);
      _isLoadingCatalog = false;
      _rankingError = null;
      _catalogSourceStatus = 'Bangumi 实时番剧库';
      notifyListeners();
    } else if (_heroItems.isEmpty) {
      final errDetail = firstCatalogErr != null
          ? ProxyHttpClient.formatErrorSummary(firstCatalogErr!)
          : '未拉取到有效条目';
      _rankingError = errDetail;
      _catalogSourceStatus =
          'Bangumi 加载失败：$errDetail（${ProxyHttpClient.describeNetworkMode()}）';
    }

    // 若当前排行源为 AniList 流行，同步刷新 AniList 四榜并异步匹配中文
    if (_settings.rankingSource == 'anilist') {
      await _loadActiveRankingSuite(forceRefresh: true);
    }

    _isLoadingCatalog = false;
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  void _rebuildHeroList(List<RemoteAnimeEntry> list) {
    _heroItems = list
        .take(6)
        .map((e) => _entryToShowcase(e, featured: true))
        .toList();
  }

  AnimeShowcaseItem _entryToShowcase(
    RemoteAnimeEntry entry, {
    bool featured = false,
  }) {
    final existing = _dbItems.where((x) => x.work.id == entry.id).firstOrNull;
    final work = entry.toWork(
      featured: featured,
      createdAt:
          existing?.work.createdAt ?? DateTime.now().millisecondsSinceEpoch,
      customWallpaperPath: existing?.work.customWallpaperPath ?? '',
    );
    final epCount = work.totalEpisodes.clamp(1, 36);
    final episodes = existing != null && existing.episodes.isNotEmpty
        ? existing.episodes
        : List.generate(
            epCount,
            (i) => Episode(
              id: '${work.id}_ep_${i + 1}',
              workId: work.id,
              episodeNumber: i + 1,
              title: '第 ${(i + 1).toString().padLeft(2, '0')} 集',
              durationSeconds: 1440,
            ),
          );
    final releases = existing != null && existing.releases.isNotEmpty
        ? existing.releases
        : [
            Release(
              id: '${work.id}_rel_bd',
              workId: work.id,
              releaseType: 'BD 原画',
              label: 'BD / 高码率 1080p',
              videoSpec: '1080p · HEVC 10bit · FLAC 2.0',
              subGroup: '简中 ASS',
            ),
            Release(
              id: '${work.id}_rel_web',
              workId: work.id,
              releaseType: 'WEB-DL',
              label: 'WEB-DL 1080p',
              videoSpec: '1080p · H.264 / HEVC · AAC',
              subGroup: '简繁 ASS',
            ),
          ];

    return AnimeShowcaseItem(
      work: work,
      releases: releases,
      episodes: episodes,
      latestProgress: existing?.latestProgress,
    );
  }

  /// 为指定番剧手动设置本地高清壁纸（持久化到 SQLite 并立即刷新首屏）
  Future<void> setCustomWallpaperForWork(
    AnimeShowcaseItem item,
    String localImagePath,
  ) async {
    final updatedWork = item.work.copyWith(customWallpaperPath: localImagePath);
    await db.upsertWork(updatedWork);
    _dbItems = await db.loadShowcaseItems();
    _heroItems = _heroItems.map((h) {
      if (h.work.id == updatedWork.id) {
        return AnimeShowcaseItem(
          work: h.work.copyWith(customWallpaperPath: localImagePath),
          releases: h.releases,
          episodes: h.episodes,
          latestProgress: h.latestProgress,
        );
      }
      return h;
    }).toList();
    notifyListeners();
  }

  /// 顶栏即时搜索：严格以 Bangumi 简中结果为主 + 本地已入库番剧
  Future<List<AnimeShowcaseItem>> searchRealAnime(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];

    final localMatches = _dbItems
        .where(
          (e) =>
              e.work.title.toLowerCase().contains(q.toLowerCase()) ||
              e.work.originalTitle.toLowerCase().contains(q.toLowerCase()),
        )
        .toList();

    List<RemoteAnimeEntry> remote = const [];
    try {
      remote = await bangumiService.searchAnime(q);
    } catch (_) {}

    final seen = <String>{...localMatches.map((e) => e.work.id)};
    final merged = <AnimeShowcaseItem>[...localMatches];
    for (final r in remote) {
      if (seen.add(r.id)) {
        merged.add(_entryToShowcase(r));
      }
    }
    return merged.take(12).toList();
  }

  Future<AnimeShowcaseItem> ensureItemPersisted(AnimeShowcaseItem item) async {
    await db.upsertWork(item.work);
    for (final rel in item.releases) {
      await db.upsertRelease(rel);
    }
    for (final ep in item.episodes) {
      await db.upsertEpisode(ep);
    }
    _dbItems = await db.loadShowcaseItems();
    notifyListeners();
    return _dbItems.where((x) => x.work.id == item.work.id).firstOrNull ?? item;
  }

  /// 检索当前番剧的高清磁力/种子片源（V4.3.2 渐进流式回流 + 蜜柑直连镜像 + 单源 6s 硬超时）
  Future<MagnetSearchResult> searchTorrentSources({
    required Work work,
    int? targetEpisode,
    void Function(String status)? onProgress,
    void Function(
      List<TorrentSourceCandidate> merged,
      List<BtSlotProgress> slotStates,
    )? onIncrementalUpdate,
  }) async {
    return MagnetSourceResolver.searchAcrossSlots(
      slots: _slots,
      animeTitle: work.title,
      originalTitle: work.originalTitle,
      targetEpisode: targetEpisode,
      onProgress: onProgress,
      onIncrementalUpdate: onIncrementalUpdate,
    );
  }

  Future<TorrServerStreamInfo> resolveTorrServerStream({
    required TorrentSourceCandidate candidate,
    int? targetEpisode,
    void Function(String status)? onStatus,
  }) async {
    final trackers = TorrServerManager.parseTrackers(_settings.customTrackers);
    final info = await torrServer.resolvePlayableStream(
      magnetOrTorrentLink: candidate.link,
      torrentDirectUrl: candidate.torrentUrl,
      infoHash: candidate.infoHash,
      cacheLimitGb: _settings.cacheLimitGb,
      title: candidate.title,
      targetEpisode: targetEpisode,
      extraTrackers: trackers,
      onStatus: onStatus,
    );
    await refreshCacheStats();
    return info;
  }

  void setAttachedLocalSubtitle(String? path) {
    _attachedLocalSubPath = path;
    notifyListeners();
  }

  Future<void> refreshAll() async {
    _dbItems = await db.loadShowcaseItems();
    _cacheStats = await cacheManager.inspectStats();
    _slots = await db.loadPluginSlots();
    _kazumiRules = await db.loadKazumiRules();
    _settings = await db.loadSettings();
    notifyListeners();
  }

  // ==================== Kazumi 在线纯净源规则管理与嗅探 ====================

  List<KazumiRule> _mergeImportedRules(List<KazumiRule> incoming) {
    final existingByName = <String, KazumiRule>{
      for (final r in _kazumiRules) r.name.toLowerCase(): r,
    };
    int nextOrder = _kazumiRules.length;
    final now = DateTime.now().millisecondsSinceEpoch;
    return incoming.map((r) {
      final prev = existingByName[r.name.toLowerCase()];
      if (prev != null) {
        return r.copyWith(
          id: prev.id,
          enabled: prev.enabled,
          sortOrder: prev.sortOrder,
          updatedAt: now,
        );
      }
      return r.copyWith(
        sortOrder: nextOrder++,
        updatedAt: now,
      );
    }).toList();
  }

  Future<int> importKazumiRulesFromJson(String rawJson) async {
    final parsed = KazumiRule.parseRulesPayload(rawJson);
    final merged = _mergeImportedRules(parsed);
    await db.upsertKazumiRules(merged);
    _kazumiRules = await db.loadKazumiRules();
    notifyListeners();
    return merged.length;
  }

  Future<List<KazumiRepoIndexEntry>> fetchKazumiRepoEntries(String repoUrl) {
    return KazumiRuleEngine.fetchRepoIndexEntries(repoUrl);
  }

  Future<int> importSelectedKazumiRepoEntries(
    List<KazumiRepoIndexEntry> selected,
  ) async {
    final fetched =
        await KazumiRuleEngine.downloadSelectedRepoEntries(selected);
    if (fetched.isEmpty) return 0;
    final merged = _mergeImportedRules(fetched);
    await db.upsertKazumiRules(merged);
    _kazumiRules = await db.loadKazumiRules();
    notifyListeners();
    return merged.length;
  }

  Future<int> importKazumiRulesFromRepoUrl(String repoUrl) async {
    final entries = await fetchKazumiRepoEntries(repoUrl);
    return importSelectedKazumiRepoEntries(entries);
  }

  Future<void> updateKazumiRule(KazumiRule rule) async {
    await db.upsertKazumiRule(
      rule.copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch),
    );
    _kazumiRules = await db.loadKazumiRules();
    notifyListeners();
  }

  Future<void> reorderKazumiRule(int index, int delta) async {
    final target = index + delta;
    if (index < 0 ||
        index >= _kazumiRules.length ||
        target < 0 ||
        target >= _kazumiRules.length) {
      return;
    }
    final reordered = List<KazumiRule>.from(_kazumiRules);
    final item = reordered.removeAt(index);
    reordered.insert(target, item);
    final updated = List.generate(
      reordered.length,
      (i) => reordered[i].copyWith(sortOrder: i),
    );
    await db.upsertKazumiRules(updated);
    _kazumiRules = await db.loadKazumiRules();
    notifyListeners();
  }

  Future<void> deleteKazumiRule(String id) async {
    await db.deleteKazumiRule(id);
    _kazumiRules = await db.loadKazumiRules();
    notifyListeners();
  }

  Future<KazumiConnectivityReport> testKazumiRule(KazumiRule rule) {
    return KazumiRuleEngine.testConnectivity(rule);
  }

  Future<KazumiDiagnosticReport> diagnoseKazumiRule(
    KazumiRule rule, {
    String keyword = '葬送的芙莉莲',
    void Function(String step)? onStep,
  }) {
    return KazumiRuleEngine.runFullDiagnostic(
      rule,
      keyword: keyword,
      onStep: onStep,
    );
  }

  /// 使用自定义关键词或清洗后的简中番名（无结果自动用原名回退）在指定 Kazumi 规则中搜索匹配条目
  Future<List<KazumiSearchHit>> searchOnlineWithKazumiRule({
    required KazumiRule rule,
    required Work work,
    String? customKeyword,
    void Function(String status)? onStatus,
  }) async {
    final trimmedCustom = customKeyword?.trim() ?? '';
    final keywords = trimmedCustom.isNotEmpty
        ? [trimmedCustom]
        : MagnetSourceResolver.buildSearchKeywords(
            titleCn: work.title,
            originalTitle: work.originalTitle,
          );
    for (final kw in keywords) {
      onStatus?.call('正在规则「${rule.name}」中搜索「$kw」...');
      try {
        final hits = await KazumiRuleEngine.search(rule, kw);
        if (hits.isNotEmpty) {
          return hits;
        }
      } catch (_) {}
    }
    return const [];
  }

  Future<List<KazumiChapterRoad>> fetchOnlineRoads({
    required KazumiRule rule,
    required String detailUrl,
  }) {
    return KazumiRuleEngine.fetchChapterRoads(rule, detailUrl);
  }

  Future<SniffedStreamResult> sniffOnlineChapter({
    required KazumiRule rule,
    required String playPageUrl,
    void Function(String status)? onStatus,
  }) {
    return HiddenWebViewSniffer.sniff(
      playPageUrl: playPageUrl,
      rule: rule,
      onStatus: onStatus,
    );
  }

  Future<void> refreshCacheStats() async {
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  Future<void> saveEpisodeProgress({
    required String workId,
    required int episodeNumber,
    required int positionSeconds,
    required int durationSeconds,
    required String releaseType,
  }) async {
    await db.saveWatchProgress(
      workId: workId,
      episodeNumber: episodeNumber,
      positionSeconds: positionSeconds,
      durationSeconds: durationSeconds,
      releaseType: releaseType,
    );
    _dbItems = await db.loadShowcaseItems();
    notifyListeners();
  }

  Future<AnimeShowcaseItem> ingestLocalVideoFile(
    String videoPath, {
    String? explicitSubtitlePath,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final fileName = p.basename(videoPath);
    final parentName = p.basename(p.dirname(videoPath));
    final title = MediaFilenameParser.inferWorkTitle(
      fileName,
      parentFolderName: parentName,
    );
    final epNum = MediaFilenameParser.extractEpisodeNumber(fileName);
    final relType = MediaFilenameParser.inferReleaseType(fileName);
    final spec = MediaFilenameParser.inferVideoSpec(fileName);

    final workId = 'local_${title.hashCode.abs()}';
    final epId = '${workId}_ep_$epNum';
    final relId = '${workId}_rel_${relType.hashCode.abs()}';

    await db.upsertWork(
      Work(
        id: workId,
        title: title,
        originalTitle: title,
        description: '本地原画直读 · $fileName',
        score: 'LOCAL',
        year: DateTime.now().year,
        categories: ['all', 'local'],
        airDay: DateTime.now().weekday % 7,
        airTime: 'LOCAL',
        totalEpisodes: epNum > 12 ? epNum : 12,
        featured: false,
        isUserAdded: true,
        createdAt: now,
      ),
    );

    await db.upsertRelease(
      Release(
        id: relId,
        workId: workId,
        releaseType: relType,
        label: '$relType (本地直读)',
        videoSpec: spec,
        subGroup: '本地 / 外挂 ASS',
      ),
    );

    await db.upsertEpisode(
      Episode(
        id: epId,
        workId: workId,
        episodeNumber: epNum,
        title: '第 ${epNum.toString().padLeft(2, '0')} 集',
        durationSeconds: 1440,
      ),
    );

    await db.upsertMediaStream(
      MediaStream(
        id: 'stream_${videoPath.hashCode.abs()}',
        episodeId: epId,
        releaseId: relId,
        sourceSlotId: 'builtin_local_files',
        uri: videoPath,
        streamType: 'local_file',
        isLocal: true,
        createdAt: now,
      ),
    );

    final subPaths = <String>{
      ...await LocalDirectorySourceProvider.findSiblingSubtitles(videoPath),
      ?explicitSubtitlePath,
      ?_attachedLocalSubPath,
    };

    for (final sp in subPaths) {
      if (!File(sp).existsSync()) continue;
      final ext = p.extension(sp).replaceFirst('.', '').toLowerCase();
      final lower = p.basename(sp).toLowerCase();
      final lang = (lower.contains('cht') ||
              lower.contains('tc') ||
              lower.contains('繁'))
          ? 'cht'
          : 'chs';
      await db.upsertSubtitleTrack(
        SubtitleTrackModel(
          id: 'sub_${sp.hashCode.abs()}',
          episodeId: epId,
          releaseId: relId,
          label: p.basename(sp),
          language: lang,
          format: ext.isEmpty ? 'ass' : ext,
          filePath: sp,
          isEmbedded: false,
          sourceSlotId: 'builtin_local_subtitles',
        ),
      );
    }

    await refreshAll();
    return _dbItems.firstWhere((e) => e.work.id == workId);
  }

  Future<int> scanLocalDirectory(String directoryPath) async {
    final provider = LocalDirectorySourceProvider(
      slotId: 'builtin_local_files',
      displayName: '本地文件直读槽',
      directories: [directoryPath],
    );
    final discovered = await provider.discover();
    for (final item in discovered) {
      await ingestLocalVideoFile(
        item.uri,
        explicitSubtitlePath: item.siblingSubtitlePaths.isNotEmpty
            ? item.siblingSubtitlePaths.first
            : null,
      );
    }

    final existing =
        _slots.where((s) => s.id == 'builtin_local_files').firstOrNull;
    if (existing != null) {
      final dirs = ((existing.config['directories'] as List?) ?? const [])
          .cast<String>()
          .toSet()
        ..add(directoryPath);
      await db.upsertPluginSlot(
        existing.copyWith(config: {'directories': dirs.toList()}),
      );
      await refreshAll();
    }
    return discovered.length;
  }

  Future<void> addOrUpdatePluginSlot(SlotConfig slot) async {
    await db.upsertPluginSlot(slot);
    await refreshAll();
  }

  Future<void> togglePluginSlot(SlotConfig slot, bool enabled) async {
    await db.upsertPluginSlot(slot.copyWith(enabled: enabled));
    await refreshAll();
  }

  Future<void> deletePluginSlot(String slotId) async {
    await db.deletePluginSlot(slotId);
    await refreshAll();
  }

  Future<void> clearCacheNow() async {
    await cacheManager.clearAll();
    RhodesImageLoader.invalidateMemoryCache();
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  /// 轻量实时更新首页实验性氛围模糊背景参数（拖动滑块时 persist=false 零 IO 60fps 丝滑渲染，松手 persist=true 落库）
  Future<void> updateHeroAmbientSettings({
    bool? enabled,
    double? blurSigma,
    double? opacity,
    bool persist = true,
  }) async {
    _settings = _settings.copyWith(
      heroAmbientBlurEnabled: enabled,
      heroAmbientBlurSigma: blurSigma,
      heroAmbientOpacity: opacity,
    );
    notifyListeners();
    if (persist) {
      await db.saveSettings(_settings);
    }
  }

  /// 轻量实时更新更新表排版密度、实验性羽化融合卡片与排行画廊风格（拖动滑块零 IO 60fps 刷新，松手落库）
  Future<void> updateScheduleAndCardLabSettings({
    int? scheduleColumns,
    bool? seamlessFadeCardEnabled,
    double? seamlessFadeHeightRatio,
    String? rankingGalleryStyle,
    bool persist = true,
  }) async {
    _settings = _settings.copyWith(
      scheduleColumns: scheduleColumns,
      seamlessFadeCardEnabled: seamlessFadeCardEnabled,
      seamlessFadeHeightRatio: seamlessFadeHeightRatio,
      rankingGalleryStyle: rankingGalleryStyle,
    );
    notifyListeners();
    if (persist) {
      await db.saveSettings(_settings);
    }
  }

  bool isWorkFavorited(String workId) =>
      _settings.favoriteWorkIds.contains(workId);

  Future<bool> toggleFavoriteWork(AnimeShowcaseItem item) async {
    final ids = List<String>.from(_settings.favoriteWorkIds);
    final bool nowFav;
    if (ids.contains(item.work.id)) {
      ids.remove(item.work.id);
      nowFav = false;
    } else {
      ids.insert(0, item.work.id);
      nowFav = true;
      await ensureItemPersisted(item);
    }
    _settings = _settings.copyWith(favoriteWorkIds: ids);
    notifyListeners();
    await db.saveSettings(_settings);
    return nowFav;
  }

  /// 一键切换至「纯直连」模式并持久化（供任意页面报错卡片快捷降级）
  Future<void> switchToDirectNetworkMode() async {
    await updateSettings(
      _settings.copyWith(proxyMode: NetworkProxyConfig.modeDirect),
    );
  }

  Future<void> updateSettings(AppSettings updated) async {
    final networkChanged = updated.proxyMode != _settings.proxyMode ||
        updated.customProxyUrl != _settings.customProxyUrl ||
        updated.bangumiBaseUrl != _settings.bangumiBaseUrl;

    _settings = updated;
    cacheManager.updateLimitGb(updated.cacheLimitGb);
    bangumiService.baseUrl = updated.bangumiBaseUrl;
    anilistService.endpoint = updated.anilistEndpoint;
    torrServer.setCustomBinaryPath(updated.torrServerCustomPath);

    await ProxyHttpClient.applyConfig(
      NetworkProxyConfig(
        mode: updated.proxyMode,
        customProxyUrl: updated.customProxyUrl,
      ),
    );
    await db.saveSettings(updated);
    await mpvService.configureHardwareAndAss(hwdecOverride: updated.hwdecMode);
    await torrServer.detectBinary();
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();

    if (networkChanged) {
      refreshRemoteCatalog();
    }
  }

  Future<void> exportBackupToFile(String filePath) async {
    final jsonStr = await db.exportBackupJson();
    await File(filePath).writeAsString(jsonStr, flush: true);
    notifyListeners();
  }

  Future<int> importBackupFromFile(String filePath) async {
    final content = await File(filePath).readAsString();
    final restoredCount = await db.importBackupJson(content);
    await refreshAll();
    return restoredCount;
  }

  bool _isShutDown = false;

  Future<void> shutdownCleanly() async {
    if (_isShutDown) return;
    _isShutDown = true;
    _themePersistDebounce?.cancel();
    _themePersistDebounce = null;
    if (_pendingThemeConfig != null) {
      final pending = _pendingThemeConfig!;
      _pendingThemeConfig = null;
      await userDataStore.saveThemeConfig(pending);
    }
    themeConfigNotifier.dispose();
    await torrServer.stopCleanly();
    if (_settings.autoClearCacheOnExit) {
      await cacheManager.clearAll();
    }
    await mpvService.dispose();
    await db.close();
  }

  // ==================== V4.0: 持久化个人资料 / 收藏 / 断点记忆 / 图库 / 分类 / 搜索 / 详情 ====================

  UserProfile get userProfile => userDataStore.profile;
  List<CollectionEntry> get userCollections => userDataStore.collections;
  List<PlaybackMemoryEntry> get recentPlaybackHistory =>
      userDataStore.playbackHistory;
  List<String> get searchHistory => userDataStore.searchHistory;
  List<File> get userBackdropFiles => userDataStore.listUserBackdropFiles();

  Future<void> updateUserProfile({
    String? nickname,
    String? signature,
    double? bannerAlignY,
  }) async {
    await userDataStore.updateProfile(
      nickname: nickname,
      signature: signature,
      bannerAlignY: bannerAlignY,
    );
    notifyListeners();
  }

  Future<void> importUserAvatar(String srcPath) async {
    await userDataStore.importAvatarFile(srcPath);
    notifyListeners();
  }

  Future<void> importUserBanner(String srcPath) async {
    await userDataStore.importBannerFile(srcPath);
    notifyListeners();
  }

  Future<void> clearUserBanner() async {
    await userDataStore.clearCustomBanner();
    notifyListeners();
  }

  Future<int> importUserBackdrops(Iterable<String> srcPaths) async {
    final files = await userDataStore.importBackdropFiles(srcPaths);
    if (files.isNotEmpty) notifyListeners();
    return files.length;
  }

  Future<void> deleteUserBackdrop(String filePath) async {
    await userDataStore.deleteBackdropFile(filePath);
    notifyListeners();
  }

  Future<File?> captureCleanScreenshot({
    required String animeTitle,
    required int episodeNumber,
  }) async {
    final bytes = await mpvService.captureCleanFramePng();
    if (bytes == null || bytes.isEmpty) return null;
    final saved = await userDataStore.saveScreenshotBytes(
      Uint8List.fromList(bytes),
      animeTitle: animeTitle,
      episodeNumber: episodeNumber,
    );
    return saved;
  }

  Future<File?> promoteScreenshotToBackdrop(String screenshotPath) async {
    final copied = await userDataStore.copyScreenshotToBackdrops(screenshotPath);
    if (copied != null) notifyListeners();
    return copied;
  }

  CollectionStatus? getCollectionStatus(String subjectId) =>
      userDataStore.getCollection(subjectId)?.status;

  Future<void> setCollectionStatus(
    AnimeShowcaseItem item,
    CollectionStatus? status,
  ) async {
    await userDataStore.setCollection(item, status);
    notifyListeners();
  }

  Future<void> removeCollectionById(String subjectId) async {
    await userDataStore.removeCollection(subjectId);
    notifyListeners();
  }

  PlaybackMemoryEntry? getPlaybackMemory(String subjectId) =>
      userDataStore.getPlaybackMemory(subjectId);

  Future<void> savePlaybackMemory(PlaybackMemoryEntry entry) async {
    await userDataStore.savePlaybackMemory(entry);
    notifyListeners();
  }

  Future<void> removePlaybackMemory(String subjectId) async {
    await userDataStore.removePlaybackMemory(subjectId);
    notifyListeners();
  }

  Future<void> addSearchHistory(String keyword) async {
    await userDataStore.addSearchHistory(keyword);
    notifyListeners();
  }

  Future<void> removeSearchHistory(String keyword) async {
    await userDataStore.removeSearchHistory(keyword);
    notifyListeners();
  }

  Future<void> clearSearchHistory() async {
    await userDataStore.clearSearchHistory();
    notifyListeners();
  }

  // ==================== V4.3 / V4.4 全站主题与调色盘（独立 ValueNotifier + 异步防抖写盘） ====================

  AppThemeConfig get themeConfig => themeConfigNotifier.value;

  Future<void> updateThemeConfig({
    AppThemeBaseMode? baseMode,
    Color? accentColor,
    bool debouncePersist = false,
  }) async {
    final next = themeConfigNotifier.value.copyWith(
      baseMode: baseMode,
      accentColorValue: accentColor?.toARGB32(),
    );
    if (next == themeConfigNotifier.value) return;
    themeConfigNotifier.value = next;
    notifyListeners();
    if (debouncePersist) {
      _pendingThemeConfig = next;
      _themePersistDebounce?.cancel();
      _themePersistDebounce = Timer(const Duration(milliseconds: 220), () {
        final toWrite = _pendingThemeConfig;
        _pendingThemeConfig = null;
        if (toWrite != null) {
          unawaited(userDataStore.saveThemeConfig(toWrite));
        }
      });
    } else {
      _themePersistDebounce?.cancel();
      _pendingThemeConfig = null;
      await userDataStore.saveThemeConfig(next);
    }
  }

  Future<void> resetThemeConfig() async {
    _themePersistDebounce?.cancel();
    _pendingThemeConfig = null;
    themeConfigNotifier.value = AppThemeConfig.defaultConfig;
    await userDataStore.saveThemeConfig(AppThemeConfig.defaultConfig);
    notifyListeners();
  }

  // ==================== V4.3.3 BT 优先级持久化偏好 ====================

  BtSourcePriority get btSourcePriority => userDataStore.btSourcePriority;

  Future<void> setBtSourcePriority(BtSourcePriority priority) async {
    if (userDataStore.btSourcePriority == priority) return;
    await userDataStore.saveBtSourcePriority(priority);
    notifyListeners();
  }

  /// V4.0/V4.1.1 播放页下滑：并发获取 Bangumi 官方完整详情 / 角色与 CV / Staff / 系列关联
  Future<BangumiSubjectBundle> fetchBangumiSubjectBundle(
    int subjectId, {
    bool forceRefresh = false,
  }) {
    return bangumiService.fetchSubjectDetailBundle(
      subjectId,
      forceRefresh: forceRefresh,
    );
  }

  /// V4.0 / V4.2 分类页多维组合筛选（新增 形式/载体 筛选）
  Future<({List<AnimeShowcaseItem> items, int total, bool hasMore})>
      fetchCategoryAnimePage({
    String formatFilter = '全部',
    List<String> tags = const [],
    String? studio,
    String yearFilter = '全部',
    String sortBy = 'heat',
    bool onlyJapanese = true,
    int limit = 24,
    int offset = 0,
  }) async {
    final res = await bangumiService.fetchCategoryAnime(
      formatFilter: formatFilter,
      tags: tags,
      studio: studio,
      yearFilter: yearFilter,
      sortBy: sortBy,
      onlyJapanese: onlyJapanese,
      limit: limit,
      offset: offset,
    );
    return (
      items: res.items.map(_entryToShowcase).toList(),
      total: res.total,
      hasMore: res.hasMore,
    );
  }

  /// V4.0 独立搜索结果页分页搜索
  Future<({List<AnimeShowcaseItem> items, int total, bool hasMore})>
      searchAnimePage({
    required String keyword,
    bool onlyJapanese = true,
    String yearFilter = '全部',
    String sortBy = 'match',
    int limit = 24,
    int offset = 0,
  }) async {
    final res = await bangumiService.searchAnimePaged(
      keyword: keyword,
      onlyJapanese: onlyJapanese,
      yearFilter: yearFilter,
      sortBy: sortBy,
      limit: limit,
      offset: offset,
    );
    return (
      items: res.items.map(_entryToShowcase).toList(),
      total: res.total,
      hasMore: res.hasMore,
    );
  }

  /// 将关联作品条目快速构造成可打开播放页的 AnimeShowcaseItem
  AnimeShowcaseItem showcaseFromRelation(BangumiRelationItem rel) {
    final workId = 'bgm_${rel.id}';
    final existing = _dbItems.where((e) => e.work.id == workId).firstOrNull;
    if (existing != null) return existing;
    return _entryToShowcase(
      RemoteAnimeEntry(
        id: workId,
        bangumiId: rel.id,
        titleCn: rel.displayTitle,
        titleOriginal: rel.name,
        description: '${rel.relation} · 点击加载详情',
        score: '暂无',
        year: DateTime.now().year,
        airDay: 1,
        airTime: rel.relation,
        posterUrl: rel.posterUrl,
        totalEpisodes: 12,
        categories: ['all', rel.relation],
      ),
    );
  }
}
