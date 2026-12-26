import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

import '../../domain/slots/provider_slots.dart';
import '../network/proxy_http_client.dart';

/// V4.3.3 BT 路线排序优先级（支持持久化记忆并联动默认推荐）
enum BtSourcePriority {
  blurayFirst('bluray_first', '蓝光优先'),
  standardFirst('standard_first', '普通优先'),
  balanced('balanced', '综合均衡'),
  fastestSeeders('fastest_seeders', '做种极速');

  const BtSourcePriority(this.key, this.label);
  final String key;
  final String label;

  static BtSourcePriority fromKey(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'bluray_first':
        return BtSourcePriority.blurayFirst;
      case 'standard_first':
        return BtSourcePriority.standardFirst;
      case 'fastest_seeders':
        return BtSourcePriority.fastestSeeders;
      case 'balanced':
      default:
        return BtSourcePriority.balanced;
    }
  }
}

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
  final bool isRawDiscDump; // V4.3.4: 原盘目录/镜像 (BDMV / BDISO / DVDISO / .iso / 2BD+CD / 单集>18GB)，禁止自动锁定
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
    this.isRawDiscDump = false,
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

  /// 是否拥有真实可信的视频体积（>= 1 MB，过滤 DMHY length="1" 或 .torrent 元数据小体积）
  bool get hasKnownSize =>
      sizeBytes >= MagnetSourceResolver.minPlausibleVideoSizeBytes;

  /// 已知真实体积（未知时返回 null，严禁将 0/1 字节当作 0 MB 渲染）
  int? get knownSizeBytes => hasKnownSize ? sizeBytes : null;

  /// 是否已确认死种或缺少有效种子引用
  bool get isConfirmedDead =>
      !hasValidTorrentRef || (seeders != null && seeders! <= 0);

  /// V4.3.3 是否属于「蓝光」类（BD / BDRip / Blu-ray / BDMV / Remux / 4K / 2160p）
  bool get isBlurayClass =>
      MagnetSourceResolver.isBlurayTitle(title) || resolution == '2160p';

  /// V4.3.3 是否属于「普通」类（WEB-DL / WebRip / TV / HDTV 及非蓝光常规 1080p / 720p）
  bool get isStandardClass => !isBlurayClass;

  /// V4.3.3 严格已验证活跃源：非死种，且具备正做种数，或带 `.torrent` 种子直链且有明确体积
  bool get isVerifiedActive =>
      !isConfirmedDead &&
      ((seeders != null && seeders! > 0) ||
          (hasDirectTorrentUrl && hasKnownSize));

  /// 3 档可用性健康等级：2=已验证活跃源 > 1=信息缺失纯磁力/待验证 > 0=确认死种/无效
  int get healthTier => isConfirmedDead ? 0 : (isVerifiedActive ? 2 : 1);

  /// 低健康度标记（确认死种，或非已验证活跃源且缺少明确体积的待验证条目）
  bool get isLowHealth =>
      isConfirmedDead || (!isVerifiedActive && !hasKnownSize);

  /// 合并后的索引源短徽章文本（如 "Nyaa · Mikan"）
  String get mergedSourcesLabel {
    if (matchedSources.isNotEmpty) return matchedSources.join(' · ');
    return MagnetSourceResolver.shortIndexSourceName(sourceSlotName);
  }

  /// 单集等效字节数（单集直接取 sizeBytes，合集按均集计算；未知体积返回 null）
  double? effectivePerEpisodeBytes({int fallbackEpisodeCount = 12}) {
    if (!hasKnownSize) return null;
    if (isBatchPack) {
      return computeAverageEpisodeBytes(
        fallbackEpisodeCount: fallbackEpisodeCount,
      );
    }
    return sizeBytes.toDouble();
  }

  /// 单集估算码率（Mbps，按 24 分钟/集估算；未知体积返回 null）
  double? estimatedBitrateMbps({int fallbackEpisodeCount = 12}) {
    final epBytes = effectivePerEpisodeBytes(
      fallbackEpisodeCount: fallbackEpisodeCount,
    );
    if (epBytes == null) return null;
    return (epBytes * 8.0) / (1440.0 * 1000000.0);
  }

  /// V4.3.3 高码大包标记：单集或合集均集体积 >= 700 MB
  bool isHighBitratePack({int fallbackEpisodeCount = 12}) {
    final epBytes = effectivePerEpisodeBytes(
      fallbackEpisodeCount: fallbackEpisodeCount,
    );
    return epBytes != null &&
        epBytes >= MagnetSourceResolver.highBitrateThresholdBytes;
  }

  /// V4.3.3 省流标记：非蓝光 1080p 且单集/均集 < 180 MB 或估算码率 < 1.0 Mbps
  bool isEconomyBitrate({int fallbackEpisodeCount = 12}) {
    if (isBlurayClass || resolution != '1080p') return false;
    final epBytes = effectivePerEpisodeBytes(
      fallbackEpisodeCount: fallbackEpisodeCount,
    );
    if (epBytes == null) return false;
    final mbps = (epBytes * 8.0) / (1440.0 * 1000000.0);
    return epBytes < MagnetSourceResolver.economySizeThresholdBytes ||
        mbps < 1.0;
  }

  /// V4.3.4 结合番剧总集数判定是否为原盘目录/镜像（含单集估算体积 > 18 GB）
  bool isRawDiscDumpFor({int fallbackEpisodeCount = 12}) {
    if (isRawDiscDump) return true;
    final epBytes = effectivePerEpisodeBytes(
      fallbackEpisodeCount: fallbackEpisodeCount,
    );
    if (epBytes != null &&
        epBytes > MagnetSourceResolver.rawDiscSingleEpThresholdBytes) {
      return true;
    }
    return false;
  }

  /// V4.3.3 直观中文清晰度与分类徽章（原盘目录 / 蓝光 · 4K / 蓝光 · 1080p 10bit / 普通 · 1080p / 普通 · 1080p 省流）
  ({bool isBluray, bool isEconomy, bool isRawDisc, String label}) clarityBadge({
    int fallbackEpisodeCount = 12,
  }) {
    if (isRawDiscDumpFor(fallbackEpisodeCount: fallbackEpisodeCount)) {
      return (
        isBluray: true,
        isEconomy: false,
        isRawDisc: true,
        label: '原盘目录 · 建议下载',
      );
    }
    final isHighBit = codec.contains('10bit') ||
        codec == 'Hi10P' ||
        codec.contains('AV1');
    if (isBlurayClass) {
      if (resolution == '2160p') {
        return (
          isBluray: true,
          isEconomy: false,
          isRawDisc: false,
          label: '蓝光 · 4K',
        );
      }
      if (isHighBit) {
        return (
          isBluray: true,
          isEconomy: false,
          isRawDisc: false,
          label: '蓝光 · 1080p 10bit',
        );
      }
      return (
        isBluray: true,
        isEconomy: false,
        isRawDisc: false,
        label: '蓝光 · 1080p',
      );
    }
    if (resolution == '720p') {
      return (
        isBluray: false,
        isEconomy: false,
        isRawDisc: false,
        label: '普通 · 720p',
      );
    }
    if (isEconomyBitrate(fallbackEpisodeCount: fallbackEpisodeCount)) {
      return (
        isBluray: false,
        isEconomy: true,
        isRawDisc: false,
        label: '普通 · 1080p 省流',
      );
    }
    return (
      isBluray: false,
      isEconomy: false,
      isRawDisc: false,
      label: '普通 · 1080p',
    );
  }

  /// V4.3.3 / V4.3.4 直观体积徽章文案（单集 307 MB / 合集 · 均 402 MB/集 / 原盘 89.70 GB / 体积未知）
  String formatCompactVolume({int fallbackEpisodeCount = 12}) {
    if (!hasKnownSize) return '体积未知';
    if (isRawDiscDumpFor(fallbackEpisodeCount: fallbackEpisodeCount)) {
      return '原盘 $formattedSize';
    }
    if (fallbackEpisodeCount <= 1) {
      return '单集 $formattedSize';
    }
    if (isBatchPack) {
      final epBytes = effectivePerEpisodeBytes(
        fallbackEpisodeCount: fallbackEpisodeCount,
      )!;
      final perEpMb = (epBytes / (1024 * 1024)).round();
      return '合集 · 均 $perEpMb MB/集';
    }
    return '单集 $formattedSize';
  }

  /// 兼容旧接口：画质等级徽章
  ({String tier, String label}) get qualityGrade {
    final isHighBit = codec.contains('10bit') ||
        codec == 'Hi10P' ||
        codec.contains('AV1');
    if ((isBlurayClass && isHighBit) || resolution == '2160p') {
      return (tier: 'S', label: 'S级 · BD 10bit 高码率');
    }
    if (resolution == '1080p' &&
        (releaseType == 'WEB-DL' || isBlurayClass)) {
      return (tier: 'A', label: 'A级 · WEB 1080p');
    }
    return (tier: 'B', label: 'B级 · 常规压制');
  }

  /// 计算合集均集字节数（totalSizeBytes / episodeCount）；非合集或未知体积返回 null
  double? computeAverageEpisodeBytes({int fallbackEpisodeCount = 12}) {
    if (!hasKnownSize || !isBatchPack) return null;
    final epCount = resolveBatchEpisodeCount(
      fallbackEpisodeCount: fallbackEpisodeCount,
    );
    return sizeBytes / epCount;
  }

  int resolveBatchEpisodeCount({int fallbackEpisodeCount = 12}) {
    if (episodeRangeStart != null && episodeRangeEnd != null) {
      return (episodeRangeEnd! - episodeRangeStart! + 1).clamp(1, 200);
    }
    if (fallbackEpisodeCount <= 1) return 1;
    return fallbackEpisodeCount.clamp(2, 200);
  }

  /// 清晰体积与预估码率（未知体积绝不输出 0 MB / 0.0 Mbps；单集剧场版不误算为多集合集）
  String formatSizeAndBitrate({int fallbackEpisodeCount = 12}) {
    if (!hasKnownSize) return '体积未知';
    if (fallbackEpisodeCount <= 1) {
      return isRawDiscDumpFor(fallbackEpisodeCount: 1)
          ? '$formattedSize（蓝光原盘目录）'
          : '$formattedSize（单集/剧场版）';
    }
    if (isBatchPack) {
      final epCount = resolveBatchEpisodeCount(
        fallbackEpisodeCount: fallbackEpisodeCount,
      );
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
    bool? isRawDiscDump,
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
        isRawDiscDump: isRawDiscDump ?? this.isRawDiscDump,
        episodeRangeStart: episodeRangeStart ?? this.episodeRangeStart,
        episodeRangeEnd: episodeRangeEnd ?? this.episodeRangeEnd,
        infoHash: infoHash ?? this.infoHash,
        matchedSources: matchedSources ?? this.matchedSources,
      );

  /// 判断当前候选是否包含指定集数（支持单集精确匹配、合集范围覆盖与单集剧场版兼容）
  bool matchesEpisode(int ep, {int totalEpisodes = 12}) {
    if (totalEpisodes <= 1 && ep == 1) {
      return true;
    }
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
    if (!hasKnownSize) return '体积未知';
    if (sizeBytes >= 1024 * 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}

/// V4.3.2 单个 BT 索引源的实时流式检索状态
enum BtSlotPhase { searching, done, timeout, error }

class BtSlotProgress {
  final String slotName;
  final String shortName;
  final BtSlotPhase phase;
  final int hitCount;
  final int elapsedMs;
  final bool needsProxyHint;
  final String? errorDetail;

  const BtSlotProgress({
    required this.slotName,
    required this.shortName,
    required this.phase,
    this.hitCount = 0,
    this.elapsedMs = 0,
    this.needsProxyHint = false,
    this.errorDetail,
  });

  bool get isFinished => phase != BtSlotPhase.searching;
  bool get isFailure =>
      phase == BtSlotPhase.timeout || phase == BtSlotPhase.error;

  String get compactLabel {
    switch (phase) {
      case BtSlotPhase.searching:
        return '$shortName 检索中...';
      case BtSlotPhase.done:
        return '$shortName $hitCount ✓';
      case BtSlotPhase.timeout:
        return needsProxyHint ? '$shortName 超时(需代理)' : '$shortName 超时';
      case BtSlotPhase.error:
        return needsProxyHint ? '$shortName 失败(需代理)' : '$shortName 失败';
    }
  }
}

/// 检索结果与诊断轨迹（禁止静默无反应，明确展示用了什么关键词、命中哪些源、失败原因）
class MagnetSearchResult {
  final List<TorrentSourceCandidate> candidates;
  final String usedQuery;
  final List<String> diagnostics;
  final List<BtSlotProgress> slotStates;

  const MagnetSearchResult({
    required this.candidates,
    required this.usedQuery,
    required this.diagnostics,
    this.slotStates = const [],
  });

  bool get allSlotsFailed =>
      slotStates.isNotEmpty && slotStates.every((s) => s.isFailure);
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
  final int healthTier; // 2=已验证活跃 > 1=信息缺失/待验证 > 0=确认死种/无效
  final bool hasDirectTorrentUrl;
  final bool hasKnownSize;
  final bool hasBluray;
  final bool hasStandard;
  final double bestPerEpisodeBytes;
  final bool hasHighBitratePack;
  final bool isAllRawDiscDump; // V4.3.4: 整组均为原盘目录/镜像，严禁自动锁定并沉底展示
  final bool coversTargetEpisode; // V4.3.4: 是否覆盖当前目标集数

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
    this.healthTier = 1,
    this.hasDirectTorrentUrl = false,
    this.hasKnownSize = false,
    this.hasBluray = false,
    this.hasStandard = false,
    this.bestPerEpisodeBytes = 0,
    this.hasHighBitratePack = false,
    this.isAllRawDiscDump = false,
    this.coversTargetEpisode = true,
  });

  bool get isConfirmedDead => healthTier == 0;
  bool get isVerifiedActive => healthTier >= 2;
  bool get isLowHealth =>
      isConfirmedDead || isAllRawDiscDump || (!isVerifiedActive && !hasKnownSize);

  bool coversEpisode(int ep, {int totalEpisodes = 12}) {
    if (totalEpisodes <= 1 && ep == 1) return itemCount > 0;
    return hasUnrangedBatchPack ||
        (hasBatchPack && coveredEpisodes.isEmpty) ||
        coveredEpisodes.contains(ep);
  }
}

