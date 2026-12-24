import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';
import '../services/magnet_source_resolver.dart';

class TorrServerVideoFile {
  final int id;
  final String fileName;
  final int length;
  final int? episodeNumber;

  const TorrServerVideoFile({
    required this.id,
    required this.fileName,
    required this.length,
    this.episodeNumber,
  });
}

class TorrServerStreamInfo {
  final String hash;
  final String streamUrl;
  final String fileName;
  final int fileIndex;
  final int fileSizeBytes;
  final int boundPort;
  final List<TorrServerVideoFile> videoFiles;

  const TorrServerStreamInfo({
    required this.hash,
    required this.streamUrl,
    required this.fileName,
    required this.fileIndex,
    required this.fileSizeBytes,
    required this.boundPort,
    this.videoFiles = const [],
  });

  String get formattedSize {
    if (fileSizeBytes >= 1024 * 1024 * 1024) {
      return '${(fileSizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (fileSizeBytes >= 1024 * 1024) {
      return '${(fileSizeBytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    }
    return '--';
  }
}

class TorrServerLiveStats {
  final double downloadSpeedBytesPerSec;
  final int activePeers;
  final int totalPeers;
  final int preloadBytes;
  final String statString;

  const TorrServerLiveStats({
    required this.downloadSpeedBytesPerSec,
    required this.activePeers,
    required this.totalPeers,
    required this.preloadBytes,
    required this.statString,
  });

  String get formattedSpeed {
    if (downloadSpeedBytesPerSec >= 1024 * 1024) {
      return '${(downloadSpeedBytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (downloadSpeedBytesPerSec >= 1024) {
      return '${(downloadSpeedBytesPerSec / 1024).toStringAsFixed(0)} KB/s';
    }
    return '0 KB/s';
  }
}

/// 受控本机 TorrServer 边下边播引擎管理器（V2.1 强化起流可靠性）：
/// - 严格仅监听 127.0.0.1 + 只读模式 (--rdb) + 缓存锁死 2–5 GB
/// - 支持代理下载 .torrent 后直传本机 /torrent/upload，秒级拿到完整视频文件列表
/// - 自动跳过 .txt / 宣传小文件，优先匹配当前集数或最大 .mkv/.mp4 正片文件
/// - 退出时仅精确结束自己启动的单一子进程 PID
class TorrServerManager {
  TorrServerManager({required this.cacheManager});

  final TempCacheManager cacheManager;

  /// 内置轻量高速公开 BT Tracker 列表（大幅加速找到做种节点）
  static const List<String> defaultPublicTrackers = [
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://open.stealth.si:80/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://exodus.desync.com:6969/announce',
    'udp://open.demonii.com:1337/announce',
    'udp://tracker.moeking.me:6969/announce',
    'udp://explodie.org:6969/announce',
    'http://t.nyaatracker.com:80/announce',
    'http://tracker.mywaifu.best:6969/announce',
    'https://tracker.tamersunion.org:443/announce',
    'http://open.acgtracker.com:1096/announce',
    'udp://tracker.dler.org:6969/announce',
  ];

  /// 解析用户自定义 Tracker 文本（留空则回退内置高速公开列表）
  static List<String> parseTrackers(String raw) {
    final parsed = raw
        .split(RegExp(r'[\r\n,]+'))
        .map((s) => s.trim())
        .where((s) =>
            s.startsWith('udp://') ||
            s.startsWith('http://') ||
            s.startsWith('https://'))
        .toSet()
        .toList();
    return parsed.isNotEmpty ? parsed : defaultPublicTrackers;
  }

  /// 向磁力链自动追加高速公开 Tracker（自动去重，不破坏已有参数）
  static String enrichMagnetWithTrackers(
    String rawLink, {
    List<String>? trackers,
  }) {
    final trimmed = rawLink.trim();
    if (!trimmed.toLowerCase().startsWith('magnet:?')) return trimmed;
    final list = (trackers != null && trackers.isNotEmpty)
        ? trackers
        : defaultPublicTrackers;
    final lower = trimmed.toLowerCase();
    final buffer = StringBuffer(trimmed);
    for (final tr in list) {
      final enc = Uri.encodeQueryComponent(tr);
      if (!lower.contains(tr.toLowerCase()) &&
          !lower.contains(enc.toLowerCase())) {
        buffer.write('&tr=$enc');
      }
    }
    return buffer.toString();
  }

