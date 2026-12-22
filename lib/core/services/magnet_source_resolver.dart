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
  final String subtitleTag; // '简日双语' | '简中' | '繁日双语' | '繁中' | '外挂/未知'
  final bool isSimplified;
  final bool isTraditional;
  final int? episodeNumber;
  final String link; // magnet:?... 或 .torrent URL
  final int sizeBytes;
  final String sourceSlotName;
  final int priorityScore;
  final int? seeders;
  final int? leechers;
  final bool isPriorityFansub;
  final bool isSoftSubMkv;
  final bool isBatchPack;
  final int? episodeRangeStart;
  final int? episodeRangeEnd;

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
    this.seeders,
    this.leechers,
    this.isPriorityFansub = false,
    this.isSoftSubMkv = false,
    this.isBatchPack = false,
    this.episodeRangeStart,
    this.episodeRangeEnd,
  });

  /// 判断当前候选是否包含指定集数（支持单集精确匹配与合集范围覆盖）
  bool matchesEpisode(int ep) {
    if (isBatchPack) {
      if (episodeRangeStart != null && episodeRangeEnd != null) {
        return ep >= episodeRangeStart! && ep <= episodeRangeEnd!;
      }
      return true;
    }
    return episodeNumber == ep;
  }

  /// 用于 UI 卡片的集数标签（如 EP.02 / 01–28 合集 / 合集）
  String get episodeBadgeLabel {
    if (isBatchPack) {
      if (episodeRangeStart != null && episodeRangeEnd != null) {
        final s = episodeRangeStart!.toString().padLeft(2, '0');
        final e = episodeRangeEnd!.toString().padLeft(2, '0');
        return '$s–$e 合集';
      }
      return '合集';
    }
    if (episodeNumber != null) {
      return 'EP.${episodeNumber!.toString().padLeft(2, '0')}';
    }
    return '';
  }

  String get formattedSize {
    if (sizeBytes <= 0) return '--';
    if (sizeBytes >= 1024 * 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}

/// 检索结果与诊断轨迹（禁止静默无反应，明确展示用了什么关键词、命中哪些源、失败原因）
class MagnetSearchResult {
  final List<TorrentSourceCandidate> candidates;
  final String usedQuery;
  final List<String> diagnostics;

  const MagnetSearchResult({
    required this.candidates,
    required this.usedQuery,
    required this.diagnostics,
  });
}

/// 按字幕组聚合后的固定片源摘要（用于「固定片源」选择与覆盖集数显示）
class BtSourceGroupSummary {
  final String subGroup;
  final bool isPriorityFansub;
  final int itemCount;
  final Set<int> coveredEpisodes;
  final bool hasBatchPack;
  final int topPriorityScore;
  final String sampleSubtitleTag;

  const BtSourceGroupSummary({
    required this.subGroup,
    required this.isPriorityFansub,
    required this.itemCount,
    required this.coveredEpisodes,
    required this.hasBatchPack,
    required this.topPriorityScore,
    required this.sampleSubtitleTag,
  });

  bool coversEpisode(int ep) => hasBatchPack && coveredEpisodes.isEmpty
      ? true
      : coveredEpisodes.contains(ep);
}

/// 可配置 RSS / 磁力片源检索与智能排序器（V2.1）：
/// - 优先用简体中文番名搜索（自动剔除“第X季/Season/剧场版/副标题”等干扰后缀，无结果时自动缩短词或回退日文原名）
/// - 支持 Mikan 多镜像自动故障切换 (`mikanani.me` <-> `mikanime.tv`) 与 acg.rip / dmhy 并发聚合
class MagnetSourceResolver {
  static const _mikanMirrors = ['mikanani.me', 'mikanime.tv'];

  /// 生成分级搜索关键词队列：[清洗后的简中主名, 缩短核心简中名, 清洗后的日文原名]
  static List<String> buildSearchKeywords({
    required String titleCn,
    String? originalTitle,
  }) {
    final ordered = <String>[];
    void addUnique(String s) {
      final clean = s.trim();
      if (clean.length >= 2 && !ordered.contains(clean)) {
        ordered.add(clean);
      }
    }

    final cleanedCn = cleanSearchKeyword(titleCn);
    addUnique(cleanedCn);

    // 若标题包含冒号/空格/副标题，提取前半段核心词作为二次回退
    final shortCn = cleanedCn
        .split(RegExp(r'[：:／/\|]|(?:\s{2,})'))
        .first
        .trim();
    if (shortCn.length >= 2 && shortCn != cleanedCn) {
      addUnique(shortCn);
    }
    // 进一步去掉空格后的短词（如 "Re：从零开始的异世界生活 夺还篇" -> "从零开始的异世界生活"）
    final parts = cleanedCn.split(RegExp(r'\s+'));
    if (parts.length > 1 && parts.first.length >= 2) {
      addUnique(parts.first);
    }

    if (originalTitle != null && originalTitle.trim().isNotEmpty) {
      final cleanedOrig = cleanSearchKeyword(originalTitle);
      addUnique(cleanedOrig);
      final shortOrig = cleanedOrig.split(RegExp(r'[：:／/]')).first.trim();
      if (shortOrig.length >= 2) addUnique(shortOrig);
    }

    return ordered;
  }

  /// 剔除“第X季 / Season / Part / 剧场版 / OVA / 尖括号副标题”等搜索干扰后缀
  static String cleanSearchKeyword(String raw) {
    var s = raw.trim();
    s = s.replaceAll(RegExp(r'^(剧场版|劇場版|动画电影|电影版)\s*'), '');
    s = s.replaceAll(RegExp(r'[〈《][^〉》]*[〉》]'), ' ');
    s = s.replaceAll(
      RegExp(
        r'\s*(第[一二三四五六七八九十百\d]+[季期部话篇章]|Season\s*\d+|S\d+|Part\s*\d+|Final\s*Season|The\s*Final|OVA|OAD|SP|特别篇|前篇|后篇|完结篇).*$',
        caseSensitive: false,
      ),
      '',
    );
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.isEmpty ? raw.trim() : s;
  }

  /// 跨所有已启用的 RSS / 磁力插槽检索，支持多级关键词回退与 Mikan 镜像自动切换
  static Future<MagnetSearchResult> searchAcrossSlots({
    required List<SlotConfig> slots,
    required String animeTitle,
    String? originalTitle,
    int? targetEpisode,
    void Function(String status)? onProgress,
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();

    final activeSlots = slots
        .where(
          (s) =>
              s.enabled &&
              s.kind == 'source' &&
              (s.slotType == 'rss_magnet' || s.slotType == 'official_channel'),
        )
        .toList();

    final diagnostics = <String>[];
    if (activeSlots.isEmpty) {
      diagnostics.add('未启用任何 RSS/磁力片源插槽，请在「我」页面开启或添加');
      return MagnetSearchResult(
        candidates: const [],
        usedQuery: animeTitle,
        diagnostics: diagnostics,
      );
    }

    final keywords = buildSearchKeywords(
      titleCn: animeTitle,
      originalTitle: originalTitle,
    );

    for (final kw in keywords) {
      onProgress?.call('正在用「$kw」检索 ${activeSlots.length} 个片源插槽...');
      final futures = activeSlots.map((slot) {
        final urlTemplate = (slot.config['url'] as String? ?? '').trim();
        return _querySlotWithMirrorFailover(
          slotName: slot.name,
          urlTemplate: urlTemplate,
          query: kw,
          targetEpisode: targetEpisode,
          diagnostics: diagnostics,
        );
      }).toList();

      final nested = await Future.wait(futures);
      final merged = <TorrentSourceCandidate>[];
      final seenKeys = <String>{};

      for (final list in nested) {
        for (final item in list) {
          final dedupeKey = _dedupeKeyForCandidate(item);
          if (seenKeys.add(dedupeKey)) {
            merged.add(item);
          }
        }
      }

      if (merged.isNotEmpty) {
        merged.sort((a, b) {
          final byScore = b.priorityScore.compareTo(a.priorityScore);
          if (byScore != 0) return byScore;
          final bySeeders = (b.seeders ?? -1).compareTo(a.seeders ?? -1);
          if (bySeeders != 0) return bySeeders;
          final byGroup = a.subGroup.compareTo(b.subGroup);
          if (byGroup != 0) return byGroup;
          return b.sizeBytes.compareTo(a.sizeBytes);
        });
        onProgress?.call('已用「$kw」检索到 ${merged.length} 条高清片源');
        return MagnetSearchResult(
          candidates: merged,
          usedQuery: kw,
          diagnostics: diagnostics,
        );
      }

      diagnostics.add('关键词「$kw」暂未命中，尝试下一个回退关键词...');
    }

    return MagnetSearchResult(
      candidates: const [],
      usedQuery: keywords.isNotEmpty ? keywords.first : animeTitle,
      diagnostics: diagnostics,
    );
  }

  static Future<List<TorrentSourceCandidate>> _querySlotWithMirrorFailover({
    required String slotName,
    required String urlTemplate,
    required String query,
    int? targetEpisode,
    required List<String> diagnostics,
  }) async {
    if (urlTemplate.isEmpty) return const [];

    // 构造镜像 URL 候选：若为蜜柑域名，超时时自动切换到备用镜像 (mikanani.me <-> mikanime.tv)
    final templatesToTry = <String>[urlTemplate];
    for (final mirror in _mikanMirrors) {
      if (urlTemplate.contains(mirror)) {
        for (final alt in _mikanMirrors) {
          if (alt != mirror) {
            templatesToTry.add(urlTemplate.replaceFirst(mirror, alt));
          }
        }
        break;
      }
    }

    for (final tmpl in templatesToTry) {
      final encoded = Uri.encodeQueryComponent(query);
      final resolvedUrl =
          tmpl.contains('{query}') ? tmpl.replaceAll('{query}', encoded) : tmpl;
      final uri = Uri.tryParse(resolvedUrl);
      if (uri == null || !uri.hasScheme) continue;

      final client = ProxyHttpClient.createClient(
        connectionTimeout: const Duration(seconds: 9),
      );
      try {
        final resp = await client.get(
          uri,
          headers: const {
            'User-Agent': 'PrivateAnimeTerminal/2.1',
            'Accept': 'application/rss+xml, application/xml, text/xml',
          },
        ).timeout(const Duration(seconds: 12));

        if (resp.statusCode == 200) {
          final parsed = parseRssXml(
            utf8.decode(resp.bodyBytes, allowMalformed: true),
            sourceSlotName: slotName,
            filterKeyword: tmpl.contains('{query}') ? null : query,
            targetEpisode: targetEpisode,
          );
          diagnostics.add('$slotName (${uri.host}) → 命中 ${parsed.length} 条');
          return parsed;
        } else {
          diagnostics.add('$slotName (${uri.host}) HTTP ${resp.statusCode}');
        }
      } catch (e) {
        diagnostics.add('$slotName (${uri.host}) 失败: ${e.runtimeType}');
      } finally {
        client.close();
      }
    }
    return const [];
  }

  /// 纯解析方法（支持 Mikan / DMHY / ACG.RIP / 通用 BT RSS XML）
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

      final enclosure = item.getElement('enclosure');
      String? link = enclosure?.getAttribute('url')?.trim();
      final lengthAttr = enclosure?.getAttribute('length');
      int sizeBytes = int.tryParse(lengthAttr ?? '') ?? 0;

      // 兼容 Mikan <torrent><contentLength> 与 Nyaa <nyaa:size> / <nyaa:seeders> / <nyaa:infoHash>
      if (sizeBytes <= 0) {
        final contentLenEl = item.findAllElements('contentLength').firstOrNull;
        sizeBytes = int.tryParse(contentLenEl?.innerText.trim() ?? '') ?? 0;
      }
      if (sizeBytes <= 0) {
        final nyaaSizeText =
            _findElementTextByLocalName(item, 'size') ?? '';
        sizeBytes = _parseHumanFileSize(nyaaSizeText);
      }

      final seeders = int.tryParse(
        _findElementTextByLocalName(item, 'seeders') ?? '',
      );
      final leechers = int.tryParse(
        _findElementTextByLocalName(item, 'leechers') ?? '',
      );
      final infoHash =
          (_findElementTextByLocalName(item, 'infoHash') ?? '').trim();

      final fallbackLink = item.getElement('link')?.innerText.trim();
      if (link == null || link.isEmpty) {
        if (infoHash.isNotEmpty) {
          link =
              'magnet:?xt=urn:btih:$infoHash&dn=${Uri.encodeQueryComponent(rawTitle)}';
        } else {
          link = fallbackLink;
        }
      }
      if (link == null || link.isEmpty) continue;

      results.add(
        analyzeCandidate(
          title: rawTitle,
          link: link,
          sizeBytes: sizeBytes,
          sourceSlotName: sourceSlotName,
          targetEpisode: targetEpisode,
          seeders: seeders,
          leechers: leechers,
        ),
      );
    }

    results.sort((a, b) {
      final byScore = b.priorityScore.compareTo(a.priorityScore);
      if (byScore != 0) return byScore;
      return (b.seeders ?? -1).compareTo(a.seeders ?? -1);
    });
    return results;
  }

  /// V3.2 优选顶级字幕组关键词（置顶权重拉满）
  static const _priorityFansubTokens = [
    '喵萌奶茶屋',
    '喵萌production',
    'nekomoe',
    'vcb-studio',
    'vcb-s',
    'lolihouse',
    '樱都字幕组',
    '桜都字幕组',
    'sakurato',
  ];

  static bool isPriorityFansubName(String subGroup, String fullTitle) {
    final hay = '$subGroup $fullTitle'.toLowerCase();
    return _priorityFansubTokens.any(hay.contains);
  }

  static TorrentSourceCandidate analyzeCandidate({
    required String title,
    required String link,
    required int sizeBytes,
    required String sourceSlotName,
    int? targetEpisode,
    int? seeders,
    int? leechers,
  }) {
    final upper = title.toUpperCase();

    final groupMatch =
        RegExp(r'^\s*[\[\【]([^\]\】]{1,36})[\]\】]').firstMatch(title);
    final subGroup = groupMatch?.group(1)?.trim() ?? '通用发布组';

    final releaseType = MediaFilenameParser.inferReleaseType(title);
    final isPriorityGroup = isPriorityFansubName(subGroup, title);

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

    final isSoftSubMkv = upper.contains('MKV') ||
        title.contains('内封') ||
        title.contains('內封') ||
        title.contains('软字幕') ||
        ((releaseType == 'BD 原画' || isPriorityGroup) &&
            !upper.contains('MP4') &&
            !title.contains('内嵌'));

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

    // 优先识别合集范围（如 [01-28]、01~12、全集、Complete），避免把 [01-28] 误判成单集 EP.01
    final batchInfo = _detectBatchPack(title);
    final bool isBatchPack = batchInfo.isBatch;
    final int? rangeStart = batchInfo.start;
    final int? rangeEnd = batchInfo.end;
    final int? ep = isBatchPack ? null : _extractOptionalEpisode(title);

    // V3.2 排序权重：
    // 1. 优选字幕组置顶（喵萌奶茶屋 / 喵萌Production / VCB-Studio / LoliHouse / 樱都字幕组）
    // 2. 简中软字幕 MKV > 繁中软字幕 MKV > 1080p/BD > 活跃做种数 + 精确集数匹配
    int score = 0;
    if (isPriorityGroup) score += 120;

    if (hasChs && isSoftSubMkv) {
      score += 80;
    } else if (hasChs) {
      score += 62;
    } else if (hasCht && isSoftSubMkv) {
      score += 58;
    } else if (hasCht) {
      score += 42;
    } else if (isSoftSubMkv) {
      score += 18;
    }
    if (hasJp) score += 6;

    if (releaseType == 'BD 原画') {
      score += 34;
    } else if (releaseType == 'WEB-DL') {
      score += 22;
    } else {
      score += 10;
    }

    if (resolution == '2160p') {
      score += 16;
    } else if (resolution == '1080p') {
      score += 14;
    } else {
      score += 4;
    }

    if (codec.contains('HEVC') || codec.contains('AV1')) {
      score += 8;
    }

    if (seeders != null && seeders > 0) {
      score += (seeders.clamp(0, 200) ~/ 4);
    }

    if (targetEpisode != null && ep == targetEpisode) {
      score += 36;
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
      seeders: seeders,
      leechers: leechers,
      isPriorityFansub: isPriorityGroup,
      isSoftSubMkv: isSoftSubMkv,
      isBatchPack: isBatchPack,
      episodeRangeStart: rangeStart,
      episodeRangeEnd: rangeEnd,
    );
  }

  /// 按当前目标集数重排与可选筛选：精确单集 (+300) > 覆盖合集 (+220) > 同字幕组延续 (+60) > 综合分与做种数
  static List<TorrentSourceCandidate> rankAndFilterForEpisode(
    List<TorrentSourceCandidate> candidates, {
    required int episode,
    String? preferredSubGroup,
    bool onlyMatching = false,
  }) {
    if (candidates.isEmpty) return const [];

    int effectiveScore(TorrentSourceCandidate c) {
      int bonus = 0;
      if (!c.isBatchPack && c.episodeNumber == episode) {
        bonus += 300;
      } else if (c.isBatchPack && c.matchesEpisode(episode)) {
        bonus += 220;
      }
      if (preferredSubGroup != null &&
          preferredSubGroup.isNotEmpty &&
          c.subGroup.toLowerCase() == preferredSubGroup.toLowerCase()) {
        bonus += 60;
      }
      return c.priorityScore + bonus;
    }

    List<TorrentSourceCandidate> pool = candidates;
    if (onlyMatching) {
      final matched = candidates.where((c) => c.matchesEpisode(episode)).toList();
      if (matched.isNotEmpty) {
        pool = matched;
      }
    }

    final sorted = List<TorrentSourceCandidate>.from(pool);
    sorted.sort((a, b) {
      final byEff = effectiveScore(b).compareTo(effectiveScore(a));
      if (byEff != 0) return byEff;
      final bySeed = (b.seeders ?? -1).compareTo(a.seeders ?? -1);
      if (bySeed != 0) return bySeed;
      return b.sizeBytes.compareTo(a.sizeBytes);
    });
    return sorted;
  }

  static ({bool isBatch, int? start, int? end}) _detectBatchPack(String title) {
    final rangeMatch = RegExp(
      r'[\[\(【\s](\d{1,3})\s*[-~～]\s*(\d{1,3})(?:\s*(?:集|话|話|END|Fin|修正|合集|全集))*[\]\)】\s]',
      caseSensitive: false,
    ).firstMatch(title);
    if (rangeMatch != null) {
      final s = int.tryParse(rangeMatch.group(1)!);
      final e = int.tryParse(rangeMatch.group(2)!);
      if (s != null && e != null && s >= 0 && e > s && e <= 2000) {
        // 排除年份区间（如 2023-2024）或分辨率数字
        if (!(s >= 1900 && e >= 1900)) {
          return (isBatch: true, start: s, end: e);
        }
      }
    }

    final totalMatch = RegExp(r'全\s*(\d{1,3})\s*[集话話]').firstMatch(title);
    if (totalMatch != null) {
      final total = int.tryParse(totalMatch.group(1)!);
      if (total != null && total > 1 && total <= 2000) {
        return (isBatch: true, start: 1, end: total);
      }
    }

    if (RegExp(r'(合集|全集|\bComplete\b|\bBatch\b)', caseSensitive: false)
        .hasMatch(title)) {
      return (isBatch: true, start: null, end: null);
    }

    return (isBatch: false, start: null, end: null);
  }

  /// 汇总所有字幕组及其覆盖集数（用于 UI 展示「固定片源」切换胶囊）
  static List<BtSourceGroupSummary> summarizeSourceGroups(
    List<TorrentSourceCandidate> candidates,
  ) {
    if (candidates.isEmpty) return const [];

    final grouped = <String, List<TorrentSourceCandidate>>{};
    final displayNames = <String, String>{};
    for (final c in candidates) {
      final key = c.subGroup.trim().toLowerCase();
      grouped.putIfAbsent(key, () => []).add(c);
      displayNames.putIfAbsent(key, () => c.subGroup);
    }

    final summaries = <BtSourceGroupSummary>[];
    grouped.forEach((key, list) {
      final covered = <int>{};
      bool hasBatch = false;
      bool isPriority = false;
      int topScore = -1;
      String sampleSubTag = '';

      for (final c in list) {
        if (c.isPriorityFansub) isPriority = true;
        if (c.priorityScore > topScore) {
          topScore = c.priorityScore;
          sampleSubTag = c.subtitleTag;
        }
        if (c.isBatchPack) {
          hasBatch = true;
          if (c.episodeRangeStart != null && c.episodeRangeEnd != null) {
            final start = c.episodeRangeStart!.clamp(1, 200);
            final end = c.episodeRangeEnd!.clamp(1, 200);
            for (int ep = start; ep <= end; ep++) {
              covered.add(ep);
            }
          }
        } else if (c.episodeNumber != null &&
            c.episodeNumber! >= 1 &&
            c.episodeNumber! <= 200) {
          covered.add(c.episodeNumber!);
        }
      }

      summaries.add(
        BtSourceGroupSummary(
          subGroup: displayNames[key] ?? key,
          isPriorityFansub: isPriority,
          itemCount: list.length,
          coveredEpisodes: covered,
          hasBatchPack: hasBatch,
          topPriorityScore: topScore,
          sampleSubtitleTag: sampleSubTag,
        ),
      );
    });

    summaries.sort((a, b) {
      if (a.isPriorityFansub != b.isPriorityFansub) {
        return a.isPriorityFansub ? -1 : 1;
      }
      final byScore = b.topPriorityScore.compareTo(a.topPriorityScore);
      if (byScore != 0) return byScore;
      final byCov = b.coveredEpisodes.length.compareTo(a.coveredEpisodes.length);
      if (byCov != 0) return byCov;
      return b.itemCount.compareTo(a.itemCount);
    });
    return summaries;
  }

  /// 在已锁定的固定字幕组内严格匹配目标集数；若该组未收录此集则返回 null（绝不静默跳组）
  static TorrentSourceCandidate? pickBestFromLockedGroup(
    List<TorrentSourceCandidate> candidates, {
    required String lockedSubGroup,
    required int episode,
    String? preferredSubtitleTag,
    String? preferredReleaseType,
    String? preferredResolution,
  }) {
    final targetKey = lockedSubGroup.trim().toLowerCase();
    final matches = candidates
        .where(
          (c) =>
              c.subGroup.trim().toLowerCase() == targetKey &&
              c.matchesEpisode(episode),
        )
        .toList();
    if (matches.isEmpty) return null;

    int score(TorrentSourceCandidate c) {
      int s = c.priorityScore;
      if (!c.isBatchPack && c.episodeNumber == episode) {
        s += 300;
      } else if (c.isBatchPack) {
        s += 220;
      }
      if (preferredSubtitleTag != null &&
          preferredSubtitleTag.isNotEmpty &&
          c.subtitleTag == preferredSubtitleTag) {
        s += 120;
      }
      if (preferredReleaseType != null &&
          preferredReleaseType.isNotEmpty &&
          c.releaseType == preferredReleaseType) {
        s += 80;
      }
      if (preferredResolution != null &&
          preferredResolution.isNotEmpty &&
          c.resolution == preferredResolution) {
        s += 40;
      }
      if (c.seeders != null && c.seeders! > 0) {
        s += c.seeders!.clamp(0, 120) ~/ 3;
      }
      return s;
    }

    matches.sort((a, b) {
      final byScore = score(b).compareTo(score(a));
      if (byScore != 0) return byScore;
      return b.sizeBytes.compareTo(a.sizeBytes);
    });
    return matches.first;
  }

  static String _dedupeKeyForCandidate(TorrentSourceCandidate item) {
    final btih = RegExp(r'btih:([a-fA-F0-9]{32,40})', caseSensitive: false)
        .firstMatch(item.link)
        ?.group(1)
        ?.toLowerCase();
    if (btih != null && btih.isNotEmpty) return 'btih:$btih';
    final normalizedTitle = item.title
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '')
        .trim();
    return 't:$normalizedTitle|${item.link}';
  }

  static String? _findElementTextByLocalName(
    XmlElement parent,
    String localName,
  ) {
    final target = localName.toLowerCase();
    for (final el in parent.descendants.whereType<XmlElement>()) {
      if (el.name.local.toLowerCase() == target) {
        final txt = el.innerText.trim();
        if (txt.isNotEmpty) return txt;
      }
    }
    return null;
  }

  static int _parseHumanFileSize(String text) {
    final m = RegExp(
      r'([\d.]+)\s*(KiB|KB|MiB|MB|GiB|GB|TiB|TB)',
      caseSensitive: false,
    ).firstMatch(text);
    if (m == null) return 0;
    final val = double.tryParse(m.group(1) ?? '') ?? 0;
    final unit = (m.group(2) ?? '').toUpperCase();
    if (unit.startsWith('T')) return (val * 1024 * 1024 * 1024 * 1024).round();
    if (unit.startsWith('G')) return (val * 1024 * 1024 * 1024).round();
    if (unit.startsWith('M')) return (val * 1024 * 1024).round();
    if (unit.startsWith('K')) return (val * 1024).round();
    return 0;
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
