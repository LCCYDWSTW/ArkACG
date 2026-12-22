import 'dart:convert';

import 'package:xml/xml.dart';

import '../../domain/slots/provider_slots.dart';
import '../../plugins/builtin_slots.dart';
import '../network/proxy_http_client.dart';

/// 解析并打标后的高清磁力 / 种子片源候选
class TorrentSourceCandidate {
  final String title;
  final String subGroup;
  final String releaseType; // 'BD 原画' | 'WEB-DL' | 'TV'
  final String resolution; // '2160p' | '1080p' | '720p'
  final String codec; // 'HEVC 10bit' | 'AV1' | 'Hi10P' | 'AVC'
  final String subtitleTag; // '简日双语' | '简中' | '繁日双语' | '繁中' | '未知字幕'
  final bool isSimplified;
  final bool isTraditional;
  final int? episodeNumber;
  final String link; // magnet:?... 或 .torrent URL
  final int sizeBytes;
  final String sourceSlotName;
  final int priorityScore;

  const TorrentSourceCandidate({
    required this.title,
    required this.subGroup,
    required this.releaseType,
    required this.resolution,
    required this.codec,
    required this.subtitleTag,
    required this.isSimplified,
    required this.isTraditional,
    required this.episodeNumber,
    required this.link,
    required this.sizeBytes,
    required this.sourceSlotName,
    required this.priorityScore,
  });

