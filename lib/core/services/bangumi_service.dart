import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/anime_models.dart';
import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';

/// 真实番剧元数据解析对象（由 Bangumi 与 AniList 协同提供）
class RemoteAnimeEntry {
  final String id;
  final int? bangumiId;
  final int? anilistId;
  final String titleCn;
  final String titleOriginal;
  final String titleRomaji;
  final String description;
  final String score;
  final int year;
  final int airDay; // 0=周日, 1=周一 ... 6=周六
  final String airTime;
  final String posterUrl; // 竖版高清封面
  final String? bannerUrl; // 16:9 横版高清剧照 / Banner
  final int totalEpisodes;
  final List<String> categories; // ['seasonal', 'top', 'movie', 'calendar']

  const RemoteAnimeEntry({
    required this.id,
    this.bangumiId,
    this.anilistId,
    required this.titleCn,
    required this.titleOriginal,
    this.titleRomaji = '',
    required this.description,
    required this.score,
    this.year = 2026,
    required this.airDay,
    required this.airTime,
    required this.posterUrl,
    this.bannerUrl,
    this.totalEpisodes = 12,
    required this.categories,
  });

  RemoteAnimeEntry copyWith({
    String? bannerUrl,
    String? posterUrl,
    int? anilistId,
    String? titleRomaji,
    String? description,
    int? totalEpisodes,
    List<String>? categories,
  }) =>
      RemoteAnimeEntry(
        id: id,
        bangumiId: bangumiId,
        anilistId: anilistId ?? this.anilistId,
        titleCn: titleCn,
        titleOriginal: titleOriginal,
        titleRomaji: titleRomaji ?? this.titleRomaji,
        description: description ?? this.description,
        score: score,
        year: year,
        airDay: airDay,
        airTime: airTime,
        posterUrl: posterUrl ?? this.posterUrl,
        bannerUrl: bannerUrl ?? this.bannerUrl,
        totalEpisodes: totalEpisodes ?? this.totalEpisodes,
        categories: categories ?? this.categories,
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
        'year': year,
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
        year: json['year'] as int? ?? 2026,
        airDay: json['airDay'] as int? ?? 1,
        airTime: json['airTime'] as String? ?? '23:00',
        posterUrl: json['posterUrl'] as String? ?? '',
        bannerUrl: json['bannerUrl'] as String?,
        totalEpisodes: json['totalEpisodes'] as int? ?? 12,
        categories: ((json['categories'] as List?) ?? const ['all'])
            .cast<String>(),
      );

  Work toWork({required bool featured, required int createdAt}) => Work(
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
        bangumiId: bangumiId,
        anilistId: anilistId,
        totalEpisodes: totalEpisodes > 0 ? totalEpisodes : 12,
        featured: featured,
        isUserAdded: false,
        createdAt: createdAt,
      );
}

/// Bangumi 公开 API 客户端（域名可配置，支持代理与本地磁盘防白屏缓存）
class BangumiService {
  BangumiService({
    required this.cacheManager,
    this.baseUrl = 'https://api.bgm.tv',
  });

  final TempCacheManager cacheManager;
  String baseUrl;

  static const _headers = {
    'User-Agent': 'PrivateAnimeTerminal/2.0 (Windows Desktop)',
    'Accept': 'application/json',
  };

