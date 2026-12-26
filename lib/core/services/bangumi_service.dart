import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/anime_models.dart';
import '../cache/temp_cache_manager.dart';
import '../network/cached_image_provider.dart';
import '../network/proxy_http_client.dart';

/// V4.4.1 统一中文简介净化守卫：
/// - 剥离 HTML 标签与 Bangumi 附带的 `[简介原文]` / `【日文原文】` 原文段落
/// - 拦截裸露的整段英文简介（如 AniList 原始 description）与纯日文简介（高假名占比、缺少中文句式）
/// - 若无有效中文简介则返回空串 `''`，由 UI 统一展示简洁中文占位提示，彻底杜绝中/日/英混排割裂
String sanitizeChineseSummary(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';

  // 1. 剥离 HTML 与压缩空白
  var text = raw
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll(RegExp(r'\r?\n+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.isEmpty) return '';

  // 2. 若夹带 `[简介原文]` / `【日文原文】` 等标记，仅保留其前面的中文段
  final origMarker = RegExp(
    r'(?:\[|【)\s*(?:简介原文|簡介原文|原文简介|原文簡介|日文原文|原文)\s*(?:\]|】)',
  ).firstMatch(text);
  if (origMarker != null) {
    text = text.substring(0, origMarker.start).trim();
    if (text.isEmpty) return '';
  }

  // 3. 语言成分统计：汉字 / 日文假名 / 拉丁字母
  int hanCount = 0;
  int kanaCount = 0;
  int latinCount = 0;
  for (final code in text.runes) {
    if ((code >= 0x4E00 && code <= 0x9FFF) ||
        (code >= 0x3400 && code <= 0x4DBF)) {
      hanCount++;
    } else if ((code >= 0x3040 && code <= 0x309F) ||
        (code >= 0x30A0 && code <= 0x30FF) ||
        (code >= 0xFF66 && code <= 0xFF9F)) {
      kanaCount++;
    } else if ((code >= 0x41 && code <= 0x5A) ||
        (code >= 0x61 && code <= 0x7A)) {
      latinCount++;
    }
  }

  // 3a. 无汉字或英文占主导（如 AniList 原始英文简介）直接过滤
  if (hanCount < 4) return '';
  if (latinCount > 24 && latinCount > hanCount * 2) return '';

  // 3b. 纯日文简介拦截（日文段落假名占比通常 30%~65%；正常中文即使含专有名词假名占比也极低）
  final cjkTotal = hanCount + kanaCount;
  if (kanaCount >= 6 && cjkTotal > 0 && (kanaCount / cjkTotal) >= 0.22) {
    return '';
  }

  return text;
}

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
    'User-Agent': 'ArkACG/4.1 (Windows Desktop)',
    'Accept': 'application/json',
  };

  /// 1. 获取每日放送周表 (/calendar)
  Future<List<RemoteAnimeEntry>> fetchCalendar() async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final uri = Uri.parse('${_trimSlash(baseUrl)}/calendar');
    final resp = await ProxyHttpClient.getWithRetry(
      uri,
      headers: _headers,
      timeout: const Duration(seconds: 12),
    );
    if (resp.statusCode != 200) {
      throw HttpException('Bangumi /calendar HTTP ${resp.statusCode}');
    }
    final body = utf8.decode(resp.bodyBytes);
    await _writeApiCache('bgm_v38_calendar.json', body);
    return parseCalendarJson(body);
  }

  /// V4.1.2 构造 Bangumi 官方真排行浏览接口 URL：
  /// - 总排行 (`all` / `top`): `GET /v0/subjects?type=2&sort=rank&limit=50&offset={offset}`
  /// - 剧场排行 (`movie`): `GET /v0/subjects?type=2&cat=3&sort=rank&limit=50&offset={offset}`
  static Uri buildBrowseRankingUri(
    String baseUrl, {
    required String category,
    int limit = 50,
    int offset = 0,
  }) {
    final base = _trimSlash(baseUrl);
    final queryParams = <String, String>{
      'type': '2',
      if (category == 'movie') 'cat': '3',
      'sort': 'rank',
      'limit': '$limit',
      'offset': '$offset',
    };
    return Uri.parse('$base/v0/subjects').replace(queryParameters: queryParams);
  }

  /// V4.1.2 / V4.2 / V4.4 构造季度与人气热度排行 `POST /v0/search/subjects` 请求体：
  /// - `sortMode == 'heat'`（人气热度）：使用 `sort: "heat"` 按 Bangumi 热度/收藏人气降序
  /// - `sortMode == 'rank'`（口碑评分）：使用 `sort: "rank"` 并强制携带 `filter.rank: [">0"]`
  /// - `eraFilter`：`all`（全历史）| `recent3`（近 3 年）| `recent10`（近 10 年），用于总排行/剧场排行避开老番霸榜
  static Map<String, dynamic> buildSearchRankingPayload({
    required String category,
    required DateTime now,
    AnimeSeasonQuarter? pastQuarter,
    String sortMode = 'rank',
    String eraFilter = 'all',
    bool relaxedMetaTags = false,
  }) {
    final todayStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final effectivePast = pastQuarter ?? AnimeSeasonQuarter.latestCompleted(now);
    final isHeat = sortMode == 'heat';
    final eraStartStr = switch (eraFilter) {
      'recent3' => '${now.year - 3}-01-01',
      'recent10' => '${now.year - 10}-01-01',
      _ => null,
    };

    final filter = <String, dynamic>{
      'type': [2],
      'meta_tags': relaxedMetaTags ? ['日本'] : ['日本', 'TV'],
    };
    String sort = isHeat ? 'heat' : 'rank';

    if (category == 'season' || category == 'seasonal') {
      final start = DateTime(now.year, now.month - 5, 1);
      final startStr =
          '${start.year}-${start.month.toString().padLeft(2, '0')}-01';
      filter['air_date'] = ['>=$startStr', '<=$todayStr'];
      sort = isHeat ? 'heat' : 'rank';
    } else if (category == 'past') {
      filter['air_date'] = [
        '>=${effectivePast.startDateStr}',
        '<=${effectivePast.endDateStr}',
      ];
      sort = isHeat ? 'heat' : 'rank';
    } else if (category == 'movie') {
      filter['meta_tags'] = ['日本', '剧场版'];
      filter['air_date'] = eraStartStr != null
          ? ['>=$eraStartStr', '<=$todayStr']
          : ['<=$todayStr'];
      sort = isHeat ? 'heat' : 'rank';
    } else {
      filter['meta_tags'] = ['日本'];
      filter['air_date'] = eraStartStr != null
          ? ['>=$eraStartStr', '<=$todayStr']
          : ['<=$todayStr'];
      sort = isHeat ? 'heat' : 'rank';
    }

    if (sort == 'rank') {
      filter['rank'] = ['>0'];
    }

    return {'sort': sort, 'filter': filter};
  }

  /// V4.2 剧场版「人气热度」合并器：
  /// 以 `["日本", "剧场版"]` 为主，并兼容补充高热度单话流媒体动画长片（`WEB` + `totalEpisodes == 1`，
  /// 避免漏掉如《超时空辉夜姬》等非传统院线首发的热门动画电影），按人气热度去重降序并输出至 [targetCount] 部。
  static List<RemoteAnimeEntry> mergeMovieHeatWithWebFilms({
    required List<RemoteAnimeEntry> theatricalMovies,
    required List<RemoteAnimeEntry> webCandidates,
    int targetCount = 50,
  }) {
    final merged = <RemoteAnimeEntry>[];
    final seenIds = <String>{};

    bool isShortOrPromo(RemoteAnimeEntry e) {
      final hay = '${e.titleCn} ${e.titleOriginal} ${e.rawMetaTags.join(' ')}'
          .toLowerCase();
      return hay.contains('短片') ||
          hay.contains('泡面番') ||
          hay.contains('pv') ||
          hay.contains('cm') ||
          hay.contains(' mv') ||
          hay.contains('宣传片');
    }

    for (final e in theatricalMovies) {
      if (!AnimeContentFilter.isPureJapaneseAnime(e)) continue;
      if (seenIds.add(e.id)) {
        merged.add(e);
      }
    }

    for (final e in webCandidates) {
      if (seenIds.contains(e.id)) continue;
      if (!AnimeContentFilter.isPureJapaneseAnime(e)) continue;
      // 仅补充单话高热流媒体动画电影长片（排除多集 WEB 连载与冷门短片）
      if (e.totalEpisodes != 1) continue;
      if (isShortOrPromo(e)) continue;
      if (e.ratingTotal > 0 && e.ratingTotal < 25) continue;
      if (e.numericScore > 0 && e.numericScore < 5.5) continue;
      seenIds.add(e.id);
      merged.add(e);
    }

    merged.sort((a, b) {
      final byCol = b.collectionTotal.compareTo(a.collectionTotal);
      if (byCol != 0) return byCol;
      final byVotes = b.ratingTotal.compareTo(a.ratingTotal);
      if (byVotes != 0) return byVotes;
      return b.numericScore.compareTo(a.numericScore);
    });
    return merged.take(targetCount).toList();
  }

  /// V4.1.2 过滤后自动分页补齐收集器（最多翻 [maxPages] 页，每页 [pageSize] 条，按 id 去重并凑满 [targetCount] 部）
  static Future<List<RemoteAnimeEntry>> collectFilteredRankingPages({
    required Future<List<RemoteAnimeEntry>> Function(int offset) fetchPage,
    int targetCount = 50,
    int pageSize = 50,
    int maxPages = 3,
    bool strictJapanese = true,
  }) async {
    final collected = <RemoteAnimeEntry>[];
    final seenIds = <String>{};

    for (int page = 0; page < maxPages && collected.length < targetCount; page++) {
      final rawPage = await fetchPage(page * pageSize);
      if (rawPage.isEmpty) break;

      final filtered = AnimeContentFilter.filterAndPrioritizeRanking(
        rawPage,
        strictJapanese: strictJapanese,
      );
      for (final entry in filtered) {
        if (seenIds.add(entry.id)) {
          collected.add(entry);
          if (collected.length >= targetCount) break;
        }
      }

      if (rawPage.length < pageSize) break;
    }

    return collected.take(targetCount).toList();
  }

  /// 2. 获取真实纯正日番简中榜单（V4.4 支持 `sortMode`: `'rank'` | `'heat'` 与年代快选 `eraFilter`: `'all'` | `'recent3'` | `'recent10'`）
  Future<List<RemoteAnimeEntry>> fetchRanking(
    String category, {
    AnimeSeasonQuarter? pastQuarter,
    String sortMode = 'rank',
    String eraFilter = 'all',
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final now = DateTime.now();
    final effectivePast = pastQuarter ?? AnimeSeasonQuarter.latestCompleted(now);
    final normalizedMode = sortMode == 'heat' ? 'heat' : 'rank';
    final normalizedEra =
        (category == 'all' || category == 'top' || category == 'movie') &&
                (eraFilter == 'recent3' || eraFilter == 'recent10')
            ? eraFilter
            : 'all';
    final eraSuffix = normalizedEra == 'all' ? '' : '_$normalizedEra';
    final cacheKey = category == 'past'
        ? 'bgm_v42_rank_${normalizedMode}_past_${effectivePast.key}.json'
        : 'bgm_v42_rank_${normalizedMode}_$category$eraSuffix.json';

    // A. 口碑评分模式 + 全历史下的「总排行」&「剧场排行」：直连 Bangumi 官方真排行浏览接口 + 最多 3 页分页补齐
    if (normalizedMode == 'rank' &&
        normalizedEra == 'all' &&
        (category == 'all' || category == 'top' || category == 'movie')) {
      final results = await collectFilteredRankingPages(
        targetCount: 50,
        pageSize: 50,
        maxPages: 3,
        fetchPage: (offset) async {
          final uri = buildBrowseRankingUri(
            baseUrl,
            category: category,
            limit: 50,
            offset: offset,
          );
          final resp = await ProxyHttpClient.getWithRetry(
            uri,
            headers: _headers,
            timeout: const Duration(seconds: 15),
          );
          if (resp.statusCode != 200) {
            throw HttpException('Bangumi browse ranking HTTP ${resp.statusCode}');
          }
          final body = utf8.decode(resp.bodyBytes);
          return parseSearchSubjectsJson(body, categoryTag: category);
        },
      );

      if (results.isNotEmpty) {
        await _writeApiCache(
          cacheKey,
          jsonEncode(results.map((e) => e.toJson()).toList()),
        );
      }
      return results;
    }

    // 通用 POST /v0/search/subjects 分页拉取闭包
    // Bangumi /v0/search/subjects 服务端单页实际硬上限为 20 条，故显式以 pageSize=20 连续翻页凑满 50 条
    Future<List<RemoteAnimeEntry>> postSearchPages(
      Map<String, dynamic> payloadMap, {
      int maxPages = 4,
      int targetCount = 50,
    }) async {
      const searchPageSize = 20;
      final payload = jsonEncode(payloadMap);
      return collectFilteredRankingPages(
        targetCount: targetCount,
        pageSize: searchPageSize,
        maxPages: maxPages,
        fetchPage: (offset) async {
          final uri = Uri.parse(
            '${_trimSlash(baseUrl)}/v0/search/subjects?limit=$searchPageSize&offset=$offset',
          );
          final resp = await ProxyHttpClient.postWithRetry(
            uri,
            headers: {..._headers, 'Content-Type': 'application/json'},
            body: payload,
            timeout: const Duration(seconds: 15),
          );
          if (resp.statusCode != 200) {
            throw HttpException('Bangumi ranking HTTP ${resp.statusCode}');
          }
          final body = utf8.decode(resp.bodyBytes);
          return parseSearchSubjectsJson(body, categoryTag: category);
        },
      );
    }

    // B. 人气热度模式下的「剧场排行」：主查 ["日本", "剧场版"] + 并发补充高热单话 WEB 流媒体动画电影并按热度去重合并
    if (normalizedMode == 'heat' && category == 'movie') {
      final todayStr =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final eraStartStr = switch (normalizedEra) {
        'recent3' => '${now.year - 3}-01-01',
        'recent10' => '${now.year - 10}-01-01',
        _ => null,
      };
      final theatricalPayload = buildSearchRankingPayload(
        category: 'movie',
        now: now,
        sortMode: 'heat',
        eraFilter: normalizedEra,
      );
      final webFilmPayload = <String, dynamic>{
        'sort': 'heat',
        'filter': <String, dynamic>{
          'type': [2],
          'meta_tags': ['日本', 'WEB'],
          'air_date': eraStartStr != null
              ? ['>=$eraStartStr', '<=$todayStr']
              : ['<=$todayStr'],
        },
      };

      final (theatrical, webRaw) = await (
        postSearchPages(theatricalPayload, maxPages: 4, targetCount: 55),
        postSearchPages(webFilmPayload, maxPages: 2, targetCount: 40)
            .catchError((_) => const <RemoteAnimeEntry>[]),
      ).wait;

      final merged = mergeMovieHeatWithWebFilms(
        theatricalMovies: theatrical,
        webCandidates: webRaw,
        targetCount: 50,
      );

      if (merged.isNotEmpty) {
        await _writeApiCache(
          cacheKey,
          jsonEncode(merged.map((e) => e.toJson()).toList()),
        );
      }
      return merged;
    }

    // C. 人气热度「总排行」、带年代过滤的「总排行/剧场排行」或任意模式的「本季度 / 过去季度」
    var results = await postSearchPages(
      buildSearchRankingPayload(
        category: category,
        now: now,
        pastQuarter: effectivePast,
        sortMode: normalizedMode,
        eraFilter: normalizedEra,
        relaxedMetaTags: false,
      ),
      maxPages: (category == 'all' || category == 'top' || category == 'movie')
          ? 4
          : 3,
    );
    if (results.length < 12 &&
        (category == 'season' || category == 'seasonal' || category == 'past')) {
      try {
        final broader = await postSearchPages(
          buildSearchRankingPayload(
            category: category,
            now: now,
            pastQuarter: effectivePast,
            sortMode: normalizedMode,
            relaxedMetaTags: true,
          ),
          maxPages: 3,
        );
        if (broader.length > results.length) {
          results = broader;
        }
      } catch (_) {}
    }

    if (results.isNotEmpty) {
      await _writeApiCache(
        cacheKey,
        jsonEncode(results.map((e) => e.toJson()).toList()),
      );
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
      try {
        final resp = await ProxyHttpClient.postWithRetry(
          uri,
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: payload,
          timeout: const Duration(seconds: 14),
        );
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
      } catch (_) {}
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
    final resp = await ProxyHttpClient.postWithRetry(
      uri,
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: payload,
      timeout: const Duration(seconds: 11),
    );
    if (resp.statusCode != 200) return const [];
    return parseSearchSubjectsJson(
      utf8.decode(resp.bodyBytes),
      categoryTag: 'search',
    );
  }

  /// 供 AniList -> Bangumi 中文映射使用的轻量原名检索（不落盘缓存，超时短）
  Future<List<RemoteAnimeEntry>> searchSubjectCandidatesForMatch(
    String keyword, {
    int limit = 5,
  }) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    final uri = Uri.parse(
      '${_trimSlash(baseUrl)}/v0/search/subjects?limit=${limit.clamp(1, 10)}',
    );
    final payload = jsonEncode({
      'keyword': q,
      'sort': 'match',
      'filter': {'type': [2]},
    });
    final resp = await ProxyHttpClient.postWithRetry(
      uri,
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: payload,
      timeout: const Duration(seconds: 7),
    );
    if (resp.statusCode != 200) return const [];
    return parseSearchSubjectsJson(
      utf8.decode(resp.bodyBytes),
      categoryTag: 'search',
    );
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
    String sortMode = 'rank',
    String eraFilter = 'all',
    Duration? maxAge,
  }) async {
    final effectivePast = pastQuarter ?? AnimeSeasonQuarter.latestCompleted();
    final normalizedMode = sortMode == 'heat' ? 'heat' : 'rank';
    final normalizedEra =
        (category == 'all' || category == 'top' || category == 'movie') &&
                (eraFilter == 'recent3' || eraFilter == 'recent10')
            ? eraFilter
            : 'all';
    final eraSuffix = normalizedEra == 'all' ? '' : '_$normalizedEra';
    final cacheKey = category == 'past'
        ? 'bgm_v42_rank_${normalizedMode}_past_${effectivePast.key}.json'
        : 'bgm_v42_rank_${normalizedMode}_$category$eraSuffix.json';
    final raw = await _readApiCache(cacheKey, maxAge: maxAge);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map<String, dynamic>>()
            .map(RemoteAnimeEntry.fromJson)
            .toList();
      }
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
      final summary = sanitizeChineseSummary(item['summary'] as String?);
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

  Future<String?> _readApiCache(String name, {Duration? maxAge}) async {
    try {
      final f = File(p.join(cacheManager.rootDir.path, 'api_cache', name));
      if (!f.existsSync()) return null;
      if (maxAge != null) {
        final modified = f.lastModifiedSync();
        if (DateTime.now().difference(modified) > maxAge) {
          return null;
        }
      }
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  static String _trimSlash(String url) =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  static String cacheKeyForUrl(String url) =>
      md5.convert(utf8.encode(url)).toString();

  // ==================== V4.0: 分类多维检索 / 分页搜索 / 官方详情接口 ====================

  static const int _maxBundleCacheEntries = 48;
  final LinkedHashMap<int, BangumiSubjectBundle> _bundleCache =
      LinkedHashMap<int, BangumiSubjectBundle>();

  /// V4.2 分类页「形式 / 载体」选项映射到 Bangumi `filter.meta_tags`
  static String? formatMetaTagFor(String formatFilter) {
    return switch (formatFilter.trim()) {
      'TV 番剧' || 'TV' => 'TV',
      '剧场版' => '剧场版',
      'OVA / 特别篇' || 'OVA' => 'OVA',
      'WEB 动画' || 'WEB' => 'WEB',
      _ => null,
    };
  }

  /// V4.2 构造分类页多维组合筛选 `POST /v0/search/subjects` 请求体（支持 形式 × 题材多选 × 公司 × 年份 × 排序 × 仅日番）
  static Map<String, dynamic> buildCategorySearchPayload({
    String formatFilter = '全部',
    List<String> tags = const [],
    String? studioTag,
    String yearFilter = '全部',
    String sortBy = 'heat',
    bool onlyJapanese = true,
  }) {
    final apiSort = switch (sortBy) {
      'score' => 'rank',
      'latest' => 'heat',
      _ => 'heat',
    };
    final dateRange = _dateRangeForYearFilter(yearFilter);
    final formatTag = formatMetaTagFor(formatFilter);
    final metaTags = <String>[
      if (onlyJapanese) '日本',
      ?formatTag,
    ];
    final tagList = <String>[
      ...tags.where((t) => t.trim().isNotEmpty && t != '全部'),
      if (studioTag != null && studioTag.trim().isNotEmpty) studioTag.trim(),
    ];
    final filter = <String, dynamic>{
      'type': [2],
      if (metaTags.isNotEmpty) 'meta_tags': metaTags,
      if (tagList.isNotEmpty) 'tag': tagList,
      'air_date': ?dateRange,
      if (apiSort == 'rank') 'rank': ['>0'],
    };
    return {'sort': apiSort, 'filter': filter};
  }

  /// 解析分类页响应：HTTP 非 200 时显式抛出 HttpException，严禁静默吞错伪装为 0 结果
  static ({List<RemoteAnimeEntry> items, int total}) parseCategoryResponseOrThrow({
    required int statusCode,
    required List<int> bodyBytes,
    required bool onlyJapanese,
    String categoryTag = 'category',
  }) {
    final body = utf8.decode(bodyBytes, allowMalformed: true);
    if (statusCode != 200) {
      final snippet = body.trim().replaceAll(RegExp(r'\s+'), ' ');
      final shortSnippet =
          snippet.length > 80 ? '${snippet.substring(0, 80)}...' : snippet;
      throw HttpException(
        'Bangumi API 返回 HTTP $statusCode${shortSnippet.isNotEmpty ? ' ($shortSnippet)' : ''}',
      );
    }
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final total = (decoded['total'] as num?)?.toInt() ?? 0;
    final parsed = parseSearchSubjectsJson(body, categoryTag: categoryTag);
    final cleaned = onlyJapanese
        ? parsed.where((e) => AnimeContentFilter.isPureJapaneseAnime(e)).toList()
        : parsed;
    return (items: cleaned, total: total);
  }

  /// 分类页多维组合筛选（直连 POST /v0/search/subjects，支持形式/载体、制作公司别名回退与仅日番过滤）
  Future<BangumiPagedResult> fetchCategoryAnime({
    String formatFilter = '全部',
    List<String> tags = const [],
    String? studio,
    String yearFilter = '全部',
    String sortBy = 'heat', // 'heat' | 'score' | 'latest'
    bool onlyJapanese = true,
    int limit = 20,
    int offset = 0,
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final effectiveLimit = limit.clamp(1, 20);
    final studioAliases = (studio != null && studio.trim().isNotEmpty && studio != '全部')
        ? StudioAliasMapper.aliasesFor(studio.trim())
        : const <String>[];

    Future<({List<RemoteAnimeEntry> items, int total})> queryWithStudioTag(
      String? studioTag,
      int reqOffset,
    ) async {
      final uri = Uri.parse(
        '${_trimSlash(baseUrl)}/v0/search/subjects?limit=$effectiveLimit&offset=$reqOffset',
      );
      final payload = jsonEncode(
        buildCategorySearchPayload(
          formatFilter: formatFilter,
          tags: tags,
          studioTag: studioTag,
          yearFilter: yearFilter,
          sortBy: sortBy,
          onlyJapanese: onlyJapanese,
        ),
      );
      final resp = await ProxyHttpClient.postWithRetry(
        uri,
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: payload,
        timeout: const Duration(seconds: 10),
      );
      return parseCategoryResponseOrThrow(
        statusCode: resp.statusCode,
        bodyBytes: resp.bodyBytes,
        onlyJapanese: onlyJapanese,
        categoryTag: 'category',
      );
    }

    if (studioAliases.isEmpty) {
      final primary = await queryWithStudioTag(null, offset);
      final items = _applyClientSortIfNeeded(primary.items, sortBy);
      return BangumiPagedResult(
        items: items,
        total: primary.total,
        hasMore: offset + effectiveLimit < primary.total && primary.items.isNotEmpty,
      );
    }

    // 先查主别名；若首屏命中偏少则自动尝试备选别名并按 id 去重合并
    final primary = await queryWithStudioTag(studioAliases.first, offset);
    final merged = <RemoteAnimeEntry>[...primary.items];
    final seen = merged.map((e) => e.id).toSet();
    int total = primary.total;

    if (offset == 0 && merged.length < 6 && studioAliases.length > 1) {
      for (final alt in studioAliases.skip(1)) {
        try {
          final res = await queryWithStudioTag(alt, 0);
          if (res.total > total) total = res.total;
          for (final it in res.items) {
            if (seen.add(it.id)) merged.add(it);
          }
          if (merged.length >= effectiveLimit) break;
        } catch (_) {
          // 备选别名补充失败不覆盖主别名结果
        }
      }
    }

    final sorted = _applyClientSortIfNeeded(merged, sortBy);
    return BangumiPagedResult(
      items: sorted,
      total: total > sorted.length ? total : sorted.length,
      hasMore: offset + effectiveLimit < total && primary.items.isNotEmpty,
    );
  }

  /// 搜索结果页分页检索（支持 仅日番/全部、年份快选、相关度/热度/评分/最新）
  Future<BangumiPagedResult> searchAnimePaged({
    required String keyword,
    bool onlyJapanese = true,
    String yearFilter = '全部',
    String sortBy = 'match', // 'match' | 'heat' | 'score' | 'latest'
    int limit = 20,
    int offset = 0,
  }) async {
    final q = keyword.trim();
    if (q.isEmpty) {
      return const BangumiPagedResult(items: [], total: 0, hasMore: false);
    }
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final effectiveLimit = limit.clamp(1, 20);
    final apiSort = switch (sortBy) {
      'heat' => 'heat',
      'score' => 'rank',
      'latest' => 'match',
      _ => 'match',
    };
    final dateRange = _dateRangeForYearFilter(yearFilter);
    final uri = Uri.parse(
      '${_trimSlash(baseUrl)}/v0/search/subjects?limit=$effectiveLimit&offset=$offset',
    );
    final filter = <String, dynamic>{
      'type': [2],
      if (onlyJapanese) 'meta_tags': ['日本'],
      'air_date': ?dateRange,
    };
    final payload = jsonEncode({
      'keyword': q,
      'sort': apiSort,
      'filter': filter,
    });
    final resp = await ProxyHttpClient.postWithRetry(
      uri,
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: payload,
      timeout: const Duration(seconds: 10),
    );
    final res = parseCategoryResponseOrThrow(
      statusCode: resp.statusCode,
      bodyBytes: resp.bodyBytes,
      onlyJapanese: onlyJapanese,
      categoryTag: 'search',
    );
    final sorted = _applyClientSortIfNeeded(res.items, sortBy);
    return BangumiPagedResult(
      items: sorted,
      total: res.total,
      hasMore: offset + effectiveLimit < res.total && res.items.isNotEmpty,
    );
  }

  /// V4.0/V4.1.1 播放页下滑详细资料（并发直连 Bangumi 官方 4 个 v0 接口，支持半开断连自动重连重试与强制重拉）
  Future<BangumiSubjectBundle> fetchSubjectDetailBundle(
    int subjectId, {
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      _bundleCache.remove(subjectId);
    } else {
      final cached = _bundleCache.remove(subjectId);
      if (cached != null) {
        _bundleCache[subjectId] = cached;
        return cached;
      }
    }
    await ProxyHttpClient.refreshSystemProxyIfNeeded(force: forceRefresh);
    final base = _trimSlash(baseUrl);
    Object? firstError;

    Future<dynamic> safeGetJson(String path) async {
      try {
        final resp = await ProxyHttpClient.getWithRetry(
          Uri.parse('$base$path'),
          headers: _headers,
          timeout: const Duration(seconds: 9),
        );
        if (resp.statusCode != 200) {
          firstError ??= HttpException('Bangumi 详情接口返回 HTTP ${resp.statusCode}');
          return null;
        }
        return jsonDecode(utf8.decode(resp.bodyBytes));
      } catch (e) {
        firstError ??= e;
        return null;
      }
    }

    final results = await Future.wait([
      safeGetJson('/v0/subjects/$subjectId'),
      safeGetJson('/v0/subjects/$subjectId/characters'),
      safeGetJson('/v0/subjects/$subjectId/persons'),
      safeGetJson('/v0/subjects/$subjectId/relations'),
    ]);

    final detail = results[0] is Map<String, dynamic>
        ? BangumiSubjectDetail.fromJson(results[0] as Map<String, dynamic>)
        : null;
    final characters = results[1] is List
        ? BangumiCharacterItem.parseList(results[1] as List)
        : const <BangumiCharacterItem>[];
    final staff = results[2] is List
        ? BangumiStaffItem.parseList(results[2] as List)
        : const <BangumiStaffItem>[];
    final relations = results[3] is List
        ? BangumiRelationItem.parseAnimeRelations(results[3] as List)
        : const <BangumiRelationItem>[];

    final bundle = BangumiSubjectBundle(
      subjectId: subjectId,
      detail: detail,
      characters: characters,
      staff: staff,
      relations: relations,
    );
    if (bundle.isEmpty && firstError != null) {
      Error.throwWithStackTrace(firstError!, StackTrace.current);
    }
    if (detail != null ||
        characters.isNotEmpty ||
        staff.isNotEmpty ||
        relations.isNotEmpty) {
      _bundleCache[subjectId] = bundle;
      while (_bundleCache.length > _maxBundleCacheEntries) {
        _bundleCache.remove(_bundleCache.keys.first);
      }
    }
    return bundle;
  }

  static List<String>? _dateRangeForYearFilter(String yearFilter) {
    return switch (yearFilter) {
      '2026' => ['>=2026-01-01', '<=2026-12-31'],
      '2025' => ['>=2025-01-01', '<=2025-12-31'],
      '2024' => ['>=2024-01-01', '<=2024-12-31'],
      '2020–2024' => ['>=2020-01-01', '<=2024-12-31'],
      '2015–2019' => ['>=2015-01-01', '<=2019-12-31'],
      '2010–2014' => ['>=2010-01-01', '<=2014-12-31'],
      '2010以前' => ['<=2009-12-31'],
      _ => null,
    };
  }

  static List<RemoteAnimeEntry> _applyClientSortIfNeeded(
    List<RemoteAnimeEntry> list,
    String sortBy,
  ) {
    if (sortBy != 'latest') return list;
    final copy = List<RemoteAnimeEntry>.from(list);
    copy.sort((a, b) => b.airDateStr.compareTo(a.airDateStr));
    return copy;
  }
}

/// 分页查询结果模型
class BangumiPagedResult {
  const BangumiPagedResult({
    required this.items,
    required this.total,
    required this.hasMore,
  });

  final List<RemoteAnimeEntry> items;
  final int total;
  final bool hasMore;
}

/// 制作公司中/英/日/昵称智能别名映射表（避免 Bangumi 标签命名差异导致搜空）
class StudioAliasMapper {
  static const Map<String, List<String>> _aliasTable = {
    'MAPPA': ['MAPPA'],
    '京都动画': ['京都动画', '京阿尼', '京都アニメーション'],
    'ufotable': ['ufotable', '飞碟社'],
    'BONES': ['BONES', '骨头社', 'ボンズ'],
    'WIT STUDIO': ['WIT STUDIO', '霸权社'],
    'CloverWorks': ['CloverWorks'],
    'A-1 Pictures': ['A-1 Pictures'],
    'MADHOUSE': ['MADHOUSE', '疯房子'],
    '动画工房': ['动画工房', '動画工房'],
    'SHAFT': ['SHAFT', 'シャフト'],
    'P.A.WORKS': ['P.A.WORKS', 'PAWORKS'],
    'Trigger': ['TRIGGER', 'Trigger', '扳机社'],
    'Production I.G': ['Production I.G', 'Production.I.G'],
    'SUNRISE': ['SUNRISE', '日升'],
    'Science SARU': ['Science SARU', '科学猴'],
  };

  static const List<String> presetStudios = [
    '全部',
    'MAPPA',
    '京都动画',
    'ufotable',
    'BONES',
    'WIT STUDIO',
    'CloverWorks',
    'A-1 Pictures',
    'MADHOUSE',
    '动画工房',
    'SHAFT',
    'P.A.WORKS',
    'Trigger',
    'Production I.G',
    'SUNRISE',
    'Science SARU',
  ];

  static List<String> aliasesFor(String studio) {
    final trimmed = studio.trim();
    if (trimmed.isEmpty || trimmed == '全部') return const [];
    for (final entry in _aliasTable.entries) {
      if (entry.key.toLowerCase() == trimmed.toLowerCase() ||
          entry.value.any((v) => v.toLowerCase() == trimmed.toLowerCase())) {
        return List.unmodifiable(entry.value);
      }
    }
    return [trimmed];
  }
}

/// Bangumi `/v0/subjects/{id}` 完整详情模型
class BangumiSubjectDetail {
  const BangumiSubjectDetail({
    required this.id,
    required this.name,
    required this.nameCn,
    required this.summary,
    required this.date,
    required this.eps,
    required this.score,
    required this.ratingTotal,
    required this.rank,
    required this.ratingHistogram,
    required this.tags,
    required this.infobox,
    required this.posterUrl,
  });

  final int id;
  final String name;
  final String nameCn;
  final String summary;
  final String date;
  final int eps;
  final double score;
  final int ratingTotal;
  final int rank;
  final Map<int, int> ratingHistogram; // 1..10 -> count
  final List<String> tags;
  final List<({String key, String value})> infobox;
  final String posterUrl;

  String get displayTitle => nameCn.isNotEmpty ? nameCn : name;

  factory BangumiSubjectDetail.fromJson(Map<String, dynamic> json) {
    final rating = json['rating'] as Map<String, dynamic>?;
    final rawCount = rating?['count'] as Map<String, dynamic>?;
    final histogram = <int, int>{};
    if (rawCount != null) {
      for (int s = 1; s <= 10; s++) {
        histogram[s] = (rawCount['$s'] as num?)?.toInt() ?? 0;
      }
    }

    final tags = <String>[];
    final seenTags = <String>{};
    for (final t in (json['meta_tags'] as List?) ?? const []) {
      final s = t.toString().trim();
      if (s.isNotEmpty && seenTags.add(s)) tags.add(s);
    }
    for (final t in (json['tags'] as List?) ?? const []) {
      if (t is Map<String, dynamic>) {
        final s = (t['name'] as String? ?? '').trim();
        if (s.isNotEmpty && seenTags.add(s)) tags.add(s);
      }
      if (tags.length >= 16) break;
    }

    final info = <({String key, String value})>[];
    for (final item in (json['infobox'] as List?) ?? const []) {
      if (item is! Map<String, dynamic>) continue;
      final k = (item['key'] as String? ?? '').trim();
      final rawV = item['value'];
      String vStr = '';
      if (rawV is String) {
        vStr = rawV.trim();
      } else if (rawV is List) {
        vStr = rawV
            .map((e) => e is Map ? (e['v']?.toString() ?? '') : e.toString())
            .where((e) => e.trim().isNotEmpty)
            .take(4)
            .join(' / ');
      }
      if (k.isNotEmpty && vStr.isNotEmpty) {
        info.add((key: k, value: vStr));
      }
    }

    final images = json['images'] as Map<String, dynamic>?;
    final poster = RhodesImageLoader.normalizeImageUrl(
      (images?['large'] ?? images?['common'] ?? images?['medium'] ?? '')
          .toString(),
    );

    return BangumiSubjectDetail(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String? ?? '').trim(),
      nameCn: (json['name_cn'] as String? ?? '').trim(),
      summary: (json['summary'] as String? ?? '').trim(),
      date: (json['date'] as String? ?? '').trim(),
      eps: (json['eps'] as num?)?.toInt() ??
          (json['total_episodes'] as num?)?.toInt() ??
          12,
      score: (rating?['score'] as num?)?.toDouble() ?? 0.0,
      ratingTotal: (rating?['total'] as num?)?.toInt() ?? 0,
      rank: (rating?['rank'] as num?)?.toInt() ?? 0,
      ratingHistogram: histogram,
      tags: tags,
      infobox: info,
      posterUrl: poster,
    );
  }
}

/// Bangumi `/v0/subjects/{id}/characters` 角色与 CV 模型
class BangumiCharacterItem {
  const BangumiCharacterItem({
    required this.id,
    required this.name,
    required this.nameCn,
    required this.relation,
    required this.avatarUrl,
    required this.cvName,
    required this.cvNameCn,
    required this.cvAvatarUrl,
  });

  final int id;
  final String name;
  final String nameCn;
  final String relation;
  final String avatarUrl;
  final String cvName;
  final String cvNameCn;
  final String cvAvatarUrl;

  String get displayName => nameCn.isNotEmpty ? nameCn : name;
  String get displayCv => cvNameCn.isNotEmpty ? cvNameCn : cvName;

  static List<BangumiCharacterItem> parseList(List<dynamic> list) {
    final out = <BangumiCharacterItem>[];
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final images = raw['images'] as Map<String, dynamic>?;
      final avatar = RhodesImageLoader.normalizeImageUrl(
        (images?['medium'] ?? images?['grid'] ?? images?['large'] ?? '')
            .toString(),
      );
      final actors = (raw['actors'] as List?) ?? const [];
      String cvName = '';
      String cvCn = '';
      String cvAvatar = '';
      if (actors.isNotEmpty && actors.first is Map<String, dynamic>) {
        final actor = actors.first as Map<String, dynamic>;
        cvName = (actor['name'] as String? ?? '').trim();
        cvCn = (actor['short_summary'] as String? ?? '').trim().isNotEmpty
            ? ''
            : '';
        // Bangumi actors 字段中中文名有时放在 name，原名或无 name_cn 时直接用 name
        cvCn = (actor['name_cn'] as String? ?? '').trim();
        final aImg = actor['images'] as Map<String, dynamic>?;
        cvAvatar = RhodesImageLoader.normalizeImageUrl(
          (aImg?['medium'] ?? aImg?['grid'] ?? aImg?['large'] ?? '').toString(),
        );
      }

      out.add(
        BangumiCharacterItem(
          id: (raw['id'] as num?)?.toInt() ?? 0,
          name: (raw['name'] as String? ?? '').trim(),
          nameCn: (raw['name_cn'] as String? ?? '').trim(),
          relation: (raw['relation'] as String? ?? '角色').trim(),
          avatarUrl: avatar,
          cvName: cvName,
          cvNameCn: cvCn,
          cvAvatarUrl: cvAvatar,
        ),
      );
    }
    // 主角优先排在前面
    out.sort((a, b) {
      final aMain = a.relation == '主角' ? 0 : 1;
      final bMain = b.relation == '主角' ? 0 : 1;
      return aMain.compareTo(bMain);
    });
    return out;
  }
}

