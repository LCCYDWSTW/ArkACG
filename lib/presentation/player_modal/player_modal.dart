import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/services/magnet_source_resolver.dart';
import '../../core/streaming/torrserver_manager.dart';
import '../../domain/models/anime_models.dart';

/// V2 罗德岛毛玻璃播放浮窗 + 纯黑全屏暗黑影院模式：
/// - 真实 MPV (RTX 4060 硬解) 支持本地 MKV/MP4 直读 & 本机 127.0.0.1 TorrServer 边下边播
/// - 右侧集成「高清片源 / 字幕组选择列表」（自动按简中/繁中优先 + BD/1080p优先 + 字幕组归类排序）
/// - 底部 HUD 实时指示：缓冲速度、节点数、视频规格码率、当前渲染显卡 (RTX 4060 · D3D11VA)
/// - 完整保留外挂 ASS/SRT 字幕、内封提取 + OpenCC 一键繁转简、时间轴微调与多音轨切换
class PlayerModalOverlay extends StatefulWidget {
  const PlayerModalOverlay({
    super.key,
    required this.controller,
    required this.item,
    this.initialVideoPath,
    required this.onClose,
    required this.onShowToast,
  });

  final AppController controller;
  final AnimeShowcaseItem item;
  final String? initialVideoPath;
  final VoidCallback onClose;
  final ValueChanged<String> onShowToast;

  @override
  State<PlayerModalOverlay> createState() => _PlayerModalOverlayState();
}

class _PlayerModalOverlayState extends State<PlayerModalOverlay> {
  late int _activeEp;
  String _releaseFilter = '全部'; // '全部' | 'BD 原画' | 'WEB-DL' | 'TV'
  bool _t2sEnabled = false;
  bool _cinemaMode = false;
  bool _isRealMedia = false;
  String _activeStreamBadge = '等待选源或加载本地视频';

  // 在线片源检索 & TorrServer 流式缓冲状态（全程清晰可视化，绝不静默）
  bool _isSearchingSources = false;
  bool _isResolvingStream = false;
  bool _isMpvBuffering = false;
  String? _pipelineError;
  String _usedSearchQuery = '';
  List<String> _searchDiagnostics = const [];
  List<TorrentSourceCandidate> _candidates = const [];
  String? _activeTorrHash;
  TorrServerLiveStats? _liveStats;

  Timer? _persistTimer;
  Timer? _statsTimer;

  // MPV streams
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<Tracks>? _tracksSub;

  bool _realPlaying = false;
  Duration _realPos = Duration.zero;
  Duration _realDur = const Duration(seconds: 1440);
  Tracks _tracks = const Tracks();
  String? _selectedSubKey;
  String? _selectedAudioId;
  List<SubtitleTrackModel> _dbExternalSubs = const [];

