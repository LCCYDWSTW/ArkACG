import 'dart:io';

import 'package:anime_client/app/app_controller.dart';
import 'package:anime_client/core/cache/temp_cache_manager.dart';
import 'package:anime_client/core/database/app_database.dart';
import 'package:anime_client/core/network/proxy_http_client.dart';
import 'package:anime_client/core/services/bangumi_service.dart';
import 'package:anime_client/core/services/magnet_source_resolver.dart';
import 'package:anime_client/core/streaming/torrserver_manager.dart';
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
      expect(converted, contains('Title: 繁體測試腳本'));
      expect(converted, contains('Style: Default,方正準圓_GBK,58'));
      expect(
        converted,
        contains(r'{\pos(960,980)\fad(200,200)\fn方正準圓_GBK}'),
      );
      expect(converted, contains(r'\N'));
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

  group('V2 Bangumi API Parser & Magnet RSS Ranking', () {
    test('parses Bangumi /calendar JSON cleanly', () {
      const sampleCalendar = '''
[
  {
    "weekday": {"id": 5, "cn": "星期五"},
    "items": [
      {
        "id": 400602,
        "name": "葬送のフリーレン",
        "name_cn": "葬送的芙莉莲",
        "air_date": "2023-09-29",
        "rating": {"score": 8.6},
        "images": {"large": "https://lain.bgm.tv/pic/cover/l/test.jpg"},
        "eps": 28
      }
    ]
  }
]
''';
      final entries = BangumiService.parseCalendarJson(sampleCalendar);
      expect(entries.length, 1);
      expect(entries.first.titleCn, '葬送的芙莉莲');
      expect(entries.first.titleOriginal, '葬送のフリーレン');
      expect(entries.first.airDay, 5);
      expect(entries.first.score, '8.6');
      expect(entries.first.totalEpisodes, 28);
    });

    test('parses RSS magnet/torrent feed and ranks CHS + BD 1080p highest', () {
      const sampleRss = '''
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0">
  <channel>
    <item>
      <title>[RawGroup] Frieren - 04 [720p].mkv</title>
      <enclosure url="magnet:?xt=urn:btih:raw720" length="300000000" type="application/x-bittorrent" />
    </item>
    <item>
      <title>[LoliHouse] 葬送的芙莉莲 / Sousou no Frieren - 04 [WEB-DL 1080p HEVC-10bit 繁日双语]</title>
      <enclosure url="magnet:?xt=urn:btih:chtweb" length="650000000" type="application/x-bittorrent" />
    </item>
    <item>
      <title>[VCB-Studio] 葬送的芙莉莲 [04][Ma10p_1080p][BDRip][简日双语]</title>
      <enclosure url="magnet:?xt=urn:btih:chsbd" length="1200000000" type="application/x-bittorrent" />
    </item>
  </channel>
</rss>
''';
      final ranked = MagnetSourceResolver.parseRssXml(
        sampleRss,
        sourceSlotName: 'Mikan RSS',
        targetEpisode: 4,
      );
      expect(ranked.length, 3);
      expect(ranked.first.subGroup, 'VCB-Studio');
      expect(ranked.first.isSimplified, isTrue);
      expect(ranked.first.releaseType, 'BD 原画');
      expect(ranked.first.episodeNumber, 4);
      expect(ranked[1].subGroup, 'LoliHouse');
      expect(ranked[1].isTraditional, isTrue);
      expect(ranked.last.subGroup, 'RawGroup');
    });

    test('ProxyHttpClient always keeps 127.0.0.1 DIRECT even when custom proxy is set',
        () async {
      await ProxyHttpClient.applyConfig(
        const NetworkProxyConfig(
          mode: 'custom',
          customProxyUrl: 'http://127.0.0.1:7890',
        ),
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('http://127.0.0.1:18090/stream/test.mkv'),
        ),
        'DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://api.bgm.tv/calendar'),
        ),
        'PROXY 127.0.0.1:7890; DIRECT',
      );
    });

    test('V2.1 strips season suffixes and generates Chinese-first fallback keywords',
        () {
      final kws = MagnetSourceResolver.buildSearchKeywords(
        titleCn: 'Re：从零开始的异世界生活 第四季 夺还篇',
        originalTitle: 'Re:ゼロから始める異世界生活 4th season',
      );
      expect(kws.first, 'Re：从零开始的异世界生活');
      expect(kws, contains('Re'));
      expect(kws.any((k) => k.contains('ゼロ')), isTrue);
    });

    test('V2.1 Hero filter rejects unaired future anime and English-only summaries',
        () {
      final futureAnime = const RemoteAnimeEntry(
        id: 'bgm_future',
        titleCn: '未开播未来番',
        titleOriginal: 'Future',
        description: '这是一段很长的简体中文简介用于测试未来未开播过滤。',
        score: '9.2',
        numericScore: 9.2,
        year: 2028,
        airDateStr: '2028-04-01',
        airDay: 6,
        airTime: '2028-04-01',
        posterUrl: 'https://example.com/p.jpg',
        categories: ['all', 'seasonal'],
      );
      final englishAnime = const RemoteAnimeEntry(
        id: 'bgm_en',
        titleCn: 'Frieren',
        titleOriginal: 'Sousou no Frieren',
        description: 'An elf mage goes on a journey after defeating the demon king.',
        score: '9.0',
        numericScore: 9.0,
        year: 2023,
        airDateStr: '2023-09-29',
        airDay: 5,
        airTime: '2023-09-29',
        posterUrl: 'https://example.com/p.jpg',
        categories: ['all', 'top'],
      );
      final validAnime = const RemoteAnimeEntry(
        id: 'bgm_400602',
        titleCn: '葬送的芙莉莲',
        titleOriginal: '葬送のフリーレン',
        description: '打倒魔王的勇者一行人之一、身为精灵的魔法使芙莉莲踏上了了解人类的旅程。',
        score: '8.6',
        numericScore: 8.6,
        year: 2023,
        airDateStr: '2023-09-29',
        airDay: 5,
        airTime: '2023-09-29',
        posterUrl: 'https://example.com/p.jpg',
        categories: ['all', 'top'],
      );

      final picked = AppController.selectQualifiedHeroEntries(
        seasonal: [futureAnime],
        top: [englishAnime, validAnime],
        calendar: const [],
      );
      expect(picked.length, 1);
      expect(picked.first.id, 'bgm_400602');
    });

    test('V2.1 TorrServer main-video picker skips txt/small promos and selects main MKV/MP4',
        () {
      final files = [
        {'id': 1, 'path': 'pack/readme.txt', 'length': 1024},
        {'id': 2, 'path': 'pack/NCOP_1080p.mkv', 'length': 12 * 1024 * 1024},
        {'id': 3, 'path': 'pack/[Sub] Frieren [01][1080p].mkv', 'length': 620 * 1024 * 1024},
        {'id': 4, 'path': 'pack/[Sub] Frieren [02][1080p].mkv', 'length': 640 * 1024 * 1024},
      ];
      final pickedEp2 = TorrServerManager.selectBestMainVideoFile(
        files,
        targetEpisode: 2,
      );
      expect(pickedEp2, isNotNull);
      expect(pickedEp2!.id, 4);

      final pickedLargest = TorrServerManager.selectBestMainVideoFile(files);
      expect(pickedLargest!.id, 4);
    });
  });

  group('AppDatabase V2 (No Fake Seeded Anime, Anti-Zero Resume & Backup)', () {
    late Directory tempDir;
    late AppDatabase db;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('anime_db_v2_test_');
      db = await AppDatabase.open(customPath: p.join(tempDir.path, 'test.db'));
    });

    tearDown(() async {
      await db.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('fresh V2 database has zero fake works and seeds configurable RSS slots',
        () async {
      final works = await db.loadShowcaseItems();
      expect(works, isEmpty);
      final slots = await db.loadPluginSlots();
      expect(slots.any((s) => s.slotType == 'rss_magnet'), isTrue);
      expect(slots.any((s) => s.slotType == 'local_directory'), isTrue);
    });

    test('persists watch_progress independently and exports/restores JSON backup',
        () async {
      const work = Work(
        id: 'bgm_400602',
        title: '葬送的芙莉莲',
        originalTitle: '葬送のフリーレン',
        description: '真实番剧测试',
        score: '8.6',
        year: 2023,
        categories: ['all', 'top'],
        airDay: 5,
        airTime: '23:00',
        posterUrl: 'https://example.com/poster.jpg',
        bannerUrl: 'https://example.com/banner.jpg',
        featured: true,
        createdAt: 1000,
      );
      await db.upsertWork(work);
      await db.upsertRelease(
        const Release(
          id: 'rel_bd',
          workId: 'bgm_400602',
          releaseType: 'BD 原画',
          label: 'BD 1080p',
          videoSpec: '1080p · HEVC 10bit',
          subGroup: 'VCB-Studio',
        ),
      );
      await db.upsertEpisode(
        const Episode(
          id: 'bgm_400602_ep_3',
          workId: 'bgm_400602',
          episodeNumber: 3,
          title: '第 03 集',
          durationSeconds: 1440,
        ),
      );
      await db.saveWatchProgress(
        workId: 'bgm_400602',
        episodeNumber: 3,
        positionSeconds: 785,
        durationSeconds: 1440,
        releaseType: 'BD 原画',
      );

      final backupJson = await db.exportBackupJson();
      final db2 = await AppDatabase.open(
        customPath: p.join(tempDir.path, 'restored.db'),
      );
      final count = await db2.importBackupJson(backupJson);
      expect(count, 1);

      final restored = await db2.getWatchProgress('bgm_400602', 3);
      expect(restored, isNotNull);
      expect(restored!.positionSeconds, 785);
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
          Uri.parse('http://127.0.0.1:18090/stream/ep01.mkv?link=abc&index=1&play'),
        ),
        returnsNormally,
      );
      expect(
        () => TempCacheManager.assertSafeLoopbackEndpoint(
          Uri.parse('http://0.0.0.0:18090/stream'),
        ),
        throwsA(isA<SecurityException>()),
      );
      expect(
        () => TempCacheManager.assertSafeLoopbackEndpoint(
          Uri.parse('http://127.0.0.1:18090/shutdown'),
        ),
        throwsA(isA<SecurityException>()),
      );
    });
  });

  group('MediaFilenameParser', () {
    test('parses episode numbers and distinguishes release types', () {
      expect(
        MediaFilenameParser.extractEpisodeNumber(
          '[VCB-Studio] Frieren [04][Ma10p_1080p][BDRip].mkv',
        ),
        4,
      );
      expect(
        MediaFilenameParser.inferReleaseType(
          '[VCB-Studio] Frieren [04][Ma10p_1080p][BDRip].mkv',
        ),
        'BD 原画',
      );
      expect(
        MediaFilenameParser.inferReleaseType('Anime.S01E12.1080p.WEB-DL.AAC.mkv'),
        'WEB-DL',
      );
    });
  });
}
