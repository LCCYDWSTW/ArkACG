import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/anime_models.dart';
import '../cache/temp_cache_manager.dart';
import '../network/cached_image_provider.dart';
import '../network/proxy_http_client.dart';

/// 真实番剧元数据对象（V2.1 严格锁死 Bangumi 简体中文标题与中文简介，禁止 AniList 覆盖文本）
class RemoteAnimeEntry {
  final String id;
  final int? bangumiId;
  final int? anilistId;
  final String titleCn;
  final String titleOriginal;
  final String titleRomaji;
  final String description;
  final String score;
  final double numericScore;
  final int year;
  final String airDateStr; // YYYY-MM-DD，用于严格过滤尚未开播的未来新番
  final int airDay; // 0=周日, 1=周一 ... 6=周六
  final String airTime;
  final String posterUrl; // 高清竖版封面
  final String? bannerUrl; // 16:9 高清横版剧照 / Banner（仅由 AniList 补充图片 URL）
  final int totalEpisodes;
  final List<String> categories;

  const RemoteAnimeEntry({
    required this.id,
    this.bangumiId,
    this.anilistId,
    required this.titleCn,
    required this.titleOriginal,
    this.titleRomaji = '',
    required this.description,
    required this.score,
    this.numericScore = 0.0,
    this.year = 2026,
    this.airDateStr = '',
    required this.airDay,
    required this.airTime,
    required this.posterUrl,
    this.bannerUrl,
    this.totalEpisodes = 12,
    required this.categories,
  });

  /// 判断是否包含真实中文字符（排除纯日文假名或纯英文）
  static bool containsHanzi(String text) {
    return RegExp(r'[\u4E00-\u9FFF]').hasMatch(text);
  }

  /// 判断是否纯正简体中文简介（拒绝英文段落或空简介进入首屏）
  bool get hasValidChineseHeroMetadata {
    if (titleCn.trim().isEmpty || !containsHanzi(titleCn)) return false;
    final cleanDesc = description.trim();
    if (cleanDesc.length < 10 || !containsHanzi(cleanDesc)) return false;
    // 排除只有“原名 · 日期 开播”这类占位拼装句
    if (cleanDesc.endsWith('开播') && cleanDesc.length < 36) return false;
    return true;
  }

  /// 严格校验该番是否已开播（过滤掉 airDate 在未来的尚未开播新番）
  bool get isAlreadyAired {
    if (airDateStr.isEmpty) return numericScore >= 6.5;
    final parsed = DateTime.tryParse(airDateStr);
    if (parsed == null) return numericScore >= 6.5;
    // 至少已经开播满 1 天，确保有真实片源可播
    final cutoff = DateTime.now().subtract(const Duration(hours: 12));
    return !parsed.isAfter(cutoff);
  }

  /// 仅允许补充横版图片与 AniList ID，绝不覆盖 Bangumi 的中文标题与中文简介！
  RemoteAnimeEntry copyWithMediaOnly({
    String? bannerUrl,
    String? posterUrl,
    int? anilistId,
    String? titleRomaji,
  }) =>
      RemoteAnimeEntry(
        id: id,
        bangumiId: bangumiId,
        anilistId: anilistId ?? this.anilistId,
        titleCn: titleCn,
        titleOriginal: titleOriginal,
        titleRomaji: titleRomaji ?? this.titleRomaji,
        description: description,
        score: score,
        numericScore: numericScore,
        year: year,
        airDateStr: airDateStr,
        airDay: airDay,
        airTime: airTime,
        posterUrl: (posterUrl != null && posterUrl.isNotEmpty)
            ? posterUrl
            : this.posterUrl,
        bannerUrl: bannerUrl ?? this.bannerUrl,
        totalEpisodes: totalEpisodes,
        categories: categories,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'bangumiId': bangumiId,
        'anilistId': anilistId,
        'titleCn': titleCn,
        'titleOriginal': titleOriginal,
        'titleRomaji': titleRomaji,
        'description': description,
        'score': score,
        'numericScore': numericScore,
        'year': year,
        'airDateStr': airDateStr,
        'airDay': airDay,
        'airTime': airTime,
        'posterUrl': posterUrl,
        'bannerUrl': bannerUrl,
        'totalEpisodes': totalEpisodes,
        'categories': categories,
      };

