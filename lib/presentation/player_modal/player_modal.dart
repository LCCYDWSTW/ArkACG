import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/kazumi/kazumi_rule.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/services/bangumi_service.dart';
import '../../core/services/magnet_source_resolver.dart';
import '../../core/services/player_backdrop_picker.dart';
import '../../core/storage/user_data_store.dart';
import '../../core/streaming/torrserver_manager.dart';
import '../../domain/models/anime_models.dart';
import 'bangumi_detail_section.dart';
import 'player_hud_controller.dart';
import 'player_shortcut_guard.dart';

enum PlayerSourceMode { online, bt, local }

/// V3.5 一屏剧场播放页（左 16:9 视频 + 右侧等高片源栏 + 底部通栏选集 + 播控条字幕浮层）：
/// - 居中主容器最大宽 1440px，左右留白 24px；1080p/2K 桌面窗口下一屏完整容纳
/// - 顶栏 52px：左「← 返回 + 番剧标题 + 评分 + EP.XX + 实时硬件/网速胶囊」| 中拖动区 | 右 `- □ ×`
/// - 中段严格等高：左 16:9 圆角视频卡片（`videoWidth × videoHeight`）+ 16px 间距 + 右侧片源面板（`sideWidth × videoHeight`，内部局部滚动）
/// - 底部通栏选集卡片：宽度 = `videoWidth + 16 + sideWidth`，左右边缘与上方严丝合缝对齐
/// - 移除独立字幕/状态大卡片，字幕轨道/外挂 ASS/OpenCC 繁转简/时间轴偏移收纳进播放器底部控制条「字幕」向上浮层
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
    this.onSwitchAnime,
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
  final ValueChanged<AnimeShowcaseItem>? onSwitchAnime;

  @override
  State<PlayerPage> createState() => PlayerPageState();
}

class PlayerPageState extends State<PlayerPage> {
  late PlayerSourceMode _sourceMode;
  late int _activeEp;
  bool _t2sEnabled = false;
  bool _cinemaMode = false;
  bool _isRealMedia = false;

  // Player controls, auto-fade HUD & subtitle popover state
  double _volume = 100.0;
  bool _muted = false;
  double _playbackRate = 1.0;
  late final PlayerHudController _hudCtrl;
  bool _subtitlePopoverOpen = false;
  bool _isDropHovering = false;
  BangumiSubjectBundle? _detailBundle;
  String _lastHwdecBadge = '';

  // V4.0: 快捷键长按 2.0x 倍速 / OSD / 截图动作提示 / 续播提示
  Timer? _rightHoldTimer;
  bool _rightKeyDown = false;
  bool _isTemp2xSpeed = false;
  double _preBoostRate = 1.0;
  String? _osdMessage;
  IconData? _osdIcon;
  double? _osdVolumeRatio;
  Timer? _osdTimer;
  File? _lastSavedScreenshot;
  Timer? _screenshotBannerTimer;
  int? _resumeBannerSeconds;
  Timer? _resumeBannerTimer;
  String _rememberedOnlineRuleName = '';
  int _rememberedRoadIndex = 0;

  // Pipeline status & error (never silent)
  String _pipelineStatus = '准备就绪';
  String? _pipelineError;
  bool _isBusy = false;

  // ==================== Mode 1: Online Pure Kazumi Rules ====================
  int _selectedRuleIndex = 0;
  List<KazumiSearchHit> _onlineHits = const [];
  int _selectedHitIndex = 0;
  List<KazumiChapterRoad> _onlineRoads = const [];
  int _selectedRoadIndex = 0;
  int _selectedChunkIndex = 0; // 30集分段折叠
  String? _activeOnlinePlayPageUrl;
  late final TextEditingController _onlineSearchCtrl;
  late final ScrollController _sideScrollCtrl;

  // ==================== Mode 2: BT TorrServer ====================
  String _btCategory = 'best'; // 'best' | 'bd' | 'webdl' | 'batch'
  bool _btDetailsExpanded = false; // 原始磁力明细默认折叠
  List<TorrentSourceCandidate> _btCandidates = const [];
  String _btUsedQuery = '';
  String? _activeTorrHash;
  TorrServerStreamInfo? _activeTorrStreamInfo;
  TorrentSourceCandidate? _activeBtCandidate;
  String? _lockedBtSubGroup;
  String? _lockedBtSubtitleTag;
  String? _lockedBtReleaseType;
  String? _lockedBtResolution;
  int _btChunkIndex = 0;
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
  StreamSubscription<Duration>? _bufferSub;
  StreamSubscription<Tracks>? _tracksSub;
  StreamSubscription<int?>? _widthSub;

  final ValueNotifier<Duration> _posNotifier = ValueNotifier(Duration.zero);
  final ValueNotifier<Duration> _durNotifier =
      ValueNotifier(const Duration(seconds: 1440));
  final ValueNotifier<Duration> _bufNotifier = ValueNotifier(Duration.zero);

  bool _realPlaying = false;
  bool _isMpvBuffering = false;
  bool _hasFirstVideoFrame = false;
  int _mpvVideoWidth = 0;
  BackdropImageSource? _backdropSource;
  Duration _realPos = Duration.zero;
  Duration _realDur = const Duration(seconds: 1440);
  Tracks _tracks = const Tracks();
  String? _selectedSubKey;
  String? _selectedAudioId;
  List<SubtitleTrackModel> _dbExternalSubs = const [];

