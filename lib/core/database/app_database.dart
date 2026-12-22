import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../domain/models/anime_models.dart';
import '../../domain/slots/provider_slots.dart';

/// 本地 SQLite 数据库管理：
/// 严格区分 works / episodes / releases / media_streams / subtitle_tracks / watch_progress
/// 续播进度按 (work_id, episode_number) 独立持久化，支持 JSON 导入/导出防归零。
class AppDatabase {
  AppDatabase._(this._db);

  final Database _db;

  static Future<AppDatabase> open({String? customPath}) async {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    final String dbPath;
    if (customPath != null) {
      dbPath = customPath;
    } else {
      final supportDir = await getApplicationSupportDirectory();
      final dataDir = Directory(p.join(supportDir.path, 'local_data'));
      if (!dataDir.existsSync()) {
        dataDir.createSync(recursive: true);
      }
      dbPath = p.join(dataDir.path, 'anime_client_v1.db');
    }

    final db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          await _createSchema(db);
          await _seedInitialData(db);
        },
      ),
    );

    return AppDatabase._(db);
  }

  static Future<void> _createSchema(Database db) async {
    // 1. 作品表
    await db.execute('''
      CREATE TABLE works (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        score TEXT NOT NULL DEFAULT '9.0',
        categories TEXT NOT NULL DEFAULT '["all"]',
        air_day INTEGER NOT NULL DEFAULT 1,
        air_time TEXT NOT NULL DEFAULT '22:00',
        svg_scene_key TEXT NOT NULL DEFAULT 'trainStation',
        featured INTEGER NOT NULL DEFAULT 0,
        is_user_added INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )
    ''');

    // 2. 集数表
    await db.execute('''
      CREATE TABLE episodes (
        id TEXT PRIMARY KEY,
        work_id TEXT NOT NULL,
        episode_number INTEGER NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        duration_seconds INTEGER NOT NULL DEFAULT 1440,
        UNIQUE(work_id, episode_number),
        FOREIGN KEY (work_id) REFERENCES works(id) ON DELETE CASCADE
      )
    ''');

    // 3. 发行版本表 (BD 原画 / WEB-DL / TV / LOCAL)
    await db.execute('''
      CREATE TABLE releases (
        id TEXT PRIMARY KEY,
        work_id TEXT NOT NULL,
        release_type TEXT NOT NULL,
        label TEXT NOT NULL DEFAULT '',
        video_spec TEXT NOT NULL DEFAULT '1080p · HEVC 10bit · FLAC 2.0',
        sub_group TEXT NOT NULL DEFAULT '简中 ASS',
        FOREIGN KEY (work_id) REFERENCES works(id) ON DELETE CASCADE
      )
    ''');

    // 4. 实际媒体流表
    await db.execute('''
      CREATE TABLE media_streams (
        id TEXT PRIMARY KEY,
        episode_id TEXT NOT NULL,
        release_id TEXT NOT NULL,
        source_slot_id TEXT NOT NULL DEFAULT 'local_direct',
        uri TEXT NOT NULL,
        stream_type TEXT NOT NULL DEFAULT 'local_file',
        is_local INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        FOREIGN KEY (episode_id) REFERENCES episodes(id) ON DELETE CASCADE,
        FOREIGN KEY (release_id) REFERENCES releases(id) ON DELETE CASCADE
      )
    ''');

    // 5. 字幕轨表
    await db.execute('''
      CREATE TABLE subtitle_tracks (
        id TEXT PRIMARY KEY,
        episode_id TEXT NOT NULL,
        release_id TEXT,
        label TEXT NOT NULL,
        language TEXT NOT NULL DEFAULT 'chs',
        format TEXT NOT NULL DEFAULT 'ass',
        file_path TEXT NOT NULL DEFAULT '',
        is_embedded INTEGER NOT NULL DEFAULT 0,
        embedded_index INTEGER,
        is_converted_t2s INTEGER NOT NULL DEFAULT 0,
        source_slot_id TEXT NOT NULL DEFAULT 'local_subtitle',
        FOREIGN KEY (episode_id) REFERENCES episodes(id) ON DELETE CASCADE
      )
    ''');

    // 6. 防归零续播进度表 — 严格按 (work_id, episode_number) 独立保存，不绑定特定流或链接
    await db.execute('''
      CREATE TABLE watch_progress (
        work_id TEXT NOT NULL,
        episode_number INTEGER NOT NULL,
        position_seconds INTEGER NOT NULL DEFAULT 0,
        duration_seconds INTEGER NOT NULL DEFAULT 1440,
        last_release_type TEXT NOT NULL DEFAULT 'BD 原画',
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (work_id, episode_number)
      )
    ''');

    // 应用设置表 (KV)
    await db.execute('''
      CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    // 可插拔片源与字幕插槽配置表（用户自定义，软件本体不写死外部站）
    await db.execute('''
      CREATE TABLE plugin_slots (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        kind TEXT NOT NULL,
        slot_type TEXT NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 1,
        config_json TEXT NOT NULL DEFAULT '{}',
        created_at INTEGER NOT NULL
      )
    ''');
  }

  /// 初始化内置展示样例（与 anime-channel-prototype.html 1:1 对齐）及默认干净本地直读插槽
  static Future<void> _seedInitialData(Database db) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final sampleWorks = <Map<String, dynamic>>[
      {
        'id': 'summer-train',
        'title': '夏末电车',
        'desc': '沿着海岸线缓缓驶向黄昏的末班电车，两位少年在夏末最后一站交换了未寄出的信件。',
        'score': '9.6',
        'cats': ['all', 'bd', 'hot'],
        'day': 2,
        'airTime': '22:30',
        'svg': 'trainStation',
        'featured': true,
        'edition': 'BD 原画',
        'lastEp': 4,
        'lastSec': 612,
      },
      {
        'id': 'star-observer',
        'title': '星轨观测者',
        'desc': '在俯瞰海湾的山顶天文台里，记录三百年前跨越光年落入眼眸的微弱星光。',
        'score': '9.5',
        'cats': ['all', 'bd'],
        'day': 5,
        'airTime': '23:00',
        'svg': 'starryObservatory',
        'featured': true,
        'edition': 'BD 原画',
        'lastEp': 2,
        'lastSec': 385,
      },
      {
        'id': 'rainy-cafe',
        'title': '雨季咖啡馆',
        'desc': '只在东京梅雨夜亮起霓虹灯的巷尾咖啡馆，为躲雨的旅人端上一杯能回放记忆的手冲咖啡。',
        'score': '9.3',
        'cats': ['all', 'hot', 'bd'],
        'day': 6,
        'airTime': '21:30',
        'svg': 'rainyAlley',
        'featured': true,
        'edition': 'BD 原画',
        'lastEp': 6,
        'lastSec': 940,
      },
      {
        'id': 'coastal-breeze',
        'title': '海风与白昼',
        'desc': '单车、汽水与海边的防波堤，记录海滨小镇无忧无虑的夏日日常。',
        'score': '9.1',
        'cats': ['all', 'hot'],
        'day': 1,
        'airTime': '20:00',
        'svg': 'trainStation',
        'featured': false,
        'edition': 'WEB-DL',
        'lastEp': 3,
        'lastSec': 420,
      },
      {
        'id': 'night-courier',
        'title': '夜行邮差',
        'desc': '只在午夜营业的海岸邮局，为失眠的城市递送来自过去的明信片。',
        'score': '9.0',
        'cats': ['all', 'bd'],
        'day': 3,
        'airTime': '23:30',
        'svg': 'starryObservatory',
        'featured': false,
        'edition': 'BD 原画',
        'lastEp': 5,
        'lastSec': 710,
      },
      {
        'id': 'neon-records',
        'title': '霓虹唱片行',
        'desc': '藏在涩谷地下二层的二手黑胶店，每一张唱片都封印着一段未完的夏日旋律。',
        'score': '8.9',
        'cats': ['all', 'hot'],
        'day': 0,
        'airTime': '22:00',
        'svg': 'rainyAlley',
        'featured': false,
        'edition': 'WEB-DL',
        'lastEp': 1,
        'lastSec': 180,
      },
    ];

    final batch = db.batch();
    for (int i = 0; i < sampleWorks.length; i++) {
      final w = sampleWorks[i];
      final workId = w['id'] as String;
      batch.insert('works', {
        'id': workId,
        'title': w['title'],
        'description': w['desc'],
        'score': w['score'],
        'categories': jsonEncode(w['cats']),
        'air_day': w['day'],
        'air_time': w['airTime'],
        'svg_scene_key': w['svg'],
        'featured': (w['featured'] as bool) ? 1 : 0,
        'is_user_added': 0,
        'created_at': now - i * 1000,
      });

      final bdId = '${workId}_rel_bd';
      final webId = '${workId}_rel_web';
      final primaryIsBd = w['edition'] == 'BD 原画';

      batch.insert('releases', {
        'id': primaryIsBd ? bdId : webId,
        'work_id': workId,
        'release_type': primaryIsBd ? 'BD 原画' : 'WEB-DL',
        'label': primaryIsBd ? 'BDMV Remux 1080p' : 'WEB-DL 1080p',
        'video_spec': primaryIsBd
            ? '1080p · HEVC 10bit · FLAC 2.0'
            : '1080p · H.264 8bit · AAC 2.0',
        'sub_group': '简中 ASS',
      });
      batch.insert('releases', {
        'id': primaryIsBd ? webId : bdId,
        'work_id': workId,
        'release_type': primaryIsBd ? 'WEB-DL' : 'BD 原画',
        'label': primaryIsBd ? 'WEB-DL 1080p' : 'BDMV Remux 1080p',
        'video_spec': primaryIsBd
            ? '1080p · H.264 8bit · AAC 2.0'
            : '1080p · HEVC 10bit · FLAC 2.0',
        'sub_group': '简中 ASS',
      });

      for (int ep = 1; ep <= 8; ep++) {
        final epId = '${workId}_ep_$ep';
        batch.insert('episodes', {
          'id': epId,
          'work_id': workId,
          'episode_number': ep,
          'title': '第 ${ep.toString().padLeft(2, '0')} 集',
          'duration_seconds': 1440,
        });
      }

      batch.insert('watch_progress', {
        'work_id': workId,
        'episode_number': w['lastEp'],
        'position_seconds': w['lastSec'],
        'duration_seconds': 1440,
        'last_release_type': w['edition'],
        'updated_at': now - i * 60000,
      });
    }

    // 默认内置两个完全本地/干净的可插拔插槽（零外部站硬编码）
    batch.insert('plugin_slots', {
      'id': 'builtin_local_files',
      'name': '本地文件直读槽',
      'kind': 'source',
      'slot_type': 'local_directory',
      'enabled': 1,
      'config_json': jsonEncode({'directories': <String>[]}),
      'created_at': now,
    });
    batch.insert('plugin_slots', {
      'id': 'builtin_local_subtitles',
      'name': '本地外挂字幕槽',
      'kind': 'subtitle',
      'slot_type': 'local_subtitle',
      'enabled': 1,
      'config_json': jsonEncode({'directories': <String>[]}),
      'created_at': now,
    });

    await batch.commit(noResult: true);
  }

  // ==================== Queries & Writes ====================

  Future<List<AnimeShowcaseItem>> loadShowcaseItems() async {
    final workRows = await _db.query('works', orderBy: 'created_at DESC');
    final releaseRows = await _db.query('releases');
    final epRows = await _db.query(
      'episodes',
      orderBy: 'episode_number ASC',
    );
    final progRows = await _db.query(
      'watch_progress',
      orderBy: 'updated_at DESC',
    );

    final relByWork = <String, List<Release>>{};
    for (final row in releaseRows) {
      final rel = Release.fromMap(row);
      relByWork.putIfAbsent(rel.workId, () => []).add(rel);
    }

    final epByWork = <String, List<Episode>>{};
    for (final row in epRows) {
      final ep = Episode.fromMap(row);
      epByWork.putIfAbsent(ep.workId, () => []).add(ep);
    }

    final latestProgByWork = <String, WatchProgress>{};
    for (final row in progRows) {
      final prog = WatchProgress.fromMap(row);
      latestProgByWork.putIfAbsent(prog.workId, () => prog);
    }

    return workRows.map((row) {
      final work = Work.fromMap(row);
      return AnimeShowcaseItem(
        work: work,
        releases: relByWork[work.id] ?? const [],
        episodes: epByWork[work.id] ?? const [],
        latestProgress: latestProgByWork[work.id],
      );
    }).toList();
  }

  Future<void> upsertWork(Work work) async {
    await _db.insert(
      'works',
      work.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertEpisode(Episode episode) async {
    await _db.insert(
      'episodes',
      episode.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertRelease(Release release) async {
    await _db.insert(
      'releases',
      release.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertMediaStream(MediaStream stream) async {
    await _db.insert(
      'media_streams',
      stream.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertSubtitleTrack(SubtitleTrackModel track) async {
    await _db.insert(
      'subtitle_tracks',
      track.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<MediaStream>> getStreamsForWorkEpisode(
    String workId,
    int episodeNumber,
  ) async {
    final rows = await _db.rawQuery('''
      SELECT ms.*
      FROM media_streams ms
      INNER JOIN episodes ep ON ms.episode_id = ep.id
      WHERE ep.work_id = ? AND ep.episode_number = ?
      ORDER BY ms.created_at DESC
    ''', [workId, episodeNumber]);
    return rows.map(MediaStream.fromMap).toList();
  }

  Future<List<SubtitleTrackModel>> getSubtitlesForWorkEpisode(
    String workId,
    int episodeNumber,
  ) async {
    final rows = await _db.rawQuery('''
      SELECT st.*
      FROM subtitle_tracks st
      INNER JOIN episodes ep ON st.episode_id = ep.id
      WHERE ep.work_id = ? AND ep.episode_number = ?
    ''', [workId, episodeNumber]);
    return rows.map(SubtitleTrackModel.fromMap).toList();
  }

  /// 防归零续播写入：按 (work_id, episode_number) 独立保存，不随片源/链接变化归零
  Future<void> saveWatchProgress({
    required String workId,
    required int episodeNumber,
    required int positionSeconds,
    required int durationSeconds,
    required String releaseType,
  }) async {
    await _db.insert(
      'watch_progress',
      WatchProgress(
        workId: workId,
        episodeNumber: episodeNumber,
        positionSeconds: positionSeconds,
        durationSeconds: durationSeconds > 0 ? durationSeconds : 1440,
        lastReleaseType: releaseType,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ).toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<WatchProgress?> getWatchProgress(
    String workId,
    int episodeNumber,
  ) async {
    final rows = await _db.query(
      'watch_progress',
      where: 'work_id = ? AND episode_number = ?',
      whereArgs: [workId, episodeNumber],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return WatchProgress.fromMap(rows.first);
  }

  Future<List<WatchProgress>> getRecentWatchProgress({int limit = 10}) async {
    final rows = await _db.query(
      'watch_progress',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(WatchProgress.fromMap).toList();
  }

  // ==================== Settings ====================

  Future<AppSettings> loadSettings() async {
    final rows = await _db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['app_settings_v1'],
      limit: 1,
    );
    if (rows.isEmpty) return const AppSettings();
    try {
      final decoded =
          jsonDecode(rows.first['value'] as String) as Map<String, dynamic>;
      return AppSettings.fromJson(decoded);
    } catch (_) {
      return const AppSettings();
    }
  }

  Future<void> saveSettings(AppSettings settings) async {
    await _db.insert(
      'app_settings',
      {
        'key': 'app_settings_v1',
        'value': jsonEncode(settings.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ==================== Pluggable Slots ====================

  Future<List<SlotConfig>> loadPluginSlots() async {
    final rows = await _db.query('plugin_slots', orderBy: 'created_at ASC');
    return rows.map(SlotConfig.fromDbMap).toList();
  }

  Future<void> upsertPluginSlot(SlotConfig slot) async {
    await _db.insert(
      'plugin_slots',
      slot.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deletePluginSlot(String id) async {
    await _db.delete('plugin_slots', where: 'id = ?', whereArgs: [id]);
  }

  // ==================== JSON Backup Export / Import ====================

  Future<String> exportBackupJson() async {
    final works = await _db.query('works');
    final episodes = await _db.query('episodes');
    final releases = await _db.query('releases');
    final streams = await _db.query('media_streams');
    final subtitles = await _db.query('subtitle_tracks');
    final progress = await _db.query('watch_progress');
    final settings = await loadSettings();
    final slots = await _db.query('plugin_slots');

    final payload = {
      'schemaVersion': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': settings.toJson(),
      'works': works,
      'episodes': episodes,
      'releases': releases,
      'media_streams': streams,
      'subtitle_tracks': subtitles,
      'watch_progress': progress,
      'plugin_slots': slots,
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<int> importBackupJson(String jsonString) async {
    final decoded = jsonDecode(jsonString) as Map<String, dynamic>;
    final schemaVersion = decoded['schemaVersion'] as int? ?? 1;
    if (schemaVersion != 1) {
      throw FormatException('Unsupported backup schema version: $schemaVersion');
    }

    int restoredProgressCount = 0;

    await _db.transaction((txn) async {
      for (final table in [
        'works',
        'episodes',
        'releases',
        'media_streams',
        'subtitle_tracks',
        'plugin_slots',
      ]) {
        final list = (decoded[table] as List?) ?? const [];
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            await txn.insert(
              table,
              item,
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        }
      }

      final progressList = (decoded['watch_progress'] as List?) ?? const [];
      for (final item in progressList) {
        if (item is Map<String, dynamic>) {
          await txn.insert(
            'watch_progress',
            item,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          restoredProgressCount++;
        }
      }

      final settingsJson = decoded['settings'];
      if (settingsJson is Map<String, dynamic>) {
        await txn.insert(
          'app_settings',
          {
            'key': 'app_settings_v1',
            'value': jsonEncode(AppSettings.fromJson(settingsJson).toJson()),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });

    return restoredProgressCount;
  }

  Future<void> close() => _db.close();
}
