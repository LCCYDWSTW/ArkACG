import 'dart:convert';

/// 兼容 Kazumi 标准 JSON 规则格式的数据模型（软件本体零写死外部站点，完全由用户导入/配置）
class KazumiRule {
  final String id;
  final String api;
  final String type;
  final String name;
  final String version;
  final bool multiSources;
  final bool useWebview;
  final bool useNativePlayer;
  final bool usePost;
  final bool useLegacyParser;
  final bool adBlocker;
  final String userAgent;
  final String referer;
  final String baseURL;
  final String searchURL;
  final String searchList;
  final String searchName;
  final String searchResult;
  final String chapterRoads;
  final String chapterResult;

  // Kazumi API v9/v10 模式扩展字段
  final String searchMode;
  final String chapterMode;
  final Map<String, dynamic>? searchApiConfig;
  final Map<String, dynamic>? chapterApiConfig;
  final Map<String, dynamic>? antiCrawlerConfig;

  // 本地管理字段
  final bool enabled;
  final int sortOrder;
  final int updatedAt;

  const KazumiRule({
    required this.id,
    this.api = '5',
    this.type = 'anime',
    required this.name,
    this.version = '1.0',
    this.multiSources = true,
    this.useWebview = true,
    this.useNativePlayer = true,
    this.usePost = false,
    this.useLegacyParser = false,
    this.adBlocker = true,
    this.userAgent = '',
    this.referer = '',
    required this.baseURL,
    required this.searchURL,
    required this.searchList,
    required this.searchName,
    required this.searchResult,
    required this.chapterRoads,
    required this.chapterResult,
    this.searchMode = 'xpath',
    this.chapterMode = 'xpath',
    this.searchApiConfig,
    this.chapterApiConfig,
    this.antiCrawlerConfig,
    this.enabled = true,
    this.sortOrder = 0,
    this.updatedAt = 0,
  });

  bool get isApiSearchMode =>
      searchMode.toLowerCase() == 'api' && searchApiConfig != null;

  bool get isApiChapterMode =>
      chapterMode.toLowerCase() == 'api' && chapterApiConfig != null;

  /// 旧版客户端导入 v9/v10 API 规则时曾丢弃 searchApiConfig，导致 searchURL 为空
  bool get isTruncatedLegacyApiRule =>
      !isApiSearchMode && searchURL.isEmpty && (int.tryParse(api) ?? 0) >= 9;

