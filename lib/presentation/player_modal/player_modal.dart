import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/kazumi/kazumi_rule.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/services/magnet_source_resolver.dart';
import '../../core/streaming/torrserver_manager.dart';
import '../../domain/models/anime_models.dart';

enum PlayerSourceMode { online, bt, local }

/// V3 全窗铺满「上视频、下信息控制」独立播放页：
/// - 取消居中圆角小弹窗与灰色遮罩，直接铺满整个应用窗口（零外边距）
/// - 顶部 48px 一体化无边框顶栏：罗德岛风「← 返回」胶囊 + 简中标题 + 真实显卡/硬解状态（未播放显示 RTX 4060 · 待命）+ 窗口按钮
/// - 上方：宽幅 16:9 影院主播放区（含音量、倍速、上/下一集、真全屏纯黑影院模式 ESC 退出）
/// - 下方（平滑纵向滚动）：
///   1. 标题 + 三大片源模式切换（在线纯净源[默认] | 高清 BT(TorrServer) | 本地直读）+ 加载本地视频
///   2. 宽幅选集网格（每行 10–14 集，超长自动区间折叠）+ Kazumi 规则/线路选择 或 BT 字幕组列表
///   3. 字幕工具栏（外挂 ASS/SRT + OpenCC 一键繁转简 + sub-delay 微调 + 多音轨）与实时状态日志条
class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.controller,
    required this.item,
    this.initialVideoPath,
    required this.onBack,
    required this.onOpenRuleManager,
    required this.onShowToast,
    required this.onMinimizeWindow,
    required this.onToggleMaximizeWindow,
    required this.onCloseApp,
    required this.isWindowMaximized,
  });

  final AppController controller;
  final AnimeShowcaseItem item;
  final String? initialVideoPath;
  final VoidCallback onBack;
  final VoidCallback onOpenRuleManager;
  final ValueChanged<String> onShowToast;
  final VoidCallback onMinimizeWindow;
  final VoidCallback onToggleMaximizeWindow;
  final VoidCallback onCloseApp;
  final bool isWindowMaximized;

  @override
  State<PlayerPage> createState() => PlayerPageState();
}

class PlayerPageState extends State<PlayerPage> {
  late PlayerSourceMode _sourceMode;
  late int _activeEp;
  bool _t2sEnabled = false;
  bool _cinemaMode = false;
  bool _isRealMedia = false;

  // Player controls state
  double _volume = 100.0;
  bool _muted = false;
  double _playbackRate = 1.0;

  // Pipeline status & error (never silent!)
  String _pipelineStatus = '准备就绪';
  String? _pipelineError;
  bool _isBusy = false;

  // ==================== Mode 1: Online Pure Kazumi Rules ====================
  int _selectedRuleIndex = 0;
  List<KazumiSearchHit> _onlineHits = const [];
  int _selectedHitIndex = 0;
  List<KazumiChapterRoad> _onlineRoads = const [];
  int _selectedRoadIndex = 0;
  int _selectedChunkIndex = 0; // 24集分段折叠
  String? _activeOnlinePlayPageUrl;

  // ==================== Mode 2: BT TorrServer ====================
  String _releaseFilter = '全部';
  List<TorrentSourceCandidate> _btCandidates = const [];
  String _btUsedQuery = '';
  String? _activeTorrHash;
  TorrServerLiveStats? _liveStats;

  // ==================== Mode 3: Local Direct ====================
  List<MediaStream> _localStreams = const [];

  // MPV streams
  Timer? _persistTimer;
  Timer? _statsTimer;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<Tracks>? _tracksSub;

  bool _realPlaying = false;
  bool _isMpvBuffering = false;
  Duration _realPos = Duration.zero;
  Duration _realDur = const Duration(seconds: 1440);
  Tracks _tracks = const Tracks();
  String? _selectedSubKey;
  String? _selectedAudioId;
  List<SubtitleTrackModel> _dbExternalSubs = const [];

  /// 供顶层键盘监听调用：若处于全屏纯黑影院模式，先退出影院模式；否则保存进度并退出播放页
  bool handleEscapeKey() {
    if (_cinemaMode) {
      unawaited(_toggleCinemaMode(false));
      return true;
    }
    unawaited(_handleBack());
    return true;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerUpdated);

    _activeEp = widget.item.lastEpisodeNumber;
    _t2sEnabled = widget.controller.settings.defaultT2sEnabled;

    // 默认首选「在线纯净源」；若用户从本地直读进入则切至「本地直读」
    _sourceMode = widget.initialVideoPath != null
        ? PlayerSourceMode.local
        : PlayerSourceMode.online;

    _bindMpvStreams();
    _bootstrapInitialMode();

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

  void _onControllerUpdated() {
    if (mounted) setState(() {});
  }

