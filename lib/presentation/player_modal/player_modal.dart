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
import '../../domain/models/anime_models.dart';

/// 罗德岛毛玻璃播放浮窗 + 纯黑全屏暗黑影院模式
/// - 顶部纯白标题栏（左 Play.，右亮青色圆形关闭按钮）
/// - 左侧 16:9 真实 MPV (media_kit) 画面（未绑定本地片源时提供平滑动画预览）
/// - 右侧番剧标题、画质版本标签（BD 原画 / WEB-DL）、选集、字幕轨、一键繁转简、时间轴微调与多音轨
/// - 全屏播放自动切至纯黑影院背景 (#04060A)，避免浅色界面晃眼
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

class _PlayerModalOverlayState extends State<PlayerModalOverlay>
    with SingleTickerProviderStateMixin {
  late int _activeEp;
  late String _activeEdition;
  String _demoSubMode = 'chs'; // 'chs' | 'cht' | 'bilingual'
  bool _t2sEnabled = false;
  bool _cinemaMode = false;
  bool _isRealMedia = false;

  // Demo playback state (when no local file is bound to this episode yet)
  bool _demoPlaying = true;
  int _demoPosSec = 120;
  final int _demoDurSec = 1440;
  Timer? _demoTimer;
  Timer? _persistTimer;
  late final AnimationController _canvasAnim;

  // Real MPV streams
  StreamSubscription<bool>? _playingSub;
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

  static const _sampleDialogues = [
    (
      chs: '今天的晚霞真美啊，电车好像开进了云层里。',
      cht: '今天的晚霞真美啊，電車好像開進了雲層裡。',
      jp: '今日の夕焼け綺麗だね、電車が雲の中へ走るみたい。',
    ),
    (
      chs: '下一站就是终点了，把车票好好收起来吧。',
      cht: '下一站就是終點了，把車票好好收起來吧。',
      jp: '次の駅が終点だよ、切符をちゃんとしまっておいて。',
    ),
    (
      chs: '如果明年夏天还能在这里相遇就好了。',
      cht: '如果明年夏天還能在這裡相遇就好了。',
      jp: '来年の夏もまたここで会えたらいいな。',
    ),
  ];

  @override
  void initState() {
    super.initState();
    _activeEp = widget.item.lastEpisodeNumber;
    _activeEdition = widget.item.primaryEdition;
    _demoPosSec = widget.item.lastPositionSeconds > 0
        ? widget.item.lastPositionSeconds
        : 120;
    _t2sEnabled = widget.controller.settings.defaultT2sEnabled;

    _canvasAnim = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 8),
    )..repeat();

    _bindMpvStreams();
    _loadEpisodeMedia(overridePath: widget.initialVideoPath);

    _demoTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _isRealMedia || !_demoPlaying) return;
      setState(() {
        _demoPosSec = (_demoPosSec + 1) % _demoDurSec;
      });
    });

    // 每 5 秒防归零持久化一次当前集进度（严格按 workId + episodeNumber）
    _persistTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistCurrentProgress();
    });
  }

  void _bindMpvStreams() {
    final player = widget.controller.mpvService.player;
    _playingSub = player.stream.playing.listen((v) {
      if (mounted) setState(() => _realPlaying = v);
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
    // 1. 读取该集独立保存的防归零续播秒数
    final savedProg = await widget.controller.db
        .getWatchProgress(widget.item.work.id, _activeEp);
    final resumeSec = savedProg?.positionSeconds ?? 0;

    // 2. 查询该集在数据库中登记的媒体流与外挂字幕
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
      setState(() {
        _dbExternalSubs = subs;
      });
    }

    if (targetPath != null &&
        (File(targetPath).existsSync() || targetPath.startsWith('http'))) {
      await widget.controller.mpvService.openMedia(
        targetPath,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );

      // 若存在同目录或手动附加的外挂字幕，自动挂载第一条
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
        });
      }
      await widget.controller.refreshCacheStats();
    } else {
      await widget.controller.mpvService.stopRealMedia();
      if (mounted) {
        setState(() {
          _isRealMedia = false;
          _demoPosSec = resumeSec > 0 ? resumeSec : 120;
          _demoPlaying = true;
        });
      }
    }
  }

  Future<void> _persistCurrentProgress() async {
    final pos = _isRealMedia ? _realPos.inSeconds : _demoPosSec;
    final dur = _isRealMedia ? _realDur.inSeconds : _demoDurSec;
    if (pos <= 0) return;
    await widget.controller.saveEpisodeProgress(
      workId: widget.item.work.id,
      episodeNumber: _activeEp,
      positionSeconds: pos,
      durationSeconds: dur > 0 ? dur : 1440,
      releaseType: _activeEdition,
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
    widget.onShowToast('已直出本地原画：${p.basename(file.path)}');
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
    setState(() {
      _t2sEnabled = next;
      if (!_isRealMedia && next && _demoSubMode != 'cht') {
        _demoSubMode = 'cht';
      }
    });

    if (_isRealMedia) {
      final msg =
          await widget.controller.mpvService.setTraditionalToSimplified(next);
      await widget.controller.refreshCacheStats();
      widget.onShowToast(msg);
    } else {
      widget.onShowToast(next ? '一键繁转简：已开启（完整保留 ASS 特效）' : '一键繁转简：已关闭');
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
    _demoTimer?.cancel();
    _persistTimer?.cancel();
    _playingSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _tracksSub?.cancel();
    _canvasAnim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cinema = _cinemaMode;
    final mpv = widget.controller.mpvService;
    final telemetry = mpv.telemetry;

    final curSec = _isRealMedia ? _realPos.inSeconds : _demoPosSec;
    final durSec = (_isRealMedia ? _realDur.inSeconds : _demoDurSec)
        .clamp(1, 360000);
    final isPlaying = _isRealMedia ? _realPlaying : _demoPlaying;

    // 全屏纯黑影院模式：无浅色边栏，纯黑铺满 16:9 画面 + 底部悬浮极简控制条
    if (cinema) {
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
                  isPlaying: isPlaying,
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
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                    child: Text(
                      '${widget.item.work.title}  ·  EP.${_activeEp.toString().padLeft(2, '0')}  ·  $_activeEdition',
                      style: RhodesPalette.mono(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.9),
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
                        icon: const Icon(Icons.fullscreen_exit_rounded, size: 16),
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

    // 标准罗德岛毛玻璃浮窗播放模式
    final editions = widget.item.releases.isNotEmpty
        ? widget.item.releases.map((r) => r.releaseType).toSet().toList()
        : ['BD 原画', 'WEB-DL'];
    final epCount = widget.item.episodes.isNotEmpty
        ? widget.item.episodes.length
        : 8;

    return GestureDetector(
      onTap: _handleClose,
      child: Material(
        color: Colors.transparent,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            color: const Color(0x4D0F172A),
            alignment: Alignment.center,
            padding: const EdgeInsets.all(20),
            child: GestureDetector(
              onTap: () {}, // 拦截内部点击不关闭
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 1152,
                  maxHeight: 740,
                ),
                child: FrostedGlassBox(
                  blur: 26,
                  borderRadius: BorderRadius.circular(18),
                  color: const Color(0xE0EBEFF3),
                  borderColor: const Color(0xEBFFFFFF),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x470F172A),
                      blurRadius: 72,
                      offset: Offset(0, 28),
                    ),
                  ],
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Crisp Solid WHITE Top Title Bar ('Play.' + Cyan Circular Close 'X')
                      Container(
                        color: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Play.',
                              style: RhodesPalette.mono(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: RhodesPalette.textMuted,
                              ),
                            ),
                            _CyanCloseButton(onTap: _handleClose),
                          ],
                        ),
                      ),
                      const Divider(height: 1, color: RhodesPalette.borderLight),

                      // Modal Body: Left 16:9 Player (8 cols) + Right Control Panel (4 cols)
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(22),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final wide = constraints.maxWidth >= 820;
                              final playerPane = AspectRatio(
                                aspectRatio: 16 / 9,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: _buildVideoSurface(
                                    curSec: curSec,
                                    durSec: durSec,
                                    isPlaying: isPlaying,
                                    telemetrySpec: _isRealMedia
                                        ? telemetry.videoSpecSummary
                                        : (_activeEdition == 'BD 原画'
                                            ? '1080p · HEVC 10bit · FLAC 2.0'
                                            : '1080p · H.264 8bit · AAC 2.0'),
                                  ),
                                ),
                              );

                              final controlPane = _buildRightControlPanel(
                                editions: editions,
                                epCount: epCount,
                              );

                              if (wide) {
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(flex: 8, child: playerPane),
                                    const SizedBox(width: 20),
                                    Expanded(flex: 4, child: controlPane),
                                  ],
                                );
                              }
                              return Column(
                                children: [
                                  playerPane,
                                  const SizedBox(height: 18),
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
    required bool isPlaying,
    required String telemetrySpec,
  }) {
    final dialogue =
        _sampleDialogues[(curSec ~/ 6) % _sampleDialogues.length];
    final demoMainSub = _demoSubMode == 'cht'
        ? (_t2sEnabled ? dialogue.chs : dialogue.cht)
        : dialogue.chs;
    final showBilingual = _demoSubMode == 'bilingual';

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
          else
            AnimatedBuilder(
              animation: _canvasAnim,
              builder: (_, _) => CustomPaint(
                painter: _TwilightDemoCanvasPainter(_canvasAnim.value),
              ),
            ),

          // Demo ASS Subtitle Preview (Real MPV renders native libass subtitles directly on video!)
          if (!_isRealMedia)
            Positioned(
              left: 20,
              right: 20,
              bottom: 62,
              child: IgnorePointer(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      demoMainSub,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w500,
                        shadows: [
                          Shadow(
                            color: Colors.black,
                            blurRadius: 6,
                            offset: Offset(0, 2),
                          ),
                          Shadow(
                            color: Colors.black,
                            blurRadius: 2,
                            offset: Offset(1, 1),
                          ),
                        ],
                      ),
                    ),
                    if (showBilingual) ...[
                      const SizedBox(height: 3),
                      Text(
                        dialogue.jp,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFFCCFBF1),
                          fontSize: 13,
                          shadows: [
                            Shadow(
                              color: Colors.black,
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),

          // Bottom Translucent Controls Bar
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
                    Color(0xD9000000),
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
                              setState(() => _demoPlaying = !_demoPlaying);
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
                              isPlaying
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
                              final target = v.round();
                              if (_isRealMedia) {
                                widget.controller.mpvService.player
                                    .seek(Duration(seconds: target));
                              } else {
                                setState(() => _demoPosSec = target);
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
                      Text(
                        telemetrySpec,
                        style: RhodesPalette.mono(
                          fontSize: 10.5,
                          color: Colors.white.withValues(alpha: 0.78),
                        ),
                      ),
                      Text(
                        _isRealMedia
                            ? 'MPV · ${widget.controller.mpvService.telemetry.hwdecCurrent.toUpperCase()}'
                            : 'DEMO STREAM (点右侧加载本地视频)',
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
    required List<String> editions,
    required int epCount,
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
        // 1. Title & Release Edition Pills (BD 原画 / WEB-DL)
        _PanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.item.work.title,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMain,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: editions.map((ed) {
                  final active = ed == _activeEdition;
                  return MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () {
                        setState(() => _activeEdition = ed);
                        widget.onShowToast('已切换发行版本：$ed（续播秒数保持不变）');
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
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
                            fontSize: 12,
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
        const SizedBox(height: 12),

        // 2. Episode Grid (01 ~ 08)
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
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                  Text(
                    'EP.${_activeEp.toString().padLeft(2, '0')}',
                    style: RhodesPalette.mono(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.accentCyan,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: epCount,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 2.2,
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
                        widget.onShowToast(
                          '已切换至第 ${ep.toString().padLeft(2, '0')} 集',
                        );
                      },
                      child: Container(
                        alignment: Alignment.center,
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
                          ep.toString().padLeft(2, '0'),
                          style: RhodesPalette.mono(
                            fontSize: 12,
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
        const SizedBox(height: 12),

        // 3. Subtitle Track Selector + One-Click T2S + Sub-Delay + Audio Tracks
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
                      fontSize: 11.5,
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
              const SizedBox(height: 8),

              if (!_isRealMedia)
                DropdownButtonFormField<String>(
                  initialValue: _demoSubMode,
                  isDense: true,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.92),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(
                        color: Colors.black.withValues(alpha: 0.10),
                      ),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: RhodesPalette.textMain,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'chs', child: Text('简中特效字幕 (ASS)')),
                    DropdownMenuItem(value: 'cht', child: Text('繁中特效字幕 (ASS)')),
                    DropdownMenuItem(value: 'bilingual', child: Text('双语对照')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _demoSubMode = v);
                      if (v == 'cht') {
                        widget.onShowToast('已切至繁中字幕，可点击下方「一键繁转简」');
                      }
                    }
                  },
                )
              else
                DropdownButtonFormField<String>(
                  initialValue: _selectedSubKey,
                  isDense: true,
                  hint: const Text(
                    '自动选择内封/外挂字幕轨',
                    style: TextStyle(fontSize: 12),
                  ),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.92),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    color: RhodesPalette.textMain,
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: 'off',
                      child: Text('关闭字幕'),
                    ),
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

              // 多音轨切换（当真实 MKV 含有多音轨时自动出现）
              if (_isRealMedia && audioTracks.length > 1) ...[
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _selectedAudioId,
                  isDense: true,
                  hint: const Text('音轨切换 (多音轨)', style: TextStyle(fontSize: 12)),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.92),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  style: const TextStyle(
                    fontSize: 12,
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
                      await widget.controller.mpvService.player.setAudioTrack(t);
                    }
                  },
                ),
              ],

              const SizedBox(height: 10),
              Divider(height: 1, color: Colors.black.withValues(alpha: 0.06)),
              const SizedBox(height: 10),

              // 一键繁转简开关 (OpenCC 保留 ASS 特效)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '一键繁转简',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.textMain,
                        ),
                      ),
                      Text(
                        'OpenCC 转换正文 · 完整保留 ASS 特效',
                        style: TextStyle(
                          fontSize: 10.5,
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

              const SizedBox(height: 6),
              // 时间轴微调 (sub-delay)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '时间轴微调 (${subDelay >= 0 ? '+' : ''}${subDelay.toStringAsFixed(1)}s)',
                    style: RhodesPalette.mono(
                      fontSize: 10.5,
                      color: RhodesPalette.textMuted,
                    ),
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
        const SizedBox(height: 12),

        // 4. Bottom 2 Action Buttons: Fullscreen Dark Cinema & Load Local Video
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: RhodesPalette.textMain,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 12),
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
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.88),
                  foregroundColor: RhodesPalette.textMain,
                  side: BorderSide(color: Colors.black.withValues(alpha: 0.10)),
                  padding: const EdgeInsets.symmetric(vertical: 12),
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

class _PanelCard extends StatelessWidget {
  const _PanelCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.88)),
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

/// 无本地视频时的黄昏电车动态预览画布（1:1 对齐 prototype previewCanvas）
class _TwilightDemoCanvasPainter extends CustomPainter {
  const _TwilightDemoCanvasPainter(this.progress);
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final skyPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF1E294B), Color(0xFF8E5A7A), Color(0xFFF5B57D)],
        stops: [0.0, 0.58, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, skyPaint);

    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.72, size.width, size.height * 0.28),
      Paint()..color = const Color(0xFF1E2438),
    );

    final trainW = size.width * 0.34;
    final x = ((progress * (size.width + trainW)) - trainW);
    final trainRect = Rect.fromLTWH(
      x,
      size.height * 0.56,
      trainW,
      size.height * 0.16,
    );
    canvas.drawRect(trainRect, Paint()..color = const Color(0xFF2B344D));

    final winPaint = Paint()..color = const Color(0xFFFFE8B6);
    for (int i = 0; i < 4; i++) {
      canvas.drawRect(
        Rect.fromLTWH(
          x + trainW * (0.08 + i * 0.22),
          size.height * 0.60,
          trainW * 0.15,
          size.height * 0.07,
        ),
        winPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TwilightDemoCanvasPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
