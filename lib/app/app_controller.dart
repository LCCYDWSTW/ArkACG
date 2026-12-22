import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/cache/temp_cache_manager.dart';
import '../core/database/app_database.dart';
import '../core/player/gpu_detector.dart';
import '../core/player/mpv_player_service.dart';
import '../domain/models/anime_models.dart';
import '../domain/slots/provider_slots.dart';
import '../plugins/builtin_slots.dart';

/// 全局应用核心控制器（持有 SQLite、TempCacheManager、MpvPlayerService 与可插拔插槽状态）
class AppController extends ChangeNotifier {
  AppController._({
    required this.db,
    required this.cacheManager,
    required GpuEnvironmentInfo gpuInfo,
    required this.mpvService,
    required this._settings,
    required this._items,
    required this._cacheStats,
    required this._slots,
  }) : _gpuInfo = gpuInfo;

  final AppDatabase db;
  final TempCacheManager cacheManager;
  GpuEnvironmentInfo _gpuInfo;
  final MpvPlayerService mpvService;

  GpuEnvironmentInfo get gpuInfo => _gpuInfo;

  AppSettings _settings;
  List<AnimeShowcaseItem> _items;
  CacheStats _cacheStats;
  List<SlotConfig> _slots;
  String? _attachedLocalSubPath;
  String? _statusMessage;

  AppSettings get settings => _settings;
  List<AnimeShowcaseItem> get items => _items;
  List<AnimeShowcaseItem> get featuredItems {
    final list = _items.where((e) => e.work.featured).toList();
    return list.isNotEmpty ? list : _items.take(3).toList();
  }

  CacheStats get cacheStats => _cacheStats;
  List<SlotConfig> get slots => _slots;
  String? get attachedLocalSubPath => _attachedLocalSubPath;
  String? get statusMessage => _statusMessage;

  static Future<AppController> bootstrap() async {
    final db = await AppDatabase.open();
    final settings = await db.loadSettings();
    final cacheManager = await TempCacheManager.init(
      limitGb: settings.cacheLimitGb,
    );
    // 启动兜底清理：回收异常退出残留的流式缓冲与临时转换字幕
    await cacheManager.cleanupOrphanedOnStartup();

    // 启动阶段不阻塞首帧渲染：先以默认 GPU 配置秒开窗口，再异步探测真实显卡列表并绑定 RTX 4060
    final mpvService = MpvPlayerService(
      cacheManager: cacheManager,
      gpuInfo: GpuEnvironmentInfo.unknown,
      hwdecMode: settings.hwdecMode,
    );
    await mpvService.configureHardwareAndAss();

    final items = await db.loadShowcaseItems();
    final stats = await cacheManager.inspectStats();
    final slots = await db.loadPluginSlots();

    final ctrl = AppController._(
      db: db,
      cacheManager: cacheManager,
      gpuInfo: GpuEnvironmentInfo.unknown,
      mpvService: mpvService,
      settings: settings,
      items: items,
      cacheStats: stats,
      slots: slots,
    );

    // 异步探测显卡并更新 MPV d3d11-adapter 优先绑定 NVIDIA 独显
    GpuDetector.detect().then((detected) async {
      ctrl._gpuInfo = detected;
      mpvService.updateGpuInfo(detected);
      await mpvService.configureHardwareAndAss();
      ctrl.notifyListeners();
    });

    return ctrl;
  }

  void setAttachedLocalSubtitle(String? path) {
    _attachedLocalSubPath = path;
    notifyListeners();
  }

  Future<void> refreshAll() async {
    _items = await db.loadShowcaseItems();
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
    _items = await db.loadShowcaseItems();
    notifyListeners();
  }

  /// 注册本地视频文件（及同目录或手动附加的 ASS/SRT 字幕）到规范化 6 张表，返回可播放条目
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
        description: '本地原画直读 · $fileName',
        score: '9.8',
        categories: ['all', if (relType == 'BD 原画') 'bd', 'hot'],
        airDay: DateTime.now().weekday % 7,
        airTime: 'LOCAL',
        svgSceneKey: 'trainStation',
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

    // 关联同目录自动发现的外挂字幕 + 手动附加字幕
    final subPaths = <String>{
      ...await LocalDirectorySourceProvider.findSiblingSubtitles(videoPath),
      ?explicitSubtitlePath,
      ?_attachedLocalSubPath,
    };

    for (final sp in subPaths) {
      if (!File(sp).existsSync()) continue;
      final ext = p.extension(sp).replaceFirst('.', '').toLowerCase();
      final lower = p.basename(sp).toLowerCase();
      final lang = (lower.contains('cht') || lower.contains('tc') || lower.contains('繁'))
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
    return _items.firstWhere((e) => e.work.id == workId);
  }

  /// 扫描用户指定的本地目录（写入内置本地直读插槽并入库）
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

    // 记录该目录到本地插槽配置
    final existing = _slots.where((s) => s.id == 'builtin_local_files').firstOrNull;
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

  /// 触发用户自定义的 RSS/磁力/官方频道插槽检索（软件本体零写死外部站）
  Future<List<DiscoveredMediaItem>> runCustomSourceSlot(
    SlotConfig slot, {
    String? query,
  }) async {
    final provider = SlotRegistry.buildSourceProvider(slot);
    if (provider == null) return const [];
    return provider.discover(query: query);
  }

  Future<void> addPluginSlot(SlotConfig slot) async {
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

  // ==================== Settings & Cache ====================

  Future<void> clearCacheNow() async {
    await cacheManager.clearAll();
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings updated) async {
    _settings = updated;
    cacheManager.updateLimitGb(updated.cacheLimitGb);
    await db.saveSettings(updated);
    await mpvService.configureHardwareAndAss(hwdecOverride: updated.hwdecMode);
    _cacheStats = await cacheManager.inspectStats();
    notifyListeners();
  }

  Future<void> exportBackupToFile(String filePath) async {
    final jsonStr = await db.exportBackupJson();
    await File(filePath).writeAsString(jsonStr, flush: true);
    _statusMessage = '已导出备份至 $filePath';
    notifyListeners();
  }

  Future<int> importBackupFromFile(String filePath) async {
    final content = await File(filePath).readAsString();
    final restoredCount = await db.importBackupJson(content);
    await refreshAll();
    return restoredCount;
  }

  /// 正常退出清理钩子（不囤大硬盘）
  Future<void> shutdownCleanly() async {
    if (_settings.autoClearCacheOnExit) {
      await cacheManager.clearAll();
    }
    await mpvService.dispose();
    await db.close();
  }
}
