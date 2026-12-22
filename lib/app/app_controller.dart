import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/cache/temp_cache_manager.dart';
import '../core/database/app_database.dart';
import '../core/network/proxy_http_client.dart';
import '../core/player/gpu_detector.dart';
import '../core/player/mpv_player_service.dart';
import '../core/services/anilist_service.dart';
import '../core/services/bangumi_service.dart';
import '../core/services/magnet_source_resolver.dart';
import '../core/streaming/torrserver_manager.dart';
import '../domain/models/anime_models.dart';
import '../domain/slots/provider_slots.dart';
import '../plugins/builtin_slots.dart';

/// 全局应用核心控制器（V2：真实 Bangumi + AniList HD Banner + Mikan/BT RSS + 本机 TorrServer + MPV RTX 4060）
class AppController extends ChangeNotifier {
  AppController._({
    required this.db,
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
  });

  final AppDatabase db;
  final TempCacheManager cacheManager;
  GpuEnvironmentInfo _gpuInfo;
  final MpvPlayerService mpvService;
  final BangumiService bangumiService;
  final AniListService anilistService;
  final TorrServerManager torrServer;

  AppSettings _settings;
  List<AnimeShowcaseItem> _dbItems;
  CacheStats _cacheStats;
  List<SlotConfig> _slots;
  String? _attachedLocalSubPath;

  // V2 真实番剧库状态（支持离线磁盘缓存秒开 + 在线异步刷新）
  bool _isLoadingCatalog = true;
  String _catalogSourceStatus = '正在同步真实番剧库...';
  List<AnimeShowcaseItem> _heroItems = const [];
  final Map<String, List<AnimeShowcaseItem>> _rankingByTab = {
    'seasonal': const [],
    'top': const [],
    'movie': const [],
  };
  List<AnimeShowcaseItem> _calendarItems = const [];

  GpuEnvironmentInfo get gpuInfo => _gpuInfo;
  AppSettings get settings => _settings;
  List<AnimeShowcaseItem> get dbItems => _dbItems;
  CacheStats get cacheStats => _cacheStats;
  List<SlotConfig> get slots => _slots;
  String? get attachedLocalSubPath => _attachedLocalSubPath;

  bool get isLoadingCatalog => _isLoadingCatalog;
  String get catalogSourceStatus => _catalogSourceStatus;
  List<AnimeShowcaseItem> get featuredItems => _heroItems;
  List<AnimeShowcaseItem> get calendarItems => _calendarItems;
  List<AnimeShowcaseItem> rankingForTab(String tab) =>
      _rankingByTab[tab] ?? const [];

  /// 继续观看列表（真实 SQLite 防归零续播记录 + 已入库本地/追番作品）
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
    final db = await AppDatabase.open();
    final settings = await db.loadSettings();

    // 1. 立即应用代理配置（system/custom/direct），127.0.0.1 始终强制直连
    await ProxyHttpClient.applyConfig(
      NetworkProxyConfig(
        mode: settings.proxyMode,
        customProxyUrl: settings.customProxyUrl,
      ),
    );

    // 2. 初始化受控临时缓存目录（启动仅清理孤立流式缓冲与临时繁转简字幕，保留 API/封面缓存实现秒开）
    final cacheManager = await TempCacheManager.init(
      limitGb: settings.cacheLimitGb,
    );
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
    await torrServer.detectBinary();

    final mpvService = MpvPlayerService(
      cacheManager: cacheManager,
      gpuInfo: GpuEnvironmentInfo.unknown,
      hwdecMode: settings.hwdecMode,
    );
    await mpvService.configureHardwareAndAss();

    final dbItems = await db.loadShowcaseItems();
    final stats = await cacheManager.inspectStats();
    final slots = await db.loadPluginSlots();

    final ctrl = AppController._(
      db: db,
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
    );

    // 异步探测显卡并绑定 RTX 4060
    GpuDetector.detect().then((detected) async {
      ctrl._gpuInfo = detected;
      mpvService.updateGpuInfo(detected);
      await mpvService.configureHardwareAndAss();
      ctrl.notifyListeners();
    });

    // 先读本地磁盘缓存秒开，再后台拉取最新 Bangumi + AniList 真番剧库
    await ctrl._hydrateCatalogFromDiskCache();
    ctrl.refreshRemoteCatalog();

