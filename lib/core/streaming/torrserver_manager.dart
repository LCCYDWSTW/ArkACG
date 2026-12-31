import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';
import '../platform/platform_bridge.dart';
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

class TorrServerStreamException implements Exception {
  const TorrServerStreamException({
    required this.stage,
    required this.message,
    this.peersFound = 0,
    this.diagnosticLog = '',
  });

  /// 'connect' | 'metadata' | 'file_select' | 'stream'
  final String stage;
  final String message;
  final int peersFound;
  final String diagnosticLog;

  @override
  String toString() => message;
}

/// V4.3.5 本地 TorrServer 流探活与诊断结果
class TorrServerStreamProbeResult {
  const TorrServerStreamProbeResult({
    required this.ok,
    required this.streamUrl,
    required this.hash,
    required this.fileIndex,
    required this.fileName,
    this.httpStatusCode,
    this.bytesReceived = 0,
    this.elapsedMs = 0,
    this.activePeers = 0,
    this.totalPeers = 0,
    this.downloadSpeedBytesPerSec = 0,
    this.statString = '',
    this.reasonSummary = '',
    this.rawError = '',
  });

  final bool ok;
  final String streamUrl;
  final String hash;
  final int fileIndex;
  final String fileName;
  final int? httpStatusCode;
  final int bytesReceived;
  final int elapsedMs;
  final int activePeers;
  final int totalPeers;
  final double downloadSpeedBytesPerSec;
  final String statString;
  final String reasonSummary;
  final String rawError;

  String get formattedSpeed {
    if (downloadSpeedBytesPerSec >= 1024 * 1024) {
      return '${(downloadSpeedBytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (downloadSpeedBytesPerSec >= 1024) {
      return '${(downloadSpeedBytesPerSec / 1024).toStringAsFixed(0)} KB/s';
    }
    return '0 KB/s';
  }

  String formatDiagnosticReport({
    required bool torrServerRunning,
    int? boundPort,
    int? pid,
    int? cacheSizeBytes,
    String? mpvRawError,
  }) {
    final buf = StringBuffer()
      ..writeln('=== ArkACG BT 本地流诊断日志 ===')
      ..writeln('时间: ${DateTime.now().toIso8601String()}')
      ..writeln(
        'TorrServer: ${torrServerRunning ? "运行中 (127.0.0.1:${boundPort ?? '?'} PID ${pid ?? '?'})" : "未运行"}',
      )
      ..writeln(
        'CacheSize: ${cacheSizeBytes ?? TorrServerManager.defaultRamCacheBytes} bytes (${((cacheSizeBytes ?? TorrServerManager.defaultRamCacheBytes) / (1024 * 1024)).round()} MB)',
      )
      ..writeln('Hash: ${hash.isEmpty ? "(空)" : hash}')
      ..writeln('File: #$fileIndex · $fileName')
      ..writeln('Peers: 活跃 $activePeers / 总计 $totalPeers · 速率 $formattedSpeed · 状态 $statString')
      ..writeln(
        'Stream Probe: HTTP ${httpStatusCode ?? "无响应"} · 读取 $bytesReceived bytes · 耗时 ${elapsedMs}ms',
      )
      ..writeln('Stream URL: $streamUrl');
    if (reasonSummary.isNotEmpty) {
      buf.writeln('诊断结论: $reasonSummary');
    }
    if (rawError.isNotEmpty) {
      buf.writeln('探活异常: $rawError');
    }
    if (mpvRawError != null && mpvRawError.trim().isNotEmpty) {
      buf.writeln('MPV 原始错误: ${mpvRawError.trim()}');
    }
    return buf.toString().trim();
  }
}

/// 受控本机 TorrServer 边下边播引擎管理器（V4.3 全面提速与稳定性重构）：
/// - 严格仅监听 127.0.0.1，所有本机 API 调用均走绝对 DIRECT 环回客户端，彻底绕过系统/自定义代理
/// - 启动后自动通过 POST /settings 下发桌面端大内存优化配置（UseDisk: false, CacheSize: 128MB, ReadAHead: 95, Preload: 40, ConnectionsLimit: 100）
/// - 优先直传 .torrent 种子元数据 + 自动注入活跃公共 Tracker 池，大幅缩短冷启动找节点时间
/// - 严谨「连接节点 → 解析文件列表 → 过滤 <50MB 杂项精准锁定集数 → 缓冲首帧」流水线，绝不向 MPV 塞入未就绪流地址
/// - 切集/换组/退出立即 drop + rem 卸载旧任务，杜绝后台抢占带宽与连接槽位
class TorrServerManager {
  TorrServerManager({required this.cacheManager});

