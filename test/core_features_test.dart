import 'dart:io';

import 'package:anime_client/core/cache/temp_cache_manager.dart';
import 'package:anime_client/core/database/app_database.dart';
import 'package:anime_client/core/subtitle/opencc_ass_converter.dart';
import 'package:anime_client/domain/models/anime_models.dart';
import 'package:anime_client/plugins/builtin_slots.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('OpenCcAssConverter (Official OpenCC + ASS Effect Preservation)', () {
    late OpenCcAssConverter converter;

    setUpAll(() async {
      final tsChars =
          await File('assets/opencc/TSCharacters.txt').readAsString();
      final tsPhrases =
          await File('assets/opencc/TSPhrases.txt').readAsString();
      converter = OpenCcAssConverter.fromDictionaryStrings(
        tsCharactersContent: tsChars,
        tsPhrasesContent: tsPhrases,
      );
    });

    test('loads official OpenCC dictionaries with thousands of entries', () {
      expect(converter.characterEntryCount, greaterThan(3000));
      expect(converter.phraseEntryCount, greaterThan(300));
    });

    test('converts ASS Dialogue text while preserving Styles and override tags',
        () {
      const sampleAss = '''
[Script Info]
Title: 繁體測試腳本
PlayResX: 1920
PlayResY: 1080

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,方正準圓_GBK,58,&H00FFFFFF,&H000000FF,&H00000000,&H64000000,0,0,0,0,100,100,0,0,1,2,1,2,20,20,24,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Comment: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,這行註釋不應被改動
Dialogue: 0,0:00:02.00,0:00:06.50,Default,,0,0,0,,{\\pos(960,980)\\fad(200,200)\\fn方正準圓_GBK}今天的晚霞真美啊，電車好像開進了雲層裡。\\N望遠鏡的焦距已經校準完畢！
''';

      final converted = converter.convertAssPreservingEffects(sampleAss);

      // 1. [Script Info], [V4+ Styles], Comment must remain intact
      expect(converted, contains('Title: 繁體測試腳本'));
      expect(converted, contains('Style: Default,方正準圓_GBK,58'));
      expect(converted, contains('Comment: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,這行註釋不應被改動'));

      // 2. Override tags {...} & \N escape must remain 100% untouched
      expect(
        converted,
        contains(r'{\pos(960,980)\fad(200,200)\fn方正準圓_GBK}'),
      );
      expect(converted, contains(r'\N'));

      // 3. Spoken dialogue text must be simplified
      expect(converted, contains('电车好像开进了云层里。'));
      expect(converted, contains('望远镜的焦距已经校准完毕！'));
    });

    test('converts SRT while preserving timestamps and HTML tags', () {
      const srt = '''
1
00:00:01,000 --> 00:00:04,500
<i>電車開進了雲層裡</i>
''';
      final converted = converter.convertSrtOrVtt(srt);
      expect(converted, contains('00:00:01,000 --> 00:00:04,500'));
      expect(converted, contains('<i>电车开进了云层里</i>'));
    });
  });

  group('AppDatabase (6-Table Schema, Anti-Zero Resume & Backup)', () {
    late Directory tempDir;
    late AppDatabase db;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('anime_db_test_');
      db = await AppDatabase.open(customPath: p.join(tempDir.path, 'test.db'));
    });

    tearDown(() async {
      await db.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists watch_progress independently across release/stream switches',
        () async {
      await db.saveWatchProgress(
        workId: 'summer-train',
        episodeNumber: 3,
        positionSeconds: 785,
        durationSeconds: 1440,
        releaseType: 'BD 原画',
      );

      // Register a new WEB-DL stream for the exact same episode (simulating source switch)
      await db.upsertMediaStream(
        const MediaStream(
          id: 'stream_new_web',
          episodeId: 'summer-train_ep_3',
          releaseId: 'summer-train_rel_web',
          sourceSlotId: 'builtin_local_files',
          uri: r'C:\fake\ep03_web.mkv',
          streamType: 'local_file',
          isLocal: true,
          createdAt: 1000,
        ),
      );

      final prog = await db.getWatchProgress('summer-train', 3);
      expect(prog, isNotNull);
      expect(prog!.positionSeconds, 785);
    });

    test('exports and restores full JSON backup cleanly', () async {
      await db.saveWatchProgress(
        workId: 'star-observer',
        episodeNumber: 5,
        positionSeconds: 1122,
        durationSeconds: 1440,
        releaseType: 'BD 原画',
      );
      final backupJson = await db.exportBackupJson();

      // Open a brand new DB and import backup
      final db2 =
          await AppDatabase.open(customPath: p.join(tempDir.path, 'restored.db'));
      final count = await db2.importBackupJson(backupJson);
      expect(count, greaterThanOrEqualTo(1));

      final restored = await db2.getWatchProgress('star-observer', 5);
      expect(restored, isNotNull);
      expect(restored!.positionSeconds, 1122);
      await db2.close();
    });
  });

  group('TempCacheManager & Loopback Security Guard', () {
    test('writes temp subtitles, tracks bytes, and clears cleanly on exit',
        () async {
      final dir = await Directory.systemTemp.createTemp('anime_cache_test_');
      try {
        final cache = await TempCacheManager.init(
          customRootPath: dir.path,
          limitGb: 4.0,
        );
        await cache.writeTempSubtitle('sample.ass', 'Dialogue: test');
        final stats1 = await cache.inspectStats();
        expect(stats1.fileCount, 1);
        expect(stats1.usedBytes, greaterThan(0));

        await cache.clearAll();
        final stats2 = await cache.inspectStats();
        expect(stats2.fileCount, 0);
        expect(stats2.usedBytes, 0);
      } finally {
        if (dir.existsSync()) await dir.delete(recursive: true);
      }
    });

    test('enforces 127.0.0.1 loopback and blocks dangerous endpoints', () {
      expect(
        () => TempCacheManager.assertSafeLoopbackEndpoint(
          Uri.parse('http://127.0.0.1:8090/stream?link=test'),
        ),
        returnsNormally,
      );
      expect(
        () => TempCacheManager.assertSafeLoopbackEndpoint(
          Uri.parse('http://192.168.1.50:8090/stream'),
        ),
        throwsA(isA<SecurityException>()),
      );
      expect(
        () => TempCacheManager.assertSafeLoopbackEndpoint(
          Uri.parse('http://127.0.0.1:8090/shutdown'),
        ),
        throwsA(isA<SecurityException>()),
      );
    });
  });

  group('MediaFilenameParser', () {
    test('parses episode numbers and distinguishes release types', () {
      expect(
        MediaFilenameParser.extractEpisodeNumber('[VCB-Studio] Frieren [04][Ma10p_1080p][BDRip].mkv'),
        4,
      );
      expect(
        MediaFilenameParser.inferReleaseType('[VCB-Studio] Frieren [04][Ma10p_1080p][BDRip].mkv'),
        'BD 原画',
      );
      expect(
        MediaFilenameParser.inferReleaseType('Anime.S01E12.1080p.WEB-DL.AAC.mkv'),
        'WEB-DL',
      );
      expect(
        MediaFilenameParser.extractEpisodeNumber('Anime.S01E12.1080p.WEB-DL.AAC.mkv'),
        12,
      );
    });
  });
}
