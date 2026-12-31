import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// V4.1.1 历史目录无损兼容迁移器：
/// V4.1 将 Windows `Runner.rc` 的应用标识从 `dev.private.anime\anime_client`
/// 升级为 `ArkACG Studio\ArkACG` 后，`getApplicationSupportDirectory()` 指向了新目录。
/// 本迁移器在启动时只读扫描旧目录（绝不删除旧文件），将已导入的 Kazumi 在线规则、
/// 自定义插槽、观看进度、个人头像/横幅、收藏、随机加载壁纸与截图无损合并至当前目录。
class LegacyDataMigrator {
  static const String _dbMigrationFlagKey = 'legacy_db_migrated_v411';
  static const String _userStoreMigrationMarker =
      '.legacy_userdata_migrated_v411';

  static const Set<String> _mockWorkIds = {
    'summer-train',
    'star-observer',
    'rainy-cafe',
    'coastal-breeze',
    'night-courier',
    'neon-records',
  };

  /// 探测本机所有可能存在的历史版本 ApplicationSupportDirectory 候选路径
  static List<Directory> discoverLegacySupportDirs({
    required Directory currentSupportDir,
    List<Directory>? customCandidates,
  }) {
    final currentNorm = p.normalize(currentSupportDir.absolute.path).toLowerCase();
    final rawCandidates = <Directory>[];

    if (customCandidates != null) {
      rawCandidates.addAll(customCandidates);
    } else if (Platform.isWindows) {
      final appDataEnv = Platform.environment['APPDATA'];
      final roamingRoot = (appDataEnv != null && appDataEnv.trim().isNotEmpty)
          ? Directory(appDataEnv.trim())
          : currentSupportDir.parent.parent;

      if (roamingRoot.existsSync()) {
        rawCandidates.addAll([
          Directory(p.join(roamingRoot.path, 'dev.private.anime', 'anime_client')),
          Directory(p.join(roamingRoot.path, 'com.example', 'anime_client')),
          Directory(p.join(roamingRoot.path, 'anime_client')),
        ]);
      }
    }

    final seen = <String>{};
    final result = <Directory>[];
    for (final dir in rawCandidates) {
      final norm = p.normalize(dir.absolute.path).toLowerCase();
      if (norm == currentNorm) continue;
      if (seen.add(norm) && dir.existsSync()) {
        result.add(dir);
      }
    }
    return result;
  }

  /// 无损合并历史 SQLite 数据库中的 Kazumi 在线规则、插槽、设置与观看进度
  static Future<int> migrateLegacyDatabasesIfNeeded({
    required Database targetDb,
    required Directory currentSupportDir,
    List<Directory>? customLegacySupportDirs,
  }) async {
    final legacyDirs = discoverLegacySupportDirs(
      currentSupportDir: currentSupportDir,
      customCandidates: customLegacySupportDirs,
    );
    if (legacyDirs.isEmpty) return 0;

    final flagRows = await targetDb.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [_dbMigrationFlagKey],
      limit: 1,
    );
    final alreadyMigrated = flagRows.isNotEmpty;

    final currentRulesCount = _firstInt(
      await targetDb.rawQuery('SELECT COUNT(*) AS cnt FROM kazumi_rules'),
    );

    // 若已迁移过且当前库内已有在线规则，则直接跳过，零额外启动开销
    if (alreadyMigrated && currentRulesCount > 0) {
      return 0;
    }

    int migratedRulesTotal = 0;