  final TempCacheManager cacheManager;

  /// V4.3 精选高速活跃公共 BT Tracker 池（覆盖动漫圈与全球 UDP/HTTP Tracker）
  static const List<String> defaultPublicTrackers = [
    'http://open.acgtracker.com:1096/announce',
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://exodus.desync.com:6969/announce',
    'udp://open.stealth.si:80/announce',
    'udp://open.demonii.com:1337/announce',
    'udp://tracker.moeking.me:6969/announce',
    'udp://explodie.org:6969/announce',
    'http://t.nyaatracker.com:80/announce',
    'http://tracker.mywaifu.best:6969/announce',
    'https://tracker.tamersunion.org:443/announce',
    'udp://tracker.dler.org:6969/announce',
    'udp://tracker.tiny-vps.com:6969/announce',
    'udp://opentracker.i2p.rocks:6969/announce',
  ];

  /// V4.3.5 桌面端默认内存缓存字节数（严格使用字节数：64 MiB = 67108864 字节）
  static const int defaultRamCacheBytes = 64 * 1024 * 1024;

  /// V4.3.5 桌面端大内存高性能 TorrServer /settings 参数构造器（严格字节单位 + 低起播阻塞阈值）：
  /// - CacheSize: 64 MiB (67108864 bytes) — 严格字节数
  /// - PreloadCache: 15 (约 9.6 MB 起播预读，避免冷种死憋几十 MB 导致 MPV 30s 超时)
  /// - ReaderReadAHead: 90
  /// - DefaultTrackers: 注入高速公共 Tracker 池，避免上传后并发 add 竞态
  static Map<String, dynamic> buildDesktopOptimalSettings({
    double cacheLimitGb = 4.0,
    List<String>? trackers,
  }) {
    final ramCacheBytes =
        (cacheLimitGb >= 3.0 ? 64 : 48) * 1024 * 1024;
    final trackerList = (trackers != null && trackers.isNotEmpty)
        ? trackers
        : defaultPublicTrackers;
    return {
      'CacheSize': ramCacheBytes,
      'ReaderReadAHead': 90,
      'PreloadCache': 15,
      'UseDisk': false,
      'RemoveCacheOnDrop': true,
      'ResponsiveMode': true,
      'ForceEncrypt': false,
      'RetrackersMode': 1,
      'DefaultTrackers': trackerList.join('\n'),
      'TorrentDisconnectTimeout': 15,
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
      'ConnectionsLimit': 100,
    };
  }

  /// V4.3.5 校验 .torrent 原始字节是否为合法 Bencode 字典（必须以 ASCII 'd' = 0x64 开头，拒绝 HTML 报错页）
  static bool isValidBencodeTorrentBytes(List<int> bytes) {
    return bytes.length >= 16 && bytes.first == 0x64;
  }

  /// V4.3.5 决定 .torrent 下载失败/超时后应回退的磁力链（严禁把外站 .torrent URL 直接交给无代理 TorrServer）
  static String? resolveMagnetFallback({
    required String magnetOrTorrentLink,
    String? infoHash,
    String? title,
    List<String>? trackers,
  }) {
    final trimmed = magnetOrTorrentLink.trim();
    if (trimmed.toLowerCase().startsWith('magnet:?')) {
      return enrichMagnetWithTrackers(trimmed, trackers: trackers);
    }
    final hash = (infoHash != null && infoHash.trim().isNotEmpty)
        ? infoHash.trim().toLowerCase()
        : MagnetSourceResolver.extractCanonicalInfoHash(trimmed);
    if (hash.isNotEmpty) {
      final dn = (title != null && title.trim().isNotEmpty)
          ? '&dn=${Uri.encodeQueryComponent(title.trim())}'
          : '';
      return enrichMagnetWithTrackers(
        'magnet:?xt=urn:btih:$hash$dn',
        trackers: trackers,
      );
    }
    return null;
  }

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
  bool _usingExternalLoopback = false;
  String? _resolvedBinaryPath;
  String? _customBinaryPath;

