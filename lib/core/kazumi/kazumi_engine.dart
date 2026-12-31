import 'dart:convert';
import 'dart:io';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import '../network/proxy_http_client.dart';
import 'kazumi_rule.dart';
import 'webview_sniffer.dart';

/// Kazumi 兼容规则解析与请求引擎（V3.4）：
/// - 完整支持 XPath 模式（含 `.` 自节点、`|` 联合、`/text()`、`contains()`、`starts-with()` 与 axes 安全降级）
/// - 完整支持 Kazumi API v9/v10 模式（`searchMode: "api"` / `chapterMode: "api"` + `delimited` / `nested` + JSONPath）
/// - 规则通道启用 `allowBadCertificates: true` 兼容动漫站不完整 TLS 链
/// - XPath 搜索/详情返回 0 或命中 JS 验证页（Cloudflare 等）时自动回退隐藏 WebView2 抓取渲染后 DOM
/// - 零内置硬编码站点，100% 由用户导入/订阅的 Kazumi JSON 驱动
class KazumiRuleEngine {
  static const defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// 1. 按规则搜索番剧（自动区分 API v9/v10 与 XPath + 隐藏 WebView2 DOM 兜底）
  static Future<List<KazumiSearchHit>> search(
    KazumiRule rule,
    String keyword, {
    bool allowWebviewFallback = true,
  }) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    await ProxyHttpClient.refreshSystemProxyIfNeeded();

    if (rule.isApiSearchMode) {
      return _searchViaApi(rule, q);
    }

    if (rule.searchURL.isEmpty) return const [];
    final encoded = Uri.encodeQueryComponent(q);
    final html = await _fetchSearchHtml(rule, q, encoded);
    var hits = html.isNotEmpty ? parseSearchHtml(rule, html) : <KazumiSearchHit>[];

    // 反爬/JS 渲染兜底：普通 HTTP 搜索返回 0 条或疑似验证页时，改用离屏 WebView 抓完整 DOM
    if (allowWebviewFallback &&
        (Platform.isWindows || Platform.isAndroid) &&
        !rule.usePost &&
        (hits.isEmpty || looksLikeJsChallenge(html))) {
      final fallbackUrl = _buildSearchUrl(rule.searchURL, q, encoded);
      try {
        final rendered = await HiddenWebViewSniffer.fetchRenderedHtml(
          url: fallbackUrl,
          rule: rule,
          timeout: const Duration(seconds: 18),
        );
        if (rendered.isNotEmpty) {
          final renderedHits = parseSearchHtml(rule, rendered);
          if (renderedHits.isNotEmpty) {
            hits = renderedHits;
          }
        }
      } catch (_) {}
    }

