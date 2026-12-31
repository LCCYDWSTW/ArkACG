import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqflite_native;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../domain/models/anime_models.dart';
import '../../domain/slots/provider_slots.dart';
import '../kazumi/kazumi_rule.dart';
import '../storage/legacy_data_migrator.dart';

/// 本地 SQLite 数据库管理（Schema V2）：
/// 严格区分 works / episodes / releases / media_streams / subtitle_tracks / watch_progress
/// 彻底移除 V1 占位假数据，预置可自由编辑/启停的本地直读与 RSS/磁力插槽模板。
class AppDatabase {
  AppDatabase._(this._db);

  final Database _db;

  static const _legacyMockWorkIds = [
    'summer-train',
    'star-observer',
    'rainy-cafe',
    'coastal-breeze',
    'night-courier',
    'neon-records',
  ];

  static Future<AppDatabase> open({
    String? customPath,
    List<Directory>? legacySupportDirs,
  }) async {
    final DatabaseFactory activeFactory;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      activeFactory = databaseFactoryFfi;
    } else {
      activeFactory = sqflite_native.databaseFactory;
    }

    Directory? supportDir;
    final String dbPath;
    if (customPath != null) {
      dbPath = customPath;
      supportDir = File(customPath).parent.parent;
    } else {
      supportDir = await getApplicationSupportDirectory();
      final dataDir = Directory(p.join(supportDir.path, 'local_data'));
      if (!dataDir.existsSync()) {
        dataDir.createSync(recursive: true);
      }
      dbPath = p.join(dataDir.path, 'anime_client_v1.db');
    }