  /// 供顶层键盘监听调用：先收起字幕浮层 → 退出纯黑影院模式 → 返回主页
  bool handleEscapeKey() {
    if (_subtitlePopoverOpen) {
      _setSubtitlePopoverOpen(false);
      return true;
    }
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
    _hudCtrl = PlayerHudController();
    widget.controller.addListener(_onControllerUpdated);

    _activeEp = widget.item.lastEpisodeNumber;
    _t2sEnabled = widget.controller.settings.defaultT2sEnabled;
    _onlineSearchCtrl = TextEditingController(
      text: MagnetSourceResolver.cleanSearchKeyword(widget.item.work.title),
    );
    _sideScrollCtrl = ScrollController();

    _applyStoredSourceMemory();

    _bindMpvStreams();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    unawaited(_pickRandomBackdrop());
    _bootstrapInitialMode();

    _persistTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistCurrentProgress();
    });

    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted) return;
      bool needsUiRefresh = false;
      if (_isRealMedia) {
        await widget.controller.mpvService.refreshRuntimeTelemetry();
        final curHw = widget.controller.mpvService.telemetry.hwdecCurrent;
        if (curHw != _lastHwdecBadge) {
          _lastHwdecBadge = curHw;
          needsUiRefresh = true;
        }
      }
      if (_activeTorrHash != null) {
        final stats = await widget.controller.torrServer
            .fetchLiveStats(_activeTorrHash!);
        if (mounted && stats != null) {
          _liveStats = stats;
          needsUiRefresh = true;
        }
      }
      if (mounted && needsUiRefresh) {
        setState(() {});
      }
    });
  }

  @override
  void didUpdateWidget(covariant PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.work.id != oldWidget.item.work.id) {
      unawaited(widget.controller.mpvService.stopRealMedia());
      _isRealMedia = false;
      _hudCtrl.updatePlaybackState(isRealMedia: false, isPlaying: false);
      _posNotifier.value = Duration.zero;
      _bufNotifier.value = Duration.zero;
      _detailBundle = null;
      _hasFirstVideoFrame = false;
      _mpvVideoWidth = 0;
      _pipelineError = null;
      _pipelineStatus = '准备就绪';
      _onlineHits = const [];
      _onlineRoads = const [];
      _btCandidates = const [];
      _onlineSearchCtrl.text =
          MagnetSourceResolver.cleanSearchKeyword(widget.item.work.title);
      _applyStoredSourceMemory();
      unawaited(_pickRandomBackdrop());
      unawaited(_bootstrapInitialMode());
    }
  }

  /// V4.0 恢复单番记忆：自动恢复上次集数、片源模式与站点/字幕组路线
  void _applyStoredSourceMemory() {
    final mem = widget.controller.getPlaybackMemory(widget.item.work.id);
    if (widget.initialVideoPath != null) {
      _sourceMode = PlayerSourceMode.local;
      return;
    }
    if (mem == null) {
      _sourceMode = PlayerSourceMode.online;
      _rememberedOnlineRuleName = '';
      _rememberedRoadIndex = 0;
      return;
    }
    _activeEp = mem.episodeNumber > 0 ? mem.episodeNumber : _activeEp;
    _sourceMode = switch (mem.sourceMode) {
      'bt' => PlayerSourceMode.bt,
      'local' => PlayerSourceMode.local,
      _ => PlayerSourceMode.online,
    };
    _rememberedRoadIndex = mem.roadIndex;
    if (_sourceMode == PlayerSourceMode.online) {
      _rememberedOnlineRuleName = mem.routeName;
    } else if (_sourceMode == PlayerSourceMode.bt && mem.routeName.isNotEmpty) {
      _lockedBtSubGroup = mem.routeName;
    }
  }

  Future<void> _pickRandomBackdrop() async {
    final picked = await PlayerBackdropPicker.shared.pickNextCombined(
      userBackdropFiles: widget.controller.userBackdropFiles,
    );
    if (!mounted) return;
    setState(() => _backdropSource = picked);
  }

  void _showOsd(String message, {IconData? icon, double? volumeRatio}) {
    _osdTimer?.cancel();
    setState(() {
      _osdMessage = message;
      _osdIcon = icon;
      _osdVolumeRatio = volumeRatio;
    });
    _osdTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        setState(() {
          _osdMessage = null;
          _osdIcon = null;
          _osdVolumeRatio = null;
        });
      }
    });
  }

  void _showResumeBannerIfNeeded(int resumeSec) {
    if (resumeSec <= 10) return;
    final dur = _realDur.inSeconds;
    if (dur > 60 && resumeSec >= dur - 30) return;
    _resumeBannerTimer?.cancel();
    setState(() => _resumeBannerSeconds = resumeSec);
    _resumeBannerTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _resumeBannerSeconds = null);
    });
  }

  Future<void> _seekBySeconds(int deltaSec, {String? customOsd}) async {
    if (!_isRealMedia) return;
    final dur = _realDur.inSeconds > 0 ? _realDur.inSeconds : 360000;
    final target = (_realPos.inSeconds + deltaSec).clamp(0, dur);
    await widget.controller.mpvService.player.seek(Duration(seconds: target));
    _showOsd(
      customOsd ?? (deltaSec >= 0 ? '快进 +${deltaSec}s' : '快退 ${deltaSec}s'),
      icon: deltaSec >= 0
          ? Icons.fast_forward_rounded
          : Icons.fast_rewind_rounded,
    );
  }

  Future<void> _skipOpEd() async {
    await _seekBySeconds(85, customOsd: '已跳过 85s');
  }

  void _adjustVolumeBy(double delta) {
    final next = ((_muted ? 0.0 : _volume) + delta).clamp(0.0, 100.0);
    setState(() {
      _volume = next;
      _muted = next <= 0;
    });
    widget.controller.mpvService.setVolume(next);
    _showOsd(
      '音量 ${next.round()}%',
      icon: next <= 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
      volumeRatio: next / 100.0,
    );
  }

  Future<void> _captureCleanScreenshot() async {
    if (!_isRealMedia) {
      widget.onShowToast('请先开始播放视频后再截帧');
      return;
    }
    final saved = await widget.controller.captureCleanScreenshot(
      animeTitle: widget.item.work.title,
      episodeNumber: _activeEp,
    );
    if (!mounted) return;
    if (saved == null) {
      widget.onShowToast('截帧失败，请稍后重试');
      return;
    }
    _screenshotBannerTimer?.cancel();
    setState(() => _lastSavedScreenshot = saved);
    _screenshotBannerTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _lastSavedScreenshot = null);
    });
  }

  Future<void> _openScreenshotFolder(File file) async {
    try {
      if (Platform.isWindows) {
        await Process.run('explorer', ['/select,', file.path]);
      } else if (Platform.isMacOS) {
        await Process.run('open', ['-R', file.path]);
      } else {
        await Process.run('xdg-open', [file.parent.path]);
      }
    } catch (_) {}
  }

  Future<void> _promoteScreenshotToBackdrop(File file) async {
    final copied =
        await widget.controller.promoteScreenshotToBackdrop(file.path);
    if (!mounted) return;
    if (copied != null) {
      setState(() => _lastSavedScreenshot = null);
      widget.onShowToast('已加入播放页随机加载图库');
    }
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted) return false;
    // 焦点守卫：光标在 TextField / EditableText 内时彻底禁用播放器快捷键
    if (!PlayerShortcutGuard.shouldHandleShortcut(
      isEditableTextFocused: PlayerShortcutGuard.isTextInputFocused(),
    )) {
      return false;
    }

    final key = event.logicalKey;

    // 1. 右方向键：长按 > 250ms 进入 2.0x 倍速，松开恢复；短按快进 +5s
    if (key == LogicalKeyboardKey.arrowRight) {
      if (event is KeyDownEvent) {
        if (!_rightKeyDown) {
          _rightKeyDown = true;
          _rightHoldTimer?.cancel();
          _rightHoldTimer = Timer(const Duration(milliseconds: 250), () {
            if (!mounted || !_rightKeyDown || !_isRealMedia) return;
            _preBoostRate = _playbackRate;
            setState(() => _isTemp2xSpeed = true);
            widget.controller.mpvService.setRate(2.0);
          });
        }
        return true;
      }
      if (event is KeyRepeatEvent) {
        return true;
      }
      if (event is KeyUpEvent) {
        _rightHoldTimer?.cancel();
        final wasBoost = _isTemp2xSpeed;
        _rightKeyDown = false;
        if (wasBoost) {
          setState(() => _isTemp2xSpeed = false);
          widget.controller.mpvService.setRate(_preBoostRate);
        } else {
          unawaited(_seekBySeconds(5));
        }
        return true;
      }
      return false;
    }

    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        unawaited(_seekBySeconds(-5));
        return true;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        _adjustVolumeBy(5);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _adjustVolumeBy(-5);
        return true;
      }
    }

    if (event is KeyDownEvent) {
      if (key == LogicalKeyboardKey.space) {
        if (_isRealMedia) {
          widget.controller.mpvService.player.playOrPause();
          _showOsd(
            _realPlaying ? '已暂停' : '继续播放',
            icon: _realPlaying
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
          );
          unawaited(_persistCurrentProgress());
        } else {
          _handleCenterIdleAction();
        }
        return true;
      }
      if (key == LogicalKeyboardKey.keyF) {
        unawaited(_toggleCinemaMode(!_cinemaMode));
        return true;
      }
      if (key == LogicalKeyboardKey.keyP ||
          key == LogicalKeyboardKey.bracketRight) {
        unawaited(_skipOpEd());
        return true;
      }
      if (key == LogicalKeyboardKey.keyS) {
        unawaited(_captureCleanScreenshot());
        return true;
      }
    }

    return false;
  }

  void _checkFirstVideoFrame() {
    if (!_isRealMedia || _hasFirstVideoFrame) return;
    final stateWidth = widget.controller.mpvService.player.state.width ?? 0;
    final effectiveWidth = _mpvVideoWidth > 0 ? _mpvVideoWidth : stateWidth;
    if (effectiveWidth > 0 &&
        !_isMpvBuffering &&
        (_realPlaying || _realPos > Duration.zero)) {
      _hasFirstVideoFrame = true;
    }
  }

  void _onControllerUpdated() {
    if (mounted) setState(() {});
  }

  void _setSubtitlePopoverOpen(bool open) {
    if (_subtitlePopoverOpen == open) return;
    setState(() => _subtitlePopoverOpen = open);
    _hudCtrl.setSubtitlePopoverOpen(open);
  }

  void _bumpHudVisibility() {
    _hudCtrl.wakeFromInteraction();
  }

  void _bindMpvStreams() {
    final player = widget.controller.mpvService.player;
    _playingSub = player.stream.playing.listen((v) {
      if (mounted) {
        setState(() {
          _realPlaying = v;
          if (v) _pipelineError = null;
          _checkFirstVideoFrame();
        });
        _hudCtrl.updatePlaybackState(isRealMedia: _isRealMedia, isPlaying: v);
      }
    });
    _bufferingSub = player.stream.buffering.listen((b) {
      if (mounted) {
        setState(() {
          _isMpvBuffering = b;
          _checkFirstVideoFrame();
        });
      }
    });
    _errorSub = player.stream.error.listen((err) {
      if (mounted && err.trim().isNotEmpty) {
        setState(() {
          _pipelineError = 'MPV 播放异常：$err';
          _pipelineStatus = 'MPV 播放出错（可切换线路重试）';
        });
      }
    });
    // V4.1.2 局部刷新隔离：进度/总时长/缓冲仅更新 ValueNotifier，严禁每秒重建外层 MouseRegion 与视频叠层
    _posSub = player.stream.position.listen((d) {
      if (!mounted) return;
      _realPos = d;
      _posNotifier.value = d;
      if (!_hasFirstVideoFrame) {
        _checkFirstVideoFrame();
        if (_hasFirstVideoFrame) {
          setState(() {});
        }
      }
    });
    _durSub = player.stream.duration.listen((d) {
      if (mounted && d.inSeconds > 0) {
        _realDur = d;
        _durNotifier.value = d;
      }
    });
    _bufferSub = player.stream.buffer.listen((d) {
      if (mounted) {
        _bufNotifier.value = d;
      }
    });
    _tracksSub = player.stream.tracks.listen((t) {
      if (mounted) setState(() => _tracks = t);
    });
    _widthSub = player.stream.width.listen((w) {
      if (mounted) {
        final prevFirst = _hasFirstVideoFrame;
        _mpvVideoWidth = w ?? 0;
        _checkFirstVideoFrame();
        if (!prevFirst && _hasFirstVideoFrame) {
          setState(() {});
        }
      }
    });
  }

  Future<void> _bootstrapInitialMode() async {
    await _loadSavedSubtitlesAndLocalStreams();
    if (widget.initialVideoPath != null) {
      await _openLocalMedia(widget.initialVideoPath!);
      return;
    }

    if (_sourceMode == PlayerSourceMode.online) {
      final rules = widget.controller.enabledKazumiRules;
      if (rules.isNotEmpty) {
        int preferredIdx = 0;
        if (_rememberedOnlineRuleName.isNotEmpty) {
          final found =
              rules.indexWhere((r) => r.name == _rememberedOnlineRuleName);
          if (found >= 0) preferredIdx = found;
        }
        await _loadOnlineRuleAt(preferredIdx);
        if (mounted &&
            _rememberedRoadIndex > 0 &&
            _rememberedRoadIndex < _onlineRoads.length) {
          setState(() => _selectedRoadIndex = _rememberedRoadIndex);
        }
      } else {
        setState(() {
          _pipelineStatus = '等待导入规则，或切换右侧「BT / 本地」';
        });
      }
    } else if (_sourceMode == PlayerSourceMode.bt) {
      await _searchBtSources();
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

  Future<void> _loadOnlineRuleAt(
    int ruleIdx, {
    String? customKeyword,
  }) async {
    final rules = widget.controller.enabledKazumiRules;
    if (rules.isEmpty || ruleIdx < 0 || ruleIdx >= rules.length) return;

    final rule = rules[ruleIdx];
    final cleanCustom = customKeyword?.trim();
    setState(() {
      _selectedRuleIndex = ruleIdx;
      _onlineHits = const [];
      _onlineRoads = const [];
      _selectedHitIndex = 0;
      _selectedRoadIndex = 0;
      _selectedChunkIndex = 0;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = cleanCustom != null && cleanCustom.isNotEmpty
          ? '正在「${rule.name}」搜索「$cleanCustom」...'
          : '正在规则「${rule.name}」中检索...';
    });

    try {
      final hits = await widget.controller.searchOnlineWithKazumiRule(
        rule: rule,
        work: widget.item.work,
        customKeyword: cleanCustom,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );

      if (!mounted) return;
      if (hits.isEmpty) {
        setState(() {
          _isBusy = false;
          _pipelineStatus = '「${rule.name}」未搜到该番剧，可微调搜索词或换站';
        });
        return;
      }

      setState(() {
        _onlineHits = hits;
        _selectedHitIndex = 0;
        _pipelineStatus = '已命中「${hits.first.title}」，正在解析选集...';
      });

      await _loadRoadsForHit(rule, hits.first);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '规则「${rule.name}」搜索失败：$e';
          _pipelineStatus = '在线检索失败，可切换其他规则';
        });
      }
    }
  }

  Future<void> _loadRoadsForHit(KazumiRule rule, KazumiSearchHit hit) async {
    setState(() {
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在解析「${hit.title}」的线路与选集...';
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
            ? '未解析出选集，请检查规则配置'
            : '已就绪 · ${roads.length} 条线路，共 ${roads.first.chapters.length} 集';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '拉取选集失败：$e';
          _pipelineStatus = '详情页解析失败';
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
          '正在后台嗅探第 ${chapter.index.toString().padLeft(2, '0')} 集...';
    });

    try {
      if (_activeTorrHash != null) {
        await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
        _activeTorrHash = null;
        _activeTorrStreamInfo = null;
        _activeBtCandidate = null;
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
      final mem = widget.controller.getPlaybackMemory(widget.item.work.id);
      int resumeSec = savedProg?.positionSeconds ?? 0;
      if (resumeSec <= 10 &&
          mem != null &&
          mem.episodeNumber == _activeEp &&
          mem.shouldAutoResume) {
        resumeSec = mem.positionSeconds;
      }

      if (mounted) {
        setState(() {
          _isRealMedia = true;
          _hasFirstVideoFrame = false;
          _mpvVideoWidth = 0;
          _pipelineStatus =
              '已捕获纯净流 (${sniffed.elapsedMs}ms)，MPV 正在缓冲首帧...';
        });
        _hudCtrl.updatePlaybackState(isRealMedia: true, isPlaying: _realPlaying);
      }

      await widget.controller.mpvService.openMedia(
        sniffed.streamUrl,
        httpHeaders: sniffed.headers,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );
      _showResumeBannerIfNeeded(resumeSec);
      unawaited(_persistCurrentProgress(forceSaveRoute: true));

      await _loadSavedSubtitlesAndLocalStreams();
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineStatus = '在线纯净源 · ${rule.name} · ${chapter.title}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '第 ${chapter.index} 集嗅探/起播失败：$e';
          _pipelineStatus = '嗅探失败，可切换下一线路/站点';
        });
      }
    }
  }

  Future<void> _switchToNextOnlineRoute() async {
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
    final rules = widget.controller.enabledKazumiRules;
    if (rules.length > 1) {
      final nextIdx = (_selectedRuleIndex + 1) % rules.length;
      await _loadOnlineRuleAt(nextIdx);
      return;
    }
    widget.onShowToast('暂无更多可用线路，可切换 BT 或导入更多规则');
  }

  // ==================== MODE 2: BT TORRSERVER ====================

  int _computeBtEpisodeCount() {
    int maxEp = widget.item.work.totalEpisodes.clamp(1, 200);
    for (final c in _btCandidates) {
      if (!c.isBatchPack && c.episodeNumber != null && c.episodeNumber! > maxEp) {
        maxEp = c.episodeNumber!;
      }
      if (c.isBatchPack &&
          c.episodeRangeEnd != null &&
          c.episodeRangeEnd! > maxEp &&
          c.episodeRangeEnd! <= 200) {
        maxEp = c.episodeRangeEnd!;
      }
    }
    final activeFiles = _activeTorrStreamInfo?.videoFiles ?? const [];
    for (final f in activeFiles) {
      if (f.episodeNumber != null &&
          f.episodeNumber! > maxEp &&
          f.episodeNumber! <= 200) {
        maxEp = f.episodeNumber!;
      }
    }
    return maxEp.clamp(1, 200);
  }

  Future<void> _selectFixedBtGroup(String? subGroup) async {
    if (subGroup == null || subGroup.trim().isEmpty) {
      setState(() {
        _lockedBtSubGroup = null;
        _lockedBtSubtitleTag = null;
        _lockedBtReleaseType = null;
        _lockedBtResolution = null;
        _pipelineStatus = '已取消固定片源，恢复全部字幕组优选';
      });
      widget.onShowToast('已取消固定片源');
      return;
    }

    final key = subGroup.trim().toLowerCase();
    final groupItems = _btCandidates
        .where((c) => c.subGroup.trim().toLowerCase() == key)
        .toList();
    final pickedForCurrent = MagnetSourceResolver.pickBestFromLockedGroup(
      _btCandidates,
      lockedSubGroup: subGroup,
      episode: _activeEp,
    );
    final seed = pickedForCurrent ??
        (groupItems.isNotEmpty
            ? (List<TorrentSourceCandidate>.from(groupItems)
                  ..sort((a, b) => b.priorityScore.compareTo(a.priorityScore)))
                .first
            : null);

    setState(() {
      _lockedBtSubGroup = subGroup;
      _lockedBtSubtitleTag = seed?.subtitleTag;
      _lockedBtReleaseType = seed?.releaseType;
      _lockedBtResolution = seed?.resolution;
      _pipelineStatus = '已锁定固定片源：$subGroup';
    });
    widget.onShowToast('已锁定固定片源：$subGroup');

    if (pickedForCurrent != null &&
        _activeBtCandidate?.subGroup.trim().toLowerCase() != key) {
      await _playBtCandidate(
        pickedForCurrent,
        targetEpisodeOverride: _activeEp,
      );
    }
  }

  Future<void> _switchBtEpisode(int ep, {bool autoPlay = true}) async {
    await _persistCurrentProgress();
    if (!mounted) return;
    setState(() {
      _activeEp = ep;
      _btChunkIndex = (ep - 1) ~/ 30;
      _pipelineError = null;
    });

    // 1. 快路径：多集/合集种子直接秒切同 hash 下目标集数 file_id
    final currentStream = _activeTorrStreamInfo;
    if (currentStream != null && currentStream.videoFiles.length > 1) {
      final nextStream = TorrServerManager.buildStreamForEpisodeInActiveTorrent(
        currentStream,
        ep,
      );
      if (nextStream != null) {
        final savedProg = await widget.controller.db
            .getWatchProgress(widget.item.work.id, ep);
        final resumeSec = savedProg?.positionSeconds ?? 0;
        if (mounted) {
          setState(() {
            _activeTorrStreamInfo = nextStream;
            _isRealMedia = true;
            _hasFirstVideoFrame = false;
            _mpvVideoWidth = 0;
            _pipelineStatus =
                '正在缓冲合集内第 ${ep.toString().padLeft(2, '0')} 集 · ${nextStream.fileName}';
          });
          _hudCtrl.updatePlaybackState(
            isRealMedia: true,
            isPlaying: _realPlaying,
          );
        }
        await widget.controller.mpvService.openMedia(
          nextStream.streamUrl,
          startPositionSeconds: resumeSec,
          autoPlay: true,
        );
        if (!mounted) return;
        setState(() {
          _pipelineStatus =
              '已秒切合集内第 ${ep.toString().padLeft(2, '0')} 集 · ${nextStream.fileName}';
        });
        widget.onShowToast('已秒切第 ${ep.toString().padLeft(2, '0')} 集');
        return;
      }
    }

    // 2. 确保候选列表已拉取
    if (_btCandidates.isEmpty) {
      await _searchBtSources();
      if (!mounted) return;
    }

    // 3. 固定片源锁定路径
    final lockedGroup = _lockedBtSubGroup;
    if (lockedGroup != null && lockedGroup.isNotEmpty) {
      final categoryPool =
          MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
      final lockedPick = MagnetSourceResolver.pickBestFromLockedGroup(
            categoryPool,
            lockedSubGroup: lockedGroup,
            episode: ep,
            preferredSubtitleTag: _lockedBtSubtitleTag,
            preferredReleaseType: _lockedBtReleaseType,
            preferredResolution: _lockedBtResolution,
          ) ??
          MagnetSourceResolver.pickBestFromLockedGroup(
            _btCandidates,
            lockedSubGroup: lockedGroup,
            episode: ep,
            preferredSubtitleTag: _lockedBtSubtitleTag,
            preferredReleaseType: _lockedBtReleaseType,
            preferredResolution: _lockedBtResolution,
          );
      if (lockedPick != null) {
        if (autoPlay) {
          await _playBtCandidate(lockedPick, targetEpisodeOverride: ep);
        } else {
          setState(() {
            _pipelineStatus =
                '固定片源「$lockedGroup」已定位 EP.${ep.toString().padLeft(2, '0')}';
          });
        }
        return;
      }

      setState(() {
        _pipelineStatus =
            '「$lockedGroup」暂未收录 EP.${ep.toString().padLeft(2, '0')}，可切换其他字幕组';
      });
      widget.onShowToast(
        '「$lockedGroup」暂无 EP.${ep.toString().padLeft(2, '0')}',
      );
      return;
    }

    // 4. 未锁定默认优选路径
    final baseList =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final matched = MagnetSourceResolver.rankAndFilterForEpisode(
      baseList.isNotEmpty ? baseList : _btCandidates,
      episode: ep,
      preferredSubGroup: _activeBtCandidate?.subGroup,
      onlyMatching: true,
    );

    if (matched.isNotEmpty && matched.first.matchesEpisode(ep)) {
      if (autoPlay) {
        await _playBtCandidate(matched.first, targetEpisodeOverride: ep);
      } else {
        setState(() {
          _pipelineStatus =
              '已切换至第 ${ep.toString().padLeft(2, '0')} 集（共匹配 ${matched.length} 条源）';
        });
      }
      return;
    }

    setState(() {
      _pipelineStatus =
          '暂未找到第 ${ep.toString().padLeft(2, '0')} 集，可点「重新检索」或换源';
    });
    widget.onShowToast('当前列表暂无 EP.${ep.toString().padLeft(2, '0')}');
  }

  void _selectBtCategory(String category) {
    if (_btCategory == category) return;
    final filtered = MagnetSourceResolver.filterByCategory(
      _btCandidates,
      category,
    );
    final groups = MagnetSourceResolver.summarizeSourceGroups(filtered);
    final recommended = MagnetSourceResolver.pickRecommendedGroup(
      filtered,
      targetEpisode: _activeEp,
    );
    setState(() {
      _btCategory = category;
      final currentKey = _lockedBtSubGroup?.trim().toLowerCase();
      final stillCoversActiveEp = currentKey != null &&
          groups.any(
            (g) =>
                g.subGroup.trim().toLowerCase() == currentKey &&
                g.coversEpisode(_activeEp),
          );
      if (!stillCoversActiveEp) {
        if (recommended != null) {
          _lockedBtSubGroup = recommended.subGroup;
          _lockedBtSubtitleTag = recommended.representative.subtitleTag;
          _lockedBtReleaseType = recommended.representative.releaseType;
          _lockedBtResolution = recommended.representative.resolution;
        } else {
          _lockedBtSubGroup = null;
          _lockedBtSubtitleTag = null;
          _lockedBtReleaseType = null;
          _lockedBtResolution = null;
        }
      }
    });
    _resetSideScroll();
  }

  void _resetSideScroll() {
    if (_sideScrollCtrl.hasClients) {
      _sideScrollCtrl.jumpTo(0);
    }
  }

  String _btCategoryLabel(String category) => switch (category) {
        'bd' => 'BD',
        'webdl' => 'WEB-DL',
        'batch' => '合集',
        _ => '综合最佳',
      };

  Future<void> _searchBtSources() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在并发检索高清 BT 磁力源...';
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
        final categoryPool = MagnetSourceResolver.filterByCategory(
          res.candidates,
          _btCategory,
        );
        final activePool =
            categoryPool.isNotEmpty ? categoryPool : res.candidates;
        final groups = MagnetSourceResolver.summarizeSourceGroups(activePool);
        final recommended = MagnetSourceResolver.pickRecommendedGroup(
          activePool,
          targetEpisode: _activeEp,
        );
        final curLockedKey = _lockedBtSubGroup?.trim().toLowerCase();
        final lockedValid = curLockedKey != null &&
            groups.any(
              (g) =>
                  g.subGroup.trim().toLowerCase() == curLockedKey &&
                  g.coversEpisode(_activeEp),
            );

        setState(() {
          _btCandidates = res.candidates;
          _btUsedQuery = res.usedQuery;
          _isBusy = false;
          if (!lockedValid && recommended != null) {
            _lockedBtSubGroup = recommended.subGroup;
            _lockedBtSubtitleTag = recommended.representative.subtitleTag;
            _lockedBtReleaseType = recommended.representative.releaseType;
            _lockedBtResolution = recommended.representative.resolution;
          }
          _pipelineStatus = res.candidates.isEmpty
              ? '关键词「${res.usedQuery}」未找到 BT 源'
              : '去重后 ${res.candidates.length} 条源 · 推荐 ${_lockedBtSubGroup ?? '全部'}';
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

  Future<void> _playBtCandidate(
    TorrentSourceCandidate c, {
    int? targetEpisodeOverride,
  }) async {
    if (_isBusy) return;
    final epToPlay = targetEpisodeOverride ??
        (!c.isBatchPack && c.episodeNumber != null
            ? c.episodeNumber!
            : _activeEp);

    setState(() {
      _activeEp = epToPlay;
      _btChunkIndex = (epToPlay - 1) ~/ 30;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus =
          '正在为第 ${epToPlay.toString().padLeft(2, '0')} 集连接 127.0.0.1 TorrServer...';
    });
    try {
      if (_activeTorrHash != null) {
        await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
        _activeTorrHash = null;
        _activeTorrStreamInfo = null;
      }
      final streamInfo = await widget.controller.resolveTorrServerStream(
        candidate: c,
        targetEpisode: epToPlay,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );
      final savedProg = await widget.controller.db
          .getWatchProgress(widget.item.work.id, epToPlay);
      final resumeSec = savedProg?.positionSeconds ?? 0;

      if (mounted) {
        setState(() {
          _activeTorrHash = streamInfo.hash;
          _activeTorrStreamInfo = streamInfo;
          _activeBtCandidate = c;
          _lockedBtSubGroup = c.subGroup;
          _lockedBtSubtitleTag = c.subtitleTag;
          _lockedBtReleaseType = c.releaseType;
          _lockedBtResolution = c.resolution;
          _isRealMedia = true;
          _hasFirstVideoFrame = false;
          _mpvVideoWidth = 0;
          _pipelineStatus = 'TorrServer 起流中 (${streamInfo.formattedSize})...';
        });
        _hudCtrl.updatePlaybackState(isRealMedia: true, isPlaying: _realPlaying);
      }

      await widget.controller.mpvService.openMedia(
        streamInfo.streamUrl,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );
      _showResumeBannerIfNeeded(resumeSec);
      unawaited(_persistCurrentProgress(forceSaveRoute: true));

      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineStatus =
              'BT · EP.${epToPlay.toString().padLeft(2, '0')} · ${c.subGroup}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = 'TorrServer 起流失败：$e';
          _pipelineStatus = 'BT 起流失败，可切换其他字幕组';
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
      _isRealMedia = true;
      _hasFirstVideoFrame = false;
      _mpvVideoWidth = 0;
      _pipelineStatus = '本地原画直出：${p.basename(filePath)}';
    });
    _hudCtrl.updatePlaybackState(isRealMedia: true, isPlaying: _realPlaying);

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
        _pipelineStatus = '本地直读 · ${p.basename(filePath)}';
        _checkFirstVideoFrame();
      });
    }
  }

  Future<void> _handleDroppedLocalFiles(List<XFile> files) async {
    for (final f in files) {
      final ext = p.extension(f.path).toLowerCase();
      if (['.ass', '.ssa', '.srt', '.vtt'].contains(ext)) {
        widget.controller.setAttachedLocalSubtitle(f.path);
        if (_isRealMedia) {
          await widget.controller.mpvService.loadExternalSubtitle(
            f.path,
            applyT2s: _t2sEnabled,
          );
          setState(() => _selectedSubKey = 'ext:${f.path}');
          await widget.controller.refreshCacheStats();
        }
        widget.onShowToast('已挂载拖入字幕：${p.basename(f.path)}');
      } else if (['.mkv', '.mp4', '.webm', '.m4v', '.mov', '.ts', '.m2ts']
          .contains(ext)) {
        await widget.controller.ingestLocalVideoFile(f.path);
        await _loadSavedSubtitlesAndLocalStreams();
        await _openLocalMedia(f.path);
        widget.onShowToast('已加载本地原画：${p.basename(f.path)}');
      }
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

  Future<void> _selectSubtitleOption(String value) async {
    final embeddedSubs = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    setState(() => _selectedSubKey = value);
    if (!_isRealMedia) return;
    if (value == 'off') {
      await widget.controller.mpvService.player
          .setSubtitleTrack(SubtitleTrack.no());
    } else if (value.startsWith('emb:')) {
      final id = value.substring(4);
      final t = embeddedSubs.where((e) => e.id == id).firstOrNull;
      if (t != null) {
        await widget.controller.mpvService.player.setSubtitleTrack(t);
      }
    } else if (value.startsWith('ext:')) {
      await widget.controller.mpvService.loadExternalSubtitle(
        value.substring(4),
        applyT2s: _t2sEnabled,
      );
    }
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
    if (_sourceMode == PlayerSourceMode.bt) {
      final maxEp = _computeBtEpisodeCount();
      final nextEp = (_activeEp + delta).clamp(1, maxEp);
      if (nextEp == _activeEp) return;
      await _switchBtEpisode(nextEp, autoPlay: true);
      return;
    }
    final maxEp = widget.item.work.totalEpisodes.clamp(1, 999);
    final nextEp = (_activeEp + delta).clamp(1, maxEp);
    if (nextEp == _activeEp) return;
    await _persistCurrentProgress();
    setState(() => _activeEp = nextEp);
    await _loadSavedSubtitlesAndLocalStreams();
  }

  Future<void> _persistCurrentProgress({bool forceSaveRoute = false}) async {
    if (!_isRealMedia && !forceSaveRoute) return;
    final pos = _realPos.inSeconds;
    final dur = _realDur.inSeconds > 0 ? _realDur.inSeconds : 1440;
    if (pos <= 2 && !forceSaveRoute) return;

    final rules = widget.controller.enabledKazumiRules;
    final String routeName;
    if (_sourceMode == PlayerSourceMode.online) {
      routeName = (rules.isNotEmpty && _selectedRuleIndex < rules.length)
          ? rules[_selectedRuleIndex].name
          : _rememberedOnlineRuleName;
    } else if (_sourceMode == PlayerSourceMode.bt) {
      routeName = _lockedBtSubGroup ?? _activeBtCandidate?.subGroup ?? '';
    } else {
      routeName = '本地直读';
    }

    if (pos > 2) {
      await widget.controller.saveEpisodeProgress(
        workId: widget.item.work.id,
        episodeNumber: _activeEp,
        positionSeconds: pos,
        durationSeconds: dur,
        releaseType: _sourceMode == PlayerSourceMode.online
            ? '在线纯净源'
            : _btCategoryLabel(_btCategory),
      );
    }

    final work = widget.item.work;
    await widget.controller.savePlaybackMemory(
      PlaybackMemoryEntry(
        subjectId: work.id,
        bangumiId: work.bangumiId,
        title: work.title,
        originalTitle: work.originalTitle,
        posterUrl: work.posterUrl,
        bannerUrl: work.bannerUrl,
        score: work.score,
        year: work.year,
        totalEpisodes: work.totalEpisodes,
        episodeNumber: _activeEp,
        positionSeconds: pos,
        durationSeconds: dur,
        sourceMode: switch (_sourceMode) {
          PlayerSourceMode.bt => 'bt',
          PlayerSourceMode.local => 'local',
          PlayerSourceMode.online => 'online',
        },
        routeName: routeName,
        roadIndex: _selectedRoadIndex,
        localVideoPath: widget.initialVideoPath ?? '',
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _openMoegirlWiki(String title) async {
    final encoded = Uri.encodeComponent(title.trim());
    final url = 'https://zh.moegirl.org.cn/$encoded';
    try {
      if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [url]);
      } else {
        await Process.run('xdg-open', [url]);
      }
      widget.onShowToast('已在浏览器打开萌娘百科：$title');
    } catch (e) {
      widget.onShowToast('无法打开浏览器：$e');
    }
  }

  Future<void> _toggleCinemaMode([bool? force]) async {
    final next = force ?? !_cinemaMode;
    setState(() {
      _cinemaMode = next;
      _subtitlePopoverOpen = false;
    });
    // 进出全屏瞬间强制复位控制条悬停态并立刻启动 1.8 秒自动隐藏倒计时
    _hudCtrl.onFullscreenChanged(next);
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
      _activeTorrStreamInfo = null;
      _activeBtCandidate = null;
      _lockedBtSubGroup = null;
      _lockedBtSubtitleTag = null;
      _lockedBtReleaseType = null;
      _lockedBtResolution = null;
    }
    widget.onBack();
  }

  void _switchSourceMode(PlayerSourceMode mode) {
    if (_sourceMode == mode) return;
    setState(() => _sourceMode = mode);
    _resetSideScroll();
    if (mode == PlayerSourceMode.online &&
        _onlineRoads.isEmpty &&
        widget.controller.enabledKazumiRules.isNotEmpty) {
      _loadOnlineRuleAt(_selectedRuleIndex);
    } else if (mode == PlayerSourceMode.bt && _btCandidates.isEmpty) {
      _searchBtSources();
    }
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

  bool get _hasActiveSubtitleIndicator {
    if (_t2sEnabled) return true;
    if (_selectedSubKey == 'off') return false;
    if (_selectedSubKey != null && _selectedSubKey!.isNotEmpty) return true;
    if (widget.controller.attachedLocalSubPath != null) return true;
    final embeddedCount = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .length;
    return _isRealMedia && embeddedCount > 0;
  }

  String _currentSubtitleLabel() {
    if (_selectedSubKey == 'off') return '已关闭字幕';
    if (_selectedSubKey != null && _selectedSubKey!.startsWith('ext:')) {
      return p.basename(_selectedSubKey!.substring(4));
    }
    if (widget.controller.attachedLocalSubPath != null) {
      return p.basename(widget.controller.attachedLocalSubPath!);
    }
    if (_selectedSubKey != null && _selectedSubKey!.startsWith('emb:')) {
      final id = _selectedSubKey!.substring(4);
      final found = _tracks.subtitle.where((e) => e.id == id).firstOrNull;
      if (found != null) {
        return '内封 · ${found.title ?? found.language ?? found.id}';
      }
    }
    return '自动匹配内封字幕';
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    widget.controller.removeListener(_onControllerUpdated);
    _onlineSearchCtrl.dispose();
    _sideScrollCtrl.dispose();
    _hudCtrl.dispose();
    _posNotifier.dispose();
    _durNotifier.dispose();
    _bufNotifier.dispose();
    _rightHoldTimer?.cancel();
    _osdTimer?.cancel();
    _screenshotBannerTimer?.cancel();
    _resumeBannerTimer?.cancel();
    _persistTimer?.cancel();
    _statsTimer?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _errorSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _bufferSub?.cancel();
    _tracksSub?.cancel();
    _widthSub?.cancel();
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
    final gpuStatusBadge = '$gpuShort · ${telemetry.hwdecCurrent}';

    // 1. 真全屏纯黑影院模式（统一由 PlayerHudController 控制全屏光标与顶/底悬浮 UI 自动隐藏）
    if (_cinemaMode) {
      return Material(
        color: RhodesPalette.cinemaBackdrop,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerHover: (e) => _hudCtrl.handlePointerHover(e.position),
          child: ListenableBuilder(
            listenable: _hudCtrl,
            builder: (context, _) {
              final showCinemaHud = _hudCtrl.effectiveHudVisible;
              return MouseRegion(
                cursor: _hudCtrl.shouldHideCursor
                    ? SystemMouseCursors.none
                    : MouseCursor.defer,
                onExit: (_) => _hudCtrl.onViewportPointerExit(),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: _buildVideoViewport(inCinemaMode: true),
                      ),
                    ),
                    Positioned(
                      top: 16,
                      left: 20,
                      right: 20,
                      child: AnimatedOpacity(
                        opacity: showCinemaHud ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 220),
                        child: IgnorePointer(
                          ignoring: !showCinemaHud,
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
                                  backgroundColor: RhodesPalette.accentCyan
                                      .withValues(alpha: 0.18),
                                  foregroundColor: RhodesPalette.accentCyan,
                                  side: BorderSide(
                                    color: RhodesPalette.accentCyan
                                        .withValues(alpha: 0.5),
                                  ),
                                  shape: const StadiumBorder(),
                                ),
                                onPressed: () => _toggleCinemaMode(false),
                                icon: const Icon(
                                  Icons.fullscreen_exit_rounded,
                                  size: 16,
                                ),
                                label: const Text(
                                  '退出纯黑影院 (ESC)',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
    }

    // 2. V4.1.2 一屏剧场主布局：极窄边距 + 左 16:9 大视频 + 右战术冷灰等高片源栏 + 底部「动画标题+选集」融合主卡片
    return Material(
      color: RhodesPalette.bgCanvas,
      child: RhodesGlobalCanvas(
        child: Column(
          children: [
            _buildTopBar(gpuShort: gpuShort, gpuStatusBadge: gpuStatusBadge),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final viewportW = constraints.maxWidth;
                  final viewportH = constraints.maxHeight;
                  const hMargin = 18.0;
                  const midGap = 14.0;
                  const bottomGap = 16.0;

                  final fullStageW = math.max(320.0, viewportW - hMargin * 2);
                  final isTheaterRow = fullStageW >= 880.0;

                  if (!isTheaterRow) {
                    final videoH = fullStageW * 9.0 / 16.0;
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(
                        hMargin,
                        12,
                        hMargin,
                        20,
                      ),
                      child: SizedBox(
                        width: fullStageW,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildRoundedVideoCard(
                              width: fullStageW,
                              height: videoH,
                            ),
                            const SizedBox(height: bottomGap),
                            _buildRightSourcePanel(
                              width: fullStageW,
                              height: 360,
                            ),
                            const SizedBox(height: bottomGap),
                            _buildTitleAndEpisodesCard(width: fullStageW),
                            BangumiDetailSection(
                              controller: widget.controller,
                              item: widget.item,
                              width: fullStageW,
                              onBundleLoaded: (bundle) {
                                if (mounted) {
                                  setState(() => _detailBundle = bundle);
                                }
                              },
                              onOpenRelatedAnime: (relItem) {
                                widget.onSwitchAnime?.call(relItem);
                              },
                              onShowToast: widget.onShowToast,
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  const reserveEpisodesH = 112.0;
                  final availMiddleH =
                      (viewportH - 26.0 - bottomGap - reserveEpisodesH)
                          .clamp(380.0, 820.0);
                  final minSide = fullStageW >= 1360.0 ? 420.0 : 380.0;

                  double videoHeight = availMiddleH;
                  double videoWidth = videoHeight * 16.0 / 9.0;
                  double sideWidth = fullStageW - videoWidth - midGap;

                  if (sideWidth < minSide) {
                    sideWidth = minSide;
                    videoWidth =
                        math.max(460.0, fullStageW - sideWidth - midGap);
                    videoHeight = videoWidth * 9.0 / 16.0;
                    if (videoHeight > availMiddleH) {
                      videoHeight = availMiddleH;
                      videoWidth = videoHeight * 16.0 / 9.0;
                      sideWidth = (fullStageW - videoWidth - midGap)
                          .clamp(minSide, 540.0);
                    }
                  } else if (sideWidth > 540.0) {
                    sideWidth = 540.0;
                  }

                  final stageWidth = videoWidth + midGap + sideWidth;

                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      hMargin,
                      12,
                      hMargin,
                      16,
                    ),
                    child: Center(
                      child: SizedBox(
                        width: stageWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 中段主体行：左严格 16:9 视频卡片 + 右侧加宽等高战术冷灰片源面板
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildRoundedVideoCard(
                                  width: videoWidth,
                                  height: videoHeight,
                                ),
                                const SizedBox(width: midGap),
                                _buildRightSourcePanel(
                                  width: sideWidth,
                                  height: videoHeight,
                                ),
                              ],
                            ),
                            const SizedBox(height: bottomGap),

                            // V4.1.2 融合主卡片：上半「动画标题头」+ 下半「选集区」
                            _buildTitleAndEpisodesCard(width: stageWidth),

                            // 下滑展示 Bangumi 剧情简介与评分分布 / 角色与 CV / Staff / 系列关联
                            BangumiDetailSection(
                              controller: widget.controller,
                              item: widget.item,
                              width: stageWidth,
                              onBundleLoaded: (bundle) {
                                if (mounted) {
                                  setState(() => _detailBundle = bundle);
                                }
                              },
                              onOpenRelatedAnime: (relItem) {
                                widget.onSwitchAnime?.call(relItem);
                              },
                              onShowToast: widget.onShowToast,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== 1. 52PX TOP BAR ====================

  Widget _buildTopBar({
    required String gpuShort,
    required String gpuStatusBadge,
  }) {
    final work = widget.item.work;
    final hasError = _pipelineError != null;
    final hasBtSpeed = _liveStats != null && _sourceMode == PlayerSourceMode.bt;

    final String statusPillText;
    final Color statusBg;
    final Color statusBorder;
    final Color statusFg;

    if (hasError) {
      statusPillText = _pipelineError!;
      statusBg = const Color(0x18EF4444);
      statusBorder = const Color(0x45EF4444);
      statusFg = const Color(0xFFB91C1C);
    } else if (hasBtSpeed) {
      statusPillText =
          '${_liveStats!.formattedSpeed} · ${_liveStats!.activePeers}节点 · $gpuStatusBadge';
      statusBg = RhodesPalette.accentCyan.withValues(alpha: 0.13);
      statusBorder = RhodesPalette.accentCyan.withValues(alpha: 0.30);
      statusFg = RhodesPalette.accentCyanDark;
    } else if (_isBusy || _isMpvBuffering) {
      statusPillText =
          '${_isMpvBuffering ? "缓冲中 · " : ""}$_pipelineStatus';
      statusBg = RhodesPalette.accentGold.withValues(alpha: 0.16);
      statusBorder = RhodesPalette.accentAmber.withValues(alpha: 0.32);
      statusFg = RhodesPalette.accentAmber;
    } else {
      statusPillText = gpuStatusBadge;
      statusBg = RhodesPalette.accentCyan.withValues(alpha: 0.12);
      statusBorder = RhodesPalette.accentCyan.withValues(alpha: 0.28);
      statusFg = RhodesPalette.accentCyanDark;
    }

    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.zero,
      showHorizontalBorder: false,
      color: const Color(0xDCF8FAFC),
      borderColor: const Color(0xEBFFFFFF),
      boxShadow: const [
        BoxShadow(
          color: Color(0x0D1C242B),
          blurRadius: 14,
          offset: Offset(0, 2),
        ),
      ],
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.only(left: 18, right: 12),
          child: Row(
            children: [
              // ← 返回
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: _handleBack,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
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
                        SizedBox(width: 4),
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
              const SizedBox(width: 12),

              // 番剧标题
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: Text(
                  work.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMain,
                  ),
                ),
              ),

              // 当前集数 EP.XX
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF0F6),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'EP.${_activeEp.toString().padLeft(2, '0')}',
                  style: RhodesPalette.mono(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textSecondary,
                  ),
                ),
              ),

              // 精简实时状态胶囊（显卡硬解 / BT 网速 / 错误）
              const SizedBox(width: 8),
              Tooltip(
                message: statusPillText,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: statusBg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: statusBorder),
                    ),
                    child: Text(
                      statusPillText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: RhodesPalette.mono(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: statusFg,
                      ),
                    ),
                  ),
                ),
              ),

              // 中间拖动区：吃满剩余宽度，确保窗口控制按钮严格靠右对齐
              const Expanded(
                child: DragToMoveArea(
                  child: SizedBox.expand(),
                ),
              ),

              // 最右侧：- □ × 窗口控制按钮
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
    );
  }

  // ==================== 2. LEFT STRICT 16:9 VIDEO CARD & SUBTITLE POPOVER ====================

  Widget _buildRoundedVideoCard({
    required double width,
    required double height,
  }) {
    return SizedBox(
      width: width,
      height: height,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.78),
            width: 1,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x221C242B),
              blurRadius: 26,
              offset: Offset(0, 10),
            ),
            BoxShadow(
              color: Color(0x0D1C242B),
              blurRadius: 8,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(15),
          child: _buildVideoViewport(inCinemaMode: false),
        ),
      ),
    );
  }

  Widget _buildVideoViewport({required bool inCinemaMode}) {
    final work = widget.item.work;
    final showBackdropOverlay = !_isRealMedia || !_hasFirstVideoFrame;
    final showLoadingIndicator =
        _isBusy || (_isRealMedia && !_hasFirstVideoFrame);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerHover: (e) {
        if (!inCinemaMode) {
          _hudCtrl.handlePointerHover(e.position);
        }
      },
      child: MouseRegion(
        onExit: inCinemaMode ? null : (_) => _hudCtrl.onViewportPointerExit(),
        child: Container(
          color: const Color(0xFF0A0E16),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. 底层真实 MPV 视频画面（提前挂载，待第一帧解码就绪后上层随机封面平滑淡出）
              if (_isRealMedia)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_subtitlePopoverOpen) {
                      _setSubtitlePopoverOpen(false);
                      return;
                    }
                    widget.controller.mpvService.player.playOrPause();
                    _bumpHudVisibility();
                  },
                  onDoubleTap: () => _toggleCinemaMode(!_cinemaMode),
                  child: Video(
                    controller: widget.controller.mpvService.videoController,
                    controls: NoVideoControls,
                    fill: Colors.black,
                  ),
                ),

            // 2. V4.0 自定义随机封面层（用户目录 + 内置目录联合随机，防连抽，首帧就绪后 380ms 平滑淡出）
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !showBackdropOverlay,
                child: AnimatedOpacity(
                  opacity: showBackdropOverlay ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 380),
                  curve: Curves.easeOutCubic,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_backdropSource != null)
                        Positioned.fill(
                          child: _backdropSource!.isLocalFile
                              ? Image.file(
                                  File(_backdropSource!.path),
                                  fit: BoxFit.cover,
                                  width: double.infinity,
                                  height: double.infinity,
                                  alignment: Alignment.center,
                                  filterQuality: FilterQuality.high,
                                  gaplessPlayback: true,
                                )
                              : Image.asset(
                                  _backdropSource!.path,
                                  fit: BoxFit.cover,
                                  width: double.infinity,
                                  height: double.infinity,
                                  alignment: Alignment.center,
                                  filterQuality: FilterQuality.high,
                                  gaplessPlayback: true,
                                ),
                        )
                      else if (work.hasLandscapeBanner || work.hasPoster)
                        Positioned.fill(
                          child: RhodesCachedImage(
                            url: work.hasLandscapeBanner
                                ? work.bannerUrl
                                : work.posterUrl,
                            cacheManager: widget.controller.cacheManager,
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -0.2),
                            cacheWidth: 1920,
                          ),
                        ),
                      // 柔和暗色渐变蒙版，保证播放按钮、标题与加载转圈提示清晰锐利
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                const Color(0xFF0A0F18)
                                    .withValues(alpha: 0.34),
                                const Color(0xFF0A0F18)
                                    .withValues(alpha: 0.50),
                                const Color(0xFF0A0F18)
                                    .withValues(alpha: 0.70),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Center(
                        child: showLoadingIndicator
                            ? Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const SizedBox(
                                    width: 36,
                                    height: 36,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 3.0,
                                      color: RhodesPalette.accentCyan,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 32,
                                    ),
                                    child: Text(
                                      _pipelineStatus,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        shadows: [
                                          Shadow(
                                            color: Color(0xAA000000),
                                            blurRadius: 10,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      onTap: _handleCenterIdleAction,
                                      child: Container(
                                        width: 62,
                                        height: 62,
                                        decoration: BoxDecoration(
                                          color: RhodesPalette.accentCyan
                                              .withValues(alpha: 0.92),
                                          shape: BoxShape.circle,
                                          boxShadow: [
                                            BoxShadow(
                                              color: RhodesPalette.accentCyan
                                                  .withValues(alpha: 0.42),
                                              blurRadius: 24,
                                              offset: const Offset(0, 6),
                                            ),
                                          ],
                                        ),
                                        child: const Icon(
                                          Icons.play_arrow_rounded,
                                          color: Colors.white,
                                          size: 35,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 32,
                                    ),
                                    child: Text(
                                      work.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.3,
                                        shadows: [
                                          Shadow(
                                            color: Color(0xB8000000),
                                            blurRadius: 12,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 36,
                                    ),
                                    child: Text(
                                      _pipelineError ?? _pipelineStatus,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: _pipelineError != null
                                            ? const Color(0xFFFCA5A5)
                                            : Colors.white
                                                .withValues(alpha: 0.84),
                                        fontSize: 12,
                                        shadows: const [
                                          Shadow(
                                            color: Color(0xA0000000),
                                            blurRadius: 8,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // V4.0 长按 → 2.0x 倍速中顶部胶囊提示
            if (_isTemp2xSpeed)
              Positioned(
                top: 16,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC0F172A),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: RhodesPalette.accentCyan.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.fast_forward_rounded,
                            size: 15,
                            color: RhodesPalette.accentCyan,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '2.0x 倍速中 >>',
                            style: RhodesPalette.mono(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // V4.0 轻量 OSD（快进/快退/音量条/跳过 85s/暂停播放）
            if (_osdMessage != null)
              Positioned(
                top: _isTemp2xSpeed ? 56 : 20,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xC90F172A),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_osdIcon != null) ...[
                            Icon(
                              _osdIcon,
                              size: 16,
                              color: RhodesPalette.accentCyan,
                            ),
                            const SizedBox(width: 7),
                          ],
                          Text(
                            _osdMessage!,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                          if (_osdVolumeRatio != null) ...[
                            const SizedBox(width: 10),
                            SizedBox(
                              width: 74,
                              height: 5,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(999),
                                child: LinearProgressIndicator(
                                  value: _osdVolumeRatio!.clamp(0.0, 1.0),
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.22),
                                  valueColor: const AlwaysStoppedAnimation(
                                    RhodesPalette.accentCyan,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // V4.0 断点续播轻量提示（附「从头播放」）
            if (_resumeBannerSeconds != null && _hasFirstVideoFrame)
              Positioned(
                left: inCinemaMode ? 26 : 16,
                bottom: inCinemaMode ? 104 : 94,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xD90E1520),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.history_rounded,
                        size: 14,
                        color: RhodesPalette.accentCyan,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '已续播至 ${_fmt(_resumeBannerSeconds!)}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 10),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () {
                            widget.controller.mpvService.player
                                .seek(Duration.zero);
                            setState(() => _resumeBannerSeconds = null);
                            _showOsd('已重头播放', icon: Icons.replay_rounded);
                          },
                          child: const Text(
                            '从头播放',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: RhodesPalette.accentCyan,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // V4.0 截帧成功右下角快捷提示（打开目录 / 设为加载封面）
            if (_lastSavedScreenshot != null)
              Positioned(
                right: inCinemaMode ? 26 : 16,
                bottom: inCinemaMode ? 104 : 94,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xE00E1520),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: RhodesPalette.accentCyan.withValues(alpha: 0.42),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.camera_alt_rounded,
                        size: 15,
                        color: RhodesPalette.accentCyan,
                      ),
                      const SizedBox(width: 7),
                      const Text(
                        '已保存无损截帧',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 10),
                      _bannerActionChip(
                        '打开目录',
                        onTap: () =>
                            _openScreenshotFolder(_lastSavedScreenshot!),
                      ),
                      const SizedBox(width: 6),
                      _bannerActionChip(
                        '设为加载封面',
                        highlight: true,
                        onTap: () => _promoteScreenshotToBackdrop(
                          _lastSavedScreenshot!,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // 点击外部自动收起字幕浮层
            if (_subtitlePopoverOpen)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () => _setSubtitlePopoverOpen(false),
                  child: const SizedBox.expand(),
                ),
              ),

            // 字幕控制向上悬浮卡片（点击外部自动收起）
            if (_subtitlePopoverOpen)
              Positioned(
                right: inCinemaMode ? 24 : 14,
                bottom: inCinemaMode ? 104 : 96,
                child: _buildSubtitlePopoverCard(),
              ),

            // V4.1.2 底部半透明深色毛玻璃悬浮播控条（局部 ListenableBuilder 驱动显隐 + 独立进度条 ValueNotifier 刷新）
            Positioned(
              left: inCinemaMode ? 24 : 14,
              right: inCinemaMode ? 24 : 14,
              bottom: inCinemaMode ? 20 : 12,
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerHover: (e) =>
                    _hudCtrl.handlePointerHover(e.position, onControls: true),
                child: MouseRegion(
                  onExit: (_) => _hudCtrl.onControlsPointerExit(),
                  child: ListenableBuilder(
                    listenable: _hudCtrl,
                    builder: (context, hudChild) {
                      final showHud = _hudCtrl.effectiveHudVisible;
                      return AnimatedOpacity(
                        opacity: showHud ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 220),
                        child: IgnorePointer(
                          ignoring: !showHud,
                          child: hudChild,
                        ),
                      );
                    },
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                          decoration: BoxDecoration(
                            color: const Color(0xBC0E1520),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // 局部隔离刷新的进度条、缓冲条与时间文本（不触发外层组件树重建）
                              _IsolatedProgressBar(
                                posNotifier: _posNotifier,
                                durNotifier: _durNotifier,
                                bufNotifier: _bufNotifier,
                                formatTime: _fmt,
                                onScrubStart: () => _hudCtrl.setScrubbing(true),
                                onSeekSeconds: (sec) {
                                  _hudCtrl.wakeFromInteraction();
                                  if (_isRealMedia) {
                                    widget.controller.mpvService.player
                                        .seek(Duration(seconds: sec));
                                  }
                                },
                                onScrubEnd: () {
                                  _hudCtrl.setScrubbing(false);
                                  _persistCurrentProgress();
                                },
                              ),

                            // 播控按钮行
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
                                      _bumpHudVisibility();
                                      if (_isRealMedia) {
                                        widget.controller.mpvService.player
                                            .playOrPause();
                                      } else {
                                        _handleCenterIdleAction();
                                      }
                                    },
                                    child: Container(
                                      width: 30,
                                      height: 30,
                                      decoration: const BoxDecoration(
                                        color: RhodesPalette.accentCyan,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        _realPlaying
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        color: Colors.white,
                                        size: 19,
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
                                const SizedBox(width: 12),

                                // 音量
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
                                  width: 78,
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 2.5,
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 4.5,
                                      ),
                                      overlayShape:
                                          const RoundSliderOverlayShape(
                                        overlayRadius: 9,
                                      ),
                                      activeTrackColor:
                                          RhodesPalette.accentCyan,
                                      inactiveTrackColor:
                                          Colors.white.withValues(alpha: 0.24),
                                      thumbColor: Colors.white,
                                    ),
                                    child: Slider(
                                      min: 0,
                                      max: 100,
                                      value: _muted ? 0 : _volume,
                                      onChanged: (v) {
                                        _bumpHudVisibility();
                                        setState(() {
                                          _volume = v;
                                          _muted = v == 0;
                                        });
                                        widget.controller.mpvService
                                            .setVolume(v);
                                      },
                                    ),
                                  ),
                                ),
                                const Spacer(),

                                // V4.0 跳过 OP/ED (+85s) 小按钮
                                Tooltip(
                                  message: '跳过 OP / ED (+85s · 快捷键 P 或 ])',
                                  child: MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      onTap: _skipOpEd,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white
                                              .withValues(alpha: 0.14),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          '+85s',
                                          style: RhodesPalette.mono(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),

                                // V4.0 无损截帧小图标
                                _HudIconBtn(
                                  icon: Icons.camera_alt_outlined,
                                  tooltip: '无损截帧 (快捷键 S)',
                                  onTap: _captureCleanScreenshot,
                                ),
                                const SizedBox(width: 8),

                                // V3.5 播控条「字幕」按钮（紧贴 1.0x 左侧，带激活亮青小圆点）
                                MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () => _setSubtitlePopoverOpen(
                                      !_subtitlePopoverOpen,
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: _subtitlePopoverOpen
                                            ? RhodesPalette.accentCyan
                                                .withValues(alpha: 0.28)
                                            : Colors.white
                                                .withValues(alpha: 0.14),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: Border.all(
                                          color: _subtitlePopoverOpen
                                              ? RhodesPalette.accentCyan
                                                  .withValues(alpha: 0.72)
                                              : Colors.white
                                                  .withValues(alpha: 0.14),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.subtitles_outlined,
                                            size: 14,
                                            color: _subtitlePopoverOpen
                                                ? RhodesPalette.accentCyan
                                                : Colors.white,
                                          ),
                                          const SizedBox(width: 4),
                                          const Text(
                                            '字幕',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white,
                                            ),
                                          ),
                                          if (_hasActiveSubtitleIndicator) ...[
                                            const SizedBox(width: 5),
                                            Container(
                                              width: 6,
                                              height: 6,
                                              decoration: const BoxDecoration(
                                                color: RhodesPalette.accentCyan,
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),

                                // 倍速
                                PopupMenuButton<double>(
                                  tooltip: '播放倍速',
                                  onSelected: (rate) {
                                    setState(() => _playbackRate = rate);
                                    widget.controller.mpvService.setRate(rate);
                                  },
                                  itemBuilder: (_) =>
                                      const [0.75, 1.0, 1.25, 1.5, 2.0]
                                          .map(
                                            (r) => PopupMenuItem<double>(
                                              value: r,
                                              child: Text('${r}x'),
                                            ),
                                          )
                                          .toList(),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.white.withValues(alpha: 0.14),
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
                                const SizedBox(width: 8),

                                // 纯黑全屏影院模式按钮
                                MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () =>
                                        _toggleCinemaMode(!_cinemaMode),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 4.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: RhodesPalette.accentCyan
                                            .withValues(alpha: 0.22),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: Border.all(
                                          color: RhodesPalette.accentCyan
                                              .withValues(alpha: 0.52),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            _cinemaMode
                                                ? Icons.fullscreen_exit_rounded
                                                : Icons.fullscreen_rounded,
                                            size: 15,
                                            color: RhodesPalette.accentCyan,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            _cinemaMode ? '退出影院' : '纯黑全屏',
                                            style: const TextStyle(
                                              fontSize: 11,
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
                  ),
                ),
              ),
            ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _bannerActionChip(
    String label, {
    bool highlight = false,
    required VoidCallback onTap,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: highlight
                ? RhodesPalette.accentCyan
                : Colors.white.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCollectionStatusButton() {
    final currentStatus =
        widget.controller.getCollectionStatus(widget.item.work.id);
    final isCollected = currentStatus != null;

    return PopupMenuButton<String>(
      tooltip: '收藏与追番状态',
      onSelected: (val) async {
        if (val == 'none') {
          await widget.controller.setCollectionStatus(widget.item, null);
          widget.onShowToast('已移出收藏');
        } else {
          final st = CollectionStatus.fromKey(val);
          await widget.controller.setCollectionStatus(widget.item, st);
          widget.onShowToast('已标记为「${st.label}」');
        }
      },
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      color: const Color(0xF8FFFFFF),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'watching',
          height: 36,
          child: Row(
            children: [
              Icon(
                Icons.play_circle_outline_rounded,
                size: 16,
                color: currentStatus == CollectionStatus.watching
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textSecondary,
              ),
              const SizedBox(width: 8),
              const Text('在看', style: TextStyle(fontSize: 12.5)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'wish',
          height: 36,
          child: Row(
            children: [
              Icon(
                Icons.bookmark_border_rounded,
                size: 16,
                color: currentStatus == CollectionStatus.wish
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textSecondary,
              ),
              const SizedBox(width: 8),
              const Text('想看', style: TextStyle(fontSize: 12.5)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'watched',
          height: 36,
          child: Row(
            children: [
              Icon(
                Icons.check_circle_outline_rounded,
                size: 16,
                color: currentStatus == CollectionStatus.watched
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textSecondary,
              ),
              const SizedBox(width: 8),
              const Text('看过', style: TextStyle(fontSize: 12.5)),
            ],
          ),
        ),
        if (isCollected)
          const PopupMenuItem(
            value: 'none',
            height: 36,
            child: Row(
              children: [
                Icon(
                  Icons.star_outline_rounded,
                  size: 16,
                  color: Color(0xFFDC2626),
                ),
                SizedBox(width: 8),
                Text(
                  '取消收藏',
                  style: TextStyle(fontSize: 12.5, color: Color(0xFFDC2626)),
                ),
              ],
            ),
          ),
      ],
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: isCollected
              ? RhodesPalette.accentCyan.withValues(alpha: 0.14)
              : Colors.white.withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isCollected
                ? RhodesPalette.accentCyan.withValues(alpha: 0.55)
                : const Color(0xFFDDE5EE),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isCollected ? Icons.star_rounded : Icons.star_border_rounded,
              size: 15,
              color: isCollected
                  ? RhodesPalette.accentCyanDark
                  : RhodesPalette.textSecondary,
            ),
            const SizedBox(width: 4),
            Text(
              isCollected ? currentStatus.label : '收藏',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: isCollected
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textMain,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 播放器内部向上弹出的半透明字幕浮层卡片（内封轨切换 + 外挂 ASS/SRT + OpenCC + 时间轴微调）
  Widget _buildSubtitlePopoverCard() {
    final embeddedSubs = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final audioTracks =
        _tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final subDelay = widget.controller.mpvService.subDelaySeconds;
    final subDelayText =
        '${subDelay >= 0 ? '+' : ''}${subDelay.toStringAsFixed(1)}s';

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: Container(
          width: 318,
          constraints: const BoxConstraints(maxHeight: 350),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: const Color(0xEA101824),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 24,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 抬头 + 外挂 ASS/SRT 按钮
                Row(
                  children: [
                    const Text(
                      '字幕与特效设置',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: _pickExternalSubtitle,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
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
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.upload_file_rounded,
                                size: 13,
                                color: RhodesPalette.accentCyan,
                              ),
                              SizedBox(width: 4),
                              Text(
                                '外挂 ASS / SRT',
                                style: TextStyle(
                                  fontSize: 10.5,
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
                const SizedBox(height: 5),
                Text(
                  '当前：${_currentSubtitleLabel()}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: Colors.white.withValues(alpha: 0.66),
                  ),
                ),

                // 内封 / 已关联外挂字幕轨切换
                if (embeddedSubs.isNotEmpty || _dbExternalSubs.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _DarkSubChip(
                        label: '关闭字幕',
                        active: _selectedSubKey == 'off',
                        onTap: () => _selectSubtitleOption('off'),
                      ),
                      ...embeddedSubs.map((t) {
                        final key = 'emb:${t.id}';
                        final label =
                            '内封 · ${t.title ?? t.language ?? t.id}';
                        return _DarkSubChip(
                          label: label,
                          active: _selectedSubKey == key,
                          onTap: () => _selectSubtitleOption(key),
                        );
                      }),
                      ..._dbExternalSubs.map((s) {
                        final key = 'ext:${s.filePath}';
                        return _DarkSubChip(
                          label: '外挂 · ${s.label}',
                          active: _selectedSubKey == key,
                          onTap: () => _selectSubtitleOption(key),
                        );
                      }),
                    ],
                  ),
                ],

                // 多音轨快捷切换（若有）
                if (_isRealMedia && audioTracks.length > 1) ...[
                  const SizedBox(height: 10),
                  Text(
                    '音轨切换',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white.withValues(alpha: 0.62),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: audioTracks.map((a) {
                      return _DarkSubChip(
                        label: a.title ?? a.language ?? a.id,
                        active: _selectedAudioId == a.id,
                        onTap: () async {
                          setState(() => _selectedAudioId = a.id);
                          await widget.controller.mpvService.player
                              .setAudioTrack(a);
                        },
                      );
                    }).toList(),
                  ),
                ],

                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Divider(
                    height: 1,
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),

                // OpenCC 一键繁转简
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'OpenCC 一键繁转简',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                          Text(
                            '保留 ASS 特效与样式标签',
                            style: TextStyle(
                              fontSize: 10,
                              color: Colors.white.withValues(alpha: 0.58),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Transform.scale(
                      scale: 0.85,
                      child: Switch(
                        value: _t2sEnabled,
                        activeThumbColor: Colors.white,
                        activeTrackColor: RhodesPalette.accentCyan,
                        inactiveTrackColor:
                            Colors.white.withValues(alpha: 0.18),
                        onChanged: (_) => _toggleT2s(),
                      ),
                    ),
                  ],
                ),

                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Divider(
                    height: 1,
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),

                // 时间轴微调
                Row(
                  children: [
                    const Text(
                      '时间轴微调',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      subDelayText,
                      style: RhodesPalette.mono(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: RhodesPalette.accentCyan,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    children: [
                      _DarkDelaySegment(
                        label: '-0.5',
                        onTap: () => _adjustSubDelay(-0.5),
                      ),
                      _DarkDelaySegment(
                        label: '-0.1',
                        onTap: () => _adjustSubDelay(-0.1),
                      ),
                      _DarkDelaySegment(
                        label: '0',
                        highlighted: subDelay.abs() < 0.05,
                        onTap: () => _adjustSubDelay(0),
                      ),
                      _DarkDelaySegment(
                        label: '+0.1',
                        onTap: () => _adjustSubDelay(0.1),
                      ),
                      _DarkDelaySegment(
                        label: '+0.5',
                        onTap: () => _adjustSubDelay(0.5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 点击居中大播放钮的智能行为
  void _handleCenterIdleAction() {
    if (_sourceMode == PlayerSourceMode.online) {
      if (widget.controller.enabledKazumiRules.isEmpty) {
        widget.onOpenRuleManager();
        return;
      }
      if (_onlineRoads.isNotEmpty) {
        final chapters = _onlineRoads[_selectedRoadIndex].chapters;
        if (chapters.isNotEmpty) {
          final target =
              chapters.where((c) => c.index == _activeEp).firstOrNull ??
                  chapters.first;
          _playOnlineChapter(target);
          return;
        }
      }
      _loadOnlineRuleAt(_selectedRuleIndex);
    } else if (_sourceMode == PlayerSourceMode.bt) {
      if (_btCandidates.isNotEmpty) {
        _switchBtEpisode(_activeEp, autoPlay: true);
      } else {
        _searchBtSources();
      }
    } else {
      if (_localStreams.isNotEmpty) {
        _openLocalMedia(_localStreams.first.uri);
      } else {
        _pickLocalVideo();
      }
    }
  }

  // ==================== 3. RIGHT EQUAL-HEIGHT WIDE SOURCE PANEL ====================

  Widget _buildRightSourcePanel({
    required double width,
    required double height,
  }) {
    return SizedBox(
      width: width,
      height: height,
      child: _PlayerSurfaceCard(
        padding: EdgeInsets.zero,
        backgroundColor: const Color(0xF5F3F6FA),
        borderColor: const Color(0xFFDDE5EE),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 固定顶部区（不随列表滚动）：三等分标签 + 当前模式紧凑筛选条 + 细分割线
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEDF1F5),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Row(
                      children: [
                        _buildModeTab(PlayerSourceMode.online, '在线'),
                        _buildModeTab(PlayerSourceMode.bt, 'BT'),
                        _buildModeTab(PlayerSourceMode.local, '本地'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildRightFixedSubHeader(),
                ],
              ),
            ),
            const Divider(height: 1, color: RhodesPalette.hairline),

            // 可滚动列表区：ClipRect + 顶部 12px 留白，确保第一条推荐片源完整露出永不被截断
            Expanded(
              child: ClipRect(
                child: SingleChildScrollView(
                  controller: _sideScrollCtrl,
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                  child: switch (_sourceMode) {
                    PlayerSourceMode.online => _buildOnlineRightTab(),
                    PlayerSourceMode.bt => _buildBtRightTab(),
                    PlayerSourceMode.local => _buildLocalRightTab(),
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 右侧面板固定顶部二级工具栏（不随列表滚动）
  Widget _buildRightFixedSubHeader() {
    switch (_sourceMode) {
      case PlayerSourceMode.online:
        final rules = widget.controller.enabledKazumiRules;
        final safeRuleIdx =
            rules.isEmpty ? 0 : _selectedRuleIndex.clamp(0, rules.length - 1);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 34,
                    child: TextField(
                      controller: _onlineSearchCtrl,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: RhodesPalette.textMain,
                      ),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (val) => _loadOnlineRuleAt(
                        safeRuleIdx,
                        customKeyword: val,
                      ),
                      decoration: InputDecoration(
                        hintText: '微调搜索词（如改简短译名）',
                        hintStyle: const TextStyle(
                          fontSize: 11.5,
                          color: RhodesPalette.textMuted,
                        ),
                        filled: true,
                        fillColor: const Color(0xFFF4F7FA),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide:
                              const BorderSide(color: Color(0xFFE2E8F0)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide:
                              const BorderSide(color: Color(0xFFE2E8F0)),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide: const BorderSide(
                            color: RhodesPalette.accentCyan,
                            width: 1.3,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  height: 34,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: RhodesPalette.accentCyan,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      minimumSize: Size.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    onPressed: _isBusy || rules.isEmpty
                        ? null
                        : () => _loadOnlineRuleAt(
                              safeRuleIdx,
                              customKeyword: _onlineSearchCtrl.text,
                            ),
                    child: const Icon(Icons.search_rounded, size: 16),
                  ),
                ),
                const SizedBox(width: 6),
                _CompactActionBtn(
                  label: '规则管理',
                  icon: Icons.tune_rounded,
                  highlight: rules.isEmpty,
                  onTap: widget.onOpenRuleManager,
                ),
              ],
            ),
          ],
        );
      case PlayerSourceMode.bt:
        return Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: const [
                  ('best', '综合最佳'),
                  ('bd', 'BD'),
                  ('webdl', 'WEB-DL'),
                  ('batch', '合集'),
                ].map((tab) {
                  return _SmallPill(
                    label: tab.$2,
                    active: _btCategory == tab.$1,
                    onTap: () => _selectBtCategory(tab.$1),
                    compact: false,
                  );
                }).toList(),
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: '重新检索 BT 磁力源',
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _isBusy ? null : _searchBtSources,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: const Color(0xFFF4F7FA),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Icon(
                    Icons.refresh_rounded,
                    size: 16,
                    color: _isBusy
                        ? RhodesPalette.textMuted
                        : RhodesPalette.accentCyanDark,
                  ),
                ),
              ),
            ),
          ],
        );
      case PlayerSourceMode.local:
        return Row(
          children: [
            const Text(
              '本地原画直出',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMain,
              ),
            ),
            const Spacer(),
            Text(
              'MKV / MP4 / ASS',
              style: RhodesPalette.mono(
                fontSize: 11,
                color: RhodesPalette.textMuted,
              ),
            ),
          ],
        );
    }
  }

  Widget _buildModeTab(PlayerSourceMode mode, String label) {
    final active = _sourceMode == mode;
    return Expanded(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => _switchSourceMode(mode),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(vertical: 7),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? RhodesPalette.accentCyan : Colors.transparent,
              borderRadius: BorderRadius.circular(8.5),
              boxShadow: active
                  ? const [
                      BoxShadow(
                        color: Color(0x2A18C8C4),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                color: active ? Colors.white : RhodesPalette.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOnlineRightTab() {
    final rules = widget.controller.enabledKazumiRules;

    if (rules.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 28),
        decoration: BoxDecoration(
          color: const Color(0xFFF6F8FA),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE5EAF0)),
        ),
        child: Column(
          children: [
            Icon(
              Icons.extension_outlined,
              size: 32,
              color: RhodesPalette.accentCyan.withValues(alpha: 0.8),
            ),
            const SizedBox(height: 10),
            const Text(
              '尚未导入站点规则',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMain,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '导入 Kazumi JSON 规则即可即点即看，无需囤盘。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: RhodesPalette.textMuted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: RhodesPalette.accentCyan,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 9,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: widget.onOpenRuleManager,
                  child: const Text(
                    '导入规则',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: RhodesPalette.textMain,
                    side: const BorderSide(color: Color(0xFFD6DEE7)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 9,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: () => _switchSourceMode(PlayerSourceMode.bt),
                  child: const Text(
                    '先试 BT',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final safeRuleIdx = _selectedRuleIndex.clamp(0, rules.length - 1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 精品站点胶囊
        Row(
          children: [
            const Text(
              '已启用站点',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMuted,
              ),
            ),
            const Spacer(),
            Text(
              '${rules.length} 个',
              style: RhodesPalette.mono(
                fontSize: 11,
                color: RhodesPalette.textMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: List.generate(rules.length, (i) {
            return _SmallPill(
              label: rules[i].name,
              active: i == safeRuleIdx,
              onTap: () => _loadOnlineRuleAt(
                i,
                customKeyword: _onlineSearchCtrl.text,
              ),
            );
          }),
        ),

        // 多匹配条目选择（如有）
        if (_onlineHits.length > 1) ...[
          const SizedBox(height: 12),
          const Text(
            '匹配番剧',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: RhodesPalette.textMuted,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: List.generate(math.min(_onlineHits.length, 6), (i) {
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
          ),
        ],

        // 线路切换
        if (_onlineRoads.isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const Text(
                '播放线路',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMuted,
                ),
              ),
              const Spacer(),
              if (_onlineRoads.length > 1 || rules.length > 1)
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: _switchToNextOnlineRoute,
                    child: const Text(
                      '切下一线 →',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: RhodesPalette.accentCyanDark,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: List.generate(_onlineRoads.length, (i) {
              return _SmallPill(
                label: _onlineRoads[i].roadName,
                active: i == _selectedRoadIndex,
                onTap: () => setState(() {
                  _selectedRoadIndex = i;
                  _selectedChunkIndex = 0;
                }),
              );
            }),
          ),
        ],

        // 紧凑在线状态/报错反馈条
        if (_pipelineError != null || _onlineRoads.isEmpty) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: _pipelineError != null
                  ? const Color(0x14EF4444)
                  : const Color(0xFFF6F8FA),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _pipelineError != null
                    ? const Color(0x40EF4444)
                    : const Color(0xFFE5EAF0),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _pipelineError ?? _pipelineStatus,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: _pipelineError != null
                        ? const Color(0xFFB91C1C)
                        : RhodesPalette.textMuted,
                  ),
                ),
                if (_pipelineError != null) ...[
                  const SizedBox(height: 6),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _switchToNextOnlineRoute,
                      child: const Text(
                        '一键切换下一线路/站点 →',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.accentCyanDark,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildBtRightTab() {
    final epCount = _computeBtEpisodeCount();
    final categoryFiltered =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final sourceGroups =
        MagnetSourceResolver.summarizeSourceGroups(categoryFiltered);
    final lockedKey = _lockedBtSubGroup?.trim().toLowerCase();
    final lockedSummary = lockedKey == null
        ? null
        : sourceGroups
            .where((g) => g.subGroup.trim().toLowerCase() == lockedKey)
            .firstOrNull;
    final poolForDisplay = lockedKey != null
        ? categoryFiltered
            .where((c) => c.subGroup.trim().toLowerCase() == lockedKey)
            .toList()
        : categoryFiltered;
    final displayed = MagnetSourceResolver.rankAndFilterForEpisode(
      poolForDisplay,
      episode: _activeEp,
      preferredSubGroup: _lockedBtSubGroup ?? _activeBtCandidate?.subGroup,
      onlyMatching: false,
    );

    final activeRouteCandidate = lockedKey != null
        ? (MagnetSourceResolver.pickBestFromLockedGroup(
              poolForDisplay,
              lockedSubGroup: _lockedBtSubGroup!,
              episode: _activeEp,
              preferredSubtitleTag: _lockedBtSubtitleTag,
              preferredReleaseType: _lockedBtReleaseType,
              preferredResolution: _lockedBtResolution,
            ) ??
            lockedSummary?.representative)
        : (displayed.isNotEmpty ? displayed.first : null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_btCandidates.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 26),
            decoration: BoxDecoration(
              color: const Color(0xFFF6F8FA),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE5EAF0)),
            ),
            child: Text(
              _isBusy
                  ? '正在并发检索 Nyaa / Mikan / DMHY 并按 InfoHash 合并去重...'
                  : (_btUsedQuery.isNotEmpty
                      ? '关键词「$_btUsedQuery」暂未找到 BT 片源'
                      : '点击上方刷新按钮检索高清 BT 磁力源'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.5,
                color: RhodesPalette.textMuted,
              ),
            ),
          )
        else ...[
          // 字幕组路线列表（顶级白名单置顶，宽敞卡片排版，首条永不截断）
          Row(
            children: [
              const Text(
                '字幕组路线（顶级白名单优先）',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMuted,
                ),
              ),
              const Spacer(),
              Text(
                '共 ${sourceGroups.length} 组',
                style: RhodesPalette.mono(
                  fontSize: 11,
                  color: RhodesPalette.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          if (sourceGroups.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF6F8FA),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                '当前版本筛选下暂无片源，请切回「综合最佳」。',
                style: TextStyle(fontSize: 12, color: RhodesPalette.textMuted),
              ),
            )
          else
            Column(
              children: sourceGroups.take(12).map((g) {
                final isSelected = lockedKey != null &&
                    g.subGroup.trim().toLowerCase() == lockedKey;
                final rep = isSelected && activeRouteCandidate != null
                    ? activeRouteCandidate
                    : g.representative;
                final grade = rep.qualityGrade;
                final seed = rep.seederStatus;
                final isGoodSpeed = seed.level == 'fast' || seed.level == 'ok';
                final hasTag = g.sampleSubtitleTag.isNotEmpty &&
                    g.sampleSubtitleTag != '外挂/未知';

                return Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => _selectFixedBtGroup(g.subGroup),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? RhodesPalette.accentCyan.withValues(alpha: 0.09)
                              : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isSelected
                                ? RhodesPalette.accentCyan
                                : const Color(0xFFE4EAEF),
                            width: isSelected ? 1.5 : 1.0,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(11),
                          child: IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // 选中项左侧亮青竖条高亮
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 150),
                                  width: isSelected ? 4 : 0,
                                  color: RhodesPalette.accentCyan,
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      12,
                                      10,
                                      12,
                                      10,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        // 第一行：14px 粗体字幕组名 + 选中勾选
                                        Row(
                                          children: [
                                            if (g.isPriorityFansub)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  right: 5,
                                                ),
                                                child: Icon(
                                                  Icons.star_rounded,
                                                  size: 16,
                                                  color: isSelected
                                                      ? RhodesPalette
                                                          .accentCyanDark
                                                      : RhodesPalette
                                                          .accentAmber,
                                                ),
                                              ),
                                            Expanded(
                                              child: Text(
                                                g.subGroup,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w700,
                                                  color: isSelected
                                                      ? RhodesPalette
                                                          .accentCyanDark
                                                      : RhodesPalette.textMain,
                                                ),
                                              ),
                                            ),
                                            if (hasTag) ...[
                                              const SizedBox(width: 6),
                                              _TagChip(
                                                g.sampleSubtitleTag,
                                                highlight: rep.isSimplified,
                                              ),
                                            ],
                                            if (isSelected) ...[
                                              const SizedBox(width: 6),
                                              const Icon(
                                                Icons.check_circle_rounded,
                                                size: 17,
                                                color: RhodesPalette.accentCyan,
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 7),

                                        // 第二行：清晰彩色画质 / 做种 / 体积码率徽章横向排布
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 5,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            _MiniStatusBadge(
                                              label: grade.label,
                                              bg: grade.tier == 'S'
                                                  ? const Color(0x22F59E0B)
                                                  : (grade.tier == 'A'
                                                      ? const Color(0x2018C8C4)
                                                      : const Color(0x1864748B)),
                                              fg: grade.tier == 'S'
                                                  ? const Color(0xFFB45309)
                                                  : (grade.tier == 'A'
                                                      ? RhodesPalette
                                                          .accentCyanDark
                                                      : RhodesPalette
                                                          .textSecondary),
                                            ),
                                            _MiniStatusBadge(
                                              label: seed.label,
                                              bg: isGoodSpeed
                                                  ? const Color(0x18059669)
                                                  : const Color(0x1864748B),
                                              fg: isGoodSpeed
                                                  ? const Color(0xFF047857)
                                                  : RhodesPalette.textMuted,
                                            ),
                                            _MiniStatusBadge(
                                              label: rep.formatSizeAndBitrate(
                                                fallbackEpisodeCount: epCount,
                                              ),
                                              bg: Colors.white,
                                              fg: RhodesPalette.textSecondary,
                                            ),
                                            if (g.hasBatchPack)
                                              const _MiniStatusBadge(
                                                label: '含合集',
                                                bg: Color(0x1A18C8C4),
                                                fg: RhodesPalette
                                                    .accentCyanDark,
                                              ),
                                          ],
                                        ),
                                      ],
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
                );
              }).toList(),
            ),

          const SizedBox(height: 4),
          const Divider(height: 1, color: RhodesPalette.hairline),
          const SizedBox(height: 4),

          // 默认折叠的具体磁力明细
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () =>
                setState(() => _btDetailsExpanded = !_btDetailsExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 7),
              child: Row(
                children: [
                  Icon(
                    _btDetailsExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_right_rounded,
                    size: 18,
                    color: RhodesPalette.textSecondary,
                  ),
                  const SizedBox(width: 2),
                  Expanded(
                    child: Text(
                      _btDetailsExpanded
                          ? '收起具体磁力明细 (${displayed.length})'
                          : '展开具体磁力明细 (${displayed.length})',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: RhodesPalette.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    'InfoHash 已去重',
                    style: RhodesPalette.mono(
                      fontSize: 10.5,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),

          if (_btDetailsExpanded && displayed.isNotEmpty) ...[
            const SizedBox(height: 4),
            Column(
              children: displayed.take(15).map((c) {
                final isPlayingThis = _activeBtCandidate?.link == c.link ||
                    (c.infoHash.isNotEmpty &&
                        _activeBtCandidate?.infoHash == c.infoHash);
                final epLabel = c.episodeBadgeLabel;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _playBtCandidate(
                      c,
                      targetEpisodeOverride:
                          c.isBatchPack ? _activeEp : c.episodeNumber,
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: isPlayingThis
                            ? RhodesPalette.accentCyan.withValues(alpha: 0.08)
                            : const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isPlayingThis
                              ? RhodesPalette.accentCyan
                              : const Color(0xFFE5EAF0),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              if (isPlayingThis)
                                const _MiniStatusBadge(
                                  label: '播放中',
                                  bg: RhodesPalette.accentCyan,
                                  fg: Colors.white,
                                ),
                              if (epLabel.isNotEmpty)
                                _TagChip(
                                  epLabel,
                                  highlight: c.matchesEpisode(_activeEp),
                                ),
                              _TagChip(
                                c.subtitleTag,
                                highlight: c.isSimplified,
                              ),
                              _TagChip(c.mergedSourcesLabel),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            c.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              height: 1.35,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            c.formatSizeAndBitrate(
                              fallbackEpisodeCount: epCount,
                            ),
                            style: RhodesPalette.mono(
                              fontSize: 10,
                              color: RhodesPalette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildLocalRightTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropTarget(
          onDragEntered: (_) => setState(() => _isDropHovering = true),
          onDragExited: (_) => setState(() => _isDropHovering = false),
          onDragDone: (details) async {
            setState(() => _isDropHovering = false);
            await _handleDroppedLocalFiles(details.files);
          },
          child: CustomPaint(
            painter: _DashedRRectPainter(
              color: _isDropHovering
                  ? RhodesPalette.accentCyan
                  : const Color(0xFFCBD5E1),
              radius: 12,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 22),
              decoration: BoxDecoration(
                color: _isDropHovering
                    ? RhodesPalette.accentCyan.withValues(alpha: 0.08)
                    : const Color(0xFFF6F8FA),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.drive_folder_upload_rounded,
                    size: 28,
                    color: _isDropHovering
                        ? RhodesPalette.accentCyan
                        : RhodesPalette.textMuted,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '拖放本地 MKV / MP4 / ASS',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    '原画直出不转码 · 自动防归零续播',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: RhodesPalette.accentCyan,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: _pickLocalVideo,
                    icon: const Icon(Icons.folder_open_rounded, size: 15),
                    label: const Text(
                      '选择本地 MKV / MP4 文件',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_localStreams.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            '已关联本地文件 (${_localStreams.length})',
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: RhodesPalette.textMuted,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _localStreams.map((s) {
              return _SmallPill(
                label: p.basename(s.uri),
                onTap: () => _openLocalMedia(s.uri),
                compact: true,
              );
            }).toList(),
          ),
        ],
      ],
    );
  }

  // ==================== 4. V4.1.2 UNIFIED TITLE HEADER + EPISODES MAIN CARD ====================

  Widget _buildTitleAndEpisodesCard({required double width}) {
    final work = widget.item.work;
    final detail = _detailBundle?.detail;
    final rules = widget.controller.enabledKazumiRules;
    final safeRuleIdx =
        rules.isEmpty ? 0 : _selectedRuleIndex.clamp(0, rules.length - 1);
    final onlineChapters = (_sourceMode == PlayerSourceMode.online &&
            _onlineRoads.isNotEmpty)
        ? _onlineRoads[_selectedRoadIndex.clamp(0, _onlineRoads.length - 1)]
            .chapters
        : const <KazumiChapter>[];

    // 计算当前模式下的总集数与路线提示胶囊
    final int totalCount;
    final String routeHint;
    if (_sourceMode == PlayerSourceMode.online) {
      totalCount = onlineChapters.length;
      if (rules.isEmpty) {
        routeHint = '请先在右侧导入或选择在线站点';
      } else if (_onlineRoads.isNotEmpty) {
        final roadName =
            _onlineRoads[_selectedRoadIndex.clamp(0, _onlineRoads.length - 1)]
                .roadName;
        routeHint = '当前源：${rules[safeRuleIdx].name} · $roadName';
      } else {
        routeHint = '当前源：${rules[safeRuleIdx].name}（等待拉取选集）';
      }
    } else if (_sourceMode == PlayerSourceMode.bt) {
      totalCount = _computeBtEpisodeCount();
      routeHint = _lockedBtSubGroup != null
          ? '已锁定：$_lockedBtSubGroup · 点击直接连播'
          : 'BT 模式 · 点击集数自动优选起播';
    } else {
      totalCount = work.totalEpisodes.clamp(1, 200);
      routeHint = '本地直读模式 · 独立保存每集续播进度';
    }

    const chunkSize = 30;
    final chunkCount = totalCount == 0 ? 0 : (totalCount / chunkSize).ceil();
    final activeChunk = _sourceMode == PlayerSourceMode.online
        ? (chunkCount == 0
            ? 0
            : _selectedChunkIndex.clamp(0, chunkCount - 1))
        : (chunkCount == 0 ? 0 : _btChunkIndex.clamp(0, chunkCount - 1));

    final displayTitle = (detail?.displayTitle.isNotEmpty == true)
        ? detail!.displayTitle
        : work.title;
    final originalSub = (detail?.name.isNotEmpty == true &&
            detail!.name != displayTitle)
        ? detail.name
        : (work.originalTitle.isNotEmpty && work.originalTitle != displayTitle
            ? work.originalTitle
            : '');
    final posterUrl = (detail?.posterUrl.isNotEmpty == true)
        ? detail!.posterUrl
        : work.posterUrl;
    final airDateLabel = (detail?.date.isNotEmpty == true)
        ? '放送 ${detail!.date}'
        : '${work.year}年';
    final epsLabel = '全 ${detail?.eps ?? work.totalEpisodes} 话';
    final scoreStr = (detail != null && detail.score > 0)
        ? detail.score.toStringAsFixed(1)
        : (work.score.trim().isNotEmpty &&
                work.score.trim() != '0' &&
                work.score.trim() != '0.0'
            ? work.score.trim()
            : '暂无');
    final ratingTotal = detail?.ratingTotal ?? 0;

    final genreTags = ((detail != null && detail.tags.isNotEmpty)
            ? detail.tags
            : work.categories)
        .where(
          (c) => !const {
            'all',
            'season',
            'seasonal',
            'past',
            'top',
            'movie',
            'calendar',
            'local',
            'category',
            'search',
            '日本',
            'TV',
          }.contains(c),
        )
        .take(5)
        .toList();

    return SizedBox(
      width: width,
      child: _PlayerSurfaceCard(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 上半部「动画标题头」：左竖版海报 + 中大标题/原名/元信息胶囊 + 右评分/收藏/萌娘百科
            LayoutBuilder(
              builder: (context, headerBox) {
                final compactHeader = headerBox.maxWidth < 760;

                final posterThumb = Container(
                  width: 68,
                  height: 96,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: const Color(0xFFE2E8F0),
                      width: 1,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x1E0F172A),
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: posterUrl.isNotEmpty
                        ? RhodesCachedImage(
                            url: posterUrl,
                            cacheManager: widget.controller.cacheManager,
                            width: 68,
                            height: 96,
                            cacheWidth: 204,
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -0.15),
                          )
                        : Container(
                            color: const Color(0xFF151E2E),
                            alignment: Alignment.center,
                            child: const Icon(
                              Icons.movie_filter_rounded,
                              size: 24,
                              color: RhodesPalette.accentCyan,
                            ),
                          ),
                  ),
                );

                final titleMetaColumn = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        height: 1.25,
                        color: RhodesPalette.textMain,
                        letterSpacing: -0.2,
                      ),
                    ),
                    if (originalSub.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        originalSub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: RhodesPalette.textMuted,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _buildHeaderMetaPill(airDateLabel),
                        _buildHeaderMetaPill(epsLabel),
                        for (final tag in genreTags)
                          _buildHeaderMetaPill(tag, subtle: true),
                      ],
                    ),
                  ],
                );

                final rightActions = Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.end,
                  children: [
                    // 醒目大号评分徽章
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: RhodesPalette.accentGold.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color:
                              RhodesPalette.accentGold.withValues(alpha: 0.32),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.star_rounded,
                            size: 18,
                            color: RhodesPalette.accentAmber,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            scoreStr,
                            style: RhodesPalette.mono(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: RhodesPalette.accentAmber,
                            ),
                          ),
                          if (ratingTotal > 0) ...[
                            const SizedBox(width: 6),
                            Text(
                              '$ratingTotal人评',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: RhodesPalette.textSecondary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    // 收藏 / 追番状态按钮
                    _buildCollectionStatusButton(),
                    // 萌娘百科 ↗ 外链按钮
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => _openMoegirlWiki(displayTitle),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan
                                .withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: RhodesPalette.accentCyan
                                  .withValues(alpha: 0.34),
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '萌娘百科',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.accentCyanDark,
                                ),
                              ),
                              SizedBox(width: 3),
                              Icon(
                                Icons.north_east_rounded,
                                size: 13.5,
                                color: RhodesPalette.accentCyanDark,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );

                if (compactHeader) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          posterThumb,
                          const SizedBox(width: 14),
                          Expanded(child: titleMetaColumn),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: rightActions,
                      ),
                    ],
                  );
                }

                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    posterThumb,
                    const SizedBox(width: 16),
                    Expanded(child: titleMetaColumn),
                    const SizedBox(width: 16),
                    rightActions,
                  ],
                );
              },
            ),

            // 极细水平分割线（上下各留 14px 呼吸间距）
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Divider(height: 1, color: RhodesPalette.hairline),
            ),

            // 下半部「选集区」：左「| 选集 + 锁定路线胶囊」| 右「分组标签 + 共 X 集」
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        width: 4,
                        height: 15,
                        decoration: BoxDecoration(
                          color: RhodesPalette.accentCyan,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        '选集',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textMain,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan
                                .withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            routeHint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: RhodesPalette.accentCyanDark,
                            ),
                          ),
                        ),
                      ),
                      if (_sourceMode == PlayerSourceMode.bt &&
                          _activeTorrStreamInfo != null &&
                          _activeTorrStreamInfo!.videoFiles.length > 1) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x18059669),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '合集秒切 (${_activeTorrStreamInfo!.videoFiles.length}集)',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF047857),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (chunkCount > 1) ...[
                  Wrap(
                    spacing: 5,
                    children: List.generate(math.min(chunkCount, 6), (c) {
                      final s = c * chunkSize + 1;
                      final e = math.min((c + 1) * chunkSize, totalCount);
                      return _SmallPill(
                        label:
                            '${s.toString().padLeft(2, '0')}–${e.toString().padLeft(2, '0')}',
                        active: c == activeChunk,
                        compact: true,
                        onTap: () => setState(() {
                          if (_sourceMode == PlayerSourceMode.online) {
                            _selectedChunkIndex = c;
                          } else {
                            _btChunkIndex = c;
                          }
                        }),
                      );
                    }),
                  ),
                  const SizedBox(width: 12),
                ],
                Text(
                  '共 $totalCount 集',
                  style: RhodesPalette.mono(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: RhodesPalette.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 11),

            // 选集网格主体
            if (_sourceMode == PlayerSourceMode.online)
              _buildOnlineEpisodeGrid(
                onlineChapters: onlineChapters,
                chunkSize: chunkSize,
                activeChunk: activeChunk,
              )
            else if (_sourceMode == PlayerSourceMode.bt)
              _buildBtEpisodeGrid(
                totalCount: totalCount,
                chunkSize: chunkSize,
                activeChunk: activeChunk,
              )
            else
              _buildLocalEpisodeGrid(
                totalCount: totalCount,
                chunkSize: chunkSize,
                activeChunk: activeChunk,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildOnlineEpisodeGrid({
    required List<KazumiChapter> onlineChapters,
    required int chunkSize,
    required int activeChunk,
  }) {
    if (onlineChapters.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        decoration: BoxDecoration(
          color: const Color(0xFFF6F8FA),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Text(
          _isBusy
              ? '正在从在线站点拉取选集...'
              : '暂无可播选集，请在右侧切换其他站点、微调搜索词或切换至「BT」。',
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 12,
            color: RhodesPalette.textMuted,
          ),
        ),
      );
    }

    final start = activeChunk * chunkSize;
    final end = math.min((activeChunk + 1) * chunkSize, onlineChapters.length);
    final visible = onlineChapters.sublist(start, end);

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: visible.map((ch) {
        final active = ch.playPageUrl == _activeOnlinePlayPageUrl;
        return _EpisodeGridButton(
          label: ch.title,
          active: active,
          fixedWidth: ch.title.length <= 4 ? 70 : null,
          onTap: () => _playOnlineChapter(ch),
        );
      }).toList(),
    );
  }

  Widget _buildBtEpisodeGrid({
    required int totalCount,
    required int chunkSize,
    required int activeChunk,
  }) {
    final categoryFiltered =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final sourceGroups =
        MagnetSourceResolver.summarizeSourceGroups(categoryFiltered);
    final lockedKey = _lockedBtSubGroup?.trim().toLowerCase();
    final lockedSummary = lockedKey == null
        ? null
        : sourceGroups
            .where((g) => g.subGroup.trim().toLowerCase() == lockedKey)
            .firstOrNull;

    final epStart = activeChunk * chunkSize + 1;
    final epEnd = math.min((activeChunk + 1) * chunkSize, totalCount);

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: List.generate(epEnd - epStart + 1, (i) {
        final ep = epStart + i;
        final active = ep == _activeEp;
        final coveredByActiveBatch = _activeTorrStreamInfo != null &&
            _activeTorrStreamInfo!.videoFiles
                .any((f) => f.episodeNumber == ep);
        final coveredByLocked = lockedSummary == null ||
            coveredByActiveBatch ||
            lockedSummary.coversEpisode(ep);

        final btn = Opacity(
          opacity: coveredByLocked ? 1.0 : 0.42,
          child: _EpisodeGridButton(
            label: ep.toString().padLeft(2, '0'),
            active: active,
            fixedWidth: 70,
            onTap: () => _switchBtEpisode(ep, autoPlay: true),
          ),
        );
        return coveredByLocked
            ? btn
            : Tooltip(
                message:
                    '「$_lockedBtSubGroup」暂未收录第 ${ep.toString().padLeft(2, '0')} 集',
                child: btn,
              );
      }),
    );
  }

  Widget _buildLocalEpisodeGrid({
    required int totalCount,
    required int chunkSize,
    required int activeChunk,
  }) {
    final epStart = activeChunk * chunkSize + 1;
    final epEnd = math.min((activeChunk + 1) * chunkSize, totalCount);

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: List.generate(epEnd - epStart + 1, (i) {
        final ep = epStart + i;
        final active = ep == _activeEp;
        return _EpisodeGridButton(
          label: ep.toString().padLeft(2, '0'),
          active: active,
          fixedWidth: 70,
          onTap: () async {
            await _persistCurrentProgress();
            setState(() => _activeEp = ep);
            await _loadSavedSubtitlesAndLocalStreams();
            if (_localStreams.isNotEmpty) {
              await _openLocalMedia(_localStreams.first.uri);
            }
          },
        );
      }),
    );
  }
  Widget _buildHeaderMetaPill(String text, {bool subtle = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: subtle ? const Color(0xFFF3F6FA) : const Color(0xFFEAF0F6),
        borderRadius: BorderRadius.circular(999),
        border: subtle ? Border.all(color: const Color(0xFFE2E8F0)) : null,
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: subtle ? FontWeight.w600 : FontWeight.w700,
          color: RhodesPalette.textSecondary,
        ),
      ),
    );
  }
}

// ==================== REUSABLE V3.5.1 / V4.1.2 UI COMPONENTS ====================

/// 局部独立刷新的进度条 + 缓冲条 + 时间文本，杜绝播放进度回调触发外层 MouseRegion 重建
class _IsolatedProgressBar extends StatelessWidget {
  const _IsolatedProgressBar({
    required this.posNotifier,
    required this.durNotifier,
    required this.bufNotifier,
    required this.formatTime,
    required this.onScrubStart,
    required this.onSeekSeconds,
    required this.onScrubEnd,
  });

  final ValueNotifier<Duration> posNotifier;
  final ValueNotifier<Duration> durNotifier;
  final ValueNotifier<Duration> bufNotifier;
  final String Function(int sec) formatTime;
  final VoidCallback onScrubStart;
  final ValueChanged<int> onSeekSeconds;
  final VoidCallback onScrubEnd;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([posNotifier, durNotifier, bufNotifier]),
      builder: (context, _) {
        final curSec = posNotifier.value.inSeconds;
        final durSec = durNotifier.value.inSeconds.clamp(1, 360000);
        final bufSec = bufNotifier.value.inSeconds.clamp(0, durSec);
        return Row(
          children: [
            Text(
              formatTime(curSec),
              style: RhodesPalette.mono(
                fontSize: 11,
                color: Colors.white.withValues(alpha: 0.9),
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3.5,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5.5,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 11,
                  ),
                  activeTrackColor: RhodesPalette.accentCyan,
                  secondaryActiveTrackColor:
                      Colors.white.withValues(alpha: 0.42),
                  inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
                  thumbColor: RhodesPalette.accentCyan,
                ),
                child: Slider(
                  min: 0,
                  max: durSec.toDouble(),
                  value: curSec.clamp(0, durSec).toDouble(),
                  secondaryTrackValue: bufSec.toDouble(),
                  onChangeStart: (_) => onScrubStart(),
                  onChanged: (v) => onSeekSeconds(v.round()),
                  onChangeEnd: (_) => onScrubEnd(),
                ),
              ),
            ),
            Text(
              formatTime(durSec),
              style: RhodesPalette.mono(
                fontSize: 11,
                color: Colors.white.withValues(alpha: 0.9),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PlayerSurfaceCard extends StatelessWidget {
  const _PlayerSurfaceCard({
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.backgroundColor,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor ?? Colors.white.withValues(alpha: 0.93),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: borderColor ?? const Color(0xFFE3E8EE),
          width: 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0C1C242B),
            blurRadius: 16,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// 紧凑选集按钮（固定 70×38 或按文字自适应宽度，严禁使用无宽限制的 alignment 导致撑满全宽）
class _EpisodeGridButton extends StatelessWidget {
  const _EpisodeGridButton({
    required this.label,
    required this.active,
    required this.onTap,
    this.fixedWidth = 70,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final double? fixedWidth;

  @override
  Widget build(BuildContext context) {
    final textWidget = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: RhodesPalette.mono(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: active ? Colors.white : RhodesPalette.textSecondary,
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: fixedWidth,
          height: 38,
          constraints: fixedWidth == null
              ? const BoxConstraints(minWidth: 70, maxWidth: 148)
              : null,
          padding: EdgeInsets.symmetric(horizontal: fixedWidth == null ? 12 : 4),
          decoration: BoxDecoration(
            color: active ? RhodesPalette.accentCyan : const Color(0xFFF6F8FA),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color:
                  active ? RhodesPalette.accentCyan : const Color(0xFFE2E8F0),
            ),
            boxShadow: active
                ? const [
                    BoxShadow(
                      color: Color(0x2A18C8C4),
                      blurRadius: 8,
                      offset: Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize:
                fixedWidth == null ? MainAxisSize.min : MainAxisSize.max,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(child: textWidget),
            ],
          ),
        ),
      ),
    );
  }
}

class _DarkSubChip extends StatelessWidget {
  const _DarkSubChip({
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
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            color: active
                ? RhodesPalette.accentCyan
                : Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active
                  ? RhodesPalette.accentCyan
                  : Colors.white.withValues(alpha: 0.14),
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _DarkDelaySegment extends StatelessWidget {
  const _DarkDelaySegment({
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 5.5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: highlighted
                  ? RhodesPalette.accentCyan.withValues(alpha: 0.28)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6.5),
            ),
            child: Text(
              label,
              style: RhodesPalette.mono(
                fontSize: 10.5,
                fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
                color: highlighted
                    ? RhodesPalette.accentCyan
                    : Colors.white.withValues(alpha: 0.85),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactActionBtn extends StatelessWidget {
  const _CompactActionBtn({
    required this.label,
    required this.icon,
    required this.onTap,
    this.highlight = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: highlight
                ? RhodesPalette.accentCyan.withValues(alpha: 0.14)
                : const Color(0xFFF6F8FA),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: highlight
                  ? RhodesPalette.accentCyan.withValues(alpha: 0.45)
                  : const Color(0xFFDCE3EC),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13,
                color: highlight
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: highlight
                      ? RhodesPalette.accentCyanDark
                      : RhodesPalette.textSecondary,
                ),
              ),
            ],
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
    this.compact = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool active;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : 10,
            vertical: compact ? 4 : 5,
          ),
          decoration: BoxDecoration(
            color: active ? RhodesPalette.accentCyan : const Color(0xFFF6F8FA),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color:
                  active ? RhodesPalette.accentCyan : const Color(0xFFE2E8F0),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: compact ? 10.5 : 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? Colors.white : RhodesPalette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniStatusBadge extends StatelessWidget {
  const _MiniStatusBadge({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: fg,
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
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: highlight ? Colors.white : RhodesPalette.textSecondary,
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
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 17),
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
    final bg = _hovered
        ? (widget.isClose
            ? const Color(0xFFE11D48)
            : Colors.black.withValues(alpha: 0.08))
        : Colors.transparent;
    final fg = _hovered && widget.isClose
        ? Colors.white
        : RhodesPalette.textSecondary;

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
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(widget.icon, size: widget.iconSize, color: fg),
          ),
        ),
      ),
    );
  }
}

/// 虚线圆角矩形边框绘制器（用于本地直读拖放区）
class _DashedRRectPainter extends CustomPainter {
  const _DashedRRectPainter({
    required this.color,
    required this.radius,
  });

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;

    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);

    const dashLen = 6.0;
    const gapLen = 4.5;
    for (final metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = math.min(dist + dashLen, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRRectPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
