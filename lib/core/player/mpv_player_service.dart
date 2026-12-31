import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';
import '../subtitle/opencc_ass_converter.dart';
import 'gpu_detector.dart';

class MpvRuntimeTelemetry {
  final String activeRendererGpu;
  final String hwdecCurrent;
  final String videoSpecSummary;
  final double subDelaySeconds;
  final bool isRealMediaLoaded;
  final String? loadedMediaPath;

  const MpvRuntimeTelemetry({
    required this.activeRendererGpu,
    required this.hwdecCurrent,
    required this.videoSpecSummary,
    required this.subDelaySeconds,
    required this.isRealMediaLoaded,
    this.loadedMediaPath,
  });

  MpvRuntimeTelemetry copyWith({
    String? activeRendererGpu,
    String? hwdecCurrent,
    String? videoSpecSummary,
    double? subDelaySeconds,
    bool? isRealMediaLoaded,
    String? loadedMediaPath,
  }) =>
      MpvRuntimeTelemetry(
        activeRendererGpu: activeRendererGpu ?? this.activeRendererGpu,
        hwdecCurrent: hwdecCurrent ?? this.hwdecCurrent,
        videoSpecSummary: videoSpecSummary ?? this.videoSpecSummary,
        subDelaySeconds: subDelaySeconds ?? this.subDelaySeconds,
        isRealMediaLoaded: isRealMediaLoaded ?? this.isRealMediaLoaded,
        loadedMediaPath: loadedMediaPath ?? this.loadedMediaPath,
      );
}

/// 真实 MPV (media_kit) 播放服务：
/// - Windows 上优先使用 NVIDIA RTX 4060 (`gpu-api=d3d11`, `hwdec=d3d11va`, `d3d11-adapter`)
/// - 原生支持 MKV/MP4、HEVC/AV1/Hi10P、多音轨、内封/外挂 ASS 特效字幕及内封字体
/// - 支持外挂与内封 ASS 一键保留特效繁转简（经由 TempCacheManager 热加载）
class MpvPlayerService {
  MpvPlayerService({
    required this.cacheManager,
    required this.gpuInfo,
    required this._hwdecMode,
    bool enableNativePlayer = true,
  }) : isNativeReady = enableNativePlayer {
    if (enableNativePlayer) {
      player = Player(
        configuration: const PlayerConfiguration(
          title: 'Private Anime Terminal',
          libass: true,
          osc: false,
        ),
      );
      videoController = VideoController(
        player,
        configuration: const VideoControllerConfiguration(
          enableHardwareAcceleration: true,
        ),
      );
    }
  }

  final TempCacheManager cacheManager;
  GpuEnvironmentInfo gpuInfo;
  String _hwdecMode;
  final bool isNativeReady;

  void updateGpuInfo(GpuEnvironmentInfo info) {
    gpuInfo = info;
  }

  late final Player player;
  late final VideoController videoController;

  String? _currentMediaPath;
  String? _activeExternalSubPath;
  bool _t2sActive = false;
  double _subDelaySeconds = 0.0;
  bool _hwdecFallbackTriggered = false;
  StreamSubscription<String>? _hwdecErrorWatchSub;

  MpvRuntimeTelemetry _telemetry = MpvRuntimeTelemetry(
    activeRendererGpu: Platform.isAndroid ? 'Android 硬解' : 'RTX 4060',
    hwdecCurrent: '待命',
    videoSpecSummary: '待命 · 支持 HEVC / AV1 / Hi10P / ASS',
    subDelaySeconds: 0.0,
    isRealMediaLoaded: false,
  );

  MpvRuntimeTelemetry get telemetry => _telemetry;
  String? get activeExternalSubPath => _activeExternalSubPath;
  bool get isT2sActive => _t2sActive;
  double get subDelaySeconds => _subDelaySeconds;