  KazumiRule copyWith({
    String? id,
    String? api,
    String? name,
    String? version,
    bool? multiSources,
    bool? useWebview,
    bool? useNativePlayer,
    bool? usePost,
    bool? useLegacyParser,
    bool? adBlocker,
    String? userAgent,
    String? referer,
    String? baseURL,
    String? searchURL,
    String? searchList,
    String? searchName,
    String? searchResult,
    String? chapterRoads,
    String? chapterResult,
    String? searchMode,
    String? chapterMode,
    Map<String, dynamic>? searchApiConfig,
    Map<String, dynamic>? chapterApiConfig,
    Map<String, dynamic>? antiCrawlerConfig,
    bool? enabled,
    int? sortOrder,
    int? updatedAt,
  }) =>
      KazumiRule(
        id: id ?? this.id,
        api: api ?? this.api,
        type: type,
        name: name ?? this.name,
        version: version ?? this.version,
        multiSources: multiSources ?? this.multiSources,
        useWebview: useWebview ?? this.useWebview,
        useNativePlayer: useNativePlayer ?? this.useNativePlayer,
        usePost: usePost ?? this.usePost,
        useLegacyParser: useLegacyParser ?? this.useLegacyParser,
        adBlocker: adBlocker ?? this.adBlocker,
        userAgent: userAgent ?? this.userAgent,
        referer: referer ?? this.referer,
        baseURL: baseURL ?? this.baseURL,
        searchURL: searchURL ?? this.searchURL,
        searchList: searchList ?? this.searchList,
        searchName: searchName ?? this.searchName,
        searchResult: searchResult ?? this.searchResult,
        chapterRoads: chapterRoads ?? this.chapterRoads,
        chapterResult: chapterResult ?? this.chapterResult,
        searchMode: searchMode ?? this.searchMode,
        chapterMode: chapterMode ?? this.chapterMode,
        searchApiConfig: searchApiConfig ?? this.searchApiConfig,
        chapterApiConfig: chapterApiConfig ?? this.chapterApiConfig,
        antiCrawlerConfig: antiCrawlerConfig ?? this.antiCrawlerConfig,
        enabled: enabled ?? this.enabled,
        sortOrder: sortOrder ?? this.sortOrder,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  /// 换网址秒修：同步替换 baseURL、searchURL、referer 及 API 配置 JSON 中的旧域名
  KazumiRule withReplacedDomain(String newBaseUrl) {
    final cleanNew = newBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanOld = baseURL.trim().replaceAll(RegExp(r'/+$'), '');
    final updatedSearch = (cleanOld.isNotEmpty && searchURL.contains(cleanOld))
        ? searchURL.replaceFirst(cleanOld, cleanNew)
        : searchURL;
    final updatedReferer = (cleanOld.isNotEmpty && referer.contains(cleanOld))
        ? referer.replaceFirst(cleanOld, cleanNew)
        : referer;

    Map<String, dynamic>? replaceInMap(Map<String, dynamic>? src) {
      if (src == null || cleanOld.isEmpty) return src;
      final raw = jsonEncode(src);
      if (!raw.contains(cleanOld)) return src;
      return jsonDecode(raw.replaceAll(cleanOld, cleanNew))
          as Map<String, dynamic>;
    }

    return copyWith(
      baseURL: cleanNew,
      searchURL: updatedSearch,
      referer: updatedReferer,
      searchApiConfig: replaceInMap(searchApiConfig),
      chapterApiConfig: replaceInMap(chapterApiConfig),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 导出为标准 Kazumi JSON（保留 muliSources 兼容拼写与 v9/v10 API 配置）
  Map<String, dynamic> toKazumiJson() => {
        'api': api,
        'type': type,
        'name': name,
        'version': version,
        'muliSources': multiSources,
        'useWebview': useWebview,
        'useNativePlayer': useNativePlayer,
        'usePost': usePost,
        'useLegacyParser': useLegacyParser,
        'adBlocker': adBlocker,
        'userAgent': userAgent,
        'referer': referer,
        'baseURL': baseURL,
        'searchURL': searchURL,
        'searchList': searchList,
        'searchName': searchName,
        'searchResult': searchResult,
        'chapterRoads': chapterRoads,
        'chapterResult': chapterResult,
        'searchMode': searchMode,
        'chapterMode': chapterMode,
        if (searchApiConfig != null) 'searchApiConfig': searchApiConfig,
        if (chapterApiConfig != null) 'chapterApiConfig': chapterApiConfig,
        if (antiCrawlerConfig != null) 'antiCrawlerConfig': antiCrawlerConfig,
      };

  Map<String, Object?> toDbMap() => {
        'id': id,
        'name': name,
        'base_url': baseURL,
        'enabled': enabled ? 1 : 0,
        'sort_order': sortOrder,
        'rule_json': jsonEncode(toKazumiJson()),
        'updated_at': updatedAt,
      };

  factory KazumiRule.fromDbMap(Map<String, Object?> row) {
    final decoded =
        jsonDecode(row['rule_json'] as String) as Map<String, dynamic>;
    return KazumiRule.fromKazumiJson(
      decoded,
      idOverride: row['id'] as String,
      enabledOverride: (row['enabled'] as int? ?? 1) == 1,
      sortOrderOverride: row['sort_order'] as int? ?? 0,
      updatedAtOverride: row['updated_at'] as int? ?? 0,
    );
  }

  factory KazumiRule.fromKazumiJson(
    Map<String, dynamic> json, {
    String? idOverride,
    bool? enabledOverride,
    int? sortOrderOverride,
    int? updatedAtOverride,
  }) {
    final name = (json['name'] as String? ?? '').trim();
    final baseURL =
        (json['baseURL'] as String? ?? json['baseUrl'] as String? ?? '')
            .trim()
            .replaceAll(RegExp(r'/+$'), '');
    if (name.isEmpty || baseURL.isEmpty) {
      throw const FormatException('Kazumi 规则缺少必要字段 name 或 baseURL');
    }

    final derivedId = idOverride ??
        'kz_${name.hashCode.abs()}_${baseURL.hashCode.abs()}';

    return KazumiRule(
      id: derivedId,
      api: (json['api'] ?? '5').toString(),
      type: (json['type'] ?? 'anime').toString(),
      name: name,
      version: (json['version'] ?? '1.0').toString(),
      multiSources: _parseBool(json['muliSources'] ?? json['multiSources'], true),
      useWebview: _parseBool(json['useWebview'], true),
      useNativePlayer: _parseBool(json['useNativePlayer'], true),
      usePost: _parseBool(json['usePost'], false),
      useLegacyParser: _parseBool(json['useLegacyParser'], false),
      adBlocker: _parseBool(json['adBlocker'], true),
      userAgent: (json['userAgent'] as String? ?? '').trim(),
      referer: (json['referer'] as String? ?? '').trim(),
      baseURL: baseURL,
      searchURL: (json['searchURL'] as String? ?? json['searchUrl'] as String? ?? '').trim(),
      searchList: (json['searchList'] as String? ?? '').trim(),
      searchName: (json['searchName'] as String? ?? '').trim(),
      searchResult: (json['searchResult'] as String? ?? '').trim(),
      chapterRoads: (json['chapterRoads'] as String? ?? '').trim(),
      chapterResult: (json['chapterResult'] as String? ?? '').trim(),
      searchMode: (json['searchMode'] as String? ?? 'xpath').trim(),
      chapterMode: (json['chapterMode'] as String? ?? 'xpath').trim(),
      searchApiConfig: _parseMap(json['searchApiConfig']),
      chapterApiConfig: _parseMap(json['chapterApiConfig']),
      antiCrawlerConfig: _parseMap(json['antiCrawlerConfig']),
      enabled: enabledOverride ?? true,
      sortOrder: sortOrderOverride ?? 0,
      updatedAt: updatedAtOverride ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  static Map<String, dynamic>? _parseMap(dynamic val) {
    if (val is Map<String, dynamic>) {
      return Map<String, dynamic>.from(val);
    }
    if (val is Map) {
      return val.map((k, v) => MapEntry(k.toString(), v));
    }
    return null;
  }

  /// 支持单条规则 JSON 对象、规则数组 `[...]` 或仓库清单 `{ "rules": [...] }` / `{ "plugins": [...] }`
  static List<KazumiRule> parseRulesPayload(String rawJson) {
    final decoded = jsonDecode(rawJson);
    final rawList = <Map<String, dynamic>>[];

    if (decoded is Map<String, dynamic>) {
      if (decoded['rules'] is List) {
        rawList.addAll((decoded['rules'] as List).whereType<Map<String, dynamic>>());
      } else if (decoded['plugins'] is List) {
        rawList.addAll((decoded['plugins'] as List).whereType<Map<String, dynamic>>());
      } else {
        rawList.add(decoded);
      }
    } else if (decoded is List) {
      rawList.addAll(decoded.whereType<Map<String, dynamic>>());
    } else {
      throw const FormatException('无法识别的 Kazumi 规则 JSON 结构');
    }

    final parsed = <KazumiRule>[];
    for (int i = 0; i < rawList.length; i++) {
      try {
        parsed.add(
          KazumiRule.fromKazumiJson(rawList[i], sortOrderOverride: i),
        );
      } catch (_) {}
    }
    if (parsed.isEmpty) {
      throw const FormatException('JSON 中未找到合法的 Kazumi 规则（需包含 name 与 baseURL）');
    }
    return parsed;
  }

  static bool _parseBool(dynamic val, bool fallback) {
    if (val is bool) return val;
    if (val is String) {
      if (val.toLowerCase() == 'true') return true;
      if (val.toLowerCase() == 'false') return false;
    }
    if (val is num) return val != 0;
    return fallback;
  }
}

/// 规则搜索命中的单部番剧条目
class KazumiSearchHit {
  final KazumiRule rule;
  final String title;
  final String detailUrl;

  const KazumiSearchHit({
    required this.rule,
    required this.title,
    required this.detailUrl,
  });
}

/// 规则详情页解析出的一条播放线路（包含多集）
class KazumiChapterRoad {
  final String roadName;
  final List<KazumiChapter> chapters;

  const KazumiChapterRoad({
    required this.roadName,
    required this.chapters,
  });
}

/// 规则单集条目
class KazumiChapter {
  final String title;
  final String playPageUrl;
  final int index;

  const KazumiChapter({
    required this.title,
    required this.playPageUrl,
    required this.index,
  });
}

class KazumiConnectivityReport {
  final bool reachable;
  final int statusCode;
  final int latencyMs;
  final String message;

  const KazumiConnectivityReport({
    required this.reachable,
    required this.statusCode,
    required this.latencyMs,
    required this.message,
  });
}

/// 标准 Kazumi 规则仓库 index.json 索引条目
class KazumiRepoIndexEntry {
  final String name;
  final String version;
  final bool useNativePlayer;
  final String author;
  final String ruleUrl;
  final KazumiRule? inlineRule;

  const KazumiRepoIndexEntry({
    required this.name,
    required this.version,
    required this.useNativePlayer,
    required this.author,
    required this.ruleUrl,
    this.inlineRule,
  });
}

/// 规则端到端「连通与嗅探」实测诊断报告
class KazumiDiagnosticReport {
  final bool success;
  final String failedStage; // '' | '搜索' | '选集解析' | 'WebView2嗅探'
  final int searchHits;
  final int episodeCount;
  final int sniffElapsedMs;
  final String streamType; // 'm3u8' | 'mp4' | 'flv' | ''
  final String streamUrl;
  final String summary;

  const KazumiDiagnosticReport({
    required this.success,
    this.failedStage = '',
    this.searchHits = 0,
    this.episodeCount = 0,
    this.sniffElapsedMs = 0,
    this.streamType = '',
    this.streamUrl = '',
    required this.summary,
  });
}
