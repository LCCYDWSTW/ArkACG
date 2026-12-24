import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../core/services/magnet_source_resolver.dart';
import '../domain/models/anime_models.dart';
import '../domain/slots/provider_slots.dart';

const _videoExts = {'.mkv', '.mp4', '.webm', '.m4v', '.mov', '.ts', '.m2ts'};
const _subExts = {'.ass', '.ssa', '.srt', '.vtt'};

/// 解析文件名中的集数与发行版本标签
class MediaFilenameParser {
  static int extractEpisodeNumber(String fileName) {
    final cleaned =
        MagnetSourceResolver.stripTechnicalSpecsForEpisodeParsing(fileName);
    final patterns = [
      RegExp(r'S\d{1,2}E(\d{1,3})(?!\d)', caseSensitive: false),
      RegExp(r'(?:^|[^A-Za-z0-9])EP?\.?\s*(\d{1,3})(?!\d)', caseSensitive: false),
      RegExp(r'第\s*(\d{1,3})\s*[话集話]'),
      RegExp(r'[\[\s\-_](\d{2,3})(?:v\d)?[\]\s\-_.]'),
    ];
    for (final reg in patterns) {
      final m = reg.firstMatch(cleaned);
      if (m != null) {
        final n = int.tryParse(m.group(1)!);
        if (n != null && n > 0 && n < 1900) return n;
      }
    }
    return 1;
  }

  static String inferReleaseType(String text) {
    final upper = text.toUpperCase();
    if (upper.contains('BDRIP') ||
        upper.contains('BDMV') ||
        upper.contains('BLURAY') ||
        upper.contains('BDREMUX') ||
        upper.contains('BD ')) {
      return 'BD 原画';
    }
    if (upper.contains('WEB-DL') ||
        upper.contains('WEBRIP') ||
        upper.contains('CR ') ||
        upper.contains('B-GLOBAL')) {
      return 'WEB-DL';
    }
    if (upper.contains('TVRIP') || upper.contains('AT-X')) {
      return 'TV';
    }
    return 'BD 原画';
  }

  static String inferVideoSpec(String text) {
    final upper = text.toUpperCase();
    final res = upper.contains('2160P') || upper.contains('4K')
        ? '2160p'
        : upper.contains('720P')
            ? '720p'
            : '1080p';
    final codec = upper.contains('AV1')
        ? 'AV1 10bit'
        : (upper.contains('HEVC') || upper.contains('X265') || upper.contains('H265'))
            ? 'HEVC 10bit'
            : upper.contains('HI10P')
                ? 'Hi10P'
                : '原画直出';
    final audio = upper.contains('FLAC') ? 'FLAC 2.0' : '原声多轨';
    return '$res · $codec · $audio';
  }

  static String inferWorkTitle(String fileName, {String? parentFolderName}) {
    if (parentFolderName != null &&
        parentFolderName.trim().isNotEmpty &&
        !RegExp(r'^(videos|downloads|anime|season\s*\d+)$', caseSensitive: false)
            .hasMatch(parentFolderName.trim())) {
      return parentFolderName.trim();
    }
    var cleaned = p.basenameWithoutExtension(fileName);
    cleaned = cleaned.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    cleaned = cleaned.replaceAll(RegExp(r'\([^\)]*\)'), ' ');
    cleaned = cleaned.replaceAll(
      RegExp(r'(S\d{1,2}E\d{1,3}|EP\.?\s*\d{1,3}|第\s*\d+\s*[话集話]).*$',
          caseSensitive: false),
      '',
    );
    cleaned = cleaned.replaceAll(RegExp(r'[._]+'), ' ').trim();
    return cleaned.isEmpty ? p.basenameWithoutExtension(fileName) : cleaned;
  }
}

/// 1. 本地文件 / 目录直读插槽（零外部依赖，直接扫描本地目录及同目录外挂 ASS/SRT）
class LocalDirectorySourceProvider implements SourceProvider {
  LocalDirectorySourceProvider({
    required this.slotId,
    required this.displayName,
    required this.directories,
  });

  @override
  final String slotId;
  @override
  final String displayName;
  @override
  String get slotType => 'local_directory';

  final List<String> directories;

  @override
  Future<List<DiscoveredMediaItem>> discover({String? query}) async {
    final results = <DiscoveredMediaItem>[];
    final lowerQuery = query?.trim().toLowerCase();

    for (final dirPath in directories) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;

      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final ext = p.extension(entity.path).toLowerCase();
        if (!_videoExts.contains(ext)) continue;

        final baseName = p.basename(entity.path);
        final parentName = p.basename(p.dirname(entity.path));
        final title = MediaFilenameParser.inferWorkTitle(
          baseName,
          parentFolderName: parentName,
        );
        if (lowerQuery != null &&
            lowerQuery.isNotEmpty &&
            !title.toLowerCase().contains(lowerQuery) &&
            !baseName.toLowerCase().contains(lowerQuery)) {
          continue;
        }

        final siblingSubs = await findSiblingSubtitles(entity.path);
        results.add(
          DiscoveredMediaItem(
            workTitle: title,
            episodeNumber: MediaFilenameParser.extractEpisodeNumber(baseName),
            releaseType: MediaFilenameParser.inferReleaseType(baseName),
            videoSpec: MediaFilenameParser.inferVideoSpec(baseName),
            uri: entity.path,
            streamType: 'local_file',
            isLocal: true,
            sourceSlotId: slotId,
            siblingSubtitlePaths: siblingSubs,
          ),
        );
      }
    }
    return results;
  }

  static Future<List<String>> findSiblingSubtitles(String videoPath) async {
    final dir = Directory(p.dirname(videoPath));
    if (!dir.existsSync()) return const [];
    final stem = p.basenameWithoutExtension(videoPath).toLowerCase();
    final matches = <String>[];

    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (!_subExts.contains(ext)) continue;
      final subStem = p.basenameWithoutExtension(entity.path).toLowerCase();
      if (subStem == stem || subStem.startsWith('$stem.')) {
        matches.add(entity.path);
      }
    }
    return matches;
  }
}

