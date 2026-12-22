import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';

class TorrServerStreamInfo {
  final String hash;
  final String streamUrl;
  final String fileName;
  final int fileIndex;

  const TorrServerStreamInfo({
    required this.hash,
    required this.streamUrl,
    required this.fileName,
    required this.fileIndex,
  });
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

/// 受控本机 TorrServer 边下边播引擎管理器：
/// - 严格强制仅监听 127.0.0.1（绝不监听 0.0.0.0 或对外暴露）
/// - 临时缓存严格限制在 TempCacheManager 目录下（2–5 GB 配额，退出自动清理）
/// - 精确跟踪本实例启动的单一子进程 PID，退出时只杀自己的 PID（严禁按进程名批量杀进程）
class TorrServerManager {
  TorrServerManager({required this.cacheManager});

  final TempCacheManager cacheManager;

  Process? _process;
  int? _boundPort;
  String? _resolvedBinaryPath;
  String? _customBinaryPath;

  bool get isRunning => _process != null && _boundPort != null;
  int? get runningPid => _process?.pid;
  int? get boundPort => _boundPort;
  String? get resolvedBinaryPath => _resolvedBinaryPath;

  void setCustomBinaryPath(String? path) {
    _customBinaryPath = (path != null && path.trim().isNotEmpty) ? path.trim() : null;
  }

