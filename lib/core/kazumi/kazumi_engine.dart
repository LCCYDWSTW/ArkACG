import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import '../network/proxy_http_client.dart';
import 'kazumi_rule.dart';

/// Kazumi 兼容规则解析与请求引擎：
/// - 完整支持 XPath / 常见相对 XPath 与 CSS 选择器回退
/// - 完整支持 @keyword / {query} 替换、GET 与 usePost POST 请求、自定义 Referer & User-Agent
/// - 零内置硬编码站点，100% 由用户导入/订阅的 Kazumi JSON 驱动
class KazumiRuleEngine {
  static const defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// 1. 按规则搜索番剧
  static Future<List<KazumiSearchHit>> search(
    KazumiRule rule,
    String keyword,
  ) async {
    final q = keyword.trim();
    if (q.isEmpty || rule.searchURL.isEmpty) return const [];
    await ProxyHttpClient.refreshSystemProxyIfNeeded();

    final encoded = Uri.encodeQueryComponent(q);
    final html = await _fetchSearchHtml(rule, q, encoded);
    if (html.isEmpty) return const [];
    return parseSearchHtml(rule, html);
  }

  /// 2. 解析详情页的线路与选集列表 (chapterRoads + chapterResult)
  static Future<List<KazumiChapterRoad>> fetchChapterRoads(
    KazumiRule rule,
    String detailUrl,
  ) async {
    final resolved = resolveUrl(rule.baseURL, detailUrl);
    if (resolved.isEmpty) return const [];
    await ProxyHttpClient.refreshSystemProxyIfNeeded();

    final html = await _httpGetHtml(
      resolved,
      userAgent: rule.userAgent.isNotEmpty ? rule.userAgent : defaultUserAgent,
      referer: rule.referer.isNotEmpty ? rule.referer : rule.baseURL,
    );
    if (html.isEmpty) return const [];
    return parseChapterRoadsHtml(rule, html);
  }

