import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/anime_models.dart';
import '../cache/temp_cache_manager.dart';
import '../network/cached_image_provider.dart';
import '../network/proxy_http_client.dart';

/// 历史/当季新番季度描述符（支持从当前年份回溯至 2010 年的 1月冬 / 4月春 / 7月夏 / 10月秋）
class AnimeSeasonQuarter {
  const AnimeSeasonQuarter({required this.year, required this.quarter})
      : assert(quarter >= 1 && quarter <= 4);

  final int year;
  final int quarter; // 1=冬(1月), 2=春(4月), 3=夏(7月), 4=秋(10月)

  int get startMonth => (quarter - 1) * 3 + 1;
  int get endMonth => quarter * 3;

  String get seasonChar => switch (quarter) {
        1 => '冬',
        2 => '春',
        3 => '夏',
        _ => '秋',
      };

  String get monthTag => switch (quarter) {
        1 => '1月',
        2 => '4月',
        3 => '7月',
        _ => '10月',
      };

  String get shortLabel => '$year年$seasonChar';
  String get fullLabel => '$year年$seasonChar季';
  String get pillLabel => '$seasonChar($monthTag)';
  String get key => '${year}_q$quarter';

  String get startDateStr =>
      '$year-${startMonth.toString().padLeft(2, '0')}-01';

  String get endDateStr {
    final lastDay = DateTime(year, endMonth + 1, 0).day;
    return '$year-${endMonth.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';
  }

  bool isAfter(AnimeSeasonQuarter other) {
    if (year != other.year) return year > other.year;
    return quarter > other.quarter;
  }

  AnimeSeasonQuarter previous() {
    if (quarter > 1) {
      return AnimeSeasonQuarter(year: year, quarter: quarter - 1);
    }
    return AnimeSeasonQuarter(year: year - 1, quarter: 4);
  }

  static AnimeSeasonQuarter current([DateTime? now]) {
    final d = now ?? DateTime.now();
    final q = ((d.month - 1) ~/ 3) + 1;
    return AnimeSeasonQuarter(year: d.year, quarter: q);
  }

  /// 默认「过去季度」：当前季度之前的上一个已完结季度
  static AnimeSeasonQuarter latestCompleted([DateTime? now]) {
    return current(now).previous();
  }