  Process? _process;
  int? _boundPort;
  String? _resolvedBinaryPath;
  String? _customBinaryPath;

  bool get isRunning => _process != null && _boundPort != null;
  int? get runningPid => _process?.pid;
  int? get boundPort => _boundPort;
  String? get resolvedBinaryPath => _resolvedBinaryPath;

  void setCustomBinaryPath(String? path) {
    _customBinaryPath =
        (path != null && path.trim().isNotEmpty) ? path.trim() : null;
  }

  Future<String?> detectBinary() async {
    final candidates = <String>[
      ?_customBinaryPath,
      p.join(
        p.dirname(Platform.resolvedExecutable),
        'bin',
        'TorrServer-windows-amd64.exe',
      ),
      p.join(Directory.current.path, 'bin', 'TorrServer-windows-amd64.exe'),
      r'E:\Antigravity工作区\动漫\anime_client\bin\TorrServer-windows-amd64.exe',
    ];

    try {
      final support = await getApplicationSupportDirectory();
      candidates.add(p.join(support.path, 'bin', 'TorrServer-windows-amd64.exe'));
    } catch (_) {}

    for (final c in candidates) {
      if (File(c).existsSync()) {
        _resolvedBinaryPath = c;
        return c;
      }
    }
    _resolvedBinaryPath = null;
    return null;
  }