    return hits;
  }

  /// 2. 解析详情页的线路与选集列表（自动区分 API v9/v10 与 XPath + 隐藏 WebView2 DOM 兜底）
  static Future<List<KazumiChapterRoad>> fetchChapterRoads(
    KazumiRule rule,
    String detailUrl, {
    bool allowWebviewFallback = true,
  }) async {
    final rawSource = detailUrl.trim();
    if (rawSource.isEmpty) return const [];
    await ProxyHttpClient.refreshSystemProxyIfNeeded();

    if (rule.isApiChapterMode) {
      return _fetchChapterRoadsViaApi(rule, rawSource);
    }

    final resolved = resolveUrl(rule.baseURL, rawSource);
    if (resolved.isEmpty) return const [];
    final html = await _httpGetHtml(
      resolved,
      userAgent: rule.userAgent.isNotEmpty ? rule.userAgent : defaultUserAgent,
      referer: rule.referer.isNotEmpty ? rule.referer : rule.baseURL,
    );
    var roads =
        html.isNotEmpty ? parseChapterRoadsHtml(rule, html) : <KazumiChapterRoad>[];

    if (allowWebviewFallback &&
        (Platform.isWindows || Platform.isAndroid) &&
        (roads.isEmpty || looksLikeJsChallenge(html))) {
      try {
        final rendered = await HiddenWebViewSniffer.fetchRenderedHtml(
          url: resolved,
          rule: rule,
          timeout: const Duration(seconds: 18),
        );
        if (rendered.isNotEmpty) {
          final renderedRoads = parseChapterRoadsHtml(rule, rendered);
          if (renderedRoads.isNotEmpty) {
            roads = renderedRoads;
          }
        }
      } catch (_) {}
    }

    return roads;
  }

  /// 3. 连通性测试（用于规则管理页一键测速与可用性核验，启用规则通道证书兼容）
  static Future<KazumiConnectivityReport> testConnectivity(
    KazumiRule rule,
  ) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final sw = Stopwatch()..start();
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 10),
      allowBadCertificates: true,
    );
    try {
      final uri = Uri.parse(rule.baseURL);
      final resp = await client
          .get(
            uri,
            headers: _buildBrowserHeaders(
              userAgent:
                  rule.userAgent.isNotEmpty ? rule.userAgent : defaultUserAgent,
              referer: rule.referer,
            ),
          )
          .timeout(const Duration(seconds: 12));
      sw.stop();
      final ok = resp.statusCode >= 200 && resp.statusCode < 400;
      return KazumiConnectivityReport(
        reachable: ok,
        statusCode: resp.statusCode,
        latencyMs: sw.elapsedMilliseconds,
        message: ok
            ? '连通正常 (${sw.elapsedMilliseconds}ms)'
            : 'HTTP ${resp.statusCode}',
      );
    } catch (e) {
      sw.stop();
      return KazumiConnectivityReport(
        reachable: false,
        statusCode: 0,
        latencyMs: sw.elapsedMilliseconds,
        message: '连接失败: $e',
      );
    } finally {
      client.close();
    }
  }

  /// 4. 从用户自定义的规则仓库 URL 订阅拉取 Kazumi JSON 规则
  static Future<List<KazumiRule>> fetchRulesFromRepositoryUrl(
    String repoUrl,
  ) async {
    final entries = await fetchRepoIndexEntries(repoUrl);
    return downloadSelectedRepoEntries(entries);
  }

  /// 解析标准 Kazumi 仓库 index.json 或直接规则列表，供 UI 勾选批量导入
  static Future<List<KazumiRepoIndexEntry>> fetchRepoIndexEntries(
    String repoUrl,
  ) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final trimmedUrl = repoUrl.trim();
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
      allowBadCertificates: true,
    );
    try {
      final resp = await client
          .get(
            Uri.parse(trimmedUrl),
            headers: const {'User-Agent': defaultUserAgent},
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        throw Exception('拉取规则地址失败: HTTP ${resp.statusCode}');
      }
      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      return parseRepoIndexPayload(body, sourceUrl: trimmedUrl);
    } finally {
      client.close();
    }
  }

  /// 纯解析方法（可单元测试）：同时兼容标准 Kazumi index.json 索引、单条规则与规则数组
  static List<KazumiRepoIndexEntry> parseRepoIndexPayload(
    String rawJson, {
    required String sourceUrl,
  }) {
    final decoded = jsonDecode(rawJson);
    final entries = <KazumiRepoIndexEntry>[];

    // 1. 先尝试直接解析完整内联规则
    try {
      final directRules = KazumiRule.parseRulesPayload(rawJson);
      if (directRules.isNotEmpty) {
        return directRules
            .map(
              (r) => KazumiRepoIndexEntry(
                name: r.name,
                version: r.version,
                useNativePlayer: r.useNativePlayer,
                author: '',
                ruleUrl: sourceUrl,
                inlineRule: r,
              ),
            )
            .toList();
      }
    } catch (_) {}

    // 2. 标准 Kazumi index.json 索引清单
    List<dynamic> rawItems = const [];
    if (decoded is List) {
      rawItems = decoded;
    } else if (decoded is Map<String, dynamic>) {
      if (decoded['rules'] is List) {
        rawItems = decoded['rules'] as List;
      } else if (decoded['plugins'] is List) {
        rawItems = decoded['plugins'] as List;
      } else if (decoded['index'] is List) {
        rawItems = decoded['index'] as List;
      }
    }

    final baseDir = _parentDirectoryUrl(sourceUrl);
    for (final item in rawItems) {
      if (item is! Map<String, dynamic>) continue;
      final name = (item['name'] as String? ?? '').trim();
      if (name.isEmpty) continue;
      final customUrl =
          (item['url'] as String? ?? item['file'] as String? ?? '').trim();
      final ruleUrl = customUrl.isNotEmpty
          ? resolveUrl(baseDir, customUrl)
          : '$baseDir${Uri.encodeComponent(name)}.json';
      entries.add(
        KazumiRepoIndexEntry(
          name: name,
          version: (item['version'] ?? '1.0').toString(),
          useNativePlayer: item['useNativePlayer'] != false,
          author: (item['author'] as String? ?? '').trim(),
          ruleUrl: ruleUrl,
        ),
      );
    }

    if (entries.isEmpty) {
      throw const FormatException('未能识别任何 Kazumi 规则或 index.json 条目');
    }
    return entries;
  }

  /// 拉取用户在 index.json 中勾选的规则文件
  static Future<List<KazumiRule>> downloadSelectedRepoEntries(
    List<KazumiRepoIndexEntry> selected,
  ) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final results = <KazumiRule>[];
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 10),
      allowBadCertificates: true,
    );
    try {
      for (final entry in selected) {
        if (entry.inlineRule != null) {
          results.add(entry.inlineRule!);
          continue;
        }
        try {
          final resp = await client
              .get(
                Uri.parse(entry.ruleUrl),
                headers: const {'User-Agent': defaultUserAgent},
              )
              .timeout(const Duration(seconds: 12));
          if (resp.statusCode == 200) {
            final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
            results.addAll(KazumiRule.parseRulesPayload(body));
          }
        } catch (_) {}
      }
    } finally {
      client.close();
    }
    return results;
  }

  /// 5. 端到端「测试连通与嗅探」诊断（搜索 → 选集解析 → 后台隐藏 WebView2 嗅探）
  static Future<KazumiDiagnosticReport> runFullDiagnostic(
    KazumiRule rule, {
    String keyword = '葬送的芙莉莲',
    Duration sniffTimeout = const Duration(seconds: 25),
    void Function(String step)? onStep,
  }) async {
    int searchHits = 0;
    int totalEps = 0;
    try {
      if (rule.isTruncatedLegacyApiRule) {
        return const KazumiDiagnosticReport(
          success: false,
          failedStage: '规则配置',
          summary: '失败[规则过期]：此 v9/v10 API 规则缺少 searchApiConfig，请在上方重新订阅拉取更新',
        );
      }

      onStep?.call('1/3 正在搜索「$keyword」...');
      final hits = await search(rule, keyword);
      searchHits = hits.length;
      if (hits.isEmpty) {
        return KazumiDiagnosticReport(
          success: false,
          failedStage: '搜索',
          summary: '失败[搜索]：搜索「$keyword」返回 0 条（请检查域名或 searchList/API 配置）',
        );
      }

      onStep?.call('2/3 搜索命中 $searchHits 条，正在解析选集...');
      final roads = await fetchChapterRoads(rule, hits.first.detailUrl);
      totalEps = roads.fold<int>(0, (sum, r) => sum + r.chapters.length);
      if (roads.isEmpty || totalEps == 0) {
        return KazumiDiagnosticReport(
          success: false,
          failedStage: '选集解析',
          searchHits: searchHits,
          summary:
              '失败[选集解析]：搜索命中 $searchHits 条，但详情页解析出 0 集（检查 chapterRoads/chapterApiConfig）',
        );
      }

      final firstChapter = roads.first.chapters.first;
      // 若本身已是干净直链（如 API 模式直接返回 m3u8），直接判定成功
      if (VideoStreamFilter.isCleanVideoStreamUrl(firstChapter.playPageUrl)) {
        final streamType =
            VideoStreamFilter.detectStreamType(firstChapter.playPageUrl);
        return KazumiDiagnosticReport(
          success: true,
          searchHits: searchHits,
          episodeCount: totalEps,
          sniffElapsedMs: 0,
          streamType: streamType,
          streamUrl: firstChapter.playPageUrl,
          summary:
              '搜索命中 $searchHits 条 → 选集 $totalEps 集 → 直链 $streamType (0.0s)',
        );
      }

      onStep?.call(
        '3/3 已解析 $totalEps 集，正在后台 WebView2 嗅探第 1 集（最长 ${sniffTimeout.inSeconds}s）...',
      );
      final sniffed = await HiddenWebViewSniffer.sniff(
        playPageUrl: firstChapter.playPageUrl,
        rule: rule,
        timeout: sniffTimeout,
        onStatus: onStep,
      );
      final streamType = VideoStreamFilter.detectStreamType(sniffed.streamUrl);
      final secStr = (sniffed.elapsedMs / 1000.0).toStringAsFixed(1);
      return KazumiDiagnosticReport(
        success: true,
        searchHits: searchHits,
        episodeCount: totalEps,
        sniffElapsedMs: sniffed.elapsedMs,
        streamType: streamType,
        streamUrl: sniffed.streamUrl,
        summary:
            '搜索命中 $searchHits 条 → 选集 $totalEps 集 → 嗅探 ${secStr}s → 捕获 $streamType',
      );
    } catch (e) {
      return KazumiDiagnosticReport(
        success: false,
        failedStage: totalEps > 0 ? 'WebView2嗅探' : (searchHits > 0 ? '选集解析' : '搜索'),
        searchHits: searchHits,
        episodeCount: totalEps,
        summary: '失败[${totalEps > 0 ? "嗅探" : (searchHits > 0 ? "选集" : "连接")}]：$e',
      );
    }
  }

  static String _parentDirectoryUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final path = uri.path;
    final lastSlash = path.lastIndexOf('/');
    final dirPath = lastSlash >= 0 ? path.substring(0, lastSlash + 1) : '/';
    return '${uri.scheme}://${uri.authority}$dirPath';
  }

  // ==================== API v9/v10 Mode Execution ====================

  static Future<List<KazumiSearchHit>> _searchViaApi(
    KazumiRule rule,
    String keyword,
  ) async {
    final cfg = rule.searchApiConfig;
    if (cfg == null) return const [];
    final reqCfg = cfg['request'] is Map
        ? Map<String, dynamic>.from(cfg['request'] as Map)
        : const <String, dynamic>{};
    if (reqCfg.isEmpty) return const [];

    final jsonText = await _executeApiRequest(
      reqCfg,
      {'@keyword': keyword, '{query}': keyword, '{keyword}': keyword},
      rule,
    );
    if (jsonText.isEmpty) return const [];
    return parseApiSearchJson(rule, jsonText);
  }

  static Future<List<KazumiChapterRoad>> _fetchChapterRoadsViaApi(
    KazumiRule rule,
    String sourceOrDetailUrl,
  ) async {
    final cfg = rule.chapterApiConfig;
    if (cfg == null) return const [];
    final reqCfg = cfg['request'] is Map
        ? Map<String, dynamic>.from(cfg['request'] as Map)
        : const <String, dynamic>{};
    if (reqCfg.isEmpty) return const [];

    final jsonText = await _executeApiRequest(
      reqCfg,
      {'@source': sourceOrDetailUrl, '{source}': sourceOrDetailUrl},
      rule,
    );
    if (jsonText.isEmpty) return const [];
    return parseApiChapterRoadsJson(
      rule,
      jsonText,
      source: sourceOrDetailUrl,
    );
  }

  static Future<String> _executeApiRequest(
    Map<String, dynamic> reqCfg,
    Map<String, String> vars,
    KazumiRule rule,
  ) async {
    final method = (reqCfg['method'] as String? ?? 'GET').toUpperCase();
    final rawUrl = _applyTemplate(
      (reqCfg['url'] as String? ?? '').trim(),
      vars,
      urlEncodeValues: false,
    );
    if (rawUrl.isEmpty) return '';

    final uri0 = Uri.tryParse(rawUrl);
    if (uri0 == null) return '';

    final mergedQuery = <String, String>{...uri0.queryParameters};
    if (reqCfg['query'] is Map) {
      final qMap = reqCfg['query'] as Map;
      qMap.forEach((k, v) {
        final rawVal = _applyTemplate(
          v?.toString() ?? '',
          vars,
          urlEncodeValues: false,
        );
        mergedQuery[k.toString()] = rawVal;
      });
    }
    final targetUri = uri0.replace(
      queryParameters: mergedQuery.isEmpty ? null : mergedQuery,
    );

    final headers = <String, String>{
      'User-Agent':
          rule.userAgent.isNotEmpty ? rule.userAgent : defaultUserAgent,
      'Accept': 'application/json, text/plain, */*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      if (rule.referer.isNotEmpty) 'Referer': rule.referer,
    };
    if (reqCfg['headers'] is Map) {
      (reqCfg['headers'] as Map).forEach((k, v) {
        headers[k.toString()] = _applyTemplate(v?.toString() ?? '', vars);
      });
    }

    final httpClient = ProxyHttpClient.createDartHttpClient(
      connectionTimeout: const Duration(seconds: 12),
      allowBadCertificates: true,
    );
    try {
      final req = await httpClient
          .openUrl(method, targetUri)
          .timeout(const Duration(seconds: 14));
      req.followRedirects = true;
      req.maxRedirects = 5;
      headers.forEach((k, v) => req.headers.set(k, v));

      if (method != 'GET' && method != 'HEAD') {
        final bodyType =
            (reqCfg['bodyType'] as String? ?? 'json').toLowerCase();
        final rawBody = reqCfg['body'];
        if (rawBody != null) {
          if (bodyType == 'json') {
            final replaced = _replaceVarsDeep(rawBody, vars);
            final bytes = utf8.encode(
              replaced is String ? replaced : jsonEncode(replaced),
            );
            req.headers.set(
              HttpHeaders.contentTypeHeader,
              'application/json; charset=utf-8',
            );
            req.add(bytes);
          } else if (rawBody is Map) {
            final form = rawBody.entries
                .map(
                  (e) =>
                      '${Uri.encodeQueryComponent(e.key.toString())}=${Uri.encodeQueryComponent(_applyTemplate(e.value?.toString() ?? '', vars))}',
                )
                .join('&');
            req.headers.set(
              HttpHeaders.contentTypeHeader,
              'application/x-www-form-urlencoded',
            );
            req.add(utf8.encode(form));
          } else {
            req.add(utf8.encode(_applyTemplate(rawBody.toString(), vars)));
          }
        }
      }

      final resp = await req.close().timeout(const Duration(seconds: 14));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final bytes = await resp.fold<List<int>>(
          <int>[],
          (prev, chunk) => prev..addAll(chunk),
        );
        return utf8.decode(bytes, allowMalformed: true);
      }
      return '';
    } finally {
      httpClient.close(force: true);
    }
  }

  /// 纯函数：解析 Kazumi API 模式搜索 JSON
  static List<KazumiSearchHit> parseApiSearchJson(
    KazumiRule rule,
    String rawJson,
  ) {
    final cfg = rule.searchApiConfig;
    if (cfg == null) return const [];
    dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      return const [];
    }

    final listPath = (cfg['listPath'] as String? ?? '').trim();
    final namePath = (cfg['namePath'] as String? ?? '').trim();
    final sourcePath = (cfg['sourcePath'] as String? ?? '').trim();
    final sourceTemplate = (cfg['sourceTemplate'] as String? ?? '').trim();

    final items = evaluateJsonPath(decoded, listPath);
    final hits = <KazumiSearchHit>[];
    final seen = <String>{};

    for (final item in items) {
      final nameVal = _firstJsonScalar(evaluateJsonPath(item, namePath));
      final srcVal = _firstJsonScalar(evaluateJsonPath(item, sourcePath));
      if (nameVal.isEmpty || srcVal.isEmpty) continue;
      final detailUrl = sourceTemplate.isNotEmpty
          ? sourceTemplate.replaceAll('@source', srcVal)
          : srcVal;
      if (seen.add(detailUrl)) {
        hits.add(
          KazumiSearchHit(
            rule: rule,
            title: nameVal,
            detailUrl: detailUrl,
          ),
        );
      }
    }
    return hits;
  }

  /// 纯函数：解析 Kazumi API 模式选集 JSON（兼容 `delimited` 与 `nested` 两种格式）
  static List<KazumiChapterRoad> parseApiChapterRoadsJson(
    KazumiRule rule,
    String rawJson, {
    required String source,
  }) {
    final cfg = rule.chapterApiConfig;
    if (cfg == null) return const [];
    dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (_) {
      return const [];
    }

    final format = (cfg['format'] as String? ?? 'delimited').toLowerCase();
    final episodePageCfg = cfg['episodePage'] is Map
        ? Map<String, dynamic>.from(cfg['episodePage'] as Map)
        : null;

    if (format == 'nested') {
      final roadsPath = (cfg['roadsPath'] as String? ?? '').trim();
      final roadNamePath = (cfg['roadNamePath'] as String? ?? '').trim();
      final episodesPath = (cfg['episodesPath'] as String? ?? '').trim();
      final epNamePath = (cfg['episodeNamePath'] as String? ?? '').trim();
      final epUrlPath = (cfg['episodeUrlPath'] as String? ?? '').trim();

      final roadObjects = roadsPath.isNotEmpty
          ? evaluateJsonPath(decoded, roadsPath)
          : <dynamic>[decoded];

      final roads = <KazumiChapterRoad>[];
      for (int rIdx = 0; rIdx < roadObjects.length; rIdx++) {
        final rObj = roadObjects[rIdx];
        final epItems = evaluateJsonPath(rObj, episodesPath);
        final chapters = <KazumiChapter>[];
        for (int cIdx = 0; cIdx < epItems.length; cIdx++) {
          final epObj = epItems[cIdx];
          final rawName = _firstJsonScalar(evaluateJsonPath(epObj, epNamePath));
          final rawUrl = _firstJsonScalar(evaluateJsonPath(epObj, epUrlPath));
          if (rawUrl.isEmpty) continue;
          final playUrl = _buildEpisodePageUrl(
            episodePageCfg: episodePageCfg,
            rule: rule,
            source: source,
            episodeUrl: rawUrl,
            episodeNumber: cIdx + 1,
            roadNumber: rIdx + 1,
          );
          chapters.add(
            KazumiChapter(
              title: rawName.isNotEmpty
                  ? rawName
                  : '第 ${(cIdx + 1).toString().padLeft(2, '0')} 集',
              playPageUrl: playUrl,
              index: cIdx + 1,
            ),
          );
        }
        if (chapters.isNotEmpty) {
          final rName = roadNamePath.isNotEmpty
              ? _firstJsonScalar(evaluateJsonPath(rObj, roadNamePath))
              : '';
          roads.add(
            KazumiChapterRoad(
              roadName: rName.isNotEmpty
                  ? '$rName (${chapters.length}集)'
                  : '线路 ${rIdx + 1} (${chapters.length}集)',
              chapters: chapters,
            ),
          );
        }
      }
      return roads;
    }

    // delimited 格式（如 giriGiriLove / cyfz / lzizy）
    final roadNamesPath = (cfg['roadNamesPath'] as String? ?? '').trim();
    final roadEpisodesPath = (cfg['roadEpisodesPath'] as String? ?? '').trim();
    final roadSep = (cfg['roadSeparator'] as String? ?? r'$$$');
    final epSep = (cfg['episodeSeparator'] as String? ?? '#');
    final fieldSep = (cfg['fieldSeparator'] as String? ?? r'$');

    final roadNamesStr =
        _firstJsonScalar(evaluateJsonPath(decoded, roadNamesPath));
    final roadEpsStr =
        _firstJsonScalar(evaluateJsonPath(decoded, roadEpisodesPath));
    if (roadEpsStr.isEmpty) return const [];

    final roadNames =
        roadNamesStr.isNotEmpty ? roadNamesStr.split(roadSep) : const <String>[];
    final roadBlocks = roadEpsStr.split(roadSep);

    final roads = <KazumiChapterRoad>[];
    for (int rIdx = 0; rIdx < roadBlocks.length; rIdx++) {
      final block = roadBlocks[rIdx].trim();
      if (block.isEmpty) continue;
      final epEntries = block.split(epSep);
      final chapters = <KazumiChapter>[];
      for (int cIdx = 0; cIdx < epEntries.length; cIdx++) {
        final entry = epEntries[cIdx].trim();
        if (entry.isEmpty) continue;
        final parts = entry.split(fieldSep);
        final rawTitle = parts.length >= 2 ? parts[0].trim() : '第 ${cIdx + 1} 集';
        final rawEpUrl = parts.length >= 2 ? parts[1].trim() : parts[0].trim();
        if (rawEpUrl.isEmpty) continue;

        final playUrl = _buildEpisodePageUrl(
          episodePageCfg: episodePageCfg,
          rule: rule,
          source: source,
          episodeUrl: rawEpUrl,
          episodeNumber: cIdx + 1,
          roadNumber: rIdx + 1,
        );
        chapters.add(
          KazumiChapter(
            title: rawTitle.isNotEmpty ? rawTitle : '第 ${cIdx + 1} 集',
            playPageUrl: playUrl,
            index: cIdx + 1,
          ),
        );
      }

      if (chapters.isNotEmpty) {
        final rName = rIdx < roadNames.length && roadNames[rIdx].trim().isNotEmpty
            ? roadNames[rIdx].trim()
            : '线路 ${rIdx + 1}';
        roads.add(
          KazumiChapterRoad(
            roadName: '$rName (${chapters.length}集)',
            chapters: chapters,
          ),
        );
      }
    }

    return roads;
  }

  static String _buildEpisodePageUrl({
    required Map<String, dynamic>? episodePageCfg,
    required KazumiRule rule,
    required String source,
    required String episodeUrl,
    required int episodeNumber,
    required int roadNumber,
  }) {
    if (episodePageCfg == null) {
      return resolveUrl(rule.baseURL, episodeUrl);
    }
    final vars = <String, String>{
      '@source': source,
      '@episodeUrl': episodeUrl,
      '@episodeNumber': episodeNumber.toString(),
      '@roadNumber': roadNumber.toString(),
    };
    final rawUrl = _applyTemplate(
      (episodePageCfg['url'] as String? ?? '').trim(),
      vars,
    );
    if (rawUrl.isEmpty) return resolveUrl(rule.baseURL, episodeUrl);
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return rawUrl;
    final query = <String, String>{...uri.queryParameters};
    if (episodePageCfg['query'] is Map) {
      (episodePageCfg['query'] as Map).forEach((k, v) {
        query[k.toString()] = _applyTemplate(v?.toString() ?? '', vars);
      });
    }
    return uri
        .replace(queryParameters: query.isEmpty ? null : query)
        .toString();
  }

  /// 轻量纯 Dart JSONPath 解析器（支持 `$.a.b`、`$.arr[*]`、`$.arr[0].field`）
  static List<dynamic> evaluateJsonPath(dynamic root, String path) {
    final trimmed = path.trim();
    if (root == null || trimmed.isEmpty) return const [];
    if (trimmed == r'$' || trimmed == '.') return [root];

    var expr = trimmed;
    if (expr.startsWith(r'$.')) {
      expr = expr.substring(2);
    } else if (expr.startsWith(r'$')) {
      expr = expr.substring(1);
    }
    if (expr.isEmpty) return [root];

    List<dynamic> current = [root];
    final tokenRegex = RegExp(r'([^.\[\]]+)|\[(\*|\d+)\]');
    for (final match in tokenRegex.allMatches(expr)) {
      final key = match.group(1);
      final idxToken = match.group(2);
      final next = <dynamic>[];

      for (final node in current) {
        if (key != null && key.isNotEmpty) {
          if (node is Map && node.containsKey(key)) {
            final v = node[key];
            if (v != null) next.add(v);
          }
        } else if (idxToken != null) {
          if (node is List) {
            if (idxToken == '*') {
              next.addAll(node.where((e) => e != null));
            } else {
              final i = int.tryParse(idxToken);
              if (i != null && i >= 0 && i < node.length && node[i] != null) {
                next.add(node[i]);
              }
            }
          }
        }
      }
      current = next;
      if (current.isEmpty) break;
    }

    return current;
  }

  static String _firstJsonScalar(List<dynamic> values) {
    if (values.isEmpty) return '';
    final v = values.first;
    if (v == null) return '';
    return v.toString().trim();
  }

  static dynamic _replaceVarsDeep(dynamic node, Map<String, String> vars) {
    if (node is String) {
      return _applyTemplate(node, vars);
    }
    if (node is List) {
      return node.map((e) => _replaceVarsDeep(e, vars)).toList();
    }
    if (node is Map) {
      return node.map(
        (k, v) => MapEntry(k.toString(), _replaceVarsDeep(v, vars)),
      );
    }
    return node;
  }

  static String _applyTemplate(
    String template,
    Map<String, String> vars, {
    bool urlEncodeValues = false,
  }) {
    var result = template;
    vars.forEach((key, val) {
      result = result.replaceAll(
        key,
        urlEncodeValues ? Uri.encodeQueryComponent(val) : val,
      );
    });
    return result;
  }

  // ==================== XPath Parsing Helpers (Unit-Testable) ====================

  /// 检测 HTML 是否属于 Cloudflare / JS 验证挑战页或空壳模板
  static bool looksLikeJsChallenge(String html) {
    if (html.trim().isEmpty) return true;
    final lower = html.toLowerCase();
    return lower.contains('just a moment...') ||
        lower.contains('challenge-platform') ||
        lower.contains('cf-browser-verification') ||
        lower.contains('_cf_chl_opt') ||
        lower.contains('ddos-guard') ||
        (html.trim().length < 1500 && lower.contains('<noscript>'));
  }

  /// 解析搜索结果页 HTML（完整支持 XPath 与相对子节点 XPath、`.` 自节点、`|` 联合）
  static List<KazumiSearchHit> parseSearchHtml(KazumiRule rule, String html) {
    final doc = html_parser.parse(html);
    final rootNode = doc.documentElement;
    if (rootNode == null || rule.searchList.isEmpty) return const [];

    final listNodes = _queryNodes(rootNode, rule.searchList);
    final hits = <KazumiSearchHit>[];
    final seenUrls = <String>{};

    for (final itemNode in listNodes) {
      final title = _extractText(itemNode, rule.searchName).trim();
      final rawHref = _extractHrefOrText(itemNode, rule.searchResult).trim();
      if (title.isEmpty || rawHref.isEmpty) continue;
      final fullUrl = resolveUrl(rule.baseURL, rawHref);
      if (seenUrls.add(fullUrl)) {
        hits.add(
          KazumiSearchHit(
            rule: rule,
            title: title,
            detailUrl: fullUrl,
          ),
        );
      }
    }
    return hits;
  }

  /// 解析详情页的多线路选集列表 (chapterRoads + chapterResult，支持 `|` 联合与轴降级)
  static List<KazumiChapterRoad> parseChapterRoadsHtml(
    KazumiRule rule,
    String html,
  ) {
    final doc = html_parser.parse(html);
    final rootNode = doc.documentElement;
    if (rootNode == null || rule.chapterRoads.isEmpty) return const [];

    final roadNodes = _queryNodes(rootNode, rule.chapterRoads);
    final roads = <KazumiChapterRoad>[];

    for (int rIdx = 0; rIdx < roadNodes.length; rIdx++) {
      final roadNode = roadNodes[rIdx];
      final chapterNodes = rule.chapterResult.isNotEmpty
          ? _queryNodes(roadNode, rule.chapterResult)
          : roadNode.querySelectorAll('a');

      final chapters = <KazumiChapter>[];
      final seenHrefs = <String>{};
      for (int cIdx = 0; cIdx < chapterNodes.length; cIdx++) {
        final cNode = chapterNodes[cIdx];
        final href = _resolveHrefFromElement(cNode);
        if (href.isEmpty) continue;
        final fullUrl = resolveUrl(rule.baseURL, href);
        if (!seenHrefs.add(fullUrl)) continue;
        final text = cNode.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        chapters.add(
          KazumiChapter(
            title: text.isNotEmpty
                ? text
                : '第 ${(chapters.length + 1).toString().padLeft(2, '0')} 集',
            playPageUrl: fullUrl,
            index: chapters.length + 1,
          ),
        );
      }

      if (chapters.isNotEmpty) {
        roads.add(
          KazumiChapterRoad(
            roadName: '线路 ${rIdx + 1} (${chapters.length}集)',
            chapters: chapters,
          ),
        );
      }
    }

    return roads;
  }

  /// 将相对路径安全解析为完整 URL
  static String resolveUrl(String baseUrl, String rawHref) {
    final href = rawHref.trim();
    if (href.isEmpty) return '';
    if (href.startsWith('http://') || href.startsWith('https://')) {
      return href;
    }
    if (href.startsWith('//')) {
      final scheme = Uri.tryParse(baseUrl)?.scheme ?? 'https';
      return '$scheme:$href';
    }
    final baseUri = Uri.tryParse(baseUrl);
    if (baseUri == null) return href;
    return baseUri.resolve(href).toString();
  }

  /// 在方括号 `[...]` 与引号外按 `|` 拆分 XPath 联合表达式
  static List<String> splitTopLevelUnion(String xpath) {
    final parts = <String>[];
    final buf = StringBuffer();
    int bracketDepth = 0;
    String? activeQuote;

    for (int i = 0; i < xpath.length; i++) {
      final ch = xpath[i];
      if (activeQuote != null) {
        buf.write(ch);
        if (ch == activeQuote) activeQuote = null;
        continue;
      }
      if (ch == '"' || ch == "'") {
        activeQuote = ch;
        buf.write(ch);
        continue;
      }
      if (ch == '[') {
        bracketDepth++;
        buf.write(ch);
        continue;
      }
      if (ch == ']') {
        if (bracketDepth > 0) bracketDepth--;
        buf.write(ch);
        continue;
      }
      if (ch == '|' && bracketDepth == 0) {
        final s = buf.toString().trim();
        if (s.isNotEmpty) parts.add(s);
        buf.clear();
        continue;
      }
      buf.write(ch);
    }

    final tail = buf.toString().trim();
    if (tail.isNotEmpty) parts.add(tail);
    return parts;
  }

  static List<dom.Element> _queryNodes(dom.Element context, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty) return const [];
    if (sel == '.') return [context];

    // 支持顶层 XPath union `|`（如 DM84 / xzh）
    final branches = splitTopLevelUnion(sel);
    if (branches.length > 1) {
      final merged = <dom.Element>[];
      final seen = <dom.Element>{};
      for (final b in branches) {
        for (final el in _querySingleBranch(context, b)) {
          if (seen.add(el)) merged.add(el);
        }
      }
      return merged;
    }

    return _querySingleBranch(context, sel);
  }

  static List<dom.Element> _querySingleBranch(
    dom.Element context,
    String selector,
  ) {
    final sel = selector.trim();
    if (sel.isEmpty) return const [];
    if (sel == '.') return [context];

    // 1. XPath 优先
    if (sel.startsWith('/') || sel.startsWith('.')) {
      try {
        final xpath = HtmlXPath.node(context);
        final effective =
            (context.parent != null && sel.startsWith('//')) ? '.$sel' : sel;
        final res = xpath.query(effective);
        final elements = res.nodes
            .map((n) => n.node)
            .whereType<dom.Element>()
            .toList();
        if (elements.isNotEmpty) return elements;
      } catch (_) {}

      // 降级：处理常见 `//tag[contains(@attr, 'val')]` 与 `starts-with` 多谓词
      final fallback = _fallbackSimpleXpathElements(context, sel);
      if (fallback.isNotEmpty) return fallback;
    }

    // 2. CSS 选择器兼容回退
    try {
      return context.querySelectorAll(sel);
    } catch (_) {
      return const [];
    }
  }

  static List<dom.Element> _fallbackSimpleXpathElements(
    dom.Element context,
    String xpath,
  ) {
    // 跳过不支持的轴分支（由 union 的下一分支兜底）
    if (xpath.contains('parent::') ||
        xpath.contains('following-sibling::') ||
        xpath.contains('preceding-sibling::') ||
        xpath.contains('ancestor::')) {
      return const [];
    }

    final m = RegExp(
      r'^\.?//([a-zA-Z0-9_*]+)((?:\[[^\]]+\])*)$',
    ).firstMatch(xpath);
    if (m == null) return const [];

    final tag = m.group(1)!;
    final predsRaw = m.group(2) ?? '';
    final candidates = tag == '*'
        ? context.querySelectorAll('*')
        : context.getElementsByTagName(tag);

    if (predsRaw.isEmpty) return candidates;
    final preds = RegExp(r'\[([^\]]+)\]')
        .allMatches(predsRaw)
        .map((e) => e.group(1)!.trim())
        .toList();

    return candidates.where((el) {
      for (final p in preds) {
        final containsMatch = RegExp(
          r'''^contains\(\s*@([a-zA-Z0-9_-]+)\s*,\s*['"]([^'"]+)['"]\s*\)$''',
        ).firstMatch(p);
        if (containsMatch != null) {
          final attrVal = el.attributes[containsMatch.group(1)!] ?? '';
          if (!attrVal.contains(containsMatch.group(2)!)) return false;
          continue;
        }
        final startsMatch = RegExp(
          r'''^starts-with\(\s*@([a-zA-Z0-9_-]+)\s*,\s*['"]([^'"]+)['"]\s*\)$''',
        ).firstMatch(p);
        if (startsMatch != null) {
          final attrVal = el.attributes[startsMatch.group(1)!] ?? '';
          if (!attrVal.startsWith(startsMatch.group(2)!)) return false;
          continue;
        }
        final eqMatch = RegExp(
          r'''^@([a-zA-Z0-9_-]+)\s*=\s*['"]([^'"]+)['"]$''',
        ).firstMatch(p);
        if (eqMatch != null) {
          final attrVal = el.attributes[eqMatch.group(1)!] ?? '';
          if (attrVal != eqMatch.group(2)!) return false;
          continue;
        }
        final textEqMatch =
            RegExp(r'''^text\(\)\s*=\s*['"]([^'"]+)['"]$''').firstMatch(p);
        if (textEqMatch != null) {
          if (el.text.trim() != textEqMatch.group(1)!) return false;
          continue;
        }
        return false;
      }
      return true;
    }).toList();
  }

  static String _extractText(dom.Element context, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty || sel == '.' || sel == './') {
      return context.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    if (sel.startsWith('/') || sel.startsWith('.')) {
      for (final branch in splitTopLevelUnion(sel)) {
        try {
          final xpath = HtmlXPath.node(context);
          final effective = (context.parent != null && branch.startsWith('//'))
              ? '.$branch'
              : branch;
          final res = xpath.query(effective);
          if (res.attr != null && res.attr!.trim().isNotEmpty) {
            return res.attr!.trim();
          }
          final firstNode = res.node;
          if (firstNode != null) {
            final t = (firstNode.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
            if (t.isNotEmpty) return t;
          }
        } catch (_) {}

        // 兼容 `//div[2]/text()` 在某些 html 节点结构下返回空 text 的情况
        if (branch.endsWith('/text()')) {
          final elemPath = branch.substring(0, branch.length - '/text()'.length);
          final els = _querySingleBranch(context, elemPath);
          if (els.isNotEmpty) {
            final t = els.first.text.replaceAll(RegExp(r'\s+'), ' ').trim();
            if (t.isNotEmpty) return t;
          }
        }
      }
    }
    try {
      final el = context.querySelector(sel);
      return el?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  static String _extractHrefOrText(dom.Element context, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty || sel == '.' || sel == './') {
      final direct = _resolveHrefFromElement(context);
      return direct.isNotEmpty ? direct : context.text.trim();
    }

    if (sel.startsWith('/') || sel.startsWith('.')) {
      for (final branch in splitTopLevelUnion(sel)) {
        try {
          final xpath = HtmlXPath.node(context);
          final effective = (context.parent != null && branch.startsWith('//'))
              ? '.$branch'
              : branch;
          final res = xpath.query(effective);
          if (res.attr != null && res.attr!.trim().isNotEmpty) {
            return res.attr!.trim();
          }
          final first = res.node?.node;
          if (first is dom.Element) {
            final href = _resolveHrefFromElement(first);
            if (href.isNotEmpty) return href;
            final txt = first.text.trim();
            if (txt.isNotEmpty) return txt;
          }
        } catch (_) {}
      }
    }

    try {
      final el = context.querySelector(sel);
      if (el != null) {
        final href = _resolveHrefFromElement(el);
        return href.isNotEmpty ? href : el.text.trim();
      }
    } catch (_) {}
    return '';
  }

  static String _resolveHrefFromElement(dom.Element el) {
    final direct = el.attributes['href'] ?? el.attributes['data-href'] ?? '';
    if (direct.trim().isNotEmpty) return direct.trim();
    final nestedA = el.querySelector('a');
    return nestedA?.attributes['href']?.trim() ?? '';
  }

  // ==================== HTTP Fetch Helpers ====================

  static Map<String, String> _buildBrowserHeaders({
    required String userAgent,
    String referer = '',
    String? contentType,
  }) {
    return {
      'User-Agent': userAgent,
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'Sec-Fetch-Dest': 'document',
      'Sec-Fetch-Mode': 'navigate',
      'Sec-Fetch-Site': 'same-origin',
      'Upgrade-Insecure-Requests': '1',
      if (referer.isNotEmpty) 'Referer': referer,
      if (contentType != null && contentType.isNotEmpty)
        'Content-Type': contentType,
    };
  }

  static String _buildSearchUrl(
    String template,
    String rawKeyword,
    String encodedKeyword,
  ) {
    return template
        .replaceAll('@keyword', encodedKeyword)
        .replaceAll('{query}', encodedKeyword)
        .replaceAll('{keyword}', encodedKeyword);
  }

  static Future<String> _fetchSearchHtml(
    KazumiRule rule,
    String rawKeyword,
    String encodedKeyword,
  ) async {
    final ua = rule.userAgent.isNotEmpty ? rule.userAgent : defaultUserAgent;
    final ref = rule.referer.isNotEmpty ? rule.referer : rule.baseURL;

    if (rule.usePost) {
      final hasQuery = rule.searchURL.contains('?');
      final endpoint = hasQuery
          ? rule.searchURL.split('?').first
          : _buildSearchUrl(rule.searchURL, rawKeyword, encodedKeyword);
      final postBody = hasQuery
          ? rule.searchURL
              .split('?')
              .sublist(1)
              .join('?')
              .replaceAll('@keyword', encodedKeyword)
              .replaceAll('{query}', encodedKeyword)
              .replaceAll('{keyword}', encodedKeyword)
          : 'wd=$encodedKeyword';

      final httpClient = ProxyHttpClient.createDartHttpClient(
        connectionTimeout: const Duration(seconds: 12),
        allowBadCertificates: true,
      );
      try {
        final req = await httpClient
            .postUrl(Uri.parse(endpoint))
            .timeout(const Duration(seconds: 14));
        req.followRedirects = true;
        req.maxRedirects = 5;
        _buildBrowserHeaders(
          userAgent: ua,
          referer: ref,
          contentType: 'application/x-www-form-urlencoded',
        ).forEach((k, v) => req.headers.set(k, v));
        req.add(utf8.encode(postBody));
        final resp = await req.close().timeout(const Duration(seconds: 14));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final bytes = await resp.fold<List<int>>(
            <int>[],
            (prev, chunk) => prev..addAll(chunk),
          );
          return utf8.decode(bytes, allowMalformed: true);
        }
        return '';
      } catch (_) {
        return '';
      } finally {
        httpClient.close(force: true);
      }
    }

    final targetUrl = _buildSearchUrl(rule.searchURL, rawKeyword, encodedKeyword);
    return _httpGetHtml(targetUrl, userAgent: ua, referer: ref);
  }

  static Future<String> _httpGetHtml(
    String url, {
    required String userAgent,
    required String referer,
  }) async {
    final httpClient = ProxyHttpClient.createDartHttpClient(
      connectionTimeout: const Duration(seconds: 12),
      allowBadCertificates: true,
    );
    try {
      final req = await httpClient
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 14));
      req.followRedirects = true;
      req.maxRedirects = 5;
      _buildBrowserHeaders(userAgent: userAgent, referer: referer)
          .forEach((k, v) => req.headers.set(k, v));
      final resp = await req.close().timeout(const Duration(seconds: 14));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final bytes = await resp.fold<List<int>>(
          <int>[],
          (prev, chunk) => prev..addAll(chunk),
        );
        return utf8.decode(bytes, allowMalformed: true);
      }
      return '';
    } catch (_) {
      return '';
    } finally {
      httpClient.close(force: true);
    }
  }
}