  /// 支持从当前年份一路回溯至 2010 年
  static List<int> supportedYears([DateTime? now, int minYear = 2010]) {
    final maxY = (now ?? DateTime.now()).year;
    return [for (int y = maxY; y >= minYear; y--) y];
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AnimeSeasonQuarter &&
          other.year == year &&
          other.quarter == quarter;

  @override
  int get hashCode => Object.hash(year, quarter);

  @override
  String toString() => fullLabel;
}

/// 真实番剧元数据对象（V3.8 强化：含评分人数、原始元标签与纯正日番校验）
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
  final int ratingTotal; // Bangumi rating.total，用于过滤冷门无人评分条目
  final int collectionTotal; // 收藏/在看热度参考
  final int year;
  final String airDateStr; // YYYY-MM-DD，用于严格过滤尚未开播与超期老番
  final int airDay; // 0=周日, 1=周一 ... 6=周六
  final String airTime;
  final String posterUrl; // 高清竖版封面
  final String? bannerUrl; // 16:9 高清横版剧照 / Banner（仅由 AniList 补充图片 URL）
  final int totalEpisodes;
  final List<String> categories;
  final List<String> rawMetaTags; // 原始 Bangumi meta_tags + tags 名称，供纯正日番二次清洗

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
    this.ratingTotal = 0,
    this.collectionTotal = 0,
    this.year = 2026,
    this.airDateStr = '',
    required this.airDay,
    required this.airTime,
    required this.posterUrl,
    this.bannerUrl,
    this.totalEpisodes = 12,
    required this.categories,
    this.rawMetaTags = const [],
  });

  /// 判断是否包含真实中文字符（排除纯日文假名或纯英文）
  static bool containsHanzi(String text) {
    return RegExp(r'[\u4E00-\u9FFF]').hasMatch(text);
  }

  /// 判断是否包含日文平假名或片假名
  static bool containsJapaneseKana(String text) {
    return RegExp(r'[\u3040-\u309F\u30A0-\u30FF]').hasMatch(text);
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
    // 至少已经开播满 12 小时，确保有真实片源可播
    final cutoff = DateTime.now().subtract(const Duration(hours: 12));
    return !parsed.isAfter(cutoff);
  }

  /// V3.8 首页 Hero 严格时效校验：开播日期必须在近 1 年内（杜绝 2009 等历史老番混入首屏）
  bool isWithinRecentOneYear({DateTime? referenceDate}) {
    final now = referenceDate ?? DateTime.now();
    final parsed = DateTime.tryParse(airDateStr.trim());
    if (parsed == null) return false;
    final earliest = now.subtract(const Duration(days: 366));
    final latest = now.subtract(const Duration(hours: 12));
    return !parsed.isBefore(earliest) && !parsed.isAfter(latest);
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
        ratingTotal: ratingTotal,
        collectionTotal: collectionTotal,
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
        rawMetaTags: rawMetaTags,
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
        'ratingTotal': ratingTotal,
        'collectionTotal': collectionTotal,
        'year': year,
        'airDateStr': airDateStr,
        'airDay': airDay,
        'airTime': airTime,
        'posterUrl': posterUrl,
        'bannerUrl': bannerUrl,
        'totalEpisodes': totalEpisodes,
        'categories': categories,
        'rawMetaTags': rawMetaTags,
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
        ratingTotal: (json['ratingTotal'] as num?)?.toInt() ?? 0,
        collectionTotal: (json['collectionTotal'] as num?)?.toInt() ?? 0,
        year: json['year'] as int? ?? 2026,
        airDateStr: json['airDateStr'] as String? ?? '',
        airDay: json['airDay'] as int? ?? 1,
        airTime: json['airTime'] as String? ?? '23:00',
        posterUrl: json['posterUrl'] as String? ?? '',
        bannerUrl: json['bannerUrl'] as String?,
        totalEpisodes: json['totalEpisodes'] as int? ?? 12,
        categories: ((json['categories'] as List?) ?? const ['all'])
            .cast<String>(),
        rawMetaTags: ((json['rawMetaTags'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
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

/// V3.8「纯正日番精选过滤器」：统一清洗国漫/美漫/韩漫/动态漫/幼儿/泡面番与低分冷门垃圾条目
class AnimeContentFilter {
  static const Set<String> blockedRegionOrFormatTags = {
    '国产',
    '中国',
    '中国大陆',
    '中国台湾',
    '中国香港',
    '国漫',
    '欧美',
    '美国',
    '英国',
    '法国',
    '加拿大',
    '俄罗斯',
    '韩国',
    '动态漫画',
    '动态漫',
    '布袋戏',
    '幼儿',
    '少儿',
    '儿童',
    '低幼',
    '泡面番',
    '泡面',
    '里番',
    'hentai',
  };

  static const List<String> _blockedTitleKeywords = [
    '动态漫',
    '动态漫画',
    '布袋戏',
    '熊出没',
    '喜羊羊',
    '猪猪侠',
    '宝宝巴士',
    '汪汪队',
    '小猪佩奇',
    '超级飞侠',
    '奥飞',
    '泡面番',
    '国产',
    '国漫',
  ];

  /// 校验单条番剧是否为纯正日本动画（排除国漫、欧美、韩国、动态漫、布袋戏、幼儿、泡面番）
  static bool isPureJapaneseAnime(
    RemoteAnimeEntry entry, {
    Set<String> verifiedJapaneseIds = const {},
  }) {
    final allTags = <String>[
      ...entry.rawMetaTags,
      ...entry.categories,
    ].map((e) => e.trim().toLowerCase()).where((e) => e.isNotEmpty).toList();

    // 1. 强拦截：只要带有任何非日番/动态漫/幼儿/泡面番标签，直接剔除
    for (final tag in allTags) {
      for (final blocked in blockedRegionOrFormatTags) {
        if (tag == blocked || tag.contains(blocked)) {
          return false;
        }
      }
    }

    // 2. 标题/简介关键词黑名单（兜底 /calendar 无 meta_tags 的情况）
    final textToScan =
        '${entry.titleCn} ${entry.titleOriginal}'.toLowerCase();
    for (final kw in _blockedTitleKeywords) {
      if (textToScan.contains(kw)) {
        return false;
      }
    }

    // 3. 若明确包含 Bangumi '日本' 标签，或已在日本 TV 索引中核验过，直接放行
    if (allTags.contains('日本') || verifiedJapaneseIds.contains(entry.id)) {
      return true;
    }

    // 4. 针对 /calendar 等缺少 meta_tags 的条目，通过原名语种特征清洗：
    final orig = entry.titleOriginal.trim();
    final cn = entry.titleCn.trim();

    // 原名含日文平/片假名 -> 确定为日番
    if (RemoteAnimeEntry.containsJapaneseKana(orig)) {
      return true;
    }

    // 原名含韩文谚文 -> 剔除韩漫
    if (RegExp(r'[\uAC00-\uD7AF]').hasMatch(orig)) {
      return false;
    }

    // 原名含汉字但无任何假名：
    if (RemoteAnimeEntry.containsHanzi(orig)) {
      // 国漫通常原名与中文名完全相同，或中文名为空（纯简体中文名）
      if (cn.isEmpty || orig == cn) {
        return false;
      }
      // 日文纯汉字原名（如 銀魂 / 氷菓 / 化物語）通常与简体中文译名存在繁简/异体字差异 -> 放行
      return true;
    }

    // 纯拉丁字母原名（如 ONE PIECE / SPY×FAMILY / BLEACH vs 冷门欧美短片）：
    // 若有评分人数且极少且分数偏低，视为冷门欧美杂番剔除
    if (entry.ratingTotal > 0 && entry.ratingTotal < 15 && entry.numericScore < 6.8) {
      return false;
    }
    return true;
  }

  /// 是否属于远古开播的超长篇年番（如 1999 年开播的《海贼王》或 1996 年《柯南》）
  static bool isLongRunningOldStart(
    RemoteAnimeEntry entry, {
    DateTime? referenceDate,
  }) {
    final now = referenceDate ?? DateTime.now();
    final parsed = DateTime.tryParse(entry.airDateStr.trim());
    if (parsed != null) {
      return parsed.isBefore(now.subtract(const Duration(days: 540)));
    }
    return entry.year > 0 && entry.year <= now.year - 2;
  }

  /// 榜单专用清洗与优质 TOP 5 保护：
  /// 1. 严格剔除非日番/幼儿/动态漫/泡面番；
  /// 2. 优先将高口碑、足够评分人数（ratingTotal >= 30 且 score >= 5.5）的条目排入前排，杜绝冷门低分霸占 TOP 05。
  static List<RemoteAnimeEntry> filterAndPrioritizeRanking(
    List<RemoteAnimeEntry> raw, {
    bool strictJapanese = true,
    int minRatingTotalForTop = 30,
    double minScoreForTop = 5.5,
  }) {
    final seen = <String>{};
    final topQualified = <RemoteAnimeEntry>[];
    final fallback = <RemoteAnimeEntry>[];

    for (final entry in raw) {
      if (seen.contains(entry.id)) continue;
      if (strictJapanese && !isPureJapaneseAnime(entry)) continue;
      seen.add(entry.id);

      final hasEnoughVotes = entry.ratingTotal >= minRatingTotalForTop;
      final hasGoodScore = entry.numericScore >= minScoreForTop;
      final legacyNoVoteInfo =
          entry.ratingTotal == 0 && entry.numericScore >= 6.8;

      if ((hasEnoughVotes && hasGoodScore) || legacyNoVoteInfo) {
        topQualified.add(entry);
      } else if (entry.numericScore == 0.0 || entry.numericScore >= 4.8) {
        fallback.add(entry);
      }
    }

    return [...topQualified, ...fallback];
  }

  /// 每日更新表清洗：支持「仅日番 / 全部」，并自动将 1999 年等超长篇旧开播年番后置，避免霸占新番第一格
  static List<RemoteAnimeEntry> cleanScheduleEntries(
    List<RemoteAnimeEntry> raw, {
    required bool onlyJapanese,
    Set<String> verifiedJapaneseIds = const {},
    bool pushLongRunningToEnd = true,
    DateTime? referenceDate,
  }) {
    final seen = <String>{};
    final fresh = <RemoteAnimeEntry>[];
    final longRunning = <RemoteAnimeEntry>[];

    for (final entry in raw) {
      if (seen.contains(entry.id)) continue;
      if (onlyJapanese &&
          !isPureJapaneseAnime(
            entry,
            verifiedJapaneseIds: verifiedJapaneseIds,
          )) {
        continue;
      }
      seen.add(entry.id);

      if (pushLongRunningToEnd &&
          isLongRunningOldStart(entry, referenceDate: referenceDate)) {
        longRunning.add(entry);
      } else {
        fresh.add(entry);
      }
    }
    return [...fresh, ...longRunning];
  }
}

/// Bangumi 公开 API 客户端（V3.8：默认锁定日本动画 meta_tags，支持全历史季度检索与纯正日番清洗）
class BangumiService {
  BangumiService({
    required this.cacheManager,
    this.baseUrl = 'https://api.bgm.tv',
  });

  final TempCacheManager cacheManager;
  String baseUrl;

  static const _headers = {
    'User-Agent': 'PrivateAnimeTerminal/3.8 (Windows Desktop)',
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
      await _writeApiCache('bgm_v38_calendar.json', body);
      return parseCalendarJson(body);
    } finally {
      client.close();
    }
  }

  /// 2. 获取真实纯正日番简中榜单（最多 50 部）：
  /// season（本季度排名） | past（指定历史季度） | all（总排行） | movie（剧场排行）
  Future<List<RemoteAnimeEntry>> fetchRanking(
    String category, {
    AnimeSeasonQuarter? pastQuarter,
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final uri = Uri.parse('${_trimSlash(baseUrl)}/v0/search/subjects?limit=50');
    final now = DateTime.now();
    final todayStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    final effectivePast = pastQuarter ?? AnimeSeasonQuarter.latestCompleted(now);
    final cacheKey = category == 'past'
        ? 'bgm_v38_rank_past_${effectivePast.key}.json'
        : 'bgm_v38_rank_$category.json';

    final filter = <String, dynamic>{
      'type': [2], // 2 = Anime
      'meta_tags': ['日本'],
    };
    String sort = 'rank';

    if (category == 'season' || category == 'seasonal') {
      // 当前季度/近 5 个月内已开播的日本 TV 新番（按热度排序）
      final start = DateTime(now.year, now.month - 5, 1);
      final startStr =
          '${start.year}-${start.month.toString().padLeft(2, '0')}-01';
      filter['meta_tags'] = ['日本', 'TV'];
      filter['air_date'] = ['>=$startStr', '<=$todayStr'];
      sort = 'heat';
    } else if (category == 'past') {
      // 指定历史季度的日本 TV 番剧
      filter['meta_tags'] = ['日本', 'TV'];
      filter['air_date'] = [
        '>=${effectivePast.startDateStr}',
        '<=${effectivePast.endDateStr}',
      ];
      sort = effectivePast.year >= now.year - 1 ? 'heat' : 'rank';
    } else if (category == 'movie') {
      filter['meta_tags'] = ['日本', '剧场版'];
      filter['air_date'] = ['<=$todayStr'];
      sort = 'rank';
    } else {
      // all / top 总排行（历史高分纯正日番）
      filter['meta_tags'] = ['日本'];
      filter['air_date'] = ['<=$todayStr'];
      sort = 'rank';
    }

    Future<List<RemoteAnimeEntry>> postQuery(Map<String, dynamic> f) async {
      final payload = jsonEncode({'sort': sort, 'filter': f});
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
        await _writeApiCache(cacheKey, body);
        final parsed = parseSearchSubjectsJson(body, categoryTag: category);
        return AnimeContentFilter.filterAndPrioritizeRanking(parsed);
      } finally {
        client.close();
      }
    }

    var results = await postQuery(filter);
    // 若同时加 'TV' 导致结果偏少（如部分早期年份标签不全），优雅放宽为仅 ['日本'] 再检索一次
    if (results.length < 8 &&
        (category == 'season' || category == 'seasonal' || category == 'past')) {
      final relaxed = Map<String, dynamic>.from(filter)..['meta_tags'] = ['日本'];
      try {
        final broader = await postQuery(relaxed);
        if (broader.length > results.length) {
          results = broader;
        }
      } catch (_) {}
    }
    return results;
  }

  /// 按任意历史季度拉取番剧（用于「更新表」全历史年份/季度选择器：2010 年至今）
  Future<List<RemoteAnimeEntry>> fetchSeasonAnime({
    required int year,
    required int startMonth,
    required int endMonth,
    bool onlyJapanese = true,
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final suffix = onlyJapanese ? 'jp' : 'all';
    final cacheName = 'bgm_v38_season_${year}_${startMonth}_$suffix.json';
    final uri = Uri.parse('${_trimSlash(baseUrl)}/v0/search/subjects?limit=50');
    final lastDay = DateTime(year, endMonth + 1, 0).day;
    final startStr = '$year-${startMonth.toString().padLeft(2, '0')}-01';
    final endStr =
        '$year-${endMonth.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';

    final filter = <String, dynamic>{
      'type': [2],
      'air_date': ['>=$startStr', '<=$endStr'],
      if (onlyJapanese) 'meta_tags': ['日本', 'TV'],
    };

    Future<List<RemoteAnimeEntry>> queryOnce(Map<String, dynamic> f) async {
      final payload = jsonEncode({'sort': 'heat', 'filter': f});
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
            .timeout(const Duration(seconds: 16));
        if (resp.statusCode == 200) {
          final body = utf8.decode(resp.bodyBytes);
          await _writeApiCache(cacheName, body);
          final parsed = parseSearchSubjectsJson(
            body,
            categoryTag: 'season_${year}_$startMonth',
          );
          return AnimeContentFilter.cleanScheduleEntries(
            parsed,
            onlyJapanese: onlyJapanese,
            pushLongRunningToEnd: false,
          );
        }
      } catch (_) {} finally {
        client.close();
      }
      return const [];
    }

    var live = await queryOnce(filter);
    if (live.length < 8 && onlyJapanese) {
      final relaxed = Map<String, dynamic>.from(filter)..['meta_tags'] = ['日本'];
      final broader = await queryOnce(relaxed);
      if (broader.length > live.length) {
        live = broader;
      }
    }
    if (live.isNotEmpty) return live;

    final cached = await _readApiCache(cacheName);
    if (cached != null) {
      final parsed = parseSearchSubjectsJson(
        cached,
        categoryTag: 'season_${year}_$startMonth',
      );
      return AnimeContentFilter.cleanScheduleEntries(
        parsed,
        onlyJapanese: onlyJapanese,
        pushLongRunningToEnd: false,
      );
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
    final raw = await _readApiCache('bgm_v38_calendar.json');
    if (raw == null) return null;
    try {
      return parseCalendarJson(raw);
    } catch (_) {
      return null;
    }
  }

  Future<List<RemoteAnimeEntry>?> readCachedRanking(
    String category, {
    AnimeSeasonQuarter? pastQuarter,
  }) async {
    final effectivePast = pastQuarter ?? AnimeSeasonQuarter.latestCompleted();
    final cacheKey = category == 'past'
        ? 'bgm_v38_rank_past_${effectivePast.key}.json'
        : 'bgm_v38_rank_$category.json';
    final raw = await _readApiCache(cacheKey);
    if (raw == null) return null;
    try {
      final parsed = parseSearchSubjectsJson(raw, categoryTag: category);
      return AnimeContentFilter.filterAndPrioritizeRanking(parsed);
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
        final ratingTotal = (ratingObj?['total'] as num?)?.toInt() ?? 0;
        final colObj = rawItem['collection'] as Map<String, dynamic>?;
        final doing = (colObj?['doing'] as num?)?.toInt() ?? 0;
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
                : (nameCn.isNotEmpty
                    ? '$nameCn（$airDate 开播）'
                    : '$nameOrig · $airDate 开播'),
            score: score,
            numericScore: scoreNum,
            ratingTotal: ratingTotal,
            collectionTotal: doing > 0 ? doing : ratingTotal,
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
      final ratingTotal = (ratingObj?['total'] as num?)?.toInt() ?? 0;
      final colObj = item['collection'] as Map<String, dynamic>?;
      final colTotal = ((colObj?['doing'] as num?)?.toInt() ?? 0) +
          ((colObj?['collect'] as num?)?.toInt() ?? 0) +
          ((colObj?['wish'] as num?)?.toInt() ?? 0);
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

      // 完整收集原始 meta_tags 与高票 tags，用于纯正日番二次清洗
      final rawMeta = <String>[];
      final metaTags = (item['meta_tags'] as List?) ?? const [];
      for (final t in metaTags) {
        final s = t.toString().trim();
        if (s.isNotEmpty) rawMeta.add(s);
      }
      final rawTags = (item['tags'] as List?) ?? const [];
      for (final t in rawTags.take(12)) {
        if (t is Map<String, dynamic>) {
          final n = (t['name'] as String? ?? '').trim();
          if (n.isNotEmpty) rawMeta.add(n);
        }
      }

      // 提取展示用中文类型标签（从 meta_tags 取前 3 个短中文标签）
      final displayTags = <String>[];
      for (final t in metaTags) {
        final s = t.toString().trim();
        if (s.length >= 2 &&
            s.length <= 5 &&
            RemoteAnimeEntry.containsHanzi(s) &&
            s != '日本' &&
            s != 'TV') {
          displayTags.add(s);
        }
        if (displayTags.length >= 3) break;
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
          ratingTotal: ratingTotal,
          collectionTotal: colTotal > 0 ? colTotal : ratingTotal,
          year: year,
          airDateStr: dateStr,
          airDay: airDay,
          airTime: dateStr.isNotEmpty ? dateStr : '$year',
          posterUrl: poster,
          totalEpisodes: eps > 0 ? eps : 12,
          categories: ['all', categoryTag, ...displayTags],
          rawMetaTags: rawMeta,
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