  @override
  void initState() {
    super.initState();
    _activeEp = widget.item.lastEpisodeNumber;
    _t2sEnabled = widget.controller.settings.defaultT2sEnabled;

    _bindMpvStreams();
    _loadEpisodeMedia(overridePath: widget.initialVideoPath);

    _persistTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistCurrentProgress();
    });

    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted) return;
      if (_isRealMedia) {
        await widget.controller.mpvService.refreshRuntimeTelemetry();
      }
      if (_activeTorrHash != null) {
        final stats = await widget.controller.torrServer
            .fetchLiveStats(_activeTorrHash!);
        if (mounted && stats != null) {
          setState(() => _liveStats = stats);
        }
      } else if (mounted && _isRealMedia) {
        setState(() {});
      }
    });
  }

  void _bindMpvStreams() {
    final player = widget.controller.mpvService.player;
    _playingSub = player.stream.playing.listen((v) {
      if (mounted) {
        setState(() {
          _realPlaying = v;
          if (v) {
            _pipelineError = null;
          }
        });
      }
    });
    _bufferingSub = player.stream.buffering.listen((b) {
      if (mounted) setState(() => _isMpvBuffering = b);
    });
    _errorSub = player.stream.error.listen((err) {
      if (mounted && err.trim().isNotEmpty) {
        setState(() {
          _pipelineError = 'MPV 播放报错：$err';
          _activeStreamBadge = 'MPV 播放异常';
        });
      }
    });
    _posSub = player.stream.position.listen((d) {
      if (mounted) setState(() => _realPos = d);
    });
    _durSub = player.stream.duration.listen((d) {
      if (mounted && d.inSeconds > 0) setState(() => _realDur = d);
    });
    _tracksSub = player.stream.tracks.listen((t) {
      if (mounted) setState(() => _tracks = t);
    });
  }

  Future<void> _loadEpisodeMedia({String? overridePath}) async {
    final savedProg = await widget.controller.db
        .getWatchProgress(widget.item.work.id, _activeEp);
    final resumeSec = savedProg?.positionSeconds ?? 0;

    final streams = await widget.controller.db
        .getStreamsForWorkEpisode(widget.item.work.id, _activeEp);
    final subs = await widget.controller.db
        .getSubtitlesForWorkEpisode(widget.item.work.id, _activeEp);

    String? targetPath = overridePath;
    if (targetPath == null && streams.isNotEmpty) {
      final local = streams.where((s) => s.isLocal && File(s.uri).existsSync());
      targetPath = local.isNotEmpty ? local.first.uri : streams.first.uri;
    }

    if (mounted) {
      setState(() => _dbExternalSubs = subs);
    }

    if (targetPath != null &&
        (File(targetPath).existsSync() || targetPath.startsWith('http'))) {
      await widget.controller.mpvService.openMedia(
        targetPath,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );

      final autoSub = subs.isNotEmpty
          ? subs.first.filePath
          : widget.controller.attachedLocalSubPath;
      if (autoSub != null && File(autoSub).existsSync()) {
        await widget.controller.mpvService.loadExternalSubtitle(
          autoSub,
          applyT2s: _t2sEnabled,
        );
        _selectedSubKey = 'ext:$autoSub';
      }

      if (mounted) {
        setState(() {
          _isRealMedia = true;
          _realPos = Duration(seconds: resumeSec);
          _activeStreamBadge =
              targetPath!.startsWith('http://127.0.0.1')
                  ? 'TORRSERVER 127.0.0.1'
                  : 'LOCAL DIRECT';
        });
      }
      await widget.controller.refreshCacheStats();
    } else {
      await widget.controller.mpvService.stopRealMedia();
      if (mounted) {
        setState(() {
          _isRealMedia = false;
          _realPos = Duration(seconds: resumeSec);
          _activeStreamBadge = '点击右侧「检索高清片源」或「加载本地视频」';
        });
      }
      // 无本地绑定文件时自动静默检索可用高清磁力/RSS片源
      _searchSources();
    }
  }

  Future<void> _searchSources() async {
    if (_isSearchingSources) return;
    setState(() {
      _isSearchingSources = true;
      _pipelineError = null;
      _activeStreamBadge = '正在检索高清简中片源...';
    });
    try {
      final result = await widget.controller.searchTorrentSources(
        work: widget.item.work,
        targetEpisode: _activeEp,
        onProgress: (msg) {
          if (mounted) setState(() => _activeStreamBadge = msg);
        },
      );
      if (mounted) {
        setState(() {
          _candidates = result.candidates;
          _usedSearchQuery = result.usedQuery;
          _searchDiagnostics = result.diagnostics;
          if (result.candidates.isEmpty) {
            _activeStreamBadge =
                '关键词「${result.usedQuery}」未找到可用片源（可检查代理或点左下加载本地视频）';
          } else {
            _activeStreamBadge =
                '已找到 ${result.candidates.length} 条高清源（关键词「${result.usedQuery}」），点击右侧立即播放';
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _pipelineError = '检索片源出错：$e';
          _activeStreamBadge = '片源检索失败';
        });
      }
    } finally {
      if (mounted) setState(() => _isSearchingSources = false);
    }
  }

  Future<void> _playTorrentCandidate(TorrentSourceCandidate candidate) async {
    if (_isResolvingStream) return;
    setState(() {
      _isResolvingStream = true;
      _pipelineError = null;
      _activeStreamBadge = '正在连接本机 127.0.0.1 TorrServer...';
    });

    try {
      if (_activeTorrHash != null) {
        await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
      }

      final streamInfo = await widget.controller.resolveTorrServerStream(
        candidate: candidate,
        targetEpisode: _activeEp,
        onStatus: (msg) {
          if (mounted) setState(() => _activeStreamBadge = msg);
        },
      );

      final savedProg = await widget.controller.db
          .getWatchProgress(widget.item.work.id, _activeEp);
      final resumeSec = savedProg?.positionSeconds ?? 0;

      if (mounted) {
        setState(() {
          _activeTorrHash = streamInfo.hash;
          _isRealMedia = true;
          _activeStreamBadge =
              '已接入 127.0.0.1:${streamInfo.boundPort} · 正片 ${streamInfo.formattedSize} · 缓冲起播中...';
        });
      }

      await widget.controller.mpvService.openMedia(
        streamInfo.streamUrl,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );

      if (mounted) {
        setState(() {
          _activeStreamBadge =
              '播放中 · ${candidate.subGroup} · ${candidate.subtitleTag} (${streamInfo.formattedSize})';
        });
      }
      widget.onShowToast(
        '已连通本机流式播放：${candidate.subGroup} [${candidate.subtitleTag}]',
      );
    } catch (e) {
      final msg = '起播失败：$e';
      widget.onShowToast(msg);
      if (mounted) {
        setState(() {
          _pipelineError = msg;
          _activeStreamBadge = '流式起播失败（可点击其他发布组源重试）';
        });
      }
    } finally {
      if (mounted) setState(() => _isResolvingStream = false);
    }
  }

  Future<void> _persistCurrentProgress() async {
    if (!_isRealMedia) return;
    final pos = _realPos.inSeconds;
    final dur = _realDur.inSeconds;
    if (pos <= 2) return;
    await widget.controller.saveEpisodeProgress(
      workId: widget.item.work.id,
      episodeNumber: _activeEp,
      positionSeconds: pos,
      durationSeconds: dur > 0 ? dur : 1440,
      releaseType: _releaseFilter == '全部' ? 'BD 原画' : _releaseFilter,
    );
  }

  Future<void> _toggleCinemaMode([bool? force]) async {
    final next = force ?? !_cinemaMode;
    setState(() => _cinemaMode = next);
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      try {
        final win = WindowManager.instance.getCurrent();
        if (win != null) {
          win.isFullScreen = next;
        }
      } catch (_) {}
    }
  }

  Future<void> _handleClose() async {
    await _persistCurrentProgress();
    if (_cinemaMode) {
      await _toggleCinemaMode(false);
    }
    if (_isRealMedia) {
      await widget.controller.mpvService.player.pause();
    }
    if (_activeTorrHash != null) {
      await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
      _activeTorrHash = null;
    }
    widget.onClose();
  }

  Future<void> _pickAndLoadLocalVideo() async {
    const group = XTypeGroup(
      label: '高清动漫视频',
      extensions: ['mkv', 'mp4', 'webm', 'm4v', 'mov', 'ts', 'm2ts'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.controller.ingestLocalVideoFile(file.path);
    await _loadEpisodeMedia(overridePath: file.path);
    widget.onShowToast('已原画直出本地文件：${p.basename(file.path)}');
  }

  Future<void> _pickAndLoadExternalSubtitle() async {
    const group = XTypeGroup(
      label: 'ASS / SRT 字幕',
      extensions: ['ass', 'ssa', 'srt', 'vtt'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;

    widget.controller.setAttachedLocalSubtitle(file.path);
    if (_isRealMedia) {
      await widget.controller.mpvService.loadExternalSubtitle(
        file.path,
        applyT2s: _t2sEnabled,
      );
      setState(() => _selectedSubKey = 'ext:${file.path}');
      await widget.controller.refreshCacheStats();
    }
    widget.onShowToast('已挂载外挂字幕：${p.basename(file.path)}');
  }

  Future<void> _toggleT2s() async {
    final next = !_t2sEnabled;
    setState(() => _t2sEnabled = next);
    if (_isRealMedia) {
      final msg =
          await widget.controller.mpvService.setTraditionalToSimplified(next);
      await widget.controller.refreshCacheStats();
      widget.onShowToast(msg);
    } else {
      widget.onShowToast(next ? '一键繁转简已预开启（播放外挂/内封字幕时生效）' : '一键繁转简已关闭');
    }
  }

  Future<void> _adjustSubDelay(double delta) async {
    final current = widget.controller.mpvService.subDelaySeconds;
    final next = delta == 0 ? 0.0 : (current + delta);
    await widget.controller.mpvService.setSubDelay(next);
    setState(() {});
    widget.onShowToast(
      '字幕时间轴偏移：${next >= 0 ? '+' : ''}${next.toStringAsFixed(1)}s',
    );
  }

  String _fmt(int sec) {
    final s = sec < 0 ? 0 : sec;
    final m = s ~/ 60;
    final r = s % 60;
    return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _persistTimer?.cancel();
    _statsTimer?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _errorSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _tracksSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mpv = widget.controller.mpvService;
    final telemetry = mpv.telemetry;
    final gpuName = telemetry.activeRendererGpu.isNotEmpty
        ? telemetry.activeRendererGpu
        : widget.controller.gpuInfo.preferredAdapter;

    final curSec = _realPos.inSeconds;
    final durSec = _realDur.inSeconds.clamp(1, 360000);

    // 全屏纯黑暗黑影院模式
    if (_cinemaMode) {
      return Material(
        color: RhodesPalette.cinemaBackdrop,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: _buildVideoSurface(
                  curSec: curSec,
                  durSec: durSec,
                  gpuName: gpuName,
                  telemetrySpec: telemetry.videoSpecSummary,
                ),
              ),
            ),
            Positioned(
              top: 18,
              left: 24,
              right: 24,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.68),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Text(
                      '${widget.item.work.title} · EP.${_activeEp.toString().padLeft(2, '0')} · $gpuName',
                      style: RhodesPalette.mono(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.92),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor:
                              RhodesPalette.accentCyan.withValues(alpha: 0.16),
                          foregroundColor: RhodesPalette.accentCyan,
                          side: BorderSide(
                            color:
                                RhodesPalette.accentCyan.withValues(alpha: 0.5),
                          ),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () => _toggleCinemaMode(false),
                        icon:
                            const Icon(Icons.fullscreen_exit_rounded, size: 16),
                        label: const Text(
                          '退出暗黑影院 (ESC)',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(width: 10),
                      _CyanCloseButton(onTap: _handleClose),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final epCount = widget.item.work.totalEpisodes.clamp(1, 24);
    final filteredCandidates = _releaseFilter == '全部'
        ? _candidates
        : _candidates.where((c) => c.releaseType == _releaseFilter).toList();

    return GestureDetector(
      onTap: _handleClose,
      child: Material(
        color: Colors.transparent,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            color: const Color(0x520F172A),
            alignment: Alignment.center,
            padding: const EdgeInsets.all(20),
            child: GestureDetector(
              onTap: () {},
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 1220,
                  maxHeight: 780,
                ),
                child: FrostedGlassBox(
                  blur: 26,
                  borderRadius: BorderRadius.circular(18),
                  color: const Color(0xE6EBEFF3),
                  borderColor: const Color(0xF0FFFFFF),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x4D0F172A),
                      blurRadius: 72,
                      offset: Offset(0, 28),
                    ),
                  ],
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 纯白顶栏：左 Play. + 右侧显卡状态徽标 & 亮青关闭圆钮
                      Container(
                        color: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Text(
                                  'Play.',
                                  style: RhodesPalette.mono(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: RhodesPalette.textMuted,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: RhodesPalette.accentCyan
                                        .withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    'GPU: $gpuName · ${telemetry.hwdecCurrent}',
                                    style: RhodesPalette.mono(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: RhodesPalette.accentCyanDark,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            _CyanCloseButton(onTap: _handleClose),
                          ],
                        ),
                      ),
                      const Divider(height: 1, color: RhodesPalette.borderLight),

                      // 主体：左 16:9 播放区 (7.5) + 右侧控制与片源检索面板 (4.5)
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(20),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final wide = constraints.maxWidth >= 860;
                              final playerPane = Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  AspectRatio(
                                    aspectRatio: 16 / 9,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(12),
                                      child: _buildVideoSurface(
                                        curSec: curSec,
                                        durSec: durSec,
                                        gpuName: gpuName,
                                        telemetrySpec:
                                            telemetry.videoSpecSummary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  // 实时状态条：全链路进度/报错诊断 + 缓冲速度、节点数与渲染显卡
                                  _PanelCard(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (_pipelineError != null)
                                          Container(
                                            width: double.infinity,
                                            margin: const EdgeInsets.only(
                                              bottom: 6,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 6,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0x1AEF4444),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                color: const Color(0x55EF4444),
                                              ),
                                            ),
                                            child: Text(
                                              _pipelineError!,
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                                color: Color(0xFFB91C1C),
                                              ),
                                            ),
                                          ),
                                        Wrap(
                                          spacing: 16,
                                          runSpacing: 6,
                                          alignment:
                                              WrapAlignment.spaceBetween,
                                          children: [
                                            Text(
                                              _liveStats != null
                                                  ? '${_isMpvBuffering ? '[MPV缓冲中] ' : ''}速度: ${_liveStats!.formattedSpeed} | 节点: ${_liveStats!.activePeers}/${_liveStats!.totalPeers} | $_activeStreamBadge'
                                                  : '状态: $_activeStreamBadge',
                                              style: RhodesPalette.mono(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: RhodesPalette.textMain,
                                              ),
                                            ),
                                            Text(
                                              '${telemetry.videoSpecSummary} · $gpuName',
                                              style: RhodesPalette.mono(
                                                fontSize: 11,
                                                color: RhodesPalette
                                                    .accentCyanDark,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              );

                              final controlPane = _buildRightControlPanel(
                                epCount: epCount,
                                filteredCandidates: filteredCandidates,
                              );

                              if (wide) {
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(flex: 75, child: playerPane),
                                    const SizedBox(width: 18),
                                    Expanded(flex: 45, child: controlPane),
                                  ],
                                );
                              }
                              return Column(
                                children: [
                                  playerPane,
                                  const SizedBox(height: 16),
                                  controlPane,
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVideoSurface({
    required int curSec,
    required int durSec,
    required String gpuName,
    required String telemetrySpec,
  }) {
    final work = widget.item.work;
    return Container(
      color: const Color(0xFF090D14),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_isRealMedia)
            Video(
              controller: widget.controller.mpvService.videoController,
              controls: NoVideoControls,
              fill: Colors.black,
            )
          else ...[
            // 尚未起播时展示真实番剧高清剧照/模糊海报底图 + 一键起播提示
            if (work.hasLandscapeBanner || work.hasPoster)
              RhodesCachedImage(
                url: work.hasLandscapeBanner ? work.bannerUrl : work.posterUrl,
                cacheManager: widget.controller.cacheManager,
                fit: BoxFit.cover,
              ),
            BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
              child: Container(color: Colors.black.withValues(alpha: 0.52)),
            ),
            Center(
              child: _isResolvingStream
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(
                          color: RhodesPalette.accentCyan,
                        ),
                        const SizedBox(height: 14),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Text(
                            _activeStreamBadge,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          work.title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '在右侧点选任意高清磁力/字幕组片源即可边下边播，或直接加载本地 MKV/MP4',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.8),
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 10,
                          children: [
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: RhodesPalette.accentCyan,
                                foregroundColor: Colors.white,
                                shape: const StadiumBorder(),
                              ),
                              onPressed: _searchSources,
                              icon: const Icon(Icons.search_rounded, size: 16),
                              label: const Text('检索高清片源'),
                            ),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.45),
                                ),
                                shape: const StadiumBorder(),
                              ),
                              onPressed: _pickAndLoadLocalVideo,
                              icon: const Icon(
                                Icons.folder_open_rounded,
                                size: 16,
                              ),
                              label: const Text('本地视频直读'),
                            ),
                          ],
                        ),
                      ],
                    ),
            ),
          ],

          // 底部播放控制条
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 24, 14, 10),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Color(0xDE000000),
                    Color(0x73000000),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () {
                            if (_isRealMedia) {
                              widget.controller.mpvService.player.playOrPause();
                            } else {
                              _searchSources();
                            }
                          },
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: const BoxDecoration(
                              color: RhodesPalette.accentCyan,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              _realPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 4,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 12,
                            ),
                            activeTrackColor: RhodesPalette.accentCyan,
                            inactiveTrackColor:
                                Colors.white.withValues(alpha: 0.28),
                            thumbColor: RhodesPalette.accentCyan,
                          ),
                          child: Slider(
                            min: 0,
                            max: durSec.toDouble(),
                            value: curSec.clamp(0, durSec).toDouble(),
                            onChanged: (v) {
                              if (_isRealMedia) {
                                widget.controller.mpvService.player
                                    .seek(Duration(seconds: v.round()));
                              }
                            },
                            onChangeEnd: (_) => _persistCurrentProgress(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${_fmt(curSec)} / ${_fmt(durSec)}',
                        style: RhodesPalette.mono(
                          fontSize: 11.5,
                          color: Colors.white.withValues(alpha: 0.92),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          '$telemetrySpec · $gpuName',
                          overflow: TextOverflow.ellipsis,
                          style: RhodesPalette.mono(
                            fontSize: 10.5,
                            color: Colors.white.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _liveStats != null
                            ? '${_liveStats!.formattedSpeed} · ${_liveStats!.activePeers}P'
                            : _activeStreamBadge,
                        style: RhodesPalette.mono(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.accentCyan,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRightControlPanel({
    required int epCount,
    required List<TorrentSourceCandidate> filteredCandidates,
  }) {
    final embeddedSubs = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final audioTracks = _tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final subDelay = widget.controller.mpvService.subDelaySeconds;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. 番剧标题 + 发行版本筛选 (BD 原画 / WEB-DL / TV)
        _PanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.item.work.title,
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMain,
                ),
              ),
              if (widget.item.work.originalTitle.isNotEmpty)
                Text(
                  widget.item.work.originalTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: RhodesPalette.textMuted,
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: ['全部', 'BD 原画', 'WEB-DL', 'TV'].map((ed) {
                  final active = ed == _releaseFilter;
                  return MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => setState(() => _releaseFilter = ed),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: active
                              ? RhodesPalette.accentCyan
                              : Colors.white.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: active
                                ? RhodesPalette.accentCyan
                                : Colors.black.withValues(alpha: 0.06),
                          ),
                        ),
                        child: Text(
                          ed,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight:
                                active ? FontWeight.w600 : FontWeight.w500,
                            color: active
                                ? Colors.white
                                : RhodesPalette.textMuted,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // 2. 高清片源 / 字幕组选择列表（简中/繁中优先 + BD/1080p优先 + 字幕组归类）
        _PanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    '高清片源 / 字幕组',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _searchSources,
                      child: Text(
                        _isSearchingSources ? '检索中...' : '刷新检索',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.accentCyan,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_isSearchingSources)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: RhodesPalette.accentCyan,
                      ),
                    ),
                  ),
                )
              else if (filteredCandidates.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _usedSearchQuery.isNotEmpty
                            ? '用「$_usedSearchQuery」暂未命中片源（可在「我」检查代理或点击下方加载本地视频）'
                            : '暂未检索到对应 RSS 磁力源（可在「我」配置代理或 Mikan/BT RSS 域名）',
                        style: const TextStyle(
                          fontSize: 11,
                          color: RhodesPalette.textMuted,
                          height: 1.4,
                        ),
                      ),
                      if (_searchDiagnostics.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          _searchDiagnostics.take(3).join(' · '),
                          style: RhodesPalette.mono(
                            fontSize: 9.5,
                            color: RhodesPalette.textPlaceholder,
                          ),
                        ),
                      ],
                    ],
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 170),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: filteredCandidates.length.clamp(0, 18),
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, idx) {
                      final c = filteredCandidates[idx];
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => _playTorrentCandidate(c),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.88),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: Colors.black.withValues(alpha: 0.06),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: RhodesPalette.accentCyan
                                          .withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      c.subGroup,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: RhodesPalette.accentCyanDark,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  _MiniBadge(
                                    c.subtitleTag,
                                    highlight: c.isSimplified,
                                  ),
                                  const SizedBox(width: 4),
                                  _MiniBadge(
                                    '${c.releaseType} · ${c.resolution}',
                                  ),
                                  const Spacer(),
                                  Text(
                                    c.formattedSize,
                                    style: RhodesPalette.mono(fontSize: 10),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                c.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: RhodesPalette.textMain,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // 3. 选集网格
        _PanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    '选集 / EPISODES',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                  Text(
                    'EP.${_activeEp.toString().padLeft(2, '0')}',
                    style: RhodesPalette.mono(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.accentCyan,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: epCount.clamp(1, 12),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 6,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  childAspectRatio: 1.8,
                ),
                itemBuilder: (_, idx) {
                  final ep = idx + 1;
                  final active = ep == _activeEp;
                  return MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () async {
                        await _persistCurrentProgress();
                        setState(() => _activeEp = ep);
                        await _loadEpisodeMedia();
                      },
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: active
                              ? RhodesPalette.accentCyan
                              : Colors.white.withValues(alpha: 0.86),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          ep.toString().padLeft(2, '0'),
                          style: RhodesPalette.mono(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: active
                                ? Colors.white
                                : RhodesPalette.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // 4. 字幕轨 + OpenCC 一键繁转简 + 时间轴微调 + 多音轨
        _PanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    '字幕 / SUBTITLE',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _pickAndLoadExternalSubtitle,
                      child: const Text(
                        '+ 外挂 ASS/SRT',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.accentCyan,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_isRealMedia) ...[
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  initialValue: _selectedSubKey,
                  isDense: true,
                  hint: const Text('自动选择内封/外挂字幕轨',
                      style: TextStyle(fontSize: 11.5)),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.92),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: RhodesPalette.textMain,
                  ),
                  items: [
                    const DropdownMenuItem(value: 'off', child: Text('关闭字幕')),
                    ...embeddedSubs.map(
                      (t) => DropdownMenuItem(
                        value: 'emb:${t.id}',
                        child: Text(
                          '内封 · ${t.title ?? t.language ?? '轨道 ${t.id}'}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    ..._dbExternalSubs.map(
                      (s) => DropdownMenuItem(
                        value: 'ext:${s.filePath}',
                        child: Text(
                          '外挂 · ${s.label}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (v) async {
                    if (v == null) return;
                    setState(() => _selectedSubKey = v);
                    if (v == 'off') {
                      await widget.controller.mpvService.player
                          .setSubtitleTrack(SubtitleTrack.no());
                    } else if (v.startsWith('emb:')) {
                      final id = v.substring(4);
                      final track =
                          embeddedSubs.where((t) => t.id == id).firstOrNull;
                      if (track != null) {
                        await widget.controller.mpvService.player
                            .setSubtitleTrack(track);
                      }
                    } else if (v.startsWith('ext:')) {
                      await widget.controller.mpvService.loadExternalSubtitle(
                        v.substring(4),
                        applyT2s: _t2sEnabled,
                      );
                    }
                  },
                ),
              ],
              if (_isRealMedia && audioTracks.length > 1) ...[
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  initialValue: _selectedAudioId,
                  isDense: true,
                  hint: const Text('多音轨切换', style: TextStyle(fontSize: 11.5)),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.92),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: RhodesPalette.textMain,
                  ),
                  items: audioTracks
                      .map(
                        (a) => DropdownMenuItem(
                          value: a.id,
                          child: Text(
                            '音轨 · ${a.title ?? a.language ?? a.id}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (id) async {
                    if (id == null) return;
                    final t = audioTracks.where((a) => a.id == id).firstOrNull;
                    if (t != null) {
                      setState(() => _selectedAudioId = id);
                      await widget.controller.mpvService.player
                          .setAudioTrack(t);
                    }
                  },
                ),
              ],
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '一键繁转简 (OpenCC)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.textMain,
                        ),
                      ),
                      Text(
                        '仅转对话正文 · 保留全部 ASS 特效',
                        style: TextStyle(
                          fontSize: 10,
                          color: RhodesPalette.textMuted,
                        ),
                      ),
                    ],
                  ),
                  Switch(
                    value: _t2sEnabled,
                    activeThumbColor: Colors.white,
                    activeTrackColor: RhodesPalette.accentCyan,
                    onChanged: (_) => _toggleT2s(),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '时间轴 (${subDelay >= 0 ? '+' : ''}${subDelay.toStringAsFixed(1)}s)',
                    style: RhodesPalette.mono(fontSize: 10.5),
                  ),
                  Row(
                    children: [
                      _DelayBtn(label: '-0.5', onTap: () => _adjustSubDelay(-0.5)),
                      const SizedBox(width: 4),
                      _DelayBtn(label: '-0.1', onTap: () => _adjustSubDelay(-0.1)),
                      const SizedBox(width: 4),
                      _DelayBtn(label: '0', onTap: () => _adjustSubDelay(0)),
                      const SizedBox(width: 4),
                      _DelayBtn(label: '+0.1', onTap: () => _adjustSubDelay(0.1)),
                      const SizedBox(width: 4),
                      _DelayBtn(label: '+0.5', onTap: () => _adjustSubDelay(0.5)),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // 5. 全屏暗黑影院 & 加载本地视频
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: RhodesPalette.textMain,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () => _toggleCinemaMode(true),
                icon: const Icon(
                  Icons.dark_mode_outlined,
                  size: 15,
                  color: RhodesPalette.accentCyan,
                ),
                label: const Text(
                  '全屏暗黑影院',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.90),
                  foregroundColor: RhodesPalette.textMain,
                  side: BorderSide(color: Colors.black.withValues(alpha: 0.10)),
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _pickAndLoadLocalVideo,
                icon: const Icon(
                  Icons.upload_file_rounded,
                  size: 15,
                  color: RhodesPalette.accentCyan,
                ),
                label: const Text(
                  '加载本地视频',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge(this.label, {this.highlight = false});
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: highlight
            ? RhodesPalette.accentCyan
            : RhodesPalette.textMuted.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: highlight ? Colors.white : RhodesPalette.textSecondary,
        ),
      ),
    );
  }
}

class _PanelCard extends StatelessWidget {
  const _PanelCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.90)),
      ),
      child: child,
    );
  }
}

class _CyanCloseButton extends StatelessWidget {
  const _CyanCloseButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 28,
          height: 28,
          decoration: const BoxDecoration(
            color: RhodesPalette.accentCyan,
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.close_rounded, color: Colors.white, size: 17),
        ),
      ),
    );
  }
}

class _DelayBtn extends StatelessWidget {
  const _DelayBtn({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.black.withValues(alpha: 0.08)),
          ),
          child: Text(
            label,
            style: RhodesPalette.mono(
              fontSize: 10,
              color: RhodesPalette.textMain,
            ),
          ),
        ),
      ),
    );
  }
}
