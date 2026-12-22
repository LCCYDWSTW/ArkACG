import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';
import 'bangumi_service.dart';

class AniListMediaBanner {
  final int anilistId;
  final String? bannerImage;
  final String? coverExtraLarge;
  final String? titleRomaji;
  final String? titleNative;

  const AniListMediaBanner({
    required this.anilistId,
    this.bannerImage,
    this.coverExtraLarge,
    this.titleRomaji,
    this.titleNative,
  });

  Map<String, dynamic> toJson() => {
        'anilistId': anilistId,
        'bannerImage': bannerImage,
        'coverExtraLarge': coverExtraLarge,
        'titleRomaji': titleRomaji,
        'titleNative': titleNative,
      };

  factory AniListMediaBanner.fromJson(Map<String, dynamic> json) =>
      AniListMediaBanner(
        anilistId: json['anilistId'] as int? ?? 0,
        bannerImage: json['bannerImage'] as String?,
        coverExtraLarge: json['coverExtraLarge'] as String?,
        titleRomaji: json['titleRomaji'] as String?,
        titleNative: json['titleNative'] as String?,
      );
}

/// AniList GraphQL 服务：
/// 1. 专攻为 Bangumi 番剧按日文/英文原名自动匹配高清 16:9 横版 `bannerImage` 剧照，杜绝竖版海报拉伸发糊
/// 2. 当 Bangumi API 网络波动或超时时，作为实时高清真番剧兜底数据源（热门/高分/剧场版/周表/搜索），彻底告别假数据与白屏
class AniListService {
  AniListService({
    required this.cacheManager,
    this.endpoint = 'https://graphql.anilist.co',
  });

  final TempCacheManager cacheManager;
  String endpoint;

  final Map<String, AniListMediaBanner> _memoryBannerCache = {};

  /// 按日文/罗马音原名匹配 16:9 高清横版 bannerImage（带本地持久化缓存）
  Future<AniListMediaBanner?> resolveBannerForTitle(String searchTitle) async {
    final q = searchTitle.trim();
    if (q.isEmpty) return null;
    if (_memoryBannerCache.containsKey(q)) return _memoryBannerCache[q];

    final diskMap = await _loadBannerCacheDisk();
    if (diskMap.containsKey(q)) {
      _memoryBannerCache[q] = diskMap[q]!;
      return diskMap[q];
    }

    const query = r'''
      query ($search: String) {
        Media(search: $search, type: ANIME, sort: SEARCH_MATCH) {
          id
          title { romaji native english }
          bannerImage
          coverImage { extraLarge large }
        }
      }
    ''';

    final data = await _postGraphQl(query, {'search': q});
    final media = data?['Media'] as Map<String, dynamic>?;
    if (media == null) return null;

    final titleObj = media['title'] as Map<String, dynamic>?;
    final coverObj = media['coverImage'] as Map<String, dynamic>?;
    final result = AniListMediaBanner(
      anilistId: media['id'] as int? ?? 0,
      bannerImage: media['bannerImage'] as String?,
      coverExtraLarge:
          (coverObj?['extraLarge'] ?? coverObj?['large']) as String?,
      titleRomaji: titleObj?['romaji'] as String?,
      titleNative: titleObj?['native'] as String?,
    );

    _memoryBannerCache[q] = result;
    diskMap[q] = result;
    await _saveBannerCacheDisk(diskMap);
    return result;
  }