  String get formattedSize {
    if (sizeBytes <= 0) return '--';
    if (sizeBytes >= 1024 * 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}

/// 可配置 RSS / 磁力片源检索与智能排序器（零硬编码域名，全部读取用户插槽配置）
class MagnetSourceResolver {
  /// 从所有已启用的 rss_magnet / official_channel 插槽并发检索片源并智能打标排序
  static Future<List<TorrentSourceCandidate>> searchAcrossSlots({
    required List<SlotConfig> slots,
    required String animeTitle,
    String? originalTitle,
    int? targetEpisode,
  }) async {
    final activeSlots = slots.where(
      (s) =>
          s.enabled &&
          s.kind == 'source' &&
          (s.slotType == 'rss_magnet' || s.slotType == 'official_channel'),
    );

    final queryPrimary = animeTitle.trim();
    final queryFallback = (originalTitle ?? '').trim();
    final futures = <Future<List<TorrentSourceCandidate>>>[];

    for (final slot in activeSlots) {
      final urlTemplate = (slot.config['url'] as String? ?? '').trim();
      if (urlTemplate.isEmpty) continue;
      futures.add(
        _querySingleRssSlot(
          slotName: slot.name,
          urlTemplate: urlTemplate,
          query: queryPrimary,
          fallbackQuery: queryFallback,
          targetEpisode: targetEpisode,
        ),
      );
    }

    if (futures.isEmpty) return const [];
    final nested = await Future.wait(futures);
    final merged = <TorrentSourceCandidate>[];
    final seenLinks = <String>{};

    for (final list in nested) {
      for (final item in list) {
        if (seenLinks.add(item.link)) {
          merged.add(item);
        }
      }
    }

    // 默认按「简中/繁中优先 + BD/1080p高码率优先 + 精确匹配当前集 + 字幕组归类」排序
    merged.sort((a, b) {
      final byScore = b.priorityScore.compareTo(a.priorityScore);
      if (byScore != 0) return byScore;
      final byGroup = a.subGroup.compareTo(b.subGroup);
      if (byGroup != 0) return byGroup;
      return b.sizeBytes.compareTo(a.sizeBytes);
    });

    return merged;
  }

  static Future<List<TorrentSourceCandidate>> _querySingleRssSlot({
    required String slotName,
    required String urlTemplate,
    required String query,
    required String fallbackQuery,
    int? targetEpisode,
  }) async {
    Future<List<TorrentSourceCandidate>> fetchWith(String q) async {
      final encoded = Uri.encodeQueryComponent(q);
      final resolvedUrl = urlTemplate.contains('{query}')
          ? urlTemplate.replaceAll('{query}', encoded)
          : urlTemplate;
      final uri = Uri.tryParse(resolvedUrl);
      if (uri == null || !uri.hasScheme) return const [];

      final client = ProxyHttpClient.createClient(
        connectionTimeout: const Duration(seconds: 10),
      );
      try {
        final resp = await client.get(
          uri,
          headers: const {
            'User-Agent': 'PrivateAnimeTerminal/2.0',
            'Accept': 'application/rss+xml, application/xml, text/xml',
          },
        ).timeout(const Duration(seconds: 12));
        if (resp.statusCode != 200) return const [];
        return parseRssXml(
          utf8.decode(resp.bodyBytes, allowMalformed: true),
          sourceSlotName: slotName,
          filterKeyword: urlTemplate.contains('{query}') ? null : q,
          targetEpisode: targetEpisode,
        );
      } catch (_) {
        return const [];
      } finally {
        client.close();
      }
    }

    final primary = await fetchWith(query);
    if (primary.isNotEmpty ||
        fallbackQuery.isEmpty ||
        fallbackQuery == query) {
      return primary;
    }
    return fetchWith(fallbackQuery);
  }

  /// 纯解析方法（便于单元测试直接验证 RSS 解析、字幕组归类与优先级排序）
  static List<TorrentSourceCandidate> parseRssXml(
    String xmlString, {
    required String sourceSlotName,
    String? filterKeyword,
    int? targetEpisode,
  }) {
    final doc = XmlDocument.parse(xmlString);
    final items = doc.findAllElements('item');
    final lowerFilter = filterKeyword?.trim().toLowerCase();
    final results = <TorrentSourceCandidate>[];

    for (final item in items) {
      final rawTitle = item.getElement('title')?.innerText.trim() ?? '';
      if (rawTitle.isEmpty) continue;
      if (lowerFilter != null &&
          lowerFilter.isNotEmpty &&
          !rawTitle.toLowerCase().contains(lowerFilter)) {
        continue;
      }

      // 优先提取 enclosure（.torrent 或 magnet），其次 link
      final enclosure = item.getElement('enclosure');
      String? link = enclosure?.getAttribute('url')?.trim();
      final lengthAttr = enclosure?.getAttribute('length');
      int sizeBytes = int.tryParse(lengthAttr ?? '') ?? 0;

      // 蜜柑计划 <torrent><contentLength> 字段支持
      if (sizeBytes <= 0) {
        final contentLenEl = item.findAllElements('contentLength').firstOrNull;
        sizeBytes = int.tryParse(contentLenEl?.innerText.trim() ?? '') ?? 0;
      }

      final fallbackLink = item.getElement('link')?.innerText.trim();
      if (link == null || link.isEmpty) {
        link = fallbackLink;
      }
      if (link == null || link.isEmpty) continue;

      results.add(
        analyzeCandidate(
          title: rawTitle,
          link: link,
          sizeBytes: sizeBytes,
          sourceSlotName: sourceSlotName,
          targetEpisode: targetEpisode,
        ),
      );
    }

    results.sort((a, b) => b.priorityScore.compareTo(a.priorityScore));
    return results;
  }

  /// 对单条发布标题执行字幕组提取、画质/字幕语言打标及综合排序打分
  static TorrentSourceCandidate analyzeCandidate({
    required String title,
    required String link,
    required int sizeBytes,
    required String sourceSlotName,
    int? targetEpisode,
  }) {
    final upper = title.toUpperCase();

    // 1. 提取字幕组名称（取开头 [...] 或 【...】）
    final groupMatch = RegExp(r'^\s*[\[\【]([^\]\】]{1,36})[\]\】]').firstMatch(title);
    final subGroup = groupMatch?.group(1)?.trim() ?? '通用发布组';

    // 2. 发行版本
    final releaseType = MediaFilenameParser.inferReleaseType(title);

    // 3. 分辨率与编码
    final resolution = (upper.contains('2160P') || upper.contains('4K'))
        ? '2160p'
        : (upper.contains('720P') ? '720p' : '1080p');
    final codec = upper.contains('AV1')
        ? 'AV1 10bit'
        : (upper.contains('HEVC') ||
                upper.contains('X265') ||
                upper.contains('H265') ||
                upper.contains('MA10P'))
            ? 'HEVC 10bit'
            : (upper.contains('HI10P') || upper.contains('10BIT'))
                ? 'Hi10P'
                : 'AVC';

    // 4. 字幕语言打标（简中 / 繁中 / 双语）
    final hasChs = title.contains('简') ||
        title.contains('簡') ||
        upper.contains('CHS') ||
        upper.contains('GB') ||
        upper.contains('SC') ||
        upper.contains('JPSC');
    final hasCht = title.contains('繁') ||
        upper.contains('CHT') ||
        upper.contains('BIG5') ||
        upper.contains('TC') ||
        upper.contains('JPTC');
    final hasJp = title.contains('日') ||
        upper.contains('JPSC') ||
        upper.contains('JPTC') ||
        upper.contains('JPN');

    String subtitleTag = '外挂/未知';
    if (hasChs && hasJp) {
      subtitleTag = '简日双语';
    } else if (hasChs) {
      subtitleTag = '简中';
    } else if (hasCht && hasJp) {
      subtitleTag = '繁日双语';
    } else if (hasCht) {
      subtitleTag = '繁中';
    }

    // 5. 集数解析
    final ep = _extractOptionalEpisode(title);

    // 6. 综合优先级评分：简中/繁中优先 + BD/1080p高码率优先 + 集数精确匹配优先
    int score = 0;
    if (hasChs) {
      score += 45;
    } else if (hasCht) {
      score += 34; // 配合内置 OpenCC 一键繁转简同样顶级体验
    }
    if (hasJp) score += 4;

    if (releaseType == 'BD 原画') {
      score += 32;
    } else if (releaseType == 'WEB-DL') {
      score += 20;
    } else {
      score += 10;
    }

    if (resolution == '2160p') {
      score += 14;
    } else if (resolution == '1080p') {
      score += 12;
    } else {
      score += 4;
    }

    if (codec.contains('HEVC') || codec.contains('AV1')) {
      score += 8;
    }

    if (targetEpisode != null && ep == targetEpisode) {
      score += 28;
    }

    return TorrentSourceCandidate(
      title: title,
      subGroup: subGroup,
      releaseType: releaseType,
      resolution: resolution,
      codec: codec,
      subtitleTag: subtitleTag,
      isSimplified: hasChs,
      isTraditional: hasCht,
      episodeNumber: ep,
      link: link,
      sizeBytes: sizeBytes,
      sourceSlotName: sourceSlotName,
      priorityScore: score,
    );
  }

  static int? _extractOptionalEpisode(String title) {
    final patterns = [
      RegExp(r'S\d{1,2}E(\d{1,3})', caseSensitive: false),
      RegExp(r'EP\.?\s*(\d{1,3})', caseSensitive: false),
      RegExp(r'第\s*(\d{1,3})\s*[话集話]'),
      RegExp(r'[\[\s\-_](\d{2,3})(?:v\d)?[\]\s\-_.]'),
    ];
    for (final reg in patterns) {
      final m = reg.firstMatch(title);
      if (m != null) {
        final n = int.tryParse(m.group(1)!);
        if (n != null && n > 0 && n < 2000) return n;
      }
    }
    return null;
  }
}