  /// 1. 获取每日放送周表 (/calendar)
  Future<List<RemoteAnimeEntry>> fetchCalendar() async {
    final uri = Uri.parse('${_trimSlash(baseUrl)}/calendar');
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 8),
    );
    try {
      final resp =
          await client.get(uri, headers: _headers).timeout(const Duration(seconds: 10));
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

  /// 2. 获取榜单：seasonal（当季热门） | top（历史高分） | movie（剧场版）
  Future<List<RemoteAnimeEntry>> fetchRanking(String category) async {
    final uri = Uri.parse('${_trimSlash(baseUrl)}/v0/search/subjects?limit=16');
    final now = DateTime.now();
    final filter = <String, dynamic>{
      'type': [2], // 2 = Anime
    };
    String sort = 'rank';

    if (category == 'seasonal') {
      final start = DateTime(now.year, now.month - 4, 1);
      final startStr =
          '${start.year}-${start.month.toString().padLeft(2, '0')}-01';
      filter['air_date'] = ['>=$startStr'];
      sort = 'heat';
    } else if (category == 'movie') {
      filter['meta_tags'] = ['剧场版'];
      sort = 'rank';
    } else {
      // top 历史高分
      sort = 'rank';
    }

    final payload = jsonEncode({'sort': sort, 'filter': filter});
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 8),
    );
    try {
      final resp = await client
          .post(
            uri,
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 10));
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

  /// 3. 即时搜索真实番剧 (/v0/search/subjects)
  Future<List<RemoteAnimeEntry>> searchAnime(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    final uri = Uri.parse('${_trimSlash(baseUrl)}/v0/search/subjects?limit=12');
    final payload = jsonEncode({
      'keyword': q,
      'sort': 'match',
      'filter': {'type': [2]},
    });
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 8),
    );
    try {
      final resp = await client
          .post(
            uri,
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return const [];
      return parseSearchSubjectsJson(
        utf8.decode(resp.bodyBytes),
        categoryTag: 'search',
      );
    } finally {
      client.close();
    }
  }

  /// 读取磁盘缓存（无网或接口波动时防白屏）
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
      final bgmDayId = weekdayObj?['id'] as int? ?? 1; // 1=Mon..7=Sun
      final appDay = bgmDayId == 7 ? 0 : bgmDayId;
      final items = (dayBlock['items'] as List?) ?? const [];

      for (final rawItem in items) {
        if (rawItem is! Map<String, dynamic>) continue;
        final id = rawItem['id'] as int? ?? 0;
        if (id == 0) continue;
        final nameOrig = (rawItem['name'] as String? ?? '').trim();
        final nameCn = (rawItem['name_cn'] as String? ?? '').trim();
        final ratingObj = rawItem['rating'] as Map<String, dynamic>?;
        final scoreNum = (ratingObj?['score'] as num?)?.toDouble();
        final score =
            (scoreNum != null && scoreNum > 0) ? scoreNum.toStringAsFixed(1) : 'NEW';
        final images = rawItem['images'] as Map<String, dynamic>?;
        final poster = (images?['large'] ??
                images?['common'] ??
                images?['medium'] ??
                '')
            .toString();
        final airDate = (rawItem['air_date'] as String? ?? '');
        final year = int.tryParse(airDate.split('-').first) ?? DateTime.now().year;
        final summary = (rawItem['summary'] as String? ?? '').trim();

        results.add(
          RemoteAnimeEntry(
            id: 'bgm_$id',
            bangumiId: id,
            titleCn: nameCn.isNotEmpty ? nameCn : nameOrig,
            titleOriginal: nameOrig,
            description: summary.isNotEmpty
                ? summary
                : '$nameOrig · $airDate 开播',
            score: score,
            year: year,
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
      final scoreNum = (ratingObj?['score'] as num?)?.toDouble();
      final score =
          (scoreNum != null && scoreNum > 0) ? scoreNum.toStringAsFixed(1) : '8.0';
      final images = item['images'] as Map<String, dynamic>?;
      final poster =
          (images?['large'] ?? images?['common'] ?? images?['medium'] ?? '')
              .toString();
      final dateStr = (item['date'] as String? ?? '');
      final year = int.tryParse(dateStr.split('-').first) ?? 2025;
      final summary = (item['summary'] as String? ?? '').trim();
      final eps = (item['eps'] as int?) ?? (item['total_episodes'] as int?) ?? 12;

      results.add(
        RemoteAnimeEntry(
          id: 'bgm_$id',
          bangumiId: id,
          titleCn: nameCn.isNotEmpty ? nameCn : nameOrig,
          titleOriginal: nameOrig,
          description: summary.isNotEmpty ? summary : '$nameOrig ($year)',
          score: score,
          year: year,
          airDay: (id % 7),
          airTime: dateStr.isNotEmpty ? dateStr : '$year',
          posterUrl: poster,
          totalEpisodes: eps > 0 ? eps : 12,
          categories: ['all', categoryTag],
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