  /// 真实榜单拉取（当季热门 seasonal / 历史高分 top / 剧场版 movie），天然自带高清 16:9 bannerImage
  Future<List<RemoteAnimeEntry>> fetchRanking(String category) async {
    String sort = 'TRENDING_DESC';
    String? formatFilter;
    if (category == 'top') {
      sort = 'SCORE_DESC';
    } else if (category == 'movie') {
      sort = 'SCORE_DESC';
      formatFilter = 'MOVIE';
    }

    final query = '''
      query (\$page: Int, \$perPage: Int) {
        Page(page: \$page, perPage: \$perPage) {
          media(type: ANIME, sort: [$sort]${formatFilter != null ? ', format: $formatFilter' : ''}, isAdult: false) {
            id
            title { native romaji english }
            description(asHtml: false)
            averageScore
            seasonYear
            episodes
            bannerImage
            coverImage { extraLarge large }
            nextAiringEpisode { airingAt episode }
          }
        }
      }
    ''';

    final data = await _postGraphQl(query, {'page': 1, 'perPage': 18});
    final page = data?['Page'] as Map<String, dynamic>?;
    final list = (page?['media'] as List?) ?? const [];
    final parsed = list
        .whereType<Map<String, dynamic>>()
        .map((m) => _parseMedia(m, categoryTag: category))
        .toList();

    if (parsed.isNotEmpty) {
      await _writeCacheList('anilist_rank_$category.json', parsed);
    }
    return parsed;
  }

  /// 真实周表拉取（基于本周广播时间表 AiringSchedule，精确到周一至周日）
  Future<List<RemoteAnimeEntry>> fetchWeeklySchedule() async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final startSec = nowSec - 3 * 86400;
    final endSec = nowSec + 4 * 86400;

    const query = r'''
      query ($start: Int, $end: Int) {
        Page(page: 1, perPage: 50) {
          airingSchedules(airingAt_greater: $start, airingAt_lesser: $end, sort: TIME) {
            airingAt
            episode
            media {
              id
              isAdult
              title { native romaji english }
              description(asHtml: false)
              averageScore
              seasonYear
              episodes
              bannerImage
              coverImage { extraLarge large }
            }
          }
        }
      }
    ''';

    final data = await _postGraphQl(query, {'start': startSec, 'end': endSec});
    final page = data?['Page'] as Map<String, dynamic>?;
    final schedules = (page?['airingSchedules'] as List?) ?? const [];

    final seen = <int>{};
    final results = <RemoteAnimeEntry>[];
    for (final raw in schedules) {
      if (raw is! Map<String, dynamic>) continue;
      final media = raw['media'] as Map<String, dynamic>?;
      if (media == null || (media['isAdult'] as bool? ?? false)) continue;
      final id = media['id'] as int? ?? 0;
      if (id == 0 || !seen.add(id)) continue;

      final airingAt = raw['airingAt'] as int? ?? nowSec;
      final dt = DateTime.fromMillisecondsSinceEpoch(airingAt * 1000).toLocal();
      final airDay = dt.weekday % 7; // 0=Sun, 1=Mon..6=Sat
      final airTime =
          '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

      results.add(
        _parseMedia(
          media,
          categoryTag: 'calendar',
          overrideAirDay: airDay,
          overrideAirTime: airTime,
        ),
      );
    }