  bool get isRunning =>
      (_process != null || _usingExternalLoopback) && _boundPort != null;
  int? get runningPid => _process?.pid;
  int? get boundPort => _boundPort;
  bool get isUsingExternalLoopback => _usingExternalLoopback;
  String? get resolvedBinaryPath => _resolvedBinaryPath;

  void setCustomBinaryPath(String? path) {
    _customBinaryPath =
        (path != null && path.trim().isNotEmpty) ? path.trim() : null;
  }

  Future<String?> detectBinary() async {
    if (Platform.isAndroid) {
      final nativeDir = await PlatformBridge.getAndroidNativeLibraryDir();
      if (nativeDir != null) {
        final bundled = p.join(nativeDir, 'libtorrserver.so');
        if (File(bundled).existsSync()) {
          _resolvedBinaryPath = bundled;
          return bundled;
        }
      }
      if (_customBinaryPath != null && File(_customBinaryPath!).existsSync()) {
        _resolvedBinaryPath = _customBinaryPath;
        return _customBinaryPath;
      }
      _resolvedBinaryPath = null;
      return null;
    }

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
      // Android 端支持自动复用本机已启动的外部 TorrServe（仅限 127.0.0.1:8090 环回）
      if (Platform.isAndroid) {
        final extReady = await _waitForLoopbackPort(
          8090,
          maxWait: const Duration(seconds: 2),
        );
        if (extReady) {
          _usingExternalLoopback = true;
          _boundPort = 8090;
          onStatus?.call('已连接手机本机 TorrServe（127.0.0.1:8090）');
          return 8090;
        }
        throw StateError(
          '手机端暂未检测到本地 TorrServer：可安装 TorrServe 安卓版并后台运行（127.0.0.1:8090），或切到「在线」纯净源 / 点磁力链唤起外部下载器',
        );
      }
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
    final optimalSets = buildDesktopOptimalSettings(cacheLimitGb: cacheLimitGb);
    // V4.3.5 TorrServer MatriX.152 磁盘配置格式严格要求包裹在 "BitTorr" 根节点下；
    // 预写 settings.json 即在启动时 100% 生效，无需调用被安全策略隔离的 HTTP /settings 端点！
    final settingsJson = <String, dynamic>{
      'BitTorr': <String, dynamic>{
        ...optimalSets,
        'TorrentsSavePath': bufDir.path,
        'StoreSettingsInJson': true,
      },
    };
    await File(p.join(cfgDir.path, 'settings.json'))
        .writeAsString(jsonEncode(settingsJson), flush: true);

    onStatus?.call('连接节点：正在启动 127.0.0.1:$port 本机流式引擎（P2P 直连）...');
    // V4.3.5 移除 --rdb（Read-only DB 会导致 POST /settings 与 action:rem 全部被 TorrServer 静默拒绝！）
    // 独立隔离到临时缓存目录 cfgDir，兼顾可写配置与退出自动清理
    final args = <String>[
      '--ip',
      '127.0.0.1',
      '--port',
      port.toString(),
      '--path',
      cfgDir.path,
      '--maxsize',
      clampedBytes.toString(),
    ];

    // 严守网络分流红线：TorrServer 的 P2P 拉流与 127.0.0.1 通信强制直连，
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
      throw const TorrServerStreamException(
        stage: 'connect',
        message: '本机 TorrServer 启动超时，请检查杀毒软件拦截或端口占用',
      );
    }