/// Bangumi `/v0/subjects/{id}/persons` 制作阵容（Staff）模型
class BangumiStaffItem {
  const BangumiStaffItem({
    required this.id,
    required this.name,
    required this.relation,
    required this.avatarUrl,
  });

  final int id;
  final String name;
  final String relation;
  final String avatarUrl;

  static const List<String> _priorityRoles = [
    '导演',
    '监督',
    '总导演',
    '动画制作',
    '原作',
    '系列构成',
    '脚本',
    '人物设定',
    '总作画监督',
    '音乐',
    '美术监督',
    '音响监督',
    '摄影监督',
    '制片人',
  ];

  static List<BangumiStaffItem> parseList(List<dynamic> list) {
    final out = <BangumiStaffItem>[];
    final seen = <String>{};
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final id = (raw['id'] as num?)?.toInt() ?? 0;
      final name = (raw['name'] as String? ?? '').trim();
      final relation = (raw['relation'] as String? ?? '').trim();
      if (name.isEmpty || relation.isEmpty) continue;
      if (!seen.add('$relation::$name')) continue;
      final images = raw['images'] as Map<String, dynamic>?;
      final avatar = RhodesImageLoader.normalizeImageUrl(
        (images?['medium'] ?? images?['grid'] ?? '').toString(),
      );
      out.add(
        BangumiStaffItem(
          id: id,
          name: name,
          relation: relation,
          avatarUrl: avatar,
        ),
      );
    }
    out.sort((a, b) {
      final ia = _priorityRoles.indexOf(a.relation);
      final ib = _priorityRoles.indexOf(b.relation);
      final ra = ia < 0 ? 999 : ia;
      final rb = ib < 0 ? 999 : ib;
      return ra.compareTo(rb);
    });
    return out;
  }
}