    final db = await activeFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 5,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          await _createSchema(db);
          await _seedDefaultPluginSlots(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await _migrateV1ToV2(db);
          }
          if (oldVersion < 3) {
            try {
              await db.execute(
                "ALTER TABLE works ADD COLUMN custom_wallpaper_path TEXT NOT NULL DEFAULT ''",
              );
            } catch (_) {}
            await _seedDefaultPluginSlots(db);
          }
          if (oldVersion < 4) {
            await _createKazumiRulesTable(db);
          }
          if (oldVersion < 5) {
            await _seedDefaultPluginSlots(db);
          }
        },
      ),
    );

    if (customPath == null || legacySupportDirs != null) {
      await LegacyDataMigrator.migrateLegacyDatabasesIfNeeded(
        targetDb: db,
        currentSupportDir: supportDir,
        customLegacySupportDirs: legacySupportDirs,
      );
    }

    return AppDatabase._(db);
  }

  static Future<void> _createSchema(Database db) async {
    // 1. 作品表
    await db.execute('''
      CREATE TABLE works (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        original_title TEXT NOT NULL DEFAULT '',
        description TEXT NOT NULL DEFAULT '',
        score TEXT NOT NULL DEFAULT '8.0',
        year INTEGER NOT NULL DEFAULT 2026,
        categories TEXT NOT NULL DEFAULT '["all"]',
        air_day INTEGER NOT NULL DEFAULT 1,
        air_time TEXT NOT NULL DEFAULT '23:00',
        poster_url TEXT NOT NULL DEFAULT '',
        banner_url TEXT NOT NULL DEFAULT '',
        custom_wallpaper_path TEXT NOT NULL DEFAULT '',
        bangumi_id INTEGER,
        anilist_id INTEGER,
        total_episodes INTEGER NOT NULL DEFAULT 12,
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

    // 6. 防归零续播进度表 — 严格按 (work_id, episode_number) 独立保存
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

    await db.execute('''
      CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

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

    await _createKazumiRulesTable(db);
  }

  static Future<void> _createKazumiRulesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS kazumi_rules (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        base_url TEXT NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 1,
        sort_order INTEGER NOT NULL DEFAULT 0,
        rule_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
  }

  static Future<void> _migrateV1ToV2(Database db) async {
    final alterations = [
      "ALTER TABLE works ADD COLUMN original_title TEXT NOT NULL DEFAULT ''",
      'ALTER TABLE works ADD COLUMN year INTEGER NOT NULL DEFAULT 2026',
      "ALTER TABLE works ADD COLUMN poster_url TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE works ADD COLUMN banner_url TEXT NOT NULL DEFAULT ''",
      'ALTER TABLE works ADD COLUMN bangumi_id INTEGER',
      'ALTER TABLE works ADD COLUMN anilist_id INTEGER',
      'ALTER TABLE works ADD COLUMN total_episodes INTEGER NOT NULL DEFAULT 12',
    ];
    for (final sql in alterations) {
      try {
        await db.execute(sql);
      } catch (_) {}
    }

    // 清除 V1 占位假番剧数据，保留用户已添加的本地视频与真实续播记录
    final placeholders = List.filled(_legacyMockWorkIds.length, '?').join(',');
    await db.delete(
      'works',
      where: 'id IN ($placeholders)',
      whereArgs: _legacyMockWorkIds,
    );
    await db.delete(
      'watch_progress',
      where: 'work_id IN ($placeholders)',
      whereArgs: _legacyMockWorkIds,
    );

    await _seedDefaultPluginSlots(db);
  }

  /// 预置默认插槽（所有 RSS 域名均为数据库中的可编辑规则，用户可在「我」页面随时改域名、启停或删除）
  static Future<void> _seedDefaultPluginSlots(Database db) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final presets = [
      {
        'id': 'builtin_local_files',
        'name': '本地文件直读槽',
        'kind': 'source',
        'slot_type': 'local_directory',
        'enabled': 1,
        'config_json': jsonEncode({'directories': <String>[]}),
        'created_at': now,
      },
      {
        'id': 'builtin_local_subtitles',
        'name': '本地外挂字幕槽',
        'kind': 'subtitle',
        'slot_type': 'local_subtitle',
        'enabled': 1,
        'config_json': jsonEncode({'directories': <String>[]}),
        'created_at': now + 1,
      },
      {
        'id': 'preset_mikan_rss',
        'name': '蜜柑计划 Mikan RSS（自动镜像切换）',
        'kind': 'source',
        'slot_type': 'rss_magnet',
        'enabled': 1,
        'config_json': jsonEncode({
          'url': 'https://mikanime.tv/RSS/Search?searchstr={query}',
        }),
        'created_at': now + 2,
      },
      {
        'id': 'preset_acgrip_rss',
        'name': 'ACG.RIP 高清番剧 RSS（可改域名）',
        'kind': 'source',
        'slot_type': 'rss_magnet',
        'enabled': 1,
        'config_json': jsonEncode({
          'url': 'https://acg.rip/.xml?term={query}',
        }),
        'created_at': now + 3,
      },
      {
        'id': 'preset_generic_bt_rss',
        'name': '动漫花园 DMHY RSS（可改域名）',
        'kind': 'source',
        'slot_type': 'rss_magnet',
        'enabled': 1,
        'config_json': jsonEncode({
          'url': 'https://share.dmhy.org/topics/rss/rss.xml?keyword={query}',
        }),
        'created_at': now + 4,
      },
      {
        'id': 'preset_nyaa_rss',
        'name': 'Nyaa 动漫 RSS（含做种数，可改域名）',
        'kind': 'source',
        'slot_type': 'rss_magnet',
        'enabled': 1,
        'config_json': jsonEncode({
          'url': 'https://nyaa.si/?page=rss&q={query}&c=1_0&f=0',
        }),
        'created_at': now + 5,
      },
    ];

    for (final row in presets) {
      await db.insert(
        'plugin_slots',
        row,
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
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

  Future<List<WatchProgress>> getRecentWatchProgress({int limit = 12}) async {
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
      var parsed = AppSettings.fromJson(decoded);
      // V4.3.2 一次性平滑升级：旧版默认 'system' 易被死代理拖死，自动迁移为「智能分流（smart）」
      final migratedRows = await _db.query(
        'app_settings',
        where: 'key = ?',
        whereArgs: ['network_mode_v432_migrated'],
        limit: 1,
      );
      if (migratedRows.isEmpty) {
        if (parsed.proxyMode == 'system') {
          parsed = parsed.copyWith(proxyMode: 'smart');
          await saveSettings(parsed);
        }
        await _db.insert(
          'app_settings',
          {'key': 'network_mode_v432_migrated', 'value': '1'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      return parsed;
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

  // ==================== Kazumi Online Rules ====================

  Future<List<KazumiRule>> loadKazumiRules() async {
    final rows = await _db.query(
      'kazumi_rules',
      orderBy: 'sort_order ASC, updated_at DESC',
    );
    return rows.map(KazumiRule.fromDbMap).toList();
  }

  Future<void> upsertKazumiRule(KazumiRule rule) async {
    await _db.insert(
      'kazumi_rules',
      rule.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertKazumiRules(List<KazumiRule> rules) async {
    final batch = _db.batch();
    for (final r in rules) {
      batch.insert(
        'kazumi_rules',
        r.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<void> deleteKazumiRule(String id) async {
    await _db.delete('kazumi_rules', where: 'id = ?', whereArgs: [id]);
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
      'schemaVersion': 2,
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
    if (schemaVersion != 1 && schemaVersion != 2) {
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
            final clean = Map<String, Object?>.from(item);
            // 兼容 V1 备份移除旧字段 svg_scene_key
            if (table == 'works') {
              clean.remove('svg_scene_key');
            }
            await txn.insert(
              table,
              clean,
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
