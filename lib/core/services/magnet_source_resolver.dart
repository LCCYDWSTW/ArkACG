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
  final String torrentUrl; // V4.3: 保留上游 RSS 提供的 .torrent 种子直链，优先直传减少 DHT 冷启动等待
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
  final String infoHash; // 规范化 40 位小写十六进制 InfoHash（支持 Hex/Base32/.torrent URL）
  final List<String> matchedSources; // 合并去重后命中的索引源短名列表（如 ['Nyaa', 'Mikan']）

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
    this.torrentUrl = '',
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
    this.infoHash = '',
    this.matchedSources = const [],
  });

  /// 是否具备有效 InfoHash 或可下载的 .torrent 链接
  bool get hasValidTorrentRef {
    if (infoHash.isNotEmpty || torrentUrl.isNotEmpty) return true;
    final lower = link.toLowerCase();
    return lower.contains('btih:') || lower.contains('.torrent');
  }

  /// V4.3 空壳 / 死种健康度标记（0 MB 且无种子直链、无有效 InfoHash 或 0 做种）
  bool get isLowHealth {
    if (!hasValidTorrentRef) return true;
    if (seeders != null && seeders! <= 0) return true;
    if (sizeBytes <= 0 && torrentUrl.isEmpty) return true;
    return false;
  }

  /// 合并后的索引源短徽章文本（如 "Nyaa · Mikan"）
  String get mergedSourcesLabel {
    if (matchedSources.isNotEmpty) return matchedSources.join(' · ');
    return MagnetSourceResolver.shortIndexSourceName(sourceSlotName);
  }

  /// 一眼看懂画质等级徽章
  ({String tier, String label}) get qualityGrade {
    final isHighBit = codec.contains('10bit') ||
        codec == 'Hi10P' ||
        codec.contains('AV1');
    if ((releaseType == 'BD 原画' && isHighBit) || resolution == '2160p') {
      return (tier: 'S', label: 'S级 · BD 10bit 高码率');
    }
    if (resolution == '1080p' &&
        (releaseType == 'WEB-DL' || releaseType == 'BD 原画')) {
      return (tier: 'A', label: 'A级 · WEB 1080p');
    }
    return (tier: 'B', label: 'B级 · 常规压制');
  }

  /// 清晰体积与预估码率（合集自动折算单集均摊大小与单集真实均摊码率）
  String formatSizeAndBitrate({int fallbackEpisodeCount = 12}) {
    if (sizeBytes <= 0) return '体积未知';
    if (isBatchPack) {
      final epCount = (episodeRangeStart != null && episodeRangeEnd != null)
          ? (episodeRangeEnd! - episodeRangeStart! + 1).clamp(1, 200)
          : fallbackEpisodeCount.clamp(2, 200);
      final perEpBytes = sizeBytes / epCount;
      final perEpMb = perEpBytes / (1024 * 1024);
      final perEpMbps = (perEpBytes * 8.0) / (1440.0 * 1000000.0);
      return '$formattedSize（$epCount集 · 均 ${perEpMb.round()} MB/集 · 约 ${perEpMbps.toStringAsFixed(1)} Mbps）';
    }
    // 单集默认按 24 分钟（1440s）估算平均码率
    final mbps = (sizeBytes * 8.0) / (1440.0 * 1000000.0);
    return '$formattedSize · 约 ${mbps.toStringAsFixed(1)} Mbps';
  }

  /// 活跃度状态文案与级别（fast / ok / slow / unknown）
  ({String label, String level}) get seederStatus {
    final s = seeders;
    if (s == null) return (label: '活跃度未知', level: 'unknown');
    if (s <= 0) return (label: '0 做种 · 可能较慢', level: 'slow');
    if (s >= 20) return (label: '$s 做种 · 极速', level: 'fast');
    return (label: '$s 做种 · 流畅', level: 'ok');
  }

  TorrentSourceCandidate copyWith({
    String? link,
    String? torrentUrl,
    int? sizeBytes,
    int? priorityScore,
    int? seeders,
    int? leechers,
    bool? isPriorityFansub,
    bool? isSoftSubMkv,
    bool? isBatchPack,
    int? episodeRangeStart,
    int? episodeRangeEnd,
    String? infoHash,
    List<String>? matchedSources,
  }) =>
      TorrentSourceCandidate(
        title: title,
        subGroup: subGroup,
        releaseType: releaseType,
        resolution: resolution,
        codec: codec,
        subtitleTag: subtitleTag,
        isSimplified: isSimplified,
        isTraditional: isTraditional,
        episodeNumber: episodeNumber,
        link: link ?? this.link,
        torrentUrl: torrentUrl ?? this.torrentUrl,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        sourceSlotName: sourceSlotName,
        priorityScore: priorityScore ?? this.priorityScore,
        seeders: seeders ?? this.seeders,
        leechers: leechers ?? this.leechers,
        isPriorityFansub: isPriorityFansub ?? this.isPriorityFansub,
        isSoftSubMkv: isSoftSubMkv ?? this.isSoftSubMkv,
        isBatchPack: isBatchPack ?? this.isBatchPack,
        episodeRangeStart: episodeRangeStart ?? this.episodeRangeStart,
        episodeRangeEnd: episodeRangeEnd ?? this.episodeRangeEnd,
        infoHash: infoHash ?? this.infoHash,
        matchedSources: matchedSources ?? this.matchedSources,
      );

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

  bool get hasDirectTorrentUrl => torrentUrl.trim().isNotEmpty;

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
  final bool hasUnrangedBatchPack;
  final int? maxSeeders;
  final int topPriorityScore;
  final String sampleSubtitleTag;
  final TorrentSourceCandidate representative;

  const BtSourceGroupSummary({
    required this.subGroup,
    required this.isPriorityFansub,
    required this.itemCount,
    required this.coveredEpisodes,
    required this.hasBatchPack,
    this.hasUnrangedBatchPack = false,
    this.maxSeeders,
    required this.topPriorityScore,
    required this.sampleSubtitleTag,
    required this.representative,
  });

  bool get isLowHealth => representative.isLowHealth;

  bool coversEpisode(int ep) =>
      hasUnrangedBatchPack ||
      (hasBatchPack && coveredEpisodes.isEmpty) ||
      coveredEpisodes.contains(ep);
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

    // 若标题包含冒号/波浪号/破折号/副标题（如「决斗大师 LOST ～追忆的水晶～」），提取前半段主干作为精准回退
    final shortCn = cleanedCn
        .split(RegExp(r'[：:／/\|～~—－]|(?:\s{2,})'))
        .first
        .trim();
    if (shortCn.length >= 2 && shortCn != cleanedCn) {
      addUnique(shortCn);
    }
    // 进一步去掉空格后的首词核心名（如 "决斗大师 LOST" -> "决斗大师"）
    final parts = cleanedCn.split(RegExp(r'\s+'));
    if (parts.length > 1 && parts.first.length >= 2) {
      addUnique(parts.first);
    }

    if (originalTitle != null && originalTitle.trim().isNotEmpty) {
      final cleanedOrig = cleanSearchKeyword(originalTitle);
      addUnique(cleanedOrig);
      final shortOrig =
          cleanedOrig.split(RegExp(r'[：:／/\|～~—－]')).first.trim();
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

    final accumulated = <TorrentSourceCandidate>[];
    String primaryHitQuery = '';

    for (int ki = 0; ki < keywords.length; ki++) {
      final kw = keywords[ki];
      onProgress?.call('正在用「$kw」并发检索 ${activeSlots.length} 个片源插槽...');
      // 各 BT 源独立隔离超时，互不阻塞拖垮
      final futures = activeSlots.map((slot) {
        final urlTemplate = (slot.config['url'] as String? ?? '').trim();
        return _querySlotWithMirrorFailover(
          slotName: slot.name,
          urlTemplate: urlTemplate,
          query: kw,
          targetEpisode: targetEpisode,
          diagnostics: diagnostics,
        ).timeout(
          const Duration(seconds: 14),
          onTimeout: () {
            diagnostics.add('${slot.name} 独立检索超时，已自动跳过');
            return const <TorrentSourceCandidate>[];
          },
        );
      }).toList();

      final nested = await Future.wait(futures);
      for (final list in nested) {
        accumulated.addAll(list);
      }
      final merged = mergeDuplicateCandidates(accumulated);

      if (merged.isNotEmpty) {
        if (primaryHitQuery.isEmpty) primaryHitQuery = kw;
        // 若首个带波浪号/冒号长副标题关键词仅零星命中（<3 条），继续补充检索第 2 个去副标题主干词并去重合并，防止漏源
        final hasPunctuationSubtitle =
            ki == 0 && keywords.length > 1 && RegExp(r'[～~：:—－]').hasMatch(kw);
        if (hasPunctuationSubtitle && merged.length < 3) {
          diagnostics.add('长标题「$kw」仅命中 ${merged.length} 条，补充主干词合并检索...');
          continue;
        }

        merged.sort((a, b) {
          final byScore = b.priorityScore.compareTo(a.priorityScore);
          if (byScore != 0) return byScore;
          final bySeeders = (b.seeders ?? -1).compareTo(a.seeders ?? -1);
          if (bySeeders != 0) return bySeeders;
          final byGroup = a.subGroup.compareTo(b.subGroup);
          if (byGroup != 0) return byGroup;
          return b.sizeBytes.compareTo(a.sizeBytes);
        });
        onProgress?.call('已用「$primaryHitQuery」检索到 ${merged.length} 条高清片源');
        return MagnetSearchResult(
          candidates: merged,
          usedQuery: primaryHitQuery,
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

      try {
        final resp = await ProxyHttpClient.getWithRetry(
          uri,
          isolatedClient: true,
          allowBadCertificates: true,
          timeout: const Duration(seconds: 9),
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) ArkACG/4.1',
            'Accept': 'application/rss+xml, application/xml, text/xml, */*',
          },
        );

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
      String torrentUrl = '';
      if (link != null &&
          (link.startsWith('http://') || link.startsWith('https://')) &&
          (link.toLowerCase().contains('.torrent') ||
              (enclosure?.getAttribute('type')?.toLowerCase().contains('bittorrent') ??
                  false))) {
        torrentUrl = link;
      } else if (fallbackLink != null &&
          (fallbackLink.startsWith('http://') ||
              fallbackLink.startsWith('https://')) &&
          fallbackLink.toLowerCase().contains('.torrent')) {
        torrentUrl = fallbackLink;
      }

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
          torrentUrl: torrentUrl,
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

  /// V3.5 顶级白名单字幕组/压制组（按口碑顺序优先置顶，其余杂牌靠后）
  static const List<List<String>> _priorityFansubGroups = [
    ['vcb-studio', 'vcb-s'],
    ['喵萌奶茶屋', 'nekomoe'],
    ['喵萌production'],
    ['lolihouse'],
    ['樱都字幕组', '桜都字幕组', 'sakurato'],
    ['千夏字幕组', '千夏字幕社', 'airota'],
    ['诸神字幕组', '諸神字幕組', 'kamigami'],
    ['sweetsub'],
    ['北宇治字幕组', '北宇治字幕社', 'kitauji'],
    ['ani'],
  ];

  /// 返回顶级白名单顺位（0..9）；非白名单返回 999
  static int priorityFansubRank(String subGroup, String fullTitle) {
    final gLower = subGroup.trim().toLowerCase();
    final hay = '$subGroup $fullTitle'.toLowerCase();
    for (int i = 0; i < _priorityFansubGroups.length; i++) {
      final aliases = _priorityFansubGroups[i];
      if (aliases.length == 1 && aliases.first == 'ani') {
        if (gLower == 'ani' ||
            gLower == 'animes' ||
            gLower.startsWith('ani ') ||
            RegExp(r'[\[\【\(]\s*ani\s*[\]\】\)]', caseSensitive: false)
                .hasMatch(fullTitle)) {
          return i;
        }
        continue;
      }
      if (aliases.any(hay.contains)) return i;
    }
    return 999;
  }

  static bool isPriorityFansubName(String subGroup, String fullTitle) {
    return priorityFansubRank(subGroup, fullTitle) < 999;
  }

  /// 将插槽名称映射为简短清晰的索引源徽章（Nyaa / Mikan / DMHY / ACG.RIP）
  static String shortIndexSourceName(String slotName) {
    final lower = slotName.toLowerCase();
    if (lower.contains('nyaa')) return 'Nyaa';
    if (lower.contains('mikan') || slotName.contains('蜜柑')) return 'Mikan';
    if (lower.contains('dmhy') ||
        slotName.contains('动漫花园') ||
        slotName.contains('通用 BT')) {
      return 'DMHY';
    }
    if (lower.contains('acg.rip')) return 'ACG.RIP';
    return slotName.trim().isEmpty ? 'BT' : slotName.trim();
  }

  /// 从 magnet 链接（40位 Hex 或 DMHY 32位 Base32）或 .torrent URL 提取规范化 40 位小写十六进制 InfoHash
  static String extractCanonicalInfoHash(String link) {
    final s = link.trim();
    if (s.isEmpty) return '';

    final hexMagnet =
        RegExp(r'btih:([a-fA-F0-9]{40})(?![a-fA-F0-9])', caseSensitive: false)
            .firstMatch(s);
    if (hexMagnet != null) {
      return hexMagnet.group(1)!.toLowerCase();
    }

    final b32Magnet =
        RegExp(r'btih:([A-Z2-7]{32})(?![A-Z2-7])', caseSensitive: false)
            .firstMatch(s);
    if (b32Magnet != null) {
      final decoded = _base32ToHex(b32Magnet.group(1)!.toUpperCase());
      if (decoded.length == 40) return decoded;
    }

    final torrentUrlHex =
        RegExp(r'/([a-fA-F0-9]{40})\.torrent(?:$|\?)', caseSensitive: false)
            .firstMatch(s);
    if (torrentUrlHex != null) {
      return torrentUrlHex.group(1)!.toLowerCase();
    }

    return '';
  }

  static String _base32ToHex(String b32) {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    int buffer = 0;
    int bitsLeft = 0;
    final bytes = <int>[];
    for (int i = 0; i < b32.length; i++) {
      final val = alphabet.indexOf(b32[i]);
      if (val < 0) return '';
      buffer = (buffer << 5) | val;
      bitsLeft += 5;
      if (bitsLeft >= 8) {
        bitsLeft -= 8;
        bytes.add((buffer >> bitsLeft) & 0xFF);
      }
    }
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// 按规范化 InfoHash 严格合并去重：保留最高做种数、最大体积、更优链接，并聚合所有命中的索引源
  static List<TorrentSourceCandidate> mergeDuplicateCandidates(
    List<TorrentSourceCandidate> raw,
  ) {
    if (raw.isEmpty) return const [];
    final mergedByKey = <String, TorrentSourceCandidate>{};
    final sourcesByKey = <String, List<String>>{};

    for (final item in raw) {
      final canonicalHash = item.infoHash.isNotEmpty
          ? item.infoHash
          : extractCanonicalInfoHash(item.link);
      final normalizedItem =
          canonicalHash.isNotEmpty && item.infoHash.isEmpty
              ? item.copyWith(infoHash: canonicalHash)
              : item;

      final key = canonicalHash.isNotEmpty
          ? 'hash:$canonicalHash'
          : _dedupeKeyForCandidate(normalizedItem);

      final srcLabels = normalizedItem.matchedSources.isNotEmpty
          ? normalizedItem.matchedSources
          : [shortIndexSourceName(normalizedItem.sourceSlotName)];

      final existing = mergedByKey[key];
      if (existing == null) {
        mergedByKey[key] = normalizedItem.copyWith(
          matchedSources: srcLabels.toSet().toList(),
        );
        sourcesByKey[key] = srcLabels.toSet().toList();
      } else {
        final mergedSources = sourcesByKey[key]!;
        for (final lbl in srcLabels) {
          if (!mergedSources.contains(lbl)) {
            mergedSources.add(lbl);
          }
        }
        final bestSeeders = _maxNullableInt(existing.seeders, normalizedItem.seeders);
        final bestLeechers = _maxNullableInt(existing.leechers, normalizedItem.leechers);
        final bestSize = normalizedItem.sizeBytes > existing.sizeBytes
            ? normalizedItem.sizeBytes
            : existing.sizeBytes;
        final bestScore = normalizedItem.priorityScore > existing.priorityScore
            ? normalizedItem.priorityScore
            : existing.priorityScore;
        final preferMagnet = normalizedItem.link.toLowerCase().startsWith('magnet:?') &&
            !existing.link.toLowerCase().startsWith('magnet:?');
        // V4.3: 合并去重时同时保留 .torrent 种子直链（优先直传秒拿元数据）与 magnet 链接
        final bestTorrentUrl = existing.torrentUrl.isNotEmpty
            ? existing.torrentUrl
            : (normalizedItem.torrentUrl.isNotEmpty
                ? normalizedItem.torrentUrl
                : (_looksLikeTorrentDownloadUrl(existing.link)
                    ? existing.link
                    : (_looksLikeTorrentDownloadUrl(normalizedItem.link)
                        ? normalizedItem.link
                        : '')));

        // 优先保留字段更全、做种更明确的主条目
        final base = (normalizedItem.priorityScore > existing.priorityScore ||
                (normalizedItem.seeders ?? -1) > (existing.seeders ?? -1))
            ? normalizedItem
            : existing;

        mergedByKey[key] = base.copyWith(
          link: preferMagnet ? normalizedItem.link : existing.link,
          torrentUrl: bestTorrentUrl,
          sizeBytes: bestSize,
          priorityScore: bestScore,
          seeders: bestSeeders,
          leechers: bestLeechers,
          isPriorityFansub: existing.isPriorityFansub || normalizedItem.isPriorityFansub,
          isSoftSubMkv: existing.isSoftSubMkv || normalizedItem.isSoftSubMkv,
          isBatchPack: existing.isBatchPack || normalizedItem.isBatchPack,
          episodeRangeStart: existing.episodeRangeStart ?? normalizedItem.episodeRangeStart,
          episodeRangeEnd: existing.episodeRangeEnd ?? normalizedItem.episodeRangeEnd,
          infoHash: existing.infoHash.isNotEmpty ? existing.infoHash : normalizedItem.infoHash,
          matchedSources: List<String>.from(mergedSources),
        );
      }
    }

    return mergedByKey.values.toList();
  }

  static int? _maxNullableInt(int? a, int? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a >= b ? a : b;
  }

  /// V3.3 第一层版本大类筛选：best / bd / webdl / batch
  static List<TorrentSourceCandidate> filterByCategory(
    List<TorrentSourceCandidate> candidates,
    String category,
  ) {
    return switch (category) {
      'bd' => candidates.where((c) => c.releaseType == 'BD 原画').toList(),
      'webdl' => candidates
          .where(
            (c) =>
                c.releaseType == 'WEB-DL' &&
                (c.resolution == '1080p' || c.resolution == '2160p'),
          )
          .toList(),
      'batch' => candidates.where((c) => c.isBatchPack).toList(),
      _ => candidates,
    };
  }

  static bool _looksLikeTorrentDownloadUrl(String raw) {
    final lower = raw.trim().toLowerCase();
    return (lower.startsWith('http://') || lower.startsWith('https://')) &&
        lower.contains('.torrent');
  }

  static TorrentSourceCandidate analyzeCandidate({
    required String title,
    required String link,
    String torrentUrl = '',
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

    // V4.1.1：先剥离 Ma10p / 10bit / x265 / 1080p 等编码参数再提取单集号，杜绝把 10bit/Ma10p 误判为 EP.10；
    // 同时结合显式关键词与 > 4.5 GB 无单集号大体积特征精准识别 VCB-Studio 等蓝光全集合集包。
    final candidateSingleEp = _extractOptionalEpisode(title);
    final batchInfo = _detectBatchPack(
      title,
      sizeBytes: sizeBytes,
      parsedSingleEp: candidateSingleEp,
    );
    final bool isBatchPack = batchInfo.isBatch;
    final int? rangeStart = batchInfo.start;
    final int? rangeEnd = batchInfo.end;
    final int? ep = isBatchPack ? null : candidateSingleEp;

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

    final canonicalHash = extractCanonicalInfoHash(link);
    final resolvedTorrentUrl = torrentUrl.trim().isNotEmpty
        ? torrentUrl.trim()
        : (_looksLikeTorrentDownloadUrl(link) ? link.trim() : '');
    final hasValidRef = canonicalHash.isNotEmpty ||
        resolvedTorrentUrl.isNotEmpty ||
        link.toLowerCase().contains('btih:');

    // V4.3 空壳/死种严格降权沉底，绝不排在推荐前列误导点击
    if (!hasValidRef) {
      score -= 360;
    }
    if (seeders != null && seeders <= 0) {
      score -= 180;
    }
    if (sizeBytes <= 0 && resolvedTorrentUrl.isEmpty) {
      score -= 140;
    }
    if (resolvedTorrentUrl.isNotEmpty) {
      score += 12; // 带 .torrent 种子直链可秒级导入元数据
    }

    final shortSource = shortIndexSourceName(sourceSlotName);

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
      torrentUrl: resolvedTorrentUrl,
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
      infoHash: canonicalHash,
      matchedSources: [shortSource],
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

  /// V4.1.1 全集包大容量阈值：无单集序号且总体积 >= 4.5 GiB（如 VCB-Studio 28.90 GB 蓝光全集）视为全集包
  static const int batchSizeThresholdBytes = 4831838208; // 4.5 * 1024^3

  /// 剥离画质、位深、编码、分辨率、帧率、声道与 CRC32 校验码，防止 `Ma10p` / `10bit` / `x265` 等数字干扰集数正则
  static String stripTechnicalSpecsForEpisodeParsing(String rawTitle) {
    var s = rawTitle;
    // 1. 位深与色彩配置（10bit, 10-bit, 8bit, Ma10p, Hi10P, Main10, YUV420P10）
    s = s.replaceAll(
      RegExp(
        r'(?:^|(?<=[^A-Za-z]))(?:Ma10p|Hi10p|Hi444pp|Main\s*10|YUV\d{3}P\d{1,2}|(?:8|10|12)\s*[-_]?\s*bit)(?=[^A-Za-z]|$)',
        caseSensitive: false,
      ),
      ' ',
    );
    // 2. 视频编码（x264, x265, H.264, H.265, HEVC, AVC, AV1, VP9, MPEG2/4）
    s = s.replaceAll(
      RegExp(
        r'(?:^|(?<=[^A-Za-z]))(?:[xh]\.?26[45]|HEVC|AVC|AV1|VP9|MPEG[-_]?\d?)(?=[^A-Za-z0-9]|$)',
        caseSensitive: false,
      ),
      ' ',
    );
    // 3. 分辨率与帧率（1080p, 2160p, 720p, 4K, 1920x1080, 60fps, 23.976fps）
    s = s.replaceAll(
      RegExp(
        r'(?:^|(?<=[^A-Za-z0-9]))(?:\d{3,4}\s*[x×]\s*\d{3,4}|(?:2160|1440|1080|720|576|480)[pi]|[248]K|(?:23\.976|24|25|29\.97|30|50|59\.94|60|120)\s*fps)(?=[^A-Za-z0-9]|$)',
        caseSensitive: false,
      ),
      ' ',
    );
    // 4. 音频编码与多音轨/声道（FLAC, AAC, EAC3, AC3, DTS-HD, 5.1, 2.0, 2Audio, HDR10+）
    s = s.replaceAll(
      RegExp(
        r'(?:^|(?<=[^A-Za-z]))(?:FLAC|AAC|E-?AC-?3|DTS(?:-HD)?|TrueHD|Opus|MP3|LPCM|HDR10\+?|DoVi|(?:2|5|7)\.[01](?:ch)?|\d+\s*[-_]?\s*Audio|Dual[-_\s]?Audio|MP4|MKV|BDRip|BDMV|BDRemux|WEB-?DL|WEBRip)(?=[^A-Za-z0-9]|$)',
        caseSensitive: false,
      ),
      ' ',
    );
    // 5. 方括号 8 位十六进制 CRC32 校验码（如 [10A4F8C2]）与括号内 4 位年份（如 [2022]）
    s = s.replaceAll(RegExp(r'\[[0-9A-Fa-f]{8}\]'), ' ');
    s = s.replaceAll(RegExp(r'[\[\(【](?:19|20)\d{2}[\]\)】]'), ' ');
    // 6. 独立季号标记（如 Season 2 / S2 / S02 / 第2季，注意保留 S01E05 连写格式供后续提取）
    s = s.replaceAll(
      RegExp(r'\b(?:Season\s*\d{1,2}|S0?\d{1,2})(?!\s*E\d)\b',
          caseSensitive: false),
      ' ',
    );
    s = s.replaceAll(RegExp(r'第\s*[一二三四五六七八九十\d]+\s*[季期部]'), ' ');
    return s;
  }

  static ({bool isBatch, int? start, int? end}) _detectBatchPack(
    String title, {
    int sizeBytes = 0,
    int? parsedSingleEp,
  }) {
    final cleaned = stripTechnicalSpecsForEpisodeParsing(title);

    final rangeMatch = RegExp(
      r'(?:[\[\(【\s]|EP?\.?\s*|第\s*)(\d{1,3})\s*[-~～]\s*(?:EP?\.?\s*)?(\d{1,3})(?:\s*(?:集|话|話|END|Fin|修正|合集|全集|完结|完結))*(?:[\]\)】\s]|$)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (rangeMatch != null) {
      final s = int.tryParse(rangeMatch.group(1)!);
      final e = int.tryParse(rangeMatch.group(2)!);
      if (s != null && e != null && s >= 0 && e > s && e <= 2000) {
        if (!(s >= 1900 && e >= 1900)) {
          return (isBatch: true, start: s, end: e);
        }
      }
    }

    final totalMatch = RegExp(r'全\s*(\d{1,3})\s*[集话話卷]').firstMatch(title);
    if (totalMatch != null) {
      final total = int.tryParse(totalMatch.group(1)!);
      if (total != null && total > 1 && total <= 2000) {
        return (isBatch: true, start: 1, end: total);
      }
    }

    if (RegExp(
      r'(合集|全集|全卷|\bComplete\b|\bBatch\b|BD-?BOX|Blu-?ray\s*BOX)',
      caseSensitive: false,
    ).hasMatch(title)) {
      return (isBatch: true, start: null, end: null);
    }

    // 标题含 [Fin] / Fin / 完结 且无明确单集序号（避免将 "- 12 Fin" 完结单集误判为合集）
    if (parsedSingleEp == null &&
        RegExp(
          r'([\[\(【\s]Fin[\]\)】\s]|[\[\(【]Fin[\]\)】]|\bFin\b|完结|完結)',
          caseSensitive: false,
        ).hasMatch(title)) {
      return (isBatch: true, start: null, end: null);
    }

    // 大体积全集包兜底：无单集序号、非剧场版/OVA/特典，且单种子体积 >= 4.5 GB（如 VCB-Studio 28.90 GB 蓝光全集包）
    if (parsedSingleEp == null &&
        sizeBytes >= batchSizeThresholdBytes &&
        !_looksLikeSingleMovieOrSpecial(title)) {
      return (isBatch: true, start: null, end: null);
    }

    return (isBatch: false, start: null, end: null);
  }

  static bool _looksLikeSingleMovieOrSpecial(String title) {
    return RegExp(
      r'(剧场版|劇場版|\bMovie\b|\bTHE\s+MOVIE\b|\bOVA\b|\bOAD\b|特别篇|特別篇|\bNCOP\b|\bNCED\b|\bMenu\b|\bPV\b)',
      caseSensitive: false,
    ).hasMatch(title);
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
      bool hasUnrangedBatch = false;
      bool isPriority = false;
      int? maxSeeders;
      int topScore = -1;
      String sampleSubTag = '';
      TorrentSourceCandidate representative = list.first;

      for (final c in list) {
        if (c.isPriorityFansub) isPriority = true;
        if (c.seeders != null && (maxSeeders == null || c.seeders! > maxSeeders)) {
          maxSeeders = c.seeders;
        }
        if (c.priorityScore > topScore) {
          topScore = c.priorityScore;
          sampleSubTag = c.subtitleTag;
          representative = c;
        }
        if (c.isBatchPack) {
          hasBatch = true;
          if (c.episodeRangeStart != null && c.episodeRangeEnd != null) {
            final start = c.episodeRangeStart!.clamp(1, 200);
            final end = c.episodeRangeEnd!.clamp(1, 200);
            for (int ep = start; ep <= end; ep++) {
              covered.add(ep);
            }
          } else {
            hasUnrangedBatch = true;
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
          hasUnrangedBatchPack: hasUnrangedBatch,
          maxSeeders: maxSeeders,
          topPriorityScore: topScore,
          sampleSubtitleTag: sampleSubTag,
          representative: representative,
        ),
      );
    });

    summaries.sort((a, b) {
      // V4.3: 全组均为无效空壳/死种的沉底排在最后
      final aLowHealth = a.representative.isLowHealth &&
          (a.maxSeeders != null && a.maxSeeders! <= 0);
      final bLowHealth = b.representative.isLowHealth &&
          (b.maxSeeders != null && b.maxSeeders! <= 0);
      if (aLowHealth != bLowHealth) {
        return aLowHealth ? 1 : -1;
      }
      if (a.isPriorityFansub != b.isPriorityFansub) {
        return a.isPriorityFansub ? -1 : 1;
      }
      if (a.isPriorityFansub && b.isPriorityFansub) {
        final rankA = priorityFansubRank(a.subGroup, a.representative.title);
        final rankB = priorityFansubRank(b.subGroup, b.representative.title);
        if (rankA != rankB) return rankA.compareTo(rankB);
      }
      final byScore = b.topPriorityScore.compareTo(a.topPriorityScore);
      if (byScore != 0) return byScore;
      final byCov = b.coveredEpisodes.length.compareTo(a.coveredEpisodes.length);
      if (byCov != 0) return byCov;
      return b.itemCount.compareTo(a.itemCount);
    });
    return summaries;
  }

  /// V4.1.1 / V4.3 智能自动锁定路线：
  /// 在白名单顺位排序基础上，优先选择「明确包含当前目标集数且健康非空壳、非 0 做种」的最高顺位组；
  /// 当白名单第 1 名缺少目标集数或该集仅剩死种时，自动顺延选中下一名可用组（如 LoliHouse / 樱都），杜绝锁死在不可播组上。
  static BtSourceGroupSummary? pickRecommendedGroup(
    List<TorrentSourceCandidate> candidates, {
    required int targetEpisode,
    Set<String> excludeSubGroups = const {},
  }) {
    final excluded =
        excludeSubGroups.map((s) => s.trim().toLowerCase()).toSet();
    final groups = summarizeSourceGroups(candidates)
        .where((g) => !excluded.contains(g.subGroup.trim().toLowerCase()))
        .toList();
    if (groups.isEmpty) return null;

    List<TorrentSourceCandidate> matchingForGroup(String subGroup) {
      final key = subGroup.trim().toLowerCase();
      return candidates
          .where(
            (c) =>
                c.subGroup.trim().toLowerCase() == key &&
                c.matchesEpisode(targetEpisode),
          )
          .toList();
    }

    // 第一优先级：包含目标集数 且 至少有一条健康非死种/非空壳（hasValidTorrentRef && (seeders == null || seeders > 0)）
    for (final g in groups) {
      final matches = matchingForGroup(g.subGroup);
      if (matches.isNotEmpty &&
          matches.any(
            (c) =>
                c.hasValidTorrentRef &&
                (c.seeders == null || c.seeders! > 0) &&
                (c.sizeBytes > 0 || c.torrentUrl.isNotEmpty),
          )) {
        return g;
      }
    }

    // 第二优先级：包含目标集数且非 0 做种
    for (final g in groups) {
      final matches = matchingForGroup(g.subGroup);
      if (matches.isNotEmpty &&
          matches.any((c) => c.seeders == null || c.seeders! > 0)) {
        return g;
      }
    }

    // 第三优先级：包含目标集数（即使显示 0 做种，仍可依赖 DHT/Tracker 尝试连接）
    for (final g in groups) {
      if (matchingForGroup(g.subGroup).isNotEmpty) {
        return g;
      }
    }

    // 兜底：无任何组命中该集时保留顺位第一组
    return groups.first;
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
    // 若本身就是显式区间（如 [01-12]），不作为单集号提取
    final cleaned = stripTechnicalSpecsForEpisodeParsing(title);
    if (RegExp(
      r'(?:[\[\(【\s]|EP?\.?\s*|第\s*)\d{1,3}\s*[-~～]\s*(?:EP?\.?\s*)?\d{1,3}(?:[\]\)】\s]|$)',
      caseSensitive: false,
    ).hasMatch(cleaned)) {
      return null;
    }

    final patterns = [
      RegExp(r'S\d{1,2}E(\d{1,3})(?!\d)', caseSensitive: false),
      RegExp(r'(?:^|[^A-Za-z0-9])EP?\.?\s*(\d{1,3})(?!\d)', caseSensitive: false),
      RegExp(r'第\s*(\d{1,3})\s*[话集話]'),
      RegExp(
        r'[\[\(【\s\-_](\d{2,3})(?:v\d)?(?:\s*(?:END|Fin))?[\]\)】\s\-_.]',
        caseSensitive: false,
      ),
    ];
    for (final reg in patterns) {
      final m = reg.firstMatch(cleaned);
      if (m != null) {
        final n = int.tryParse(m.group(1)!);
        if (n != null && n > 0 && n < 1900) return n;
      }
    }
    return null;
  }
}
