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

  /// V4.4.1：严格使用中文映射 + 内置超级长篇兜底，绝不将 AniList 原始英文 description 裸露到界面
  RemoteAnimeEntry toRemoteAnimeEntry({AniListCnMapping? cnMatch}) {
    final builtin = AniListService.lookupBuiltinCnFallback(this);
    final effectiveCn = (cnMatch != null && cnMatch.titleCn.trim().isNotEmpty)
        ? cnMatch
        : builtin;

    final hasCn = effectiveCn != null && effectiveCn.titleCn.trim().isNotEmpty;
    final resolvedTitle =
        hasCn ? effectiveCn.titleCn.trim() : fallbackDisplayTitle;
    final resolvedOrig = titleNative.trim().isNotEmpty
        ? titleNative.trim()
        : (titleRomaji.trim().isNotEmpty ? titleRomaji.trim() : resolvedTitle);
    // 严格通过中文简介净化守卫，绝不透出英文或纯日文简介
    final resolvedDesc = sanitizeChineseSummary(effectiveCn?.summary);
    final resolvedDate =
        (effectiveCn != null && effectiveCn.airDate.trim().isNotEmpty)
            ? effectiveCn.airDate.trim()
            : airDate;
    final translatedGenres = genres
        .map(AniListService.translateGenre)
        .where((g) => g.isNotEmpty)
        .toList();
    final isMovie = format.toUpperCase() == 'MOVIE';
    final effectiveEps = episodes > 0 ? episodes : (isMovie ? 1 : 12);
    final bgmId =
        (effectiveCn != null && effectiveCn.bangumiId > 0)
            ? effectiveCn.bangumiId
            : null;
    final resolvedId = bgmId != null ? 'bgm_$bgmId' : 'ani_$anilistId';

    return RemoteAnimeEntry(
      id: resolvedId,
      bangumiId: bgmId,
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
      posterUrl:
          posterUrl.isNotEmpty ? posterUrl : (effectiveCn?.posterUrl ?? ''),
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
}

/// V4.4.1 AniList GraphQL 现代化实时流行排行服务：
/// - 强制 `status_in: [RELEASING, FINISHED]` 剔除未开播占位番（如 2027 预告条目）
/// - 15 分钟磁盘缓存 + 优先级队列非阻塞全量 50 条中文化（Top 5 -> 6..20 -> 21..50，并发 6）
/// - 多关键词回退匹配（native -> 去季号 native -> romaji -> english）+ 常见长篇内置中文映射兜底
class AniListService {
  AniListService({
    required this.cacheManager,
    this.endpoint = 'https://graphql.anilist.co',
  });

  final TempCacheManager cacheManager;
  String endpoint;

  static const _headers = {
    'User-Agent': 'ArkACG/4.4.1 (Windows Desktop)',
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
      status_in: [RELEASING, FINISHED],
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
      coverImage {
        large
        medium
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

  /// 常见超长篇/英文原名兜底映射（避免 `ONE PIECE` 等极短通用词被 Bangumi 搜索漏匹配）
  static const Map<String, ({int bgmId, String cn, String summary})>
      _knownTitleFallbacks = {
    'onepiece': (
      bgmId: 975,
      cn: '航海王',
      summary: '拥有财富、名声、权力，这世界上的一切的男人「海贼王」哥尔·D·罗杰，在临死前的一句话让全世界的人们趋之若鹜奔向大海。草帽小子路飞与伙伴们由此踏上伟大航路的冒险旅程。',
    ),
    'naruto': (
      bgmId: 3425,
      cn: '火影忍者',
      summary: '在木叶隐村，体内封印着九尾妖狐的少年漩涡鸣人，立志成为村里最伟大的火影，并与同伴们在羁绊与磨砺中不断成长。',
    ),
    'narutoshippuden': (
      bgmId: 2782,
      cn: '火影忍者 疾风传',
      summary: '经历两年半修行归来的漩涡鸣人，与木叶伙伴携手对抗晓组织并追寻昔日挚友佐助的脚步。',
    ),
    'bleach': (
      bgmId: 1600,
      cn: '死神',
      summary: '天生能看见灵体的高中生黑崎一护意外获得死神之力，为了守护家人与现世踏上斩虚与尸魂界之战。',
    ),
    '名探偵コナン': (
      bgmId: 899,
      cn: '名侦探柯南',
      summary: '高中生侦探工藤新一被神秘黑衣组织灌下毒药而身体缩小，化名江户川柯南寄居毛利侦探事务所，一边侦破离奇案件一边追查组织真相。',
    ),
    'detectiveconan': (
      bgmId: 899,
      cn: '名侦探柯南',
      summary: '高中生侦探工藤新一被神秘黑衣组织灌下毒药而身体缩小，化名江户川柯南寄居毛利侦探事务所，一边侦破离奇案件一边追查组织真相。',
    ),
    'ドラえもん': (
      bgmId: 18692,
      cn: '哆啦A梦',
      summary: '来自22世纪的猫型机器人哆啦A梦，用四次元口袋里的神奇道具帮助小学生野比大雄应对日常烦恼与奇幻冒险。',
    ),
    'doraemon': (
      bgmId: 18692,
      cn: '哆啦A梦',
      summary: '来自22世纪的猫型机器人哆啦A梦，用四次元口袋里的神奇道具帮助小学生野比大雄应对日常烦恼与奇幻冒险。',
    ),
    'クレヨンしんちゃん': (
      bgmId: 24823,
      cn: '蜡笔小新',
      summary: '春日部双叶幼稚园的五岁男孩野原新之助与家人朋友们爆笑温馨的日常生活物语。',
    ),
    'ポケットモンスター': (
      bgmId: 3019,
      cn: '宝可梦',
      summary: '少年少女与形形色色的宝可梦结伴同行，在广阔世界中展开冒险、对战与成长的旅程。',
    ),
  };

  /// 按常见长篇/英文名兜底表命中内置中文映射
  static AniListCnMapping? lookupBuiltinCnFallback(AniListMediaEntry media) {
    final keys = [
      normalizeTitleForMatch(media.titleNative),
      normalizeTitleForMatch(media.titleRomaji),
      normalizeTitleForMatch(media.titleEnglish),
    ];
    for (final k in keys) {
      if (k.isEmpty) continue;
      final hit = _knownTitleFallbacks[k];
      if (hit != null) {
        return AniListCnMapping(
          anilistId: media.anilistId,
          bangumiId: hit.bgmId,
          titleCn: hit.cn,
          summary: hit.summary,
          airDate: media.airDate,
          posterUrl: media.posterUrl,
        );
      }
    }
    return null;
  }

  static String translateGenre(String raw) => _genreCnMap[raw.trim()] ?? raw.trim();

  static String quarterToAniListSeason(int quarter) {
    return switch (quarter) {
      1 => 'WINTER',
      2 => 'SPRING',
      3 => 'SUMMER',
      _ => 'FALL',
    };
  }

  /// 构造 AniList GraphQL 排行请求载荷（包含 `status_in: [RELEASING, FINISHED]` 过滤未播占位番）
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

  /// 解析 AniList GraphQL 排行响应 JSON（二次守卫过滤 NOT_YET_RELEASED 未开播条目）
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
      final status = (raw['status'] as String? ?? '').trim().toUpperCase();
      if (status == 'NOT_YET_RELEASED' || status == 'CANCELLED') continue;

      final titleMap = raw['title'] as Map<String, dynamic>? ?? const {};
      final nativeTitle = (titleMap['native'] as String? ?? '').trim();
      final romajiTitle = (titleMap['romaji'] as String? ?? '').trim();
      final englishTitle = (titleMap['english'] as String? ?? '').trim();
      final coverMap = raw['coverImage'] as Map<String, dynamic>? ?? const {};
      final poster = (coverMap['large'] as String? ??
              coverMap['extraLarge'] as String? ??
              coverMap['medium'] as String? ??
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
          status: status,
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

  /// 剥离季号/副标题后缀，生成高命中率二次搜索候选词
  static List<String> buildFallbackBangumiQueries(AniListMediaEntry media) {
    final queries = <String>[];
    final seen = <String>{};

    void add(String raw) {
      final q = raw.trim();
      if (q.length < 2) return;
      final key = q.toLowerCase();
      if (seen.add(key)) queries.add(q);
    }

    String stripSeasonAndSub(String s) {
      var out = s
          .replaceAll(RegExp(r'[～~〜].*[～~〜]'), ' ')
          .replaceAll(
            RegExp(
              r'\s*(?:第[0-9一二三四五六七八九十]+[期季部]|Season\s*\d+|\d+(?:st|nd|rd|th)\s+Season|Part\s*\d+|Cour\s*\d+|Final\s+Season)\s*$',
              caseSensitive: false,
            ),
            '',
          )
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (out.length > 36 && out.contains(' ')) {
        out = out.split(' ').take(4).join(' ').trim();
      }
      return out;
    }

    // 1. 首选精确日文原名
    add(media.titleNative);
    // 2. 去掉季号/长副标题的日文主名
    if (media.titleNative.isNotEmpty) {
      add(stripSeasonAndSub(media.titleNative));
    }
    // 3. 罗马音主名 & 英文主名回退
    if (media.titleRomaji.isNotEmpty) {
      add(stripSeasonAndSub(media.titleRomaji));
    }
    if (media.titleEnglish.isNotEmpty) {
      add(stripSeasonAndSub(media.titleEnglish));
    }
    return queries;
  }

  /// 从 Bangumi 搜索候选中挑选与 AniList 条目最匹配的简中条目（纯静态可单测）
  static RemoteAnimeEntry? matchBestBangumiCandidate(
    AniListMediaEntry media,
    List<RemoteAnimeEntry> candidates,
  ) {
    if (candidates.isEmpty) return null;
    final targetNative = normalizeTitleForMatch(media.titleNative);
    final targetRomaji = normalizeTitleForMatch(media.titleRomaji);
    final targetEnglish = normalizeTitleForMatch(media.titleEnglish);
    final strippedQueries = buildFallbackBangumiQueries(media)
        .map(normalizeTitleForMatch)
        .where((s) => s.length >= 2)
        .toList();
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
          score += (78 - lenDiff * 2).clamp(32, 78);
        }
      }
      if (targetRomaji.isNotEmpty &&
          (candOrig == targetRomaji || candOrig.contains(targetRomaji))) {
        score += 72;
      }
      if (targetEnglish.isNotEmpty &&
          (candOrig == targetEnglish || candCn == targetEnglish)) {
        score += 70;
      }
      if (score == 0) {
        for (final sq in strippedQueries) {
          if (candOrig.isNotEmpty &&
              (candOrig == sq || candOrig.contains(sq) || sq.contains(candOrig))) {
            score += 55;
            break;
          }
        }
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
          score -= 20;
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
      if (c.titleCn.trim().isNotEmpty &&
          c.titleCn.trim() != c.titleOriginal.trim()) {
        score += 10;
      }

      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }

    if (best == null || bestScore < 42) return null;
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
      return 'anilist_v441_rank_${sortMode}_past_${pq.key}.json';
    }
    if (category == 'all') {
      return 'anilist_v441_rank_${sortMode}_all_$allSubMode.json';
    }
    return 'anilist_v441_rank_${sortMode}_$category.json';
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
    Duration? maxAge,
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
      if (maxAge != null &&
          DateTime.now().difference(f.lastModifiedSync()) > maxAge) {
        return null;
      }
      final body = await f.readAsString();
      return parseGraphQLRankingJson(body, categoryTag: category);
    } catch (_) {
      return null;
    }
  }

  /// 将 AniList 条目列表按当前已缓存的中文映射（+ 内置兜底）转为统一 RemoteAnimeEntry 列表
  List<RemoteAnimeEntry> applyCnMappings(List<AniListMediaEntry> entries) {
    return entries
        .map((m) => m.toRemoteAnimeEntry(cnMatch: _cnMapCache[m.anilistId]))
        .toList();
  }

  Future<AniListCnMapping?> _matchSingleEntryWithFallback(
    AniListMediaEntry media,
    BangumiService bangumiService,
    int nowMs,
  ) async {
    // 1. 优先命中内置超级长篇映射（如 ONE PIECE -> 航海王），避免无谓搜索
    final builtin = lookupBuiltinCnFallback(media);
    if (builtin != null) {
      return AniListCnMapping(
        anilistId: media.anilistId,
        bangumiId: builtin.bangumiId,
        titleCn: builtin.titleCn,
        summary: builtin.summary,
        airDate: builtin.airDate,
        posterUrl: builtin.posterUrl,
        updatedAt: nowMs,
      );
    }

    // 2. 多关键词回退检索：精确 native -> 去季号 native -> romaji -> english
    final queries = buildFallbackBangumiQueries(media);
    for (final q in queries.take(3)) {
      try {
        final candidates = await bangumiService
            .searchSubjectCandidatesForMatch(q, limit: 6)
            .timeout(const Duration(seconds: 7));
        final matched = matchBestBangumiCandidate(media, candidates);
        if (matched != null && (matched.bangumiId ?? 0) > 0) {
          final cleanSummary = sanitizeChineseSummary(matched.description);
          return AniListCnMapping(
            anilistId: media.anilistId,
            bangumiId: matched.bangumiId!,
            titleCn: matched.titleCn.trim().isNotEmpty
                ? matched.titleCn.trim()
                : media.fallbackDisplayTitle,
            summary: cleanSummary,
            airDate: matched.airTime.trim(),
            posterUrl: matched.posterUrl.trim(),
            updatedAt: nowMs,
          );
        }
      } catch (_) {
        // 单次关键词失败继续尝试下一个回退词
      }
    }
    return null;
  }

  /// V4.4.1 优先级队列非阻塞全量中文化（先 Top 5 轮播 -> 再 6–20 可见区 -> 最后 21–50 其余条目，并发 6）
  Future<void> enrichWithBangumiChinese({
    required List<AniListMediaEntry> entries,
    required BangumiService bangumiService,
    int maxItems = 50,
    int concurrency = 6,
    void Function(Map<int, AniListCnMapping> updated)? onBatchUpdated,
  }) async {
    await loadCnMappingCache();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    const ttlMs = 14 * 24 * 3600 * 1000;

    final capped = entries.take(maxItems).toList();
    bool isPending(AniListMediaEntry m) {
      if (m.titleNative.trim().isEmpty &&
          m.titleRomaji.trim().isEmpty &&
          m.titleEnglish.trim().isEmpty) {
        return false;
      }
      final cached = _cnMapCache[m.anilistId];
      if (cached != null &&
          cached.bangumiId > 0 &&
          (nowMs - cached.updatedAt) < ttlMs) {
        return false;
      }
      return true;
    }

    // 分三层优先级队列：Tier1 Top 5 轮播 -> Tier2 6..20 列表可见区 -> Tier3 21..50
    final tier1 = capped.take(5).where(isPending).toList();
    final tier2 = capped.skip(5).take(15).where(isPending).toList();
    final tier3 = capped.skip(20).where(isPending).toList();

    bool dirty = false;
    final step = concurrency.clamp(1, 8);

    Future<void> runTier(List<AniListMediaEntry> list, int batchSize) async {
      for (int i = 0; i < list.length; i += batchSize) {
        final batch = list.sublist(
          i,
          (i + batchSize > list.length) ? list.length : i + batchSize,
        );
        final batchHits = <int, AniListCnMapping>{};

        await Future.wait(
          batch.map((media) async {
            final mapping = await _matchSingleEntryWithFallback(
              media,
              bangumiService,
              nowMs,
            );
            if (mapping != null) {
              _cnMapCache[media.anilistId] = mapping;
              batchHits[media.anilistId] = mapping;
              dirty = true;
            }
          }),
        );

        if (batchHits.isNotEmpty) {
          onBatchUpdated?.call(batchHits);
        }
      }
    }

    await runTier(tier1, 5);
    await runTier(tier2, step);
    await runTier(tier3, step);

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
    final probe = AniListMediaEntry(
      anilistId: anilistId ?? 0,
      titleNative: originalTitle.trim().isNotEmpty
          ? originalTitle.trim()
          : fallbackTitle.trim(),
      titleRomaji: fallbackTitle.trim(),
      seasonYear: year,
    );
    final mapping = await _matchSingleEntryWithFallback(
      probe,
      bangumiService,
      DateTime.now().millisecondsSinceEpoch,
    );
    if (mapping != null && anilistId != null && anilistId > 0) {
      _cnMapCache[anilistId] = mapping;
      await saveCnMappingCache();
    }
    return mapping;
  }
}