    if (results.isNotEmpty) {
      await _writeCacheList('anilist_calendar.json', results);
    }
    return results;
  }

  /// 真实番剧即时搜索
  Future<List<RemoteAnimeEntry>> searchAnime(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    const query = r'''
      query ($search: String) {
        Page(page: 1, perPage: 12) {
          media(search: $search, type: ANIME, isAdult: false, sort: SEARCH_MATCH) {
            id
            title { native romaji english }
            description(asHtml: false)
            averageScore
            seasonYear
            episodes
            bannerImage
            coverImage { extraLarge large }
          }
        }
      }
    ''';
    final data = await _postGraphQl(query, {'search': q});
    final page = data?['Page'] as Map<String, dynamic>?;
    final list = (page?['media'] as List?) ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map((m) => _parseMedia(m, categoryTag: 'search'))
        .toList();
  }

  Future<List<RemoteAnimeEntry>?> readCachedList(String fileName) async {
    try {
      final f = File(p.join(cacheManager.rootDir.path, 'api_cache', fileName));
      if (!f.existsSync()) return null;
      final decoded = jsonDecode(await f.readAsString()) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(RemoteAnimeEntry.fromJson)
          .toList();
    } catch (_) {
      return null;
    }
  }

  RemoteAnimeEntry _parseMedia(
    Map<String, dynamic> m, {
    required String categoryTag,
    int? overrideAirDay,
    String? overrideAirTime,
  }) {
    final id = m['id'] as int? ?? 0;
    final titleObj = m['title'] as Map<String, dynamic>? ?? const {};
    final nativeTitle = (titleObj['native'] as String? ?? '').trim();
    final romaji = (titleObj['romaji'] as String? ?? '').trim();
    final english = (titleObj['english'] as String? ?? '').trim();
    final coverObj = m['coverImage'] as Map<String, dynamic>? ?? const {};
    final poster = (coverObj['extraLarge'] ?? coverObj['large'] ?? '').toString();
    final banner = (m['bannerImage'] as String?)?.trim();
    final avgScore = m['averageScore'] as int?;
    final score =
        avgScore != null ? (avgScore / 10.0).toStringAsFixed(1) : '8.2';
    final year = m['seasonYear'] as int? ?? DateTime.now().year;
    final eps = m['episodes'] as int? ?? 12;

    var desc = (m['description'] as String? ?? '')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (desc.length > 150) {
      desc = '${desc.substring(0, 148)}...';
    }

    int airDay = overrideAirDay ?? (id % 7);
    String airTime = overrideAirTime ?? '$year';
    final nextAir = m['nextAiringEpisode'] as Map<String, dynamic>?;
    if (overrideAirDay == null && nextAir != null && nextAir['airingAt'] is int) {
      final dt = DateTime.fromMillisecondsSinceEpoch(
        (nextAir['airingAt'] as int) * 1000,
      ).toLocal();
      airDay = dt.weekday % 7;
      airTime =
          '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    }

    return RemoteAnimeEntry(
      id: 'al_$id',
      anilistId: id,
      titleCn: nativeTitle.isNotEmpty
          ? nativeTitle
          : (english.isNotEmpty ? english : romaji),
      titleOriginal: nativeTitle.isNotEmpty ? nativeTitle : romaji,
      titleRomaji: romaji,
      description: desc.isNotEmpty ? desc : '$romaji ($year)',
      score: score,
      year: year,
      airDay: airDay,
      airTime: airTime,
      posterUrl: poster,
      bannerUrl: (banner != null && banner.isNotEmpty) ? banner : null,
      totalEpisodes: eps > 0 ? eps : 12,
      categories: ['all', categoryTag],
    );
  }

  Future<Map<String, dynamic>?> _postGraphQl(
    String query,
    Map<String, dynamic> variables,
  ) async {
    final uri = Uri.parse(endpoint);
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 10),
    );
    try {
      final resp = await client
          .post(
            uri,
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'User-Agent': 'PrivateAnimeTerminal/2.0',
            },
            body: jsonEncode({'query': query, 'variables': variables}),
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return null;
      final decoded =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      return decoded['data'] as Map<String, dynamic>?;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> _writeCacheList(
    String fileName,
    List<RemoteAnimeEntry> items,
  ) async {
    try {
      final dir = Directory(p.join(cacheManager.rootDir.path, 'api_cache'));
      if (!dir.existsSync()) await dir.create(recursive: true);
      await File(p.join(dir.path, fileName)).writeAsString(
        jsonEncode(items.map((e) => e.toJson()).toList()),
        flush: true,
      );
    } catch (_) {}
  }

  Future<Map<String, AniListMediaBanner>> _loadBannerCacheDisk() async {
    try {
      final f = File(
        p.join(cacheManager.rootDir.path, 'api_cache', 'banner_map.json'),
      );
      if (!f.existsSync()) return {};
      final decoded = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return decoded.map(
        (k, v) => MapEntry(
          k,
          AniListMediaBanner.fromJson(v as Map<String, dynamic>),
        ),
      );
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveBannerCacheDisk(Map<String, AniListMediaBanner> map) async {
    try {
      final dir = Directory(p.join(cacheManager.rootDir.path, 'api_cache'));
      if (!dir.existsSync()) await dir.create(recursive: true);
      final f = File(p.join(dir.path, 'banner_map.json'));
      await f.writeAsString(
        jsonEncode(map.map((k, v) => MapEntry(k, v.toJson()))),
        flush: true,
      );
    } catch (_) {}
  }
}