  /// 配置 libmpv 底层属性（RTX 4060 独显 + D3D11VA 硬解 + libass 特效字幕完整支持）
  Future<void> configureHardwareAndAss({String? hwdecOverride}) async {
    if (hwdecOverride != null) {
      _hwdecMode = hwdecOverride;
    }

    final platform = player.platform;
    if (platform is NativePlayer) {
      try {
        // ASS 特效字幕与内封字体完整开启
        await platform.setProperty('sub-ass', 'yes');
        await platform.setProperty('sub-ass-override', 'no');
        await platform.setProperty('embeddedfonts', 'yes');
        await platform.setProperty('sub-auto', 'fuzzy');

        // 严格限制内存/临时缓冲，不囤大硬盘（手机端采用更轻量的 64MiB 缓冲池）
        await platform.setProperty('cache', 'yes');
        await platform.setProperty(
          'demuxer-max-bytes',
          Platform.isAndroid ? '64MiB' : '128MiB',
        );
        await platform.setProperty(
          'demuxer-max-back-bytes',
          Platform.isAndroid ? '16MiB' : '32MiB',
        );

        if (Platform.isWindows) {
          await platform.setProperty('gpu-api', 'd3d11');
          // 优先绑定 NVIDIA RTX 4060 独显，避免回落到 AMD 核显
          if (gpuInfo.hasNvidiaDiscrete) {
            await platform.setProperty(
              'd3d11-adapter',
              gpuInfo.preferredAdapter,
            );
          }
          // 安全回退链：d3d11va -> d3d11va-copy -> auto-safe
          final hwdecChain = _hwdecMode == 'd3d11va'
              ? 'd3d11va,d3d11va-copy,auto-safe'
              : _hwdecMode;
          await platform.setProperty('hwdec', hwdecChain);
          await platform.setProperty('hwdec-codecs', 'all');
        } else if (Platform.isAndroid) {
          await platform.setProperty('hwdec', 'mediacodec-copy,mediacodec,auto-safe');
          await platform.setProperty('hwdec-codecs', 'all');
        } else {
          await platform.setProperty('hwdec', 'auto-safe');
        }
      } catch (_) {}
    }

    _telemetry = _telemetry.copyWith(
      activeRendererGpu: gpuInfo.preferredAdapter,
      hwdecCurrent: _telemetry.isRealMediaLoaded ? _telemetry.hwdecCurrent : '待命',
    );
  }

  /// 打开本地 MKV/MP4 或在线纯净流 / TorrServer 流，支持注入 Referer / User-Agent / Origin / Cookie 请求头
  Future<void> openMedia(
    String pathOrUri, {
    Map<String, String>? httpHeaders,
    int startPositionSeconds = 0,
    bool autoPlay = true,
  }) async {
    _currentMediaPath = pathOrUri;
    _activeExternalSubPath = null;
    _t2sActive = false;
    _subDelaySeconds = 0.0;
    _hwdecFallbackTriggered = false;

    await configureHardwareAndAss();

    // 注入防盗链请求头：
    // - Referer / User-Agent 走 MPV 原生 referrer / user-agent 属性
    // - Origin / Cookie 等其余头仅通过 Media(httpHeaders: extraOnly) 走 MPV_FORMAT_NODE_ARRAY 注入，
    //   避免同时写入 http-header-fields 与 referrer/user-agent 导致发出重复请求头而被 CDN 400/403 拒收！
    final platform = player.platform;
    final extraHeadersOnly = <String, String>{};
    if (httpHeaders != null && httpHeaders.isNotEmpty) {
      httpHeaders.forEach((k, v) {
        final lk = k.toLowerCase();
        if (lk != 'referer' && lk != 'user-agent' && v.trim().isNotEmpty) {
          extraHeadersOnly[k] = v.trim();
        }
      });
    }

    if (platform is NativePlayer) {
      try {
        final isLoopback = ProxyHttpClient.isLoopbackUrlString(pathOrUri);
        await platform.setProperty('network-timeout', isLoopback ? '30' : '20');
        // V4.3.5: 本地 TorrServer 流设置充足缓冲预读 (demuxer-readahead-secs=20)、强制清空代理，
        // 并清空 stream-lavf-o 避免 reconnect_streamed=1 干扰 TorrServer 的 HTTP 206 Range 拖动读流
        if (isLoopback) {
          await platform.setProperty('http-proxy', '');
          await platform.setProperty('ytdl', 'no');
          await platform.setProperty('demuxer-readahead-secs', '20');
          await platform.setProperty('stream-lavf-o', '');
        } else {
          await platform.setProperty('demuxer-readahead-secs', '10');
          await platform.setProperty('stream-lavf-o', '');
        }
        final ref = httpHeaders?['Referer'] ?? httpHeaders?['referer'] ?? '';
        final ua =
            httpHeaders?['User-Agent'] ?? httpHeaders?['user-agent'] ?? '';
        await platform.setProperty('referrer', ref);
        if (ua.isNotEmpty) {
          await platform.setProperty('user-agent', ua);
        }
      } catch (_) {}
    }

    // 监听 D3D11VA 硬解异常，自动安全回退软解并在 HUD 标明，绝不静默黑屏
    await _hwdecErrorWatchSub?.cancel();
    _hwdecErrorWatchSub = player.stream.error.listen((err) {
      final low = err.toLowerCase();
      if (!_hwdecFallbackTriggered &&
          (low.contains('d3d11') ||
              low.contains('hwdec') ||
              low.contains('hardware decoding') ||
              low.contains('dxva'))) {
        unawaited(_triggerSafeSoftwareFallback());
      }
    });

    await player.open(
      Media(
        pathOrUri,
        httpHeaders: extraHeadersOnly.isNotEmpty ? extraHeadersOnly : null,
        start: startPositionSeconds > 0
            ? Duration(seconds: startPositionSeconds)
            : null,
      ),
      play: autoPlay,
    );

    _telemetry = _telemetry.copyWith(
      isRealMediaLoaded: true,
      loadedMediaPath: pathOrUri,
      hwdecCurrent: '缓冲硬解初始化...',
      subDelaySeconds: 0.0,
    );

    Future.delayed(const Duration(milliseconds: 1100), refreshRuntimeTelemetry);
  }