  void _bindMpvStreams() {
    final player = widget.controller.mpvService.player;
    _playingSub = player.stream.playing.listen((v) {
      if (mounted) {
        setState(() {
          _realPlaying = v;
          if (v) _pipelineError = null;
        });
      }
    });
    _bufferingSub = player.stream.buffering.listen((b) {
      if (mounted) setState(() => _isMpvBuffering = b);
    });
    _errorSub = player.stream.error.listen((err) {
      if (mounted && err.trim().isNotEmpty) {
        setState(() {
          _pipelineError = 'MPV 播放异常：$err';
          _pipelineStatus = 'MPV 播放出错（可切换线路重试）';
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

  Future<void> _bootstrapInitialMode() async {
    await _loadSavedSubtitlesAndLocalStreams();
    if (widget.initialVideoPath != null) {
      await _openLocalMedia(widget.initialVideoPath!);
      return;
    }

    // 1. 若已有本地绑定文件且处于本地模式，直接播放；否则默认优先在线纯净源
    if (_sourceMode == PlayerSourceMode.online) {
      final rules = widget.controller.enabledKazumiRules;
      if (rules.isNotEmpty) {
        await _loadOnlineRuleAt(0);
      } else {
        setState(() {
          _pipelineStatus =
              '尚未导入 Kazumi 在线规则：可点击下方「导入在线规则」，或切换至「高清 BT / 本地直读」';
        });
      }
    }
  }

  Future<void> _loadSavedSubtitlesAndLocalStreams() async {
    final streams = await widget.controller.db
        .getStreamsForWorkEpisode(widget.item.work.id, _activeEp);
    final subs = await widget.controller.db
        .getSubtitlesForWorkEpisode(widget.item.work.id, _activeEp);
    if (mounted) {
      setState(() {
        _localStreams = streams;
        _dbExternalSubs = subs;
      });
    }
  }

  // ==================== MODE 1: KAZUMI ONLINE PURE RULES ====================

  Future<void> _loadOnlineRuleAt(int ruleIdx) async {
    final rules = widget.controller.enabledKazumiRules;
    if (rules.isEmpty || ruleIdx < 0 || ruleIdx >= rules.length) return;

    final rule = rules[ruleIdx];
    setState(() {
      _selectedRuleIndex = ruleIdx;
      _onlineHits = const [];
      _onlineRoads = const [];
      _selectedHitIndex = 0;
      _selectedRoadIndex = 0;
      _selectedChunkIndex = 0;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在在线规则「${rule.name}」中搜索「${widget.item.work.title}」...';
    });

    try {
      final hits = await widget.controller.searchOnlineWithKazumiRule(
        rule: rule,
        work: widget.item.work,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );

      if (!mounted) return;
      if (hits.isEmpty) {
        setState(() {
          _isBusy = false;
          _pipelineStatus = '规则「${rule.name}」未搜到该番剧，可切换其他规则或高清 BT 源';
        });
        return;
      }

      setState(() {
        _onlineHits = hits;
        _selectedHitIndex = 0;
        _pipelineStatus =
            '已命中「${hits.first.title}」（共 ${hits.length} 项），正在拉取线路与选集...';
      });

      await _loadRoadsForHit(rule, hits.first);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '规则「${rule.name}」搜索失败：$e';
          _pipelineStatus = '在线规则检索失败，可点击切换下一条规则';
        });
      }
    }
  }

  Future<void> _loadRoadsForHit(KazumiRule rule, KazumiSearchHit hit) async {
    setState(() {
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在解析「${hit.title}」的播放线路与选集...';
    });
    try {
      final roads = await widget.controller.fetchOnlineRoads(
        rule: rule,
        detailUrl: hit.detailUrl,
      );
      if (!mounted) return;
      setState(() {
        _onlineRoads = roads;
        _selectedRoadIndex = 0;
        _selectedChunkIndex = 0;
        _isBusy = false;
        _pipelineStatus = roads.isEmpty
            ? '未从该详情页解析出选集（可在规则管理中检查 chapterRoads XPath）'
            : '已解析 ${roads.length} 条线路，共 ${roads.first.chapters.length} 集，点击任意集数即可后台嗅探起播';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '拉取选集失败：$e';
          _pipelineStatus = '拉取详情页失败';
        });
      }
    }
  }

  Future<void> _playOnlineChapter(KazumiChapter chapter) async {
    final rules = widget.controller.enabledKazumiRules;
    if (rules.isEmpty || _selectedRuleIndex >= rules.length) return;
    final rule = rules[_selectedRuleIndex];

    await _persistCurrentProgress();
    setState(() {
      _activeEp = chapter.index;
      _activeOnlinePlayPageUrl = chapter.playPageUrl;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus =
          '正在准备第 ${chapter.index.toString().padLeft(2, '0')} 集「${chapter.title}」...';
    });

    try {
      if (_activeTorrHash != null) {
        await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
        _activeTorrHash = null;
        _liveStats = null;
      }

      final sniffed = await widget.controller.sniffOnlineChapter(
        rule: rule,
        playPageUrl: chapter.playPageUrl,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );

      final savedProg = await widget.controller.db
          .getWatchProgress(widget.item.work.id, _activeEp);
      final resumeSec = savedProg?.positionSeconds ?? 0;

      if (mounted) {
        setState(() {
          _isRealMedia = true;
          _pipelineStatus =
              '已捕获纯净视频流 (${sniffed.elapsedMs}ms)，MPV (RTX 4060) 正在起播...';
        });
      }

      await widget.controller.mpvService.openMedia(
        sniffed.streamUrl,
        httpHeaders: sniffed.headers,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );

      await _loadSavedSubtitlesAndLocalStreams();
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineStatus =
              '在线纯净源播放中 · ${rule.name} · ${chapter.title}（已销毁后台嗅探器释放内存）';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '第 ${chapter.index} 集嗅探/起播失败：$e';
          _pipelineStatus = '当前线路未能捕获纯净视频流，可点击「切下一线路/规则」重试';
        });
      }
    }
  }

  Future<void> _switchToNextOnlineRoute() async {
    // 优先切换同一规则下的下一条线路
    if (_onlineRoads.length > 1 &&
        _selectedRoadIndex + 1 < _onlineRoads.length) {
      setState(() {
        _selectedRoadIndex++;
        _selectedChunkIndex = 0;
        _pipelineError = null;
        _pipelineStatus = '已切换至 ${_onlineRoads[_selectedRoadIndex].roadName}';
      });
      return;
    }
    // 否则切换下一条启用的 Kazumi 规则
    final rules = widget.controller.enabledKazumiRules;
    if (rules.length > 1) {
      final nextIdx = (_selectedRuleIndex + 1) % rules.length;
      await _loadOnlineRuleAt(nextIdx);
      return;
    }
    widget.onShowToast('暂无更多可用线路，可切换至高清 BT 源或导入更多规则');
  }

  // ==================== MODE 2: BT TORRSERVER ====================

  Future<void> _searchBtSources() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在跨 Mikan / ACG.RIP / DMHY 检索高清简中 BT 片源...';
    });
    try {
      final res = await widget.controller.searchTorrentSources(
        work: widget.item.work,
        targetEpisode: _activeEp,
        onProgress: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );
      if (mounted) {
        setState(() {
          _btCandidates = res.candidates;
          _btUsedQuery = res.usedQuery;
          _isBusy = false;
          _pipelineStatus = res.candidates.isEmpty
              ? '关键词「${res.usedQuery}」未找到 BT 源（可在「我」检查代理）'
              : '已找到 ${res.candidates.length} 条高清 BT 源（关键词「${res.usedQuery}」），点击即播';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = 'BT 检索失败：$e';
        });
      }
    }
  }

  Future<void> _playBtCandidate(TorrentSourceCandidate c) async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在连接本机 127.0.0.1 TorrServer...';
    });
    try {
      if (_activeTorrHash != null) {
        await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
      }
      final streamInfo = await widget.controller.resolveTorrServerStream(
        candidate: c,
        targetEpisode: _activeEp,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );
      final savedProg = await widget.controller.db
          .getWatchProgress(widget.item.work.id, _activeEp);
      final resumeSec = savedProg?.positionSeconds ?? 0;

      if (mounted) {
        setState(() {
          _activeTorrHash = streamInfo.hash;
          _isRealMedia = true;
          _pipelineStatus =
              'TorrServer 127.0.0.1:${streamInfo.boundPort} 起流中 (${streamInfo.formattedSize})...';
        });
      }

      await widget.controller.mpvService.openMedia(
        streamInfo.streamUrl,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );

      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineStatus =
              'BT 流式播放中 · ${c.subGroup} [${c.subtitleTag}] (${streamInfo.formattedSize})';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = 'TorrServer 起流失败：$e';
          _pipelineStatus = 'BT 流式播放失败，可尝试切换其他发布组或在线纯净源';
        });
      }
    }
  }

  // ==================== MODE 3: LOCAL DIRECT ====================

  Future<void> _openLocalMedia(String filePath) async {
    final savedProg = await widget.controller.db
        .getWatchProgress(widget.item.work.id, _activeEp);
    final resumeSec = savedProg?.positionSeconds ?? 0;

    setState(() {
      _sourceMode = PlayerSourceMode.local;
      _pipelineError = null;
      _pipelineStatus = '正在本地原画直出：${p.basename(filePath)}';
    });

    await widget.controller.mpvService.openMedia(
      filePath,
      startPositionSeconds: resumeSec,
      autoPlay: true,
    );

    final autoSub = _dbExternalSubs.isNotEmpty
        ? _dbExternalSubs.first.filePath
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
        _pipelineStatus = '本地原画直出中 · ${p.basename(filePath)}';
      });
    }
  }

  Future<void> _pickLocalVideo() async {
    const group = XTypeGroup(
      label: '高清动漫视频',
      extensions: ['mkv', 'mp4', 'webm', 'm4v', 'mov', 'ts', 'm2ts'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.controller.ingestLocalVideoFile(file.path);
    await _loadSavedSubtitlesAndLocalStreams();
    await _openLocalMedia(file.path);
    widget.onShowToast('已加载本地原画：${p.basename(file.path)}');
  }

  Future<void> _pickExternalSubtitle() async {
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
      widget.onShowToast(next ? '一键繁转简已预开启' : '一键繁转简已关闭');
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

  Future<void> _stepEpisode(int delta) async {
    if (_sourceMode == PlayerSourceMode.online && _onlineRoads.isNotEmpty) {
      final chapters = _onlineRoads[_selectedRoadIndex].chapters;
      final curIdx = chapters.indexWhere((c) => c.index == _activeEp);
      final nextIdx =
          (curIdx < 0 ? 0 : curIdx + delta).clamp(0, chapters.length - 1);
      await _playOnlineChapter(chapters[nextIdx]);
      return;
    }
    final maxEp = widget.item.work.totalEpisodes.clamp(1, 999);
    final nextEp = (_activeEp + delta).clamp(1, maxEp);
    if (nextEp == _activeEp) return;
    await _persistCurrentProgress();
    setState(() => _activeEp = nextEp);
    await _loadSavedSubtitlesAndLocalStreams();
    if (_sourceMode == PlayerSourceMode.bt) {
      await _searchBtSources();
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
      releaseType: _sourceMode == PlayerSourceMode.online
          ? '在线纯净源'
          : (_releaseFilter == '全部' ? 'BD 原画' : _releaseFilter),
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

  Future<void> _handleBack() async {
    await _persistCurrentProgress();
    if (_cinemaMode) {
      await _toggleCinemaMode(false);
    }
    await widget.controller.mpvService.stopRealMedia();
    if (_activeTorrHash != null) {
      await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
      _activeTorrHash = null;
    }
    widget.onBack();
  }

  String _fmt(int sec) {
    final s = sec < 0 ? 0 : sec;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  String _shortGpuLabel(String raw) {
    if (raw.toUpperCase().contains('4060')) return 'RTX 4060';
    if (raw.toUpperCase().contains('NVIDIA')) return 'NVIDIA 独显';
    return raw.isNotEmpty ? raw : 'GPU';
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdated);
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
    final telemetry = widget.controller.mpvService.telemetry;
    final gpuShort = _shortGpuLabel(
      telemetry.activeRendererGpu.isNotEmpty
          ? telemetry.activeRendererGpu
          : widget.controller.gpuInfo.preferredAdapter,
    );
    // 严格修正显卡状态：未开播显示“RTX 4060 · 待命”，开播后显示真实 hwdec
    final gpuStatusBadge = '$gpuShort · ${telemetry.hwdecCurrent}';

    final curSec = _realPos.inSeconds;
    final durSec = _realDur.inSeconds.clamp(1, 360000);

    // 1. 真全屏纯黑影院模式（零浅色边栏，ESC 退出）
    if (_cinemaMode) {
      return Material(
        color: RhodesPalette.cinemaBackdrop,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: _buildVideoViewport(
                  curSec: curSec,
                  durSec: durSec,
                  gpuStatusBadge: gpuStatusBadge,
                ),
              ),
            ),
            Positioned(
              top: 16,
              left: 20,
              right: 20,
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
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Text(
                      '${widget.item.work.title} · EP.${_activeEp.toString().padLeft(2, '0')} · $gpuStatusBadge',
                      style: RhodesPalette.mono(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.92),
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor:
                          RhodesPalette.accentCyan.withValues(alpha: 0.18),
                      foregroundColor: RhodesPalette.accentCyan,
                      side: BorderSide(
                        color: RhodesPalette.accentCyan.withValues(alpha: 0.5),
                      ),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: () => _toggleCinemaMode(false),
                    icon: const Icon(Icons.fullscreen_exit_rounded, size: 16),
                    label: const Text(
                      '退出全屏暗黑影院 (ESC)',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final screenH = MediaQuery.sizeOf(context).height;
    // 上方宽幅 16:9 播放区高度：保证视觉绝对主角，同时首屏露出下方标题/模式条边缘
    final stageHeight = math.max(380.0, math.min(screenH - 175.0, 680.0));

    return Material(
      color: RhodesPalette.bgCanvas,
      child: RhodesGlobalCanvas(
        child: Column(
          children: [
            // ==================== 顶部 48px 一体化无边框播放顶栏 ====================
            FrostedGlassBox(
              blur: 22,
              borderRadius: BorderRadius.zero,
              showHorizontalBorder: false,
              color: const Color(0xD4F8FAFC),
              borderColor: const Color(0xEBFFFFFF),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x0D1C242B),
                  blurRadius: 16,
                  offset: Offset(0, 2),
                ),
              ],
              child: SizedBox(
                height: 48,
                child: Padding(
                  padding: const EdgeInsets.only(left: 16, right: 12),
                  child: Row(
                    children: [
                      // 罗德岛风「← 返回」胶囊
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: _handleBack,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: RhodesPalette.accentCyan,
                              borderRadius: BorderRadius.circular(999),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x2818C8C4),
                                  blurRadius: 8,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_back_rounded,
                                  size: 15,
                                  color: Colors.white,
                                ),
                                SizedBox(width: 5),
                                Text(
                                  '返回',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),

                      // 番剧简中标题 + 集数
                      Flexible(
                        child: Text(
                          '${widget.item.work.title}  ·  EP.${_activeEp.toString().padLeft(2, '0')}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.textMain,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),

                      // 显卡与硬解状态徽标（未播放：RTX 4060 · 待命）
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color:
                              RhodesPalette.accentCyan.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          gpuStatusBadge,
                          style: RhodesPalette.mono(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.accentCyanDark,
                          ),
                        ),
                      ),

                      // 中间可拖动区域
                      const Expanded(
                        child: DragToMoveArea(child: SizedBox(height: 48)),
                      ),

                      // 窗口控制按钮
                      if (Platform.isWindows ||
                          Platform.isLinux ||
                          Platform.isMacOS) ...[
                        _TopBarWinBtn(
                          icon: Icons.remove_rounded,
                          tooltip: '最小化',
                          onTap: widget.onMinimizeWindow,
                        ),
                        const SizedBox(width: 3),
                        _TopBarWinBtn(
                          icon: widget.isWindowMaximized
                              ? Icons.filter_none_rounded
                              : Icons.crop_square_rounded,
                          iconSize: widget.isWindowMaximized ? 13 : 14,
                          tooltip: widget.isWindowMaximized ? '还原' : '最大化',
                          onTap: widget.onToggleMaximizeWindow,
                        ),
                        const SizedBox(width: 3),
                        _TopBarWinBtn(
                          icon: Icons.close_rounded,
                          tooltip: '关闭并自动清理缓存',
                          isClose: true,
                          onTap: widget.onCloseApp,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),

            // ==================== 主体：上宽幅 16:9 播放区 + 下可滚动信息控制区 ====================
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 48),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. 上方：全宽影院级 16:9 主播放区（视觉绝对主角）
                    Container(
                      height: stageHeight,
                      color: const Color(0xFF06090F),
                      alignment: Alignment.center,
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: _buildVideoViewport(
                          curSec: curSec,
                          durSec: durSec,
                          gpuStatusBadge: gpuStatusBadge,
                        ),
                      ),
                    ),

                    // 2. 下方：横向罗德岛毛玻璃信息与控制卡片区
                    Padding(
                      padding: const EdgeInsets.fromLTRB(28, 20, 28, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // (1) 标题与三大片源模式切换条
                          _buildHeaderAndModeCard(),
                          const SizedBox(height: 16),

                          // (2) 选集网格与片源/线路选择区
                          _buildSourceAndEpisodesCard(),
                          const SizedBox(height: 16),

                          // (3) 字幕工具栏与实时状态日志条
                          _buildSubtitleAndTelemetryCard(
                            telemetrySpec: telemetry.videoSpecSummary,
                            gpuStatusBadge: gpuStatusBadge,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== VIDEO VIEWPORT + COMPLETE HUD ====================

  Widget _buildVideoViewport({
    required int curSec,
    required int durSec,
    required String gpuStatusBadge,
  }) {
    final work = widget.item.work;
    return Container(
      color: const Color(0xFF06090F),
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
            if (work.hasPoster || work.hasLandscapeBanner)
              Opacity(
                opacity: 0.28,
                child: RhodesCachedImage(
                  url: work.hasLandscapeBanner ? work.bannerUrl : work.posterUrl,
                  cacheManager: widget.controller.cacheManager,
                  fit: BoxFit.cover,
                ),
              ),
            Center(
              child: _isBusy
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(
                          color: RhodesPalette.accentCyan,
                        ),
                        const SizedBox(height: 14),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 28),
                          child: Text(
                            _pipelineStatus,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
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
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Text(
                            _pipelineStatus,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.82),
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            if (_sourceMode == PlayerSourceMode.online &&
                                widget.controller.enabledKazumiRules.isEmpty)
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: RhodesPalette.accentCyan,
                                  foregroundColor: Colors.white,
                                  shape: const StadiumBorder(),
                                ),
                                onPressed: widget.onOpenRuleManager,
                                icon: const Icon(
                                  Icons.extension_outlined,
                                  size: 16,
                                ),
                                label: const Text('导入 Kazumi 在线规则'),
                              ),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.42),
                                ),
                                shape: const StadiumBorder(),
                              ),
                              onPressed: () {
                                setState(
                                  () => _sourceMode = PlayerSourceMode.bt,
                                );
                                _searchBtSources();
                              },
                              icon: const Icon(Icons.bolt_rounded, size: 16),
                              label: const Text('检索高清 BT 源'),
                            ),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.42),
                                ),
                                shape: const StadiumBorder(),
                              ),
                              onPressed: _pickLocalVideo,
                              icon: const Icon(
                                Icons.folder_open_rounded,
                                size: 16,
                              ),
                              label: const Text('加载本地视频'),
                            ),
                          ],
                        ),
                      ],
                    ),
            ),
          ],

          // Bottom Playback HUD Bar
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 26, 16, 10),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Color(0xE0000000),
                    Color(0x73000000),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Progress slider row
                  Row(
                    children: [
                      Text(
                        _fmt(curSec),
                        style: RhodesPalette.mono(
                          fontSize: 11,
                          color: Colors.white.withValues(alpha: 0.9),
                        ),
                      ),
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
                      Text(
                        _fmt(durSec),
                        style: RhodesPalette.mono(
                          fontSize: 11,
                          color: Colors.white.withValues(alpha: 0.9),
                        ),
                      ),
                    ],
                  ),

                  // Bottom buttons row: Play/Pause, Prev/Next, Volume, Speed, Fullscreen Cinema
                  Row(
                    children: [
                      _HudIconBtn(
                        icon: Icons.skip_previous_rounded,
                        tooltip: '上一集',
                        onTap: () => _stepEpisode(-1),
                      ),
                      const SizedBox(width: 6),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () {
                            if (_isRealMedia) {
                              widget.controller.mpvService.player.playOrPause();
                            }
                          },
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: const BoxDecoration(
                              color: RhodesPalette.accentCyan,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              _realPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      _HudIconBtn(
                        icon: Icons.skip_next_rounded,
                        tooltip: '下一集',
                        onTap: () => _stepEpisode(1),
                      ),
                      const SizedBox(width: 14),

                      // Volume mute + slider
                      _HudIconBtn(
                        icon: _muted || _volume == 0
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        tooltip: '静音切换',
                        onTap: () {
                          setState(() => _muted = !_muted);
                          widget.controller.mpvService
                              .setVolume(_muted ? 0 : _volume);
                        },
                      ),
                      SizedBox(
                        width: 86,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 5,
                            ),
                            activeTrackColor: RhodesPalette.accentCyan,
                            inactiveTrackColor:
                                Colors.white.withValues(alpha: 0.25),
                            thumbColor: Colors.white,
                          ),
                          child: Slider(
                            min: 0,
                            max: 100,
                            value: _muted ? 0 : _volume,
                            onChanged: (v) {
                              setState(() {
                                _volume = v;
                                _muted = v == 0;
                              });
                              widget.controller.mpvService.setVolume(v);
                            },
                          ),
                        ),
                      ),
                      const Spacer(),

                      // Playback Speed selector
                      PopupMenuButton<double>(
                        tooltip: '播放倍速',
                        onSelected: (rate) {
                          setState(() => _playbackRate = rate);
                          widget.controller.mpvService.setRate(rate);
                        },
                        itemBuilder: (_) => const [0.75, 1.0, 1.25, 1.5, 2.0]
                            .map(
                              (r) => PopupMenuItem<double>(
                                value: r,
                                child: Text('${r}x'),
                              ),
                            )
                            .toList(),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${_playbackRate}x',
                            style: RhodesPalette.mono(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),

                      // Fullscreen Dark Cinema button
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => _toggleCinemaMode(!_cinemaMode),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: RhodesPalette.accentCyan
                                  .withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: RhodesPalette.accentCyan
                                    .withValues(alpha: 0.55),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _cinemaMode
                                      ? Icons.fullscreen_exit_rounded
                                      : Icons.fullscreen_rounded,
                                  size: 16,
                                  color: RhodesPalette.accentCyan,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  _cinemaMode ? '退出影院' : '纯黑全屏',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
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

  // ==================== BELOW VIDEO CARD 1: TITLE & 3-MODE SWITCHER ====================

  Widget _buildHeaderAndModeCard() {
    final work = widget.item.work;
    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.circular(18),
      color: const Color(0xCCFFFFFF),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 12,
        spacing: 16,
        children: [
          // Left: Title & original title
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        work.title,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textMain,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: RhodesPalette.accentGold.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '★ ${work.score}',
                        style: RhodesPalette.mono(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.accentAmber,
                        ),
                      ),
                    ),
                  ],
                ),
                if (work.originalTitle.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    '${work.originalTitle} · ${work.year}年 · 全${work.totalEpisodes}集',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),

          // Right: 3-Mode Source Switcher Pills + Quick Local File Button
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _ModePill(
                label: '在线纯净源（默认）',
                active: _sourceMode == PlayerSourceMode.online,
                onTap: () {
                  setState(() => _sourceMode = PlayerSourceMode.online);
                  if (_onlineRoads.isEmpty &&
                      widget.controller.enabledKazumiRules.isNotEmpty) {
                    _loadOnlineRuleAt(_selectedRuleIndex);
                  }
                },
              ),
              _ModePill(
                label: '高清 BT（TorrServer）',
                active: _sourceMode == PlayerSourceMode.bt,
                onTap: () {
                  setState(() => _sourceMode = PlayerSourceMode.bt);
                  if (_btCandidates.isEmpty) {
                    _searchBtSources();
                  }
                },
              ),
              _ModePill(
                label: '本地直读',
                active: _sourceMode == PlayerSourceMode.local,
                onTap: () =>
                    setState(() => _sourceMode = PlayerSourceMode.local),
              ),
              const SizedBox(width: 4),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: RhodesPalette.textMain,
                  shape: const StadiumBorder(),
                  side: BorderSide(color: Colors.black.withValues(alpha: 0.10)),
                ),
                onPressed: _pickLocalVideo,
                icon: const Icon(
                  Icons.upload_file_rounded,
                  size: 15,
                  color: RhodesPalette.accentCyan,
                ),
                label: const Text(
                  '加载本地视频',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ==================== BELOW VIDEO CARD 2: EPISODES & ROUTES ====================

  Widget _buildSourceAndEpisodesCard() {
    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.circular(18),
      color: const Color(0xC7FFFFFF),
      padding: const EdgeInsets.all(20),
      child: switch (_sourceMode) {
        PlayerSourceMode.online => _buildOnlineRulesAndEpisodes(),
        PlayerSourceMode.bt => _buildBtSourcesAndEpisodes(),
        PlayerSourceMode.local => _buildLocalFilesPane(),
      },
    );
  }

  Widget _buildOnlineRulesAndEpisodes() {
    final rules = widget.controller.enabledKazumiRules;
    if (rules.isEmpty) {
      return Row(
        children: [
          const Icon(
            Icons.extension_outlined,
            size: 28,
            color: RhodesPalette.accentCyan,
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '尚未导入在线纯净源规则（Kazumi JSON）',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMain,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  '导入你自己的 Kazumi JSON 规则后，点选任意集数将通过后台隐藏 WebView2 无感嗅探纯净视频流并移交 RTX 4060 MPV 播放。',
                  style: TextStyle(
                    fontSize: 12,
                    color: RhodesPalette.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: RhodesPalette.accentCyan,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: const StadiumBorder(),
            ),
            onPressed: widget.onOpenRuleManager,
            icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
            label: const Text('管理 / 导入规则'),
          ),
        ],
      );
    }

    final safeRuleIdx = _selectedRuleIndex.clamp(0, rules.length - 1);
    final activeChapters = _onlineRoads.isNotEmpty
        ? _onlineRoads[_selectedRoadIndex.clamp(0, _onlineRoads.length - 1)]
            .chapters
        : const <KazumiChapter>[];

    // 每 24 集分段折叠
    const chunkSize = 24;
    final chunkCount =
        activeChapters.isEmpty ? 0 : (activeChapters.length / chunkSize).ceil();
    final safeChunk =
        chunkCount == 0 ? 0 : _selectedChunkIndex.clamp(0, chunkCount - 1);
    final chunkChapters = activeChapters.isEmpty
        ? const <KazumiChapter>[]
        : activeChapters.sublist(
            safeChunk * chunkSize,
            math.min((safeChunk + 1) * chunkSize, activeChapters.length),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 规则站点切换行 + 切下一线路 + 管理规则入口
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              '规则站点：',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMuted,
              ),
            ),
            ...List.generate(rules.length, (i) {
              final r = rules[i];
              final active = i == safeRuleIdx;
              return _SmallPill(
                label: r.name,
                active: active,
                onTap: () => _loadOnlineRuleAt(i),
              );
            }),
            const SizedBox(width: 8),
            _SmallPill(
              label: '切下一线路/规则',
              onTap: _switchToNextOnlineRoute,
            ),
            _SmallPill(
              label: '规则管理',
              onTap: widget.onOpenRuleManager,
            ),
          ],
        ),

        // 命中多条搜索结果时允许切换条目
        if (_onlineHits.length > 1) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                '匹配条目：',
                style: TextStyle(
                  fontSize: 11.5,
                  color: RhodesPalette.textMuted,
                ),
              ),
              ...List.generate(math.min(_onlineHits.length, 6), (i) {
                final hit = _onlineHits[i];
                return _SmallPill(
                  label: hit.title,
                  active: i == _selectedHitIndex,
                  onTap: () {
                    setState(() => _selectedHitIndex = i);
                    _loadRoadsForHit(rules[safeRuleIdx], hit);
                  },
                );
              }),
            ],
          ),
        ],

        // 线路切换行
        if (_onlineRoads.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                '播放线路：',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: RhodesPalette.textMuted,
                ),
              ),
              ...List.generate(_onlineRoads.length, (i) {
                return _SmallPill(
                  label: _onlineRoads[i].roadName,
                  active: i == _selectedRoadIndex,
                  onTap: () => setState(() {
                    _selectedRoadIndex = i;
                    _selectedChunkIndex = 0;
                  }),
                );
              }),
            ],
          ),
        ],

        const SizedBox(height: 14),
        // 区间折叠页签（超过 24 集自动出现）
        if (chunkCount > 1) ...[
          Wrap(
            spacing: 6,
            children: List.generate(chunkCount, (c) {
              final start = c * chunkSize + 1;
              final end = math.min((c + 1) * chunkSize, activeChapters.length);
              return _SmallPill(
                label:
                    '${start.toString().padLeft(2, '0')}–${end.toString().padLeft(2, '0')}',
                active: c == safeChunk,
                onTap: () => setState(() => _selectedChunkIndex = c),
              );
            }),
          ),
          const SizedBox(height: 10),
        ],

        // 宽幅选集网格（每行 10–14 集）
        if (chunkChapters.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              _isBusy ? '正在加载在线选集...' : '当前规则未返回选集，请切换上方其他规则站点或切至「高清 BT」',
              style: const TextStyle(
                fontSize: 12,
                color: RhodesPalette.textMuted,
              ),
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: chunkChapters.map((ch) {
              final active = ch.playPageUrl == _activeOnlinePlayPageUrl;
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => _playOnlineChapter(ch),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    constraints: const BoxConstraints(minWidth: 74),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: active
                          ? RhodesPalette.accentCyan
                          : Colors.white.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: active
                            ? RhodesPalette.accentCyan
                            : Colors.black.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Text(
                      ch.title,
                      textAlign: TextAlign.center,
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
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildBtSourcesAndEpisodes() {
    final epCount = widget.item.work.totalEpisodes.clamp(1, 36);
    final filtered = _releaseFilter == '全部'
        ? _btCandidates
        : _btCandidates.where((c) => c.releaseType == _releaseFilter).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 选集横排
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '选集 / EPISODES (当前 EP.${_activeEp.toString().padLeft(2, '0')})',
              style: RhodesPalette.mono(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMuted,
              ),
            ),
            Wrap(
              spacing: 6,
              children: [
                ...['全部', 'BD 原画', 'WEB-DL', 'TV'].map(
                  (ed) => _SmallPill(
                    label: ed,
                    active: ed == _releaseFilter,
                    onTap: () => setState(() => _releaseFilter = ed),
                  ),
                ),
                _SmallPill(
                  label: _isBusy ? '检索中...' : '刷新 BT 检索',
                  onTap: _searchBtSources,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: List.generate(epCount, (i) {
            final ep = i + 1;
            final active = ep == _activeEp;
            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () async {
                  await _persistCurrentProgress();
                  setState(() => _activeEp = ep);
                  await _searchBtSources();
                },
                child: Container(
                  width: 54,
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: active
                        ? RhodesPalette.accentCyan
                        : Colors.white.withValues(alpha: 0.90),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: active
                          ? RhodesPalette.accentCyan
                          : Colors.black.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Text(
                    ep.toString().padLeft(2, '0'),
                    style: RhodesPalette.mono(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: active ? Colors.white : RhodesPalette.textSecondary,
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 16),
        const Divider(height: 1, color: RhodesPalette.hairline),
        const SizedBox(height: 12),

        // 字幕组磁力源 2 列横向网格
        if (filtered.isEmpty)
          Text(
            _btUsedQuery.isNotEmpty
                ? '用「$_btUsedQuery」暂未检索到 BT 磁力源（可在「我」检查代理设置）'
                : '点击上方「刷新 BT 检索」从已启用的 Mikan / ACG.RIP / DMHY 插槽拉取高清磁力列表',
            style: const TextStyle(fontSize: 12, color: RhodesPalette.textMuted),
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 820 ? 2 : 1;
              const gap = 12.0;
              final w = (constraints.maxWidth - (cols - 1) * gap) / cols;
              return Wrap(
                spacing: gap,
                runSpacing: 10,
                children: filtered.take(16).map((c) {
                  return SizedBox(
                    width: w,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _playBtCandidate(c),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(12),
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
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.accentCyanDark,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                _TagChip(c.subtitleTag, highlight: c.isSimplified),
                                const SizedBox(width: 4),
                                _TagChip('${c.releaseType} · ${c.resolution}'),
                                const Spacer(),
                                Text(
                                  c.formattedSize,
                                  style: RhodesPalette.mono(fontSize: 10.5),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: RhodesPalette.textMain,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          ),
      ],
    );
  }

  Widget _buildLocalFilesPane() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              '本地原画直读（MKV / MP4 / WebM，零转码）',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMain,
              ),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: RhodesPalette.accentCyan,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: const StadiumBorder(),
              ),
              onPressed: _pickLocalVideo,
              icon: const Icon(Icons.folder_open_rounded, size: 15),
              label: const Text('选择本地视频文件'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_localStreams.isEmpty)
          const Text(
            '该集尚未关联本地视频文件，点击右上角按钮即可直接原画直出播放。',
            style: TextStyle(fontSize: 12, color: RhodesPalette.textMuted),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _localStreams.map((s) {
              return _SmallPill(
                label: p.basename(s.uri),
                onTap: () => _openLocalMedia(s.uri),
              );
            }).toList(),
          ),
      ],
    );
  }

  // ==================== BELOW VIDEO CARD 3: SUBTITLE & LIVE TELEMETRY ====================

  Widget _buildSubtitleAndTelemetryCard({
    required String telemetrySpec,
    required String gpuStatusBadge,
  }) {
    final embeddedSubs = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final audioTracks =
        _tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final subDelay = widget.controller.mpvService.subDelaySeconds;

    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.circular(18),
      color: const Color(0xC7FFFFFF),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Horizontal Subtitle / OpenCC / Sub-delay / Audio Toolbar
          Wrap(
            spacing: 16,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // External ASS/SRT loader
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: RhodesPalette.textMain,
                  shape: const StadiumBorder(),
                ),
                onPressed: _pickExternalSubtitle,
                icon: const Icon(
                  Icons.subtitles_outlined,
                  size: 16,
                  color: RhodesPalette.accentCyan,
                ),
                label: const Text('外挂 ASS / SRT', style: TextStyle(fontSize: 12)),
              ),

              // Subtitle track selector when real media loaded
              if (_isRealMedia)
                SizedBox(
                  width: 210,
                  child: DropdownButtonFormField<String>(
                    initialValue: _selectedSubKey,
                    isDense: true,
                    hint: const Text('内封/外挂字幕轨', style: TextStyle(fontSize: 12)),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                    ),
                    style: const TextStyle(
                      fontSize: 12,
                      color: RhodesPalette.textMain,
                    ),
                    items: [
                      const DropdownMenuItem(value: 'off', child: Text('关闭字幕')),
                      ...embeddedSubs.map(
                        (t) => DropdownMenuItem(
                          value: 'emb:${t.id}',
                          child: Text(
                            '内封 · ${t.title ?? t.language ?? t.id}',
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
                        final t =
                            embeddedSubs.where((e) => e.id == id).firstOrNull;
                        if (t != null) {
                          await widget.controller.mpvService.player
                              .setSubtitleTrack(t);
                        }
                      } else if (v.startsWith('ext:')) {
                        await widget.controller.mpvService.loadExternalSubtitle(
                          v.substring(4),
                          applyT2s: _t2sEnabled,
                        );
                      }
                    },
                  ),
                ),

              // Multi-audio selector
              if (_isRealMedia && audioTracks.length > 1)
                SizedBox(
                  width: 170,
                  child: DropdownButtonFormField<String>(
                    initialValue: _selectedAudioId,
                    isDense: true,
                    hint: const Text('音轨切换', style: TextStyle(fontSize: 12)),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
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
                        await widget.controller.mpvService.player
                            .setAudioTrack(t);
                      }
                    },
                  ),
                ),

              // OpenCC 一键繁转简开关
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'OpenCC 一键繁转简',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Switch(
                    value: _t2sEnabled,
                    activeThumbColor: Colors.white,
                    activeTrackColor: RhodesPalette.accentCyan,
                    onChanged: (_) => _toggleT2s(),
                  ),
                ],
              ),

              // sub-delay 时间轴微调
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '时间轴 (${subDelay >= 0 ? '+' : ''}${subDelay.toStringAsFixed(1)}s): ',
                    style: RhodesPalette.mono(fontSize: 11.5),
                  ),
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

          const SizedBox(height: 12),
          const Divider(height: 1, color: RhodesPalette.hairline),
          const SizedBox(height: 10),

          // Live Error Banner + Pipeline Status Log Bar (never silent!)
          if (_pipelineError != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0x1AEF4444),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0x55EF4444)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: Color(0xFFB91C1C),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _pipelineError!,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFB91C1C),
                      ),
                    ),
                  ),
                  if (_sourceMode == PlayerSourceMode.online)
                    TextButton(
                      onPressed: _switchToNextOnlineRoute,
                      child: const Text(
                        '切下一线路',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ),

          Wrap(
            alignment: WrapAlignment.spaceBetween,
            runSpacing: 6,
            spacing: 16,
            children: [
              Text(
                _liveStats != null
                    ? '${_isMpvBuffering ? '[缓冲中] ' : ''}速度: ${_liveStats!.formattedSpeed} | 节点: ${_liveStats!.activePeers}/${_liveStats!.totalPeers} | $_pipelineStatus'
                    : '${_isMpvBuffering ? '[缓冲中] ' : ''}状态: $_pipelineStatus',
                style: RhodesPalette.mono(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: RhodesPalette.textMain,
                ),
              ),
              Text(
                '$telemetrySpec · $gpuStatusBadge',
                style: RhodesPalette.mono(
                  fontSize: 11.5,
                  color: RhodesPalette.accentCyanDark,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: active
                ? RhodesPalette.accentCyan
                : Colors.white.withValues(alpha: 0.90),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active
                  ? RhodesPalette.accentCyan
                  : Colors.black.withValues(alpha: 0.08),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? Colors.white : RhodesPalette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SmallPill extends StatelessWidget {
  const _SmallPill({
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: active
                ? RhodesPalette.accentCyan
                : Colors.white.withValues(alpha: 0.90),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active
                  ? RhodesPalette.accentCyan
                  : Colors.black.withValues(alpha: 0.08),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? Colors.white : RhodesPalette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip(this.label, {this.highlight = false});
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: highlight
            ? RhodesPalette.accentCyan
            : RhodesPalette.textMuted.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: highlight ? Colors.white : RhodesPalette.textSecondary,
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
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.black.withValues(alpha: 0.10)),
          ),
          child: Text(
            label,
            style: RhodesPalette.mono(fontSize: 10.5, color: RhodesPalette.textMain),
          ),
        ),
      ),
    );
  }
}

class _HudIconBtn extends StatelessWidget {
  const _HudIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 20, color: Colors.white.withValues(alpha: 0.92)),
          ),
        ),
      ),
    );
  }
}

class _TopBarWinBtn extends StatefulWidget {
  const _TopBarWinBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.isClose = false,
    this.iconSize = 15,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool isClose;
  final double iconSize;

  @override
  State<_TopBarWinBtn> createState() => _TopBarWinBtnState();
}

class _TopBarWinBtnState extends State<_TopBarWinBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hovered
                  ? (widget.isClose
                      ? const Color(0xFFEF4444)
                      : Colors.white.withValues(alpha: 0.92))
                  : Colors.transparent,
            ),
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: _hovered && widget.isClose
                  ? Colors.white
                  : RhodesPalette.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