/// 可配置 RSS / 磁力片源检索与智能排序器（V4.3.2 渐进流式版）：
/// - 蜜柑直连镜像优先 (`mikanime.tv` 直连无需代理，VPS 断流依然可秒搜顶级字幕组与 `.torrent` 直链)
/// - 废除阻塞全等，改为流式回流渲染：任意源先返回立刻合并去重并刷新 UI；每源 Dart 层 6 秒硬超时
/// - 首轮对 Nyaa 仅发 1 次最精准查询（优先日文原名精简主词，无原名再发中文），避免触发限流挂起
class MagnetSourceResolver {
  static const _mikanMirrors = ['mikanime.tv', 'mikanani.me'];

  /// 单源 Dart 层硬超时（覆盖 DNS + TLS + 读取全过程，杜绝任何源卡死界面）
  static const Duration defaultSlotTimeout = Duration(seconds: 6);

  /// 真实视频文件体积下限（1 MB），过滤 DMHY `<enclosure length="1">` 或 `.torrent` 元数据小体积
  static const int minPlausibleVideoSizeBytes = 1024 * 1024;

  /// V4.3.3 高码大包阈值（单集或合集均集 >= 700 MB）
  static const int highBitrateThresholdBytes = 700 * 1024 * 1024;

  /// V4.3.3 省流阈值（非蓝光 1080p 且单集/均集 < 180 MB）
  static const int economySizeThresholdBytes = 180 * 1024 * 1024;

