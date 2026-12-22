import 'dart:convert';

import '../models/anime_models.dart';

/// 插槽配置元数据（用户按需配置，软件本体不写死任何外部网站）
class SlotConfig {
  final String id;
  final String name;
  final String kind; // 'source' | 'subtitle'
  final String slotType; // 'local_directory' | 'rss_magnet' | 'official_channel' | 'local_subtitle' | 'subtitle_endpoint'
  final bool enabled;
  final Map<String, dynamic> config;
  final int createdAt;

  const SlotConfig({
    required this.id,
    required this.name,
    required this.kind,
    required this.slotType,
    required this.enabled,
    required this.config,
    required this.createdAt,
  });

  SlotConfig copyWith({
    String? name,
    bool? enabled,
    Map<String, dynamic>? config,
  }) =>
      SlotConfig(
        id: id,
        name: name ?? this.name,
        kind: kind,
        slotType: slotType,
        enabled: enabled ?? this.enabled,
        config: config ?? this.config,
        createdAt: createdAt,
      );

  Map<String, Object?> toDbMap() => {
        'id': id,
        'name': name,
        'kind': kind,
        'slot_type': slotType,
        'enabled': enabled ? 1 : 0,
        'config_json': jsonEncode(config),
        'created_at': createdAt,
      };

  factory SlotConfig.fromDbMap(Map<String, Object?> map) {
    Map<String, dynamic> parsed = {};
    try {
      parsed = jsonDecode(map['config_json'] as String? ?? '{}')
          as Map<String, dynamic>;
    } catch (_) {}
    return SlotConfig(
      id: map['id'] as String,
      name: map['name'] as String,
      kind: map['kind'] as String,
      slotType: map['slot_type'] as String,
      enabled: (map['enabled'] as int? ?? 1) == 1,
      config: parsed,
      createdAt: map['created_at'] as int? ?? 0,
    );
  }
}

/// 扫描或检索得到的单条片源候选（与发行版本、字幕解耦）
class DiscoveredMediaItem {
  final String workTitle;
  final int episodeNumber;
  final String releaseType; // 'BD 原画' | 'WEB-DL' | 'TV' | 'LOCAL'
  final String videoSpec;
  final String uri;
  final String streamType;
  final bool isLocal;
  final String sourceSlotId;
  final List<String> siblingSubtitlePaths;

  const DiscoveredMediaItem({
    required this.workTitle,
    required this.episodeNumber,
    required this.releaseType,
    required this.videoSpec,
    required this.uri,
    required this.streamType,
    required this.isLocal,
    required this.sourceSlotId,
    this.siblingSubtitlePaths = const [],
  });
}

/// 可插拔片源插槽抽象接口
abstract class SourceProvider {
  String get slotId;
  String get displayName;
  String get slotType;

  Future<List<DiscoveredMediaItem>> discover({String? query});
}

/// 可插拔字幕插槽抽象接口
abstract class SubtitleProvider {
  String get slotId;
  String get displayName;
  String get slotType;

  Future<List<SubtitleTrackModel>> searchSubtitles({
    required String episodeId,
    required String workTitle,
    required int episodeNumber,
    String? mediaFilePath,
  });
}