  /// D3D11VA 硬解异常时自动切回软解，避免黑屏并在 HUD 明确标注
  Future<void> _triggerSafeSoftwareFallback() async {
    if (_hwdecFallbackTriggered) return;
    _hwdecFallbackTriggered = true;
    final platform = player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('hwdec', 'no');
      } catch (_) {}
    }
    _telemetry = _telemetry.copyWith(hwdecCurrent: '软解回退 (兼容模式)');
  }

  Future<void> stopRealMedia() async {
    if (isNativeReady) {
      await player.stop();
    }
    _currentMediaPath = null;
    _activeExternalSubPath = null;
    _t2sActive = false;
    _telemetry = _telemetry.copyWith(
      isRealMediaLoaded: false,
      loadedMediaPath: null,
      hwdecCurrent: '待命',
      videoSpecSummary: '待命 · 支持 HEVC / AV1 / Hi10P / ASS',
    );
  }

  Future<void> setVolume(double volumePercent) async {
    await player.setVolume(volumePercent.clamp(0.0, 100.0));
  }

  Future<void> setRate(double rate) async {
    await player.setRate(rate.clamp(0.25, 3.0));
  }

  /// V4.0 截取当前无 UI 干扰的纯净视频帧（PNG 无损字节）
  Future<List<int>?> captureCleanFramePng() async {
    if (!_telemetry.isRealMediaLoaded) return null;
    try {
      final bytes = await player.screenshot(
        format: 'image/png',
        includeLibassSubtitles: false,
      );
      if (bytes == null || bytes.isEmpty) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> refreshRuntimeTelemetry() async {
    // 未实际加载视频时永远展示“待命”，不显示误导性的 software ()
    if (!_telemetry.isRealMediaLoaded) {
      _telemetry = _telemetry.copyWith(
        activeRendererGpu: gpuInfo.preferredAdapter,
        hwdecCurrent: '待命',
      );
      return;
    }

    final platform = player.platform;
    if (platform is! NativePlayer) return;
    try {
      final hwdec = (await platform.getProperty('hwdec-current')).trim();
      final vCodec = (await platform.getProperty('video-format')).trim();
      final height = (await platform.getProperty('video-params/h')).trim();
      final pixFmt = (await platform.getProperty('video-params/pixelformat')).trim();
      final aCodec = (await platform.getProperty('audio-codec-name')).trim();
      final adapter = Platform.isWindows
          ? (await platform.getProperty('d3d11-adapter')).trim()
          : '';

      // 若视频尚未解码出第一帧，不误报 software ()
      if (vCodec.isEmpty && hwdec.isEmpty) {
        return;
      }

      final resStr =
          (height.isNotEmpty && height != '0') ? '${height}p' : '原画';
      final codecStr = vCodec.isNotEmpty ? vCodec.toUpperCase() : 'MPV';
      final bitStr = pixFmt.contains('10') || pixFmt.contains('p010')
          ? ' 10bit'
          : '';
      final audioStr = aCodec.isNotEmpty ? aCodec.toUpperCase() : '原声';

      final String hwdecLabel;
      if (_hwdecFallbackTriggered) {
        hwdecLabel = '软解回退 (兼容模式)';
      } else if (hwdec.isNotEmpty && hwdec != 'no') {
        hwdecLabel = '$hwdec 硬解';
      } else if (vCodec.isNotEmpty) {
        hwdecLabel = '软解回退 (兼容模式)';
      } else {
        hwdecLabel = '待命';
      }

      _telemetry = _telemetry.copyWith(
        activeRendererGpu: adapter.isNotEmpty
            ? adapter
            : gpuInfo.preferredAdapter,
        hwdecCurrent: hwdecLabel,
        videoSpecSummary: '$resStr · $codecStr$bitStr · $audioStr',
      );
    } catch (_) {}
  }

  /// 挂载外挂 ASS / SRT 字幕文件（若开启繁转简则自动实时转换并保留 ASS 特效）
  Future<void> loadExternalSubtitle(
    String subtitleFilePath, {
    bool applyT2s = false,
  }) async {
    _activeExternalSubPath = subtitleFilePath;
    _t2sActive = applyT2s;
    await _applyExternalSubtitleWithCurrentT2s();
  }

  /// 一键切换繁转简（支持外挂 ASS/SRT，且当播放 MKV 内封字幕时通过 ffmpeg 提取后保留特效转换热挂载）
  Future<String> setTraditionalToSimplified(bool enabled) async {
    _t2sActive = enabled;

    // 情况 1：当前已加载外挂字幕文件
    if (_activeExternalSubPath != null &&
        File(_activeExternalSubPath!).existsSync()) {
      await _applyExternalSubtitleWithCurrentT2s();
      return enabled ? '已开启外挂字幕繁转简（完整保留 ASS 特效）' : '已还原原始外挂字幕';
    }

    // 情况 2：当前播放本地 MKV 且选中了内封字幕轨，尝试用本机 ffmpeg 提取后转换热挂载
    if (enabled &&
        _currentMediaPath != null &&
        File(_currentMediaPath!).existsSync()) {
      final extracted = await _tryExtractAndConvertEmbeddedSubtitle(
        _currentMediaPath!,
      );
      if (extracted != null) {
        await player.setSubtitleTrack(
          SubtitleTrack.uri(
            extracted.path,
            title: '简中 (内封繁转简 ASS)',
            language: 'zh-Hans',
          ),
        );
        return '已提取内封字幕并完成繁转简（保留 ASS 特效）';
      }
      return '未检测到可提取的内封文本字幕，请附加外挂 .ass/.srt 字幕';
    }

    if (!enabled) {
      // 关闭时恢复默认内封字幕轨
      final subs = player.state.tracks.subtitle
          .where((t) => t.id != 'auto' && t.id != 'no')
          .toList();
      if (subs.isNotEmpty) {
        await player.setSubtitleTrack(subs.first);
      }
      return '已关闭繁转简，恢复原始字幕轨';
    }

    return enabled ? '一键繁转简已开启' : '一键繁转简已关闭';
  }

  Future<void> _applyExternalSubtitleWithCurrentT2s() async {
    final path = _activeExternalSubPath;
    if (path == null) return;
    final file = File(path);
    if (!file.existsSync()) return;

    if (!_t2sActive) {
      await player.setSubtitleTrack(
        SubtitleTrack.uri(file.path, title: p.basename(file.path)),
      );
      return;
    }

    final converter = await OpenCcAssConverter.loadFromAssets();
    final converted = await converter.convertSubtitleFile(file);
    final ext = p.extension(file.path);
    final tempName =
        't2s_${DateTime.now().millisecondsSinceEpoch}_${p.basenameWithoutExtension(file.path)}$ext';
    final outFile = await cacheManager.writeTempSubtitle(tempName, converted);

    await player.setSubtitleTrack(
      SubtitleTrack.uri(
        outFile.path,
        title: '${p.basenameWithoutExtension(file.path)} [繁转简]',
        language: 'zh-Hans',
      ),
    );
  }

  /// 使用本机 FFmpeg 从 MKV 提取当前内封文本字幕（ASS/SRT），保留完整样式表与特效后繁转简
  Future<File?> _tryExtractAndConvertEmbeddedSubtitle(String mediaPath) async {
    try {
      await cacheManager.ensureSubDirs();
      final rawOut = p.join(
        cacheManager.subtitleCacheDir.path,
        'embedded_raw_${DateTime.now().millisecondsSinceEpoch}.ass',
      );
      final proc = await Process.run(
        'ffmpeg',
        [
          '-y',
          '-v',
          'error',
          '-i',
          mediaPath,
          '-map',
          '0:s:0',
          rawOut,
        ],
      ).timeout(const Duration(seconds: 15));

      final rawFile = File(rawOut);
      if (proc.exitCode != 0 || !rawFile.existsSync()) {
        return null;
      }

      final converter = await OpenCcAssConverter.loadFromAssets();
      final converted = await converter.convertSubtitleFile(rawFile);
      await rawFile.delete().catchError((_) => rawFile);

      return await cacheManager.writeTempSubtitle(
        'embedded_t2s_${DateTime.now().millisecondsSinceEpoch}.ass',
        converted,
      );
    } catch (_) {
      return null;
    }
  }

  /// 时间轴微调（MPV sub-delay，单位：秒，支持正负 0.1s / 0.5s 精细微调）
  Future<void> setSubDelay(double seconds) async {
    _subDelaySeconds = double.parse(seconds.toStringAsFixed(2));
    final platform = player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty('sub-delay', _subDelaySeconds.toString());
    }
    _telemetry = _telemetry.copyWith(subDelaySeconds: _subDelaySeconds);
  }

  Future<void> dispose() async {
    await _hwdecErrorWatchSub?.cancel();
    if (isNativeReady) {
      await player.dispose();
    }
  }
}