    return ctrl;
  }

  Future<void> _hydrateCatalogFromDiskCache() async {
    final bgmCal = await bangumiService.readCachedCalendar();
    final alCal = await anilistService.readCachedList('anilist_calendar.json');
    final cal = (bgmCal != null && bgmCal.isNotEmpty) ? bgmCal : (alCal ?? const []);

    final seasonal = (await bangumiService.readCachedRanking('seasonal')) ??
        (await anilistService.readCachedList('anilist_rank_seasonal.json')) ??
        const [];
    final top = (await bangumiService.readCachedRanking('top')) ??
        (await anilistService.readCachedList('anilist_rank_top.json')) ??
        const [];
    final movie = (await bangumiService.readCachedRanking('movie')) ??
        (await anilistService.readCachedList('anilist_rank_movie.json')) ??
        const [];

    if (cal.isNotEmpty || seasonal.isNotEmpty || top.isNotEmpty) {
      _calendarItems = cal.map(_entryToShowcase).toList();
      _rankingByTab['seasonal'] = seasonal.map(_entryToShowcase).toList();
      _rankingByTab['top'] = top.map(_entryToShowcase).toList();
      _rankingByTab['movie'] = movie.map(_entryToShowcase).toList();
      _rebuildHeroList(seasonal.isNotEmpty ? seasonal : (top.isNotEmpty ? top : cal));
      _catalogSourceStatus = '已秒读本地缓存 · 后台刷新中';
      _isLoadingCatalog = false;
      notifyListeners();
    }
  }

  /// 刷新真实番剧数据：优先 Bangumi 公开 API，自动通过 AniList 补全 16:9 高清 Banner；
  /// 若 Bangumi 在当前网络波动超时，无缝回退至 AniList 真实当季/高分/剧场版/周表数据，绝不白屏。
  Future<void> refreshRemoteCatalog() async {
    _isLoadingCatalog = _heroItems.isEmpty;
    notifyListeners();

    bool usedBangumi = false;
    bool usedAniListFallback = false;

    // 1. 拉取当季热门 / 历史高分 / 剧场版 / 周表
    List<RemoteAnimeEntry> seasonal = const [];
    List<RemoteAnimeEntry> top = const [];
    List<RemoteAnimeEntry> movie = const [];
    List<RemoteAnimeEntry> calendar = const [];

    try {
      final results = await Future.wait([
        bangumiService.fetchCalendar(),
        bangumiService.fetchRanking('seasonal'),
        bangumiService.fetchRanking('top'),
        bangumiService.fetchRanking('movie'),
      ]);
      calendar = results[0];
      seasonal = results[1];
      top = results[2];
      movie = results[3];
      usedBangumi = calendar.isNotEmpty || seasonal.isNotEmpty;
    } catch (_) {
      usedBangumi = false;
    }

    // 2. Bangumi 超时或被限流时，无缝切换 AniList 实时真实番剧库（天然自带高清 16:9 横版 Banner）
    if (!usedBangumi) {
      try {
        final alResults = await Future.wait([
          anilistService.fetchWeeklySchedule(),
          anilistService.fetchRanking('seasonal'),
          anilistService.fetchRanking('top'),
          anilistService.fetchRanking('movie'),
        ]);
        calendar = alResults[0];
        seasonal = alResults[1];
        top = alResults[2];
        movie = alResults[3];
        usedAniListFallback = seasonal.isNotEmpty || top.isNotEmpty;
      } catch (_) {}
    }

    // 3. 若使用 Bangumi 数据，自动为首屏精选 5 部匹配 AniList 高清 16:9 横版 bannerImage
    final heroCandidates =
        (seasonal.isNotEmpty ? seasonal : (top.isNotEmpty ? top : calendar))
            .take(5)
            .toList();

    final enrichedHeroes = <RemoteAnimeEntry>[];
    for (final entry in heroCandidates) {
      if (entry.bannerUrl != null && entry.bannerUrl!.startsWith('http')) {
        enrichedHeroes.add(entry);
      } else {
        final searchKey = entry.titleOriginal.isNotEmpty
            ? entry.titleOriginal
            : entry.titleCn;
        final bannerInfo = await anilistService.resolveBannerForTitle(searchKey);
        enrichedHeroes.add(
          entry.copyWith(
            bannerUrl: bannerInfo?.bannerImage,
            anilistId: bannerInfo?.anilistId,
            titleRomaji: bannerInfo?.titleRomaji,
            posterUrl: entry.posterUrl.isNotEmpty
                ? entry.posterUrl
                : bannerInfo?.coverExtraLarge,
          ),
        );
      }
    }

    if (enrichedHeroes.isNotEmpty) {
      _rebuildHeroList(enrichedHeroes);
    }
    if (seasonal.isNotEmpty) {
      _rankingByTab['seasonal'] = seasonal.map(_entryToShowcase).toList();
    }
    if (top.isNotEmpty) {
      _rankingByTab['top'] = top.map(_entryToShowcase).toList();
    }
    if (movie.isNotEmpty) {
      _rankingByTab['movie'] = movie.map(_entryToShowcase).toList();
    }
    if (calendar.isNotEmpty) {
      _calendarItems = calendar.map(_entryToShowcase).toList();
    }

    if (usedBangumi) {
      _catalogSourceStatus = 'Bangumi API + AniList 16:9 HD';
    } else if (usedAniListFallback) {
      _catalogSourceStatus = 'AniList 实时番剧库（可在「我」配置代理直连 Bangumi）';
    } else if (_heroItems.isNotEmpty) {
      _catalogSourceStatus = '离线缓存模式（未连接公网）';
    } else {
      _catalogSourceStatus = '网络暂不可达 · 请在「我」页面配置本机代理后刷新';
    }

    _isLoadingCatalog = false;
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  void _rebuildHeroList(List<RemoteAnimeEntry> list) {
    final top5 = list.take(5).toList();
    _heroItems = top5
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
      createdAt: existing?.work.createdAt ?? DateTime.now().millisecondsSinceEpoch,
    );
    final epCount = work.totalEpisodes.clamp(1, 24);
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

  /// 顶栏即时搜索：并发搜索 Bangumi + AniList + 本机已入库番剧
  Future<List<AnimeShowcaseItem>> searchRealAnime(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];

    final localMatches = _dbItems
        .where((e) =>
            e.work.title.toLowerCase().contains(q.toLowerCase()) ||
            e.work.originalTitle.toLowerCase().contains(q.toLowerCase()))
        .toList();

    List<RemoteAnimeEntry> remote = const [];
    try {
      remote = await bangumiService.searchAnime(q);
    } catch (_) {}

    if (remote.isEmpty) {
      try {
        remote = await anilistService.searchAnime(q);
      } catch (_) {}
    }

    final seen = <String>{...localMatches.map((e) => e.work.id)};
    final merged = <AnimeShowcaseItem>[...localMatches];
    for (final r in remote) {
      if (seen.add(r.id)) {
        merged.add(_entryToShowcase(r));
      }
    }
    return merged.take(12).toList();
  }

  /// 打开任意真实番剧播放弹窗前，确保其已落库（使防归零续播与本地/在线流无缝关联）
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

  /// 检索当前番剧的高清磁力/种子片源（通过用户配置的 Mikan / BT RSS 插槽）
  Future<List<TorrentSourceCandidate>> searchTorrentSources({
    required Work work,
    int? targetEpisode,
  }) async {
    return MagnetSourceResolver.searchAcrossSlots(
      slots: _slots,
      animeTitle: work.title,
      originalTitle: work.originalTitle,
      targetEpisode: targetEpisode,
    );
  }

  /// 通过本机 127.0.0.1 受控 TorrServer 将磁力/种子转为直链，交给 MPV 播放
  Future<TorrServerStreamInfo> resolveTorrServerStream({
    required TorrentSourceCandidate candidate,
    int? targetEpisode,
  }) async {
    final info = await torrServer.resolvePlayableStream(
      magnetOrTorrentLink: candidate.link,
      cacheLimitGb: _settings.cacheLimitGb,
      title: candidate.title,
      targetEpisode: targetEpisode,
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
    _settings = await db.loadSettings();
    notifyListeners();
  }

  Future<void> refreshCacheStats() async {
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  /// 防归零续播持久化：按 (work_id, episode_number) 独立保存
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

  /// 本地视频直读入库（与在线源共用 SQLite 6 表和防归零续播）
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

  // ==================== Settings, Proxy & Cache ====================

  Future<void> clearCacheNow() async {
    await cacheManager.clearAll();
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings updated) async {
    final networkChanged = updated.proxyMode != _settings.proxyMode ||
        updated.customProxyUrl != _settings.customProxyUrl ||
        updated.bangumiBaseUrl != _settings.bangumiBaseUrl ||
        updated.anilistEndpoint != _settings.anilistEndpoint;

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

  /// 正常退出清理钩子：精确终止自己启动的 TorrServer 子进程 PID + 按策略清理临时缓存
  Future<void> shutdownCleanly() async {
    await torrServer.stopCleanly();
    if (_settings.autoClearCacheOnExit) {
      await cacheManager.clearAll();
    }
    await mpvService.dispose();
    await db.close();
  }
}