  /// V4.3.5 单集原盘阈值（> 20 GiB/集 判定为原盘目录/镜像，避免误伤 14–18 GB 剧场版高清 BDRip）
  static const int rawDiscSingleEpThresholdBytes = 20 * 1024 * 1024 * 1024;

  /// V4.3.5 识别原盘目录/镜像（BDMV / BDISO / DVDISO / .iso / 2BD+CD / 非压制 Blu-ray Box / 单集>20GB）
  /// 注意：VCB-Studio / ReinForce / LinRip / 7³ACG 等 BDRip / MKV / MP4 / 1080p 压制版绝不误判为原盘目录
  static bool isRawDiscDumpTitle(
    String title, {
    String subGroup = '',
    int sizeBytes = 0,
    int? episodeCount,
  }) {
    final hay = '$subGroup $title';
    // 1. 显式光盘目录/镜像标记（BDMV / BDISO / DVDISO / .iso / 2BD+CD / 原盘）
    if (RegExp(
      r'(?:BDMV|BD-?ISO|DVD-?ISO|\.iso(?![A-Za-z0-9])|\d+\s*BD\s*\+\s*\d*\s*CD|原盘|原盤)',
      caseSensitive: false,
    ).hasMatch(hay)) {
      return true;
    }

    final looksLikeEncodedRip = RegExp(
      r'(?:BDRip|BD-?Rip|WebRip|WEB-?DL|\.mkv|\.mp4|x265|x264|HEVC|AVC|AV1|10bit|Ma10p|Hi10P|1080p|2160p|FLAC|OPUS)',
      caseSensitive: false,
    ).hasMatch(hay);

    // 2. 非压制版 Blu-ray Box / BDRemux 整盘目录归档
    if (!looksLikeEncodedRip &&
        RegExp(r'(?:Blu[-_\s]?ray\s*Box|BD-?BOX)', caseSensitive: false)
            .hasMatch(hay)) {
      return true;
    }
    if (RegExp(r'(?:BDRemux|BD-?Remux)', caseSensitive: false).hasMatch(hay) &&
        (RegExp(r'(?:Disc|Vol\.|BOX|目录|目錄|原盘|原盤)', caseSensitive: false)
                .hasMatch(hay) ||
            (sizeBytes > rawDiscSingleEpThresholdBytes &&
                (episodeCount == null || episodeCount <= 1)))) {
      return true;
    }

    // 3. 明确非压制或单集估算体积 > 20 GB 判定为原盘
    if (sizeBytes > rawDiscSingleEpThresholdBytes) {
      final eps = (episodeCount != null && episodeCount > 0) ? episodeCount : 1;
      if (sizeBytes / eps > rawDiscSingleEpThresholdBytes) {
        return true;
      }
    }
    return false;
  }

  /// 精准识别蓝光 / 4K 盘源标题（严格匹配 BD / BDRip / Blu-ray / BDMV / Remux / 4K / 2160p，绝不误把普通 WEB/TV 归为蓝光）
  static bool isBlurayTitle(String title) {
    return RegExp(
      r'(?:BDRip|BD-?Rip|BDMV|BDRemux|BD-?BOX|Blu[-_\s]?ray|Remux|2160p|4K|(?<![A-Za-z0-9])BD(?![A-Za-z0-9]))',
      caseSensitive: false,
    ).hasMatch(title);
  }

  /// 为 Nyaa 挑选首轮唯一最精准查询词：优先精简日文原名，无原名再回退清洗后的中文名（防止双路轰炸触发限流）
  static String selectPrimaryNyaaQuery({
    required String titleCn,
    String? originalTitle,
  }) {
    if (originalTitle != null && originalTitle.trim().isNotEmpty) {
      final cleanedOrig = cleanSearchKeyword(originalTitle);
      final shortOrig =
          cleanedOrig.split(RegExp(r'[：:／/\|～~—－]')).first.trim();
      if (shortOrig.length >= 2) return shortOrig;
      if (cleanedOrig.length >= 2) return cleanedOrig;
    }
    return cleanSearchKeyword(titleCn);
  }

  /// 为 Mikan 插槽解析镜像尝试顺序：默认直连镜像 `mikanime.tv` 优先（纯直连/智能分流不依赖 VPS）
  static List<String> resolveMikanTemplates(
    String urlTemplate, {
    String? networkMode,
    bool hasAvailableProxy = false,
  }) {
    final trimmed = urlTemplate.trim();
    if (trimmed.isEmpty) return const [];
    final isMikan = _mikanMirrors.any((m) => trimmed.contains(m));
    if (!isMikan) return [trimmed];

    final mode = NetworkProxyConfig.normalizeMode(
      networkMode ?? ProxyHttpClient.activeConfig.mode,
    );
    final directTmpl = trimmed.replaceFirst('mikanani.me', 'mikanime.tv');
    final mainTmpl = trimmed.replaceFirst('mikanime.tv', 'mikanani.me');

    if (mode == NetworkProxyConfig.modeDirect) {
      return [directTmpl];
    }
    if (mode == NetworkProxyConfig.modeSmart) {
      return hasAvailableProxy ? [directTmpl, mainTmpl] : [directTmpl];
    }
    // system / custom 代理模式：若已配置代理则优先主域并保留直连镜像兜底，否则直接走直连镜像
    return hasAvailableProxy ? [trimmed, trimmed == directTmpl ? mainTmpl : directTmpl] : [directTmpl];
  }