/// 2. 通用用户配置 RSS / 磁力索引插槽（绝不写死任何外部域名，完全由用户填写 feedUrl）
class GenericRssMagnetSourceProvider implements SourceProvider {
  GenericRssMagnetSourceProvider({
    required this.slotId,
    required this.displayName,
    required this.feedUrl,
    this.streamTypeLabel = 'rss_magnet',
  });

  @override
  final String slotId;
  @override
  final String displayName;
  final String feedUrl;
  final String streamTypeLabel;

  @override
  String get slotType => 'rss_magnet';

  @override
  Future<List<DiscoveredMediaItem>> discover({String? query}) async {
    final uri = Uri.tryParse(feedUrl.trim());
    if (uri == null || !uri.hasScheme) return const [];

    final resp = await http.get(uri).timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) return const [];

    final doc = XmlDocument.parse(resp.body);
    final items = doc.findAllElements('item');
    final lowerQuery = query?.trim().toLowerCase();
    final results = <DiscoveredMediaItem>[];

    for (final item in items) {
      final rawTitle = item.getElement('title')?.innerText.trim() ?? '';
      if (rawTitle.isEmpty) continue;
      if (lowerQuery != null &&
          lowerQuery.isNotEmpty &&
          !rawTitle.toLowerCase().contains(lowerQuery)) {
        continue;
      }

      String? link = item.getElement('enclosure')?.getAttribute('url');
      link ??= item.getElement('link')?.innerText.trim();
      if (link == null || link.isEmpty) continue;

      results.add(
        DiscoveredMediaItem(
          workTitle: MediaFilenameParser.inferWorkTitle(rawTitle),
          episodeNumber: MediaFilenameParser.extractEpisodeNumber(rawTitle),
          releaseType: MediaFilenameParser.inferReleaseType(rawTitle),
          videoSpec: MediaFilenameParser.inferVideoSpec(rawTitle),
          uri: link,
          streamType: streamTypeLabel,
          isLocal: false,
          sourceSlotId: slotId,
        ),
      );
    }

    return results;
  }
}

/// 3. 本地外挂字幕插槽（自动匹配视频同目录及用户指定的字幕目录）
class LocalSubtitleProvider implements SubtitleProvider {
  LocalSubtitleProvider({
    required this.slotId,
    required this.displayName,
    required this.directories,
  });

  @override
  final String slotId;
  @override
  final String displayName;
  final List<String> directories;

  @override
  String get slotType => 'local_subtitle';

  @override
  Future<List<SubtitleTrackModel>> searchSubtitles({
    required String episodeId,
    required String workTitle,
    required int episodeNumber,
    String? mediaFilePath,
  }) async {
    final foundPaths = <String>{};

    if (mediaFilePath != null && File(mediaFilePath).existsSync()) {
      foundPaths.addAll(
        await LocalDirectorySourceProvider.findSiblingSubtitles(mediaFilePath),
      );
    }

    final lowerTitle = workTitle.toLowerCase();
    for (final dirPath in directories) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final ext = p.extension(entity.path).toLowerCase();
        if (!_subExts.contains(ext)) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (name.contains(lowerTitle) &&
            MediaFilenameParser.extractEpisodeNumber(name) == episodeNumber) {
          foundPaths.add(entity.path);
        }
      }
    }

    return foundPaths.map((path) {
      final name = p.basename(path);
      final lower = name.toLowerCase();
      final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
      final lang = (lower.contains('cht') ||
              lower.contains('tc') ||
              lower.contains('big5') ||
              lower.contains('繁'))
          ? 'cht'
          : (lower.contains('jp') || lower.contains('双语') || lower.contains('jpsc'))
              ? 'bilingual'
              : 'chs';
      return SubtitleTrackModel(
        id: 'ext_${path.hashCode}',
        episodeId: episodeId,
        label: name,
        language: lang,
        format: ext,
        filePath: path,
        isEmbedded: false,
        sourceSlotId: slotId,
      );
    }).toList();
  }
}

/// 根据数据库中的用户配置构建可插拔实例（零硬编码外部站）
class SlotRegistry {
  static SourceProvider? buildSourceProvider(SlotConfig cfg) {
    if (!cfg.enabled || cfg.kind != 'source') return null;
    switch (cfg.slotType) {
      case 'local_directory':
        final dirs =
            ((cfg.config['directories'] as List?) ?? const []).cast<String>();
        return LocalDirectorySourceProvider(
          slotId: cfg.id,
          displayName: cfg.name,
          directories: dirs,
        );
      case 'rss_magnet':
      case 'official_channel':
        final url = cfg.config['url'] as String? ?? '';
        if (url.trim().isEmpty) return null;
        return GenericRssMagnetSourceProvider(
          slotId: cfg.id,
          displayName: cfg.name,
          feedUrl: url,
          streamTypeLabel: cfg.slotType == 'official_channel'
              ? 'official_stream'
              : 'rss_magnet',
        );
      default:
        return null;
    }
  }

  static SubtitleProvider? buildSubtitleProvider(SlotConfig cfg) {
    if (!cfg.enabled || cfg.kind != 'subtitle') return null;
    switch (cfg.slotType) {
      case 'local_subtitle':
        final dirs =
            ((cfg.config['directories'] as List?) ?? const []).cast<String>();
        return LocalSubtitleProvider(
          slotId: cfg.id,
          displayName: cfg.name,
          directories: dirs,
        );
      default:
        return null;
    }
  }
}