  factory RemoteAnimeEntry.fromJson(Map<String, dynamic> json) =>
      RemoteAnimeEntry(
        id: json['id'] as String,
        bangumiId: json['bangumiId'] as int?,
        anilistId: json['anilistId'] as int?,
        titleCn: json['titleCn'] as String? ?? '',
        titleOriginal: json['titleOriginal'] as String? ?? '',
        titleRomaji: json['titleRomaji'] as String? ?? '',
        description: json['description'] as String? ?? '',
        score: json['score'] as String? ?? '8.0',
        numericScore: (json['numericScore'] as num?)?.toDouble() ?? 0.0,
        year: json['year'] as int? ?? 2026,
        airDateStr: json['airDateStr'] as String? ?? '',
        airDay: json['airDay'] as int? ?? 1,
        airTime: json['airTime'] as String? ?? '23:00',
        posterUrl: json['posterUrl'] as String? ?? '',
        bannerUrl: json['bannerUrl'] as String?,
        totalEpisodes: json['totalEpisodes'] as int? ?? 12,
        categories: ((json['categories'] as List?) ?? const ['all'])
            .cast<String>(),
      );

  Work toWork({
    required bool featured,
    required int createdAt,
    String customWallpaperPath = '',
  }) =>
      Work(
        id: id,
        title: titleCn.isNotEmpty ? titleCn : titleOriginal,
        originalTitle: titleOriginal,
        description: description,
        score: score,
        year: year,
        categories: categories,
        airDay: airDay,
        airTime: airTime,
        posterUrl: posterUrl,
        bannerUrl: bannerUrl ?? '',
        customWallpaperPath: customWallpaperPath,
        bangumiId: bangumiId,
        anilistId: anilistId,
        totalEpisodes: totalEpisodes > 0 ? totalEpisodes : 12,
        featured: featured,
        isUserAdded: false,
        createdAt: createdAt,
      );
}

/// Bangumi 公开 API 客户端（强制简体中文元数据核心来源，域名可配置，自动走系统/自定义代理并落盘防白屏缓存）
class BangumiService {
  BangumiService({
    required this.cacheManager,
    this.baseUrl = 'https://api.bgm.tv',
  });

  final TempCacheManager cacheManager;
  String baseUrl;

  static const _headers = {
    'User-Agent': 'PrivateAnimeTerminal/2.1 (Windows Desktop)',
    'Accept': 'application/json',
  };