  /// 检测本机可用 TorrServer 二进制位置（优先用户自定义路径，其次工程/运行目录 bin/，其次 AppSupport/bin/）
  Future<String?> detectBinary() async {
    final candidates = <String>[
      ?_customBinaryPath,
      p.join(p.dirname(Platform.resolvedExecutable), 'bin', 'TorrServer-windows-amd64.exe'),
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

  /// 一键从官方 YouROK/TorrServer GitHub Release 下载 Windows x64 二进制到应用目录
  Future<String> downloadOfficialBinary({
    void Function(double progress)? onProgress,
  }) async {
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 15),
    );
    try {
      final relResp = await client
          .get(
            Uri.parse(
              'https://api.github.com/repos/YouROK/TorrServer/releases/latest',
            ),
            headers: const {'User-Agent': 'PrivateAnimeTerminal/2.0'},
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
      final targetFile = File(p.join(binDir.path, 'TorrServer-windows-amd64.exe'));
      final tempFile = File('${targetFile.path}.downloading');

      final dartHttp = ProxyHttpClient.createDartHttpClient(
        connectionTimeout: const Duration(seconds: 20),
      );
      try {
        final req = await dartHttp.getUrl(Uri.parse(downloadUrl));
        req.headers.set('User-Agent', 'PrivateAnimeTerminal/2.0');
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

  /// 启动仅绑定 127.0.0.1 的本机 TorrServer 子进程，并锁定缓存上限在 2–5 GB 范围内
  Future<int> ensureStarted({required double cacheLimitGb}) async {
    if (isRunning) return _boundPort!;

    final bin = await detectBinary();
    if (bin == null) {
      throw StateError('本机未检测到 TorrServer，请先在「我」页面点击一键下载或指定路径');
    }

    final port = await _findFreeLoopbackPort(preferred: 18090);
    await cacheManager.ensureSubDirs();
    final cfgDir = Directory(p.join(cacheManager.streamCacheDir.path, 'ts_cfg'));
    final bufDir = Directory(p.join(cacheManager.streamCacheDir.path, 'ts_buf'));
    if (!cfgDir.existsSync()) await cfgDir.create(recursive: true);
    if (!bufDir.existsSync()) await bufDir.create(recursive: true);

    // 锁定 TorrServer 临时缓存上限（受控 64MB RAM 预读 + 磁盘临时缓存，断流自动释放）
    final clampedBytes =
        (cacheLimitGb.clamp(2.0, 5.0) * 1024 * 1024 * 1024).round();
    final ramCacheBytes = 96 * 1024 * 1024; // 96MB 流畅边下边播，不吃光 16GB 内存
    final settingsJson = {
      'CacheSize': ramCacheBytes,
      'ReaderReadAHead': 95,
      'PreloadCache': 35,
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
      'UploadRateLimit': 512, // 温和限速保护家用带宽
      'ConnectionsLimit': 25,
      'MaxDiskCacheBytes': clampedBytes,
    };
    await File(p.join(cfgDir.path, 'settings.json'))
        .writeAsString(jsonEncode(settingsJson), flush: true);

    // 严格安全参数：--ip 127.0.0.1（仅环回地址） + --port <port> + --path <cfgDir> + --rdb（只读不囤库）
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
    final proc = await Process.start(
      bin,
      args,
      runInShell: false,
    );

    _process = proc;
    _boundPort = port;

    // 消费输出流防止缓冲区阻塞
    proc.stdout.drain<void>().catchError((_) {});
    proc.stderr.drain<void>().catchError((_) {});
    proc.exitCode.then((_) {
      if (_process?.pid == proc.pid) {
        _process = null;
        _boundPort = null;
      }
    });

    // 等待本地环回 HTTP 端口就绪（最多 8 秒）
    final ready = await _waitForLoopbackPort(port);
    if (!ready) {
      await stopCleanly();
      throw StateError('本机 TorrServer 启动超时，请检查端口或可执行文件权限');
    }
    return port;
  }

  /// 将磁力链接或 .torrent URL 转为本机受控流媒体直链 (`http://127.0.0.1:<port>/stream/...`)
  Future<TorrServerStreamInfo> resolvePlayableStream({
    required String magnetOrTorrentLink,
    required double cacheLimitGb,
    String? title,
    int? targetEpisode,
  }) async {
    final port = await ensureStarted(cacheLimitGb: cacheLimitGb);
    final addUri = Uri.parse('http://127.0.0.1:$port/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(addUri);

    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      final resp = await client
          .post(
            addUri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'action': 'add',
              'link': magnetOrTorrentLink,
              'title': title ?? 'Anime Stream',
              'save_to_db': false,
            }),
          )
          .timeout(const Duration(seconds: 18));

      if (resp.statusCode != 200) {
        throw HttpException('TorrServer 添加种子失败: HTTP ${resp.statusCode}');
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final hash = (data['hash'] as String? ?? '').trim();
      if (hash.isEmpty) {
        throw StateError('TorrServer 未返回有效种子 Hash');
      }

      // 等待元数据解析以选取正确视频文件索引（适配单集与合集）
      int chosenIndex = 1;
      String chosenName = 'video.mkv';
      final fileStats = await _pollFileStats(client, port, hash);
      if (fileStats.isNotEmpty) {
        final videos = fileStats.where((f) {
          final path = (f['path'] as String? ?? '').toLowerCase();
          return path.endsWith('.mkv') ||
              path.endsWith('.mp4') ||
              path.endsWith('.webm') ||
              path.endsWith('.m2ts');
        }).toList();

        if (videos.isNotEmpty) {
          Map<String, dynamic> picked = videos.first;
          if (targetEpisode != null) {
            final epStr = targetEpisode.toString().padLeft(2, '0');
            final exact = videos.where((v) {
              final nm = (v['path'] as String? ?? '');
              return nm.contains('[$epStr]') ||
                  nm.contains(' $epStr ') ||
                  nm.contains('E$epStr') ||
                  nm.contains('EP$epStr') ||
                  nm.contains('第$epStr');
            }).firstOrNull;
            if (exact != null) picked = exact;
          }
          chosenIndex = (picked['id'] as int?) ?? 1;
          chosenName = p.basename(picked['path'] as String? ?? 'video.mkv');
        }
      }

      final safeFileName = Uri.encodeComponent(chosenName);
      final streamUri = Uri.parse(
        'http://127.0.0.1:$port/stream/$safeFileName?link=$hash&index=$chosenIndex&play',
      );
      TempCacheManager.assertSafeLoopbackEndpoint(streamUri);

      return TorrServerStreamInfo(
        hash: hash,
        streamUrl: streamUri.toString(),
        fileName: chosenName,
        fileIndex: chosenIndex,
      );
    } finally {
      client.close();
    }
  }

  Future<List<Map<String, dynamic>>> _pollFileStats(
    dynamic client,
    int port,
    String hash,
  ) async {
    final uri = Uri.parse('http://127.0.0.1:$port/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    for (int i = 0; i < 6; i++) {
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
          if (stats.isNotEmpty) {
            return stats.whereType<Map<String, dynamic>>().toList();
          }
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 500));
    }
    return const [];
  }

  /// 查询当前流式缓冲速度与节点数（仅调用安全只读状态接口）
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

  /// 停止并丢弃某条活动种子（释放缓冲内存/磁盘）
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

  /// 仅精确结束本实例启动的单一子进程 PID（严禁按进程名批量杀进程）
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
