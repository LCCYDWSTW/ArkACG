import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';
import 'bangumi_service.dart';

/// AniList -> Bangumi 中文元数据映射缓存条目
class AniListCnMapping {
  const AniListCnMapping({
    required this.anilistId,
    required this.bangumiId,
    required this.titleCn,
    this.summary = '',
    this.airDate = '',
    this.posterUrl = '',
    this.updatedAt = 0,
  });

  final int anilistId;
  final int bangumiId;
  final String titleCn;
  final String summary;
  final String airDate;
  final String posterUrl;
  final int updatedAt;

  Map<String, dynamic> toJson() => {
        'anilistId': anilistId,
        'bangumiId': bangumiId,
        'titleCn': titleCn,
        'summary': summary,
        'airDate': airDate,
        'posterUrl': posterUrl,
        'updatedAt': updatedAt,
      };

  factory AniListCnMapping.fromJson(Map<String, dynamic> json) =>
      AniListCnMapping(
        anilistId: (json['anilistId'] as num?)?.toInt() ?? 0,
        bangumiId: (json['bangumiId'] as num?)?.toInt() ?? 0,
        titleCn: json['titleCn'] as String? ?? '',
        summary: json['summary'] as String? ?? '',
        airDate: json['airDate'] as String? ?? '',
        posterUrl: json['posterUrl'] as String? ?? '',
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

/// AniList GraphQL 动画排行条目原始解析模型
class AniListMediaEntry {
  const AniListMediaEntry({
    required this.anilistId,
    this.malId,
    required this.titleNative,
    this.titleRomaji = '',
    this.titleEnglish = '',
    this.format = 'TV',
    this.status = '',
    this.episodes = 12,
    this.season = '',
    this.seasonYear = 2026,
    this.airDate = '',
    this.averageScore = 0,
    this.popularity = 0,
    this.trending = 0,
    this.favourites = 0,
    this.genres = const [],
    this.description = '',
    this.posterUrl = '',
    this.bannerUrl = '',
    this.categoryTag = 'all',
  });

  final int anilistId;
  final int? malId;
  final String titleNative;
  final String titleRomaji;
  final String titleEnglish;
  final String format;
  final String status;
  final int episodes;
  final String season;
  final int seasonYear;
  final String airDate;
  final int averageScore; // 0..100
  final int popularity;
  final int trending;
  final int favourites;
  final List<String> genres;
  final String description;
  final String posterUrl;
  final String bannerUrl;
  final String categoryTag;

  String get fallbackDisplayTitle {
    if (titleNative.trim().isNotEmpty) return titleNative.trim();
    if (titleRomaji.trim().isNotEmpty) return titleRomaji.trim();
    if (titleEnglish.trim().isNotEmpty) return titleEnglish.trim();
    return 'Anime #$anilistId';
  }

  String get scoreTenScale {
    if (averageScore <= 0) return '暂无';
    return (averageScore / 10.0).toStringAsFixed(1);
  }

  RemoteAnimeEntry toRemoteAnimeEntry({AniListCnMapping? cnMatch}) {
    final hasCn = cnMatch != null && cnMatch.titleCn.trim().isNotEmpty;
    final resolvedTitle = hasCn ? cnMatch.titleCn.trim() : fallbackDisplayTitle;
    final resolvedOrig = titleNative.trim().isNotEmpty
        ? titleNative.trim()
        : (titleRomaji.trim().isNotEmpty ? titleRomaji.trim() : resolvedTitle);
    final resolvedDesc = (cnMatch != null && cnMatch.summary.trim().isNotEmpty)
        ? cnMatch.summary.trim()
        : _cleanPlainDescription(description);
    final resolvedDate = (cnMatch != null && cnMatch.airDate.trim().isNotEmpty)
        ? cnMatch.airDate.trim()
        : airDate;
    final translatedGenres = genres
        .map(AniListService.translateGenre)
        .where((g) => g.isNotEmpty)
        .toList();
    final isMovie = format.toUpperCase() == 'MOVIE';
    final effectiveEps = episodes > 0 ? episodes : (isMovie ? 1 : 12);
    final resolvedId = (cnMatch != null && cnMatch.bangumiId > 0)
        ? 'bgm_${cnMatch.bangumiId}'
        : 'ani_$anilistId';

    return RemoteAnimeEntry(
      id: resolvedId,
      bangumiId: (cnMatch != null && cnMatch.bangumiId > 0)
          ? cnMatch.bangumiId
          : null,
      anilistId: anilistId,
      titleCn: resolvedTitle,
      titleOriginal: resolvedOrig,
      description: resolvedDesc,
      score: scoreTenScale,
      ratingTotal: popularity,
      collectionTotal: popularity,
      year: seasonYear > 1960 ? seasonYear : _parseYear(resolvedDate),
      airDay: _weekdayFromDate(resolvedDate),
      airTime: resolvedDate.isNotEmpty ? resolvedDate : '$seasonYear',
      posterUrl: posterUrl.isNotEmpty ? posterUrl : (cnMatch?.posterUrl ?? ''),
      bannerUrl: bannerUrl.isNotEmpty ? bannerUrl : null,
      totalEpisodes: effectiveEps,
      categories: [
        'all',
        categoryTag,
        if (isMovie) '剧场版',
        ...translatedGenres.take(4),
      ],
      rawMetaTags: [
        '日本',
        if (isMovie) '剧场版' else format,
        ...translatedGenres,
      ],
    );
  }

  static int _parseYear(String dateStr) {
    final m = RegExp(r'^(\d{4})').firstMatch(dateStr.trim());
    return int.tryParse(m?.group(1) ?? '') ?? DateTime.now().year;
  }

  static int _weekdayFromDate(String dateStr) {
    final dt = DateTime.tryParse(dateStr.trim());
    return dt?.weekday ?? 1;
  }

  static String _cleanPlainDescription(String raw) {
    if (raw.trim().isEmpty) return '';
    return raw
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}

/// V4.4 AniList GraphQL 现代化实时流行排行服务（免 API Key）+ 异步 Bangumi 中文映射缓存
class AniListService {
  AniListService({
    required this.cacheManager,
    this.endpoint = 'https://graphql.anilist.co',
  });

  final TempCacheManager cacheManager;
  String endpoint;

  static const _headers = {
    'User-Agent': 'ArkACG/4.4 (Windows Desktop)',
    'Accept': 'application/json',
    'Content-Type': 'application/json',
  };

  static const String _rankingQuery = r'''
query ($page: Int, $perPage: Int, $sort: [MediaSort], $season: MediaSeason, $seasonYear: Int, $format: MediaFormat) {
  Page(page: $page, perPage: $perPage) {
    media(
      type: ANIME,
      countryOfOrigin: "JP",
      isAdult: false,
      sort: $sort,
      season: $season,
      seasonYear: $seasonYear,
      format: $format
    ) {
      id
      idMal
      title {
        native
        romaji
        english
      }
      format
      status
      episodes
      season
      seasonYear
      startDate {
        year
        month
        day
      }
      averageScore
      popularity
      trending
      favourites
      genres
      description(asHtml: false)
      coverImage {
        extraLarge
        large
      }
      bannerImage
    }
  }
}
''';

  static const Map<String, String> _genreCnMap = {
    'Action': '动作',
    'Adventure': '冒险',
    'Comedy': '搞笑',
    'Drama': '剧情',
    'Ecchi': '校园',
    'Fantasy': '奇幻',
    'Horror': '恐怖',
    'Mahou Shoujo': '魔法少女',
    'Mecha': '机战',
    'Music': '音乐',
    'Mystery': '悬疑',
    'Psychological': '心理',
    'Romance': '恋爱',
    'Sci-Fi': '科幻',
    'Slice of Life': '日常',
    'Sports': '运动',
    'Supernatural': '超自然',
    'Thriller': '惊悚',
  };

  static String translateGenre(String raw) => _genreCnMap[raw.trim()] ?? raw.trim();

  static String quarterToAniListSeason(int quarter) {
    return switch (quarter) {
      1 => 'WINTER',
      2 => 'SPRING',
      3 => 'SUMMER',
      _ => 'FALL',
    };
  }

  /// 构造 AniList GraphQL 排行请求载荷（纯静态方法，便于单测精准校验字段与排序）
  static Map<String, dynamic> buildRankingGraphQLRequest({
    required String category,
    String sortMode = 'heat', // 'heat' | 'rank'
    String allSubMode = 'trending', // 'trending' 当下热播 | 'popularity' 人气总榜
    AnimeSeasonQuarter? pastQuarter,
    DateTime? now,
    int page = 1,
    int perPage = 50,
  }) {
    final ref = now ?? DateTime.now();
    final curQuarter = AnimeSeasonQuarter.current(ref);
    final effPast = pastQuarter ?? AnimeSeasonQuarter.latestCompleted(ref);
    final isRank = sortMode == 'rank';

    final variables = <String, dynamic>{
      'page': page,
      'perPage': perPage.clamp(1, 50),
    };

    if (category == 'season' || category == 'seasonal') {
      variables['season'] = quarterToAniListSeason(curQuarter.quarter);
      variables['seasonYear'] = curQuarter.year;
      variables['sort'] = isRank
          ? ['SCORE_DESC', 'POPULARITY_DESC']
          : ['TRENDING_DESC', 'POPULARITY_DESC'];
    } else if (category == 'past') {
      variables['season'] = quarterToAniListSeason(effPast.quarter);
      variables['seasonYear'] = effPast.year;
      variables['sort'] = isRank
          ? ['SCORE_DESC', 'POPULARITY_DESC']
          : ['POPULARITY_DESC'];
    } else if (category == 'movie') {
      variables['format'] = 'MOVIE';
      variables['sort'] = isRank
          ? ['SCORE_DESC', 'POPULARITY_DESC']
          : ['POPULARITY_DESC', 'TRENDING_DESC'];
    } else {
      // 'all' 总排行：支持「当下热播 (TRENDING_DESC)」与「人气总榜 (POPULARITY_DESC / SCORE_DESC)」
      if (allSubMode == 'trending') {
        variables['sort'] = ['TRENDING_DESC', 'POPULARITY_DESC'];
      } else {
        variables['sort'] = isRank
            ? ['SCORE_DESC', 'POPULARITY_DESC']
            : ['POPULARITY_DESC'];
      }
    }

    return {
      'query': _rankingQuery,
      'variables': variables,
    };
  }

  /// 解析 AniList GraphQL 排行响应 JSON
  static List<AniListMediaEntry> parseGraphQLRankingJson(
    String jsonStr, {
    String categoryTag = 'all',
  }) {
    final decoded = jsonDecode(jsonStr);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('AniList 响应格式异常');
    }
    final errors = decoded['errors'];
    final data = decoded['data'] as Map<String, dynamic>?;
    if (data == null) {
      if (errors is List && errors.isNotEmpty) {
        final firstMsg =
            (errors.first as Map?)?['message']?.toString() ?? 'GraphQL Error';
        throw HttpException('AniList GraphQL 错误：$firstMsg');
      }
      return const [];
    }
    final page = data['Page'] as Map<String, dynamic>?;
    final mediaList = page?['media'] as List<dynamic>? ?? const [];
    final results = <AniListMediaEntry>[];

    for (final raw in mediaList) {
      if (raw is! Map<String, dynamic>) continue;
      final id = (raw['id'] as num?)?.toInt();
      if (id == null || id <= 0) continue;
      final titleMap = raw['title'] as Map<String, dynamic>? ?? const {};
      final nativeTitle = (titleMap['native'] as String? ?? '').trim();
      final romajiTitle = (titleMap['romaji'] as String? ?? '').trim();
      final englishTitle = (titleMap['english'] as String? ?? '').trim();
      final coverMap = raw['coverImage'] as Map<String, dynamic>? ?? const {};
      final poster = (coverMap['extraLarge'] as String? ??
              coverMap['large'] as String? ??
              '')
          .trim();
      final banner = (raw['bannerImage'] as String? ?? '').trim();
      final startDateMap = raw['startDate'] as Map<String, dynamic>? ?? const {};
      final sy = (startDateMap['year'] as num?)?.toInt();
      final sm = (startDateMap['month'] as num?)?.toInt();
      final sd = (startDateMap['day'] as num?)?.toInt();
      final airDate = (sy != null && sy > 1960)
          ? '$sy-${(sm ?? 1).toString().padLeft(2, '0')}-${(sd ?? 1).toString().padLeft(2, '0')}'
          : '';
      final seasonYear = (raw['seasonYear'] as num?)?.toInt() ??
          sy ??
          DateTime.now().year;
      final genres = (raw['genres'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();

      results.add(
        AniListMediaEntry(
          anilistId: id,
          malId: (raw['idMal'] as num?)?.toInt(),
          titleNative: nativeTitle,
          titleRomaji: romajiTitle,
          titleEnglish: englishTitle,
          format: (raw['format'] as String? ?? 'TV').trim(),
          status: (raw['status'] as String? ?? '').trim(),
          episodes: (raw['episodes'] as num?)?.toInt() ?? 0,
          season: (raw['season'] as String? ?? '').trim(),
          seasonYear: seasonYear,
          airDate: airDate,
          averageScore: (raw['averageScore'] as num?)?.toInt() ?? 0,
          popularity: (raw['popularity'] as num?)?.toInt() ?? 0,
          trending: (raw['trending'] as num?)?.toInt() ?? 0,
          favourites: (raw['favourites'] as num?)?.toInt() ?? 0,
          genres: genres,
          description: (raw['description'] as String? ?? '').trim(),
          posterUrl: poster,
          bannerUrl: banner,
          categoryTag: categoryTag,
        ),
      );
    }

    return results;
  }

  /// 标准化日文/中英文标题以做精准匹配
  static String normalizeTitleForMatch(String raw) {
    var s = raw.trim().toLowerCase();
    // 全角转半角基础字符与去除标点空白
    s = s
        .replaceAll('！', '!')
        .replaceAll('？', '?')
        .replaceAll('：', ':')
        .replaceAll('～', '~')
        .replaceAll('－', '-')
        .replaceAll('　', ' ')
        .replaceAll(RegExp(r'[\s\-_:：!！?？・･·「」『』【】()（）\[\]~～〜,，.。/／]+'), '');
    return s;
  }

  /// 从 Bangumi 搜索候选中挑选与 AniList 条目最匹配的简中条目（纯静态可单测）
  static RemoteAnimeEntry? matchBestBangumiCandidate(
    AniListMediaEntry media,
    List<RemoteAnimeEntry> candidates,
  ) {
    if (candidates.isEmpty) return null;
    final targetNative = normalizeTitleForMatch(media.titleNative);
    final targetRomaji = normalizeTitleForMatch(media.titleRomaji);
    final targetYear = media.seasonYear;
    final targetIsMovie = media.format.toUpperCase() == 'MOVIE';

    RemoteAnimeEntry? best;
    int bestScore = -999;

    for (final c in candidates) {
      int score = 0;
      final candOrig = normalizeTitleForMatch(c.titleOriginal);
      final candCn = normalizeTitleForMatch(c.titleCn);

      if (targetNative.isNotEmpty && candOrig.isNotEmpty) {
        if (candOrig == targetNative) {
          score += 120;
        } else if (candOrig.contains(targetNative) ||
            targetNative.contains(candOrig)) {
          final lenDiff = (candOrig.length - targetNative.length).abs();
          score += (75 - lenDiff * 3).clamp(25, 75);
        }
      }
      if (targetRomaji.isNotEmpty && candOrig == targetRomaji) {
        score += 80;
      }
      if (targetNative.isNotEmpty && candCn == targetNative) {
        score += 60;
      }

      // 年份一致性校验
      if (targetYear > 1960 && c.year > 1960) {
        final dy = (c.year - targetYear).abs();
        if (dy == 0) {
          score += 30;
        } else if (dy == 1) {
          score += 15;
        } else if (dy >= 4) {
          score -= 25;
        }
      }

      // 剧场版与 TV 载体一致性加分
      final candIsMovie = c.rawMetaTags.contains('剧场版') ||
          c.categories.contains('剧场版') ||
          c.totalEpisodes == 1;
      if (targetIsMovie == candIsMovie) {
        score += 10;
      }

      // 有简中译名优先
      if (c.titleCn.trim().isNotEmpty && c.titleCn.trim() != c.titleOriginal.trim()) {
        score += 8;
      }

      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }

    // 低于最低匹配阈值时不乱配（保留原日文/罗马音名更稳妥）
    if (best == null || bestScore < 45) return null;
    return best;
  }

  // ==================== 磁盘缓存与中文映射持久化 ====================

  final Map<int, AniListCnMapping> _cnMapCache = {};
  bool _cnMapLoaded = false;

  File _apiCacheFile(String name) =>
      File(p.join(cacheManager.rootDir.path, name));

  File get _cnMapFile =>
      File(p.join(cacheManager.rootDir.path, 'anilist_bgm_cn_map_v1.json'));

  String _rankingCacheKey({
    required String category,
    required String sortMode,
    required String allSubMode,
    AnimeSeasonQuarter? pastQuarter,
  }) {
    if (category == 'past') {
      final pq = pastQuarter ?? AnimeSeasonQuarter.latestCompleted();
      return 'anilist_v44_rank_${sortMode}_past_${pq.key}.json';
    }
    if (category == 'all') {
      return 'anilist_v44_rank_${sortMode}_all_$allSubMode.json';
    }
    return 'anilist_v44_rank_${sortMode}_$category.json';
  }

  Future<Map<int, AniListCnMapping>> loadCnMappingCache() async {
    if (_cnMapLoaded) return _cnMapCache;
    _cnMapLoaded = true;
    try {
      final file = _cnMapFile;
      if (!file.existsSync()) return _cnMapCache;
      final raw = jsonDecode(await file.readAsString());
      if (raw is Map<String, dynamic>) {
        for (final entry in raw.entries) {
          if (entry.value is Map<String, dynamic>) {
            final item = AniListCnMapping.fromJson(
              entry.value as Map<String, dynamic>,
            );
            if (item.anilistId > 0) {
              _cnMapCache[item.anilistId] = item;
            }
          }
        }
      }
    } catch (_) {}
    return _cnMapCache;
  }

  Future<void> saveCnMappingCache() async {
    try {
      final map = <String, dynamic>{
        for (final e in _cnMapCache.entries) e.key.toString(): e.value.toJson(),
      };
      final file = _cnMapFile;
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(map), flush: true);
      if (file.existsSync()) await file.delete();
      await tmp.rename(file.path);
    } catch (_) {}
  }

  AniListCnMapping? getCachedCnMapping(int anilistId) => _cnMapCache[anilistId];

  void putCnMapping(AniListCnMapping mapping) {
    if (mapping.anilistId > 0) {
      _cnMapCache[mapping.anilistId] = mapping;
    }
  }

  Future<List<AniListMediaEntry>> fetchRanking(
    String category, {
    String sortMode = 'heat',
    String allSubMode = 'trending',
    AnimeSeasonQuarter? pastQuarter,
    int perPage = 50,
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    await loadCnMappingCache();

    final payload = buildRankingGraphQLRequest(
      category: category,
      sortMode: sortMode,
      allSubMode: allSubMode,
      pastQuarter: pastQuarter,
      perPage: perPage,
    );
    final uri = Uri.parse(endpoint.trim().isEmpty
        ? 'https://graphql.anilist.co'
        : endpoint.trim());

    final resp = await ProxyHttpClient.postWithRetry(
      uri,
      headers: _headers,
      body: jsonEncode(payload),
      timeout: const Duration(seconds: 12),
    );
    if (resp.statusCode != 200) {
      throw HttpException('AniList HTTP ${resp.statusCode}');
    }
    final body = utf8.decode(resp.bodyBytes);
    final parsed = parseGraphQLRankingJson(body, categoryTag: category);
    if (parsed.isNotEmpty) {
      try {
        final cacheFile = _apiCacheFile(
          _rankingCacheKey(
            category: category,
            sortMode: sortMode,
            allSubMode: allSubMode,
            pastQuarter: pastQuarter,
          ),
        );
        await cacheFile.writeAsString(body, flush: true);
      } catch (_) {}
    }
    return parsed;
  }

  Future<List<AniListMediaEntry>?> readCachedRanking(
    String category, {
    String sortMode = 'heat',
    String allSubMode = 'trending',
    AnimeSeasonQuarter? pastQuarter,
  }) async {
    await loadCnMappingCache();
    try {
      final f = _apiCacheFile(
        _rankingCacheKey(
          category: category,
          sortMode: sortMode,
          allSubMode: allSubMode,
          pastQuarter: pastQuarter,
        ),
      );
      if (!f.existsSync()) return null;
      final body = await f.readAsString();
      return parseGraphQLRankingJson(body, categoryTag: category);
    } catch (_) {
      return null;
    }
  }

  /// 将 AniList 条目列表按当前已缓存的中文映射转为统一 RemoteAnimeEntry 列表
  List<RemoteAnimeEntry> applyCnMappings(List<AniListMediaEntry> entries) {
    return entries
        .map((m) => m.toRemoteAnimeEntry(cnMatch: _cnMapCache[m.anilistId]))
        .toList();
  }

  /// 后台限并发批量向 Bangumi 补全简体中文标题、简介与 subjectId（分批回调 UI，不阻塞首屏渲染）
  Future<void> enrichWithBangumiChinese({
    required List<AniListMediaEntry> entries,
    required BangumiService bangumiService,
    int maxItems = 30,
    int concurrency = 3,
    void Function(Map<int, AniListCnMapping> updated)? onBatchUpdated,
  }) async {
    await loadCnMappingCache();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    const ttlMs = 14 * 24 * 3600 * 1000;

    final pending = <AniListMediaEntry>[];
    for (final m in entries.take(maxItems)) {
      if (m.titleNative.trim().isEmpty && m.titleRomaji.trim().isEmpty) {
        continue;
      }
      final cached = _cnMapCache[m.anilistId];
      if (cached != null &&
          cached.bangumiId > 0 &&
          (nowMs - cached.updatedAt) < ttlMs) {
        continue;
      }
      pending.add(m);
    }
    if (pending.isEmpty) return;

    bool dirty = false;
    final step = concurrency.clamp(1, 5);
    for (int i = 0; i < pending.length; i += step) {
      final batch = pending.sublist(
        i,
        (i + step > pending.length) ? pending.length : i + step,
      );
      final batchHits = <int, AniListCnMapping>{};

      await Future.wait(
        batch.map((media) async {
          try {
            final query = media.titleNative.trim().isNotEmpty
                ? media.titleNative.trim()
                : media.titleRomaji.trim();
            final candidates = await bangumiService
                .searchSubjectCandidatesForMatch(query, limit: 5)
                .timeout(const Duration(seconds: 7));
            final matched = matchBestBangumiCandidate(media, candidates);
            if (matched != null && (matched.bangumiId ?? 0) > 0) {
              final mapping = AniListCnMapping(
                anilistId: media.anilistId,
                bangumiId: matched.bangumiId!,
                titleCn: matched.titleCn.trim().isNotEmpty
                    ? matched.titleCn.trim()
                    : media.fallbackDisplayTitle,
                summary: matched.description.trim(),
                airDate: matched.airTime.trim(),
                posterUrl: matched.posterUrl.trim(),
                updatedAt: nowMs,
              );
              _cnMapCache[media.anilistId] = mapping;
              batchHits[media.anilistId] = mapping;
              dirty = true;
            }
          } catch (_) {
            // 单条匹配失败不影响其余条目与榜单展示
          }
        }),
      );

      if (batchHits.isNotEmpty) {
        onBatchUpdated?.call(batchHits);
      }
    }

    if (dirty) {
      await saveCnMappingCache();
    }
  }

  /// 按单部作品原名即时补齐 Bangumi subjectId（供用户提前点进详情页时按需兜底）
  Future<AniListCnMapping?> resolveSingleMapping({
    required int? anilistId,
    required String originalTitle,
    required String fallbackTitle,
    required int year,
    required BangumiService bangumiService,
  }) async {
    await loadCnMappingCache();
    if (anilistId != null && anilistId > 0) {
      final cached = _cnMapCache[anilistId];
      if (cached != null && cached.bangumiId > 0) return cached;
    }
    final query = originalTitle.trim().isNotEmpty
        ? originalTitle.trim()
        : fallbackTitle.trim();
    if (query.isEmpty) return null;

    try {
      final candidates = await bangumiService
          .searchSubjectCandidatesForMatch(query, limit: 5)
          .timeout(const Duration(seconds: 8));
      final probe = AniListMediaEntry(
        anilistId: anilistId ?? 0,
        titleNative: query,
        titleRomaji: fallbackTitle,
        seasonYear: year,
      );
      final matched = matchBestBangumiCandidate(probe, candidates);
      if (matched != null && (matched.bangumiId ?? 0) > 0) {
        final mapping = AniListCnMapping(
          anilistId: anilistId ?? 0,
          bangumiId: matched.bangumiId!,
          titleCn: matched.titleCn.trim().isNotEmpty
              ? matched.titleCn.trim()
              : fallbackTitle,
          summary: matched.description.trim(),
          airDate: matched.airTime.trim(),
          posterUrl: matched.posterUrl.trim(),
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        if (anilistId != null && anilistId > 0) {
          _cnMapCache[anilistId] = mapping;
          await saveCnMappingCache();
        }
        return mapping;
      }
    } catch (_) {}
    return null;
  }
}