  /// 为 Nyaa 并发检索构造多别名关键词（保留向后兼容辅助）
  static List<String> buildNyaaAliasKeywords({
    required String primaryQuery,
    required String titleCn,
    String? originalTitle,
  }) {
    final aliases = <String>[];
    void addUnique(String s) {
      final clean = s.trim();
      if (clean.length >= 2 && !aliases.contains(clean)) {
        aliases.add(clean);
      }
    }

    addUnique(primaryQuery);
    if (originalTitle != null && originalTitle.trim().isNotEmpty) {
      final cleanedOrig = cleanSearchKeyword(originalTitle);
      addUnique(cleanedOrig);
      final shortOrig =
          cleanedOrig.split(RegExp(r'[：:／/\|～~—－]')).first.trim();
      if (shortOrig.length >= 2) {
        addUnique(shortOrig);
      }
    }
    return aliases.take(3).toList();
  }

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
        r'\s*(第[一二三四五六七八九十百\d]+[季期部话篇章]|Season\s*\d+|S\d+|Part\s*\d+|Final\s*Season|The\s*Final|剧场版|劇場版|动画电影|电影版|OVA|OAD|SP|特别篇|前篇|后篇|完结篇).*$',
        caseSensitive: false,
      ),
      '',
    );
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.isEmpty ? raw.trim() : s;
  }

  static List<TorrentSourceCandidate> _mergeAndSortCandidates(
    List<TorrentSourceCandidate> raw,
  ) {
    if (raw.isEmpty) return const [];
    final merged = List<TorrentSourceCandidate>.of(mergeDuplicateCandidates(raw));
    merged.sort((a, b) {
      final byTier = b.healthTier.compareTo(a.healthTier);
      if (byTier != 0) return byTier;
      final byScore = b.priorityScore.compareTo(a.priorityScore);
      if (byScore != 0) return byScore;
      final bySeeders = (b.seeders ?? -1).compareTo(a.seeders ?? -1);
      if (bySeeders != 0) return bySeeders;
      final byGroup = a.subGroup.compareTo(b.subGroup);
      if (byGroup != 0) return byGroup;
      return b.sizeBytes.compareTo(a.sizeBytes);
    });
    return merged;
  }

  static bool _slotNeedsProxyHint(SlotConfig slot) {
    final url = (slot.config['url'] as String? ?? '').toLowerCase();
    final short = shortIndexSourceName(slot.name);
    if (short == 'Nyaa' || short == 'DMHY') return true;
    return url.contains('nyaa.si') || url.contains('dmhy.org');
  }

  /// 跨所有已启用的 RSS / 磁力插槽渐进流式检索（V4.3.2）：
  /// - 任意单源先返回立即通过 [onIncrementalUpdate] 合并去重刷新 UI，用户 1–2 秒即可点播
  /// - 每源严格受 Dart 层 [slotTimeout]（默认 6 秒）硬超时约束，杜绝卡死
  /// - 首轮对 Nyaa 仅发 1 次最精准查询（优先日文原名精简主词），避免连续触发限流
  static Future<MagnetSearchResult> searchAcrossSlots({
    required List<SlotConfig> slots,
    required String animeTitle,
    String? originalTitle,
    int? targetEpisode,
    Duration slotTimeout = defaultSlotTimeout,
    void Function(String status)? onProgress,
    void Function(
      List<TorrentSourceCandidate> merged,
      List<BtSlotProgress> slotStates,
    )? onIncrementalUpdate,
    Future<List<TorrentSourceCandidate>> Function({
      required SlotConfig slot,
      required String query,
      int? targetEpisode,
      required Duration timeout,
      required List<String> diagnostics,
    })? slotQueryOverride,
  }) async {
    if (slotQueryOverride == null) {
      await ProxyHttpClient.refreshSystemProxyIfNeeded();
    }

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
    final primaryKw = keywords.isNotEmpty ? keywords.first : animeTitle;
    final nyaaPrimaryKw = selectPrimaryNyaaQuery(
      titleCn: animeTitle,
      originalTitle: originalTitle,
    );

    final accumulated = <TorrentSourceCandidate>[];
    final slotStates = activeSlots
        .map(
          (s) => BtSlotProgress(
            slotName: s.name,
            shortName: shortIndexSourceName(s.name),
            phase: BtSlotPhase.searching,
            needsProxyHint: _slotNeedsProxyHint(s),
          ),
        )
        .toList();

    Future<void> runStreamingPass({
      required String baseKeyword,
      required bool usePrimaryNyaaQuery,
    }) async {
      onProgress?.call('正在并发检索 ${activeSlots.length} 个 BT 索引源（单源 6s 硬超时）...');
      for (int i = 0; i < activeSlots.length; i++) {
        slotStates[i] = BtSlotProgress(
          slotName: activeSlots[i].name,
          shortName: shortIndexSourceName(activeSlots[i].name),
          phase: BtSlotPhase.searching,
          needsProxyHint: _slotNeedsProxyHint(activeSlots[i]),
        );
      }
      onIncrementalUpdate?.call(
        _mergeAndSortCandidates(accumulated),
        List<BtSlotProgress>.unmodifiable(slotStates),
      );

      final hasProxy = ProxyHttpClient.effectiveExternalProxyUrl != null;

      final tasks = List<Future<void>>.generate(activeSlots.length, (i) async {
        final slot = activeSlots[i];
        final shortName = shortIndexSourceName(slot.name);
        final urlTemplate = (slot.config['url'] as String? ?? '').trim();
        final isNyaa =
            shortName == 'Nyaa' || urlTemplate.toLowerCase().contains('nyaa');
        final query = (isNyaa && usePrimaryNyaaQuery) ? nyaaPrimaryKw : baseKeyword;
        final needsProxy = _slotNeedsProxyHint(slot) && !hasProxy;
        final sw = Stopwatch()..start();

        try {
          final fetched = await (slotQueryOverride != null
                  ? slotQueryOverride(
                      slot: slot,
                      query: query,
                      targetEpisode: targetEpisode,
                      timeout: slotTimeout,
                      diagnostics: diagnostics,
                    )
                  : _querySlotWithMirrorFailover(
                      slotName: slot.name,
                      urlTemplate: urlTemplate,
                      query: query,
                      targetEpisode: targetEpisode,
                      slotTimeout: slotTimeout,
                      diagnostics: diagnostics,
                    ))
              .timeout(slotTimeout);
          sw.stop();

          if (fetched.isNotEmpty) {
            accumulated.addAll(fetched);
          }
          slotStates[i] = BtSlotProgress(
            slotName: slot.name,
            shortName: shortName,
            phase: BtSlotPhase.done,
            hitCount: fetched.length,
            elapsedMs: sw.elapsedMilliseconds,
            needsProxyHint: false,
          );
        } on TimeoutException {
          sw.stop();
          diagnostics.add(
            '$shortName（「$query」）${slotTimeout.inSeconds}s 超时，已跳过',
          );
          slotStates[i] = BtSlotProgress(
            slotName: slot.name,
            shortName: shortName,
            phase: BtSlotPhase.timeout,
            elapsedMs: sw.elapsedMilliseconds,
            needsProxyHint: _slotNeedsProxyHint(slot) &&
                (needsProxy ||
                    ProxyHttpClient.activeConfig.mode ==
                        NetworkProxyConfig.modeDirect),
            errorDetail: '超时 (${slotTimeout.inSeconds}s)',
          );
        } catch (e) {
          sw.stop();
          final detail = ProxyHttpClient.formatErrorSummary(e);
          diagnostics.add('$shortName（「$query」）失败: $detail');
          slotStates[i] = BtSlotProgress(
            slotName: slot.name,
            shortName: shortName,
            phase: BtSlotPhase.error,
            elapsedMs: sw.elapsedMilliseconds,
            needsProxyHint: _slotNeedsProxyHint(slot),
            errorDetail: detail,
          );
        }

        // 单个源刚完成就立刻合并去重并回调刷新 UI，不阻塞等待其余慢源
        final snapshot = _mergeAndSortCandidates(accumulated);
        onIncrementalUpdate?.call(
          snapshot,
          List<BtSlotProgress>.unmodifiable(slotStates),
        );
      });

      await Future.wait(tasks);
    }

    await runStreamingPass(baseKeyword: primaryKw, usePrimaryNyaaQuery: true);
    var merged = _mergeAndSortCandidates(accumulated);
    var usedQuery = primaryKw;

    // 仅当首轮至少有源正常返回 0 条（非全源超时/报错）且存在更短主干词时，执行一次精简回退检索
    final anySucceeded = slotStates.any((s) => s.phase == BtSlotPhase.done);
    if (merged.isEmpty && anySucceeded && keywords.length > 1) {
      final fallbackKw = keywords[1];
      diagnostics.add('首词「$primaryKw」未命中，回退主干词「$fallbackKw」检索...');
      await runStreamingPass(
        baseKeyword: fallbackKw,
        usePrimaryNyaaQuery: false,
      );
      merged = _mergeAndSortCandidates(accumulated);
      if (merged.isNotEmpty) {
        usedQuery = fallbackKw;
      }
    }

    onProgress?.call(
      merged.isEmpty
          ? '关键词「$usedQuery」未找到可用 BT 片源'
          : '已检索并去重 ${merged.length} 条高清片源',
    );
    return MagnetSearchResult(
      candidates: merged,
      usedQuery: usedQuery,
      diagnostics: diagnostics,
      slotStates: List<BtSlotProgress>.unmodifiable(slotStates),
    );
  }

  static Future<List<TorrentSourceCandidate>> _querySlotWithMirrorFailover({
    required String slotName,
    required String urlTemplate,
    required String query,
    int? targetEpisode,
    Duration slotTimeout = defaultSlotTimeout,
    required List<String> diagnostics,
  }) async {
    if (urlTemplate.isEmpty) return const [];

    final templatesToTry = resolveMikanTemplates(
      urlTemplate,
      hasAvailableProxy: ProxyHttpClient.effectiveExternalProxyUrl != null,
    );

    Object? lastError;
    final perAttemptTimeout = templatesToTry.length > 1
        ? Duration(
            milliseconds:
                (slotTimeout.inMilliseconds * 0.65).round().clamp(2500, 4500),
          )
        : slotTimeout;

    for (final tmpl in templatesToTry) {
      final encoded = Uri.encodeQueryComponent(query);
      final resolvedUrl =
          tmpl.contains('{query}') ? tmpl.replaceAll('{query}', encoded) : tmpl;
      final uri = Uri.tryParse(resolvedUrl);
      if (uri == null || !uri.hasScheme) continue;

      try {
        final isDirectMikanMirror = uri.host.toLowerCase().endsWith('mikanime.tv');
        final resp = await ProxyHttpClient.getWithRetry(
          uri,
          isolatedClient: true,
          allowBadCertificates: true,
          forceDirect: isDirectMikanMirror,
          maxRetries: 0,
          timeout: perAttemptTimeout,
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) ArkACG/4.3.2',
            'Accept': 'application/rss+xml, application/xml, text/xml, */*',
          },
        );

        if (resp.statusCode == 200) {
          final parsed = parseRssXml(
            utf8.decode(resp.bodyBytes, allowMalformed: true),
            sourceSlotName: slotName,
            filterKeyword: tmpl.contains('{query}') ? null : query,
            targetEpisode: targetEpisode,
            rewriteMikanDirectHost: isDirectMikanMirror,
          );
          diagnostics.add('$slotName (${uri.host}) → 命中 ${parsed.length} 条');
          return parsed;
        } else {
          lastError = HttpException('HTTP ${resp.statusCode} (${uri.host})');
          diagnostics.add('$slotName (${uri.host}) HTTP ${resp.statusCode}');
        }
      } catch (e) {
        lastError = e;
        diagnostics.add('$slotName (${uri.host}) 失败: ${e.runtimeType}');
      }
    }

    if (lastError != null) {
      Error.throwWithStackTrace(lastError, StackTrace.current);
    }
    return const [];
  }

  /// 纯解析方法（支持 Mikan / DMHY / ACG.RIP / 通用 BT RSS XML）
  static List<TorrentSourceCandidate> parseRssXml(
    String xmlString, {
    required String sourceSlotName,
    String? filterKeyword,
    int? targetEpisode,
    bool rewriteMikanDirectHost = false,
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

      // V4.3.1 严格视频体积解析链（彻底消灭 DMHY length="1" / 命名空间漏读导致的假 0 MB）：
      // 1) Mikan <torrent xmlns="..."><contentLength>（按本地节点名匹配，兼容任意 xmlns）
      // 2) <enclosure length="...">（仅接受 >= 1 MB 的真实视频体积，剔除 length="1" 等占位符）
      // 3) Nyaa <nyaa:size>
      // 4) <description> 文本体积正则提取（如 502.4MB / 1.45GB），仍无则保留 0（未知）
      int sizeBytes = 0;
      final contentLenText = _findElementTextByLocalName(item, 'contentLength');
      final contentLenVal = int.tryParse(contentLenText ?? '') ?? 0;
      if (contentLenVal >= minPlausibleVideoSizeBytes) {
        sizeBytes = contentLenVal;
      }
      if (sizeBytes < minPlausibleVideoSizeBytes) {
        final lengthAttr = enclosure?.getAttribute('length')?.trim();
        final encVal = int.tryParse(lengthAttr ?? '') ?? 0;
        if (encVal >= minPlausibleVideoSizeBytes) {
          sizeBytes = encVal;
        }
      }
      if (sizeBytes < minPlausibleVideoSizeBytes) {
        final nyaaSizeText = _findElementTextByLocalName(item, 'size') ?? '';
        final parsedNyaa = _parseHumanFileSize(nyaaSizeText);
        if (parsedNyaa >= minPlausibleVideoSizeBytes) {
          sizeBytes = parsedNyaa;
        }
      }
      if (sizeBytes < minPlausibleVideoSizeBytes) {
        final descText = item.getElement('description')?.innerText ?? '';
        final parsedDesc = _parseHumanFileSize(descText);
        if (parsedDesc >= minPlausibleVideoSizeBytes) {
          sizeBytes = parsedDesc;
        }
      }
      if (sizeBytes < minPlausibleVideoSizeBytes) {
        sizeBytes = 0;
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
      if (rewriteMikanDirectHost) {
        link = link.replaceAll('mikanani.me', 'mikanime.tv');
        torrentUrl = torrentUrl.replaceAll('mikanani.me', 'mikanime.tv');
      }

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
        final bestSize = (normalizedItem.hasKnownSize &&
                normalizedItem.sizeBytes > existing.sizeBytes)
            ? normalizedItem.sizeBytes
            : (existing.hasKnownSize ? existing.sizeBytes : 0);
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

        // V4.3.1 优先保留带中文标题/中文字幕标签/中文白名单字幕组的主条目，同时融合 Nyaa 的真实做种数、体积与种子直链
        bool preferChineseMeta(TorrentSourceCandidate c) {
          final hasKana = RegExp(r'[\u3040-\u30FF]').hasMatch(c.title);
          final groupHasCjk = RegExp(r'[\u4E00-\u9FFF]').hasMatch(c.subGroup);
          return c.isSimplified ||
              c.isTraditional ||
              (groupHasCjk && !hasKana);
        }

        final existingPreferCn = preferChineseMeta(existing);
        final incomingPreferCn = preferChineseMeta(normalizedItem);
        final TorrentSourceCandidate base;
        if (existing.isPriorityFansub != normalizedItem.isPriorityFansub) {
          base = existing.isPriorityFansub ? existing : normalizedItem;
        } else if (existingPreferCn != incomingPreferCn) {
          base = existingPreferCn ? existing : normalizedItem;
        } else {
          base = (normalizedItem.priorityScore > existing.priorityScore ||
                  (normalizedItem.seeders ?? -1) > (existing.seeders ?? -1))
              ? normalizedItem
              : existing;
        }

        // 合并后若补齐了体积 / 做种 / 种子直链，同步修正综合优先级分
        int bestScore = normalizedItem.priorityScore > existing.priorityScore
            ? normalizedItem.priorityScore
            : existing.priorityScore;
        final wasMissingMeta =
            !base.hasKnownSize && base.torrentUrl.isEmpty && base.seeders == null;
        if (wasMissingMeta &&
            (bestSize >= minPlausibleVideoSizeBytes ||
                bestTorrentUrl.isNotEmpty ||
                (bestSeeders != null && bestSeeders > 0))) {
          bestScore += 140;
        }
        if ((base.seeders == null || base.seeders! <= 0) &&
            bestSeeders != null &&
            bestSeeders > 0) {
          bestScore += (bestSeeders.clamp(0, 200) ~/ 4) + 20;
        }
        if (base.torrentUrl.isEmpty && bestTorrentUrl.isNotEmpty) {
          bestScore += 16;
        }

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
          isRawDiscDump: existing.isRawDiscDump || normalizedItem.isRawDiscDump,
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

  /// V4.3.3 直观中文分类筛选：all(全部) | bluray(蓝光) | standard(普通) | batch(合集)
  /// （同时向后兼容旧键 best / bd / webdl）
  static List<TorrentSourceCandidate> filterByCategory(
    List<TorrentSourceCandidate> candidates,
    String category,
  ) {
    return switch (category) {
      'bluray' || 'bd' =>
        candidates.where((c) => c.isBlurayClass).toList(),
      'standard' || 'webdl' =>
        candidates.where((c) => c.isStandardClass).toList(),
      'batch' => candidates.where((c) => c.isBatchPack).toList(),
      _ => candidates,
    };
  }

  static String _inferCandidateReleaseType(String title) {
    if (isBlurayTitle(title)) return 'BD 原画';
    final upper = title.toUpperCase();
    if (upper.contains('WEB-DL') ||
        upper.contains('WEBDL') ||
        upper.contains('WEBRIP') ||
        upper.contains('WEB ') ||
        upper.contains('CR ') ||
        upper.contains('B-GLOBAL') ||
        upper.contains('BAHA') ||
        upper.contains('ABEMA') ||
        upper.contains('BILIBILI')) {
      return 'WEB-DL';
    }
    if (upper.contains('TVRIP') ||
        upper.contains('HDTV') ||
        upper.contains('AT-X') ||
        upper.contains('TV ')) {
      return 'TV';
    }
    // 常规 1080p/720p 无 BD 标识默认归为 WEB-DL（普通流媒体源），不再误判为 BD 原画
    return 'WEB-DL';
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

    final releaseType = _inferCandidateReleaseType(title);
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

    // 规范化体积：小于 1 MB 的占位值（如 DMHY length="1"）一律按未知（0）处理
    final normalizedSizeBytes =
        sizeBytes >= minPlausibleVideoSizeBytes ? sizeBytes : 0;

    // V4.1.1：先剥离 Ma10p / 10bit / x265 / 1080p 等编码参数再提取单集号，杜绝把 10bit/Ma10p 误判为 EP.10；
    // 同时结合显式关键词与 > 4.5 GB 无单集号大体积特征精准识别 VCB-Studio 等蓝光全集合集包。
    final candidateSingleEp = _extractOptionalEpisode(title);
    final batchInfo = _detectBatchPack(
      title,
      sizeBytes: normalizedSizeBytes,
      parsedSingleEp: candidateSingleEp,
    );
    final bool isBatchPack = batchInfo.isBatch;
    final int? rangeStart = batchInfo.start;
    final int? rangeEnd = batchInfo.end;
    final int? ep = isBatchPack ? null : candidateSingleEp;
    final estimatedEpCountForDisc = isBatchPack
        ? ((rangeStart != null && rangeEnd != null)
            ? (rangeEnd - rangeStart + 1).clamp(1, 200)
            : 12)
        : 1;
    final bool isRawDiscDump = isRawDiscDumpTitle(
      title,
      subGroup: subGroup,
      sizeBytes: normalizedSizeBytes,
      episodeCount: estimatedEpCountForDisc,
    );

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

    // V4.3.1 真实可用性权重：已验证活跃源 > 信息缺失纯磁力 > 确认死种(0做种)/空壳
    if (!hasValidRef) {
      score -= 360;
    }
    if (seeders != null && seeders <= 0) {
      score -= 220;
    } else if (seeders != null && seeders > 0) {
      score += 24; // 确认有活跃做种节点
    }
    if (normalizedSizeBytes <= 0 &&
        resolvedTorrentUrl.isEmpty &&
        (seeders == null || seeders <= 0)) {
      score -= 140;
    }
    if (resolvedTorrentUrl.isNotEmpty) {
      score += 18; // 带 .torrent 种子直链可秒级导入元数据
    }
    if (isRawDiscDump) {
      score -= 600; // V4.3.4 原盘目录严禁排在可流畅播放的 BDRip 之前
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
      sizeBytes: normalizedSizeBytes,
      sourceSlotName: sourceSlotName,
      priorityScore: score,
      seeders: seeders,
      leechers: leechers,
      isPriorityFansub: isPriorityGroup,
      isSoftSubMkv: isSoftSubMkv,
      isBatchPack: isBatchPack,
      isRawDiscDump: isRawDiscDump,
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
    // 5. 方括号 8 位十六进制 CRC32 校验码（如 [10A4F8C2]）、ISO 日期（2026-07-12）与括号内 4 位年份（如 [2022]）
    s = s.replaceAll(RegExp(r'\[[0-9A-Fa-f]{8}\]'), ' ');
    s = s.replaceAll(RegExp(r'\b(?:19|20)\d{2}[-./]\d{1,2}[-./]\d{1,2}\b'), ' ');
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

  /// 汇总所有字幕组及其覆盖集数，并严格按 [priority]、「原盘目录沉底」、「含当前集优先」与「已验证活跃源优先」排序（V4.3.4）
  static List<BtSourceGroupSummary> summarizeSourceGroups(
    List<TorrentSourceCandidate> candidates, {
    BtSourcePriority priority = BtSourcePriority.balanced,
    int? targetEpisode,
    int fallbackEpisodeCount = 12,
  }) {
    if (candidates.isEmpty) return const [];

    final grouped = <String, List<TorrentSourceCandidate>>{};
    final displayNames = <String, String>{};
    for (final c in candidates) {
      final key = c.subGroup.trim().toLowerCase();
      grouped.putIfAbsent(key, () => []).add(c);
      displayNames.putIfAbsent(key, () => c.subGroup);
    }

    int candidateRepRank(TorrentSourceCandidate c) {
      final rawDisc =
          c.isRawDiscDumpFor(fallbackEpisodeCount: fallbackEpisodeCount);
      int r = (rawDisc ? -500000 : 0) + c.healthTier * 10000;
      if (targetEpisode != null &&
          c.matchesEpisode(
            targetEpisode,
            totalEpisodes: fallbackEpisodeCount,
          )) {
        r += 40000;
      }
      if (!rawDisc && priority == BtSourcePriority.blurayFirst && c.isBlurayClass) {
        r += 25000;
      } else if (!rawDisc &&
          priority == BtSourcePriority.standardFirst &&
          c.isStandardClass) {
        r += 25000;
      } else if (priority == BtSourcePriority.fastestSeeders) {
        r += (c.seeders ?? 0) * 150;
      }
      if (!rawDisc &&
          c.isHighBitratePack(fallbackEpisodeCount: fallbackEpisodeCount)) {
        r += priority == BtSourcePriority.blurayFirst ? 1200 : 120;
      }
      return r + c.priorityScore;
    }

    final summaries = <BtSourceGroupSummary>[];
    grouped.forEach((key, list) {
      final covered = <int>{};
      bool hasBatch = false;
      bool hasUnrangedBatch = false;
      bool isPriority = false;
      bool hasDirectTorrent = false;
      bool hasKnownSize = false;
      bool hasPlayableBluray = false;
      bool hasPlayableStandard = false;
      bool allRawDisc = true;
      double bestEpBytes = 0;
      int maxHealthTier = 0;
      int? maxSeeders;
      int topScore = -999999;
      String sampleSubTag = '';
      TorrentSourceCandidate representative = list.first;
      int bestRepRank = -999999999;

      for (final c in list) {
        final rawDisc =
            c.isRawDiscDumpFor(fallbackEpisodeCount: fallbackEpisodeCount);
        if (!rawDisc) allRawDisc = false;
        if (c.isPriorityFansub) isPriority = true;
        if (c.hasDirectTorrentUrl) hasDirectTorrent = true;
        if (c.hasKnownSize) hasKnownSize = true;
        if (!c.isConfirmedDead && !rawDisc) {
          if (c.isBlurayClass) hasPlayableBluray = true;
          if (c.isStandardClass) hasPlayableStandard = true;
        }
        final epBytes = c.effectivePerEpisodeBytes(
          fallbackEpisodeCount: fallbackEpisodeCount,
        );
        if (!rawDisc && epBytes != null && epBytes > bestEpBytes) {
          bestEpBytes = epBytes;
        }
        if (c.healthTier > maxHealthTier) maxHealthTier = c.healthTier;
        if (c.seeders != null && (maxSeeders == null || c.seeders! > maxSeeders)) {
          maxSeeders = c.seeders;
        }
        if (c.priorityScore > topScore) {
          topScore = c.priorityScore;
        }
        final repRank = candidateRepRank(c);
        if (repRank > bestRepRank) {
          bestRepRank = repRank;
          sampleSubTag = c.subtitleTag;
          representative = c;
        }
        if (c.isBatchPack && fallbackEpisodeCount > 1) {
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
        } else if (fallbackEpisodeCount <= 1) {
          covered.add(1);
        } else if (c.episodeNumber != null &&
            c.episodeNumber! >= 1 &&
            c.episodeNumber! <= 200) {
          covered.add(c.episodeNumber!);
        }
      }

      final coversTarget = targetEpisode == null ||
          fallbackEpisodeCount <= 1 ||
          hasUnrangedBatch ||
          (hasBatch && covered.isEmpty) ||
          covered.contains(targetEpisode);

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
          healthTier: maxHealthTier,
          hasDirectTorrentUrl: hasDirectTorrent,
          hasKnownSize: hasKnownSize,
          hasBluray: hasPlayableBluray,
          hasStandard: hasPlayableStandard,
          bestPerEpisodeBytes: bestEpBytes,
          hasHighBitratePack: bestEpBytes >= highBitrateThresholdBytes,
          isAllRawDiscDump: allRawDisc,
          coversTargetEpisode: coversTarget,
        ),
      );
    });

    int compareWhitelistAndSubtitle(
      BtSourceGroupSummary a,
      BtSourceGroupSummary b,
    ) {
      if (a.isPriorityFansub != b.isPriorityFansub) {
        return a.isPriorityFansub ? -1 : 1;
      }
      if (a.isPriorityFansub && b.isPriorityFansub) {
        final rankA = priorityFansubRank(a.subGroup, a.representative.title);
        final rankB = priorityFansubRank(b.subGroup, b.representative.title);
        if (rankA != rankB) return rankA.compareTo(rankB);
      }
      final aHasCnSub =
          a.representative.isSimplified || a.representative.isTraditional;
      final bHasCnSub =
          b.representative.isSimplified || b.representative.isTraditional;
      if (aHasCnSub != bHasCnSub) {
        return aHasCnSub ? -1 : 1;
      }
      return 0;
    }

    int compareCommonTail(BtSourceGroupSummary a, BtSourceGroupSummary b) {
      if (a.hasKnownSize != b.hasKnownSize) {
        return a.hasKnownSize ? -1 : 1;
      }
      final byScore = b.topPriorityScore.compareTo(a.topPriorityScore);
      if (byScore != 0) return byScore;
      final bySeed = (b.maxSeeders ?? -1).compareTo(a.maxSeeders ?? -1);
      if (bySeed != 0) return bySeed;
      final byCov = b.coveredEpisodes.length.compareTo(a.coveredEpisodes.length);
      if (byCov != 0) return byCov;
      return b.itemCount.compareTo(a.itemCount);
    }

    summaries.sort((a, b) {
      // 铁律 0a：原盘目录/镜像（BDMV/ISO）永远沉底至列表末尾，不抢占可直播 BDRip/普通源位置
      if (a.isAllRawDiscDump != b.isAllRawDiscDump) {
        return a.isAllRawDiscDump ? 1 : -1;
      }
      // 铁律 0b：确认 0 做种/无效死种永远沉底
      if (a.isConfirmedDead != b.isConfirmedDead) {
        return a.isConfirmedDead ? 1 : -1;
      }
      // 铁律 1：指定当前集数时，明确包含当前集的字幕组始终排在缺集字幕组上方
      if (targetEpisode != null &&
          a.coversTargetEpisode != b.coversTargetEpisode) {
        return a.coversTargetEpisode ? -1 : 1;
      }

      switch (priority) {
        case BtSourcePriority.blurayFirst:
          // 1) 可流畅播放的蓝光压制版（BDRip）严格置顶；普通源排在下方作为无蓝光新番的自动兜底
          if (a.hasBluray != b.hasBluray) {
            return a.hasBluray ? -1 : 1;
          }
          // 2) 同类别内：已验证活跃源严格优先于「待验证」
          if (a.healthTier != b.healthTier) {
            return b.healthTier.compareTo(a.healthTier);
          }
          // 2.5) V4.3.5 有明确正做种数的 BDRip 优先于无做种信息的纯大包（如无 seeders 的 ACG.RIP）
          final aHasPosSeed = (a.maxSeeders ?? 0) > 0;
          final bHasPosSeed = (b.maxSeeders ?? 0) > 0;
          if (aHasPosSeed != bHasPosSeed) {
            return aHasPosSeed ? -1 : 1;
          }
          // 3) 高码大包 (>=700 MB/集) 与单集大体积加权
          if (a.hasHighBitratePack != b.hasHighBitratePack) {
            return a.hasHighBitratePack ? -1 : 1;
          }
          if (a.hasBluray &&
              b.hasBluray &&
              (a.bestPerEpisodeBytes - b.bestPerEpisodeBytes).abs() >
                  150 * 1024 * 1024) {
            return b.bestPerEpisodeBytes.compareTo(a.bestPerEpisodeBytes);
          }
          // 4) 顶级白名单 > 简中/双语 > 综合分与做种数
          final wl = compareWhitelistAndSubtitle(a, b);
          if (wl != 0) return wl;
          return compareCommonTail(a, b);

        case BtSourcePriority.standardFirst:
          // 1) 普通类（WEB / TV 1080p）严格置顶；蓝光大包排在下方
          if (a.hasStandard != b.hasStandard) {
            return a.hasStandard ? -1 : 1;
          }
          // 2) 同类别内：已验证活跃源严格优先于「待验证」
          if (a.healthTier != b.healthTier) {
            return b.healthTier.compareTo(a.healthTier);
          }
          // 3) 顶级白名单 > 简中/双语
          final wl = compareWhitelistAndSubtitle(a, b);
          if (wl != 0) return wl;
          // 4) 合理画质体积（优先正常 1080p 而非 <180MB 省流压制）
          final aEcon = a.representative
              .isEconomyBitrate(fallbackEpisodeCount: fallbackEpisodeCount);
          final bEcon = b.representative
              .isEconomyBitrate(fallbackEpisodeCount: fallbackEpisodeCount);
          if (aEcon != bEcon) {
            return aEcon ? 1 : -1;
          }
          return compareCommonTail(a, b);

        case BtSourcePriority.fastestSeeders:
          // 1) 有明确正做种数条目严格置顶，按实时活跃做种数降序
          final aSeed = a.maxSeeders ?? -1;
          final bSeed = b.maxSeeders ?? -1;
          final aHasPos = aSeed > 0;
          final bHasPos = bSeed > 0;
          if (aHasPos != bHasPos) {
            return aHasPos ? -1 : 1;
          }
          if (aHasPos && bHasPos && aSeed != bSeed) {
            return bSeed.compareTo(aSeed);
          }
          // 2) 无做种数据时：已验证活跃源(.torrent + 已知体积) > 待验证
          if (a.healthTier != b.healthTier) {
            return b.healthTier.compareTo(a.healthTier);
          }
          final wl = compareWhitelistAndSubtitle(a, b);
          if (wl != 0) return wl;
          return compareCommonTail(a, b);

        case BtSourcePriority.balanced:
          // 1) 已验证活跃源（正做种或 .torrent+已知体积）严格优先于「待验证」
          if (a.healthTier != b.healthTier) {
            return b.healthTier.compareTo(a.healthTier);
          }
          // 2) 顶级白名单 > 简中/双语
          final wl = compareWhitelistAndSubtitle(a, b);
          if (wl != 0) return wl;
          return compareCommonTail(a, b);
      }
    });
    return summaries;
  }

  /// V4.3.4 智能自动锁定路线（联动 [priority]，严格禁止自动锁定 BDMV/ISO 原盘目录）：
  /// 1) 过滤掉所有 `isAllRawDiscDump` 原盘目录组，严禁自动锁定
  /// 2) 按当前优先级排序后，优先锁定包含目标集数的「已验证活跃源」
  /// 3) 其次锁定包含目标集数的非死种组；确认 0 做种死种绝不抢先锁死
  static BtSourceGroupSummary? pickRecommendedGroup(
    List<TorrentSourceCandidate> candidates, {
    required int targetEpisode,
    BtSourcePriority priority = BtSourcePriority.balanced,
    int fallbackEpisodeCount = 12,
    Set<String> excludeSubGroups = const {},
  }) {
    final excluded =
        excludeSubGroups.map((s) => s.trim().toLowerCase()).toSet();
    final groups = summarizeSourceGroups(
      candidates,
      priority: priority,
      targetEpisode: targetEpisode,
      fallbackEpisodeCount: fallbackEpisodeCount,
    )
        .where(
          (g) =>
              !g.isAllRawDiscDump &&
              !excluded.contains(g.subGroup.trim().toLowerCase()),
        )
        .toList();
    if (groups.isEmpty) return null;

    List<TorrentSourceCandidate> matchingPlayableForGroup(String subGroup) {
      final key = subGroup.trim().toLowerCase();
      return candidates
          .where(
            (c) =>
                c.subGroup.trim().toLowerCase() == key &&
                !c.isRawDiscDumpFor(
                  fallbackEpisodeCount: fallbackEpisodeCount,
                ) &&
                c.matchesEpisode(
                  targetEpisode,
                  totalEpisodes: fallbackEpisodeCount,
                ),
          )
          .toList();
    }

    // 第一优先级：包含目标集数 且 属于已验证活跃源（正做种或 .torrent+已知体积）
    for (final g in groups) {
      final matches = matchingPlayableForGroup(g.subGroup);
      if (matches.isNotEmpty && matches.any((c) => c.isVerifiedActive)) {
        return g;
      }
    }

    // 第二优先级：包含目标集数 且 非确认死种
    for (final g in groups) {
      final matches = matchingPlayableForGroup(g.subGroup);
      if (matches.isNotEmpty && matches.any((c) => !c.isConfirmedDead)) {
        return g;
      }
    }

    // 第三优先级：包含目标集数（仅剩 0 做种可播放条目时的最后尝试）
    for (final g in groups) {
      if (matchingPlayableForGroup(g.subGroup).isNotEmpty) {
        return g;
      }
    }

    // 兜底：无任何组命中该集时优先返回首个非死种非原盘组
    return groups.where((g) => !g.isConfirmedDead).firstOrNull ?? groups.first;
  }

  /// V4.3.4 切集/进播自动补位解析器：
  /// - 优先在当前锁定字幕组内匹配目标集数的非原盘可播条目；
  /// - 若当前锁定组缺该集（或仅含原盘目录），按当前 [priority] 自动切至第一个明确包含该集且非原盘的可用字幕组并上报切换来源。
  static ({
    TorrentSourceCandidate? candidate,
    String? subGroup,
    String? autoSwitchedFrom,
  }) resolveEpisodeSwitchCandidate({
    required List<TorrentSourceCandidate> allCandidates,
    required String category,
    required int targetEpisode,
    required BtSourcePriority priority,
    int fallbackEpisodeCount = 12,
    String? lockedSubGroup,
    String? preferredSubtitleTag,
    String? preferredReleaseType,
    String? preferredResolution,
    Set<String> excludeSubGroups = const {},
  }) {
    final categoryPool = filterByCategory(allCandidates, category);

    // 1. 尝试当前锁定组（跳过原盘目录）
    if (lockedSubGroup != null && lockedSubGroup.trim().isNotEmpty) {
      final lockedPick = pickBestFromLockedGroup(
            categoryPool,
            lockedSubGroup: lockedSubGroup,
            episode: targetEpisode,
            fallbackEpisodeCount: fallbackEpisodeCount,
            skipRawDiscDumps: true,
            preferredSubtitleTag: preferredSubtitleTag,
            preferredReleaseType: preferredReleaseType,
            preferredResolution: preferredResolution,
          ) ??
          pickBestFromLockedGroup(
            allCandidates,
            lockedSubGroup: lockedSubGroup,
            episode: targetEpisode,
            fallbackEpisodeCount: fallbackEpisodeCount,
            skipRawDiscDumps: true,
            preferredSubtitleTag: preferredSubtitleTag,
            preferredReleaseType: preferredReleaseType,
            preferredResolution: preferredResolution,
          );
      if (lockedPick != null) {
        return (
          candidate: lockedPick,
          subGroup: lockedSubGroup,
          autoSwitchedFrom: null,
        );
      }
    }

    // 2. 当前锁定组缺集（或未锁定）：按当前优先级自动补位到第一个包含目标集数且非原盘目录的可用组
    final exclusions = <String>{
      ...excludeSubGroups.map((s) => s.trim().toLowerCase()),
      if (lockedSubGroup != null && lockedSubGroup.trim().isNotEmpty)
        lockedSubGroup.trim().toLowerCase(),
    };

    for (final pool in [categoryPool, allCandidates]) {
      if (pool.isEmpty) continue;
      final groups = summarizeSourceGroups(
        pool,
        priority: priority,
        targetEpisode: targetEpisode,
        fallbackEpisodeCount: fallbackEpisodeCount,
      ).where(
        (g) =>
            !g.isAllRawDiscDump &&
            !exclusions.contains(g.subGroup.trim().toLowerCase()),
      );

      for (final g in groups) {
        final pick = pickBestFromLockedGroup(
          pool,
          lockedSubGroup: g.subGroup,
          episode: targetEpisode,
          fallbackEpisodeCount: fallbackEpisodeCount,
          skipRawDiscDumps: true,
        );
        if (pick != null) {
          return (
            candidate: pick,
            subGroup: g.subGroup,
            autoSwitchedFrom:
                (lockedSubGroup != null && lockedSubGroup.trim().isNotEmpty)
                    ? lockedSubGroup
                    : null,
          );
        }
      }
    }

    return (
      candidate: null,
      subGroup: lockedSubGroup,
      autoSwitchedFrom: null,
    );
  }

  /// 在已锁定的固定字幕组内严格匹配目标集数；若该组未收录此集则返回 null
  static TorrentSourceCandidate? pickBestFromLockedGroup(
    List<TorrentSourceCandidate> candidates, {
    required String lockedSubGroup,
    required int episode,
    int fallbackEpisodeCount = 12,
    bool skipRawDiscDumps = false,
    String? preferredSubtitleTag,
    String? preferredReleaseType,
    String? preferredResolution,
  }) {
    final targetKey = lockedSubGroup.trim().toLowerCase();
    final matches = candidates
        .where(
          (c) =>
              c.subGroup.trim().toLowerCase() == targetKey &&
              (!skipRawDiscDumps ||
                  !c.isRawDiscDumpFor(
                    fallbackEpisodeCount: fallbackEpisodeCount,
                  )) &&
              c.matchesEpisode(
                episode,
                totalEpisodes: fallbackEpisodeCount,
              ),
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