  /// 3. 连通性测试（用于规则管理页一键测速与可用性核验）
  static Future<KazumiConnectivityReport> testConnectivity(
    KazumiRule rule,
  ) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final sw = Stopwatch()..start();
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 8),
    );
    try {
      final uri = Uri.parse(rule.baseURL);
      final resp = await client.get(
        uri,
        headers: {
          'User-Agent':
              rule.userAgent.isNotEmpty ? rule.userAgent : defaultUserAgent,
          if (rule.referer.isNotEmpty) 'Referer': rule.referer,
        },
      ).timeout(const Duration(seconds: 10));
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
        message: '连接失败: ${e.runtimeType}',
      );
    } finally {
      client.close();
    }
  }

  /// 4. 从用户自定义的规则仓库 URL 订阅拉取 Kazumi JSON 规则
  static Future<List<KazumiRule>> fetchRulesFromRepositoryUrl(
    String repoUrl,
  ) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      final resp = await client.get(
        Uri.parse(repoUrl.trim()),
        headers: const {'User-Agent': defaultUserAgent},
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        throw Exception('拉取规则仓库失败: HTTP ${resp.statusCode}');
      }
      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      return KazumiRule.parseRulesPayload(body);
    } finally {
      client.close();
    }
  }

  // ==================== Pure Parsing Helpers (Unit-Testable) ====================

  /// 解析搜索结果页 HTML（完整支持 XPath 与相对子节点 XPath）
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

  /// 解析详情页的多线路选集列表 (chapterRoads + chapterResult)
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
      for (int cIdx = 0; cIdx < chapterNodes.length; cIdx++) {
        final cNode = chapterNodes[cIdx];
        final href = _resolveHrefFromElement(cNode);
        if (href.isEmpty) continue;
        final text = cNode.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        chapters.add(
          KazumiChapter(
            title: text.isNotEmpty
                ? text
                : '第 ${(cIdx + 1).toString().padLeft(2, '0')} 集',
            playPageUrl: resolveUrl(rule.baseURL, href),
            index: cIdx + 1,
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

  static List<dom.Element> _queryNodes(dom.Element context, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty) return const [];

    // 1. XPath 优先（标准 Kazumi 规则全部采用 XPath，以 / 或 // 或 .// 开头）
    if (sel.startsWith('/') || sel.startsWith('.')) {
      try {
        final xpath = HtmlXPath.node(context);
        // 相对路径兼容：在子树节点内若规则写成 //a，转为 .//a 避免越界扫整棵树
        final effective =
            (context.parent != null && sel.startsWith('//')) ? '.$sel' : sel;
        final res = xpath.query(effective);
        return res.nodes
            .map((n) => n.node)
            .whereType<dom.Element>()
            .toList();
      } catch (_) {}
    }

    // 2. CSS 选择器兼容回退
    try {
      return context.querySelectorAll(sel);
    } catch (_) {
      return const [];
    }
  }

  static String _extractText(dom.Element context, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty) return context.text;
    if (sel.startsWith('/') || sel.startsWith('.')) {
      try {
        final xpath = HtmlXPath.node(context);
        final effective =
            (context.parent != null && sel.startsWith('//')) ? '.$sel' : sel;
        final res = xpath.query(effective);
        if (res.attr != null && res.attr!.trim().isNotEmpty) {
          return res.attr!.trim();
        }
        final firstNode = res.node;
        if (firstNode != null) {
          return firstNode.text?.trim() ?? '';
        }
      } catch (_) {}
    }
    try {
      final el = context.querySelector(sel);
      return el?.text.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  static String _extractHrefOrText(dom.Element context, String selector) {
    final sel = selector.trim();
    if (sel.isEmpty) return _resolveHrefFromElement(context);

    if (sel.startsWith('/') || sel.startsWith('.')) {
      try {
        final xpath = HtmlXPath.node(context);
        final effective =
            (context.parent != null && sel.startsWith('//')) ? '.$sel' : sel;
        // 如果规则明确指向 @href，直接取 attr；否则若指向 <a> 元素则自动取其 href
        final res = xpath.query(effective);
        if (res.attr != null && res.attr!.trim().isNotEmpty) {
          return res.attr!.trim();
        }
        final first = res.node?.node;
        if (first is dom.Element) {
          final href = _resolveHrefFromElement(first);
          if (href.isNotEmpty) return href;
          return first.text.trim();
        }
      } catch (_) {}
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

  static Future<String> _fetchSearchHtml(
    KazumiRule rule,
    String rawKeyword,
    String encodedKeyword,
  ) async {
    final ua = rule.userAgent.isNotEmpty ? rule.userAgent : defaultUserAgent;
    final ref = rule.referer.isNotEmpty ? rule.referer : rule.baseURL;

    if (rule.usePost && rule.searchURL.contains('?')) {
      final parts = rule.searchURL.split('?');
      final endpoint = parts.first;
      final bodyTemplate = parts.sublist(1).join('?');
      final postBody = bodyTemplate
          .replaceAll('@keyword', encodedKeyword)
          .replaceAll('{query}', encodedKeyword);
      final client = ProxyHttpClient.createClient(
        connectionTimeout: const Duration(seconds: 10),
      );
      try {
        final resp = await client.post(
          Uri.parse(endpoint),
          headers: {
            'User-Agent': ua,
            'Referer': ref,
            'Content-Type': 'application/x-www-form-urlencoded',
          },
          body: postBody,
        ).timeout(const Duration(seconds: 14));
        if (resp.statusCode == 200) {
          return utf8.decode(resp.bodyBytes, allowMalformed: true);
        }
      } finally {
        client.close();
      }
      return '';
    }

    final targetUrl = rule.searchURL
        .replaceAll('@keyword', encodedKeyword)
        .replaceAll('{query}', encodedKeyword);
    return _httpGetHtml(targetUrl, userAgent: ua, referer: ref);
  }

  static Future<String> _httpGetHtml(
    String url, {
    required String userAgent,
    required String referer,
  }) async {
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 10),
    );
    try {
      final resp = await client.get(
        Uri.parse(url),
        headers: {
          'User-Agent': userAgent,
          if (referer.isNotEmpty) 'Referer': referer,
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        },
      ).timeout(const Duration(seconds: 14));
      if (resp.statusCode == 200) {
        return utf8.decode(resp.bodyBytes, allowMalformed: true);
      }
      return '';
    } finally {
      client.close();
    }
  }
}