    return port;
  }

  /// 将磁力链或 .torrent URL 转为本机受控流媒体直链 (`http://127.0.0.1:<port>/stream/...`)
  /// V4.3.5 严谨四阶段流水线：
  /// 1) 客户端代下 .torrent（4s 超时 + Bencode 校验）上传 `/torrent/upload`，失败自动无感回退 `magnet:`（绝不把外站 URL 丢给无代理 TorrServer）
  /// 2) 轮询 `file_stats` 等待目录就绪，按真实 1-based `file_id` 精准锁定正片
  /// 3) 执行轻量 Range 0-65535 流探活并输出显性诊断原因，绝不静默吞错
  Future<TorrServerStreamInfo> resolvePlayableStream({
    required String magnetOrTorrentLink,
    String? torrentDirectUrl,
    String? infoHash,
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

    // 严格分离：本机 127.0.0.1 API 永远走绝对 DIRECT 客户端；外网 .torrent 代下走 ProxyHttpClient
    final localClient = ProxyHttpClient.createLoopbackDirectClient(
      connectionTimeout: const Duration(seconds: 6),
    );
    try {
      String hash = '';
      List<Map<String, dynamic>> uploadFileStats = const [];

      // 优先策略：客户端通过 ProxyHttpClient 代下 .torrent（4s 硬超时 + Bencode 校验），再用 multipart 上传给本机 /torrent/upload
      final trimmed = magnetOrTorrentLink.trim();
      final preferredTorrentUrl = (torrentDirectUrl != null &&
              (torrentDirectUrl.startsWith('http://') ||
                  torrentDirectUrl.startsWith('https://')))
          ? torrentDirectUrl.trim()
          : ((trimmed.startsWith('http://') || trimmed.startsWith('https://'))
              ? trimmed
              : '');

      if (preferredTorrentUrl.isNotEmpty) {
        onStatus?.call('连接节点：客户端代下 .torrent 并直传 127.0.0.1:$port...');
        final uploaded = await _tryUploadTorrentUrl(
          localClient: localClient,
          port: port,
          torrentUrl: preferredTorrentUrl,
          title: title,
        );
        hash = uploaded.hash;
        uploadFileStats = uploaded.fileStats;
      }

      // 若无 .torrent 或客户端代下失败/超时（>4s），自动无感回退使用 magnet:（注入公共 Tracker 池）提交给 TorrServer
      if (hash.isEmpty) {
        final magnetFallback = resolveMagnetFallback(
          magnetOrTorrentLink: trimmed,
          infoHash: infoHash,
          title: title,
          trackers: trackers,
        );
        if (magnetFallback == null) {
          throw TorrServerStreamException(
            stage: 'connect',
            message: '客户端代下 .torrent 失败或超时（4s），且该源缺少磁力 Hash 无法回退，请切换其他字幕组',
            diagnosticLog:
                'torrentUrl=$preferredTorrentUrl\nlink=$trimmed\n网络模式=${ProxyHttpClient.describeNetworkMode()}',
          );
        }
        onStatus?.call('连接节点：已回退磁力链并注入 ${trackers.length} 条活跃 Tracker，寻找节点中...');
        final addUri = Uri.parse('http://127.0.0.1:$port/torrents');
        TempCacheManager.assertSafeLoopbackEndpoint(addUri);
        final resp = await localClient
            .post(
              addUri,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({
                'action': 'add',
                'link': magnetFallback,
                'title': title ?? 'Anime Stream',
                'save_to_db': false,
              }),
            )
            .timeout(const Duration(seconds: 12));

        if (resp.statusCode != 200) {
          throw TorrServerStreamException(
            stage: 'connect',
            message: 'TorrServer 添加任务失败 (HTTP ${resp.statusCode})',
            diagnosticLog: 'POST /torrents HTTP ${resp.statusCode}\n${resp.body}',
          );
        }
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        hash = (data['hash'] as String? ?? '').trim();
        final rawStats = (data['file_stats'] as List?) ?? const [];
        if (rawStats.isNotEmpty) {
          uploadFileStats = rawStats.whereType<Map<String, dynamic>>().toList();
        }
      }

      if (hash.isEmpty) {
        throw const TorrServerStreamException(
          stage: 'connect',
          message: '未能获取有效种子 Hash，建议切换其他字幕组',
        );
      }

      // 第二阶段：优先使用上传响应自带的 file_stats；为空时再轮询等待目录就绪（最多 20 秒）
      List<Map<String, dynamic>> fileStats = uploadFileStats;
      if (fileStats.isEmpty) {
        onStatus?.call('解析文件列表：已连入任务，正在拉取种子目录...');
        final pollResult = await _pollFileStats(
          localClient,
          port,
          hash,
          onStatus: onStatus,
        );
        fileStats = pollResult.files;

        if (fileStats.isEmpty) {
          await dropTorrent(hash);
          throw TorrServerStreamException(
            stage: 'metadata',
            peersFound: pollResult.lastPeers,
            message: pollResult.lastPeers <= 0
                ? '种子无活跃节点（0 Peers，20 秒内无法拉取元数据）'
                : '已发现 ${pollResult.lastPeers} 个节点但 20 秒内未能解析出文件列表，请换组重试',
            diagnosticLog:
                'Hash=$hash\nPeers=${pollResult.lastPeers}\nPort=$port\nfile_stats=empty',
          );
        }
      }

      final videoFiles = extractVideoFiles(fileStats);
      final picked = selectBestMainVideoFile(
        fileStats,
        targetEpisode: targetEpisode,
      );

      if (picked == null) {
        await dropTorrent(hash);
        throw TorrServerStreamException(
          stage: 'file_select',
          message: '种子目录中未找到可播放的 MKV/MP4/M2TS 正片视频文件',
          diagnosticLog: 'Hash=$hash\nfile_stats_count=${fileStats.length}',
        );
      }

      final chosenIndex = picked.id; // 严格使用 file_stats 返回的真实 1-based id
      final chosenName = picked.fileName;
      final chosenLen = picked.length;

      final safeFileName = Uri.encodeComponent(chosenName);
      final encodedHash = Uri.encodeQueryComponent(hash);
      final streamUri = Uri.parse(
        'http://127.0.0.1:$port/stream/$safeFileName?link=$encodedHash&index=$chosenIndex&play',
      );
      TempCacheManager.assertSafeLoopbackEndpoint(streamUri);

      // 第三阶段：V4.3.5 回环 Range 0-65535 探活校验（冷启动宽限 15s），确保本地流 100% 可读并输出精确诊断
      onStatus?.call('探活取流：正在缓冲本地流首块数据（#$chosenIndex · $chosenName）...');
      final probe = await probeStreamHealth(
        streamUrl: streamUri.toString(),
        hash: hash,
        fileIndex: chosenIndex,
        fileName: chosenName,
        timeout: const Duration(seconds: 15),
      );
      if (!probe.ok) {
        final diag = probe.formatDiagnosticReport(
          torrServerRunning: isRunning,
          boundPort: _boundPort,
          pid: runningPid,
          cacheSizeBytes:
              buildDesktopOptimalSettings(cacheLimitGb: cacheLimitGb)['CacheSize']
                  as int?,
        );
        await dropTorrent(hash);
        throw TorrServerStreamException(
          stage: 'stream',
          peersFound: probe.totalPeers,
          message: probe.reasonSummary.isNotEmpty
              ? probe.reasonSummary
              : '本地流探活失败，请切换其他字幕组',
          diagnosticLog: diag,
        );
      }

      onStatus?.call(
        '缓冲首帧：本地流就绪（HTTP ${probe.httpStatusCode} · ${probe.activePeers}节点），交由 MPV 出画...',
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
      localClient.close();
    }
  }

  /// V4.3.5 轻量回环探活：读取 `/torrents` 状态与 `/stream` Range 0-65535 响应头，输出精确根因诊断
  Future<TorrServerStreamProbeResult> probeStreamHealth({
    required String streamUrl,
    required String hash,
    required int fileIndex,
    required String fileName,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (!isRunning || _boundPort == null) {
      return TorrServerStreamProbeResult(
        ok: false,
        streamUrl: streamUrl,
        hash: hash,
        fileIndex: fileIndex,
        fileName: fileName,
        reasonSummary: 'TorrServer 未响应 / 进程异常',
        rawError: 'TorrServer process not running',
      );
    }

    final uri = Uri.parse(streamUrl);
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    final sw = Stopwatch()..start();
    final rawHttp = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..findProxy = (_) => 'DIRECT';
    try {
      final req = await rawHttp.getUrl(uri).timeout(timeout);
      req.headers.set('Range', 'bytes=0-65535');
      final resp = await req.close().timeout(timeout);
      int received = 0;
      if (resp.statusCode == 200 || resp.statusCode == 206) {
        final subCompleter = Completer<void>();
        late StreamSubscription<List<int>> sub;
        sub = resp.listen(
          (chunk) {
            received += chunk.length;
            if (received >= 16384 && !subCompleter.isCompleted) {
              sub.cancel();
              subCompleter.complete();
            }
          },
          onDone: () {
            if (!subCompleter.isCompleted) subCompleter.complete();
          },
          onError: (Object err) {
            if (!subCompleter.isCompleted) subCompleter.completeError(err);
          },
          cancelOnError: true,
        );
        final remain = timeout - sw.elapsed;
        await subCompleter.future.timeout(
          remain > const Duration(milliseconds: 500)
              ? remain
              : const Duration(milliseconds: 500),
          onTimeout: () async {
            await sub.cancel();
          },
        );
      } else {
        await resp.drain<void>().catchError((_) {});
      }
      sw.stop();
      final stats = await fetchLiveStats(hash);
      final ok =
          (resp.statusCode == 200 || resp.statusCode == 206) && received > 0;

      String reason = '';
      if (!ok) {
        if (resp.statusCode >= 400) {
          reason =
              '流地址返回 HTTP ${resp.statusCode}（文件索引 #$fileIndex 失效）';
        } else if ((stats?.totalPeers ?? 0) <= 0) {
          reason = '种子无活跃节点（0 Peers，无法拉取数据）';
        } else {
          reason =
              '缓冲超时（当前 ${stats?.activePeers ?? 0}/${stats?.totalPeers ?? 0} 节点 · ${stats?.formattedSpeed ?? "0 KB/s"}，建议换高做种源）';
        }
      }

      return TorrServerStreamProbeResult(
        ok: ok,
        streamUrl: streamUrl,
        hash: hash,
        fileIndex: fileIndex,
        fileName: fileName,
        httpStatusCode: resp.statusCode,
        bytesReceived: received,
        elapsedMs: sw.elapsedMilliseconds,
        activePeers: stats?.activePeers ?? 0,
        totalPeers: stats?.totalPeers ?? 0,
        downloadSpeedBytesPerSec: stats?.downloadSpeedBytesPerSec ?? 0,
        statString: stats?.statString ?? '',
        reasonSummary: reason,
      );
    } on TimeoutException catch (e) {
      sw.stop();
      final stats = await fetchLiveStats(hash);
      final totalP = stats?.totalPeers ?? 0;
      final activeP = stats?.activePeers ?? 0;
      final reason = totalP <= 0
          ? '种子无活跃节点（0 Peers，无法拉取数据）'
          : '缓冲超时（当前 $activeP/$totalP 节点 · ${stats?.formattedSpeed ?? "0 KB/s"}，建议换高做种源）';
      return TorrServerStreamProbeResult(
        ok: false,
        streamUrl: streamUrl,
        hash: hash,
        fileIndex: fileIndex,
        fileName: fileName,
        elapsedMs: sw.elapsedMilliseconds,
        activePeers: activeP,
        totalPeers: totalP,
        downloadSpeedBytesPerSec: stats?.downloadSpeedBytesPerSec ?? 0,
        statString: stats?.statString ?? '',
        reasonSummary: reason,
        rawError: e.toString(),
      );
    } catch (e) {
      sw.stop();
      final stats = await fetchLiveStats(hash);
      final isDeadProc = !isRunning || e is SocketException;
      return TorrServerStreamProbeResult(
        ok: false,
        streamUrl: streamUrl,
        hash: hash,
        fileIndex: fileIndex,
        fileName: fileName,
        elapsedMs: sw.elapsedMilliseconds,
        activePeers: stats?.activePeers ?? 0,
        totalPeers: stats?.totalPeers ?? 0,
        downloadSpeedBytesPerSec: stats?.downloadSpeedBytesPerSec ?? 0,
        statString: stats?.statString ?? '',
        reasonSummary: isDeadProc
            ? 'TorrServer 未响应 / 进程异常'
            : '本地流探活异常：${ProxyHttpClient.formatErrorSummary(e)}',
        rawError: e.toString(),
      );
    } finally {
      rawHttp.close(force: true);
    }
  }

  /// V4.3 杂项/特典小文件过滤阈值：50 MB（彻底跳过字幕包、字体、PV、NCOP/NCED、菜单）
  static const int minFeatureVideoBytes = 50 * 1024 * 1024;

  static bool _looksLikeBonusOrExtraVideo(String filePath) {
    final lower = filePath.toLowerCase();
    return RegExp(
      r'(?:^|[/\\\[\s_\-\(])(ncop|nced|pv\d*|cm\d*|menu|trailer|preview|teaser|promo|creditless|spot|特典|宣传|预告)(?:[/\\\]\s_\-\.\)]|$)',
      caseSensitive: false,
    ).hasMatch(lower);
  }

  /// 从 TorrServer file_stats 中提取正片视频文件清单（过滤 <50MB 杂项/NCOP/NCED/PV）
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

    final featuresBySize = allVideos
        .where((f) => ((f['length'] as num?)?.toInt() ?? 0) >= minFeatureVideoBytes)
        .toList();
    final mainOnly = featuresBySize
        .where((f) => !_looksLikeBonusOrExtraVideo(f['path'] as String? ?? ''))
        .toList();
    final pool = mainOnly.isNotEmpty
        ? mainOnly
        : (featuresBySize.isNotEmpty ? featuresBySize : allVideos);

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

  /// V4.3.4 判断文件路径是否位于蓝光原盘 BDMV/STREAM/ 目录下
  static bool isBdmvStreamPath(String rawPath) {
    final normalized = rawPath.replaceAll('\\', '/').toLowerCase();
    return normalized.contains('/bdmv/stream/') ||
        normalized.startsWith('bdmv/stream/');
  }

  /// 智能选取正片视频文件：
  /// - V4.3.4 针对 BDMV 原盘目录，优先在 `BDMV/STREAM/` 路径下筛选体积最大的 `.m2ts`/`.mkv` 主正片（避开菜单/音频小文件及 00001.m2ts 误匹配）；
  /// - 常规多集种子自动跳过 <50MB 杂项/NCOP/NCED/PV 小文件，支持补零与非补零集数精确匹配。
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

    // V4.3.4 BDMV 原盘目录专项：若存在 BDMV/STREAM/ 下的 .m2ts/.mkv，优先选体积最大的主正片文件
    if (!strictMatch) {
      final bdmvStreams = allVideos.where((f) {
        final rawPath = f['path'] as String? ?? '';
        final lower = rawPath.toLowerCase();
        return isBdmvStreamPath(rawPath) &&
            (lower.endsWith('.m2ts') || lower.endsWith('.mkv'));
      }).toList();
      if (bdmvStreams.isNotEmpty) {
        final largeBdmv = bdmvStreams
            .where(
              (f) =>
                  ((f['length'] as num?)?.toInt() ?? 0) >= minFeatureVideoBytes,
            )
            .toList();
        final bdmvPool = largeBdmv.isNotEmpty ? largeBdmv : bdmvStreams;
        bdmvPool.sort(
          (a, b) => ((b['length'] as num?)?.toInt() ?? 0)
              .compareTo((a['length'] as num?)?.toInt() ?? 0),
        );
        final mainStream = bdmvPool.first;
        return (
          id: (mainStream['id'] as num?)?.toInt() ?? 1,
          fileName: p.basename(mainStream['path'] as String? ?? '00000.m2ts'),
          length: (mainStream['length'] as num?)?.toInt() ?? 0,
        );
      }
    }

    // 过滤掉小于 50MB 的杂项/广告/NCOP/NCED/PV 小文件（除非全部视频都小于 50MB）
    final featuresBySize = allVideos
        .where(
          (f) => ((f['length'] as num?)?.toInt() ?? 0) >= minFeatureVideoBytes,
        )
        .toList();
    final mainOnly = featuresBySize
        .where((f) => !_looksLikeBonusOrExtraVideo(f['path'] as String? ?? ''))
        .toList();
    final pool = mainOnly.isNotEmpty
        ? mainOnly
        : (featuresBySize.isNotEmpty ? featuresBySize : allVideos);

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

  Future<({String hash, List<Map<String, dynamic>> fileStats})>
      _tryUploadTorrentUrl({
    required http.Client localClient,
    required int port,
    required String torrentUrl,
    String? title,
  }) async {
    try {
      // V4.3.5 客户端通过 ProxyHttpClient 代下 .torrent，严格 4s 硬超时 + Bencode 魔数校验，
      // 失败则立刻返回空结果无感回退 magnet:，绝不把外站 URL 直接丢给无代理 TorrServer
      final dlResp = await ProxyHttpClient.getWithRetry(
        Uri.parse(torrentUrl),
        isolatedClient: true,
        allowBadCertificates: true,
        maxRetries: 0,
        timeout: const Duration(seconds: 4),
        headers: const {'User-Agent': 'ArkACG/4.3.5 (Windows Desktop)'},
      ).timeout(const Duration(seconds: 4));
      if (dlResp.statusCode != 200 ||
          !isValidBencodeTorrentBytes(dlResp.bodyBytes)) {
        return (hash: '', fileStats: const <Map<String, dynamic>>[]);
      }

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
      final streamed =
          await localClient.send(req).timeout(const Duration(seconds: 6));
      final body = await streamed.stream.bytesToString();
      if (streamed.statusCode == 200) {
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final hash = (decoded['hash'] as String? ?? '').trim();
        final stats = ((decoded['file_stats'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        return (hash: hash, fileStats: stats);
      }
    } catch (_) {}
    return (hash: '', fileStats: const <Map<String, dynamic>>[]);
  }

  Future<({List<Map<String, dynamic>> files, int lastPeers})> _pollFileStats(
    http.Client localClient,
    int port,
    String hash, {
    void Function(String status)? onStatus,
    Duration maxWait = const Duration(seconds: 20),
  }) async {
    final uri = Uri.parse('http://127.0.0.1:$port/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    final deadline = DateTime.now().add(maxWait);
    int lastPeers = 0;
    int tick = 0;
    while (DateTime.now().isBefore(deadline)) {
      tick++;
      try {
        final r = await localClient
            .post(
              uri,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({'action': 'get', 'hash': hash}),
            )
            .timeout(const Duration(seconds: 4));
        if (r.statusCode == 200) {
          final map = jsonDecode(r.body) as Map<String, dynamic>;
          final stats = (map['file_stats'] as List?) ?? const [];
          lastPeers = (map['total_peers'] as num?)?.toInt() ?? 0;
          if (stats.isNotEmpty) {
            return (
              files: stats.whereType<Map<String, dynamic>>().toList(),
              lastPeers: lastPeers,
            );
          }
          if (tick % 3 == 1) {
            final remainSec =
                deadline.difference(DateTime.now()).inSeconds.clamp(1, 20);
            onStatus?.call(
              '解析文件列表：已发现 $lastPeers 个节点，等待元数据（剩余 ${remainSec}s）...',
            );
          }
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 650));
    }
    return (files: const <Map<String, dynamic>>[], lastPeers: lastPeers);
  }

  Future<TorrServerLiveStats?> fetchLiveStats(String hash) async {
    if (!isRunning || hash.isEmpty) return null;
    final uri = Uri.parse('http://127.0.0.1:$_boundPort/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    final localClient = ProxyHttpClient.createLoopbackDirectClient(
      connectionTimeout: const Duration(seconds: 3),
    );
    try {
      final resp = await localClient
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
      localClient.close();
    }
  }

  /// V4.3 彻底卸载并释放旧 BT 任务（同时调用 drop 释放内存缓存 + rem 移除任务槽位，杜绝后台抢带宽）
  Future<void> dropTorrent(String hash) async {
    if (!isRunning || hash.isEmpty) return;
    final uri = Uri.parse('http://127.0.0.1:$_boundPort/torrents');
    TempCacheManager.assertSafeLoopbackEndpoint(uri);
    final localClient = ProxyHttpClient.createLoopbackDirectClient(
      connectionTimeout: const Duration(seconds: 3),
    );
    try {
      for (final action in const ['drop', 'rem']) {
        try {
          await localClient
              .post(
                uri,
                headers: const {'Content-Type': 'application/json'},
                body: jsonEncode({'action': action, 'hash': hash}),
              )
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
    } finally {
      localClient.close();
    }
  }

  Future<void> stopCleanly() async {
    final proc = _process;
    _process = null;
    _boundPort = null;
    _usingExternalLoopback = false;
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

  Future<bool> _waitForLoopbackPort(
    int port, {
    Duration maxWait = const Duration(seconds: 8),
  }) async {
    final attempts = (maxWait.inMilliseconds / 250).ceil().clamp(1, 40);
    for (int i = 0; i < attempts; i++) {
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