  /// 1. 获取每日放送周表 (/calendar)
  Future<List<RemoteAnimeEntry>> fetchCalendar() async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final uri = Uri.parse('${_trimSlash(baseUrl)}/calendar');
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      final resp = await client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        throw HttpException('Bangumi /calendar HTTP ${resp.statusCode}');
      }
      final body = utf8.decode(resp.bodyBytes);
      await _writeApiCache('bgm_calendar.json', body);
      return parseCalendarJson(body);
    } finally {
      client.close();
    }
  }

  /// 2. 获取真实简中榜单（最多 50 部）：
  /// season（本季度排名） | past（过去季度） | all（总排行） | movie（剧场排行）
  Future<List<RemoteAnimeEntry>> fetchRanking(String category) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final uri = Uri.parse('${_trimSlash(baseUrl)}/v0/search/subjects?limit=50');
    final now = DateTime.now();
    final todayStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    final filter = <String, dynamic>{
      'type': [2], // 2 = Anime
    };
    String sort = 'rank';

    if (category == 'season' || category == 'seasonal') {
      // 最近 5 个月内已开播的当季新番
      final start = DateTime(now.year, now.month - 5, 1);
      final startStr =
          '${start.year}-${start.month.toString().padLeft(2, '0')}-01';
      filter['air_date'] = ['>=$startStr', '<=$todayStr'];
      sort = 'heat';
    } else if (category == 'past') {
      // 过去 2 年内的往季已播高分番
      final start = DateTime(now.year - 2, now.month, 1);
      final end = DateTime(now.year, now.month - 4, 1);
      final startStr =
          '${start.year}-${start.month.toString().padLeft(2, '0')}-01';
      final endStr =
          '${end.year}-${end.month.toString().padLeft(2, '0')}-01';
      filter['air_date'] = ['>=$startStr', '<=$endStr'];
      sort = 'rank';
    } else if (category == 'movie') {
      filter['meta_tags'] = ['剧场版'];
      filter['air_date'] = ['<=$todayStr'];
      sort = 'rank';
    } else {
      // all / top 总排行（历史高分已开播）
      filter['air_date'] = ['<=$todayStr'];
      sort = 'rank';
    }

    final payload = jsonEncode({'sort': sort, 'filter': filter});
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      final resp = await client
          .post(
            uri,
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 18));
      if (resp.statusCode != 200) {
        throw HttpException('Bangumi ranking HTTP ${resp.statusCode}');
      }
      final body = utf8.decode(resp.bodyBytes);
      await _writeApiCache('bgm_rank_$category.json', body);
      return parseSearchSubjectsJson(body, categoryTag: category);
    } finally {
      client.close();
    }
  }

  /// 按季度拉取真实简中番剧（用于「更新表」右上角季度切换：如 2026年秋季 / 夏季 / 春季 / 冬季）
  Future<List<RemoteAnimeEntry>> fetchSeasonAnime({
    required int year,
    required int startMonth,
    required int endMonth,
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final cacheName = 'bgm_season_${year}_$startMonth.json';
    final uri = Uri.parse('${_trimSlash(baseUrl)}/v0/search/subjects?limit=40');
    final startStr = '$year-${startMonth.toString().padLeft(2, '0')}-01';
    final endStr = '$year-${endMonth.toString().padLeft(2, '0')}-28';

    final payload = jsonEncode({
      'sort': 'heat',
      'filter': {
        'type': [2],
        'air_date': ['>=$startStr', '<=$endStr'],
      },
    });
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      final resp = await client
          .post(
            uri,
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode == 200) {
        final body = utf8.decode(resp.bodyBytes);
        await _writeApiCache(cacheName, body);
        return parseSearchSubjectsJson(body, categoryTag: 'season_${year}_$startMonth');
      }
    } catch (_) {} finally {
      client.close();
    }
    final cached = await _readApiCache(cacheName);
    if (cached != null) {
      return parseSearchSubjectsJson(cached, categoryTag: 'season_${year}_$startMonth');
    }
    return const [];
  }

  /// 3. 即时搜索真实简中番剧 (/v0/search/subjects)
  Future<List<RemoteAnimeEntry>> searchAnime(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final uri = Uri.parse('${_trimSlash(baseUrl)}/v0/search/subjects?limit=14');
    final payload = jsonEncode({
      'keyword': q,
      'sort': 'match',
      'filter': {'type': [2]},
    });
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 10),
    );
    try {
      final resp = await client
          .post(
            uri,
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return const [];
      return parseSearchSubjectsJson(
        utf8.decode(resp.bodyBytes),
        categoryTag: 'search',
      );
    } finally {
      client.close();
    }
  }

  Future<List<RemoteAnimeEntry>?> readCachedCalendar() async {
    final raw = await _readApiCache('bgm_calendar.json');
    if (raw == null) return null;
    try {
      return parseCalendarJson(raw);
    } catch (_) {
      return null;
    }
  }

  Future<List<RemoteAnimeEntry>?> readCachedRanking(String category) async {
    final raw = await _readApiCache('bgm_rank_$category.json');
    if (raw == null) return null;
    try {
      return parseSearchSubjectsJson(raw, categoryTag: category);
    } catch (_) {
      return null;
    }
  }

  static List<RemoteAnimeEntry> parseCalendarJson(String rawJson) {
    final list = jsonDecode(rawJson) as List<dynamic>;
    final results = <RemoteAnimeEntry>[];
    for (final dayBlock in list) {
      if (dayBlock is! Map<String, dynamic>) continue;
      final weekdayObj = dayBlock['weekday'] as Map<String, dynamic>?;
      final bgmDayId = weekdayObj?['id'] as int? ?? 1;
      final appDay = bgmDayId == 7 ? 0 : bgmDayId;
      final items = (dayBlock['items'] as List?) ?? const [];

      for (final rawItem in items) {
        if (rawItem is! Map<String, dynamic>) continue;
        final id = rawItem['id'] as int? ?? 0;
        if (id == 0) continue;
        final nameOrig = (rawItem['name'] as String? ?? '').trim();
        final nameCn = (rawItem['name_cn'] as String? ?? '').trim();
        final ratingObj = rawItem['rating'] as Map<String, dynamic>?;
        final scoreNum = (ratingObj?['score'] as num?)?.toDouble() ?? 0.0;
        final score = scoreNum > 0 ? scoreNum.toStringAsFixed(1) : '热播';
        final images = rawItem['images'] as Map<String, dynamic>?;
        final poster = RhodesImageLoader.normalizeImageUrl(
          (images?['large'] ??
                  images?['common'] ??
                  images?['medium'] ??
                  '')
              .toString(),
        );
        final airDate = (rawItem['air_date'] as String? ?? '').trim();
        final year =
            int.tryParse(airDate.split('-').first) ?? DateTime.now().year;
        final summary = (rawItem['summary'] as String? ?? '').trim();

        results.add(
          RemoteAnimeEntry(
            id: 'bgm_$id',
            bangumiId: id,
            titleCn: nameCn.isNotEmpty ? nameCn : nameOrig,
            titleOriginal: nameOrig,
            description: summary.isNotEmpty
                ? summary
                : (nameCn.isNotEmpty ? '$nameCn（$airDate 开播）' : '$nameOrig · $airDate 开播'),
            score: score,
            numericScore: scoreNum,
            year: year,
            airDateStr: airDate,
            airDay: appDay,
            airTime: airDate.isNotEmpty ? airDate : '当季连载',
            posterUrl: poster,
            totalEpisodes: (rawItem['eps'] as int?) ?? 12,
            categories: ['all', 'calendar', 'seasonal'],
          ),
        );
      }
    }
    return results;
  }

  static List<RemoteAnimeEntry> parseSearchSubjectsJson(
    String rawJson, {
    required String categoryTag,
  }) {
    final map = jsonDecode(rawJson) as Map<String, dynamic>;
    final data = (map['data'] as List?) ?? const [];
    final results = <RemoteAnimeEntry>[];

    for (final item in data) {
      if (item is! Map<String, dynamic>) continue;
      final id = item['id'] as int? ?? 0;
      if (id == 0) continue;
      final nameOrig = (item['name'] as String? ?? '').trim();
      final nameCn = (item['name_cn'] as String? ?? '').trim();
      final ratingObj = item['rating'] as Map<String, dynamic>?;
      final scoreNum = (ratingObj?['score'] as num?)?.toDouble() ?? 0.0;
      final score = scoreNum > 0 ? scoreNum.toStringAsFixed(1) : '暂无';
      final images = item['images'] as Map<String, dynamic>?;
      final poster = RhodesImageLoader.normalizeImageUrl(
        (images?['large'] ??
                images?['common'] ??
                images?['medium'] ??
                '')
            .toString(),
      );
      final dateStr = (item['date'] as String? ?? '').trim();
      final parsedDate = DateTime.tryParse(dateStr);
      final year = parsedDate?.year ??
          int.tryParse(dateStr.split('-').first) ??
          2025;
      final airDay = parsedDate != null ? (parsedDate.weekday % 7) : (id % 7);
      final summary = (item['summary'] as String? ?? '')
          .replaceAll(RegExp(r'\r?\n+'), ' ')
          .trim();
      final eps =
          (item['eps'] as int?) ?? (item['total_episodes'] as int?) ?? 12;

      // 提取真实中文类型标签（从 meta_tags 或 tags 中取前 3 个短中文标签）
      final tags = <String>[];
      final metaTags = (item['meta_tags'] as List?) ?? const [];
      for (final t in metaTags) {
        final s = t.toString().trim();
        if (s.length >= 2 && s.length <= 5 && RemoteAnimeEntry.containsHanzi(s) && s != '日本' && s != 'TV') {
          tags.add(s);
        }
        if (tags.length >= 3) break;
      }

      results.add(
        RemoteAnimeEntry(
          id: 'bgm_$id',
          bangumiId: id,
          titleCn: nameCn.isNotEmpty ? nameCn : nameOrig,
          titleOriginal: nameOrig,
          description: summary.isNotEmpty ? summary : '暂无中文简介',
          score: score,
          numericScore: scoreNum,
          year: year,
          airDateStr: dateStr,
          airDay: airDay,
          airTime: dateStr.isNotEmpty ? dateStr : '$year',
          posterUrl: poster,
          totalEpisodes: eps > 0 ? eps : 12,
          categories: ['all', categoryTag, ...tags],
        ),
      );
    }
    return results;
  }

  Future<void> _writeApiCache(String name, String content) async {
    try {
      final dir = Directory(p.join(cacheManager.rootDir.path, 'api_cache'));
      if (!dir.existsSync()) await dir.create(recursive: true);
      await File(p.join(dir.path, name)).writeAsString(content, flush: true);
    } catch (_) {}
  }

  Future<String?> _readApiCache(String name) async {
    try {
      final f = File(p.join(cacheManager.rootDir.path, 'api_cache', name));
      if (!f.existsSync()) return null;
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  static String _trimSlash(String url) =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  static String cacheKeyForUrl(String url) =>
      md5.convert(utf8.encode(url)).toString();
}