/// Bangumi `/v0/subjects/{id}/relations` 系列关联动画条目模型
class BangumiRelationItem {
  const BangumiRelationItem({
    required this.id,
    required this.name,
    required this.nameCn,
    required this.relation,
    required this.posterUrl,
  });

  final int id;
  final String name;
  final String nameCn;
  final String relation;
  final String posterUrl;

  String get displayTitle => nameCn.isNotEmpty ? nameCn : name;

  static List<BangumiRelationItem> parseAnimeRelations(List<dynamic> list) {
    final out = <BangumiRelationItem>[];
    final seen = <int>{};
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      // 仅保留动画条目（type == 2）
      final type = (raw['type'] as num?)?.toInt() ?? 0;
      if (type != 2) continue;
      final id = (raw['id'] as num?)?.toInt() ?? 0;
      if (id == 0 || !seen.add(id)) continue;
      final images = raw['images'] as Map<String, dynamic>?;
      final poster = RhodesImageLoader.normalizeImageUrl(
        (images?['large'] ?? images?['common'] ?? images?['medium'] ?? '')
            .toString(),
      );
      out.add(
        BangumiRelationItem(
          id: id,
          name: (raw['name'] as String? ?? '').trim(),
          nameCn: (raw['name_cn'] as String? ?? '').trim(),
          relation: (raw['relation'] as String? ?? '相关').trim(),
          posterUrl: poster,
        ),
      );
    }
    return out;
  }
}

/// 并发聚合后的番剧详细资料包
class BangumiSubjectBundle {
  const BangumiSubjectBundle({
    required this.subjectId,
    this.detail,
    this.characters = const [],
    this.staff = const [],
    this.relations = const [],
  });

  final int subjectId;
  final BangumiSubjectDetail? detail;
  final List<BangumiCharacterItem> characters;
  final List<BangumiStaffItem> staff;
  final List<BangumiRelationItem> relations;

  bool get isEmpty =>
      detail == null && characters.isEmpty && staff.isEmpty && relations.isEmpty;
}