    for (final legacySupport in legacyDirs) {
      final legacyDbFile = File(
        p.join(legacySupport.path, 'local_data', 'anime_client_v1.db'),
      );
      if (!legacyDbFile.existsSync()) continue;

      Database? legacyDb;
      try {
        legacyDb = await databaseFactory.openDatabase(
          legacyDbFile.path,
          options: OpenDatabaseOptions(readOnly: true),
        );

        final tableRows = await legacyDb.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        );
        final tables = tableRows
            .map((r) => (r['name'] as String? ?? '').trim())
            .where((s) => s.isNotEmpty)
            .toSet();

        await targetDb.transaction((txn) async {
          // 1. 恢复核心 Kazumi 在线片源规则（稀饭动漫 / giriGiriLove 等）
          if (tables.contains('kazumi_rules')) {
            final legacyRules = await legacyDb!.query('kazumi_rules');
            final existingRows = await txn.query(
              'kazumi_rules',
              columns: ['id', 'name'],
            );
            final existingIds =
                existingRows.map((r) => r['id']?.toString() ?? '').toSet();
            final existingNames = existingRows
                .map((r) => (r['name']?.toString() ?? '').toLowerCase())
                .toSet();

            for (final row in legacyRules) {
              final id = row['id']?.toString() ?? '';
              final nameLower = (row['name']?.toString() ?? '').toLowerCase();
              if (id.isEmpty ||
                  existingIds.contains(id) ||
                  existingNames.contains(nameLower)) {
                continue;
              }
              await txn.insert(
                'kazumi_rules',
                Map<String, Object?>.from(row),
                conflictAlgorithm: ConflictAlgorithm.ignore,
              );
              existingIds.add(id);
              existingNames.add(nameLower);
              migratedRulesTotal++;
            }
          }

          // 2. 首次迁移时同步历史设置、自定义插槽、自定义封面作品与最新观看进度
          if (!alreadyMigrated) {
            if (tables.contains('app_settings')) {
              final curSetting = await txn.query(
                'app_settings',
                where: 'key = ?',
                whereArgs: ['app_settings_v1'],
                limit: 1,
              );
              if (curSetting.isEmpty) {
                final legSetting = await legacyDb!.query(
                  'app_settings',
                  where: 'key = ?',
                  whereArgs: ['app_settings_v1'],
                  limit: 1,
                );
                if (legSetting.isNotEmpty) {
                  await txn.insert(
                    'app_settings',
                    Map<String, Object?>.from(legSetting.first),
                    conflictAlgorithm: ConflictAlgorithm.replace,
                  );
                }
              }
            }

            if (tables.contains('plugin_slots')) {
              final legSlots = await legacyDb!.query('plugin_slots');
              for (final row in legSlots) {
                await txn.insert(
                  'plugin_slots',
                  Map<String, Object?>.from(row),
                  conflictAlgorithm: ConflictAlgorithm.ignore,
                );
              }
            }

            if (tables.contains('works')) {
              final legWorks = await legacyDb!.query('works');
              for (final row in legWorks) {
                final wid = row['id']?.toString() ?? '';
                if (wid.isEmpty || _mockWorkIds.contains(wid)) continue;
                final clean = Map<String, Object?>.from(row)
                  ..remove('svg_scene_key');
                await txn.insert(
                  'works',
                  clean,
                  conflictAlgorithm: ConflictAlgorithm.ignore,
                );
              }
            }

            for (final childTable in const [
              'episodes',
              'releases',
              'media_streams',
              'subtitle_tracks',
            ]) {
              if (!tables.contains(childTable)) continue;
              final rows = await legacyDb!.query(childTable);
              for (final row in rows) {
                try {
                  await txn.insert(
                    childTable,
                    Map<String, Object?>.from(row),
                    conflictAlgorithm: ConflictAlgorithm.ignore,
                  );
                } catch (_) {}
              }
            }

            if (tables.contains('watch_progress')) {
              final legProg = await legacyDb!.query('watch_progress');
              for (final row in legProg) {
                final wid = row['work_id']?.toString() ?? '';
                final epNum = (row['episode_number'] as num?)?.toInt();
                final legUpdated = (row['updated_at'] as num?)?.toInt() ?? 0;
                if (wid.isEmpty || epNum == null) continue;
                final cur = await txn.query(
                  'watch_progress',
                  where: 'work_id = ? AND episode_number = ?',
                  whereArgs: [wid, epNum],
                  limit: 1,
                );
                final curUpdated = cur.isEmpty
                    ? -1
                    : ((cur.first['updated_at'] as num?)?.toInt() ?? 0);
                if (legUpdated > curUpdated) {
                  await txn.insert(
                    'watch_progress',
                    Map<String, Object?>.from(row),
                    conflictAlgorithm: ConflictAlgorithm.replace,
                  );
                }
              }
            }
          }
        });
      } catch (_) {
        // 单个旧库异常绝不阻断客户端正常启动
      } finally {
        try {
          await legacyDb?.close();
        } catch (_) {}
      }
    }

    if (!alreadyMigrated) {
      await targetDb.insert(
        'app_settings',
        {
          'key': _dbMigrationFlagKey,
          'value': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    return migratedRulesTotal;
  }

  /// 无损合并历史 `ArkACG/` 用户目录中的头像、横幅、随机加载封面、截帧、收藏与观看历史
  static Future<void> migrateLegacyUserDataIfNeeded({
    required Directory targetArkDir,
    required Directory currentSupportDir,
    List<Directory>? customLegacySupportDirs,
  }) async {
    final marker = File(p.join(targetArkDir.path, _userStoreMigrationMarker));
    if (marker.existsSync()) return;

    final legacyDirs = discoverLegacySupportDirs(
      currentSupportDir: currentSupportDir,
      customCandidates: customLegacySupportDirs,
    );
    if (legacyDirs.isEmpty) return;

    bool migratedAnything = false;

    for (final legacySupport in legacyDirs) {
      final legacyArkDir = Directory(p.join(legacySupport.path, 'ArkACG'));
      if (!legacyArkDir.existsSync()) continue;

      // 1. 拷贝资源子目录文件（profile / player_backdrops / screenshots）
      for (final sub in const ['profile', 'player_backdrops', 'screenshots']) {
        final srcSub = Directory(p.join(legacyArkDir.path, sub));
        if (!srcSub.existsSync()) continue;
        final dstSub = Directory(p.join(targetArkDir.path, sub));
        if (!dstSub.existsSync()) {
          await dstSub.create(recursive: true);
        }
        for (final entity in srcSub.listSync(followLinks: false)) {
          if (entity is! File) continue;
          final dstFile = File(p.join(dstSub.path, p.basename(entity.path)));
          if (!dstFile.existsSync()) {
            try {
              await entity.copy(dstFile.path);
              migratedAnything = true;
            } catch (_) {}
          }
        }
      }

      // 2. 合并 profile.json（并修正指向旧 profile 目录的头像/横幅绝对路径）
      final legProfileFile = File(p.join(legacyArkDir.path, 'profile.json'));
      final dstProfileFile = File(p.join(targetArkDir.path, 'profile.json'));
      if (legProfileFile.existsSync()) {
        try {
          final legMap = Map<String, dynamic>.from(
            jsonDecode(await legProfileFile.readAsString()) as Map,
          );
          final dstProfileDir = p.join(targetArkDir.path, 'profile');
          for (final pathKey in const ['avatarPath', 'bannerPath']) {
            final rawP = (legMap[pathKey] as String? ?? '').trim();
            if (rawP.isNotEmpty) {
              final relocated = p.join(dstProfileDir, p.basename(rawP));
              if (File(relocated).existsSync()) {
                legMap[pathKey] = relocated;
              }
            }
          }

          if (!dstProfileFile.existsSync()) {
            await _writeJsonAtomic(dstProfileFile, legMap);
            migratedAnything = true;
          } else {
            final curMap = Map<String, dynamic>.from(
              jsonDecode(await dstProfileFile.readAsString()) as Map,
            );
            bool changed = false;
            if ((curMap['avatarPath'] as String? ?? '').trim().isEmpty &&
                (legMap['avatarPath'] as String? ?? '').trim().isNotEmpty) {
              curMap['avatarPath'] = legMap['avatarPath'];
              changed = true;
            }
            if ((curMap['bannerPath'] as String? ?? '').trim().isEmpty &&
                (legMap['bannerPath'] as String? ?? '').trim().isNotEmpty) {
              curMap['bannerPath'] = legMap['bannerPath'];
              changed = true;
            }
            if ((curMap['nickname'] as String? ?? '罗德岛博士') == '罗德岛博士' &&
                (legMap['nickname'] as String? ?? '罗德岛博士') != '罗德岛博士') {
              curMap['nickname'] = legMap['nickname'];
              changed = true;
            }
            if ((curMap['signature'] as String? ?? '').contains('罗德岛') &&
                (legMap['signature'] as String? ?? '').trim().isNotEmpty) {
              curMap['signature'] = legMap['signature'];
              changed = true;
            }
            if (changed) {
              await _writeJsonAtomic(dstProfileFile, curMap);
              migratedAnything = true;
            }
          }
        } catch (_) {}
      }

      // 3. 按 subjectId + 时间戳无损合并 collections.json 与 playback_history.json
      await _mergeListJsonById(
        legacyFile: File(p.join(legacyArkDir.path, 'collections.json')),
        targetFile: File(p.join(targetArkDir.path, 'collections.json')),
        idField: 'subjectId',
        timestampField: 'bookmarkedAt',
        onMerged: () => migratedAnything = true,
      );
      await _mergeListJsonById(
        legacyFile: File(p.join(legacyArkDir.path, 'playback_history.json')),
        targetFile: File(p.join(targetArkDir.path, 'playback_history.json')),
        idField: 'subjectId',
        timestampField: 'updatedAt',
        onMerged: () => migratedAnything = true,
      );

      // 4. 合并 search_history.json
      final legSearchFile =
          File(p.join(legacyArkDir.path, 'search_history.json'));
      final dstSearchFile =
          File(p.join(targetArkDir.path, 'search_history.json'));
      if (legSearchFile.existsSync()) {
        try {
          final legList =
              (jsonDecode(await legSearchFile.readAsString()) as List)
                  .map((e) => e.toString().trim())
                  .where((s) => s.isNotEmpty)
                  .toList();
          final curList = dstSearchFile.existsSync()
              ? (jsonDecode(await dstSearchFile.readAsString()) as List)
                  .map((e) => e.toString().trim())
                  .where((s) => s.isNotEmpty)
                  .toList()
              : <String>[];
          final merged = <String>[...curList];
          for (final q in legList) {
            if (!merged.contains(q)) merged.add(q);
          }
          if (merged.length != curList.length) {
            await _writeJsonAtomic(dstSearchFile, merged.take(20).toList());
            migratedAnything = true;
          }
        } catch (_) {}
      }
    }

    if (migratedAnything || legacyDirs.isNotEmpty) {
      try {
        await marker.writeAsString(
          DateTime.now().toIso8601String(),
          flush: true,
        );
      } catch (_) {}
    }
  }

  static Future<void> _mergeListJsonById({
    required File legacyFile,
    required File targetFile,
    required String idField,
    required String timestampField,
    required void Function() onMerged,
  }) async {
    if (!legacyFile.existsSync()) return;
    try {
      final legRaw = jsonDecode(await legacyFile.readAsString()) as List;
      if (legRaw.isEmpty) return;

      final byId = <String, Map<String, dynamic>>{};
      if (targetFile.existsSync()) {
        final curRaw = jsonDecode(await targetFile.readAsString()) as List;
        for (final item in curRaw) {
          if (item is Map) {
            final map = Map<String, dynamic>.from(item);
            final id = (map[idField] as String? ?? '').trim();
            if (id.isNotEmpty) byId[id] = map;
          }
        }
      }

      bool changed = false;
      for (final item in legRaw) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final id = (map[idField] as String? ?? '').trim();
        if (id.isEmpty) continue;
        final existing = byId[id];
        if (existing == null) {
          byId[id] = map;
          changed = true;
        } else {
          final legTs = (map[timestampField] as num?)?.toInt() ?? 0;
          final curTs = (existing[timestampField] as num?)?.toInt() ?? 0;
          if (legTs > curTs) {
            byId[id] = map;
            changed = true;
          }
        }
      }

      if (changed) {
        await _writeJsonAtomic(targetFile, byId.values.toList());
        onMerged();
      }
    } catch (_) {}
  }

  static Future<void> _writeJsonAtomic(File file, Object data) async {
    final tmp = File('${file.path}.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(data);
    await tmp.writeAsString(encoded, flush: true);
    if (file.existsSync()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  static int _firstInt(List<Map<String, Object?>> rows) {
    if (rows.isEmpty) return 0;
    final val = rows.first.values.first;
    return (val as num?)?.toInt() ?? 0;
  }
}
