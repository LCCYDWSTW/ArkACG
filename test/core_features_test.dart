import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:anime_client/app/app_controller.dart';
import 'package:anime_client/app/app_motion.dart';
import 'package:anime_client/app/rhodes_theme.dart';
import 'package:anime_client/core/cache/temp_cache_manager.dart';
import 'package:anime_client/core/database/app_database.dart';
import 'package:anime_client/core/kazumi/kazumi_engine.dart';
import 'package:anime_client/core/kazumi/kazumi_rule.dart';
import 'package:anime_client/core/kazumi/webview_sniffer.dart';
import 'package:anime_client/core/network/cached_image_provider.dart';
import 'package:anime_client/core/network/proxy_http_client.dart';
import 'package:anime_client/core/services/anilist_service.dart';
import 'package:anime_client/core/services/bangumi_service.dart';
import 'package:anime_client/core/services/magnet_source_resolver.dart';
import 'package:anime_client/core/services/player_backdrop_picker.dart';
import 'package:anime_client/core/storage/user_data_store.dart';
import 'package:anime_client/core/streaming/torrserver_manager.dart';
import 'package:anime_client/core/subtitle/opencc_ass_converter.dart';
import 'package:anime_client/domain/models/anime_models.dart';
import 'package:anime_client/domain/slots/provider_slots.dart';
import 'package:anime_client/plugins/builtin_slots.dart';
import 'package:anime_client/presentation/pages/anime_detail_page.dart';
import 'package:anime_client/presentation/pages/ranking_page.dart';
import 'package:anime_client/presentation/pages/search_page.dart';
import 'package:anime_client/presentation/player_modal/player_hud_controller.dart';
import 'package:anime_client/presentation/player_modal/player_modal.dart';
import 'package:anime_client/presentation/player_modal/player_shortcut_guard.dart';
import 'package:anime_client/presentation/shell/main_shell.dart';
import 'package:anime_client/presentation/widgets/theme_palette_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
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
      final recentDate = DateTime.now().subtract(const Duration(days: 45));
      final recentDateStr =
          '${recentDate.year}-${recentDate.month.toString().padLeft(2, '0')}-${recentDate.day.toString().padLeft(2, '0')}';
      final validAnime = RemoteAnimeEntry(
        id: 'bgm_400602',
        titleCn: '葬送的芙莉莲 第二季',
        titleOriginal: '葬送のフリーレン 第2期',
        description: '打倒魔王的勇者一行人之一、身为精灵的魔法使芙莉莲踏上了了解人类的旅程。',
        score: '8.6',
        numericScore: 8.6,
        ratingTotal: 5200,
        year: recentDate.year,
        airDateStr: recentDateStr,
        airDay: 5,
        airTime: recentDateStr,
        posterUrl: 'https://example.com/p.jpg',
        categories: const ['all', 'season'],
        rawMetaTags: const ['日本', 'TV', '奇幻'],
      );

      final picked = AppController.selectQualifiedHeroEntries(
        seasonal: [futureAnime, validAnime],
        top: [englishAnime],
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

  group('V3 Kazumi Rule Engine, XPath Parsing & WebView Sniffer', () {
    test('parses single/array/wrapped Kazumi JSON rules and hot-swaps domains',
        () {
      const payload = '''
{
  "rules": [
    {
      "api": "1",
      "type": "anime",
      "name": "纯净示例站",
      "version": "1.2",
      "useWebview": true,
      "baseURL": "https://old-anime.example.com/",
      "searchURL": "https://old-anime.example.com/search?wd=@keyword",
      "searchList": "//ul[@class='results']/li",
      "searchName": ".//a[@class='title']",
      "searchResult": ".//a[@class='title']/@href",
      "chapterRoads": "//div[@class='road']",
      "chapterResult": ".//a",
      "referer": "https://old-anime.example.com/"
    }
  ]
}
''';
      final rules = KazumiRule.parseRulesPayload(payload);
      expect(rules.length, 1);
      final r = rules.first;
      expect(r.name, '纯净示例站');
      expect(r.useWebview, isTrue);
      expect(r.baseURL, 'https://old-anime.example.com');

      final migrated = r.withReplacedDomain('https://new-mirror.example.org/');
      expect(migrated.baseURL, 'https://new-mirror.example.org');
      expect(
        migrated.searchURL,
        'https://new-mirror.example.org/search?wd=@keyword',
      );
      expect(migrated.referer, 'https://new-mirror.example.org/');
    });

    test('extracts search hits and multi-road chapters using XPath selectors',
        () {
      const rule = KazumiRule(
        id: 'rule_demo',
        name: '示例规则',
        baseURL: 'https://demo.example.com',
        searchURL: 'https://demo.example.com/s?q=@keyword',
        searchList: "//ul[@id='list']/li",
        searchName: ".//h3/a",
        searchResult: ".//h3/a/@href",
        chapterRoads: "//div[@class='playlist']",
        chapterResult: ".//a",
      );

      const searchHtml = '''
<html><body>
  <ul id="list">
    <li><h3><a href="/detail/400602.html">葬送的芙莉莲</a></h3></li>
    <li><h3><a href="https://demo.example.com/detail/999.html">迷宫饭</a></h3></li>
  </ul>
</body></html>
''';
      final hits = KazumiRuleEngine.parseSearchHtml(rule, searchHtml);
      expect(hits.length, 2);
      expect(hits[0].title, '葬送的芙莉莲');
      expect(hits[0].detailUrl, 'https://demo.example.com/detail/400602.html');
      expect(hits[1].title, '迷宫饭');

      const detailHtml = '''
<html><body>
  <div class="playlist">
    <a href="/play/400602-1-1.html">第01集</a>
    <a href="/play/400602-1-2.html">第02集</a>
  </div>
  <div class="playlist">
    <a href="/play/400602-2-1.html">BD 01</a>
  </div>
</body></html>
''';
      final roads = KazumiRuleEngine.parseChapterRoadsHtml(rule, detailHtml);
      expect(roads.length, 2);
      expect(roads[0].chapters.length, 2);
      expect(
        roads[0].chapters[1].playPageUrl,
        'https://demo.example.com/play/400602-1-2.html',
      );
      expect(roads[1].chapters.length, 1);
      expect(roads[1].chapters[0].title, 'BD 01');
    });

    test('filters clean video stream URLs, blocks ads/noise, and extracts headers',
        () {
      expect(
        VideoStreamFilter.isCleanVideoStreamUrl(
          'https://cdn.example.net/hls/ep01/index.m3u8?token=abc',
        ),
        isTrue,
      );
      expect(
        VideoStreamFilter.isCleanVideoStreamUrl(
          'https://cdn.example.net/video/1080p.mp4',
        ),
        isTrue,
      );
      expect(
        VideoStreamFilter.isCleanVideoStreamUrl(
          'https://cdn.example.net/stream?id=123',
          mimeType: 'application/vnd.apple.mpegurl',
        ),
        isTrue,
      );
      // 必须拒绝广告、TS 碎片、图片与 JS
      expect(
        VideoStreamFilter.isCleanVideoStreamUrl(
          'https://doubleclick.net/ads/preroll.mp4',
        ),
        isFalse,
      );
      expect(
        VideoStreamFilter.isCleanVideoStreamUrl(
          'https://cdn.example.net/hls/seg_001.ts',
        ),
        isFalse,
      );
      expect(
        VideoStreamFilter.isCleanVideoStreamUrl(
          'https://cdn.example.net/assets/player.js',
        ),
        isFalse,
      );

      final headers = VideoStreamFilter.buildPlaybackHeaders(
        fallbackReferer: 'https://site.example.com/play/1',
        fallbackUserAgent: 'FallbackUA/1.0',
        sniffedReferer: 'https://iframe.example.com/embed/1',
        sniffedUserAgent: 'Chrome/131',
        sniffedCookie: 'sid=xyz',
      );
      expect(headers['Referer'], 'https://iframe.example.com/embed/1');
      expect(headers['User-Agent'], 'Chrome/131');
      expect(headers['Origin'], 'https://iframe.example.com');
      expect(headers['Cookie'], 'sid=xyz');
    });

    test('SnifferSessionController disposes immediately once on capture',
        () async {
      var disposeCount = 0;
      final session = SnifferSessionController(
        timeout: const Duration(seconds: 5),
        onDisposeBackend: () async {
          disposeCount++;
        },
      );
      session.start();
      expect(session.state, SniffSessionState.running);

      const captured = SniffedStreamResult(
        streamUrl: 'https://cdn.example.net/ep01/index.m3u8',
        headers: {'Referer': 'https://site.example.com/'},
        sourcePageUrl: 'https://site.example.com/play/1',
        elapsedMs: 320,
      );
      await session.completeWithResult(captured);
      await session.completeWithResult(captured); // 重复调用不应二次释放

      final result = await session.future;
      expect(result.streamUrl, captured.streamUrl);
      expect(session.state, SniffSessionState.captured);
      expect(session.isBackendDisposed, isTrue);
      expect(disposeCount, 1);
    });

    test('SnifferSessionController times out cleanly and disposes backend',
        () async {
      var disposeCount = 0;
      final session = SnifferSessionController(
        timeout: const Duration(milliseconds: 60),
        onDisposeBackend: () async {
          disposeCount++;
        },
      );
      session.start();

      await expectLater(session.future, throwsA(isA<TimeoutException>()));
      expect(session.state, SniffSessionState.timedOut);
      expect(session.isBackendDisposed, isTrue);
      expect(disposeCount, 1);
    });

    test('AppDatabase v4 persists Kazumi rules cleanly', () async {
      final dir = await Directory.systemTemp.createTemp('anime_v3_rules_test_');
      final db = await AppDatabase.open(customPath: p.join(dir.path, 'v3.db'));
      try {
        const rule = KazumiRule(
          id: 'kazumi_unit_1',
          name: '单测纯净源',
          baseURL: 'https://unit.example.com',
          searchURL: 'https://unit.example.com/search?k=@keyword',
          searchList: '//li',
          searchName: './/a',
          searchResult: './/a/@href',
          chapterRoads: '//ul',
          chapterResult: './/a',
          sortOrder: 0,
        );
        await db.upsertKazumiRule(rule);
        final loaded = await db.loadKazumiRules();
        expect(loaded.length, 1);
        expect(loaded.first.name, '单测纯净源');
        expect(loaded.first.useWebview, isTrue);

        await db.deleteKazumiRule('kazumi_unit_1');
        expect(await db.loadKazumiRules(), isEmpty);
      } finally {
        await db.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      }
    });

    test('V3.2 parses Kazumi index.json repo format into selectable entries',
        () {
      const indexJson = '''
[
  {"name": "示例纯净站A", "version": "1.5", "useNativePlayer": true, "author": "dev"},
  {"name": "示例纯净站B", "version": "2.0", "useNativePlayer": false, "file": "custom/site_b.json"}
]
''';
      final entries = KazumiRuleEngine.parseRepoIndexPayload(
        indexJson,
        sourceUrl: 'https://repo.example.com/rules/index.json',
      );
      expect(entries.length, 2);
      expect(entries[0].name, '示例纯净站A');
      expect(entries[0].useNativePlayer, isTrue);
      expect(
        entries[0].ruleUrl,
        'https://repo.example.com/rules/${Uri.encodeComponent("示例纯净站A")}.json',
      );
      expect(entries[1].ruleUrl, 'https://repo.example.com/rules/custom/site_b.json');
      expect(
        VideoStreamFilter.detectStreamType('https://cdn.example.net/live/index.m3u8?k=1'),
        'm3u8',
      );
      expect(
        VideoStreamFilter.detectStreamType('https://cdn.example.net/v/1080p.mp4'),
        'mp4',
      );
    });

    test(
        'V3.2 parses Nyaa RSS seeders/size/infoHash & pins priority fansubs on top',
        () {
      const nyaaXml = '''
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:nyaa="https://nyaa.si/xmlns/nyaa">
  <channel>
    <item>
      <title>[GenericSub] 葬送的芙莉莲 - 01 [1080p][MP4][简中]</title>
      <nyaa:seeders>85</nyaa:seeders>
      <nyaa:leechers>12</nyaa:leechers>
      <nyaa:infoHash>1111111111111111111111111111111111111111</nyaa:infoHash>
      <nyaa:size>420.5 MiB</nyaa:size>
    </item>
    <item>
      <title>[喵萌奶茶屋] 葬送的芙莉莲 - 01 [1080p][简日双语][招募翻译].mkv</title>
      <nyaa:seeders>64</nyaa:seeders>
      <nyaa:leechers>8</nyaa:leechers>
      <nyaa:infoHash>2222222222222222222222222222222222222222</nyaa:infoHash>
      <nyaa:size>680.0 MiB</nyaa:size>
    </item>
    <item>
      <title>[樱都字幕组] 葬送的芙莉莲 - 01 [1080p][繁中内封].mkv</title>
      <nyaa:seeders>50</nyaa:seeders>
      <nyaa:leechers>5</nyaa:leechers>
      <nyaa:infoHash>3333333333333333333333333333333333333333</nyaa:infoHash>
      <nyaa:size>690.0 MiB</nyaa:size>
    </item>
  </channel>
</rss>
''';
      final parsed = MagnetSourceResolver.parseRssXml(
        nyaaXml,
        sourceSlotName: 'Nyaa RSS',
        targetEpisode: 1,
      );
      expect(parsed.length, 3);
      // 喵萌奶茶屋 简中软字幕 MKV 必须排第一
      expect(parsed.first.subGroup, '喵萌奶茶屋');
      expect(parsed.first.isPriorityFansub, isTrue);
      expect(parsed.first.isSoftSubMkv, isTrue);
      expect(parsed.first.seeders, 64);
      expect(parsed.first.sizeBytes, greaterThan(600 * 1024 * 1024));
      expect(parsed.first.link, startsWith('magnet:?xt=urn:btih:222222222222'));
      // 樱都字幕组 繁中软字幕 MKV 排第二，高于普通组 MP4
      expect(parsed[1].subGroup, '樱都字幕组');
      expect(parsed[1].isPriorityFansub, isTrue);
      expect(parsed.last.subGroup, 'GenericSub');
    });

    test('V3.2 enriches magnet links with public trackers without duplicates',
        () {
      const baseMagnet =
          'magnet:?xt=urn:btih:abcdef1234567890abcdef1234567890abcdef12&dn=Test&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce';
      final enriched = TorrServerManager.enrichMagnetWithTrackers(baseMagnet);
      expect(enriched, contains('open.stealth.si'));
      // 已存在的 opentrackr 不应重复追加
      final occurrences =
          RegExp(r'tracker\.opentrackr\.org', caseSensitive: false)
              .allMatches(enriched)
              .length;
      expect(occurrences, 1);
    });
  });

  group('RhodesImageLoader (Cover URL Normalization, Magic Bytes & Self-Healing Cache)', () {
    test('normalizes http Bangumi/AniList cover URLs to HTTPS', () {
      expect(
        RhodesImageLoader.normalizeImageUrl(
          'http://lain.bgm.tv/pic/cover/l/6a/b3/622206_dpWcC.jpg',
        ),
        'https://lain.bgm.tv/pic/cover/l/6a/b3/622206_dpWcC.jpg',
      );
      expect(
        RhodesImageLoader.normalizeImageUrl(
          'http://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx1.jpg',
        ),
        'https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx1.jpg',
      );
      expect(
        RhodesImageLoader.normalizeImageUrl('//lain.bgm.tv/pic/cover/l/a.jpg'),
        'https://lain.bgm.tv/pic/cover/l/a.jpg',
      );
    });

    test('validates JPEG/PNG/WebP magic bytes and rejects HTML/corrupt data', () {
      final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(20, 0)]);
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, ...List.filled(16, 0)]);
      final webp = Uint8List.fromList([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50, 0, 0]);
      final html = Uint8List.fromList(utf8.encode('<html><body>404 Not Found</body></html>'));

      expect(RhodesImageLoader.hasValidImageMagicBytes(jpeg), isTrue);
      expect(RhodesImageLoader.hasValidImageMagicBytes(png), isTrue);
      expect(RhodesImageLoader.hasValidImageMagicBytes(webp), isTrue);
      expect(RhodesImageLoader.hasValidImageMagicBytes(html), isFalse);
      expect(RhodesImageLoader.hasValidImageMagicBytes(Uint8List(4)), isFalse);
    });

    test('downloads atomically, hits cache, self-heals corrupt files, and bumps cacheRevision', () async {
      final dir = await Directory.systemTemp.createTemp('rhodes_img_loader_test_');
      final cache = await TempCacheManager.init(customRootPath: dir.path);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      int requestCount = 0;
      final fakeJpeg = Uint8List.fromList([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
        ...List.filled(240, 0xAB),
      ]);

      server.listen((req) async {
        requestCount++;
        req.response.headers.set('Content-Type', 'image/jpeg');
        req.response.add(fakeJpeg);
        await req.response.close();
      });

      try {
        final url = 'http://127.0.0.1:${server.port}/cover.jpg';
        final revBefore = RhodesImageLoader.cacheRevision.value;

        // 1. 首次下载并原子落盘
        final file1 = await RhodesImageLoader.resolveImageFile(url, cache);
        expect(file1, isNotNull);
        expect(file1!.existsSync(), isTrue);
        expect(file1.lengthSync(), fakeJpeg.length);
        expect(requestCount, 1);

        // 2. 二次读取直接命中缓存，不重复请求
        final file2 = await RhodesImageLoader.resolveImageFile(url, cache);
        expect(file2?.path, file1.path);
        expect(requestCount, 1);

        // 3. 模拟缓存文件损坏（写入 HTML 垃圾），清理内存索引后应自动删除并重新下载自愈
        await file1.writeAsString('<html>corrupt</html>');
        RhodesImageLoader.invalidateMemoryCache();
        expect(RhodesImageLoader.cacheRevision.value, greaterThan(revBefore));

        final file3 = await RhodesImageLoader.resolveImageFile(url, cache);
        expect(file3, isNotNull);
        expect(file3!.lengthSync(), fakeJpeg.length);
        expect(requestCount, 2);
      } finally {
        await server.close(force: true);
        if (dir.existsSync()) await dir.delete(recursive: true);
      }
    });
  });

  group('BT Episode Switching & Batch Pack Resolution', () {
    test('detects batch packs like [01-28] instead of mislabeling as EP.01', () {
      final batch = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋&LoliHouse] 葬送的芙莉莲 [01-28 修正合集][WebRip 1080p HEVC-10bit][简繁日内封]',
        link: 'magnet:?xt=urn:btih:batch0128',
        sizeBytes: 18 * 1024 * 1024 * 1024,
        sourceSlotName: 'DMHY RSS',
      );
      expect(batch.isBatchPack, isTrue);
      expect(batch.episodeNumber, isNull);
      expect(batch.episodeRangeStart, 1);
      expect(batch.episodeRangeEnd, 28);
      expect(batch.matchesEpisode(1), isTrue);
      expect(batch.matchesEpisode(12), isTrue);
      expect(batch.matchesEpisode(28), isTrue);
      expect(batch.matchesEpisode(29), isFalse);
      expect(batch.episodeBadgeLabel, '01–28 合集');
    });

    test('rankAndFilterForEpisode ranks exact EP & covering batch above unrelated priority group releases', () {
      final ep1Priority = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 测试番 - 01 [1080p][简日双语].mkv',
        link: 'magnet:?xt=urn:btih:ep1',
        sizeBytes: 600 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 100,
      );
      final ep2Normal = MagnetSourceResolver.analyzeCandidate(
        title: '[NormalSub] 测试番 - 02 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:ep2',
        sizeBytes: 580 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 20,
      );
      final batch = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 测试番 [01-12][BDRip 1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:batch',
        sizeBytes: 8 * 1024 * 1024 * 1024,
        sourceSlotName: 'DMHY',
        seeders: 40,
      );
      final ep2PreferredGroup = MagnetSourceResolver.analyzeCandidate(
        title: '[桜都字幕组] 测试番 - 02 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:ep2_sakura',
        sizeBytes: 610 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 15,
      );

      final ranked = MagnetSourceResolver.rankAndFilterForEpisode(
        [ep1Priority, ep2Normal, batch, ep2PreferredGroup],
        episode: 2,
        preferredSubGroup: '桜都字幕组',
        onlyMatching: true,
      );
      expect(ranked.length, 3);
      expect(ranked.first.link, ep2PreferredGroup.link);
      expect(ranked.any((c) => c.link == ep1Priority.link), isFalse);
      expect(ranked.any((c) => c.link == batch.link), isTrue);
    });

    test('TorrServer switches episode index inside active batch torrent & matches unpadded filenames', () {
      final rawFiles = [
        {'id': 1, 'path': 'pack/readme.txt', 'length': 512},
        {'id': 2, 'path': 'pack/[Sub] Show 第1集 [1080p].mkv', 'length': 620 * 1024 * 1024},
        {'id': 3, 'path': 'pack/[Sub] Show 第2集 [1080p].mkv', 'length': 640 * 1024 * 1024},
        {'id': 4, 'path': 'pack/[Sub] Show - 12 END [1080p].mkv', 'length': 650 * 1024 * 1024},
      ];

      final ep2Picked = TorrServerManager.selectBestMainVideoFile(
        rawFiles,
        targetEpisode: 2,
        strictMatch: true,
      );
      expect(ep2Picked, isNotNull);
      expect(ep2Picked!.id, 3);

      expect(
        TorrServerManager.selectBestMainVideoFile(
          rawFiles,
          targetEpisode: 9,
          strictMatch: true,
        ),
        isNull,
      );

      final videoFiles = TorrServerManager.extractVideoFiles(rawFiles);
      expect(videoFiles.length, 3);

      final activeInfo = TorrServerStreamInfo(
        hash: 'abc123def456',
        streamUrl: 'http://127.0.0.1:18090/stream/ep1.mkv?link=abc123def456&index=2&play',
        fileName: videoFiles[0].fileName,
        fileIndex: 2,
        fileSizeBytes: videoFiles[0].length,
        boundPort: 18090,
        videoFiles: videoFiles,
      );

      final switched = TorrServerManager.buildStreamForEpisodeInActiveTorrent(
        activeInfo,
        12,
      );
      expect(switched, isNotNull);
      expect(switched!.hash, 'abc123def456');
      expect(switched.boundPort, 18090);
      expect(switched.fileIndex, 4);
      expect(switched.streamUrl, contains('index=4&play'));
      expect(switched.videoFiles.length, 3);
    });

    test('summarizes fixed fansub source groups and stays strictly locked across episode switches', () {
      final neko1 = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 测试番 - 01 [1080p][简日双语].mkv',
        link: 'magnet:?xt=urn:btih:neko1',
        sizeBytes: 600 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 50,
      );
      final neko2Chs = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 测试番 - 02 [WEB-DL 1080p][简日双语].mkv',
        link: 'magnet:?xt=urn:btih:neko2chs',
        sizeBytes: 610 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 30,
      );
      final neko2Cht = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 测试番 - 02 [WEB-DL 1080p][繁日双语].mkv',
        link: 'magnet:?xt=urn:btih:neko2cht',
        sizeBytes: 610 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 80,
      );
      final other3 = MagnetSourceResolver.analyzeCandidate(
        title: '[OtherSub] 测试番 - 03 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:other3',
        sizeBytes: 550 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 120,
      );
      final list = [other3, neko2Cht, neko1, neko2Chs];

      final groups = MagnetSourceResolver.summarizeSourceGroups(list);
      expect(groups.length, 2);
      expect(groups.first.subGroup, '喵萌奶茶屋');
      expect(groups.first.isPriorityFansub, isTrue);
      expect(groups.first.coveredEpisodes, {1, 2});
      expect(groups.first.coversEpisode(2), isTrue);
      expect(groups.first.coversEpisode(3), isFalse);

      // 在已锁定「喵萌奶茶屋」且偏好「简日双语 + WEB-DL」时切到 EP.02，必须命中 neko2Chs（即使 neko2Cht 做种更高）
      final pickedEp2 = MagnetSourceResolver.pickBestFromLockedGroup(
        list,
        lockedSubGroup: '喵萌奶茶屋',
        episode: 2,
        preferredSubtitleTag: '简日双语',
        preferredReleaseType: 'WEB-DL',
        preferredResolution: '1080p',
      );
      expect(pickedEp2, isNotNull);
      expect(pickedEp2!.link, neko2Chs.link);

      // 切到该固定字幕组未收录的 EP.03 时必须返回 null，绝不静默跳到 OtherSub
      final pickedEp3 = MagnetSourceResolver.pickBestFromLockedGroup(
        list,
        lockedSubGroup: '喵萌奶茶屋',
        episode: 3,
      );
      expect(pickedEp3, isNull);
    });
  });

  group('V3.3 InfoHash Merge Deduplication, Quality Metrics & 3-Tier Funnel', () {
    test('extractCanonicalInfoHash normalizes Hex, DMHY Base32, and Mikan .torrent URLs to same hash', () {
      const hexHash = '6a3777513ba3da947b81b4656936e3a9b224e57a';
      // RFC 4648 Base32 encoding of 6a3777513ba3da947b81b4656936e3a9b224e57a
      const b32Hash = 'NI3XOUJ3UPNJI64BWRSWSNXDVGZCJZL2';

      expect(
        MagnetSourceResolver.extractCanonicalInfoHash(
          'magnet:?xt=urn:btih:${hexHash.toUpperCase()}&dn=Test',
        ),
        hexHash,
      );
      expect(
        MagnetSourceResolver.extractCanonicalInfoHash(
          'magnet:?xt=urn:btih:$b32Hash&dn=Test',
        ),
        hexHash,
      );
      expect(
        MagnetSourceResolver.extractCanonicalInfoHash(
          'https://mikanani.me/Download/20261201/$hexHash.torrent',
        ),
        hexHash,
      );
    });

    test('mergeDuplicateCandidates merges Nyaa/Mikan/DMHY duplicates into one item keeping max seeders', () {
      const hexHash = '6a3777513ba3da947b81b4656936e3a9b224e57a';
      const b32Hash = 'NI3XOUJ3UPNJI64BWRSWSNXDVGZCJZL2';

      final fromDmhy = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 葬送的芙莉莲 - 01 [WEB-DL 1080p HEVC-10bit][简中].mkv',
        link: 'magnet:?xt=urn:btih:$b32Hash&dn=Frieren',
        sizeBytes: 0,
        sourceSlotName: '动漫花园 DMHY RSS（可改域名）',
      );
      final fromMikan = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 葬送的芙莉莲 - 01 [WEB-DL 1080p HEVC-10bit][简中].mkv',
        link: 'https://mikanani.me/Download/20261201/$hexHash.torrent',
        sizeBytes: 661 * 1024 * 1024,
        sourceSlotName: '蜜柑计划 Mikan RSS',
        seeders: 32,
      );
      final fromNyaa = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 葬送的芙莉莲 - 01 [WEB-DL 1080p HEVC-10bit][简中].mkv',
        link: 'magnet:?xt=urn:btih:$hexHash&dn=Frieren',
        sizeBytes: 661 * 1024 * 1024,
        sourceSlotName: 'Nyaa 动漫 RSS',
        seeders: 96,
      );

      final merged = MagnetSourceResolver.mergeDuplicateCandidates([
        fromNyaa,
        fromMikan,
        fromDmhy,
      ]);
      expect(merged.length, 1);
      final item = merged.first;
      expect(item.infoHash, hexHash);
      expect(item.seeders, 96);
      expect(item.sizeBytes, 661 * 1024 * 1024);
      expect(item.mergedSourcesLabel, 'Nyaa · Mikan · DMHY');
      expect(item.link.startsWith('magnet:?'), isTrue);
    });

    test('computes human-readable quality grades, bitrate/per-ep size, and seeder status', () {
      final bdItem = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 示例番 [01-12][Ma10p_1080p][BDRip][简中].mkv',
        link: 'magnet:?xt=urn:btih:1111111111111111111111111111111111111111',
        sizeBytes: (7.38 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Nyaa RSS',
        seeders: 96,
      );
      expect(bdItem.qualityGrade.tier, 'S');
      expect(bdItem.qualityGrade.label, 'S级 · BD 10bit 高码率');
      expect(bdItem.formatSizeAndBitrate(), contains('12集'));
      expect(bdItem.formatSizeAndBitrate(), contains('MB/集'));
      expect(bdItem.seederStatus.label, '96 做种 · 极速');

      final webItem = MagnetSourceResolver.analyzeCandidate(
        title: '[ANi] 示例番 - 01 [WEB-DL 1080p][简中].mp4',
        link: 'magnet:?xt=urn:btih:2222222222222222222222222222222222222222',
        sizeBytes: 661 * 1024 * 1024,
        sourceSlotName: 'Mikan RSS',
        seeders: 0,
      );
      expect(webItem.isPriorityFansub, isTrue);
      expect(webItem.qualityGrade.tier, 'A');
      expect(webItem.qualityGrade.label, 'A级 · WEB 1080p');
      expect(webItem.formatSizeAndBitrate(), contains('Mbps'));
      expect(webItem.seederStatus.label, '0 做种 · 可能较慢');
    });

    test('filterByCategory + locked route automatically matches next episode', () {
      final ani1 = MagnetSourceResolver.analyzeCandidate(
        title: '[ANi] 示例番 - 01 [WEB-DL 1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:3333333333333333333333333333333333333333',
        sizeBytes: 500 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 80,
      );
      final ani2 = MagnetSourceResolver.analyzeCandidate(
        title: '[ANi] 示例番 - 02 [WEB-DL 1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:4444444444444444444444444444444444444444',
        sizeBytes: 510 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 70,
      );
      final vcbBatch = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 示例番 [01-12][BDRip 1080p HEVC-10bit][简中].mkv',
        link: 'magnet:?xt=urn:btih:5555555555555555555555555555555555555555',
        sizeBytes: 8 * 1024 * 1024 * 1024,
        sourceSlotName: 'DMHY',
        seeders: 40,
      );
      final all = [ani1, ani2, vcbBatch];

      final webOnly = MagnetSourceResolver.filterByCategory(all, 'webdl');
      expect(webOnly.length, 2);
      final nextEp = MagnetSourceResolver.pickBestFromLockedGroup(
        webOnly,
        lockedSubGroup: 'ANi',
        episode: 2,
      );
      expect(nextEp, isNotNull);
      expect(nextEp!.link, ani2.link);

      final batchOnly = MagnetSourceResolver.filterByCategory(all, 'batch');
      expect(batchOnly.length, 1);
      expect(batchOnly.first.subGroup, 'VCB-Studio');
    });
  });

  group('V3.4 Kazumi TLS, API v9/v10, Enhanced XPath & 25s Sniffer Diagnostics', () {
    test('ProxyHttpClient supports allowBadCertificates while keeping loopback DIRECT', () {
      final client = ProxyHttpClient.createDartHttpClient(
        allowBadCertificates: true,
      );
      expect(client, isA<HttpClient>());
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('http://127.0.0.1:18090/stream/test.mkv'),
        ),
        'DIRECT',
      );
      client.close(force: true);

      final strictClient = ProxyHttpClient.createDartHttpClient();
      expect(strictClient, isA<HttpClient>());
      strictClient.close(force: true);

      final ioClient = ProxyHttpClient.createClient(allowBadCertificates: true);
      ioClient.close();
    });

    test('KazumiRule preserves API v9/v10 search/chapter configs & detects truncated legacy rules', () {
      final legacyTruncated = KazumiRule.fromKazumiJson({
        'api': '10',
        'name': 'OldImportedV10',
        'baseURL': 'https://example.org',
        'searchURL': '',
      });
      expect(legacyTruncated.isTruncatedLegacyApiRule, isTrue);
      expect(legacyTruncated.isApiSearchMode, isFalse);

      final fullApiRule = KazumiRule.fromKazumiJson({
        'api': '10',
        'name': 'DemoApiV10',
        'baseURL': 'https://old.example.org',
        'searchMode': 'api',
        'chapterMode': 'api',
        'searchApiConfig': {
          'request': {
            'method': 'GET',
            'url': 'https://old.example.org/api/search',
            'query': {'wd': '@keyword'},
          },
          'listPath': r'$.info.rows[*]',
          'namePath': r'$.vod_name',
          'sourcePath': r'$.vod_id',
        },
        'chapterApiConfig': {
          'request': {
            'method': 'GET',
            'url': 'https://old.example.org/api/detail',
            'query': {'id': '@source'},
          },
          'format': 'delimited',
          'roadNamesPath': r'$.info.vod_play_from',
          'roadEpisodesPath': r'$.info.vod_play_url',
          'roadSeparator': r'$$$',
          'episodeSeparator': '#',
          'fieldSeparator': r'$',
          'episodePage': {
            'url': 'https://old.example.org/play/@source/@roadNumber/@episodeNumber.html',
            'query': {'src': '@episodeUrl'},
          },
        },
      });
      expect(fullApiRule.isApiSearchMode, isTrue);
      expect(fullApiRule.isApiChapterMode, isTrue);
      expect(fullApiRule.isTruncatedLegacyApiRule, isFalse);

      final replaced = fullApiRule.withReplacedDomain('https://new.example.org');
      expect(replaced.baseURL, 'https://new.example.org');
      expect(
        (replaced.searchApiConfig!['request'] as Map)['url'],
        'https://new.example.org/api/search',
      );
      expect(
        (replaced.chapterApiConfig!['episodePage'] as Map)['url'],
        contains('https://new.example.org/play/'),
      );

      final roundTrip = KazumiRule.fromKazumiJson(replaced.toKazumiJson());
      expect(roundTrip.searchMode, 'api');
      expect(roundTrip.chapterMode, 'api');
      expect(roundTrip.isApiSearchMode, isTrue);
      expect(roundTrip.isApiChapterMode, isTrue);
    });

    test('KazumiRuleEngine parses API delimited and nested chapter payloads via JSONPath', () {
      final delimitedRule = KazumiRule.fromKazumiJson({
        'api': '9',
        'name': 'DelimitedSite',
        'baseURL': 'https://example.org',
        'searchMode': 'api',
        'chapterMode': 'api',
        'searchApiConfig': {
          'request': {'method': 'GET', 'url': 'https://example.org/search'},
          'listPath': r'$.info.rows[*]',
          'namePath': r'$.vod_name',
          'sourcePath': r'$.vod_id',
        },
        'chapterApiConfig': {
          'request': {'method': 'GET', 'url': 'https://example.org/detail'},
          'format': 'delimited',
          'roadNamesPath': r'$.info.vod_play_from',
          'roadEpisodesPath': r'$.info.vod_play_url',
          'roadSeparator': r'$$$',
          'episodeSeparator': '#',
          'fieldSeparator': r'$',
          'episodePage': {
            'url': 'https://example.org/vodplay/@source-@episodeNumber-@roadNumber.html',
            'query': {'u': '@episodeUrl'},
          },
        },
      });

      final searchHits = KazumiRuleEngine.parseApiSearchJson(
        delimitedRule,
        r'{"info":{"rows":[{"vod_id":42,"vod_name":"测试番剧A"}]}}',
      );
      expect(searchHits.length, 1);
      expect(searchHits.first.title, '测试番剧A');
      expect(searchHits.first.detailUrl, '42');

      final roads = KazumiRuleEngine.parseApiChapterRoadsJson(
        delimitedRule,
        r'{"info":{"vod_play_from":"主线$$$备线","vod_play_url":"第01集$ep1_tok#第02集$ep2_tok$$$第01集$alt1"}}',
        source: '42',
      );
      expect(roads.length, 2);
      expect(roads[0].roadName, '主线 (2集)');
      expect(
        roads[0].chapters[1].playPageUrl,
        'https://example.org/vodplay/42-2-1.html?u=ep2_tok',
      );

      final nestedRule = KazumiRule.fromKazumiJson({
        'api': '10',
        'name': 'NestedSite',
        'baseURL': 'https://nested.example.org',
        'chapterMode': 'api',
        'chapterApiConfig': {
          'request': {'method': 'GET', 'url': 'https://nested.example.org/ep'},
          'format': 'nested',
          'roadsPath': '',
          'episodesPath': r'$.data[*]',
          'episodeNamePath': r'$.sort',
          'episodeUrlPath': r'$.sort',
          'episodePage': {
            'url': 'https://nested.example.org/subject/@source',
            'query': {'ep': '@episodeUrl'},
          },
        },
      });
      final nestedRoads = KazumiRuleEngine.parseApiChapterRoadsJson(
        nestedRule,
        r'{"data":[{"sort":1},{"sort":2}]}',
        source: '999',
      );
      expect(nestedRoads.length, 1);
      expect(nestedRoads.first.chapters.length, 2);
      expect(
        nestedRoads.first.chapters[1].playPageUrl,
        'https://nested.example.org/subject/999?ep=2',
      );
    });

    test('KazumiRuleEngine handles self-node dot, union pipe, axes fallback, and text()', () {
      final dotRule = KazumiRule.fromKazumiJson({
        'name': 'DotSite',
        'baseURL': 'https://dot.example.org',
        'searchURL': 'https://dot.example.org/s?wd=@keyword',
        'searchList': "//section[contains(@class,'results')]//a[contains(@class,'card')]",
        'searchName': '//div[2]/text()',
        'searchResult': '.',
      });
      const searchHtml = '''
<html><body>
  <section class="results">
    <a class="card" href="/anime/101.html"><div>badge</div><div>测试标题 Alpha</div></a>
  </section>
</body></html>
''';
      final hits = KazumiRuleEngine.parseSearchHtml(dotRule, searchHtml);
      expect(hits.length, 1);
      expect(hits.first.title, '测试标题 Alpha');
      expect(hits.first.detailUrl, 'https://dot.example.org/anime/101.html');

      final unionRule = KazumiRule.fromKazumiJson({
        'name': 'UnionSite',
        'baseURL': 'https://union.example.org',
        'searchURL': 'https://union.example.org/s?wd=@keyword',
        'chapterRoads': "//div[starts-with(@id,'playlist')]",
        'chapterResult':
            "//a[text()='1']/parent::li/a | //a[text()='1']/parent::li/following-sibling::li/a | //li/a",
      });
      const detailHtml = '''
<html><body>
  <div id="playlist1">
    <ul>
      <li><a href="/play/1-1.html">1</a></li>
      <li><a href="/play/1-2.html">2</a></li>
    </ul>
  </div>
</body></html>
''';
      final roads = KazumiRuleEngine.parseChapterRoadsHtml(unionRule, detailHtml);
      expect(roads.length, 1);
      expect(roads.first.chapters.length, 2);
      expect(
        roads.first.chapters.last.playPageUrl,
        'https://union.example.org/play/1-2.html',
      );
    });

    test('VideoStreamFilter unwraps iframe query streams and SnifferSessionController defaults to 25s with diagnostics', () async {
      expect(
        VideoStreamFilter.tryExtractEmbeddedStreamUrl(
          'https://player.example.org/embed?url=https%3A%2F%2Fcdn.example.org%2Fvideo%2Findex.m3u8',
        ),
        'https://cdn.example.org/video/index.m3u8',
      );
      expect(KazumiRuleEngine.looksLikeJsChallenge('<html><title>Just a moment...</title></html>'), isTrue);

      int disposeCalls = 0;
      final defaultSession = SnifferSessionController(
        onDisposeBackend: () async => disposeCalls++,
      );
      expect(defaultSession.timeout, const Duration(seconds: 25));

      final fastTimeoutSession = SnifferSessionController(
        timeout: const Duration(milliseconds: 80),
        diagnosticsProvider: () => '停留: https://test.example/play | iframe: 2个',
        onDisposeBackend: () async => disposeCalls++,
      );
      fastTimeoutSession.start();
      Object? caught;
      try {
        await fastTimeoutSession.future;
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<TimeoutException>());
      expect(caught.toString(), contains('iframe: 2个'));
      expect(caught.toString(), contains('https://test.example/play'));
      expect(fastTimeoutSession.isBackendDisposed, isTrue);
      expect(disposeCalls, 1);
    });
  });

  group('V3.5 Top Fansub Whitelist Priority Ordering', () {
    test('ranks all 10 top whitelist fansubs ahead of generic groups in order', () {
      final misc = MagnetSourceResolver.analyzeCandidate(
        title: '[RandomRaw] 番剧 - 01 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:aaaa000000000000000000000000000000000001',
        sizeBytes: 700 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 200,
      );
      final kitauji = MagnetSourceResolver.analyzeCandidate(
        title: '[北宇治字幕组] 番剧 - 01 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:aaaa000000000000000000000000000000000002',
        sizeBytes: 600 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 30,
      );
      final sweet = MagnetSourceResolver.analyzeCandidate(
        title: '[SweetSub] 番剧 - 01 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:aaaa000000000000000000000000000000000003',
        sizeBytes: 600 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 25,
      );
      final kamigami = MagnetSourceResolver.analyzeCandidate(
        title: '[诸神字幕组] 番剧 - 01 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:aaaa000000000000000000000000000000000004',
        sizeBytes: 600 * 1024 * 1024,
        sourceSlotName: 'DMHY',
        seeders: 20,
      );
      final airota = MagnetSourceResolver.analyzeCandidate(
        title: '[千夏字幕组] 番剧 - 01 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:aaaa000000000000000000000000000000000005',
        sizeBytes: 600 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 20,
      );
      final vcb = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 番剧 [01-12][BDRip 1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:aaaa000000000000000000000000000000000006',
        sizeBytes: 7 * 1024 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 15,
      );

      final groups = MagnetSourceResolver.summarizeSourceGroups([
        misc,
        kitauji,
        sweet,
        kamigami,
        airota,
        vcb,
      ]);
      expect(
        groups.map((g) => g.subGroup).toList(),
        ['VCB-Studio', '千夏字幕组', '诸神字幕组', 'SweetSub', '北宇治字幕组', 'RandomRaw'],
      );
      expect(groups.last.isPriorityFansub, isFalse);
      for (final g in groups.take(5)) {
        expect(g.isPriorityFansub, isTrue);
      }
    });
  });

  group('V3.6 Experimental Hero Ambient Blur Settings Persistence', () {
    test('AppSettings serializes, clamps, and restores ambient blur & favorite works', () async {
      const defaults = AppSettings();
      expect(defaults.heroAmbientBlurEnabled, isTrue);
      expect(defaults.heroAmbientBlurSigma, 30.0);
      expect(defaults.heroAmbientOpacity, closeTo(0.62, 0.001));
      expect(defaults.favoriteWorkIds, isEmpty);

      final custom = defaults.copyWith(
        heroAmbientBlurEnabled: false,
        heroAmbientBlurSigma: 85.0, // clamped to 60
        heroAmbientOpacity: -0.4, // clamped to 0
        favoriteWorkIds: const ['bgm_1001', 'bgm_2002'],
      );
      expect(custom.heroAmbientBlurEnabled, isFalse);
      expect(custom.heroAmbientBlurSigma, 60.0);
      expect(custom.heroAmbientOpacity, 0.0);

      final restored = AppSettings.fromJson(custom.toJson());
      expect(restored.heroAmbientBlurEnabled, isFalse);
      expect(restored.heroAmbientBlurSigma, 60.0);
      expect(restored.heroAmbientOpacity, 0.0);
      expect(restored.favoriteWorkIds, ['bgm_1001', 'bgm_2002']);

      final dir = await Directory.systemTemp.createTemp('rhodes_v36_settings_');
      final db = await AppDatabase.open(customPath: p.join(dir.path, 's.db'));
      try {
        final tuned = defaults.copyWith(
          heroAmbientBlurEnabled: true,
          heroAmbientBlurSigma: 18.5,
          heroAmbientOpacity: 0.75,
          favoriteWorkIds: const ['bgm_42'],
        );
        await db.saveSettings(tuned);
        final loaded = await db.loadSettings();
        expect(loaded.heroAmbientBlurEnabled, isTrue);
        expect(loaded.heroAmbientBlurSigma, 18.5);
        expect(loaded.heroAmbientOpacity, 0.75);
        expect(loaded.favoriteWorkIds, ['bgm_42']);

        // V3.6.2 更新表列数与实验性羽化融合卡片持久化及边界保护
        final v362 = loaded.copyWith(
          scheduleColumns: 9, // clamped to 8
          seamlessFadeCardEnabled: true,
          seamlessFadeHeightRatio: 0.50, // clamped to 0.35
        );
        expect(v362.scheduleColumns, 8);
        expect(v362.seamlessFadeCardEnabled, isTrue);
        expect(v362.seamlessFadeHeightRatio, closeTo(0.35, 0.001));

        await db.saveSettings(v362);
        final loadedV362 = await db.loadSettings();
        expect(loadedV362.scheduleColumns, 8);
        expect(loadedV362.seamlessFadeCardEnabled, isTrue);
        expect(loadedV362.seamlessFadeHeightRatio, closeTo(0.35, 0.001));
      } finally {
        await db.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      }
    });
  });

  group('V3.7.1 Stacked Infinite Ranking Carousel Math', () {
    test('wraps virtual indices circularly and computes shortest arc across seam', () {
      expect(wrapCarouselIndex(0, 5), 0);
      expect(wrapCarouselIndex(-1, 5), 4); // 01 左侧紧邻 05
      expect(wrapCarouselIndex(5, 5), 0); // 05 右侧紧邻 01
      expect(wrapCarouselIndex(-6, 5), 4);

      // 停留在 05 (index=4) 点 01 (index=0) -> 向右滑 +1 至虚拟位 5.0
      expect(shortestCarouselTarget(4.0, 0, 5), 5.0);
      // 停留在 01 (index=0) 点 05 (index=4) -> 向左滑 -1 至虚拟位 -1.0
      expect(shortestCarouselTarget(0.0, 4, 5), -1.0);
      // 停留在 05 (index=4) 点 02 (index=1) -> 向右滑 +2 至虚拟位 6.0
      expect(shortestCarouselTarget(4.0, 1, 5), 6.0);
      // 停留在 01 (index=0) 点 03 (index=2) -> 向右滑 +2 至虚拟位 2.0
      expect(shortestCarouselTarget(0.0, 2, 5), 2.0);
    });

    test('sorts stacked slots farthest-to-nearest so center card always paints on top', () {
      final atFirst = sortedStackedVirtualSlots(0.0, 5);
      expect(atFirst.last, 0); // 01 居中压在最顶层
      expect(atFirst.sublist(atFirst.length - 3, atFirst.length - 1), containsAll([-1, 1]));
      expect(wrapCarouselIndex(-1, 5), 4); // 左侧是 05
      expect(wrapCarouselIndex(1, 5), 1); // 右侧是 02

      final atLast = sortedStackedVirtualSlots(4.0, 5);
      expect(atLast.last, 4); // 05 居中压在最顶层
      expect(wrapCarouselIndex(3, 5), 3); // 左侧是 04
      expect(wrapCarouselIndex(5, 5), 0); // 右侧是 01

      // 滑动过半 (0.65) 时，目标卡片 1 已经跃升到最顶层
      final midSlide = sortedStackedVirtualSlots(0.65, 5);
      expect(midSlide.last, 1);
    });

    testWidgets('V3.7.2 renders left/center/right stacked cards simultaneously with exact Positioned geometry', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('rhodes_v372_test_'),
      );
      addTearDown(() async {
        if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
      });
      final cache = (await tester.runAsync(
        () => TempCacheManager.init(customRootPath: dir!.path, limitGb: 2.0),
      ))!;
      final items = List.generate(
        5,
        (i) => AnimeShowcaseItem(
          work: Work(
            id: 'w_${i + 1}',
            title: '测试排行番剧0${i + 1}',
            description: '这是第 ${i + 1} 名测试简介。',
            score: '9.${5 - i}',
            year: 2026,
            categories: const ['season', '奇幻'],
            airDay: 1,
            airTime: '23:00',
            totalEpisodes: 12,
            featured: i == 0,
            createdAt: 0,
          ),
          releases: const [],
          episodes: const [],
        ),
      );

      AnimeShowcaseItem? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: RankingSection(
                seasonItems: items,
                pastItems: items,
                allItems: items,
                movieItems: items,
                cacheManager: cache,
                onOpenPlayer: (it) => opened = it,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 停留在 01 时，左(05)、中(01)、右(02)三张卡片必须同时存在于舞台上
      final leftCard = find.byKey(const ValueKey('stacked_season_v-1'));
      final centerCard = find.byKey(const ValueKey('stacked_season_v0'));
      final rightCard = find.byKey(const ValueKey('stacked_season_v1'));
      expect(leftCard, findsOneWidget);
      expect(centerCard, findsOneWidget);
      expect(rightCard, findsOneWidget);

      final leftRect = tester.getRect(leftCard);
      final centerRect = tester.getRect(centerCard);
      final rightRect = tester.getRect(rightCard);

      // 精确水平位置：左卡在左、中卡居中、右卡在右，且与中心卡部分重叠而非消失
      expect(leftRect.center.dx, lessThan(centerRect.center.dx));
      expect(rightRect.center.dx, greaterThan(centerRect.center.dx));
      expect(rightRect.left, lessThan(centerRect.right)); // 半藏在中心卡片背后
      expect(rightRect.right, greaterThan(centerRect.right + 120)); // 右侧清晰露头
      expect(leftRect.left, lessThan(centerRect.left - 120)); // 左侧清晰露头

      // 点击右侧露头的 02 卡片可视区域（避开外层 ClipRect 边缘与缩放边距）-> 应滑动到 02，而非直接进播放页
      await tester.tapAt(Offset(centerRect.right + 120, rightRect.center.dy));
      await tester.pumpAndSettle();
      expect(opened, isNull);
      final newCenter02 = tester.getRect(find.byKey(const ValueKey('stacked_season_v1')));
      expect((newCenter02.center.dx - centerRect.center.dx).abs(), lessThan(2.0));

      // 点击已居中的 02 卡片 -> 直接进入播放页
      await tester.tapAt(newCenter02.center);
      await tester.pump();
      expect(opened?.work.id, 'w_2');

      // 点底部 05 胶囊再点右侧露头的 01 -> 验证 05 -> 01 无限循环无缝切换
      opened = null;
      await tester.tap(find.text('05'));
      await tester.pumpAndSettle();
      final wrapped01OnRight = find.byKey(const ValueKey('stacked_season_v0'));
      expect(wrapped01OnRight, findsOneWidget);
      await tester.tapAt(Offset(centerRect.right + 120, centerRect.center.dy));
      await tester.pumpAndSettle();
      expect(opened, isNull);
      final recentered01 = tester.getRect(find.byKey(const ValueKey('stacked_season_v0')));
      expect((recentered01.center.dx - centerRect.center.dx).abs(), lessThan(2.0));
    });
  });

  group('V3.8 Pure Japanese Filter, Historical Quarters & Gallery Style', () {
    test('rejects 2009 old anime, donghua, western/kids/shorts from Hero & TOP 5', () {
      final refNow = DateTime(2026, 12, 23);

      const old2009 = RemoteAnimeEntry(
        id: 'bgm_2009',
        titleCn: '钢之炼金术师 FULLMETAL ALCHEMIST',
        titleOriginal: '鋼の錬金術師 FULLMETAL ALCHEMIST',
        description: '爱德华和阿尔冯斯为了找回失去的身体踏上寻找贤者之石的冒险旅程。',
        score: '9.1',
        numericScore: 9.1,
        ratingTotal: 28000,
        year: 2009,
        airDateStr: '2009-04-05',
        airDay: 0,
        airTime: '2009-04-05',
        posterUrl: 'https://example.com/2009.jpg',
        categories: ['all', 'top'],
        rawMetaTags: ['日本', 'TV', '奇幻'],
      );
      const donghua = RemoteAnimeEntry(
        id: 'bgm_cn',
        titleCn: '凡人修仙传',
        titleOriginal: '凡人修仙传',
        description: '一个普通的山村穷小子偶然之下跨入到一个江湖小门派并踏上修仙之路。',
        score: '8.3',
        numericScore: 8.3,
        ratingTotal: 4200,
        year: 2026,
        airDateStr: '2026-10-05',
        airDay: 1,
        airTime: '2026-10-05',
        posterUrl: 'https://example.com/cn.jpg',
        categories: ['all', 'season'],
        rawMetaTags: ['国产', '3D', '动态漫画'],
      );
      const western = RemoteAnimeEntry(
        id: 'bgm_us',
        titleCn: '双城之战 衍生篇',
        titleOriginal: 'Arcane Side Story',
        description: '皮尔特沃夫与祖安之间围绕海克斯科技展开的新一轮冲突故事。',
        score: '8.5',
        numericScore: 8.5,
        ratingTotal: 3200,
        year: 2026,
        airDateStr: '2026-11-02',
        airDay: 2,
        airTime: '2026-11-02',
        posterUrl: 'https://example.com/us.jpg',
        categories: ['all', 'season'],
        rawMetaTags: ['欧美', '美国'],
      );
      const lowScoreGarbage = RemoteAnimeEntry(
        id: 'bgm_low',
        titleCn: '某冷门低分新番',
        titleOriginal: 'マイナーアニメ',
        description: '评分极低且几乎无人观看的冷门制作试验动画短片作品。',
        score: '4.9',
        numericScore: 4.9,
        ratingTotal: 12,
        year: 2026,
        airDateStr: '2026-10-10',
        airDay: 3,
        airTime: '2026-10-10',
        posterUrl: 'https://example.com/low.jpg',
        categories: ['all', 'season'],
        rawMetaTags: ['日本', 'TV'],
      );
      final validJpSeason = List.generate(
        5,
        (i) => RemoteAnimeEntry(
          id: 'bgm_jp_$i',
          titleCn: '当季高热日番0${i + 1}',
          titleOriginal: '今季人気アニメ 0${i + 1}',
          description: '这是一部在当季开播且口碑极佳的纯正日本电视动画新作剧情简介。',
          score: '8.${4 - (i % 4)}',
          numericScore: 8.4 - (i % 4) * 0.1,
          ratingTotal: 1200 + i * 300,
          year: 2026,
          airDateStr: '2026-10-0${i + 1}',
          airDay: (i + 1) % 7,
          airTime: '2026-10-0${i + 1}',
          posterUrl: 'https://example.com/jp_$i.jpg',
          categories: const ['all', 'season'],
          rawMetaTags: const ['日本', 'TV'],
        ),
      );

      // 1. 纯正日番过滤器校验
      expect(AnimeContentFilter.isPureJapaneseAnime(donghua), isFalse);
      expect(AnimeContentFilter.isPureJapaneseAnime(western), isFalse);
      expect(AnimeContentFilter.isPureJapaneseAnime(validJpSeason.first), isTrue);

      // 2. 首页 Hero 严禁出现 2009 老番、国漫、美漫、低分条目
      final heroes = AppController.selectQualifiedHeroEntries(
        seasonal: [donghua, western, lowScoreGarbage, ...validJpSeason],
        top: [old2009],
        calendar: const [],
        referenceDate: refNow,
      );
      expect(heroes.map((e) => e.id), isNot(contains('bgm_2009')));
      expect(heroes.map((e) => e.id), isNot(contains('bgm_cn')));
      expect(heroes.map((e) => e.id), isNot(contains('bgm_us')));
      expect(heroes.map((e) => e.id), isNot(contains('bgm_low')));
      expect(heroes.length, 5);

      // 3. 排行清洗：剔除国漫/美漫，并将冷门低分条排除出 TOP 5
      final ranked = AnimeContentFilter.filterAndPrioritizeRanking([
        donghua,
        western,
        lowScoreGarbage,
        ...validJpSeason,
      ]);
      expect(ranked.any((e) => e.id == 'bgm_cn' || e.id == 'bgm_us'), isFalse);
      final top5Ids = ranked.take(5).map((e) => e.id).toList();
      expect(top5Ids, isNot(contains('bgm_low')));
      expect(top5Ids.length, 5);

      // 4. 更新表清洗：1999 超长篇年番排到当季新番之后
      const onepiece1999 = RemoteAnimeEntry(
        id: 'bgm_1999',
        titleCn: '海贼王',
        titleOriginal: 'ONE PIECE',
        description: '蒙奇·D·路飞出海寻找大秘宝的冒险故事。',
        score: '8.2',
        numericScore: 8.2,
        ratingTotal: 12000,
        year: 1999,
        airDateStr: '1999-10-20',
        airDay: 0,
        airTime: '1999-10-20',
        posterUrl: 'https://example.com/op.jpg',
        categories: ['all', 'calendar'],
      );
      final cleanedSchedule = AnimeContentFilter.cleanScheduleEntries(
        [onepiece1999, donghua, validJpSeason.first],
        onlyJapanese: true,
        referenceDate: refNow,
      );
      expect(cleanedSchedule.map((e) => e.id).toList(), ['bgm_jp_0', 'bgm_1999']);
    });

    test('AnimeSeasonQuarter covers 2010..currentYear & AppSettings persists rankingGalleryStyle', () {
      final refNow = DateTime(2026, 12, 23);
      final current = AnimeSeasonQuarter.current(refNow);
      expect(current, const AnimeSeasonQuarter(year: 2026, quarter: 4));
      expect(current.startDateStr, '2026-10-01');
      expect(current.endDateStr, '2026-12-31');

      final prev = AnimeSeasonQuarter.latestCompleted(refNow);
      expect(prev, const AnimeSeasonQuarter(year: 2026, quarter: 3));
      expect(prev.startDateStr, '2026-07-01');
      expect(prev.endDateStr, '2026-09-30');

      final years = AnimeSeasonQuarter.supportedYears(refNow);
      expect(years.first, 2026);
      expect(years.last, 2010);

      const s0 = AppSettings();
      expect(s0.rankingGalleryStyle, 'stacked');
      final flat = s0.copyWith(rankingGalleryStyle: 'flat');
      final restored = AppSettings.fromJson(flat.toJson());
      expect(restored.rankingGalleryStyle, 'flat');
    });
  });

  group('V3.9 Custom Random Player Backdrop Picker & Anti-Repeat', () {
    test('filters only supported image formats under assets/player_backdrops/', () {
      final filtered = PlayerBackdropPicker.filterBackdropAssets([
        'assets/player_backdrops/backdrop_02.jpg',
        'assets/player_backdrops/backdrop_01.PNG',
        'assets/player_backdrops/backdrop_03.webp',
        'assets/player_backdrops/backdrop_04.jpeg',
        'assets/player_backdrops/readme.txt',
        'assets/icons/app_icon.png',
        'assets/opencc/TSCharacters.txt',
      ]);
      expect(filtered, [
        'assets/player_backdrops/backdrop_01.PNG',
        'assets/player_backdrops/backdrop_02.jpg',
        'assets/player_backdrops/backdrop_03.webp',
        'assets/player_backdrops/backdrop_04.jpeg',
      ]);
    });

    test('never repeats two consecutive picks when 2+ images exist and handles empty/single gracefully', () {
      final picker = PlayerBackdropPicker(random: math.Random(42));

      // 空图库安全回退 null
      expect(picker.pickNextFromList(const []), isNull);

      // 单图直接返回
      expect(
        picker.pickNextFromList(const ['assets/player_backdrops/only.jpg']),
        'assets/player_backdrops/only.jpg',
      );

      // 多图连续抽取 200 次：严禁任意相邻两次相同，且所有图片均会被抽到
      picker.reset();
      const gallery = [
        'assets/player_backdrops/backdrop_01.jpg',
        'assets/player_backdrops/backdrop_02.jpg',
        'assets/player_backdrops/backdrop_03.jpg',
        'assets/player_backdrops/backdrop_04.jpg',
        'assets/player_backdrops/backdrop_05.jpg',
      ];
      String? prev;
      final seen = <String>{};
      for (int i = 0; i < 200; i++) {
        final next = picker.pickNextFromList(gallery);
        expect(next, isNotNull);
        expect(next, isNot(equals(prev)));
        seen.add(next!);
        prev = next;
      }
      expect(seen.length, gallery.length);

      // 2 张图边界情况也严格交替，不连抽
      picker.reset();
      const pair = ['a.jpg', 'b.jpg'];
      String? prevPair;
      for (int i = 0; i < 30; i++) {
        final next = picker.pickNextFromList(pair);
        expect(next, isNot(equals(prevPair)));
        prevPair = next;
      }
    });
  });

  group('V4.0 Persistent Store, Collection Grouping, Studio Aliases & Shortcut Guard', () {
    test('groups collections cleanly by bookmark time (今天/近 7 天/更早) and by air season', () {
      final refNow = DateTime(2026, 12, 23, 18, 0);
      final entries = [
        CollectionEntry(
          subjectId: 'bgm_1',
          title: '今天收藏的秋番',
          airDate: '2026-10-05',
          status: CollectionStatus.watching,
          bookmarkedAt: DateTime(2026, 12, 23, 10, 0).millisecondsSinceEpoch,
        ),
        CollectionEntry(
          subjectId: 'bgm_2',
          title: '三天前收藏的夏番',
          airDate: '2026-07-12',
          status: CollectionStatus.wish,
          bookmarkedAt: DateTime(2026, 12, 20, 12, 0).millisecondsSinceEpoch,
        ),
        CollectionEntry(
          subjectId: 'bgm_3',
          title: '很久前收藏的经典老番',
          airDate: '2011-04-06',
          status: CollectionStatus.watched,
          bookmarkedAt: DateTime(2026, 11, 01, 9, 0).millisecondsSinceEpoch,
        ),
        CollectionEntry(
          subjectId: 'bgm_4',
          title: '无日期收藏番',
          airDate: '',
          status: CollectionStatus.wish,
          bookmarkedAt: DateTime(2026, 10, 01, 9, 0).millisecondsSinceEpoch,
        ),
      ];

      final byTime = CollectionEntry.groupByTime(entries, now: refNow);
      expect(byTime.keys.toList(), ['今天', '近 7 天', '更早']);
      expect(byTime['今天']!.map((e) => e.subjectId), ['bgm_1']);
      expect(byTime['近 7 天']!.map((e) => e.subjectId), ['bgm_2']);
      expect(byTime['更早']!.map((e) => e.subjectId), ['bgm_3', 'bgm_4']);

      final bySeason = CollectionEntry.groupBySeason(entries);
      expect(bySeason.keys.toList(), ['2026年秋', '2026年夏', '更早', '未知季度']);
      expect(bySeason['2026年秋']!.single.subjectId, 'bgm_1');
      expect(bySeason['2026年夏']!.single.subjectId, 'bgm_2');
      expect(bySeason['更早']!.single.subjectId, 'bgm_3');
      expect(bySeason['未知季度']!.single.subjectId, 'bgm_4');
    });

    test('StudioAliasMapper resolves Japanese/Chinese/nickname aliases cleanly', () {
      expect(
        StudioAliasMapper.aliasesFor('京都动画'),
        containsAll(['京都动画', '京阿尼', '京都アニメーション']),
      );
      expect(
        StudioAliasMapper.aliasesFor('ufotable'),
        containsAll(['ufotable', '飞碟社']),
      );
      expect(
        StudioAliasMapper.aliasesFor('BONES'),
        containsAll(['BONES', '骨头社']),
      );
      expect(
        StudioAliasMapper.aliasesFor('WIT STUDIO'),
        containsAll(['WIT STUDIO', '霸权社']),
      );
      expect(
        StudioAliasMapper.aliasesFor('Trigger'),
        containsAll(['TRIGGER', 'Trigger', '扳机社']),
      );
      expect(StudioAliasMapper.aliasesFor('自定义工作室X'), ['自定义工作室X']);
    });

    test('UserDataStore persists profile, collections, playback resume memory & search history', () async {
      final tmpDir = await Directory.systemTemp.createTemp('arkacg_v40_store_');
      try {
        final store = await UserDataStore.open(customRootDir: tmpDir);
        await store.updateProfile(nickname: '阿米娅', signature: '高清追番中');
        await store.savePlaybackMemory(
          const PlaybackMemoryEntry(
            subjectId: 'bgm_400602',
            bangumiId: 400602,
            title: '葬送的芙莉莲',
            episodeNumber: 7,
            positionSeconds: 425,
            durationSeconds: 1440,
            sourceMode: 'online',
            routeName: '稀饭动漫',
            roadIndex: 1,
            updatedAt: 1700000000000,
          ),
        );
        await store.addSearchHistory('芙莉莲');
        await store.addSearchHistory('京阿尼');
        await store.addSearchHistory('芙莉莲'); // 去重置顶

        // 重新打开目录验证 JSON 持久化不丢数据
        final reopened = await UserDataStore.open(customRootDir: tmpDir);
        expect(reopened.profile.nickname, '阿米娅');
        expect(reopened.profile.signature, '高清追番中');
        expect(reopened.searchHistory, ['芙莉莲', '京阿尼']);

        final mem = reopened.getPlaybackMemory('bgm_400602');
        expect(mem, isNotNull);
        expect(mem!.episodeNumber, 7);
        expect(mem.positionSeconds, 425);
        expect(mem.sourceMode, 'online');
        expect(mem.routeName, '稀饭动漫');
        expect(mem.roadIndex, 1);
        expect(mem.shouldAutoResume, isTrue);

        // 接近片尾 (<30s 剩余) 或开局 (<10s) 不触发自动续播
        const nearEnd = PlaybackMemoryEntry(
          subjectId: 'bgm_end',
          title: '片尾测试',
          episodeNumber: 1,
          positionSeconds: 1420,
          durationSeconds: 1440,
          sourceMode: 'bt',
          updatedAt: 1,
        );
        expect(nearEnd.shouldAutoResume, isFalse);
      } finally {
        if (tmpDir.existsSync()) await tmpDir.delete(recursive: true);
      }
    });

    test('PlayerShortcutGuard blocks shortcuts whenever EditableText or modal is focused', () {
      expect(
        PlayerShortcutGuard.shouldHandleShortcut(isEditableTextFocused: true),
        isFalse,
      );
      expect(
        PlayerShortcutGuard.shouldHandleShortcut(
          isEditableTextFocused: false,
          isModalDialogOpen: true,
        ),
        isFalse,
      );
      expect(
        PlayerShortcutGuard.shouldHandleShortcut(isEditableTextFocused: false),
        isTrue,
      );
    });
  });

  group('V4.1 Slim WebP Assets & Pooled HTTP Client', () {
    test('ProxyHttpClient reuses pooled sharedClient and rotates cleanly on proxy change', () async {
      await ProxyHttpClient.applyConfig(
        const NetworkProxyConfig(mode: 'direct'),
      );
      final c1 = ProxyHttpClient.sharedClient;
      final c2 = ProxyHttpClient.sharedClient;
      expect(identical(c1, c2), isTrue);

      await ProxyHttpClient.applyConfig(
        const NetworkProxyConfig(
          mode: 'custom',
          customProxyUrl: 'http://127.0.0.1:7890',
        ),
      );
      final c3 = ProxyHttpClient.sharedClient;
      expect(identical(c1, c3), isFalse);

      // Reset to direct so subsequent tests stay offline-clean
      await ProxyHttpClient.applyConfig(
        const NetworkProxyConfig(mode: 'direct'),
      );
    });

    test('bundled player_backdrops use optimized WebP format with valid RIFF/WEBP magic bytes', () {
      final dir = Directory('assets/player_backdrops');
      expect(dir.existsSync(), isTrue);
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.webp'))
          .toList();
      expect(files.length, 5);
      for (final f in files) {
        final head = Uint8List.fromList(f.readAsBytesSync().take(16).toList());
        expect(RhodesImageLoader.hasValidImageMagicBytes(head), isTrue);
      }
    });
  });

  group('V4.1.1 Regressions: Legacy Data Migration, Ma10p/10bit Batch & HTTP Pool Retry', () {
    test('[VCB-Studio] Chainsaw Man [Ma10p_1080p] (28.90 GB) is recognized as full batch pack (not EP.10) with per-episode bitrate', () {
      final vcbChainsaw = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] Chainsaw Man [Ma10p_1080p][x265_flac]',
        link: 'magnet:?xt=urn:btih:c0a1b2c3d4e5f60718293a4b5c6d7e8f90123456',
        sizeBytes: (28.90 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Nyaa RSS',
        seeders: 45,
      );

      expect(vcbChainsaw.isBatchPack, isTrue);
      expect(vcbChainsaw.episodeNumber, isNull); // 绝不能把 Ma10p 误判成 EP.10
      expect(vcbChainsaw.matchesEpisode(1), isTrue);
      expect(vcbChainsaw.matchesEpisode(12), isTrue);

      final formatted = vcbChainsaw.formatSizeAndBitrate(
        fallbackEpisodeCount: 12,
      );
      expect(formatted, contains('12集'));
      expect(formatted, contains('MB/集'));
      expect(formatted, contains('14.4 Mbps'));
      expect(formatted, isNot(contains('172.4 Mbps')));

      // 带 10-bit / Main10 / Hi10P / 60fps 的单集也绝不误判为 EP.10 或 EP.60
      final ep01With10bit = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] Chainsaw Man - 01 [WebRip 1080p HEVC-10bit AAC 60fps][简繁内封].mkv',
        link: 'magnet:?xt=urn:btih:1111222233334444555566667777888899990000',
        sizeBytes: 680 * 1024 * 1024,
        sourceSlotName: 'Mikan RSS',
        seeders: 68,
      );
      expect(ep01With10bit.isBatchPack, isFalse);
      expect(ep01With10bit.episodeNumber, 1);

      final finNoSize = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] Chainsaw Man / 链锯人 10-bit 1080p HEVC BDRip [Fin]',
        link: 'magnet:?xt=urn:btih:2222333344445555666677778888999900001111',
        sizeBytes: 0,
        sourceSlotName: 'DMHY RSS',
        seeders: 22,
      );
      expect(finNoSize.isBatchPack, isTrue);
      expect(finNoSize.episodeNumber, isNull);
    });

    test('pickRecommendedGroup falls back to #2 whitelist group when #1 lacks target episode or has 0 seeders', () {
      // 场景 1：第 1 顺位喵萌奶茶屋仅有 EP.02，第 2 顺位 LoliHouse 有 EP.01
      final nekoEp2Only = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 链锯人 - 02 [1080p][简日双语].mkv',
        link: 'magnet:?xt=urn:btih:aaaa111122223333444455556666777788889901',
        sizeBytes: 620 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 90,
      );
      final loliEp1 = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 链锯人 - 01 [WebRip 1080p HEVC-10bit][简繁内封].mkv',
        link: 'magnet:?xt=urn:btih:aaaa111122223333444455556666777788889902',
        sizeBytes: 640 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 52,
      );

      final pickedMissing = MagnetSourceResolver.pickRecommendedGroup(
        [nekoEp2Only, loliEp1],
        targetEpisode: 1,
      );
      expect(pickedMissing, isNotNull);
      expect(pickedMissing!.subGroup, 'LoliHouse');

      // 场景 2：第 1 顺位 VCB-Studio 虽然包含 EP.01 但为 0 做种死种，自动顺延到有活跃做种的桜都字幕组
      final vcbDead = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 测试番 [01-12][Ma10p_1080p]',
        link: 'magnet:?xt=urn:btih:aaaa111122223333444455556666777788889903',
        sizeBytes: 12 * 1024 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 0,
      );
      final sakuraAlive = MagnetSourceResolver.analyzeCandidate(
        title: '[桜都字幕组] 测试番 - 01 [1080p][简中].mkv',
        link: 'magnet:?xt=urn:btih:aaaa111122223333444455556666777788889904',
        sizeBytes: 580 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 38,
      );

      final pickedDeadFallback = MagnetSourceResolver.pickRecommendedGroup(
        [vcbDead, sakuraAlive],
        targetEpisode: 1,
      );
      expect(pickedDeadFallback, isNotNull);
      expect(pickedDeadFallback!.subGroup, '桜都字幕组');
    });

    test('ProxyHttpClient.getWithRetry resets shared pool on broken socket and succeeds on retry', () async {
      await ProxyHttpClient.applyConfig(
        const NetworkProxyConfig(mode: 'direct'),
      );
      final rawServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      int connections = 0;
      rawServer.listen((socket) async {
        connections++;
        if (connections == 1) {
          // 模拟半开/被代理强行掐断的僵死连接（不返回任何 HTTP 响应头直接销毁）
          socket.destroy();
          return;
        }
        // 第二次重连正常返回 HTTP 200 JSON
        await socket.first.timeout(
          const Duration(seconds: 2),
          onTimeout: () => Uint8List(0),
        );
        const body = '{"ok":true,"source":"retry"}';
        final bodyBytes = utf8.encode(body);
        final header = 'HTTP/1.1 200 OK\r\n'
            'Content-Type: application/json\r\n'
            'Content-Length: ${bodyBytes.length}\r\n'
            'Connection: close\r\n\r\n';
        socket.add(utf8.encode(header));
        socket.add(bodyBytes);
        await socket.flush();
        await socket.close();
      });

      try {
        final resetsBefore = ProxyHttpClient.poolResetCount;
        final uri = Uri.parse('http://127.0.0.1:${rawServer.port}/v0/subjects/1');
        final resp = await ProxyHttpClient.getWithRetry(
          uri,
          timeout: const Duration(seconds: 4),
        );
        expect(resp.statusCode, 200);
        expect(resp.body, contains('"retry"'));
        expect(connections, 2);
        expect(ProxyHttpClient.poolResetCount, greaterThan(resetsBefore));
      } finally {
        await rawServer.close();
      }
    });

    test('LegacyDataMigrator losslessly restores Kazumi rules & user profile/banner into new ArkACG directory', () async {
      final rootTmp = await Directory.systemTemp.createTemp('arkacg_v411_mig_');
      try {
        final legacySupport =
            Directory(p.join(rootTmp.path, 'dev.private.anime', 'anime_client'));
        final newSupport =
            Directory(p.join(rootTmp.path, 'ArkACG Studio', 'ArkACG'));
        await Directory(p.join(legacySupport.path, 'local_data'))
            .create(recursive: true);
        await Directory(p.join(newSupport.path, 'local_data'))
            .create(recursive: true);

        // 1. 构造旧目录数据库（含「稀饭动漫」和「giriGiriLove」两条规则）
        final legacyDb = await AppDatabase.open(
          customPath:
              p.join(legacySupport.path, 'local_data', 'anime_client_v1.db'),
        );
        await legacyDb.upsertKazumiRules([
          KazumiRule.fromKazumiJson({
            'name': '稀饭动漫',
            'baseURL': 'https://xifan.example.org',
            'searchURL': 'https://xifan.example.org/search?wd=@keyword',
          }),
          KazumiRule.fromKazumiJson({
            'name': 'giriGiriLove',
            'baseURL': 'https://girigiri.example.org',
            'searchURL': 'https://girigiri.example.org/search?wd=@keyword',
          }),
        ]);
        await legacyDb.close();

        // 2. 构造旧目录 UserDataStore（含自定义横幅文件与历史观看记录）
        final legacyArkDir = Directory(p.join(legacySupport.path, 'ArkACG'));
        final legacyStore =
            await UserDataStore.open(customRootDir: legacyArkDir);
        final fakeBannerSrc = File(p.join(rootTmp.path, 'src_banner.jpg'));
        await fakeBannerSrc.writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
        await legacyStore.importBannerFile(fakeBannerSrc.path);
        await legacyStore.updateProfile(
          nickname: '资深博士',
          signature: '原画收藏家',
        );
        await legacyStore.savePlaybackMemory(
          const PlaybackMemoryEntry(
            subjectId: 'bgm_400602',
            title: '葬送的芙莉莲',
            episodeNumber: 5,
            positionSeconds: 610,
            durationSeconds: 1440,
            sourceMode: 'online',
            routeName: '稀饭动漫',
            updatedAt: 1000,
          ),
        );

        // 3. 模拟 V4.1 已在新目录初始化过空数据库与 1 条新观看记录，随后 V4.1.1 启动执行无损合并迁移
        final preExistingNewDb = await AppDatabase.open(
          customPath: p.join(newSupport.path, 'local_data', 'anime_client_v1.db'),
        );
        expect(await preExistingNewDb.loadKazumiRules(), isEmpty);
        await preExistingNewDb.close();

        final migratedDb = await AppDatabase.open(
          customPath: p.join(newSupport.path, 'local_data', 'anime_client_v1.db'),
          legacySupportDirs: [legacySupport],
        );
        final restoredRules = await migratedDb.loadKazumiRules();
        expect(
          restoredRules.map((r) => r.name).toSet(),
          containsAll(['稀饭动漫', 'giriGiriLove']),
        );
        await migratedDb.close();

        final newArkDir = Directory(p.join(newSupport.path, 'ArkACG'));
        final migratedStore = await UserDataStore.open(
          customRootDir: newArkDir,
          legacySupportDirs: [legacySupport],
        );
        expect(migratedStore.profile.nickname, '资深博士');
        expect(migratedStore.profile.hasCustomBanner, isTrue);
        expect(
          p.isWithin(newArkDir.path, migratedStore.profile.bannerPath),
          isTrue,
        );
        expect(migratedStore.getPlaybackMemory('bgm_400602')?.routeName, '稀饭动漫');
        // 旧目录原文件完好保留，绝不误删
        expect(legacyArkDir.existsSync(), isTrue);
      } finally {
        if (rootTmp.existsSync()) await rootTmp.delete(recursive: true);
      }
    });
  });

  group('V4.1.2 Official Bangumi Ranking API, Pagination Backfill & Player HUD State Machine', () {
    test('builds exact GET /v0/subjects?type=2&sort=rank (all) and cat=3 (movie) URIs plus rank>0 guard on search', () {
      final allUri = BangumiService.buildBrowseRankingUri(
        'https://api.bgm.tv/',
        category: 'all',
        limit: 50,
        offset: 0,
      );
      expect(allUri.path, '/v0/subjects');
      expect(allUri.queryParameters['type'], '2');
      expect(allUri.queryParameters['sort'], 'rank');
      expect(allUri.queryParameters['limit'], '50');
      expect(allUri.queryParameters['offset'], '0');
      expect(allUri.queryParameters.containsKey('cat'), isFalse);

      final movieUri = BangumiService.buildBrowseRankingUri(
        'https://api.bgm.tv',
        category: 'movie',
        limit: 50,
        offset: 50,
      );
      expect(movieUri.path, '/v0/subjects');
      expect(movieUri.queryParameters['type'], '2');
      expect(movieUri.queryParameters['cat'], '3');
      expect(movieUri.queryParameters['sort'], 'rank');
      expect(movieUri.queryParameters['offset'], '50');

      // 历史较早季度采用 sort=rank 时必须强制携带 filter.rank: [">0"]
      final pastOldPayload = BangumiService.buildSearchRankingPayload(
        category: 'past',
        now: DateTime(2026, 12, 25),
        pastQuarter: const AnimeSeasonQuarter(year: 2022, quarter: 4),
      );
      expect(pastOldPayload['sort'], 'rank');
      final pastFilter = pastOldPayload['filter'] as Map<String, dynamic>;
      expect(pastFilter['rank'], ['>0']);
      expect(pastFilter['meta_tags'], ['日本', 'TV']);
    });

    test('collectFilteredRankingPages automatically paginates up to 3 pages and backfills 50 pure Japanese entries', () async {
      final requestedOffsets = <int>[];

      final result = await BangumiService.collectFilteredRankingPages(
        targetCount: 50,
        pageSize: 50,
        maxPages: 3,
        fetchPage: (offset) async {
          requestedOffsets.add(offset);
          final page = <RemoteAnimeEntry>[];
          for (int i = 0; i < 50; i++) {
            final globalIdx = offset + i;
            // 每页混入 25 部国产/欧美杂番 + 25 部纯正日番高分神作（且部分跨页重复）
            final isForeign = i % 2 == 1;
            final idNum = (offset > 0 && i == 0) ? 0 : globalIdx;
            page.add(
              RemoteAnimeEntry(
                id: 'bgm_$idNum',
                bangumiId: idNum,
                titleCn: isForeign ? '杂番$globalIdx' : '神作日番$globalIdx',
                titleOriginal:
                    isForeign ? '杂番$globalIdx' : '名作アニメ$globalIdx',
                description: '用于分页补齐测试的标准简介文本。',
                score: '8.8',
                numericScore: 8.8,
                ratingTotal: 5000,
                year: 2020,
                airDateStr: '2020-04-01',
                airDay: 1,
                airTime: '2020-04-01',
                posterUrl: 'https://example.com/$idNum.jpg',
                categories: const ['all'],
                rawMetaTags: isForeign ? const ['国产'] : const ['日本', 'TV'],
              ),
            );
          }
          return page;
        },
      );

      // 首页 25 条 -> 第 2 页补 24 条（去重 1 条）-> 第 3 页补齐至满 50 条
      expect(requestedOffsets, [0, 50, 100]);
      expect(result.length, 50);
      expect(result.map((e) => e.id).toSet().length, 50);
      expect(result.every((e) => !e.titleCn.startsWith('杂番')), isTrue);
    });

    test('PlayerHudController filters <=4px jitter, resets hover on fullscreen, hides cursor, and hides quickly on exit', () async {
      final ctrl = PlayerHudController(
        autoHideDelay: const Duration(milliseconds: 90),
        exitHideDelay: const Duration(milliseconds: 30),
        pointerMoveThresholdPx: 4.0,
      );
      addTearDown(ctrl.dispose);

      // 1. 开始真实播放后自动计时并在 autoHideDelay 后隐藏
      ctrl.updatePlaybackState(isRealMedia: true, isPlaying: true);
      expect(ctrl.effectiveHudVisible, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(ctrl.effectiveHudVisible, isFalse);

      // 2. 先记录一次真实移动（唤醒），紧接着 <=4px 微抖动/假 Hover 绝不重置倒计时
      expect(ctrl.handlePointerHover(const Offset(100, 100)), isTrue);
      expect(ctrl.effectiveHudVisible, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(ctrl.handlePointerHover(const Offset(102, 101)), isFalse); // distance ~2.24 <= 4.0
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(ctrl.effectiveHudVisible, isFalse);

      // 3. 模拟在底部控制条上悬停后点击「纯黑全屏」：进全屏瞬间必须强制复位 isHoveringControls=false，
      //    即使不再移动鼠标，1.8s（测试为 90ms）后也必须连同光标一并隐藏
      expect(ctrl.handlePointerHover(const Offset(500, 500), onControls: true), isTrue);
      expect(ctrl.isHoveringControls, isTrue);
      ctrl.onFullscreenChanged(true);
      expect(ctrl.isFullscreen, isTrue);
      expect(ctrl.isHoveringControls, isFalse);
      expect(ctrl.effectiveHudVisible, isTrue);
      expect(ctrl.shouldHideCursor, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(ctrl.effectiveHudVisible, isFalse);
      expect(ctrl.shouldHideCursor, isTrue);

      // 4. 全屏隐藏状态下真实移动超过 4px 立即恢复显示与光标
      expect(ctrl.handlePointerHover(const Offset(520, 500)), isTrue);
      expect(ctrl.effectiveHudVisible, isTrue);
      expect(ctrl.shouldHideCursor, isFalse);

      // 5. 字幕浮层打开时暂停自动隐藏，关闭后恢复自动隐藏
      ctrl.setSubtitlePopoverOpen(true);
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(ctrl.effectiveHudVisible, isTrue);
      ctrl.setSubtitlePopoverOpen(false);
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(ctrl.effectiveHudVisible, isFalse);

      // 6. 鼠标移出视频画布后在 exitHideDelay (<=200ms) 内快速收起
      ctrl.onFullscreenChanged(false);
      expect(ctrl.effectiveHudVisible, isTrue);
      ctrl.onViewportPointerExit();
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(ctrl.effectiveHudVisible, isFalse);
    });
  });

  group('V4.2 Ranking Heat/Rank Dual-Mode, Movie WEB-Film Merge & Category Format Filter', () {
    test('buildSearchRankingPayload switches cleanly between heat and rank across all/movie/season/past', () {
      final now = DateTime(2026, 12, 25);

      // 1. 人气热度：总排行
      final allHeat = BangumiService.buildSearchRankingPayload(
        category: 'all',
        now: now,
        sortMode: 'heat',
      );
      expect(allHeat['sort'], 'heat');
      final allHeatFilter = allHeat['filter'] as Map<String, dynamic>;
      expect(allHeatFilter['meta_tags'], ['日本']);
      expect(allHeatFilter.containsKey('rank'), isFalse);

      // 2. 人气热度：剧场排行
      final movieHeat = BangumiService.buildSearchRankingPayload(
        category: 'movie',
        now: now,
        sortMode: 'heat',
      );
      expect(movieHeat['sort'], 'heat');
      final movieHeatFilter = movieHeat['filter'] as Map<String, dynamic>;
      expect(movieHeatFilter['meta_tags'], ['日本', '剧场版']);

      // 3. 人气热度 vs 口碑评分：过去季度
      const pastQ = AnimeSeasonQuarter(year: 2024, quarter: 2);
      final pastHeat = BangumiService.buildSearchRankingPayload(
        category: 'past',
        now: now,
        pastQuarter: pastQ,
        sortMode: 'heat',
      );
      expect(pastHeat['sort'], 'heat');
      expect((pastHeat['filter'] as Map)['meta_tags'], ['日本', 'TV']);
      expect((pastHeat['filter'] as Map).containsKey('rank'), isFalse);

      final pastRank = BangumiService.buildSearchRankingPayload(
        category: 'past',
        now: now,
        pastQuarter: pastQ,
        sortMode: 'rank',
      );
      expect(pastRank['sort'], 'rank');
      expect((pastRank['filter'] as Map)['rank'], ['>0']);
    });

    test('mergeMovieHeatWithWebFilms merges popular 1-ep WEB anime films, rejects series/shorts, deduplicates & sorts by heat', () {
      final theatrical = [
        const RemoteAnimeEntry(
          id: 'bgm_160209',
          bangumiId: 160209,
          titleCn: '你的名字。',
          titleOriginal: '君の名は。',
          description: '新海诚现象级剧场版',
          score: '8.0',
          numericScore: 8.0,
          ratingTotal: 25000,
          collectionTotal: 42000,
          year: 2016,
          airDateStr: '2016-08-26',
          airDay: 5,
          airTime: '2016-08-26',
          posterUrl: 'https://example.com/yourname.jpg',
          totalEpisodes: 1,
          categories: ['movie'],
          rawMetaTags: ['日本', '剧场版'],
        ),
        const RemoteAnimeEntry(
          id: 'bgm_500001',
          bangumiId: 500001,
          titleCn: '经典剧场版B',
          titleOriginal: '劇場版アニメB',
          description: '剧场版测试',
          score: '7.9',
          numericScore: 7.9,
          ratingTotal: 8000,
          collectionTotal: 15000,
          year: 2023,
          airDateStr: '2023-05-01',
          airDay: 1,
          airTime: '2023-05-01',
          posterUrl: 'https://example.com/b.jpg',
          totalEpisodes: 1,
          categories: ['movie'],
          rawMetaTags: ['日本', '剧场版'],
        ),
      ];

      final webCandidates = [
        // 重复条目（应去重）
        theatrical.first,
        // 单话高热流媒体动画电影（如《超时空辉夜姬》类型，应合并并按热度排到第 2 名）
        const RemoteAnimeEntry(
          id: 'bgm_600001',
          bangumiId: 600001,
          titleCn: '超时空辉夜姬',
          titleOriginal: '超時空かぐや姫',
          description: '热门流媒体单话动画长片',
          score: '7.8',
          numericScore: 7.8,
          ratingTotal: 9500,
          collectionTotal: 28000,
          year: 2026,
          airDateStr: '2026-01-22',
          airDay: 4,
          airTime: '2026-01-22',
          posterUrl: 'https://example.com/kaguya.jpg',
          totalEpisodes: 1,
          categories: ['movie'],
          rawMetaTags: ['日本', 'WEB'],
        ),
        // 多集 WEB 连载（totalEpisodes != 1，应排除）
        const RemoteAnimeEntry(
          id: 'bgm_600002',
          bangumiId: 600002,
          titleCn: '多集网飞番',
          titleOriginal: 'ネットシリーズ',
          description: '10集连载',
          score: '8.2',
          numericScore: 8.2,
          ratingTotal: 12000,
          collectionTotal: 35000,
          year: 2025,
          airDateStr: '2025-03-01',
          airDay: 6,
          airTime: '2025-03-01',
          posterUrl: 'https://example.com/series.jpg',
          totalEpisodes: 10,
          categories: ['movie'],
          rawMetaTags: ['日本', 'WEB'],
        ),
        // 短片/PV（应排除）
        const RemoteAnimeEntry(
          id: 'bgm_600003',
          bangumiId: 600003,
          titleCn: '某游戏联动宣传片PV',
          titleOriginal: 'プロモ短片',
          description: '短片',
          score: '7.5',
          numericScore: 7.5,
          ratingTotal: 500,
          collectionTotal: 30000,
          year: 2025,
          airDateStr: '2025-06-01',
          airDay: 0,
          airTime: '2025-06-01',
          posterUrl: 'https://example.com/pv.jpg',
          totalEpisodes: 1,
          categories: ['movie'],
          rawMetaTags: ['日本', 'WEB', '短片'],
        ),
      ];

      final merged = BangumiService.mergeMovieHeatWithWebFilms(
        theatricalMovies: theatrical,
        webCandidates: webCandidates,
      );

      expect(merged.map((e) => e.id).toList(), [
        'bgm_160209',
        'bgm_600001',
        'bgm_500001',
      ]);
    });

    test('formatMetaTagFor and buildCategorySearchPayload intersect format, tags, studio, year & onlyJapanese cleanly', () {
      expect(BangumiService.formatMetaTagFor('全部'), isNull);
      expect(BangumiService.formatMetaTagFor('TV 番剧'), 'TV');
      expect(BangumiService.formatMetaTagFor('剧场版'), '剧场版');
      expect(BangumiService.formatMetaTagFor('OVA / 特别篇'), 'OVA');
      expect(BangumiService.formatMetaTagFor('WEB 动画'), 'WEB');

      final kyoaniMovies = BangumiService.buildCategorySearchPayload(
        formatFilter: '剧场版',
        tags: const ['治愈', '恋爱'],
        studioTag: '京都动画',
        yearFilter: '2015–2019',
        sortBy: 'score',
        onlyJapanese: true,
      );
      expect(kyoaniMovies['sort'], 'rank');
      final filter = kyoaniMovies['filter'] as Map<String, dynamic>;
      expect(filter['type'], [2]);
      expect(filter['meta_tags'], ['日本', '剧场版']);
      expect(filter['tag'], ['治愈', '恋爱', '京都动画']);
      expect(filter['air_date'], ['>=2015-01-01', '<=2019-12-31']);
      expect(filter['rank'], ['>0']);

      // 关闭仅日番但保留剧场版形式时，meta_tags 仍正确携带 ['剧场版']
      final allRegionMovies = BangumiService.buildCategorySearchPayload(
        formatFilter: '剧场版',
        onlyJapanese: false,
      );
      expect((allRegionMovies['filter'] as Map)['meta_tags'], ['剧场版']);
    });
  });

  group('V4.3 BT Speed/Stability Overhaul & Global AppThemePalette System', () {
    test('forces 127.0.0.1 / localhost / ::1 DIRECT proxy bypass even under custom proxy mode', () async {
      expect(ProxyHttpClient.isLoopbackUri(Uri.parse('http://127.0.0.1:8090/stream')), isTrue);
      expect(ProxyHttpClient.isLoopbackUri(Uri.parse('http://localhost:8090/torrents')), isTrue);
      expect(ProxyHttpClient.isLoopbackUri(Uri.parse('http://[::1]:8090/echo')), isTrue);
      expect(ProxyHttpClient.isLoopbackUri(Uri.parse('https://api.bgm.tv/v0/subjects')), isFalse);

      expect(ProxyHttpClient.isLoopbackUrlString('http://127.0.0.1:18090/stream/ep01.mkv'), isTrue);
      expect(ProxyHttpClient.isLoopbackUrlString('https://mikanime.tv/RSS'), isFalse);

      final prevConfig = ProxyHttpClient.activeConfig;
      try {
        await ProxyHttpClient.applyConfig(
          const NetworkProxyConfig(
            mode: 'custom',
            customProxyUrl: 'http://127.0.0.1:7890',
          ),
        );
        expect(
          ProxyHttpClient.resolveProxyDirectiveForUri(
            Uri.parse('http://127.0.0.1:8090/stream/test.mkv'),
          ),
          'DIRECT',
        );
        expect(
          ProxyHttpClient.resolveProxyDirectiveForUri(
            Uri.parse('http://localhost:8090/settings'),
          ),
          'DIRECT',
        );
        expect(
          ProxyHttpClient.resolveProxyDirectiveForUri(
            Uri.parse('https://api.bgm.tv/v0/subjects'),
          ),
          contains('PROXY 127.0.0.1:7890'),
        );
      } finally {
        await ProxyHttpClient.applyConfig(prevConfig);
      }
    });

    test('injects deduplicated active public trackers & builds high-memory desktop TorrServer settings', () {
      const bareMagnet =
          'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567'
          '&tr=http%3A%2F%2Fopen.acgtracker.com%3A1096%2Fannounce';
      final enriched = TorrServerManager.enrichMagnetWithTrackers(bareMagnet);
      expect(enriched, contains('tracker.opentrackr.org'));
      expect(enriched, contains('open.acgtracker.com'));
      // 不应重复注入已存在的 acgtracker
      final acgMatches =
          RegExp(r'open\.acgtracker\.com').allMatches(enriched).length;
      expect(acgMatches, 1);

      final desktopCfg = TorrServerManager.buildDesktopOptimalSettings(
        cacheLimitGb: 4.0,
      );
      expect(desktopCfg['UseDisk'], isFalse);
      expect(desktopCfg['CacheSize'], 64 * 1024 * 1024);
      expect(desktopCfg['ReaderReadAHead'], 90);
      expect(desktopCfg['PreloadCache'], 15);
      expect((desktopCfg['ConnectionsLimit'] as int), greaterThanOrEqualTo(100));
      expect(desktopCfg['ForceEncrypt'], isFalse);
    });

    test('filters <50MB junk/NCOP/PV files in file_stats and locks exact episode file_id in batch pack', () {
      final rawStats = <Map<String, dynamic>>[
        {'id': 1, 'path': 'Fonts/fonts.zip', 'length': 42 * 1024 * 1024},
        {'id': 2, 'path': 'Extras/[VCB-Studio] Anime [NCOP][1080p].mkv', 'length': 85 * 1024 * 1024},
        {'id': 3, 'path': 'Extras/[VCB-Studio] Anime [PV01][1080p].mp4', 'length': 35 * 1024 * 1024},
        {'id': 4, 'path': '[VCB-Studio] Anime [01][Ma10p_1080p].mkv', 'length': 620 * 1024 * 1024},
        {'id': 5, 'path': '[VCB-Studio] Anime [02][Ma10p_1080p].mkv', 'length': 640 * 1024 * 1024},
        {'id': 6, 'path': '[VCB-Studio] Anime [03][Ma10p_1080p].mkv', 'length': 610 * 1024 * 1024},
      ];

      final videos = TorrServerManager.extractVideoFiles(rawStats);
      // 应自动剔除 <50MB 的 zip/PV 以及 NCOP 特典
      expect(videos.map((v) => v.id).toList(), [4, 5, 6]);

      final ep2 = TorrServerManager.selectBestMainVideoFile(
        rawStats,
        targetEpisode: 2,
      );
      expect(ep2, isNotNull);
      expect(ep2!.id, 5);
      expect(ep2.fileName, contains('[02]'));

      final ep3 = TorrServerManager.selectBestMainVideoFile(
        rawStats,
        targetEpisode: 3,
      );
      expect(ep3, isNotNull);
      expect(ep3!.id, 6);
    });

    test('preserves .torrent direct URL on InfoHash merge, demotes empty-shell sources & supports fallback exclusion', () {
      const hashA = '1111222233334444555566667777888899990000';
      const hashDead = 'aaaa111122223333444455556666777788889999';

      final nyaaItem = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 葬送的芙莉莲 - 01 [WebRip 1080p HEVC-10bit][简繁内封字幕]',
        link: 'magnet:?xt=urn:btih:$hashA',
        sizeBytes: 580 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 45,
      );
      final mikanItem = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 葬送的芙莉莲 - 01 [WebRip 1080p HEVC-10bit][简繁内封字幕]',
        link: 'https://mikanime.tv/Download/20260101/$hashA.torrent',
        torrentUrl: 'https://mikanime.tv/Download/20260101/$hashA.torrent',
        sizeBytes: 580 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 12,
      );
      final deadShell = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 葬送的芙莉莲 - 01 [BDRip 1080p][简中]',
        link: 'magnet:?xt=urn:btih:$hashDead',
        sizeBytes: 0, // 0 MB 空壳 + 0 做种
        sourceSlotName: 'DMHY',
        seeders: 0,
      );
      final healthyBackup = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 葬送的芙莉莲 - 01 [1080p][简日双语]',
        link: 'magnet:?xt=urn:btih:bbbb111122223333444455556666777788889999',
        sizeBytes: 620 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 68,
      );

      final merged = MagnetSourceResolver.mergeDuplicateCandidates([
        nyaaItem,
        mikanItem,
        deadShell,
        healthyBackup,
      ]);
      // hashA 合并后应同时保留更高做种数(45)以及 Mikan 的 .torrent 直链
      final mergedLoli = merged.firstWhere((c) => c.infoHash == hashA);
      expect(mergedLoli.seeders, 45);
      expect(mergedLoli.hasDirectTorrentUrl, isTrue);
      expect(mergedLoli.torrentUrl, contains('.torrent'));

      // 空壳 0MB/0种 必须被标记为低健康度并降权沉底
      expect(deadShell.isLowHealth, isTrue);
      final groups = MagnetSourceResolver.summarizeSourceGroups(merged);
      expect(groups.last.subGroup, 'VCB-Studio');
      expect(groups.last.isLowHealth, isTrue);

      // 排除失败字幕组后自动选出下一个可用健康字幕组
      final firstPick = MagnetSourceResolver.pickRecommendedGroup(
        merged,
        targetEpisode: 1,
      );
      expect(firstPick, isNotNull);
      final nextPick = MagnetSourceResolver.pickRecommendedGroup(
        merged,
        targetEpisode: 1,
        excludeSubGroups: {firstPick!.subGroup.toLowerCase()},
      );
      expect(nextPick, isNotNull);
      expect(nextPick!.subGroup, isNot(firstPick.subGroup));
      expect(nextPick.isLowHealth, isFalse);
    });

    test('AppThemePalette resolves light/dark/hybrid modes, custom HEX, auto high-contrast & persists theme.json', () async {
      // 1. 8 套精选预设
      expect(kThemePresetColors.length, 8);
      expect(AppThemeConfig.formatHexColor(kThemePresetColors.first.color), '#18C8C4');

      // 2. HEX 解析与格式化
      expect(AppThemeConfig.parseHexColor('#F472B6'), const Color(0xFFF472B6));
      expect(AppThemeConfig.parseHexColor('38bdf8'), const Color(0xFF38BDF8));
      expect(AppThemeConfig.parseHexColor('not-a-hex'), isNull);

      // 3. 3 种基底模式解析（含昼夜剧场 hybrid：外部浅色、播放页暗夜）
      const lightCfg = AppThemeConfig(
        baseMode: AppThemeBaseMode.light,
        accentColorValue: 0xFF18C8C4,
      );
      const darkCfg = AppThemeConfig(
        baseMode: AppThemeBaseMode.dark,
        accentColorValue: 0xFFF472B6,
      );
      const hybridCfg = AppThemeConfig(
        baseMode: AppThemeBaseMode.hybrid,
        accentColorValue: 0xFF38BDF8,
      );

      expect(AppThemePalette.fromConfig(lightCfg, isPlayerPage: false).isDark, isFalse);
      expect(AppThemePalette.fromConfig(lightCfg, isPlayerPage: true).isDark, isFalse);

      expect(AppThemePalette.fromConfig(darkCfg, isPlayerPage: false).isDark, isTrue);
      expect(AppThemePalette.fromConfig(darkCfg, isPlayerPage: true).isDark, isTrue);

      expect(AppThemePalette.fromConfig(hybridCfg, isPlayerPage: false).isDark, isFalse);
      expect(AppThemePalette.fromConfig(hybridCfg, isPlayerPage: true).isDark, isTrue);

      // 4. 强调色自动对比度保护：亮黄用深字，深紫用白字
      expect(
        AppThemePalette.computeOnAccent(const Color(0xFFFACC15)),
        const Color(0xFF0F172A),
      );
      expect(
        AppThemePalette.computeOnAccent(const Color(0xFF6D28D9)),
        Colors.white,
      );

      // 5. UserDataStore theme.json 持久化往返（首次默认「昼夜剧场」，已有配置严格尊重）
      final dir = await Directory.systemTemp.createTemp('arkacg_v43_theme_');
      try {
        final store = await UserDataStore.open(customRootDir: dir);
        expect(store.themeConfig.baseMode, AppThemeBaseMode.hybrid);

        await store.saveThemeConfig(
          const AppThemeConfig(
            baseMode: AppThemeBaseMode.light,
            accentColorValue: 0xFF8B5CF6,
          ),
        );

        final reloaded = await UserDataStore.open(customRootDir: dir);
        expect(reloaded.themeConfig.baseMode, AppThemeBaseMode.light);
        expect(reloaded.themeConfig.accentColorValue, 0xFF8B5CF6);
        expect(File(p.join(dir.path, 'theme.json')).existsSync(), isTrue);
      } finally {
        if (dir.existsSync()) await dir.delete(recursive: true);
      }
    });
  });

  group('V4.3.1 BT Metadata Fix (No Fake 0 MB), Batch Math & Availability-First Ranking', () {
    test('parses Mikan namespaced <contentLength>, DMHY length=1 description fallback & never outputs 0 MB / 0.0 Mbps', () {
      const mikanXml = '''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0">
  <channel>
    <item>
      <title>[喵萌奶茶屋&amp;LoliHouse] 相反的你和我 - 01 [WebRip 1080p HEVC-10bit][简繁日内封字幕]</title>
      <torrent xmlns="https://mikanani.me/0.1/">
        <contentLength>526385152</contentLength>
      </torrent>
      <enclosure type="application/x-bittorrent" length="24576" url="https://mikanani.me/Download/20261218/6ac6a31982d5525bb071530acaf5b1fdd9b75dc5.torrent" />
    </item>
  </channel>
</rss>''';

      final mikanItems = MagnetSourceResolver.parseRssXml(
        mikanXml,
        sourceSlotName: 'Mikan',
      );
      expect(mikanItems.length, 1);
      expect(mikanItems.first.sizeBytes, 526385152);
      expect(mikanItems.first.hasKnownSize, isTrue);
      expect(mikanItems.first.formatSizeAndBitrate(), contains('502 MB'));
      expect(mikanItems.first.hasDirectTorrentUrl, isTrue);

      // DMHY enclosure length="1"：能从 description 提取则提取，提取不到则保留未知（严禁渲染 0 MB / 0.0 Mbps）
      const dmhyXml = '''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0">
  <channel>
    <item>
      <title>[LoliHouse] 相反的你和我 - 02 [1080p][简中]</title>
      <description><![CDATA[文件大小: 502.4MB，简繁内封字幕]]></description>
      <enclosure url="magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" length="1" type="application/x-bittorrent" />
    </item>
    <item>
      <title>[SweetSub] 相反的你和我 - 03 [1080p][简中]</title>
      <description><![CDATA[无体积描述文本]]></description>
      <enclosure url="magnet:?xt=urn:btih:1123456789abcdef0123456789abcdef01234567" length="1" type="application/x-bittorrent" />
    </item>
  </channel>
</rss>''';

      final dmhyItems = MagnetSourceResolver.parseRssXml(
        dmhyXml,
        sourceSlotName: 'DMHY',
      );
      expect(dmhyItems.length, 2);
      final withDescSize =
          dmhyItems.firstWhere((c) => c.subGroup == 'LoliHouse');
      expect(withDescSize.hasKnownSize, isTrue);
      expect(withDescSize.sizeBytes, greaterThan(500 * 1024 * 1024));

      final unknownSize = dmhyItems.firstWhere((c) => c.subGroup == 'SweetSub');
      expect(unknownSize.sizeBytes, 0);
      expect(unknownSize.hasKnownSize, isFalse);
      expect(unknownSize.knownSizeBytes, isNull);
      final formattedUnknown = unknownSize.formatSizeAndBitrate();
      expect(formattedUnknown, '体积未知');
      expect(formattedUnknown, isNot(contains('0 MB')));
      expect(formattedUnknown, isNot(contains('0.0 Mbps')));
    });

    test('computes exact batch per-episode average size (5.03 GB / 15 eps = 343 MB/集)', () {
      final totalBytes = (5.03 * 1024 * 1024 * 1024).round();
      final batch = MagnetSourceResolver.analyzeCandidate(
        title: '[7³ACG] 相反的你和我 [01-15 合集][BDrip 1080p x265][简繁字幕]',
        link: 'magnet:?xt=urn:btih:6ac6a31982d5525bb071530acaf5b1fdd9b75dc5',
        sizeBytes: totalBytes,
        sourceSlotName: 'Mikan',
        seeders: 8,
      );

      expect(batch.isBatchPack, isTrue);
      expect(batch.resolveBatchEpisodeCount(fallbackEpisodeCount: 12), 15);
      final avgBytes = batch.computeAverageEpisodeBytes(fallbackEpisodeCount: 12)!;
      expect((avgBytes / (1024 * 1024)).round(), 343);

      final text = batch.formatSizeAndBitrate(fallbackEpisodeCount: 12);
      expect(text, contains('5.03 GB'));
      expect(text, contains('15集'));
      expect(text, contains('均 343 MB/集'));
      expect(text, isNot(contains('705 MB/集')));
    });

    test('ranks verified active sources (seeders / .torrent) above unverified bare-magnet whitelist entries and merges Nyaa JP aliases', () {
      final nyaaAliases = MagnetSourceResolver.buildNyaaAliasKeywords(
        primaryQuery: '相反的你和我',
        titleCn: '相反的你和我 第二季',
        originalTitle: '正反対な君と僕 第2期',
      );
      expect(nyaaAliases, containsAll(['相反的你和我', '正反対な君と僕']));

      // 头部白名单但来自 DMHY 无体积、无做种、无 .torrent 直链（信息缺失纯磁力，tier=1）
      final bareWhitelistNeko = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 相反的你和我 - 01 [1080p][简日双语]',
        link: 'magnet:?xt=urn:btih:aaaa000011112222333344445555666677778888',
        sizeBytes: 1, // DMHY 假 1 字节
        sourceSlotName: 'DMHY',
      );
      // 确认 0 做种死种（tier=0）
      final deadWhitelistVcb = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 相反的你和我 - 01 [BDRip 1080p][简中]',
        link: 'magnet:?xt=urn:btih:bbbb000011112222333344445555666677778888',
        sizeBytes: 620 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 0,
      );
      // 非白名单但已验证活跃源：8 做种 + 502 MB + 种子直链（tier=2）
      final verifiedActive73 = MagnetSourceResolver.analyzeCandidate(
        title: '[7³ACG] 相反的你和我 - 01 [BDrip 1080p x265][简繁字幕]',
        link: 'magnet:?xt=urn:btih:6ac6a31982d5525bb071530acaf5b1fdd9b75dc5',
        torrentUrl:
            'https://mikanani.me/Download/20261218/6ac6a31982d5525bb071530acaf5b1fdd9b75dc5.torrent',
        sizeBytes: 502 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 8,
      );

      expect(verifiedActive73.healthTier, 2);
      expect(bareWhitelistNeko.healthTier, 1);
      expect(deadWhitelistVcb.healthTier, 0);

      final groups = MagnetSourceResolver.summarizeSourceGroups([
        bareWhitelistNeko,
        deadWhitelistVcb,
        verifiedActive73,
      ]);
      // 必须按 活跃已验证(7³ACG) > 信息缺失纯磁力(喵萌奶茶屋) > 确认死种(VCB-Studio) 排序
      expect(
        groups.map((g) => g.subGroup).toList(),
        ['7³ACG', '喵萌奶茶屋', 'VCB-Studio'],
      );

      final autoLocked = MagnetSourceResolver.pickRecommendedGroup(
        [bareWhitelistNeko, deadWhitelistVcb, verifiedActive73],
        targetEpisode: 1,
      );
      expect(autoLocked, isNotNull);
      expect(autoLocked!.subGroup, '7³ACG');

      // 同 InfoHash 合并测试：DMHY(无做种无体积中文) + Nyaa(日文原名 + 12做种 + 520MB + .torrent)
      final nyaaJpSameHash = MagnetSourceResolver.analyzeCandidate(
        title: '[Nekomoe] Seihantai na Kimi to Boku 正反対な君と僕 - 01 [1080p]',
        link: 'magnet:?xt=urn:btih:aaaa000011112222333344445555666677778888',
        torrentUrl: 'https://nyaa.si/download/2199999.torrent',
        sizeBytes: 520 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 12,
      );
      final fused = MagnetSourceResolver.mergeDuplicateCandidates([
        bareWhitelistNeko,
        nyaaJpSameHash,
      ]);
      expect(fused.length, 1);
      expect(fused.first.subGroup, '喵萌奶茶屋'); // 保留中文白名单标题与字幕组
      expect(fused.first.seeders, 12); // 补齐 Nyaa 真实做种数
      expect(fused.first.sizeBytes, 520 * 1024 * 1024); // 补齐真实体积
      expect(fused.first.hasDirectTorrentUrl, isTrue); // 补齐 .torrent 直链
      expect(fused.first.healthTier, 2); // 跃升为已验证活跃源
    });
  });

  group('V4.3.2 Smart Split Network, Dead-Proxy Fallback, Streaming BT & Explicit Errors', () {
    test('routes Bangumi/online/mikanime.tv directly while proxying Nyaa/DMHY/mikanani.me in smart split mode', () {
      const smartCfg = NetworkProxyConfig(
        mode: NetworkProxyConfig.modeSmart,
        customProxyUrl: 'http://127.0.0.1:7890',
      );
      const directCfg = NetworkProxyConfig(mode: NetworkProxyConfig.modeDirect);
      const customCfg = NetworkProxyConfig(
        mode: NetworkProxyConfig.modeCustom,
        customProxyUrl: 'http://127.0.0.1:7890',
      );

      // 1. 默认智能分流（smart）：本地环回、Bangumi、在线播放站、蜜柑直连镜像一律 DIRECT
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('http://127.0.0.1:8090/stream'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://api.bgm.tv/v0/search/subjects'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://lain.bgm.tv/pic/cover/l/01/02/123.jpg'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://mikanime.tv/RSS/Search?searchstr=test'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://anime.girigirilove.com/search/test'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'DIRECT',
      );

      // 2. 智能分流（smart）：纯海外索引站（nyaa.si / share.dmhy.org / mikanani.me）按需走代理
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://nyaa.si/?page=rss&q=test'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'PROXY 127.0.0.1:12002; DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://share.dmhy.org/topics/rss/rss.xml?keyword=test'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'PROXY 127.0.0.1:12002; DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://mikanani.me/RSS/Search?searchstr=test'),
          configOverride: smartCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'PROXY 127.0.0.1:12002; DIRECT',
      );

      // 3. 纯直连（direct）：全部域名均为 DIRECT
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://nyaa.si/?page=rss&q=test'),
          configOverride: directCfg,
          systemProxyOverride: '127.0.0.1:12002',
        ),
        'DIRECT',
      );

      // 4. 自定义代理（custom）：外网走自定义代理，但 127.0.0.1 依然强制 DIRECT
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('https://api.bgm.tv/v0/subjects'),
          configOverride: customCfg,
        ),
        'PROXY 127.0.0.1:7890; DIRECT',
      );
      expect(
        ProxyHttpClient.resolveProxyDirectiveForUri(
          Uri.parse('http://127.0.0.1:8090/torrents'),
          configOverride: customCfg,
        ),
        'DIRECT',
      );
    });

    test('dead proxy auto-falls back to direct retry for direct-capable hosts and emits fallback notice', () async {
      final prevConfig = ProxyHttpClient.activeConfig;
      final prevNoticeCb = ProxyHttpClient.onFallbackNotice;
      final prevOverride = ProxyHttpClient.debugClientFactoryOverride;

      final attempts = <bool>[];
      final notices = <String>[];

      try {
        await ProxyHttpClient.applyConfig(
          const NetworkProxyConfig(
            mode: NetworkProxyConfig.modeCustom,
            customProxyUrl: 'http://127.0.0.1:19999',
          ),
        );
        ProxyHttpClient.clearFallbackNotice();
        ProxyHttpClient.onFallbackNotice = notices.add;
        ProxyHttpClient.debugClientFactoryOverride = ({
          required bool forceDirect,
          required bool allowBadCertificates,
        }) {
          attempts.add(forceDirect);
          return MockClient((req) async {
            if (!forceDirect) {
              throw const SocketException('VPS proxy dead connection refused');
            }
            return http.Response('{"ok":true}', 200);
          });
        };

        final resp = await ProxyHttpClient.getWithRetry(
          Uri.parse('https://api.bgm.tv/v0/subjects/42'),
          timeout: const Duration(seconds: 2),
        );
        expect(resp.statusCode, 200);
        expect(attempts, [false, true]); // 首次代理失败 -> 自动降级直连重试成功
        expect(notices, contains('代理暂不可用，已自动直连'));
        expect(ProxyHttpClient.lastFallbackNotice, '代理暂不可用，已自动直连');
      } finally {
        ProxyHttpClient.debugClientFactoryOverride = prevOverride;
        ProxyHttpClient.onFallbackNotice = prevNoticeCb;
        await ProxyHttpClient.applyConfig(prevConfig);
      }
    });

    test('prioritizes mikanime.tv direct mirror & single-query Nyaa keyword selection', () {
      final directTemplates = MagnetSourceResolver.resolveMikanTemplates(
        'https://mikanani.me/RSS/Search?searchstr={query}',
        networkMode: NetworkProxyConfig.modeDirect,
      );
      expect(directTemplates, ['https://mikanime.tv/RSS/Search?searchstr={query}']);

      final smartNoProxy = MagnetSourceResolver.resolveMikanTemplates(
        'https://mikanani.me/RSS/Search?searchstr={query}',
        networkMode: NetworkProxyConfig.modeSmart,
        hasAvailableProxy: false,
      );
      expect(smartNoProxy, ['https://mikanime.tv/RSS/Search?searchstr={query}']);

      final smartWithProxy = MagnetSourceResolver.resolveMikanTemplates(
        'https://mikanani.me/RSS/Search?searchstr={query}',
        networkMode: NetworkProxyConfig.modeSmart,
        hasAvailableProxy: true,
      );
      expect(smartWithProxy.first, contains('mikanime.tv'));
      expect(smartWithProxy.last, contains('mikanani.me'));

      // Nyaa 单路精准词：优先日文原名精简主词，无原名回退清洗后中文词
      expect(
        MagnetSourceResolver.selectPrimaryNyaaQuery(
          titleCn: '相反的你和我 第二季',
          originalTitle: '正反対な君と僕 第2期',
        ),
        '正反対な君と僕',
      );
      expect(
        MagnetSourceResolver.selectPrimaryNyaaQuery(
          titleCn: '链锯人 剧场版',
          originalTitle: '',
        ),
        '链锯人',
      );
    });

    test('BT streaming emits fast slot results immediately while hanging slow slot hits hard timeout cleanly', () async {
      final fastMikan = SlotConfig(
        id: 'slot_mikan',
        name: '蜜柑计划 Mikan RSS',
        kind: 'source',
        slotType: 'rss_magnet',
        enabled: true,
        config: const {'url': 'https://mikanime.tv/RSS/Search?searchstr={query}'},
        createdAt: 1,
      );
      final slowNyaa = SlotConfig(
        id: 'slot_nyaa',
        name: 'Nyaa Anime RSS',
        kind: 'source',
        slotType: 'rss_magnet',
        enabled: true,
        config: const {'url': 'https://nyaa.si/?page=rss&q={query}'},
        createdAt: 2,
      );

      final snapshots = <({int count, List<BtSlotPhase> phases, int elapsedMs})>[];
      final sw = Stopwatch()..start();

      final result = await MagnetSourceResolver.searchAcrossSlots(
        slots: [fastMikan, slowNyaa],
        animeTitle: '相反的你和我 第二季',
        originalTitle: '正反対な君と僕',
        slotTimeout: const Duration(milliseconds: 220),
        onIncrementalUpdate: (merged, states) {
          snapshots.add((
            count: merged.length,
            phases: states.map((s) => s.phase).toList(),
            elapsedMs: sw.elapsedMilliseconds,
          ));
        },
        slotQueryOverride: ({
          required SlotConfig slot,
          required String query,
          int? targetEpisode,
          required Duration timeout,
          required List<String> diagnostics,
        }) async {
          if (slot.id == 'slot_mikan') {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            return [
              MagnetSourceResolver.analyzeCandidate(
                title: '[LoliHouse] 相反的你和我 - 01 [WebRip 1080p HEVC-10bit][简繁内封字幕]',
                link: 'magnet:?xt=urn:btih:1111222233334444555566667777888899990000',
                torrentUrl: 'https://mikanime.tv/Download/test.torrent',
                sizeBytes: 510 * 1024 * 1024,
                sourceSlotName: slot.name,
              ),
            ];
          }
          // 模拟挂死不返回的 Nyaa 慢源（远超 220ms 硬超时）
          await Future<void>.delayed(const Duration(seconds: 5));
          return const [];
        },
      );
      sw.stop();

      // 1. 快源在慢源超时前就已经通过 onIncrementalUpdate 立即出结果
      final firstNonEmpty = snapshots.firstWhere((s) => s.count > 0);
      expect(firstNonEmpty.phases, [BtSlotPhase.done, BtSlotPhase.searching]);
      expect(firstNonEmpty.elapsedMs, lessThan(180));

      // 2. 慢源在硬超时后干净结束为 timeout，总耗时不会拖垮到 5 秒
      expect(sw.elapsedMilliseconds, lessThan(1000));
      expect(result.candidates.length, 1);
      expect(result.slotStates.length, 2);
      expect(result.slotStates[0].phase, BtSlotPhase.done);
      expect(result.slotStates[0].compactLabel, 'Mikan 1 ✓');
      expect(result.slotStates[1].phase, BtSlotPhase.timeout);
      expect(result.slotStates[1].compactLabel, contains('Nyaa 超时'));
    });

    test('Bangumi category response throws HttpException on non-200 instead of pretending 0 results', () {
      expect(
        () => BangumiService.parseCategoryResponseOrThrow(
          statusCode: 502,
          bodyBytes: utf8.encode('Bad Gateway'),
          onlyJapanese: true,
        ),
        throwsA(
          isA<HttpException>().having(
            (e) => e.message,
            'message',
            contains('HTTP 502'),
          ),
        ),
      );
      expect(
        () => BangumiService.parseCategoryResponseOrThrow(
          statusCode: 429,
          bodyBytes: utf8.encode('Too Many Requests'),
          onlyJapanese: true,
        ),
        throwsA(
          isA<HttpException>().having(
            (e) => e.message,
            'message',
            contains('HTTP 429'),
          ),
        ),
      );

      final validBody = jsonEncode({
        'total': 1,
        'data': [
          {
            'id': 42,
            'name': 'Steins;Gate',
            'name_cn': '命运石之门',
            'summary': '冈部伦太郎在秋叶原创立未来道具研究所的故事。',
            'date': '2011-04-06',
            'eps': 24,
            'rating': {'score': 8.8, 'total': 20000},
            'meta_tags': ['日本', 'TV', '科幻'],
          },
        ],
      });
      final parsed = BangumiService.parseCategoryResponseOrThrow(
        statusCode: 200,
        bodyBytes: utf8.encode(validBody),
        onlyJapanese: true,
      );
      expect(parsed.total, 1);
      expect(parsed.items.length, 1);
      expect(parsed.items.first.titleCn, '命运石之门');
    });
  });

  group('V4.3.3 Player Palette Dialog, Title Banner & BT Bluray/Standard Priority', () {
    test('classifies Bluray vs Standard cleanly and labels High-Bitrate (>=700MB) & Economy (<180MB)', () {
      final bd4k = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] Frieren [BDRip 2160p HEVC-10bit][简日双语]',
        link: 'magnet:?xt=urn:btih:1000000000000000000000000000000000000001',
        torrentUrl: 'https://mikanime.tv/Download/bd4k.torrent',
        sizeBytes: 1200 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 15,
      );
      final bd1080 = MagnetSourceResolver.analyzeCandidate(
        title: '[7³ACG] 链锯人 - 01 [BDRip 1080p Ma10p][简繁字幕]',
        link: 'magnet:?xt=urn:btih:1000000000000000000000000000000000000002',
        torrentUrl: 'https://mikanime.tv/Download/bd1080.torrent',
        sizeBytes: 820 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 11,
      );
      final webNormal = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 链锯人 - 01 [WebRip 1080p][简日双语]',
        link: 'magnet:?xt=urn:btih:1000000000000000000000000000000000000003',
        torrentUrl: 'https://mikanime.tv/Download/web.torrent',
        sizeBytes: 307 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 22,
      );
      final webEconomy = MagnetSourceResolver.analyzeCandidate(
        title: '[ANi] 链锯人 - 01 [1080P][Baha][WEB-DL][CHT][MP4]',
        link: 'magnet:?xt=urn:btih:1000000000000000000000000000000000000004',
        torrentUrl: 'https://mikanime.tv/Download/econ.torrent',
        sizeBytes: 102 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 18,
      );
      final batchPack = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 链锯人 [01-12 合集][WebRip 1080p HEVC-10bit][简繁内封]',
        link: 'magnet:?xt=urn:btih:1000000000000000000000000000000000000005',
        torrentUrl: 'https://mikanime.tv/Download/batch.torrent',
        sizeBytes: 12 * 402 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 9,
      );

      expect(bd4k.isBlurayClass, isTrue);
      expect(bd4k.clarityBadge().label, '蓝光 · 4K');
      expect(bd4k.isHighBitratePack(), isTrue);

      expect(bd1080.isBlurayClass, isTrue);
      expect(bd1080.clarityBadge().label, '蓝光 · 1080p 10bit');
      expect(bd1080.isHighBitratePack(), isTrue);
      expect(bd1080.formatCompactVolume(), '单集 820 MB');

      expect(webNormal.isStandardClass, isTrue);
      expect(webNormal.isBlurayClass, isFalse);
      expect(webNormal.clarityBadge().label, '普通 · 1080p');
      expect(webNormal.isHighBitratePack(), isFalse);
      expect(webNormal.isEconomyBitrate(), isFalse);
      expect(webNormal.formatCompactVolume(), '单集 307 MB');

      expect(webEconomy.isStandardClass, isTrue);
      expect(webEconomy.isEconomyBitrate(), isTrue);
      expect(webEconomy.clarityBadge().label, '普通 · 1080p 省流');

      expect(batchPack.isBatchPack, isTrue);
      expect(batchPack.formatCompactVolume(), '合集 · 均 402 MB/集');

      final all = [bd4k, bd1080, webNormal, webEconomy, batchPack];
      expect(
        MagnetSourceResolver.filterByCategory(all, 'bluray').map((e) => e.subGroup),
        ['VCB-Studio', '7³ACG'],
      );
      expect(
        MagnetSourceResolver.filterByCategory(all, 'standard').map((e) => e.subGroup),
        ['喵萌奶茶屋', 'ANi', 'LoliHouse'],
      );
      expect(
        MagnetSourceResolver.filterByCategory(all, 'batch').map((e) => e.subGroup),
        ['LoliHouse'],
      );
    });

    test('orders groups accurately by BlurayFirst (with Standard fallback), StandardFirst, FastestSeeders & strictly Verified > Unverified', () {
      // 未验证（待验证）的白名单蓝光源：无做种、无体积、无种子直链
      final unverifiedBd = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 测试番 - 01 [BDRip 1080p Ma10p][简中]',
        link: 'magnet:?xt=urn:btih:2000000000000000000000000000000000000001',
        sizeBytes: 0,
        sourceSlotName: 'DMHY',
      );
      // 已验证活跃蓝光源：11 做种 + 920 MB + 种子直链（高码大包）
      final verifiedBd = MagnetSourceResolver.analyzeCandidate(
        title: '[7³ACG] 测试番 - 01 [BDRip 1080p HEVC-10bit][简繁字幕]',
        link: 'magnet:?xt=urn:btih:2000000000000000000000000000000000000002',
        torrentUrl: 'https://mikanime.tv/Download/73bd.torrent',
        sizeBytes: 920 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 11,
      );
      // 已验证活跃普通源：喵萌奶茶屋 38 做种 + 310 MB
      final verifiedStdNeko = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 测试番 - 01 [WebRip 1080p][简日双语]',
        link: 'magnet:?xt=urn:btih:2000000000000000000000000000000000000003',
        torrentUrl: 'https://mikanime.tv/Download/neko.torrent',
        sizeBytes: 310 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 38,
      );
      // 已验证活跃高做种普通源：ANi 95 做种 + 240 MB
      final fastAni = MagnetSourceResolver.analyzeCandidate(
        title: '[ANi] 测试番 - 01 [1080P][WEB-DL][CHT]',
        link: 'magnet:?xt=urn:btih:2000000000000000000000000000000000000004',
        torrentUrl: 'https://mikanime.tv/Download/ani.torrent',
        sizeBytes: 240 * 1024 * 1024,
        sourceSlotName: 'Nyaa',
        seeders: 95,
      );

      final mix = [unverifiedBd, verifiedBd, verifiedStdNeko, fastAni];

      // 1. 蓝光优先：蓝光置顶，且同为蓝光时已验证(7³ACG) 严格压过待验证(VCB-Studio)
      final bdOrder = MagnetSourceResolver.summarizeSourceGroups(
        mix,
        priority: BtSourcePriority.blurayFirst,
      );
      expect(bdOrder[0].subGroup, '7³ACG');
      expect(bdOrder[1].subGroup, 'VCB-Studio');
      expect(bdOrder[2].subGroup, '喵萌奶茶屋');

      // 2. 无蓝光新番在「蓝光优先」模式下自动回落锁定最优普通源（绝不空白）
      final onlyStandard = [verifiedStdNeko, fastAni];
      final fallbackPick = MagnetSourceResolver.pickRecommendedGroup(
        onlyStandard,
        targetEpisode: 1,
        priority: BtSourcePriority.blurayFirst,
      );
      expect(fallbackPick, isNotNull);
      expect(fallbackPick!.subGroup, '喵萌奶茶屋');

      // 3. 普通优先：普通源置顶（喵萌白名单 > ANi），蓝光排在下方
      final stdOrder = MagnetSourceResolver.summarizeSourceGroups(
        mix,
        priority: BtSourcePriority.standardFirst,
      );
      expect(stdOrder[0].subGroup, '喵萌奶茶屋');
      expect(stdOrder[1].subGroup, 'ANi');
      expect(stdOrder[2].subGroup, '7³ACG');

      // 4. 做种极速：按实时做种数严格降序（95 > 38 > 11 > 未知）
      final seedOrder = MagnetSourceResolver.summarizeSourceGroups(
        mix,
        priority: BtSourcePriority.fastestSeeders,
      );
      expect(
        seedOrder.map((g) => g.subGroup).toList(),
        ['ANi', '喵萌奶茶屋', '7³ACG', 'VCB-Studio'],
      );
    });

    test('persists BtSourcePriority in UserDataStore across restarts', () async {
      final tmp = await Directory.systemTemp.createTemp('arkacg_v433_btpref_');
      try {
        final store1 = await UserDataStore.open(customRootDir: tmp);
        expect(store1.btSourcePriority, BtSourcePriority.balanced);

        await store1.saveBtSourcePriority(BtSourcePriority.blurayFirst);
        expect(store1.btSourcePriority, BtSourcePriority.blurayFirst);

        final store2 = await UserDataStore.open(customRootDir: tmp);
        expect(store2.btSourcePriority, BtSourcePriority.blurayFirst);

        await store2.saveBtSourcePriority(BtSourcePriority.fastestSeeders);
        final store3 = await UserDataStore.open(customRootDir: tmp);
        expect(store3.btSourcePriority, BtSourcePriority.fastestSeeders);
      } finally {
        if (tmp.existsSync()) await tmp.delete(recursive: true);
      }
    });

    testWidgets('PlayerPage shows independent Title Banner and opens visible ThemePalettePanel on top with live sync', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tmp = await tester.runAsync(
        () => Directory.systemTemp.createTemp('arkacg_v433_player_ui_'),
      );
      final db = (await tester.runAsync(
        () => AppDatabase.open(customPath: p.join(tmp!.path, 'test.db')),
      ))!;
      final store = (await tester.runAsync(
        () => UserDataStore.open(
          customRootDir: Directory(p.join(tmp!.path, 'user_data')),
        ),
      ))!;
      final cache = (await tester.runAsync(
        () => TempCacheManager.init(
          customRootPath: p.join(tmp!.path, 'cache'),
          limitGb: 2.0,
        ),
      ))!;
      addTearDown(() async {
        await tester.runAsync(() async {
          await db.close();
          if (tmp != null && tmp.existsSync()) {
            try {
              await tmp.delete(recursive: true);
            } catch (_) {}
          }
        });
      });

      final ctrl = AppController.createForTest(
        db: db,
        userDataStore: store,
        cacheManager: cache,
      );
      final sampleItem = AnimeShowcaseItem(
        work: const Work(
          id: 'bgm_433',
          bangumiId: 433,
          title: '葬送的芙莉莲',
          originalTitle: '葬送のフリーレン',
          description: '勇者一行打倒魔王之后的奇幻旅程。',
          score: '9.1',
          year: 2023,
          categories: ['奇幻', '冒险'],
          airDay: 5,
          airTime: '2023-09-29',
          totalEpisodes: 28,
          featured: true,
          createdAt: 1,
        ),
        releases: const [],
        episodes: const [],
      );

      await tester.pumpWidget(
        ListenableBuilder(
          listenable: ctrl,
          builder: (context, _) {
            return MaterialApp(
              theme: RhodesPalette.buildTheme(
                ctrl.themeConfig,
                isPlayerPage: true,
              ),
              home: PlayerPage(
                controller: ctrl,
                item: sampleItem,
                initialEpisode: 8,
                onBack: () {},
                onOpenRuleManager: () {},
                onShowToast: (_) {},
                onMinimizeWindow: () {},
                onToggleMaximizeWindow: () {},
                onCloseApp: () {},
                isWindowMaximized: false,
              ),
            );
          },
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // 1. 断言独立标题横栏可见，且展示中文主标题、EP.08 与收藏按钮
      final titleBanner = find.byKey(const Key('player_title_banner'));
      expect(titleBanner, findsOneWidget);
      expect(
        find.descendant(of: titleBanner, matching: find.text('葬送的芙莉莲')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: titleBanner, matching: find.text('EP.08')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: titleBanner, matching: find.text('收藏 / 追番')),
        findsOneWidget,
      );

      // 2. 点击播放页顶栏「主题」按钮 -> 断言 ThemePalettePanel 真实渲染在顶层且尺寸完整可见
      final themeBtn = find.byKey(const Key('player_theme_button'));
      expect(themeBtn, findsOneWidget);
      await tester.tap(themeBtn);
      await tester.pumpAndSettle();

      final paletteFinder = find.byKey(const Key('player_theme_palette_panel'));
      expect(paletteFinder, findsOneWidget);
      expect(find.byType(ThemePalettePanel), findsOneWidget);
      final panelRect = tester.getRect(paletteFinder);
      expect(panelRect.width, greaterThanOrEqualTo(320));
      expect(panelRect.height, greaterThanOrEqualTo(200));

      // 3. 在调色盘内切换「深色」基调与强调色「绯红」，断言零延迟实时生效并写入持久化
      await tester.tap(find.text('深色'));
      await tester.pumpAndSettle();
      expect(ctrl.themeConfig.baseMode, AppThemeBaseMode.dark);

      await tester.tap(find.text('绯红'));
      await tester.pumpAndSettle();
      expect(ctrl.themeConfig.accentHex, '#F43F5E');

      // 4. 点击关闭按钮收起调色盘
      await tester.tap(
        find.descendant(
          of: paletteFinder,
          matching: find.byIcon(Icons.close_rounded),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('player_theme_palette_panel')), findsNothing);
    });
  });

  group('V4.3.4 Raw Disc Dump (BDMV/ISO) Guard, Single-Ep Movie & Missing-EP Auto-Fallback', () {
    test('marks 89.70GB BDMV/BDISO/2BD+CD as isRawDiscDump, sinks it under BlurayFirst, and auto-locks playable BDRip (ReinForce)', () {
      final bdmv89g = MagnetSourceResolver.analyzeCandidate(
        title: '[U2-Rip] 超辉夜姬！ [BDMV][2BD+CD][89.70GB]',
        link: 'magnet:?xt=urn:btih:3000000000000000000000000000000000000001',
        torrentUrl: 'https://mikanime.tv/Download/bdmv89.torrent',
        sizeBytes: (89.70 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Nyaa',
        seeders: 45,
      );
      final reinforceBdrip = MagnetSourceResolver.analyzeCandidate(
        title: '[ReinForce] 超辉夜姬！ (BDRip 1920x1080 x264 FLAC)[简中]',
        link: 'magnet:?xt=urn:btih:3000000000000000000000000000000000000002',
        torrentUrl: 'https://mikanime.tv/Download/reinforce.torrent',
        sizeBytes: (4.60 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Mikan',
        seeders: 16,
      );
      final webStandard = MagnetSourceResolver.analyzeCandidate(
        title: '[LoliHouse] 超辉夜姬！ [WebRip 1080p HEVC-10bit][简繁内封]',
        link: 'magnet:?xt=urn:btih:3000000000000000000000000000000000000003',
        torrentUrl: 'https://mikanime.tv/Download/loliweb.torrent',
        sizeBytes: (1.45 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Mikan',
        seeders: 28,
      );
      // 28.90 GB 12集 BDRip 合集（均 2.41 GB/集）必须仍被识别为可播 BDRip，而非原盘目录
      final vcbBatchRip = MagnetSourceResolver.analyzeCandidate(
        title: '[VCB-Studio] 链锯人 [Ma10p_1080p][BDRip][x265_flac]',
        link: 'magnet:?xt=urn:btih:3000000000000000000000000000000000000004',
        torrentUrl: 'https://mikanime.tv/Download/vcb28g.torrent',
        sizeBytes: (28.90 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Mikan',
        seeders: 20,
      );

      expect(bdmv89g.isRawDiscDump, isTrue);
      expect(bdmv89g.clarityBadge(fallbackEpisodeCount: 1).isRawDisc, isTrue);
      expect(
        bdmv89g.clarityBadge(fallbackEpisodeCount: 1).label,
        '原盘目录 · 建议下载',
      );
      expect(bdmv89g.formatCompactVolume(fallbackEpisodeCount: 1), '原盘 89.70 GB');

      expect(reinforceBdrip.isRawDiscDump, isFalse);
      expect(reinforceBdrip.isBlurayClass, isTrue);
      expect(
        reinforceBdrip.formatCompactVolume(fallbackEpisodeCount: 1),
        '单集 4.60 GB',
      );
      expect(
        reinforceBdrip.formatSizeAndBitrate(fallbackEpisodeCount: 1),
        contains('单集/剧场版'),
      );
      expect(vcbBatchRip.isRawDiscDump, isFalse);

      // 蓝光优先排序下：可播 BDRip(ReinForce) 第 1，普通源(LoliHouse) 第 2，BDMV 原盘(U2-Rip) 严格沉底至最后
      final groups = MagnetSourceResolver.summarizeSourceGroups(
        [bdmv89g, reinforceBdrip, webStandard],
        priority: BtSourcePriority.blurayFirst,
        targetEpisode: 1,
        fallbackEpisodeCount: 1,
      );
      expect(
        groups.map((g) => g.subGroup).toList(),
        ['ReinForce', 'LoliHouse', 'U2-Rip'],
      );
      expect(groups.last.isAllRawDiscDump, isTrue);

      // 自动推荐严格跳过原盘目录，锁定 ReinForce
      final autoPick = MagnetSourceResolver.pickRecommendedGroup(
        [bdmv89g, reinforceBdrip, webStandard],
        targetEpisode: 1,
        priority: BtSourcePriority.blurayFirst,
        fallbackEpisodeCount: 1,
      );
      expect(autoPick, isNotNull);
      expect(autoPick!.subGroup, 'ReinForce');

      // 若全列表仅有 BDMV 原盘，绝不自动锁定
      final onlyDiscPick = MagnetSourceResolver.pickRecommendedGroup(
        [bdmv89g],
        targetEpisode: 1,
        priority: BtSourcePriority.blurayFirst,
        fallbackEpisodeCount: 1,
      );
      expect(onlyDiscPick, isNull);
    });

    test('auto-switches away from locked group missing EP.08 to next available group and ranks covering groups on top', () {
      // 当前锁定组 Nix-Raws 仅有 EP.01（缺 EP.08）
      final nixEp01 = MagnetSourceResolver.analyzeCandidate(
        title: '[Nix-Raws] 相反的你和我 - 01 [BDRip 1080p HEVC-10bit][简中]',
        link: 'magnet:?xt=urn:btih:4000000000000000000000000000000000000001',
        torrentUrl: 'https://mikanime.tv/Download/nix01.torrent',
        sizeBytes: 850 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 30,
      );
      // 7³ACG 收录了 EP.08（BDRip）
      final g73Ep08 = MagnetSourceResolver.analyzeCandidate(
        title: '[7³ACG] 相反的你和我 - 08 [BDRip 1080p HEVC-10bit][简繁字幕]',
        link: 'magnet:?xt=urn:btih:4000000000000000000000000000000000000002',
        torrentUrl: 'https://mikanime.tv/Download/73_08.torrent',
        sizeBytes: 760 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 14,
      );
      // 喵萌奶茶屋 也收录了 EP.08（普通 WEB-DL）
      final nekoEp08 = MagnetSourceResolver.analyzeCandidate(
        title: '[喵萌奶茶屋] 相反的你和我 - 08 [WebRip 1080p][简日双语]',
        link: 'magnet:?xt=urn:btih:4000000000000000000000000000000000000003',
        torrentUrl: 'https://mikanime.tv/Download/neko_08.torrent',
        sizeBytes: 340 * 1024 * 1024,
        sourceSlotName: 'Mikan',
        seeders: 40,
      );
      // 原盘目录即使名义上覆盖也不能被自动切过去
      final rawDiscEp08 = MagnetSourceResolver.analyzeCandidate(
        title: '[DiscRip] 相反的你和我 - 08 [BDMV][25GB]',
        link: 'magnet:?xt=urn:btih:4000000000000000000000000000000000000004',
        torrentUrl: 'https://mikanime.tv/Download/raw08.torrent',
        sizeBytes: (25.0 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Nyaa',
        seeders: 50,
      );

      final all = [nixEp01, g73Ep08, nekoEp08, rawDiscEp08];

      // 1. 列表按目标集数 EP.08 排序：包含 EP.08 的 7³ACG / 喵萌奶茶屋 必须排在缺 EP.08 的 Nix-Raws 上方，原盘沉底
      final rankedForEp08 = MagnetSourceResolver.summarizeSourceGroups(
        all,
        priority: BtSourcePriority.blurayFirst,
        targetEpisode: 8,
        fallbackEpisodeCount: 12,
      );
      expect(
        rankedForEp08.map((g) => g.subGroup).toList(),
        ['7³ACG', '喵萌奶茶屋', 'Nix-Raws', 'DiscRip'],
      );
      expect(rankedForEp08[0].coversTargetEpisode, isTrue);
      expect(rankedForEp08[2].coversTargetEpisode, isFalse);
      expect(rankedForEp08[3].isAllRawDiscDump, isTrue);

      // 2. 在「蓝光优先」下，锁定 Nix-Raws 切到 EP.08 -> 自动切至 7³ACG，并上报 autoSwitchedFrom = Nix-Raws
      final switchedBd = MagnetSourceResolver.resolveEpisodeSwitchCandidate(
        allCandidates: all,
        category: 'all',
        targetEpisode: 8,
        priority: BtSourcePriority.blurayFirst,
        fallbackEpisodeCount: 12,
        lockedSubGroup: 'Nix-Raws',
      );
      expect(switchedBd.candidate, isNotNull);
      expect(switchedBd.subGroup, '7³ACG');
      expect(switchedBd.autoSwitchedFrom, 'Nix-Raws');

      // 3. 在「普通优先」下，锁定 Nix-Raws 切到 EP.08 -> 自动切至 喵萌奶茶屋
      final switchedStd = MagnetSourceResolver.resolveEpisodeSwitchCandidate(
        allCandidates: all,
        category: 'all',
        targetEpisode: 8,
        priority: BtSourcePriority.standardFirst,
        fallbackEpisodeCount: 12,
        lockedSubGroup: 'Nix-Raws',
      );
      expect(switchedStd.candidate, isNotNull);
      expect(switchedStd.subGroup, '喵萌奶茶屋');
      expect(switchedStd.autoSwitchedFrom, 'Nix-Raws');
    });

    test('TorrServer selectBestMainVideoFile picks largest .m2ts inside BDMV/STREAM/ skipping menu & audio files', () {
      final bdmvFileStats = <Map<String, dynamic>>[
        {
          'id': 1,
          'path': 'Kaguya_BDMV/DISC1/BDMV/STREAM/00001.m2ts',
          'length': 120 * 1024 * 1024, // 120 MB 菜单/片头（虽含 01 但远小于正片）
        },
        {
          'id': 2,
          'path': 'Kaguya_BDMV/DISC1/BDMV/STREAM/00000.m2ts',
          'length': 28 * 1024 * 1024 * 1024, // 28 GB 主正片
        },
        {
          'id': 3,
          'path': 'Kaguya_BDMV/DISC1/BDMV/STREAM/00002.m2ts',
          'length': 85 * 1024 * 1024, // 85 MB 特典
        },
        {
          'id': 4,
          'path': 'Kaguya_BDMV/CD/01 - Opening Theme.flac',
          'length': 62 * 1024 * 1024,
        },
        {
          'id': 5,
          'path': 'Kaguya_BDMV/DISC1/BDMV/INDEX.BDMV',
          'length': 4096,
        },
      ];

      expect(
        TorrServerManager.isBdmvStreamPath(
          'Kaguya_BDMV/DISC1/BDMV/STREAM/00000.m2ts',
        ),
        isTrue,
      );
      final picked = TorrServerManager.selectBestMainVideoFile(
        bdmvFileStats,
        targetEpisode: 1,
      );
      expect(picked, isNotNull);
      expect(picked!.id, 2);
      expect(picked.fileName, '00000.m2ts');
      expect(picked.length, 28 * 1024 * 1024 * 1024);
    });
  });

  group('V4.3.5 TorrServer Byte CacheSize, .torrent Fallback, Stream Diagnostics & BDRip Refinements', () {
    test('TorrServer settings strictly use byte-unit CacheSize (64 MiB = 67108864) with low PreloadCache=15', () {
      final cfg4g = TorrServerManager.buildDesktopOptimalSettings(cacheLimitGb: 4.0);
      expect(cfg4g['CacheSize'], 67108864);
      expect((cfg4g['CacheSize'] as int), greaterThan(1024 * 1024)); // 绝不是 64 或 128 字节
      expect(cfg4g['PreloadCache'], 15);
      expect(cfg4g['ReaderReadAHead'], 90);
      expect(cfg4g['UseDisk'], isFalse);
      expect((cfg4g['DefaultTrackers'] as String), contains('tracker.opentrackr.org'));

      final cfg2g = TorrServerManager.buildDesktopOptimalSettings(cacheLimitGb: 2.0);
      expect(cfg2g['CacheSize'], 48 * 1024 * 1024);
    });

    test('validates bencode .torrent magic bytes & falls back to enriched magnet without passing external URLs to TorrServer', () {
      expect(
        TorrServerManager.isValidBencodeTorrentBytes(
          utf8.encode('d8:announce35:http://open.acgtracker.com/announcee'),
        ),
        isTrue,
      );
      expect(
        TorrServerManager.isValidBencodeTorrentBytes(
          utf8.encode('<!DOCTYPE html><html>403 Forbidden</html>'),
        ),
        isFalse,
      );

      final fromMikanUrl = TorrServerManager.resolveMagnetFallback(
        magnetOrTorrentLink:
            'https://mikanime.tv/Download/20261218/6ac6a31982d5525bb071530acaf5b1fdd9b75dc5.torrent',
        title: '相反的你和我',
      );
      expect(fromMikanUrl, isNotNull);
      expect(
        fromMikanUrl!,
        startsWith('magnet:?xt=urn:btih:6ac6a31982d5525bb071530acaf5b1fdd9b75dc5'),
      );
      expect(fromMikanUrl, contains('tracker.opentrackr.org'));

      final fromAcgRipNoHash = TorrServerManager.resolveMagnetFallback(
        magnetOrTorrentLink: 'https://acg.rip/t/363134.torrent',
      );
      expect(fromAcgRipNoHash, isNull);
    });

    test('does not misclassify 14.70GB LinRip BDRip as raw disc dump & ranks seeded BDRip above unseeded ACG.RIP', () {
      final linRip14g = MagnetSourceResolver.analyzeCandidate(
        title: '[LinRip] 超辉夜姬！ [BDRip 1080p HEVC FLAC][简繁字幕]',
        link: 'magnet:?xt=urn:btih:5000000000000000000000000000000000000001',
        torrentUrl: 'https://acg.rip/t/363134.torrent',
        sizeBytes: (14.70 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'ACG.RIP',
      );
      final seededBdrip = MagnetSourceResolver.analyzeCandidate(
        title: '[7³ACG] 超辉夜姬！ [BDRip 1080p HEVC-10bit][简繁字幕]',
        link: 'magnet:?xt=urn:btih:5000000000000000000000000000000000000002',
        torrentUrl: 'https://mikanime.tv/Download/20261220/seeded.torrent',
        sizeBytes: (6.20 * 1024 * 1024 * 1024).round(),
        sourceSlotName: 'Mikan',
        seeders: 18,
      );

      expect(linRip14g.isRawDiscDump, isFalse);
      expect(linRip14g.isRawDiscDumpFor(fallbackEpisodeCount: 1), isFalse);
      expect(linRip14g.isBlurayClass, isTrue);

      final ranked = MagnetSourceResolver.summarizeSourceGroups(
        [linRip14g, seededBdrip],
        priority: BtSourcePriority.blurayFirst,
        targetEpisode: 1,
        fallbackEpisodeCount: 1,
      );
      expect(ranked.map((g) => g.subGroup).toList(), ['7³ACG', 'LinRip']);

      const probe = TorrServerStreamProbeResult(
        ok: false,
        streamUrl: 'http://127.0.0.1:18090/stream/test.mkv?link=abc&index=4&play',
        hash: 'abcdef123456',
        fileIndex: 4,
        fileName: 'test.mkv',
        httpStatusCode: 500,
        activePeers: 0,
        totalPeers: 2,
        reasonSummary: '流地址返回 HTTP 500（文件索引 #4 失效）',
      );
      final report = probe.formatDiagnosticReport(
        torrServerRunning: true,
        boundPort: 18090,
        pid: 1234,
        cacheSizeBytes: 67108864,
        mpvRawError: 'Failed to open http://127.0.0.1:18090/stream/test.mkv',
      );
      expect(report, contains('67108864 bytes'));
      expect(report, contains('Hash: abcdef123456'));
      expect(report, contains('File: #4'));
      expect(report, contains('HTTP 500'));
      expect(report, contains('Failed to open'));
    });
  });

  group('V4.4 Minimalist Theme, Profile Focus Align, 60fps Slider & AniList Ranking', () {
    test('uses minimalist neutral theme labels, preset names, and profile defaults with bannerAlignY persistence', () async {
      expect(
        AppThemeBaseMode.values.map((m) => m.label).toList(),
        ['浅色', '深色', '观影深色'],
      );
      expect(
        kThemePresetColors.map((c) => c.name).toList(),
        ['青绿', '天蓝', '樱粉', '翠绿', '绯红', '琥珀', '紫罗兰', '石板灰'],
      );

      // 迁移旧中二默认昵称并保留自定义昵称
      final migrated = UserProfile.fromJson({
        'nickname': '罗德岛博士',
        'signature': '零广告 · 原画直出 · 私人高清动漫终端',
        'bannerAlignY': -0.65,
      });
      expect(migrated.nickname, '默认用户');
      expect(migrated.signature, '高清本地动漫播放器');
      expect(migrated.bannerAlignY, closeTo(-0.65, 0.001));

      final tempRoot = await Directory.systemTemp.createTemp('ark_v44_prof_');
      addTearDown(() => tempRoot.delete(recursive: true));
      final store = await UserDataStore.open(customRootDir: tempRoot);
      await store.updateProfile(
        nickname: '小陈',
        signature: '周末追番中',
        bannerAlignY: 0.45,
      );
      final reloaded = await UserDataStore.open(customRootDir: tempRoot);
      expect(reloaded.profile.nickname, '小陈');
      expect(reloaded.profile.signature, '周末追番中');
      expect(reloaded.profile.bannerAlignY, closeTo(0.45, 0.001));
    });

    test('builds AniList GraphQL ranking queries, parses responses, matches Bangumi CN & caches mapping', () async {
      final now = DateTime(2026, 12, 26);

      // 1. 当下热播总排行 (TRENDING_DESC)
      final trendingReq = AniListService.buildRankingGraphQLRequest(
        category: 'all',
        allSubMode: 'trending',
        now: now,
      );
      final trendingVars = trendingReq['variables'] as Map<String, dynamic>;
      expect(trendingVars['sort'], ['TRENDING_DESC', 'POPULARITY_DESC']);
      expect(trendingReq['query'], contains('countryOfOrigin: "JP"'));

      // 2. 剧场版排行 (format: MOVIE)
      final movieReq = AniListService.buildRankingGraphQLRequest(
        category: 'movie',
        sortMode: 'heat',
        now: now,
      );
      final movieVars = movieReq['variables'] as Map<String, dynamic>;
      expect(movieVars['format'], 'MOVIE');
      expect(movieVars['sort'], ['POPULARITY_DESC', 'TRENDING_DESC']);

      // 3. 响应解析与中文映射匹配
      const sampleJson = '''
      {
        "data": {
          "Page": {
            "media": [
              {
                "id": 205909,
                "idMal": 60001,
                "title": {
                  "native": "葬送のフリーレン 第2期",
                  "romaji": "Sousou no Frieren 2nd Season",
                  "english": "Frieren: Beyond Journey's End Season 2"
                },
                "format": "TV",
                "episodes": 12,
                "season": "FALL",
                "seasonYear": 2026,
                "startDate": {"year": 2026, "month": 10, "day": 2},
                "averageScore": 89,
                "popularity": 128000,
                "trending": 450,
                "genres": ["Adventure", "Fantasy", "Drama"],
                "description": "Journey continues.<br>Second season.",
                "coverImage": {"extraLarge": "https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/bx205909.jpg"},
                "bannerImage": "https://s4.anilist.co/file/anilistcdn/media/anime/banner/205909.jpg"
              }
            ]
          }
        }
      }
      ''';

      final parsed = AniListService.parseGraphQLRankingJson(
        sampleJson,
        categoryTag: 'all',
      );
      expect(parsed.length, 1);
      expect(parsed.first.anilistId, 205909);
      expect(parsed.first.scoreTenScale, '8.9');

      final matched = AniListService.matchBestBangumiCandidate(
        parsed.first,
        const [
          RemoteAnimeEntry(
            id: 'bgm_999999',
            bangumiId: 999999,
            titleCn: '无关番剧',
            titleOriginal: 'まったく別のアニメ',
            description: 'other',
            score: '6.0',
            year: 2015,
            airDay: 1,
            airTime: '2015-01-01',
            posterUrl: '',
            totalEpisodes: 12,
            categories: ['all'],
          ),
          RemoteAnimeEntry(
            id: 'bgm_512345',
            bangumiId: 512345,
            titleCn: '葬送的芙莉莲 第二季',
            titleOriginal: '葬送のフリーレン 第2期',
            description: '芙莉莲继续踏上前往灵魂眠地之旅。',
            score: '8.8',
            year: 2026,
            airDay: 5,
            airTime: '2026-10-02',
            posterUrl: 'https://lain.bgm.tv/pic/cover/l/test.jpg',
            totalEpisodes: 12,
            categories: ['all'],
          ),
        ],
      );
      expect(matched, isNotNull);
      expect(matched!.bangumiId, 512345);

      // 4. 中文映射磁盘持久化往返
      final cacheDir = await Directory.systemTemp.createTemp('ark_v44_ani_');
      addTearDown(() => cacheDir.delete(recursive: true));
      final cm = await TempCacheManager.init(
        customRootPath: cacheDir.path,
        limitGb: 2.0,
      );
      final svc1 = AniListService(cacheManager: cm);
      svc1.putCnMapping(
        AniListCnMapping(
          anilistId: 205909,
          bangumiId: 512345,
          titleCn: '葬送的芙莉莲 第二季',
          summary: '芙莉莲继续踏上旅程。',
          airDate: '2026-10-02',
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await svc1.saveCnMappingCache();

      final svc2 = AniListService(cacheManager: cm);
      await svc2.loadCnMappingCache();
      final mappedList = svc2.applyCnMappings(parsed);
      expect(mappedList.first.titleCn, '葬送的芙莉莲 第二季');
      expect(mappedList.first.bangumiId, 512345);
      expect(mappedList.first.categories, contains('冒险'));
      expect(mappedList.first.categories, contains('奇幻'));
    });

    test('supports Bangumi eraFilter (recent3/recent10) and persists ranking source preferences', () {
      final now = DateTime(2026, 12, 26);
      final p3 = BangumiService.buildSearchRankingPayload(
        category: 'all',
        now: now,
        sortMode: 'rank',
        eraFilter: 'recent3',
      );
      final f3 = p3['filter'] as Map<String, dynamic>;
      expect(f3['air_date'], contains('>=2023-01-01'));
      expect(f3['rank'], ['>0']);

      final s = const AppSettings().copyWith(
        rankingSource: 'bangumi',
        anilistAllSubMode: 'popularity',
        bangumiEraFilter: 'recent10',
      );
      final restored = AppSettings.fromJson(
        Map<String, dynamic>.from(s.toJson()),
      );
      expect(restored.rankingSource, 'bangumi');
      expect(restored.anilistAllSubMode, 'popularity');
      expect(restored.bangumiEraFilter, 'recent10');
    });

    testWidgets('ThemePalettePanel hue slider updates local preview during drag and commits accent ONCE on release', (tester) async {
      final committed = <Color>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: RhodesPalette.buildTheme(AppThemeConfig.defaultConfig),
          home: Scaffold(
            body: Center(
              child: ThemePalettePanel(
                config: AppThemeConfig.defaultConfig,
                onChangeBaseMode: (_) {},
                onChangeAccentColor: committed.add,
                onReset: () {},
                onClose: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sliderFinder = find.byType(Slider);
      expect(sliderFinder, findsOneWidget);
      final rect = tester.getRect(sliderFinder);

      // 模拟持续横向拖动色相滑块：拖动过程中绝不触发全站回调，仅松手瞬间提交 1 次
      final gesture = await tester.startGesture(
        Offset(rect.left + rect.width * 0.2, rect.center.dy),
      );
      await tester.pump();
      await gesture.moveTo(Offset(rect.left + rect.width * 0.5, rect.center.dy));
      await tester.pump();
      await gesture.moveTo(Offset(rect.left + rect.width * 0.8, rect.center.dy));
      await tester.pump();
      expect(
        committed,
        isEmpty,
        reason: 'Dragging hue slider must NOT trigger global theme commit per frame',
      );

      await gesture.up();
      await tester.pumpAndSettle();
      expect(
        committed.length,
        1,
        reason: 'Releasing hue slider must commit accent color exactly once',
      );
    });
  });

  group('V4.4.1 Bangumi Recent-3Y Default, 15m Ranking Cache, AniList Released Filter & CN Summary Sanitizer', () {
    test('defaults to Bangumi recent3, migrates legacy V4.4.0 default, and preserves explicit user choice', () {
      const defaults = AppSettings();
      expect(defaults.rankingSource, 'bangumi');
      expect(defaults.bangumiEraFilter, 'recent3');

      // 旧 V4.4.0 JSON（无 rankingPrefsVersion）自动迁移至 Bangumi + 近 3 年
      final migrated = AppSettings.fromJson({
        'rankingSource': 'anilist',
        'bangumiEraFilter': 'all',
      });
      expect(migrated.rankingSource, 'bangumi');
      expect(migrated.bangumiEraFilter, 'recent3');

      // 用户在 V4.4.1 显式切回 AniList + 全历史时持久化保留
      final explicit = defaults.copyWith(
        rankingSource: 'anilist',
        bangumiEraFilter: 'all',
      );
      final restored = AppSettings.fromJson(
        Map<String, dynamic>.from(explicit.toJson()),
      );
      expect(restored.rankingSource, 'anilist');
      expect(restored.bangumiEraFilter, 'all');
    });

    test('AniList GraphQL query enforces status_in [RELEASING, FINISHED] and parser strips NOT_YET_RELEASED', () {
      final req = AniListService.buildRankingGraphQLRequest(
        category: 'all',
        allSubMode: 'trending',
      );
      expect(req['query'], contains('status_in: [RELEASING, FINISHED]'));

      const payload = '''
      {
        "data": {
          "Page": {
            "media": [
              {
                "id": 900001,
                "status": "NOT_YET_RELEASED",
                "title": {"native": "未来2027未播占位番", "romaji": "Future 2027"},
                "format": "TV",
                "seasonYear": 2027,
                "averageScore": 0
              },
              {
                "id": 21,
                "status": "RELEASING",
                "title": {"native": "ONE PIECE", "romaji": "ONE PIECE", "english": "ONE PIECE"},
                "format": "TV",
                "seasonYear": 1999,
                "averageScore": 88,
                "description": "Gold Roger was known as the Pirate King, the strongest and most infamous being to have sailed the Grand Line."
              }
            ]
          }
        }
      }
      ''';

      final parsed = AniListService.parseGraphQLRankingJson(payload);
      expect(parsed.length, 1);
      expect(parsed.first.anilistId, 21);

      // ONE PIECE 命中内置中文兜底，绝不裸露英文简介
      final remote = parsed.first.toRemoteAnimeEntry();
      expect(remote.titleCn, '航海王');
      expect(remote.bangumiId, 975);
      expect(remote.description, contains('海贼王'));
      expect(remote.description, isNot(contains('Gold Roger')));
    });

    test('sanitizeChineseSummary blocks raw English & pure Japanese summaries while keeping clean Chinese', () {
      // 1. 纯英文简介直接拦截
      expect(
        sanitizeChineseSummary(
          'Gold Roger was known as the Pirate King, the strongest and most infamous being to have sailed the Grand Line.',
        ),
        isEmpty,
      );

      // 2. 纯日文简介（高假名占比）直接拦截
      expect(
        sanitizeChineseSummary(
          '幕末の時代、美しい少女・紗都子はある日謎の殺し屋に命を狙われてしまい、生き延びるために結婚を申し込む。',
        ),
        isEmpty,
      );

      // 3. 夹带 [简介原文] 的 Bangumi 简介自动剥离后半日文原文
      expect(
        sanitizeChineseSummary(
          '少女为了在乱世中生存下去，与冷酷杀手展开了一段危险的契约婚姻。\n[简介原文]\n幕末の時代、美しい少女はある日謎の殺し屋に命を狙われる。',
        ),
        '少女为了在乱世中生存下去，与冷酷杀手展开了一段危险的契约婚姻。',
      );

      // 4. 含少量英文专名的正常中文简介正常保留
      expect(
        sanitizeChineseSummary('《ONE PIECE》讲述了路飞与伙伴们在伟大航路追寻梦想的冒险故事。'),
        '《ONE PIECE》讲述了路飞与伙伴们在伟大航路追寻梦想的冒险故事。',
      );
    });

    test('AniList fallback query builder strips season suffixes and 15-min ranking cache hits instantly', () async {
      const sample = AniListMediaEntry(
        anilistId: 213805,
        titleNative: 'ブラッククローバー 第2期',
        titleRomaji: 'Black Clover 2nd Season',
        titleEnglish: 'Black Clover Season 2',
        seasonYear: 2026,
      );
      final queries = AniListService.buildFallbackBangumiQueries(sample);
      expect(queries, contains('ブラッククローバー 第2期'));
      expect(queries, contains('ブラッククローバー'));
      expect(queries, contains('Black Clover'));

      // 15 分钟内存与磁盘双缓存命中验证
      final tempDir = await Directory.systemTemp.createTemp('ark_v441_cache_');
      addTearDown(() => tempDir.delete(recursive: true));
      final cm = await TempCacheManager.init(
        customRootPath: tempDir.path,
        limitGb: 2.0,
      );
      final db = await AppDatabase.open(customPath: p.join(tempDir.path, 't.db'));
      addTearDown(() => db.close());
      final store = await UserDataStore.open(
        customRootDir: Directory(p.join(tempDir.path, 'user')),
      );
      final ctrl = AppController.createForTest(
        db: db,
        userDataStore: store,
        cacheManager: cm,
      );

      final now = DateTime(2026, 12, 26, 22, 0);
      final dummyWork = Work(
        id: 'bgm_1001',
        bangumiId: 1001,
        title: '现代测试新番',
        originalTitle: 'テストアニメ',
        description: '一部2026年热门动画。',
        score: '8.5',
        year: 2026,
        categories: const ['all'],
        airDay: 1,
        airTime: '2026-10-01',
        posterUrl: '',
        bannerUrl: '',
        totalEpisodes: 12,
        featured: false,
        createdAt: now.millisecondsSinceEpoch,
      );
      ctrl.seedRankingBucketForTest(
        'all',
        [
          AnimeShowcaseItem(
            work: dummyWork,
            releases: const [],
            episodes: const [],
          ),
        ],
        source: 'bangumi',
        fetchedAt: now,
      );

      expect(
        ctrl.isRankingBucketFresh('bgm_heat_recent3_all', now: now.add(const Duration(minutes: 10))),
        isTrue,
      );
      expect(
        ctrl.isRankingBucketFresh('bgm_heat_recent3_all', now: now.add(const Duration(minutes: 16))),
        isFalse,
      );
      expect(ctrl.rankingForTab('all').first.work.title, '现代测试新番');
    });
  });

  group('V4.4.2 AppMotion Snappy Spec, KeepAlive Tab Stack & Deferred Detail Load', () {
    test('enforces AppMotion snappy curve, 3-tier durations, and 900px list prewarm extent', () {
      expect(AppMotion.snappyCurve, const Cubic(0.16, 1.0, 0.3, 1.0));
      expect(AppMotion.micro.inMilliseconds, inInclusiveRange(90, 120));
      expect(AppMotion.tabSwitch.inMilliseconds, inInclusiveRange(140, 160));
      expect(AppMotion.pageEnter.inMilliseconds, inInclusiveRange(180, 200));
      expect(AppMotion.pageExit.inMilliseconds, inInclusiveRange(130, 150));
      expect(AppMotion.deferHeavyLoad.inMilliseconds, 160);
      expect(AppMotion.listCacheExtent, greaterThanOrEqualTo(900.0));
    });

    testWidgets('KeepAliveMotionPage builds lazily, preserves state across tab switches, and disables inactive TickerMode', (tester) async {
      int pageBInitCount = 0;
      String activeTab = 'a';
      final visited = <String>{'a'};
      late StateSetter outerSetState;

      Widget buildHarness() {
        return MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    KeepAliveMotionPage(
                      key: const ValueKey('slot_a'),
                      active: activeTab == 'a',
                      hasVisited: visited.contains('a'),
                      builder: (_) => const Center(child: Text('PAGE_A')),
                    ),
                    KeepAliveMotionPage(
                      key: const ValueKey('slot_b'),
                      active: activeTab == 'b',
                      hasVisited: visited.contains('b'),
                      builder: (_) => _StatefulCounterProbe(
                        key: const ValueKey('probe_b'),
                        onInit: () => pageBInitCount++,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      }

      await tester.pumpWidget(buildHarness());
      await tester.pumpAndSettle();

      // 1. 首次未访问 Page B 时，绝对不构建
      expect(pageBInitCount, 0);
      expect(find.byKey(const ValueKey('probe_b')), findsNothing);

      // 2. 首次切到 Page B -> 构建 1 次并交互递增状态
      outerSetState(() {
        visited.add('b');
        activeTab = 'b';
      });
      await tester.pumpAndSettle();
      expect(pageBInitCount, 1);
      await tester.tap(find.byKey(const ValueKey('probe_b_btn')));
      await tester.pump();
      expect(find.text('COUNT=1'), findsOneWidget);

      // 3. 切回 Page A -> Page B 保持挂载在 Offstage 且 TickerMode=false，绝不销毁
      outerSetState(() => activeTab = 'a');
      await tester.pumpAndSettle();
      final tickerModeB = tester.widget<TickerMode>(
        find.descendant(
          of: find.byKey(const ValueKey('slot_b'), skipOffstage: false),
          matching: find.byType(TickerMode, skipOffstage: false),
          skipOffstage: false,
        ),
      );
      expect(tickerModeB.enabled, isFalse);

      // 4. 再次切回 Page B -> 零重新初始化、状态完整保留、TickerMode=true
      outerSetState(() => activeTab = 'b');
      await tester.pumpAndSettle();
      expect(pageBInitCount, 1);
      expect(find.text('COUNT=1'), findsOneWidget);
      final tickerModeBActive = tester.widget<TickerMode>(
        find.descendant(
          of: find.byKey(const ValueKey('slot_b')),
          matching: find.byType(TickerMode),
        ),
      );
      expect(tickerModeBActive.enabled, isTrue);
    });

    testWidgets('AnimeDetailPage renders first-frame title, score, and play CTA immediately without blocking on secondary fetches', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late Directory tempDir;
      late AppDatabase db;
      late AppController ctrl;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('ark_v442_det_');
        final cm = await TempCacheManager.init(
          customRootPath: tempDir.path,
          limitGb: 2.0,
        );
        db = await AppDatabase.open(customPath: p.join(tempDir.path, 'd.db'));
        final store = await UserDataStore.open(
          customRootDir: Directory(p.join(tempDir.path, 'user')),
        );
        ctrl = AppController.createForTest(
          db: db,
          userDataStore: store,
          cacheManager: cm,
        );
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await db.close();
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      final item = AnimeShowcaseItem(
        work: const Work(
          id: 'local_v442_demo',
          title: '秒开测试动画',
          originalTitle: 'Fast Open Anime',
          description: '验证首帧零阻塞立即渲染核心信息。',
          score: '8.7',
          year: 2026,
          categories: ['all', '奇幻'],
          airDay: 1,
          airTime: '2026-10-01',
          posterUrl: '',
          bannerUrl: '',
          totalEpisodes: 12,
          featured: false,
          createdAt: 0,
        ),
        releases: const [],
        episodes: const [],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: RhodesPalette.buildTheme(AppThemeConfig.defaultConfig),
          home: AnimeDetailPage(
            controller: ctrl,
            item: item,
            onBack: () {},
            onStartPlay: (_, {episode}) {},
            onOpenRelatedDetail: (_) {},
            onShowToast: (_) {},
            onMinimizeWindow: () {},
            onToggleMaximizeWindow: () {},
            onCloseApp: () {},
            isWindowMaximized: false,
          ),
        ),
      );

      // 首帧即可见顶栏与 Hero 大标题、评分与立即观看按钮（无需等待 160ms 错峰任务或网络完成）
      expect(find.text('秒开测试动画'), findsWidgets);
      expect(find.textContaining('8.7'), findsWidgets);
      expect(find.textContaining('立即观看'), findsOneWidget);

      // 在 160ms 错峰任务触发前立即退出详情页，验证 Timer 被干净取消无挂起泄漏
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('V4.4.3 Full Audit Anti-Regression Verification', () {
    testWidgets('SearchPage releases focus when KeepAliveMotionPage goes Offstage and re-focuses on re-entry', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late Directory tempDir;
      late AppDatabase db;
      late AppController ctrl;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('ark_v443_search_');
        final cm = await TempCacheManager.init(
          customRootPath: tempDir.path,
          limitGb: 2.0,
        );
        db = await AppDatabase.open(customPath: p.join(tempDir.path, 's.db'));
        final store = await UserDataStore.open(
          customRootDir: Directory(p.join(tempDir.path, 'user')),
        );
        ctrl = AppController.createForTest(
          db: db,
          userDataStore: store,
          cacheManager: cm,
        );
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await ctrl.shutdownCleanly();
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      bool searchActive = true;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          theme: RhodesPalette.buildTheme(AppThemeConfig.defaultConfig),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return KeepAliveMotionPage(
                  key: const ValueKey('ka_search'),
                  active: searchActive,
                  hasVisited: true,
                  builder: (_) => SearchPage(
                    controller: ctrl,
                    isActive: searchActive,
                    onBack: () {},
                    onGoCategory: () {},
                    onOpenPlayer: (_) {},
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 首次进入搜索页自动聚焦输入框
      final fieldFinder = find.byType(TextField);
      expect(fieldFinder, findsOneWidget);
      expect(tester.widget<TextField>(fieldFinder).focusNode?.hasFocus, isTrue);

      // 2. 切走至后台 Offstage -> 立即释放焦点且 ExcludeFocus 启用，防止隐藏输入框劫持按键
      outerSetState(() => searchActive = false);
      await tester.pumpAndSettle();
      final offstageField = find.byType(TextField, skipOffstage: false);
      expect(
        tester.widget<TextField>(offstageField).focusNode?.hasFocus,
        isFalse,
      );
      final excludeFocus = tester.widget<ExcludeFocus>(
        find.descendant(
          of: find.byKey(const ValueKey('ka_search'), skipOffstage: false),
          matching: find.byType(ExcludeFocus, skipOffstage: false),
          skipOffstage: false,
        ),
      );
      expect(excludeFocus.excluding, isTrue);

      // 3. 第二次切回搜索页 -> 自动重新聚焦
      outerSetState(() => searchActive = true);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(fieldFinder).focusNode?.hasFocus, isTrue);
    });

    testWidgets('MainShell keeps RankingSection mounted at scroll y=0 so topbar 排行 jump works reliably', (tester) async {
      tester.view.physicalSize = const Size(1440, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late Directory tempDir;
      late AppDatabase db;
      late AppController ctrl;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('ark_v443_shell_');
        final cm = await TempCacheManager.init(
          customRootPath: tempDir.path,
          limitGb: 2.0,
        );
        db = await AppDatabase.open(customPath: p.join(tempDir.path, 'm.db'));
        final store = await UserDataStore.open(
          customRootDir: Directory(p.join(tempDir.path, 'user')),
        );
        ctrl = AppController.createForTest(
          db: db,
          userDataStore: store,
          cacheManager: cm,
        );
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await ctrl.shutdownCleanly();
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: RhodesPalette.buildTheme(AppThemeConfig.defaultConfig),
          home: MainShell(controller: ctrl),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));

      // 1. 位于顶部 y = 0 时，RankingSection 必须保持挂载（不能被 SliverList.list 卸载导致无法跳转）
      expect(find.byType(RankingSection), findsOneWidget);

      // 2. 点击顶栏「排行」按钮 -> 滚动位置必须向下移动（彻底修复点击无反应回归）
      final feedView = find.byKey(const ValueKey('page_feed'));
      final scrollCtrl =
          tester.widget<CustomScrollView>(feedView).controller!;
      expect(scrollCtrl.offset, 0.0);

      await tester.tap(find.text('排行').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(scrollCtrl.offset, greaterThan(200.0));
    });

    testWidgets('closing overlay IgnorePointer lets clicks pass through immediately during 140ms exit fade', (tester) async {
      bool overlayOpen = true;
      int underTapCount = 0;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: ElevatedButton(
                        key: const ValueKey('under_btn'),
                        onPressed: () => underTapCount++,
                        child: const Text('UNDER'),
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        ignoring: !overlayOpen,
                        child: AnimatedSwitcher(
                          duration: AppMotion.pageEnter,
                          reverseDuration: AppMotion.pageExit,
                          child: overlayOpen
                              ? Container(
                                  key: const ValueKey('ov_open'),
                                  color: Colors.black45,
                                )
                              : const SizedBox.shrink(
                                  key: ValueKey('ov_closed'),
                                ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 开始关闭浮层，只推进 40ms（仍在 140ms 退场淡出中途）
      outerSetState(() => overlayOpen = false);
      await tester.pump(const Duration(milliseconds: 40));

      // 退场中途点击底层按钮必须立即生效，不被淡出层吞掉
      await tester.tap(find.byKey(const ValueKey('under_btn')));
      await tester.pump();
      expect(underTapCount, 1);

      await tester.pumpAndSettle();
    });

    test('AppController.shutdownCleanly is idempotent when invoked twice', () async {
      final tempDir = await Directory.systemTemp.createTemp('ark_v443_shut_');
      addTearDown(() => tempDir.delete(recursive: true));
      final cm = await TempCacheManager.init(
        customRootPath: tempDir.path,
        limitGb: 2.0,
      );
      final db = await AppDatabase.open(customPath: p.join(tempDir.path, 'c.db'));
      final store = await UserDataStore.open(
        customRootDir: Directory(p.join(tempDir.path, 'user')),
      );
      final ctrl = AppController.createForTest(
        db: db,
        userDataStore: store,
        cacheManager: cm,
      );

      await ctrl.shutdownCleanly();
      // 重复调用不得抛出 themeConfigNotifier 二次 dispose 异常
      await expectLater(ctrl.shutdownCleanly(), completes);
    });
  });

  group('V4.5 Mobile Phone Adaptation (390x844 Zero-Overflow & Touch HUD)', () {
    test('PlayerHudController.toggleTouchVisibility toggles HUD cleanly during playback', () {
      final hud = PlayerHudController();
      addTearDown(hud.dispose);

      hud.updatePlaybackState(isRealMedia: true, isPlaying: true);
      expect(hud.effectiveHudVisible, isTrue);

      // 播放中触屏单击隐藏
      hud.toggleTouchVisibility();
      expect(hud.effectiveHudVisible, isFalse);

      // 再次单击唤起
      hud.toggleTouchVisibility();
      expect(hud.effectiveHudVisible, isTrue);
    });

    testWidgets('MainShell renders 390x844 mobile bottom nav & tabs with zero RenderFlex overflow', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late Directory tempDir;
      late AppDatabase db;
      late AppController ctrl;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('ark_v45_mob_shell_');
        final cm = await TempCacheManager.init(
          customRootPath: tempDir.path,
          limitGb: 2.0,
        );
        db = await AppDatabase.open(customPath: p.join(tempDir.path, 'ms.db'));
        final store = await UserDataStore.open(
          customRootDir: Directory(p.join(tempDir.path, 'user')),
        );
        ctrl = AppController.createForTest(
          db: db,
          userDataStore: store,
          cacheManager: cm,
        );
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await ctrl.shutdownCleanly();
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      ProxyHttpClient.debugClientFactoryOverride = ({
        required bool forceDirect,
        required bool allowBadCertificates,
      }) =>
          MockClient((_) async => http.Response('{"data":[],"total":0}', 200));
      addTearDown(() => ProxyHttpClient.debugClientFactoryOverride = null);

      await tester.pumpWidget(
        MaterialApp(
          theme: RhodesPalette.buildTheme(AppThemeConfig.defaultConfig),
          home: MainShell(controller: ctrl),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));

      // 手机端安全区顶栏 + 底部 5 Tab 均正常显示且无 RenderFlex 溢出
      expect(find.text('ArkACG'), findsOneWidget);
      expect(find.text('首页'), findsWidgets);
      expect(find.text('更新表'), findsWidgets);
      expect(find.text('排行'), findsWidgets);
      expect(find.text('分类'), findsWidgets);
      expect(find.text('我的'), findsWidgets);
      expect(tester.takeException(), isNull);

      // 点击切换至「我的」与「分类」均无溢出
      await tester.tap(find.text('我的').last);
      await tester.pump(const Duration(milliseconds: 180));
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('分类').last);
      await tester.pump(const Duration(milliseconds: 180));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('AnimeDetailPage & PlayerPage render 390x844 phone portrait cleanly with zero overflow', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late Directory tempDir;
      late AppDatabase db;
      late AppController ctrl;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('ark_v45_mob_play_');
        final cm = await TempCacheManager.init(
          customRootPath: tempDir.path,
          limitGb: 2.0,
        );
        db = await AppDatabase.open(customPath: p.join(tempDir.path, 'mp.db'));
        final store = await UserDataStore.open(
          customRootDir: Directory(p.join(tempDir.path, 'user')),
        );
        ctrl = AppController.createForTest(
          db: db,
          userDataStore: store,
          cacheManager: cm,
        );
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await ctrl.shutdownCleanly();
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      final item = AnimeShowcaseItem(
        work: const Work(
          id: 'local_v45_phone',
          title: '手机端适配测试番剧超长标题测试不溢出',
          originalTitle: 'Mobile Test Anime',
          description: '验证手机竖屏 390x844 下详情页与播放页全链路零溢出。',
          score: '8.9',
          year: 2026,
          categories: ['all', '奇幻', '冒险'],
          airDay: 1,
          airTime: '2026-10-01',
          posterUrl: '',
          bannerUrl: '',
          totalEpisodes: 12,
          featured: false,
          createdAt: 0,
        ),
        releases: const [],
        episodes: const [],
      );

      // 1. 手机端详情页零溢出
      await tester.pumpWidget(
        MaterialApp(
          theme: RhodesPalette.buildTheme(AppThemeConfig.defaultConfig),
          home: AnimeDetailPage(
            controller: ctrl,
            item: item,
            onBack: () {},
            onStartPlay: (_, {episode}) {},
            onOpenRelatedDetail: (_) {},
            onShowToast: (_) {},
            onMinimizeWindow: () {},
            onToggleMaximizeWindow: () {},
            onCloseApp: () {},
            isWindowMaximized: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.textContaining('立即观看'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. 手机端播放页（上方全宽 16:9 + 下方标题条 + 选集 + 片源切换）零溢出
      await tester.pumpWidget(
        MaterialApp(
          theme: RhodesPalette.buildTheme(
            AppThemeConfig.defaultConfig,
            isPlayerPage: true,
          ),
          home: PlayerPage(
            controller: ctrl,
            item: item,
            onBack: () {},
            onOpenRuleManager: () {},
            onShowToast: (_) {},
            onMinimizeWindow: () {},
            onToggleMaximizeWindow: () {},
            onCloseApp: () {},
            isWindowMaximized: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const Key('player_title_banner')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}

class _StatefulCounterProbe extends StatefulWidget {
  const _StatefulCounterProbe({super.key, required this.onInit});
  final VoidCallback onInit;

  @override
  State<_StatefulCounterProbe> createState() => _StatefulCounterProbeState();
}

class _StatefulCounterProbeState extends State<_StatefulCounterProbe> {
  int _count = 0;

  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ElevatedButton(
        key: const ValueKey('probe_b_btn'),
        onPressed: () => setState(() => _count++),
        child: Text('COUNT=$_count'),
      ),
    );
  }
}