  Future<String> downloadOfficialBinary({
    void Function(double progress)? onProgress,
  }) async {
    await ProxyHttpClient.refreshSystemProxyIfNeeded();
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 15),
    );
    try {
      final relResp = await client
          .get(
            Uri.parse(
              'https://api.github.com/repos/YouROK/TorrServer/releases/latest',
            ),
            headers: const {'User-Agent': 'PrivateAnimeTerminal/2.1'},
          )
          .timeout(const Duration(seconds: 15));
      if (relResp.statusCode != 200) {
        throw HttpException('获取 TorrServer Release 失败: HTTP ${relResp.statusCode}');
      }
      final relJson = jsonDecode(relResp.body) as Map<String, dynamic>;
      final assets = (relJson['assets'] as List?) ?? const [];
      String? downloadUrl;
      int expectedSize = 0;
      for (final a in assets) {
        if (a is Map<String, dynamic> &&
            a['name'] == 'TorrServer-windows-amd64.exe') {
          downloadUrl = a['browser_download_url'] as String?;
          expectedSize = a['size'] as int? ?? 0;
          break;
        }
      }
      if (downloadUrl == null) {
        throw StateError('未在官方 Release 中找到 TorrServer-windows-amd64.exe');
      }

      final support = await getApplicationSupportDirectory();
      final binDir = Directory(p.join(support.path, 'bin'));
      if (!binDir.existsSync()) await binDir.create(recursive: true);
      final targetFile =
          File(p.join(binDir.path, 'TorrServer-windows-amd64.exe'));
      final tempFile = File('${targetFile.path}.downloading');

      final dartHttp = ProxyHttpClient.createDartHttpClient(
        connectionTimeout: const Duration(seconds: 20),
      );
      try {
        final req = await dartHttp.getUrl(Uri.parse(downloadUrl));
        req.headers.set('User-Agent', 'PrivateAnimeTerminal/2.1');
        final resp = await req.close();
        if (resp.statusCode != 200) {
          throw HttpException('下载 TorrServer 失败: HTTP ${resp.statusCode}');
        }
        final total = resp.contentLength > 0 ? resp.contentLength : expectedSize;
        int received = 0;
        final sink = tempFile.openWrite();
        await for (final chunk in resp) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0 && onProgress != null) {
            onProgress((received / total).clamp(0.0, 1.0));
          }
        }
        await sink.flush();
        await sink.close();
      } finally {
        dartHttp.close();
      }

      if (targetFile.existsSync()) await targetFile.delete();
      await tempFile.rename(targetFile.path);
      _resolvedBinaryPath = targetFile.path;
      return targetFile.path;
    } finally {
      client.close();
    }
  }

  /// 启动仅绑定 127.0.0.1 的本机 TorrServer 子进程
  Future<int> ensureStarted({
    required double cacheLimitGb,
    void Function(String status)? onStatus,
  }) async {
    if (isRunning) return _boundPort!;

    onStatus?.call('正在检测本机 TorrServer 引擎...');
    final bin = await detectBinary();
    if (bin == null) {
      throw StateError('本机未检测到 TorrServer，请先在「我」页面点击一键下载或指定路径');
    }

    final port = await _findFreeLoopbackPort(preferred: 18090);
    await cacheManager.ensureSubDirs();
    final cfgDir =
        Directory(p.join(cacheManager.streamCacheDir.path, 'ts_cfg'));
    final bufDir =
        Directory(p.join(cacheManager.streamCacheDir.path, 'ts_buf'));
    if (!cfgDir.existsSync()) await cfgDir.create(recursive: true);
    if (!bufDir.existsSync()) await bufDir.create(recursive: true);

    final clampedBytes =
        (cacheLimitGb.clamp(2.0, 5.0) * 1024 * 1024 * 1024).round();
    final ramCacheBytes = 96 * 1024 * 1024;
    final settingsJson = {
      'CacheSize': ramCacheBytes,
      'ReaderReadAHead': 95,
      'PreloadCache': 30,
      'UseDisk': true,
      'TorrentsSavePath': bufDir.path,
      'RemoveCacheOnDrop': true,
      'ForceEncrypt': false,
      'RetrackersMode': 1,
      'TorrentDisconnectTimeout': 30,
      'EnableDebug': false,
      'EnableDLNA': false,
      'EnableRutorSearch': false,
      'EnableIPv6': false,
      'DisableTCP': false,
      'DisableUTP': false,
      'DisableUPNP': true,
      'DisableDHT': false,
      'DisablePEX': false,
      'DisableUpload': false,
      'DownloadRateLimit': 0,
      'UploadRateLimit': 512,
      'ConnectionsLimit': 30,
      'MaxDiskCacheBytes': clampedBytes,
    };
    await File(p.join(cfgDir.path, 'settings.json'))
        .writeAsString(jsonEncode(settingsJson), flush: true);

    onStatus?.call('正在启动 127.0.0.1:$port 本机流式引擎（P2P 强制直连）...');
    final args = <String>[
      '--ip',
      '127.0.0.1',
      '--port',
      port.toString(),
      '--path',
      cfgDir.path,
      '--rdb',
      '--maxsize',
      clampedBytes.toString(),
    ];

    // 严守 V3.2 网络分流红线：TorrServer 的 P2P 拉流与 127.0.0.1 通信强制直连，
    // 显式清空子进程的 HTTP_PROXY / HTTPS_PROXY / ALL_PROXY，避免代理软件阻断 BT 流量导致 0 KB/s！
    final directEnv = Map<String, String>.from(Platform.environment);
    for (final key in const [
      'HTTP_PROXY',
      'HTTPS_PROXY',
      'ALL_PROXY',
      'http_proxy',
      'https_proxy',
      'all_proxy',
    ]) {
      directEnv.remove(key);
    }
    directEnv['NO_PROXY'] = '*';

    final proc = await Process.start(
      bin,
      args,
      runInShell: false,
      includeParentEnvironment: false,
      environment: directEnv,
    );
    _process = proc;
    _boundPort = port;

    proc.stdout.drain<void>().catchError((_) {});
    proc.stderr.drain<void>().catchError((_) {});
    proc.exitCode.then((_) {
      if (_process?.pid == proc.pid) {
        _process = null;
        _boundPort = null;
      }
    });

    final ready = await _waitForLoopbackPort(port);
    if (!ready) {
      await stopCleanly();
      throw StateError('本机 TorrServer (127.0.0.1:$port) 启动超时，请检查杀毒拦截或端口占用');
    }
    return port;
  }

  /// 将磁力链或 .torrent URL 转为本机受控流媒体直链 (`http://127.0.0.1:<port>/stream/...`)
  Future<TorrServerStreamInfo> resolvePlayableStream({
    required String magnetOrTorrentLink,
    required double cacheLimitGb,
    String? title,
    int? targetEpisode,
    List<String>? extraTrackers,
    void Function(String status)? onStatus,
  }) async {
    final port = await ensureStarted(
      cacheLimitGb: cacheLimitGb,
      onStatus: onStatus,
    );

    final trackers = (extraTrackers != null && extraTrackers.isNotEmpty)
        ? extraTrackers
        : defaultPublicTrackers;

    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      String hash = '';

      // 优先策略：如果是 HTTP(S) 的 .torrent 链接，先通过统一代理客户端下载种子字节并上传至本机 /torrent/upload，
      // 这样既走本机代理不超时，又能 0.3 秒内直接获得完整 file_stats（不需苦等 DHT 元数据）！
      final trimmed = magnetOrTorrentLink.trim();
      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        onStatus?.call('正在下载种子元数据并导入 127.0.0.1:$port...');
        hash = await _tryUploadTorrentUrl(client, port, trimmed, title: title);
        // 若成功拿到 hash，再额外追加一份带高速公开 Tracker 的磁力信息以加速发现节点
        if (hash.isNotEmpty) {
          unawaited(_boostTorrentWithTrackers(client, port, hash, trackers, title: title));
        }
      }

      // 若为 magnet: 链接，或直传失败，则注入高速公开 Tracker 后 POST /torrents (action: add)
      if (hash.isEmpty) {
        final enriched = enrichMagnetWithTrackers(trimmed, trackers: trackers);
        onStatus?.call('正在注入 ${trackers.length} 条高速 Tracker 并添加磁力任务...');
        final addUri = Uri.parse('http://127.0.0.1:$port/torrents');
        TempCacheManager.assertSafeLoopbackEndpoint(addUri);
        final resp = await client
            .post(
              addUri,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({
                'action': 'add',
                'link': enriched,
                'title': title ?? 'Anime Stream',
                'save_to_db': false,
              }),
            )
            .timeout(const Duration(seconds: 18));

        if (resp.statusCode != 200) {
          throw HttpException('TorrServer 添加任务失败: HTTP ${resp.statusCode} ${resp.body}');
        }
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        hash = (data['hash'] as String? ?? '').trim();
      }

      if (hash.isEmpty) {
        throw StateError('TorrServer 未返回有效种子 Hash，请尝试切换其他发布组源');
      }

      // 轮询等待解析出视频文件索引（最多 15 秒，给磁力链充足的 DHT 元数据解析时间）
      onStatus?.call('已连接种子 ($hash)，正在解析正片视频索引...');
      final fileStats = await _pollFileStats(
        client,
        port,
        hash,
        onStatus: onStatus,
      );

      final videoFiles = extractVideoFiles(fileStats);
      final picked = selectBestMainVideoFile(
        fileStats,
        targetEpisode: targetEpisode,
      );

      final chosenIndex = picked?.id ?? 1;
      final chosenName = picked?.fileName ?? 'episode.mkv';
      final chosenLen = picked?.length ?? 0;

      final safeFileName = Uri.encodeComponent(chosenName);
      final encodedHash = Uri.encodeQueryComponent(hash);
      final streamUri = Uri.parse(
        'http://127.0.0.1:$port/stream/$safeFileName?link=$encodedHash&index=$chosenIndex&play',
      );
      TempCacheManager.assertSafeLoopbackEndpoint(streamUri);

      onStatus?.call(
        '已锁定正片「$chosenName」，正在移交 MPV (RTX 4060) 缓冲起播...',
      );

      return TorrServerStreamInfo(
        hash: hash,
        streamUrl: streamUri.toString(),
        fileName: chosenName,
        fileIndex: chosenIndex,
        fileSizeBytes: chosenLen,
        boundPort: port,
        videoFiles: videoFiles,
      );
    } finally {
      client.close();
    }
  }

  /// 从 TorrServer file_stats 中提取正片视频文件清单（过滤 <25MB 宣传/NCOP/NCED 小文件）
  static List<TorrServerVideoFile> extractVideoFiles(
    List<Map<String, dynamic>> fileStats,
  ) {
    if (fileStats.isEmpty) return const [];
    const videoExts = ['.mkv', '.mp4', '.webm', '.m2ts', '.ts', '.mov'];
    final allVideos = fileStats.where((f) {
      final path = (f['path'] as String? ?? '').toLowerCase();
      return videoExts.any(path.endsWith);
    }).toList();
    if (allVideos.isEmpty) return const [];

    const minFeatureBytes = 25 * 1024 * 1024;
    final features = allVideos
        .where((f) => ((f['length'] as num?)?.toInt() ?? 0) >= minFeatureBytes)
        .toList();
    final pool = features.isNotEmpty ? features : allVideos;

    return pool.map((v) {
      final name = p.basename(v['path'] as String? ?? 'episode.mkv');
      return TorrServerVideoFile(
        id: (v['id'] as num?)?.toInt() ?? 1,
        fileName: name,
        length: (v['length'] as num?)?.toInt() ?? 0,
        episodeNumber: _parseEpisodeFromFileName(name),
      );
    }).toList();
  }

  /// 在已加载的多集/合集种子内直接秒切到目标集数的 file_id 流地址（无需重新检索或 drop 种子）
  static TorrServerStreamInfo? buildStreamForEpisodeInActiveTorrent(
    TorrServerStreamInfo activeInfo,
    int targetEpisode,
  ) {
    if (activeInfo.videoFiles.isEmpty) return null;
    if (activeInfo.videoFiles.length == 1 &&
        activeInfo.videoFiles.first.episodeNumber != targetEpisode) {
      return null;
    }

    final fakeStats = activeInfo.videoFiles
        .map((f) => <String, dynamic>{
              'id': f.id,
              'path': f.fileName,
              'length': f.length,
            })
        .toList();
    final picked = selectBestMainVideoFile(
      fakeStats,
      targetEpisode: targetEpisode,
      strictMatch: true,
    );
    if (picked == null) return null;

    final safeFileName = Uri.encodeComponent(picked.fileName);
    final encodedHash = Uri.encodeQueryComponent(activeInfo.hash);
    final streamUri = Uri.parse(
      'http://127.0.0.1:${activeInfo.boundPort}/stream/$safeFileName?link=$encodedHash&index=${picked.id}&play',
    );
    TempCacheManager.assertSafeLoopbackEndpoint(streamUri);

    return TorrServerStreamInfo(
      hash: activeInfo.hash,
      streamUrl: streamUri.toString(),
      fileName: picked.fileName,
      fileIndex: picked.id,
      fileSizeBytes: picked.length,
      boundPort: activeInfo.boundPort,
      videoFiles: activeInfo.videoFiles,
    );
  }

  /// 智能选取正片视频文件：自动跳过 .txt / .jpg / 广告宣传小文件 (<25MB)，支持补零与非补零集数匹配
  static ({int id, String fileName, int length})? selectBestMainVideoFile(
    List<Map<String, dynamic>> fileStats, {
    int? targetEpisode,
    bool strictMatch = false,
  }) {
    if (fileStats.isEmpty) return null;

    const videoExts = ['.mkv', '.mp4', '.webm', '.m2ts', '.ts', '.mov'];
    final allVideos = fileStats.where((f) {
      final path = (f['path'] as String? ?? '').toLowerCase();
      return videoExts.any(path.endsWith);
    }).toList();

    if (allVideos.isEmpty) return null;

    // 过滤掉小于 25MB 的广告/NCOP/NCED/预览小文件（除非全部视频都小于 25MB）
    const minFeatureBytes = 25 * 1024 * 1024;
    final features = allVideos
        .where((f) => ((f['length'] as num?)?.toInt() ?? 0) >= minFeatureBytes)
        .toList();
    final pool = features.isNotEmpty ? features : allVideos;

    Map<String, dynamic>? chosen;
    if (targetEpisode != null) {
      final exactMatches = pool.where((v) {
        final name = p.basename(v['path'] as String? ?? '');
        return _fileNameMatchesEpisode(name, targetEpisode);
      }).toList();
      if (exactMatches.isNotEmpty) {
        exactMatches.sort(
          (a, b) => ((b['length'] as num?)?.toInt() ?? 0)
              .compareTo((a['length'] as num?)?.toInt() ?? 0),
        );
        chosen = exactMatches.first;
      } else if (strictMatch) {
        return null;
      }
    }

    if (chosen == null) {
      if (strictMatch) return null;
      // 未匹配到特定集数时，自动选取体积最大的 .mkv/.mp4 正片文件
      pool.sort(
        (a, b) => ((b['length'] as num?)?.toInt() ?? 0)
            .compareTo((a['length'] as num?)?.toInt() ?? 0),
      );
      chosen = pool.first;
    }

    return (
      id: (chosen['id'] as num?)?.toInt() ?? 1,
      fileName: p.basename(chosen['path'] as String? ?? 'episode.mkv'),
      length: (chosen['length'] as num?)?.toInt() ?? 0,
    );
  }

  static bool _fileNameMatchesEpisode(String name, int episode) {
    final cleaned =
        MagnetSourceResolver.stripTechnicalSpecsForEpisodeParsing(name);
    final epNum = episode.toString();
    final ep2 = epNum.padLeft(2, '0');
    final alt = epNum == ep2 ? ep2 : '(?:$ep2|$epNum)';
    final patterns = [
      RegExp('S\\d{1,2}E$alt(?!\\d)', caseSensitive: false),
      RegExp('(?:^|[^A-Za-z0-9])EP?\\.?\\s*$alt(?!\\d)', caseSensitive: false),
      RegExp('第\\s*$alt\\s*[集话話]'),
      RegExp(
        '(?:^|[\\[\\s_\\-【\\(])$alt(?:v\\d)?(?:\\s*END)?(?=[\\]\\s_\\-\\.】\\)集话話]|\$)',
        caseSensitive: false,
      ),
    ];
    return patterns.any((reg) => reg.hasMatch(cleaned));
  }

  static int? _parseEpisodeFromFileName(String name) {
    final cleaned =
        MagnetSourceResolver.stripTechnicalSpecsForEpisodeParsing(name);
    final patterns = [
      RegExp(r'S\d{1,2}E(\d{1,3})(?!\d)', caseSensitive: false),
      RegExp(r'(?:^|[^A-Za-z0-9])EP?\.?\s*(\d{1,3})(?!\d)', caseSensitive: false),
      RegExp(r'第\s*(\d{1,3})\s*[集话話]'),
      RegExp(r'[\[\s_\-【](\d{2,3})(?:v\d)?(?:\s*END)?[\]\s_\-\.】集话話]',
          caseSensitive: false),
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

  /// 向已添加的种子补充注入公开高速 Tracker，加快 P2P 发现速度
  Future<void> _boostTorrentWithTrackers(
    http.Client client,
    int port,
    String hash,
    List<String> trackers, {
    String? title,
  }) async {
    try {
      final magnet = enrichMagnetWithTrackers(
        'magnet:?xt=urn:btih:$hash',
        trackers: trackers,
      );
      final addUri = Uri.parse('http://127.0.0.1:$port/torrents');
      TempCacheManager.assertSafeLoopbackEndpoint(addUri);
      await client
          .post(
            addUri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'action': 'add',
              'link': magnet,
              'title': title ?? 'Anime Stream',
              'save_to_db': false,
            }),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  Future<String> _tryUploadTorrentUrl(
    http.Client client,
    int port,
    String torrentUrl, {
    String? title,
  }) async {
    try {
      final dlResp = await client
          .get(
            Uri.parse(torrentUrl),
            headers: const {'User-Agent': 'PrivateAnimeTerminal/2.1'},
          )
          .timeout(const Duration(seconds: 12));
      if (dlResp.statusCode != 200 || dlResp.bodyBytes.isEmpty) return '';

      final uploadUri = Uri.parse('http://127.0.0.1:$port/torrent/upload');
      TempCacheManager.assertSafeLoopbackEndpoint(uploadUri);

      final req = http.MultipartRequest('POST', uploadUri)
        ..fields['save'] = 'false'
        ..fields['title'] = title ?? 'Anime Stream'
        ..files.add(
          http.MultipartFile.fromBytes(
            'file',
            dlResp.bodyBytes,
            filename: 'source.torrent',
          ),
        );
      final streamed = await client.send(req).timeout(const Duration(seconds: 12));
      final body = await streamed.stream.bytesToString();
      if (streamed.statusCode == 200) {
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        return (decoded['hash'] as String? ?? '').trim();
      }
    } catch (_) {}
    return '';
  }

  Future<List<Map<String, dynamic>>> _pollFileStats(
    http.Client client,
    int port,
    String hash, {
    void Function(String status)? onStatus,
  }) async {
    final uri = Uri.parse('http://127.0.0.1:$port/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    for (int i = 0; i < 20; i++) {
      try {
        final r = await client
            .post(
              uri,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({'action': 'get', 'hash': hash}),
            )
            .timeout(const Duration(seconds: 4));
        if (r.statusCode == 200) {
          final map = jsonDecode(r.body) as Map<String, dynamic>;
          final stats = (map['file_stats'] as List?) ?? const [];
          final peers = map['total_peers'] ?? 0;
          if (stats.isNotEmpty) {
            return stats.whereType<Map<String, dynamic>>().toList();
          }
          if (i % 3 == 1) {
            onStatus?.call('正在等待种子元数据解析（发现 $peers 个节点）...');
          }
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 700));
    }
    return const [];
  }

  Future<TorrServerLiveStats?> fetchLiveStats(String hash) async {
    if (!isRunning || hash.isEmpty) return null;
    final uri = Uri.parse('http://127.0.0.1:$_boundPort/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 3),
    );
    try {
      final resp = await client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'action': 'get', 'hash': hash}),
          )
          .timeout(const Duration(seconds: 3));
      if (resp.statusCode != 200) return null;
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      return TorrServerLiveStats(
        downloadSpeedBytesPerSec:
            (data['download_speed'] as num?)?.toDouble() ?? 0.0,
        activePeers: data['active_peers'] as int? ?? 0,
        totalPeers: data['total_peers'] as int? ?? 0,
        preloadBytes: data['preloaded_bytes'] as int? ?? 0,
        statString: data['stat_string'] as String? ?? '缓冲中',
      );
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> dropTorrent(String hash) async {
    if (!isRunning || hash.isEmpty) return;
    final uri = Uri.parse('http://127.0.0.1:$_boundPort/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 3),
    );
    try {
      await client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'action': 'drop', 'hash': hash}),
          )
          .timeout(const Duration(seconds: 3));
    } catch (_) {
    } finally {
      client.close();
    }
  }

  Future<void> stopCleanly() async {
    final proc = _process;
    _process = null;
    _boundPort = null;
    if (proc != null) {
      try {
        proc.kill(ProcessSignal.sigterm);
        await proc.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () {
            proc.kill(ProcessSignal.sigkill);
            return -1;
          },
        );
      } catch (_) {}
    }
  }

  Future<int> _findFreeLoopbackPort({required int preferred}) async {
    try {
      final sock =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, preferred);
      final port = sock.port;
      await sock.close();
      return port;
    } catch (_) {
      final sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = sock.port;
      await sock.close();
      return port;
    }
  }

  Future<bool> _waitForLoopbackPort(int port) async {
    for (int i = 0; i < 32; i++) {
      try {
        final s = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
          timeout: const Duration(milliseconds: 250),
        );
        s.destroy();
        return true;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 250));
      }
    }
    return false;
  }
}
