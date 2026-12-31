import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../app/app_controller.dart';
import '../../app/app_motion.dart';
import '../../app/rhodes_theme.dart';
import '../../core/kazumi/kazumi_rule.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/network/proxy_http_client.dart';
import '../../core/platform/platform_bridge.dart';
import '../../core/services/magnet_source_resolver.dart';
import '../../core/services/player_backdrop_picker.dart';
import '../../core/storage/user_data_store.dart';
import '../../core/streaming/torrserver_manager.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/theme_palette_panel.dart';
import 'player_hud_controller.dart';
import 'player_shortcut_guard.dart';

enum PlayerSourceMode { online, bt, local }

enum _RawDiscAction {
  switchRecommended,
  forceStream,
  copyMagnet,
  launchDownloader,
  cancel,
}

/// V4.3 主题自适应一屏剧场播放页（左 16:9 视频 + 右侧自适应片源栏 + 底部紧凑选集 + 顶栏「调色盘 / 番剧详情」）：
/// - 跟随全站 AppThemePalette：支持罗德岛浅昼 / 影院暗夜 / 昼夜剧场（播页自动暗色）与自定义强调色实时切换
class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.controller,
    required this.item,
    this.initialEpisode,
    this.initialVideoPath,
    required this.onBack,
    this.onOpenDetail,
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
  final int? initialEpisode;
  final String? initialVideoPath;
  final VoidCallback onBack;
  final VoidCallback? onOpenDetail;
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
  bool _palettePopoverOpen = false;
  bool _isDropHovering = false;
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
  String? _lastDiagnosticLog;
  int _btPlayGeneration = 0;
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
  String _btCategory = 'all'; // 'all' | 'bluray' | 'standard' | 'batch'
  bool _btDetailsExpanded = false; // 原始磁力明细默认折叠
  bool _userManuallyLockedBtGroup = false; // 用户手动点选字幕组后，切换优先级不覆盖其选择
  List<TorrentSourceCandidate> _btCandidates = const [];
  List<BtSlotProgress> _btSlotStates = const [];
  bool _isBtSearching = false;
  bool _btSearchAllFailed = false;
  String? _btSearchError;
  int _btSearchToken = 0;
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
  final Set<String> _failedBtSubGroups = <String>{};
  bool _btFailureCanFallback = false;

  // ==================== Mode 3: Local Direct ====================
  List<MediaStream> _localStreams = const [];

  // MPV streams
  Timer? _bootstrapDeferTimer;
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
  final ValueNotifier<double> _volumeNotifier = ValueNotifier<double>(100.0);
  final ValueNotifier<bool> _mutedNotifier = ValueNotifier<bool>(false);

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

  /// 供顶层键盘监听调用：先收回调色盘/字幕浮层 → 退出纯黑影院模式 → 返回主页
  bool handleEscapeKey() {
    if (_palettePopoverOpen) {
      Navigator.of(context, rootNavigator: true).maybePop();
      setState(() => _palettePopoverOpen = false);
      return true;
    }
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

    _activeEp = (widget.initialEpisode != null && widget.initialEpisode! > 0)
        ? widget.initialEpisode!
        : widget.item.lastEpisodeNumber;
    _t2sEnabled = widget.controller.settings.defaultT2sEnabled;
    _onlineSearchCtrl = TextEditingController(
      text: MagnetSourceResolver.cleanSearchKeyword(widget.item.work.title),
    );
    _sideScrollCtrl = ScrollController();

    _applyStoredSourceMemory();

    _bindMpvStreams();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    unawaited(_pickRandomBackdrop());
    // V4.4.2 错峰 160ms 启动 BT 检索/在线嗅探/TorrServer 探活，避免与 190ms 进场过渡争抢主线程
    _bootstrapDeferTimer = Timer(AppMotion.deferHeavyLoad, () {
      if (mounted) unawaited(_bootstrapInitialMode());
    });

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
      unawaited(_unloadActiveBtTask(clearLockedGroup: true));
      _isRealMedia = false;
      _hudCtrl.updatePlaybackState(isRealMedia: false, isPlaying: false);
      _posNotifier.value = Duration.zero;
      _bufNotifier.value = Duration.zero;
      _hasFirstVideoFrame = false;
      _mpvVideoWidth = 0;
      _pipelineError = null;
      _pipelineStatus = '准备就绪';
      _onlineHits = const [];
      _onlineRoads = const [];
      _btCandidates = const [];
      _userManuallyLockedBtGroup = false;
      _failedBtSubGroups.clear();
      _btFailureCanFallback = false;
      _onlineSearchCtrl.text =
          MagnetSourceResolver.cleanSearchKeyword(widget.item.work.title);
      _applyStoredSourceMemory();
      unawaited(_pickRandomBackdrop());
      unawaited(_bootstrapInitialMode());
    }
  }

  /// V4.3.5 立即卸载当前活跃 BT 任务（支持 keepHash 与代际防误删，绝不在 MPV 取流前误删当前 Hash）
  Future<void> _unloadActiveBtTask({
    bool clearLockedGroup = false,
    String? keepHash,
  }) async {
    final hash = _activeTorrHash;
    final shouldDrop = hash != null &&
        hash.isNotEmpty &&
        (keepHash == null || keepHash.isEmpty || hash != keepHash);
    if (shouldDrop) {
      _activeTorrHash = null;
      _activeTorrStreamInfo = null;
      _activeBtCandidate = null;
      _liveStats = null;
    }
    if (clearLockedGroup) {
      _lockedBtSubGroup = null;
      _lockedBtSubtitleTag = null;
      _lockedBtReleaseType = null;
      _lockedBtResolution = null;
    }
    if (shouldDrop) {
      await widget.controller.torrServer.dropTorrent(hash);
    }
  }

  bool _hasAlternativeBtGroup() {
    if (_btCandidates.isEmpty) return false;
    final priority = widget.controller.btSourcePriority;
    final epCount = _computeBtEpisodeCount();
    final categoryPool =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final altInCat = MagnetSourceResolver.pickRecommendedGroup(
      categoryPool,
      targetEpisode: _activeEp,
      priority: priority,
      fallbackEpisodeCount: epCount,
      excludeSubGroups: _failedBtSubGroups,
    );
    if (altInCat != null) return true;
    final altAll = MagnetSourceResolver.pickRecommendedGroup(
      _btCandidates,
      targetEpisode: _activeEp,
      priority: priority,
      fallbackEpisodeCount: epCount,
      excludeSubGroups: _failedBtSubGroups,
    );
    return altAll != null;
  }

  /// V4.3 超时/元数据失败时一键切换至下一个可用健康字幕组并自动起播
  Future<void> _switchToNextAvailableBtGroup() async {
    if (_isBusy) return;
    final priority = widget.controller.btSourcePriority;
    final epCount = _computeBtEpisodeCount();
    final categoryPool =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final nextGroup = MagnetSourceResolver.pickRecommendedGroup(
          categoryPool,
          targetEpisode: _activeEp,
          priority: priority,
          fallbackEpisodeCount: epCount,
          excludeSubGroups: _failedBtSubGroups,
        ) ??
        MagnetSourceResolver.pickRecommendedGroup(
          _btCandidates,
          targetEpisode: _activeEp,
          priority: priority,
          fallbackEpisodeCount: epCount,
          excludeSubGroups: _failedBtSubGroups,
        );

    if (nextGroup == null) {
      widget.onShowToast('当前集数已无更多可用字幕组，可切换「在线」模式或重新检索');
      return;
    }

    final pick = MagnetSourceResolver.pickBestFromLockedGroup(
          categoryPool.isNotEmpty ? categoryPool : _btCandidates,
          lockedSubGroup: nextGroup.subGroup,
          episode: _activeEp,
        ) ??
        nextGroup.representative;

    setState(() {
      _lockedBtSubGroup = nextGroup.subGroup;
      _lockedBtSubtitleTag = pick.subtitleTag;
      _lockedBtReleaseType = pick.releaseType;
      _lockedBtResolution = pick.resolution;
      _pipelineError = null;
      _btFailureCanFallback = false;
    });
    widget.onShowToast('已切换至下一可用字幕组：${nextGroup.subGroup}');
    await _playBtCandidate(pick, targetEpisodeOverride: _activeEp);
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
      if (widget.initialEpisode != null && widget.initialEpisode! > 0) {
        _activeEp = widget.initialEpisode!;
      }
      return;
    }
    _activeEp = (widget.initialEpisode != null && widget.initialEpisode! > 0)
        ? widget.initialEpisode!
        : (mem.episodeNumber > 0 ? mem.episodeNumber : _activeEp);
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
    _volume = next;
    _muted = next <= 0;
    _volumeNotifier.value = _volume;
    _mutedNotifier.value = _muted;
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
    if (!widget.controller.mpvService.isNativeReady) return;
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
        final epCount = _computeBtEpisodeCount();
        final wasRawDisc = _sourceMode == PlayerSourceMode.bt &&
            _activeBtCandidate != null &&
            _activeBtCandidate!.isRawDiscDumpFor(fallbackEpisodeCount: epCount);
        final failedStream = _activeTorrStreamInfo;
        if (_sourceMode == PlayerSourceMode.bt && _activeBtCandidate != null) {
          _failedBtSubGroups
              .add(_activeBtCandidate!.subGroup.trim().toLowerCase());
        }
        setState(() {
          _isBusy = false;
          _isRealMedia = false;
          _hasFirstVideoFrame = false;
          _btFailureCanFallback = _hasAlternativeBtGroup();
          _pipelineError = _diagnoseMpvPlaybackError(
            err,
            isRawDisc: wasRawDisc,
          );
          _lastDiagnosticLog =
              'MPV 原始错误: $err\nHash: ${failedStream?.hash ?? "(无)"}\nFile: #${failedStream?.fileIndex ?? 0} · ${failedStream?.fileName ?? "(无)"}\nStream URL: ${failedStream?.streamUrl ?? "(无)"}';
          _pipelineStatus = 'MPV 播放出错（可一键切线 / 切在线 / 复制诊断）';
        });
        if (_sourceMode == PlayerSourceMode.bt && failedStream != null) {
          unawaited(_enrichMpvErrorWithStreamProbe(failedStream, err));
        }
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
    if (!mounted) return;
    setState(() {
      _activeEp = chapter.index;
      _activeOnlinePlayPageUrl = chapter.playPageUrl;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus =
          '正在后台嗅探第 ${chapter.index.toString().padLeft(2, '0')} 集...';
    });

    try {
      await _unloadActiveBtTask();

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
    // V4.3.4 单集剧场版/OVA 严禁被 BDMV 原盘附带特典/CD 误撑成多集合集
    if (widget.item.work.totalEpisodes <= 1) {
      return 1;
    }
    int maxEp = widget.item.work.totalEpisodes.clamp(1, 200);
    for (final c in _btCandidates) {
      if (c.isRawDiscDumpFor(fallbackEpisodeCount: maxEp)) continue;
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

  /// V4.3.4 可读中文播放异常诊断（区分原盘无法直播 / 种子无响应 / 本地流打开失败）
  String _diagnoseMpvPlaybackError(String rawErr, {bool isRawDisc = false}) {
    final lower = rawErr.toLowerCase();
    if (isRawDisc) {
      return '原盘目录无法直播：BDMV/ISO 多文件光盘结构不适合直接播流，建议改播 BDRip 或复制磁力下载到本地看';
    }
    if (lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('0 节点') ||
        lower.contains('断种')) {
      return '种子无响应或缓冲超时：当前做种节点不足，建议切换下一可用字幕组或切至在线播放';
    }
    if (lower.contains('failed to open') ||
        lower.contains('http://127.0.0.1') ||
        lower.contains('error opening') ||
        lower.contains('cannot open')) {
      return '本地流打开失败（MPV 无法读取当前流）：当前源可能断种或结构异常，建议切下一线路或切在线播放';
    }
    return '播放失败：$rawErr';
  }

  /// V4.3.4 构造可供外部下载器（qBittorrent / 迅雷等）识别的 magnet 链接
  String? _resolveDownloadMagnetFor(TorrentSourceCandidate? candidate) {
    if (candidate == null) return null;
    final link = candidate.link.trim();
    if (link.toLowerCase().startsWith('magnet:?')) {
      return TorrServerManager.enrichMagnetWithTrackers(link);
    }
    if (candidate.infoHash.isNotEmpty) {
      return TorrServerManager.enrichMagnetWithTrackers(
        'magnet:?xt=urn:btih:${candidate.infoHash}&dn=${Uri.encodeQueryComponent(candidate.title)}',
      );
    }
    if (candidate.torrentUrl.isNotEmpty) return candidate.torrentUrl;
    return link.isNotEmpty ? link : null;
  }

  Future<void> _copyBtMagnetToClipboard(TorrentSourceCandidate? candidate) async {
    final target = candidate ??
        _activeBtCandidate ??
        (_lockedBtSubGroup != null
            ? _btCandidates
                .where(
                  (c) =>
                      c.subGroup.trim().toLowerCase() ==
                      _lockedBtSubGroup!.trim().toLowerCase(),
                )
                .firstOrNull
            : null);
    final magnet = _resolveDownloadMagnetFor(target);
    if (magnet == null || magnet.isEmpty) {
      widget.onShowToast('当前无可复制的磁力链接');
      return;
    }
    await Clipboard.setData(ClipboardData(text: magnet));
    widget.onShowToast('已复制磁力链接，下载完成后可在「本地」标签观看');
  }

  Future<void> _launchExternalMagnetDownloader(
    TorrentSourceCandidate? candidate,
  ) async {
    final magnet = _resolveDownloadMagnetFor(candidate);
    if (magnet == null || magnet.isEmpty) {
      widget.onShowToast('未找到可用磁力链接');
      return;
    }
    final ok = await PlatformBridge.openExternalUrl(magnet);
    if (ok) {
      widget.onShowToast('已唤起系统默认下载器，下载完成后可在「本地」标签观看');
    } else {
      await Clipboard.setData(ClipboardData(text: magnet));
      widget.onShowToast('未检测到磁力下载器，已自动复制磁力链接');
    }
  }

  /// V4.3.4 手动点击 BDMV/ISO 原盘时的三选一应对卡：
  /// 1) 推荐改播同番 BDRip 蓝光压制版（标出具体字幕组名，一键起播）
  /// 2) 强行尝试直播 BDMV/STREAM/ 最大 .m2ts 正片
  /// 3) 复制磁力链接 / 唤起系统默认下载器下载到本地看
  Future<({
    _RawDiscAction action,
    BtSourceGroupSummary? recommendedGroup,
  })> _showRawDiscActionDialog({
    required String groupOrTitle,
    required TorrentSourceCandidate? rawCandidate,
  }) async {
    final p = AppThemePalette.of(context);
    final epCount = _computeBtEpisodeCount();
    // 优先寻找同番可播放的 BDRip 压制组；若无 BDRip 则找最优普通压制组
    final playableBdrip = MagnetSourceResolver.pickRecommendedGroup(
      MagnetSourceResolver.filterByCategory(_btCandidates, 'bluray'),
      targetEpisode: _activeEp,
      priority: BtSourcePriority.blurayFirst,
      fallbackEpisodeCount: epCount,
    );
    final bestPlayable = playableBdrip ??
        MagnetSourceResolver.pickRecommendedGroup(
          _btCandidates,
          targetEpisode: _activeEp,
          priority: widget.controller.btSourcePriority,
          fallbackEpisodeCount: epCount,
        );
    final isRecommendedBdrip = playableBdrip != null;
    final sizeHint =
        rawCandidate != null && rawCandidate.hasKnownSize
            ? '（${rawCandidate.formattedSize}）'
            : '';

    final chosen = await showDialog<_RawDiscAction>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        backgroundColor: p.surfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            const Icon(
              Icons.disc_full_rounded,
              color: Color(0xFFF59E0B),
              size: 21,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '原盘目录提醒 · 请选择观看方式',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: p.textPrimary,
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '「$groupOrTitle」$sizeHint 属于蓝光光盘原盘目录/镜像（BDMV/ISO）：\n• 多文件光盘结构，极高码率在线边下边播极易失败或卡顿；\n• 原盘通常为无中文字幕的生肉版本。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.55,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 14),

              // 方案 1（推荐）：改播同番 BDRip / 可播压制源
              if (bestPlayable != null) ...[
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: p.accent,
                    foregroundColor: p.onAccent,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  onPressed: () =>
                      Navigator.of(ctx).pop(_RawDiscAction.switchRecommended),
                  icon: const Icon(Icons.high_quality_rounded, size: 17),
                  label: Text(
                    isRecommendedBdrip
                        ? '推荐：改播 BDRip 蓝光压制（${bestPlayable.subGroup}）'
                        : '推荐：改播可播压制源（${bestPlayable.subGroup}）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],

              // 方案 2：强行尝试直播 BDMV/STREAM/ 最大 .m2ts 主正片
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.textPrimary,
                  side: BorderSide(color: p.borderSubtle),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: () =>
                    Navigator.of(ctx).pop(_RawDiscAction.forceStream),
                icon: const Icon(Icons.play_circle_outline_rounded, size: 17),
                label: const Text(
                  '强行尝试直播主正片（自动挑 BDMV/STREAM 最大 .m2ts）',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 10),

              // 方案 3：下载到本地看（复制磁力 + 唤起系统默认下载器）
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: p.surfaceSubtle,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: p.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '下载到本地观看（下完后可在右侧「本地」标签直读）',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.textMuted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.accentText,
                              side: BorderSide(
                                color: p.accent.withValues(alpha: 0.45),
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(9),
                              ),
                            ),
                            onPressed: () => Navigator.of(ctx)
                                .pop(_RawDiscAction.copyMagnet),
                            icon: const Icon(Icons.copy_rounded, size: 14),
                            label: const Text(
                              '复制磁力链接',
                              style: TextStyle(fontSize: 11.5),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.textPrimary,
                              side: BorderSide(color: p.borderSubtle),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(9),
                              ),
                            ),
                            onPressed: () => Navigator.of(ctx)
                                .pop(_RawDiscAction.launchDownloader),
                            icon: const Icon(
                              Icons.download_for_offline_outlined,
                              size: 14,
                            ),
                            label: const Text(
                              '唤起默认下载器',
                              style: TextStyle(fontSize: 11.5),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(_RawDiscAction.cancel),
            child: Text('取消', style: TextStyle(color: p.textMuted)),
          ),
        ],
      ),
    );
    return (
      action: chosen ?? _RawDiscAction.cancel,
      recommendedGroup: bestPlayable,
    );
  }

  Future<void> _selectFixedBtGroup(String? subGroup) async {
    if (subGroup == null || subGroup.trim().isEmpty) {
      setState(() {
        _userManuallyLockedBtGroup = false;
        _lockedBtSubGroup = null;
        _lockedBtSubtitleTag = null;
        _lockedBtReleaseType = null;
        _lockedBtResolution = null;
        _pipelineStatus = '已取消固定片源，恢复全部字幕组优选';
      });
      widget.onShowToast('已取消固定片源');
      return;
    }

    final epCount = _computeBtEpisodeCount();
    final key = subGroup.trim().toLowerCase();
    final groupItems = _btCandidates
        .where((c) => c.subGroup.trim().toLowerCase() == key)
        .toList();
    final isAllRawDisc = groupItems.isNotEmpty &&
        groupItems.every((c) => c.isRawDiscDumpFor(fallbackEpisodeCount: epCount));
    if (isAllRawDisc) {
      final decision = await _showRawDiscActionDialog(
        groupOrTitle: subGroup,
        rawCandidate: groupItems.first,
      );
      if (!mounted) return;
      switch (decision.action) {
        case _RawDiscAction.switchRecommended:
          if (decision.recommendedGroup != null) {
            await _selectFixedBtGroup(decision.recommendedGroup!.subGroup);
          }
          return;
        case _RawDiscAction.copyMagnet:
          await _copyBtMagnetToClipboard(groupItems.first);
          return;
        case _RawDiscAction.launchDownloader:
          await _launchExternalMagnetDownloader(groupItems.first);
          return;
        case _RawDiscAction.cancel:
          return;
        case _RawDiscAction.forceStream:
          widget.onShowToast('正在强行解析原盘 BDMV/STREAM 最大 .m2ts 正片...');
          break;
      }
    }

    final pickedForCurrent = MagnetSourceResolver.pickBestFromLockedGroup(
      _btCandidates,
      lockedSubGroup: subGroup,
      episode: _activeEp,
      fallbackEpisodeCount: epCount,
      skipRawDiscDumps: !isAllRawDisc,
    );
    final seed = pickedForCurrent ??
        (groupItems.isNotEmpty
            ? (List<TorrentSourceCandidate>.from(groupItems)
                  ..sort((a, b) => b.priorityScore.compareTo(a.priorityScore)))
                .first
            : null);

    setState(() {
      _userManuallyLockedBtGroup = true;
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
      _btFailureCanFallback = false;
      _failedBtSubGroups.clear();
    });

    // 1. 快路径：多集/合集种子直接秒切同 hash 下目标集数 file_id（单集剧场版不触发合集秒切）
    final currentStream = _activeTorrStreamInfo;
    if (widget.item.work.totalEpisodes > 1 &&
        currentStream != null &&
        currentStream.videoFiles.length > 1) {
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

    // 3. V4.3.4 锁定匹配 + 缺集自动补位切组（跳过原盘目录，按当前优先级自动切换至包含目标集数的可用组）
    final epCount = _computeBtEpisodeCount();
    final resolved = MagnetSourceResolver.resolveEpisodeSwitchCandidate(
      allCandidates: _btCandidates,
      category: _btCategory,
      targetEpisode: ep,
      priority: widget.controller.btSourcePriority,
      fallbackEpisodeCount: epCount,
      lockedSubGroup: _lockedBtSubGroup,
      preferredSubtitleTag: _lockedBtSubtitleTag,
      preferredReleaseType: _lockedBtReleaseType,
      preferredResolution: _lockedBtResolution,
    );

    if (resolved.candidate != null) {
      final picked = resolved.candidate!;
      final nextGroup = resolved.subGroup ?? picked.subGroup;
      if (resolved.autoSwitchedFrom != null) {
        setState(() {
          _lockedBtSubGroup = nextGroup;
          _lockedBtSubtitleTag = picked.subtitleTag;
          _lockedBtReleaseType = picked.releaseType;
          _lockedBtResolution = picked.resolution;
          _pipelineStatus =
              '${resolved.autoSwitchedFrom} 暂缺 EP.${ep.toString().padLeft(2, '0')}，已自动切换至 $nextGroup';
        });
        widget.onShowToast(
          '${resolved.autoSwitchedFrom} 暂缺 EP.${ep.toString().padLeft(2, '0')}，已自动切换至 $nextGroup',
        );
      } else if (_lockedBtSubGroup == null) {
        setState(() {
          _lockedBtSubGroup = nextGroup;
          _lockedBtSubtitleTag = picked.subtitleTag;
          _lockedBtReleaseType = picked.releaseType;
          _lockedBtResolution = picked.resolution;
        });
      }

      if (autoPlay) {
        await _playBtCandidate(picked, targetEpisodeOverride: ep);
      } else if (resolved.autoSwitchedFrom == null) {
        setState(() {
          _pipelineStatus =
              '固定片源「$nextGroup」已定位 EP.${ep.toString().padLeft(2, '0')}';
        });
      }
      return;
    }

    setState(() {
      _pipelineStatus =
          '暂未找到第 ${ep.toString().padLeft(2, '0')} 集可用片源，可点「重新检索」或换源';
    });
    widget.onShowToast('当前列表暂无 EP.${ep.toString().padLeft(2, '0')} 可播片源');
  }

  void _selectBtCategory(String category) {
    if (_btCategory == category) return;
    final priority = widget.controller.btSourcePriority;
    final epCount = _computeBtEpisodeCount();
    final filtered = MagnetSourceResolver.filterByCategory(
      _btCandidates,
      category,
    );
    final groups = MagnetSourceResolver.summarizeSourceGroups(
      filtered,
      priority: priority,
      fallbackEpisodeCount: epCount,
    );
    final recommended = MagnetSourceResolver.pickRecommendedGroup(
      filtered,
      targetEpisode: _activeEp,
      priority: priority,
      fallbackEpisodeCount: epCount,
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

  Future<void> _selectBtPriority(BtSourcePriority priority) async {
    await widget.controller.setBtSourcePriority(priority);
    if (!mounted) return;
    final epCount = _computeBtEpisodeCount();
    final filtered = MagnetSourceResolver.filterByCategory(
      _btCandidates,
      _btCategory,
    );
    final activePool = filtered.isNotEmpty ? filtered : _btCandidates;
    final recommended = MagnetSourceResolver.pickRecommendedGroup(
      activePool,
      targetEpisode: _activeEp,
      priority: priority,
      fallbackEpisodeCount: epCount,
    );
    setState(() {
      if (!_userManuallyLockedBtGroup &&
          !_isRealMedia &&
          recommended != null) {
        _lockedBtSubGroup = recommended.subGroup;
        _lockedBtSubtitleTag = recommended.representative.subtitleTag;
        _lockedBtReleaseType = recommended.representative.releaseType;
        _lockedBtResolution = recommended.representative.resolution;
        _pipelineStatus =
            '已切至「${priority.label}」· 自动推荐 ${recommended.subGroup}';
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
        'bluray' || 'bd' => '蓝光',
        'standard' || 'webdl' => '普通',
        'batch' => '合集',
        _ => '全部',
      };

  void _applyIncrementalBtCandidates(
    List<TorrentSourceCandidate> candidates, {
    List<BtSlotProgress>? slotStates,
    String? usedQuery,
    bool finished = false,
    bool allFailed = false,
    String? errorDetail,
  }) {
    final priority = widget.controller.btSourcePriority;
    final epCount = _computeBtEpisodeCount();
    final categoryPool = MagnetSourceResolver.filterByCategory(
      candidates,
      _btCategory,
    );
    final activePool = categoryPool.isNotEmpty ? categoryPool : candidates;
    final groups = MagnetSourceResolver.summarizeSourceGroups(
      activePool,
      priority: priority,
      targetEpisode: _activeEp,
      fallbackEpisodeCount: epCount,
    );
    final recommended = MagnetSourceResolver.pickRecommendedGroup(
      activePool,
      targetEpisode: _activeEp,
      priority: priority,
      fallbackEpisodeCount: epCount,
    );
    final curLockedKey = _lockedBtSubGroup?.trim().toLowerCase();
    final lockedValid = curLockedKey != null &&
        groups.any(
          (g) =>
              g.subGroup.trim().toLowerCase() == curLockedKey &&
              !g.isAllRawDiscDump &&
              g.coversEpisode(_activeEp, totalEpisodes: epCount),
        );

    setState(() {
      _btCandidates = candidates;
      if (slotStates != null) {
        _btSlotStates = slotStates;
      }
      if (usedQuery != null) {
        _btUsedQuery = usedQuery;
      }
      if (finished) {
        _isBtSearching = false;
        _btSearchAllFailed = allFailed;
        _btSearchError = errorDetail;
      }
      if (!lockedValid && recommended != null) {
        _lockedBtSubGroup = recommended.subGroup;
        _lockedBtSubtitleTag = recommended.representative.subtitleTag;
        _lockedBtReleaseType = recommended.representative.releaseType;
        _lockedBtResolution = recommended.representative.resolution;
      }
      if (!_isRealMedia && !_isBusy) {
        if (candidates.isNotEmpty) {
          _pipelineStatus = finished
              ? '去重后 ${candidates.length} 条源 · 推荐 ${_lockedBtSubGroup ?? '全部'}'
              : '已流式返回 ${candidates.length} 条源（其余源同步中）· 可直接点播';
        } else if (finished) {
          _pipelineStatus = allFailed
              ? 'BT 索引源全部超时/失败（${ProxyHttpClient.describeNetworkMode()}）'
              : '关键词「${_btUsedQuery.isEmpty ? widget.item.work.title : _btUsedQuery}」未找到 BT 源';
        }
      }
    });
  }

  Future<void> _searchBtSources() async {
    final token = ++_btSearchToken;
    setState(() {
      _isBtSearching = true;
      _btSearchAllFailed = false;
      _btSearchError = null;
      _btSlotStates = const [];
      _pipelineError = null;
      if (!_isRealMedia) {
        _pipelineStatus = '正在流式检索高清 BT 源（单源 6s 超时）...';
      }
    });
    try {
      final res = await widget.controller.searchTorrentSources(
        work: widget.item.work,
        targetEpisode: _activeEp,
        onProgress: (s) {
          if (mounted && token == _btSearchToken && _btCandidates.isEmpty && !_isRealMedia) {
            setState(() => _pipelineStatus = s);
          }
        },
        onIncrementalUpdate: (merged, slotStates) {
          if (!mounted || token != _btSearchToken) return;
          _applyIncrementalBtCandidates(
            merged,
            slotStates: slotStates,
            finished: false,
          );
        },
      );
      if (!mounted || token != _btSearchToken) return;
      _applyIncrementalBtCandidates(
        res.candidates,
        slotStates: res.slotStates,
        usedQuery: res.usedQuery,
        finished: true,
        allFailed: res.candidates.isEmpty && res.allSlotsFailed,
        errorDetail: res.candidates.isEmpty && res.allSlotsFailed
            ? (res.diagnostics.isNotEmpty
                ? res.diagnostics.take(3).join('；')
                : '全部 BT 索引源请求超时或不可达')
            : null,
      );
    } catch (e) {
      if (!mounted || token != _btSearchToken) return;
      final summary = ProxyHttpClient.formatErrorSummary(e);
      setState(() {
        _isBtSearching = false;
        _btSearchAllFailed = _btCandidates.isEmpty;
        _btSearchError = summary;
        if (!_isRealMedia) {
          _pipelineError = 'BT 检索失败：$summary';
        }
      });
    }
  }

  /// V4.3.5 MPV 报错瞬间立即对本地流执行一次 3s 轻量探活，把真实 HTTP/Peers/进程根因透出到 UI 与诊断日志
  Future<void> _enrichMpvErrorWithStreamProbe(
    TorrServerStreamInfo failedStream,
    String mpvRawError,
  ) async {
    final ts = widget.controller.torrServer;
    final probe = await ts.probeStreamHealth(
      streamUrl: failedStream.streamUrl,
      hash: failedStream.hash,
      fileIndex: failedStream.fileIndex,
      fileName: failedStream.fileName,
      timeout: const Duration(seconds: 4),
    );
    if (!mounted) return;
    final report = probe.formatDiagnosticReport(
      torrServerRunning: ts.isRunning,
      boundPort: ts.boundPort,
      pid: ts.runningPid,
      cacheSizeBytes: TorrServerManager.buildDesktopOptimalSettings(
        cacheLimitGb: widget.controller.settings.cacheLimitGb,
      )['CacheSize'] as int?,
      mpvRawError: mpvRawError,
    );
    setState(() {
      _lastDiagnosticLog = report;
      if (!probe.ok && probe.reasonSummary.isNotEmpty) {
        _pipelineError = probe.reasonSummary;
      } else if (probe.ok) {
        _pipelineError =
            '本地流可读（HTTP ${probe.httpStatusCode} · ${probe.activePeers}节点），但 MPV 解码打开失败：$mpvRawError';
      }
    });
  }

  Future<void> _copyDiagnosticLogToClipboard() async {
    final log = _lastDiagnosticLog?.trim();
    if (log == null || log.isEmpty) {
      widget.onShowToast('暂无可复制的诊断日志');
      return;
    }
    await Clipboard.setData(ClipboardData(text: log));
    widget.onShowToast('已复制完整诊断日志（含 TorrServer / Hash / file_id / Peers / MPV 报错）');
  }

  Future<void> _playBtCandidate(
    TorrentSourceCandidate c, {
    int? targetEpisodeOverride,
  }) async {
    if (_isBusy) return;
    final playGen = ++_btPlayGeneration;
    final epToPlay = targetEpisodeOverride ??
        (!c.isBatchPack && c.episodeNumber != null
            ? c.episodeNumber!
            : _activeEp);

    setState(() {
      _activeEp = epToPlay;
      _btChunkIndex = (epToPlay - 1) ~/ 30;
      _isBusy = true;
      _pipelineError = null;
      _lastDiagnosticLog = null;
      _btFailureCanFallback = false;
      _pipelineStatus =
          '连接节点 · 正在为 EP.${epToPlay.toString().padLeft(2, '0')} 启动本地 127.0.0.1 流引擎...';
    });
    try {
      // 若本次要播的目标与当前已加载种子 Hash 相同，禁止误 drop 同一 Hash！
      final incomingHash = c.infoHash.trim().toLowerCase();
      await _unloadActiveBtTask(
        keepHash: incomingHash.isNotEmpty ? incomingHash : null,
      );
      if (!mounted || playGen != _btPlayGeneration) return;

      final streamInfo = await widget.controller.resolveTorrServerStream(
        candidate: c,
        targetEpisode: epToPlay,
        onStatus: (s) {
          if (mounted && playGen == _btPlayGeneration) {
            setState(() => _pipelineStatus = s);
          }
        },
      );
      if (!mounted || playGen != _btPlayGeneration) return;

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
          _btFailureCanFallback = false;
          _pipelineStatus =
              '缓冲首帧 · ${streamInfo.fileName} (${streamInfo.formattedSize})';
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

      if (mounted && playGen == _btPlayGeneration) {
        setState(() {
          _isBusy = false;
          _pipelineStatus =
              'BT · EP.${epToPlay.toString().padLeft(2, '0')} · ${c.subGroup}';
        });
      }
    } catch (e) {
      if (playGen != _btPlayGeneration) return;
      _failedBtSubGroups.add(c.subGroup.trim().toLowerCase());
      final cleanReason = e is TorrServerStreamException
          ? e.message
          : 'BT 起流失败：$e';
      final diagLog = e is TorrServerStreamException &&
              e.diagnosticLog.trim().isNotEmpty
          ? e.diagnosticLog
          : 'BT 起流异常: $e\nSubGroup: ${c.subGroup}\nHash: ${c.infoHash}\nLink: ${c.link}\nTorrentUrl: ${c.torrentUrl}';
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = cleanReason;
          _lastDiagnosticLog = diagLog;
          _btFailureCanFallback = _hasAlternativeBtGroup();
          _pipelineStatus = 'BT 起流失败（${c.subGroup}）';
        });
      }
    }
  }

  // ==================== MODE 3: LOCAL DIRECT ====================

  Future<void> _openLocalMedia(String filePath) async {
    await _unloadActiveBtTask();
    final savedProg = await widget.controller.db
        .getWatchProgress(widget.item.work.id, _activeEp);
    if (!mounted) return;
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
          if (mounted) setState(() => _selectedSubKey = 'ext:${f.path}');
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
      if (mounted) setState(() => _selectedSubKey = 'ext:${file.path}');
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
    if (!mounted) return;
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
    if (!mounted) return;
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

  Future<void> _handleOpenDetail() async {
    await _persistCurrentProgress();
    if (_cinemaMode) {
      await _toggleCinemaMode(false);
    }
    await PlatformBridge.restoreMobilePortraitDefaults();
    await widget.controller.mpvService.stopRealMedia();
    await _unloadActiveBtTask();
    widget.onOpenDetail?.call();
  }

  Future<void> _toggleCinemaMode([bool? force]) async {
    final next = force ?? !_cinemaMode;
    if (mounted) {
      setState(() {
        _cinemaMode = next;
        _subtitlePopoverOpen = false;
      });
    } else {
      _cinemaMode = next;
    }
    // 进出全屏瞬间强制复位控制条悬停态并立刻启动 1.8 秒自动隐藏倒计时
    _hudCtrl.onFullscreenChanged(next);
    if (PlatformBridge.isMobile) {
      if (next) {
        await PlatformBridge.enterMobileFullscreen();
      } else {
        await PlatformBridge.exitMobileFullscreen();
      }
    } else if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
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
    await PlatformBridge.restoreMobilePortraitDefaults();
    await widget.controller.mpvService.stopRealMedia();
    await _unloadActiveBtTask(clearLockedGroup: true);
    widget.onBack();
  }

  void _switchSourceMode(PlayerSourceMode mode) {
    if (_sourceMode == mode) return;
    final leavingBt = _sourceMode == PlayerSourceMode.bt &&
        mode != PlayerSourceMode.bt;
    setState(() {
      _sourceMode = mode;
      _pipelineError = null;
      _btFailureCanFallback = false;
    });
    if (leavingBt) {
      unawaited(_unloadActiveBtTask());
    }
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
    if (PlatformBridge.isMobile) {
      unawaited(PlatformBridge.restoreMobilePortraitDefaults());
    }
    final hash = _activeTorrHash;
    _activeTorrHash = null;
    if (hash != null && hash.isNotEmpty) {
      unawaited(widget.controller.torrServer.dropTorrent(hash));
    }
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    widget.controller.removeListener(_onControllerUpdated);
    _onlineSearchCtrl.dispose();
    _sideScrollCtrl.dispose();
    _hudCtrl.dispose();
    _posNotifier.dispose();
    _durNotifier.dispose();
    _bufNotifier.dispose();
    _volumeNotifier.dispose();
    _mutedNotifier.dispose();
    _rightHoldTimer?.cancel();
    _bootstrapDeferTimer?.cancel();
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
    final p = AppThemePalette.of(context);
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
                                  backgroundColor:
                                      p.accent.withValues(alpha: 0.18),
                                  foregroundColor: p.accent,
                                  side: BorderSide(
                                    color: p.accent.withValues(alpha: 0.5),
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

    // 2. V4.3.3 主题自适应一屏剧场主布局（精简顶栏 + 独立标题横栏 + 桌面双栏 / 手机竖屏全宽 16:9）
    // 手机端通过 AnnotatedRegion 同步系统状态栏亮暗图标，观影深色下状态栏时间/信号自动切换清晰白色
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: p.isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: p.isDark ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness:
            p.isDark ? Brightness.light : Brightness.dark,
      ),
      child: Material(
        color: p.canvasBg,
        child: Column(
          children: [
            _buildTopBar(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final viewportW = constraints.maxWidth;
                  final viewportH = constraints.maxHeight;
                  final isPhonePortrait = viewportW < 760.0;
                final hMargin = isPhonePortrait ? 12.0 : 18.0;
                const midGap = 14.0;
                const titleBannerH = 50.0;
                const titleGap = 10.0;
                const bottomGap = 12.0;

                final fullStageW = math.max(280.0, viewportW - hMargin * 2);
                final isTheaterRow = fullStageW >= 880.0;

                if (!isTheaterRow) {
                  final videoW = isPhonePortrait ? viewportW : fullStageW;
                  final videoH = videoW * 9.0 / 16.0;
                  final safeBottom = MediaQuery.paddingOf(context).bottom;
                  return SingleChildScrollView(
                    padding: EdgeInsets.only(
                      top: isPhonePortrait ? 0 : 10,
                      bottom: safeBottom + 24,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (isPhonePortrait) ...[
                          // 手机竖屏经典布局：全宽 16:9 播放器紧贴顶栏，下方依次为标题条 / 选集 / 片源切换
                          SizedBox(
                            width: videoW,
                            height: videoH,
                            child: _buildVideoViewport(inCinemaMode: false),
                          ),
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              hMargin,
                              10,
                              hMargin,
                              0,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildTitleBannerBar(
                                  width: fullStageW,
                                  gpuStatusBadge: gpuStatusBadge,
                                ),
                                const SizedBox(height: bottomGap),
                                _buildBottomEpisodesCard(width: fullStageW),
                                const SizedBox(height: bottomGap),
                                _buildRightSourcePanel(
                                  width: fullStageW,
                                  height: 390,
                                ),
                              ],
                            ),
                          ),
                        ] else
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: hMargin),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildTitleBannerBar(
                                  width: fullStageW,
                                  gpuStatusBadge: gpuStatusBadge,
                                ),
                                const SizedBox(height: titleGap),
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
                                _buildBottomEpisodesCard(width: fullStageW),
                              ],
                            ),
                          ),
                      ],
                    ),
                  );
                }

                const reserveEpisodesH = 112.0;
                final availMiddleH = (viewportH -
                        24.0 -
                        titleBannerH -
                        titleGap -
                        bottomGap -
                        reserveEpisodesH)
                    .clamp(340.0, 780.0);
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
                  padding: EdgeInsets.fromLTRB(
                    hMargin,
                    10,
                    hMargin,
                    16,
                  ),
                  child: Center(
                    child: SizedBox(
                      width: stageWidth,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 独立番剧标题横栏（与下方剧场舞台左右边缘像素级对齐）
                          _buildTitleBannerBar(
                            width: stageWidth,
                            gpuStatusBadge: gpuStatusBadge,
                          ),
                          const SizedBox(height: titleGap),

                          // 中段主体行：左严格 16:9 视频卡片 + 右侧等高片源面板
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

                          // 底部紧凑选集卡片（与上方剧场区严丝合缝对齐）
                          _buildBottomEpisodesCard(width: stageWidth),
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

  /// V4.3.3 强制通过 Root Navigator 顶层弹出调色盘（彻底杜绝无界约束/层级遮挡失灵，切换实时联动全站）
  Future<void> _openThemePaletteDialog() async {
    if (_palettePopoverOpen) return;
    setState(() => _palettePopoverOpen = true);
    try {
      await showGeneralDialog<void>(
        context: context,
        useRootNavigator: true,
        barrierDismissible: true,
        barrierLabel: '关闭主题调色盘',
        barrierColor: Colors.black.withValues(alpha: 0.16),
        transitionDuration: AppMotion.pageEnter,
        pageBuilder: (dialogCtx, _, _) {
          final isCompactDialog = MediaQuery.sizeOf(dialogCtx).width < 680.0;
          return SafeArea(
            child: Align(
              alignment:
                  isCompactDialog ? Alignment.topCenter : Alignment.topRight,
              child: Padding(
                padding: isCompactDialog
                    ? const EdgeInsets.fromLTRB(12, 54, 12, 12)
                    : const EdgeInsets.only(top: 56, right: 20),
                child: Material(
                  color: Colors.transparent,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: isCompactDialog ? 380 : 356,
                      maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.78,
                    ),
                    child: SingleChildScrollView(
                      child: ValueListenableBuilder<AppThemeConfig>(
                        valueListenable: widget.controller.themeConfigNotifier,
                        builder: (ctx, cfg, _) {
                          return Theme(
                            data: RhodesPalette.buildTheme(
                              cfg,
                              isPlayerPage: true,
                            ),
                            child: ThemePalettePanel(
                              key: const Key('player_theme_palette_panel'),
                              config: cfg,
                              onChangeBaseMode: (mode) => unawaited(
                                widget.controller.updateThemeConfig(
                                  baseMode: mode,
                                ),
                              ),
                              onChangeAccentColor: (color) => unawaited(
                                widget.controller.updateThemeConfig(
                                  accentColor: color,
                                  debouncePersist: true,
                                ),
                              ),
                              onReset: () =>
                                  unawaited(widget.controller.resetThemeConfig()),
                              onClose: () =>
                                  Navigator.of(dialogCtx, rootNavigator: true)
                                      .maybePop(),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
        transitionBuilder: (_, anim, _, child) {
          final curved = CurvedAnimation(
            parent: anim,
            curve: Curves.easeOutCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
              alignment: Alignment.topRight,
              child: child,
            ),
          );
        },
      );
    } finally {
      if (mounted) {
        setState(() => _palettePopoverOpen = false);
      }
    }
  }

  // ==================== 1. 52PX MINIMALIST TOP BAR ====================

  Widget _buildTopBar() {
    final p = AppThemePalette.of(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    final isCompact = MediaQuery.sizeOf(context).width < 760.0;

    return Container(
      height: safeTop + (isCompact ? 48 : 52),
      decoration: BoxDecoration(
        color: p.glassTopBar,
        border: Border(
          bottom: BorderSide(color: p.borderSubtle, width: 1),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.only(
          top: safeTop,
          left: isCompact ? 12 : 18,
          right: 12,
        ),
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
                    color: p.accent,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                        color: p.accent.withValues(alpha: 0.24),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.arrow_back_rounded,
                        size: 15,
                        color: p.onAccent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '返回',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: p.onAccent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 中间拖动区（严格仅覆盖空白区域，绝不遮挡左右任何可点击按钮；手机端自动透传）
            const Expanded(
              child: AppDragToMoveArea(
                child: SizedBox.expand(),
              ),
            ),

            // V4.3.3 播放页显性「主题」调色盘胶囊按钮（顶层 Root Dialog 弹出，实时全站联动）
            Tooltip(
              message:
                  '主题与调色盘（当前：${widget.controller.themeConfig.baseMode.label}）',
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: const Key('player_theme_button'),
                    borderRadius: BorderRadius.circular(999),
                    onTap: _openThemePaletteDialog,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 5.5,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: _palettePopoverOpen ? p.accent : p.surfaceSubtle,
                        border: Border.all(
                          color:
                              _palettePopoverOpen ? p.accent : p.borderSubtle,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7.5,
                            height: 7.5,
                            decoration: BoxDecoration(
                              color:
                                  _palettePopoverOpen ? p.onAccent : p.accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Icon(
                            Icons.palette_outlined,
                            size: 14,
                            color: _palettePopoverOpen
                                ? p.onAccent
                                : p.accentText,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '主题',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: _palettePopoverOpen
                                  ? p.onAccent
                                  : p.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),

            // V4.2 轻量「番剧详情」快捷按钮（随时切回独立详情页查看简介/CV/Staff/系列关联）
            if (widget.onOpenDetail != null) ...[
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: _handleOpenDetail,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5.5,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceSubtle,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: p.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 14,
                          color: p.accentText,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '番剧详情',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: p.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
            ],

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
    );
  }

  // ==================== 1.5. V4.3.3 INDEPENDENT TITLE BANNER BAR ====================

  Widget _buildTitleBannerBar({
    required double width,
    required String gpuStatusBadge,
  }) {
    final p = AppThemePalette.of(context);
    final work = widget.item.work;
    final colStatus = widget.controller.getCollectionStatus(work.id);
    final hasError = _pipelineError != null;
    final hasBtSpeed = _liveStats != null && _sourceMode == PlayerSourceMode.bt;

    final String statusPillText;
    final Color statusBg;
    final Color statusBorder;
    final Color statusFg;

    if (hasError) {
      statusPillText = _pipelineError!;
      statusBg = const Color(0x24EF4444);
      statusBorder = const Color(0x5CEF4444);
      statusFg = p.isDark ? const Color(0xFFFCA5A5) : const Color(0xFFDC2626);
    } else if (hasBtSpeed) {
      statusPillText =
          '${_liveStats!.formattedSpeed} · ${_liveStats!.activePeers}节点 · $gpuStatusBadge';
      statusBg = p.accentSoft;
      statusBorder = p.accent.withValues(alpha: 0.36);
      statusFg = p.accentText;
    } else if (_isBusy || _isMpvBuffering) {
      statusPillText = '${_isMpvBuffering ? "缓冲中 · " : ""}$_pipelineStatus';
      statusBg = RhodesPalette.accentGold.withValues(alpha: 0.16);
      statusBorder = RhodesPalette.accentGold.withValues(alpha: 0.42);
      statusFg = p.isDark ? const Color(0xFFFCD34D) : const Color(0xFFB45309);
    } else {
      statusPillText = gpuStatusBadge;
      statusBg = p.accentSoft;
      statusBorder = p.accent.withValues(alpha: 0.32);
      statusFg = p.accentText;
    }

    final validScore = work.score.trim().isNotEmpty &&
        work.score.trim() != '0' &&
        work.score.trim() != '0.0' &&
        work.score.trim() != '暂无';

    final isNarrowBanner = width < 600.0;
    return SizedBox(
      key: const Key('player_title_banner'),
      width: width,
      height: isNarrowBanner ? null : 50,
      child: _PlayerSurfaceCard(
        padding: EdgeInsets.symmetric(
          horizontal: isNarrowBanner ? 12 : 16,
          vertical: isNarrowBanner ? 9 : 7,
        ),
        backgroundColor: p.surface,
        borderColor: p.borderSubtle,
        radius: 14,
        child: isNarrowBanner
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          work.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: p.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: p.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: p.accent.withValues(alpha: 0.42),
                          ),
                        ),
                        child: Text(
                          'EP.${_activeEp.toString().padLeft(2, '0')}',
                          style: RhodesPalette.mono(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: p.accentText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: () async {
                          final next = colStatus == null
                              ? CollectionStatus.watching
                              : null;
                          await widget.controller
                              .setCollectionStatus(widget.item, next);
                          widget.onShowToast(
                            next != null ? '已加入「在看」收藏' : '已取消收藏',
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color:
                                colStatus != null ? p.accentSoft : p.surfaceSubtle,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: colStatus != null
                                  ? p.accent.withValues(alpha: 0.45)
                                  : p.borderSubtle,
                            ),
                          ),
                          child: Icon(
                            colStatus != null
                                ? Icons.bookmark_rounded
                                : Icons.bookmark_add_outlined,
                            size: 15,
                            color: colStatus != null
                                ? p.accentText
                                : p.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      if (validScore) ...[
                        const Icon(
                          Icons.star_rounded,
                          size: 13.5,
                          color: RhodesPalette.accentGold,
                        ),
                        const SizedBox(width: 2),
                        Text(
                          work.score.trim(),
                          style: RhodesPalette.mono(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: p.isDark
                                ? const Color(0xFFFCD34D)
                                : const Color(0xFFB45309),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3.5,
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
                              fontWeight: FontWeight.w600,
                              color: statusFg,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              )
            : Row(
          children: [
            // 左侧：大号粗体中文主标题 + 高亮 EP.XX 胶囊 + 评分/年份元信息
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      work.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: p.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: p.accent.withValues(alpha: 0.42),
                      ),
                    ),
                    child: Text(
                      'EP.${_activeEp.toString().padLeft(2, '0')}',
                      style: RhodesPalette.mono(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: p.accentText,
                      ),
                    ),
                  ),
                  if (validScore) ...[
                    const SizedBox(width: 10),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          size: 14.5,
                          color: RhodesPalette.accentGold,
                        ),
                        const SizedBox(width: 2),
                        Text(
                          work.score.trim(),
                          style: RhodesPalette.mono(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: p.isDark
                                ? const Color(0xFFFCD34D)
                                : const Color(0xFFB45309),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (work.year > 1950) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${work.year}年',
                      style: RhodesPalette.mono(
                        fontSize: 11.5,
                        color: p.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),

            // 右侧：快捷收藏/追番状态菜单 + 硬件解码/BT 速率状态胶囊
            PopupMenuButton<String>(
              tooltip: '切换收藏 / 追番状态',
              color: p.surfaceElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              onSelected: (val) async {
                if (val == 'remove') {
                  await widget.controller
                      .setCollectionStatus(widget.item, null);
                  widget.onShowToast('已移出追番收藏');
                } else {
                  final next = CollectionStatus.fromKey(val);
                  await widget.controller
                      .setCollectionStatus(widget.item, next);
                  widget.onShowToast('已标记为「${next.label}」');
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: CollectionStatus.watching.key,
                  child: Text(
                    '在看（追番中）',
                    style: TextStyle(fontSize: 12.5, color: p.textPrimary),
                  ),
                ),
                PopupMenuItem(
                  value: CollectionStatus.wish.key,
                  child: Text(
                    '想看（稍后看）',
                    style: TextStyle(fontSize: 12.5, color: p.textPrimary),
                  ),
                ),
                PopupMenuItem(
                  value: CollectionStatus.watched.key,
                  child: Text(
                    '看过（已完结）',
                    style: TextStyle(fontSize: 12.5, color: p.textPrimary),
                  ),
                ),
                if (colStatus != null)
                  const PopupMenuItem(
                    value: 'remove',
                    child: Text(
                      '取消收藏',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFFEF4444),
                      ),
                    ),
                  ),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colStatus != null ? p.accentSoft : p.surfaceSubtle,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: colStatus != null
                        ? p.accent.withValues(alpha: 0.48)
                        : p.borderSubtle,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      colStatus != null
                          ? Icons.bookmark_rounded
                          : Icons.bookmark_add_outlined,
                      size: 14,
                      color: colStatus != null ? p.accentText : p.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      colStatus != null ? '已收藏 · ${colStatus.label}' : '收藏 / 追番',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color:
                            colStatus != null ? p.accentText : p.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),

            Tooltip(
              message: statusPillText,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 270),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4.5,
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
          ],
        ),
      ),
    );
  }

  // ==================== 2. LEFT STRICT 16:9 VIDEO CARD & SUBTITLE POPOVER ====================

  Widget _buildRoundedVideoCard({
    required double width,
    required double height,
  }) {
    final p = AppThemePalette.of(context);
    return SizedBox(
      width: width,
      height: height,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: p.borderSubtle,
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: p.shadowColor.withValues(alpha: p.isDark ? 0.55 : 0.22),
              blurRadius: 28,
              offset: const Offset(0, 10),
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
    final p = AppThemePalette.of(context);
    final work = widget.item.work;
    final showBackdropOverlay =
        !_isRealMedia || !_hasFirstVideoFrame || _pipelineError != null;
    final showLoadingIndicator = _pipelineError == null &&
        (_isBusy || (_isRealMedia && !_hasFirstVideoFrame));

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
              // 1. 底层真实 MPV 视频画面（桌面单击暂停/双击全屏；手机触控单击显隐播控/双击暂停）
              if (_isRealMedia)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_subtitlePopoverOpen) {
                      _setSubtitlePopoverOpen(false);
                      return;
                    }
                    if (PlatformBridge.isMobile) {
                      _hudCtrl.toggleTouchVisibility();
                    } else {
                      widget.controller.mpvService.player.playOrPause();
                      _bumpHudVisibility();
                    }
                  },
                  onDoubleTap: () {
                    if (PlatformBridge.isMobile) {
                      widget.controller.mpvService.player.playOrPause();
                      _bumpHudVisibility();
                    } else {
                      _toggleCinemaMode(!_cinemaMode);
                    }
                  },
                  child: RepaintBoundary(
                    child: Video(
                      controller: widget.controller.mpvService.videoController,
                      controls: NoVideoControls,
                      fill: Colors.black,
                    ),
                  ),
                ),

            // 2. V4.0 自定义随机封面层（用户目录 + 内置目录联合随机，防连抽，首帧就绪后 240ms 平滑淡出）
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !showBackdropOverlay,
                child: AnimatedOpacity(
                  opacity: showBackdropOverlay ? 1.0 : 0.0,
                  duration: AppMotion.carouselStep,
                  curve: AppMotion.exitCurve,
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
                      Builder(
                        builder: (overlayCtx) {
                          final compactIdle = !inCinemaMode &&
                              MediaQuery.sizeOf(overlayCtx).width < 560.0;
                          return Center(
                            child: Padding(
                              padding: EdgeInsets.only(
                                bottom: compactIdle ? 52.0 : 0.0,
                              ),
                              child: showLoadingIndicator
                                  ? Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: compactIdle ? 30 : 36,
                                          height: compactIdle ? 30 : 36,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 3.0,
                                            color: p.accent,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 24,
                                          ),
                                          child: Text(
                                            _pipelineStatus,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: compactIdle ? 12 : 13.5,
                                              fontWeight: FontWeight.w600,
                                              shadows: const [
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
                                              width: compactIdle ? 54 : 62,
                                              height: compactIdle ? 54 : 62,
                                              decoration: BoxDecoration(
                                                color: p.accent
                                                    .withValues(alpha: 0.94),
                                                shape: BoxShape.circle,
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: p.accent.withValues(
                                                      alpha: 0.42,
                                                    ),
                                                    blurRadius: 24,
                                                    offset: const Offset(0, 6),
                                                  ),
                                                ],
                                              ),
                                              child: Icon(
                                                Icons.play_arrow_rounded,
                                                color: p.onAccent,
                                                size: compactIdle ? 30 : 35,
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (!compactIdle) ...[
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
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                color: _pipelineError != null
                                                    ? const Color(0xFFFCA5A5)
                                                    : Colors.white.withValues(
                                                        alpha: 0.84,
                                                      ),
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
                                        ] else if (_pipelineError != null) ...[
                                          const SizedBox(height: 8),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 20,
                                            ),
                                            child: Text(
                                              _pipelineError!,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              textAlign: TextAlign.center,
                                              style: const TextStyle(
                                                color: Color(0xFFFCA5A5),
                                                fontSize: 11.5,
                                                shadows: [
                                                  Shadow(
                                                    color: Color(0xA0000000),
                                                    blurRadius: 8,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                  // V4.3.4 播放/起流失败可视化三路兜底面板（切换下一可用线路 / 切换在线播放 / 复制磁力去下载）
                                  if (_pipelineError != null &&
                                      (_sourceMode == PlayerSourceMode.bt ||
                                          _sourceMode ==
                                              PlayerSourceMode.online)) ...[
                                    const SizedBox(height: 14),
                                    Wrap(
                                      spacing: 9,
                                      runSpacing: 8,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        if ((_sourceMode ==
                                                    PlayerSourceMode.bt &&
                                                (_btFailureCanFallback ||
                                                    _hasAlternativeBtGroup())) ||
                                            (_sourceMode ==
                                                    PlayerSourceMode.online &&
                                                (_onlineRoads.length > 1 ||
                                                    widget.controller
                                                            .enabledKazumiRules
                                                            .length >
                                                        1)))
                                          ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: p.accent,
                                              foregroundColor: p.onAccent,
                                              elevation: 0,
                                              shape: const StadiumBorder(),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 16,
                                                vertical: 10,
                                              ),
                                            ),
                                            onPressed: _sourceMode ==
                                                    PlayerSourceMode.bt
                                                ? _switchToNextAvailableBtGroup
                                                : _switchToNextOnlineRoute,
                                            icon: const Icon(
                                              Icons.swap_horiz_rounded,
                                              size: 16,
                                            ),
                                            label: const Text(
                                              '切换下一可用线路',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        if (_sourceMode == PlayerSourceMode.bt)
                                          OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                              backgroundColor: Colors.black
                                                  .withValues(alpha: 0.45),
                                              foregroundColor: Colors.white,
                                              side: BorderSide(
                                                color: p.accent
                                                    .withValues(alpha: 0.58),
                                              ),
                                              shape: const StadiumBorder(),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 10,
                                              ),
                                            ),
                                            onPressed: () => _switchSourceMode(
                                              PlayerSourceMode.online,
                                            ),
                                            icon: const Icon(
                                              Icons.live_tv_rounded,
                                              size: 15,
                                            ),
                                            label: const Text(
                                              '切换在线播放',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        if (_sourceMode ==
                                                PlayerSourceMode.bt &&
                                            (_activeBtCandidate != null ||
                                                _lockedBtSubGroup != null))
                                          OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                              backgroundColor: Colors.black
                                                  .withValues(alpha: 0.45),
                                              foregroundColor: Colors.white,
                                              side: BorderSide(
                                                color: Colors.white
                                                    .withValues(alpha: 0.34),
                                              ),
                                              shape: const StadiumBorder(),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 10,
                                              ),
                                            ),
                                            onPressed: () => unawaited(
                                              _copyBtMagnetToClipboard(
                                                _activeBtCandidate,
                                              ),
                                            ),
                                            icon: const Icon(
                                              Icons.copy_rounded,
                                              size: 15,
                                            ),
                                            label: const Text(
                                              '复制磁力去下载',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        if (_lastDiagnosticLog != null &&
                                            _lastDiagnosticLog!
                                                .trim()
                                                .isNotEmpty)
                                          OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                              backgroundColor: Colors.black
                                                  .withValues(alpha: 0.45),
                                              foregroundColor: Colors.white
                                                  .withValues(alpha: 0.88),
                                              side: BorderSide(
                                                color: Colors.white
                                                    .withValues(alpha: 0.26),
                                              ),
                                              shape: const StadiumBorder(),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 13,
                                                vertical: 10,
                                              ),
                                            ),
                                            onPressed: () => unawaited(
                                              _copyDiagnosticLogToClipboard(),
                                            ),
                                            icon: const Icon(
                                              Icons.bug_report_outlined,
                                              size: 15,
                                            ),
                                            label: const Text(
                                              '复制诊断日志',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        if (_sourceMode ==
                                            PlayerSourceMode.online)
                                          OutlinedButton.icon(
                                            style: OutlinedButton.styleFrom(
                                              backgroundColor: Colors.black
                                                  .withValues(alpha: 0.45),
                                              foregroundColor: Colors.white,
                                              side: BorderSide(
                                                color: Colors.white
                                                    .withValues(alpha: 0.34),
                                              ),
                                              shape: const StadiumBorder(),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 10,
                                              ),
                                            ),
                                            onPressed: _handleCenterIdleAction,
                                            icon: const Icon(
                                              Icons.refresh_rounded,
                                              size: 15,
                                            ),
                                            label: const Text(
                                              '重试当前源',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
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
                          color: p.accent.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.fast_forward_rounded,
                            size: 15,
                            color: p.accent,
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
                              color: p.accent,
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
                                  valueColor: AlwaysStoppedAnimation(p.accent),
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
                      Icon(
                        Icons.history_rounded,
                        size: 14,
                        color: p.accent,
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
                          child: Text(
                            '从头播放',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: p.accent,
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
                      color: p.accent.withValues(alpha: 0.42),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.camera_alt_rounded,
                        size: 15,
                        color: p.accent,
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
                    child: RepaintBoundary(
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0xD8101824),
                              Color(0xEB0A0F18),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x52000000),
                              blurRadius: 18,
                              offset: Offset(0, 6),
                            ),
                          ],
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

                            // 播控按钮行（窄屏竖屏自动精简次要按钮与间距，杜绝 360px 窄屏溢出）
                            Builder(
                              builder: (hudCtx) {
                                final compactHud = !inCinemaMode &&
                                    MediaQuery.sizeOf(hudCtx).width < 520.0;
                                return Row(
                                  children: [
                                    _HudIconBtn(
                                      icon: Icons.skip_previous_rounded,
                                      tooltip: '上一集',
                                      onTap: () => _stepEpisode(-1),
                                    ),
                                    SizedBox(width: compactHud ? 4 : 6),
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
                                          width: compactHud ? 28 : 30,
                                          height: compactHud ? 28 : 30,
                                          decoration: BoxDecoration(
                                            color: p.accent,
                                            shape: BoxShape.circle,
                                          ),
                                          child: Icon(
                                            _realPlaying
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                            color: p.onAccent,
                                            size: compactHud ? 17 : 19,
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox(width: compactHud ? 4 : 6),
                                    _HudIconBtn(
                                      icon: Icons.skip_next_rounded,
                                      tooltip: '下一集',
                                      onTap: () => _stepEpisode(1),
                                    ),
                                    SizedBox(width: compactHud ? 4 : 12),

                                    // 音量（窄屏手机竖屏隐藏滑块，改由实体音量键调节避免底部栏拥挤溢出）
                                    if (!compactHud &&
                                        (MediaQuery.sizeOf(hudCtx).width >=
                                                560 ||
                                            inCinemaMode))
                                      ListenableBuilder(
                                        listenable: Listenable.merge([
                                          _volumeNotifier,
                                          _mutedNotifier,
                                        ]),
                                        builder: (context, _) {
                                          final vol = _volumeNotifier.value;
                                          final muted = _mutedNotifier.value;
                                          return Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              _HudIconBtn(
                                                icon: muted || vol == 0
                                                    ? Icons.volume_off_rounded
                                                    : Icons.volume_up_rounded,
                                                tooltip: '静音切换',
                                                onTap: () {
                                                  _muted = !muted;
                                                  _mutedNotifier.value = _muted;
                                                  widget.controller.mpvService
                                                      .setVolume(
                                                    _muted ? 0 : _volume,
                                                  );
                                                },
                                              ),
                                              if (!PlatformBridge.isMobile)
                                                SizedBox(
                                                  width: 78,
                                                  child: SliderTheme(
                                                    data: SliderTheme.of(
                                                      context,
                                                    ).copyWith(
                                                      trackHeight: 2.5,
                                                      thumbShape:
                                                          const RoundSliderThumbShape(
                                                        enabledThumbRadius: 4.5,
                                                      ),
                                                      overlayShape:
                                                          const RoundSliderOverlayShape(
                                                        overlayRadius: 9,
                                                      ),
                                                      activeTrackColor:
                                                          p.accent,
                                                      inactiveTrackColor: Colors
                                                          .white
                                                          .withValues(
                                                        alpha: 0.24,
                                                      ),
                                                      thumbColor: Colors.white,
                                                    ),
                                                    child: Slider(
                                                      min: 0,
                                                      max: 100,
                                                      value: muted ? 0 : vol,
                                                      onChanged: (v) {
                                                        _bumpHudVisibility();
                                                        _volume = v;
                                                        _muted = v == 0;
                                                        _volumeNotifier.value =
                                                            v;
                                                        _mutedNotifier.value =
                                                            _muted;
                                                        widget.controller
                                                            .mpvService
                                                            .setVolume(v);
                                                      },
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          );
                                        },
                                      ),
                                    const Spacer(),

                                    // V4.0 跳过 OP/ED (+85s) 小按钮（竖屏窄窗隐藏，全屏横屏与桌面常显）
                                    if (!compactHud) ...[
                                      Tooltip(
                                        message: '跳过 OP / ED (+85s · 快捷键 P 或 ])',
                                        child: MouseRegion(
                                          cursor: SystemMouseCursors.click,
                                          child: GestureDetector(
                                            onTap: _skipOpEd,
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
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
                                    ],

                                    // V4.0 无损截帧小图标（窄屏竖屏隐藏，横屏全屏与桌面保留）
                                    if (!compactHud &&
                                        (MediaQuery.sizeOf(hudCtx).width >=
                                                560 ||
                                            inCinemaMode)) ...[
                                      _HudIconBtn(
                                        icon: Icons.camera_alt_outlined,
                                        tooltip: '无损截帧 (快捷键 S)',
                                        onTap: _captureCleanScreenshot,
                                      ),
                                      const SizedBox(width: 8),
                                    ],

                                    // V3.5 播控条「字幕」按钮（紧贴 1.0x 左侧，带激活亮青小圆点）
                                    MouseRegion(
                                      cursor: SystemMouseCursors.click,
                                      child: GestureDetector(
                                        onTap: () => _setSubtitlePopoverOpen(
                                          !_subtitlePopoverOpen,
                                        ),
                                        child: Container(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: compactHud ? 8 : 10,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: _subtitlePopoverOpen
                                                ? p.accent
                                                    .withValues(alpha: 0.28)
                                                : Colors.white
                                                    .withValues(alpha: 0.14),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            border: Border.all(
                                              color: _subtitlePopoverOpen
                                                  ? p.accent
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
                                                    ? p.accent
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
                                                  decoration: BoxDecoration(
                                                    color: p.accent,
                                                    shape: BoxShape.circle,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox(width: compactHud ? 5 : 8),

                                    // 倍速
                                    PopupMenuButton<double>(
                                      tooltip: '播放倍速',
                                      onSelected: (rate) {
                                        setState(() => _playbackRate = rate);
                                        widget.controller.mpvService
                                            .setRate(rate);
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
                                        padding: EdgeInsets.symmetric(
                                          horizontal: compactHud ? 7 : 9,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white
                                              .withValues(alpha: 0.14),
                                          borderRadius:
                                              BorderRadius.circular(999),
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
                                    SizedBox(width: compactHud ? 5 : 8),

                                    // 纯黑全屏影院模式按钮（手机竖屏紧凑图标，横屏全屏与桌面显示完整文案）
                                    MouseRegion(
                                      cursor: SystemMouseCursors.click,
                                      child: GestureDetector(
                                        onTap: () =>
                                            _toggleCinemaMode(!_cinemaMode),
                                        child: Container(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: compactHud ? 8 : 11,
                                            vertical: 4.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: p.accent
                                                .withValues(alpha: 0.22),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            border: Border.all(
                                              color: p.accent
                                                  .withValues(alpha: 0.52),
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                _cinemaMode
                                                    ? Icons
                                                        .fullscreen_exit_rounded
                                                    : Icons.fullscreen_rounded,
                                                size: 15,
                                                color: p.accent,
                                              ),
                                              if (!compactHud) ...[
                                                const SizedBox(width: 4),
                                                Text(
                                                  _cinemaMode
                                                      ? '退出影院'
                                                      : '纯黑全屏',
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: Colors.white,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ],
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
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: highlight
                ? p.accent
                : Colors.white.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: highlight ? p.onAccent : Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  /// 播放器内部向上弹出的半透明字幕浮层卡片（内封轨切换 + 外挂 ASS/SRT + OpenCC + 时间轴微调）
  Widget _buildSubtitlePopoverCard() {
    final p = AppThemePalette.of(context);
    final embeddedSubs = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final audioTracks =
        _tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final subDelay = widget.controller.mpvService.subDelaySeconds;
    final subDelayText =
        '${subDelay >= 0 ? '+' : ''}${subDelay.toStringAsFixed(1)}s';

    return RepaintBoundary(
      child: Container(
        width: 318,
        constraints: const BoxConstraints(maxHeight: 350),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xF0151E2D),
              Color(0xF50E1520),
            ],
          ),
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
                            color: p.accent.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: p.accent.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.upload_file_rounded,
                                size: 13,
                                color: p.accent,
                              ),
                              const SizedBox(width: 4),
                              const Text(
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
                        activeThumbColor: p.onAccent,
                        activeTrackColor: p.accent,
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
                        color: p.accent,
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
    final p = AppThemePalette.of(context);
    return SizedBox(
      width: width,
      height: height,
      child: _PlayerSurfaceCard(
        padding: EdgeInsets.zero,
        backgroundColor: p.surface,
        borderColor: p.borderSubtle,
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
                      color: p.surfaceSubtle,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: p.borderSubtle),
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
            Divider(height: 1, color: p.divider),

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
    final p = AppThemePalette.of(context);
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
                      style: TextStyle(
                        fontSize: 12.5,
                        color: p.textPrimary,
                      ),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (val) => _loadOnlineRuleAt(
                        safeRuleIdx,
                        customKeyword: val,
                      ),
                      decoration: InputDecoration(
                        hintText: '微调搜索词（如改简短译名）',
                        hintStyle: TextStyle(
                          fontSize: 11.5,
                          color: p.textMuted,
                        ),
                        filled: true,
                        fillColor: p.surfaceSubtle,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide: BorderSide(color: p.borderSubtle),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide: BorderSide(color: p.borderSubtle),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide: BorderSide(
                            color: p.accent,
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
                      backgroundColor: p.accent,
                      foregroundColor: p.onAccent,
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
                  ('all', '全部'),
                  ('bluray', '蓝光'),
                  ('standard', '普通'),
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
                onTap: _isBtSearching ? null : _searchBtSources,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  child: _isBtSearching
                      ? Padding(
                          padding: const EdgeInsets.all(7),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: p.accent,
                          ),
                        )
                      : Icon(
                          Icons.refresh_rounded,
                          size: 16,
                          color: p.accentText,
                        ),
                ),
              ),
            ),
          ],
        );
      case PlayerSourceMode.local:
        return Row(
          children: [
            Text(
              '本地原画直出',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: p.textPrimary,
              ),
            ),
            const Spacer(),
            Text(
              'MKV / MP4 / ASS',
              style: RhodesPalette.mono(
                fontSize: 11,
                color: p.textMuted,
              ),
            ),
          ],
        );
    }
  }

  Widget _buildModeTab(PlayerSourceMode mode, String label) {
    final p = AppThemePalette.of(context);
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
              color: active ? p.accent : Colors.transparent,
              borderRadius: BorderRadius.circular(8.5),
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: p.accent.withValues(alpha: 0.24),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                color: active ? p.onAccent : p.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOnlineRightTab() {
    final p = AppThemePalette.of(context);
    final rules = widget.controller.enabledKazumiRules;

    if (rules.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 28),
        decoration: BoxDecoration(
          color: p.surfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.borderSubtle),
        ),
        child: Column(
          children: [
            Icon(
              Icons.extension_outlined,
              size: 32,
              color: p.accent.withValues(alpha: 0.85),
            ),
            const SizedBox(height: 10),
            Text(
              '尚未导入站点规则',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: p.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '导入 Kazumi JSON 规则即可即点即看，无需囤盘。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: p.textMuted,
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
                    backgroundColor: p.accent,
                    foregroundColor: p.onAccent,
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
                    backgroundColor: p.surfaceSubtle,
                    foregroundColor: p.textPrimary,
                    side: BorderSide(color: p.borderSubtle),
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
            Text(
              '已启用站点',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: p.textSecondary,
              ),
            ),
            const Spacer(),
            Text(
              '${rules.length} 个',
              style: RhodesPalette.mono(
                fontSize: 11,
                color: p.textMuted,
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
          Text(
            '匹配番剧',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: p.textSecondary,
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
              Text(
                '播放线路',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: p.textSecondary,
                ),
              ),
              const Spacer(),
              if (_onlineRoads.length > 1 || rules.length > 1)
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: _switchToNextOnlineRoute,
                    child: Text(
                      '切下一线 →',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.accentText,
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
                  ? const Color(0x22EF4444)
                  : p.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _pipelineError != null
                    ? const Color(0x55EF4444)
                    : p.borderSubtle,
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
                        ? (p.isDark
                            ? const Color(0xFFFCA5A5)
                            : const Color(0xFFDC2626))
                        : p.textSecondary,
                  ),
                ),
                if (_pipelineError != null) ...[
                  const SizedBox(height: 6),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: _switchToNextOnlineRoute,
                      child: Text(
                        '一键切换下一线路/站点 →',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: p.accentText,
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
    final p = AppThemePalette.of(context);
    final epCount = _computeBtEpisodeCount();
    final activePriority = widget.controller.btSourcePriority;
    final categoryFiltered =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final sourceGroups = MagnetSourceResolver.summarizeSourceGroups(
      categoryFiltered,
      priority: activePriority,
      targetEpisode: _activeEp,
      fallbackEpisodeCount: epCount,
    );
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
        // V4.3.2 顶部紧凑单行各 BT 索引源流式状态条（如 Mikan 42 ✓ · Nyaa 超时(需代理) · DMHY 超时）
        if (_btSlotStates.isNotEmpty) ...[
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: p.surfaceSubtle,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: p.borderSubtle),
            ),
            child: Row(
              children: [
                if (_isBtSearching) ...[
                  SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: p.accent,
                    ),
                  ),
                  const SizedBox(width: 7),
                ],
                Expanded(
                  child: Text(
                    _btSlotStates.map((s) => s.compactLabel).join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: RhodesPalette.mono(
                      fontSize: 10.5,
                      color: p.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],

        if (_btCandidates.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
            decoration: BoxDecoration(
              color: _btSearchAllFailed
                  ? const Color(0x1AEF4444)
                  : p.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _btSearchAllFailed
                    ? const Color(0x55EF4444)
                    : p.borderSubtle,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isBtSearching) ...[
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: p.accent,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '正在流式检索 Mikan / Nyaa / DMHY（先返回即刻可播，单源 6s 超时）...',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: p.textMuted,
                    ),
                  ),
                ] else if (_btSearchAllFailed) ...[
                  Icon(
                    Icons.cloud_off_rounded,
                    size: 26,
                    color: p.isDark
                        ? const Color(0xFFFCA5A5)
                        : const Color(0xFFDC2626),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'BT 索引源请求失败或超时',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: p.isDark
                          ? const Color(0xFFFCA5A5)
                          : const Color(0xFFDC2626),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '${_btSearchError ?? '请检查网络连接或切换直连模式'}\n当前网络模式：${ProxyHttpClient.describeNetworkMode()}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: p.textSecondary,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.onAccent,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: _searchBtSources,
                        icon: const Icon(Icons.refresh_rounded, size: 14),
                        label: const Text('重试检索', style: TextStyle(fontSize: 12)),
                      ),
                      if (NetworkProxyConfig.normalizeMode(
                            widget.controller.settings.proxyMode,
                          ) !=
                          NetworkProxyConfig.modeDirect)
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: p.textPrimary,
                            side: BorderSide(color: p.borderSubtle),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            shape: const StadiumBorder(),
                          ),
                          onPressed: () async {
                            await widget.controller.switchToDirectNetworkMode();
                            widget.onShowToast('已切至「纯直连」，正在重试蜜柑直连镜像...');
                            await _searchBtSources();
                          },
                          icon: const Icon(Icons.bolt_rounded, size: 14),
                          label: const Text(
                            '切至纯直连',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                ] else ...[
                  Text(
                    _btUsedQuery.isNotEmpty
                        ? '关键词「$_btUsedQuery」暂未找到 BT 片源'
                        : '点击上方刷新按钮检索高清 BT 磁力源',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: p.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          )
        else ...[
          // V4.3.3 可交互持久化优先级选择栏（蓝光优先 | 普通优先 | 综合均衡 | 做种极速）
          Row(
            children: [
              Text(
                '路线优先级',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: p.textSecondary,
                ),
              ),
              const Spacer(),
              Text(
                '共 ${sourceGroups.length} 组',
                style: RhodesPalette.mono(
                  fontSize: 11,
                  color: p.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: BtSourcePriority.values.map((mode) {
              final selected = activePriority == mode;
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => unawaited(_selectBtPriority(mode)),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4.5,
                    ),
                    decoration: BoxDecoration(
                      color: selected ? p.accent : p.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: selected ? p.accent : p.borderSubtle,
                      ),
                    ),
                    child: Text(
                      mode.label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w600,
                        color: selected ? p.onAccent : p.textSecondary,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),

          if (sourceGroups.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.borderSubtle),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _btCategory == 'bluray'
                        ? '该番暂未发布蓝光资源'
                        : '当前分类下暂无匹配片源',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.onAccent,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () => _selectBtCategory('all'),
                        child: const Text(
                          '切回「全部」',
                          style: TextStyle(fontSize: 11.5),
                        ),
                      ),
                      if (_btCategory == 'bluray')
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: p.textPrimary,
                            side: BorderSide(color: p.borderSubtle),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 7,
                            ),
                            shape: const StadiumBorder(),
                          ),
                          onPressed: () => _selectBtCategory('standard'),
                          child: const Text(
                            '查看「普通」源',
                            style: TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            )
          else
            Column(
              children: sourceGroups.take(12).map((g) {
                final groupKey = g.subGroup.trim().toLowerCase();
                final isSelected = lockedKey != null && groupKey == lockedKey;
                final rep = isSelected && activeRouteCandidate != null
                    ? activeRouteCandidate
                    : g.representative;
                final clarity =
                    rep.clarityBadge(fallbackEpisodeCount: epCount);
                final isRawDisc = g.isAllRawDiscDump || clarity.isRawDisc;
                final isHighBitrate = !isRawDisc &&
                    rep.isHighBitratePack(fallbackEpisodeCount: epCount);
                final missingActiveEp = epCount > 1 &&
                    !g.coversEpisode(_activeEp, totalEpisodes: epCount);
                final seed = rep.seederStatus;
                final isGoodSpeed = seed.level == 'fast' || seed.level == 'ok';
                final isLowHealth =
                    g.isLowHealth || rep.isLowHealth || isRawDisc;
                final hasFailedEp = _failedBtSubGroups.contains(groupKey);
                final hasTag = g.sampleSubtitleTag.isNotEmpty &&
                    g.sampleSubtitleTag != '外挂/未知';
                final hoverTip =
                    '${rep.title}\n编码：${rep.codec} · ${rep.resolution} · 来源：${rep.mergedSourcesLabel}\n体积与估算码率：${rep.formatSizeAndBitrate(fallbackEpisodeCount: epCount)}';

                return Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: Tooltip(
                    message: hoverTip,
                    waitDuration: const Duration(milliseconds: 350),
                    child: Opacity(
                      opacity: (isLowHealth || hasFailedEp || missingActiveEp) &&
                              !isSelected
                          ? 0.56
                          : 1.0,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => _selectFixedBtGroup(g.subGroup),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? p.accentSoft
                                  : p.surfaceElevated,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isSelected ? p.accent : p.borderSubtle,
                                width: isSelected ? 1.5 : 1.0,
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(11),
                              child: IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    // 选中项左侧强调色竖条高亮
                                    AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 150),
                                      width: isSelected ? 4 : 0,
                                      color: p.accent,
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
                                            // 第一行：14px 粗体字幕组名 + 字幕标签 + 选中勾选
                                            Row(
                                              children: [
                                                if (g.isPriorityFansub)
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      right: 5,
                                                    ),
                                                    child: Icon(
                                                      Icons.star_rounded,
                                                      size: 16,
                                                      color: isSelected
                                                          ? p.accentText
                                                          : RhodesPalette
                                                              .accentGold,
                                                    ),
                                                  ),
                                                Expanded(
                                                  child: Text(
                                                    g.subGroup,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 14,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: isSelected
                                                          ? p.accentText
                                                          : p.textPrimary,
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
                                                  Icon(
                                                    Icons.check_circle_rounded,
                                                    size: 17,
                                                    color: p.accentText,
                                                  ),
                                                ],
                                              ],
                                            ),
                                            const SizedBox(height: 7),

                                            // 第二行：V4.3.3 直观清晰度（蓝光琥珀金/普通青绿）+ 高码大包 + 单集/均集体积 + 活跃度
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 5,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                _MiniStatusBadge(
                                                  label: clarity.label,
                                                  bg: isRawDisc
                                                      ? const Color(0x28F97316)
                                                      : (clarity.isBluray
                                                          ? const Color(
                                                              0x2CF59E0B)
                                                          : (clarity.isEconomy
                                                              ? p.surfaceSubtle
                                                              : p.accentSoft)),
                                                  fg: isRawDisc
                                                      ? (p.isDark
                                                          ? const Color(
                                                              0xFFFDBA74)
                                                          : const Color(
                                                              0xFFC2410C))
                                                      : (clarity.isBluray
                                                          ? (p.isDark
                                                              ? const Color(
                                                                  0xFFFBBF24)
                                                              : const Color(
                                                                  0xFFB45309))
                                                          : (clarity.isEconomy
                                                              ? p.textMuted
                                                              : p.accentText)),
                                                ),
                                                if (isRawDisc)
                                                  _MiniStatusBadge(
                                                    label:
                                                        (!rep.isSimplified &&
                                                                !rep
                                                                    .isTraditional)
                                                            ? '极高码率 · 易卡顿 / 多为生肉'
                                                            : '极高码率 · 易卡顿',
                                                    bg: p.surfaceSubtle,
                                                    fg: p.textMuted,
                                                  ),
                                                if (missingActiveEp)
                                                  _MiniStatusBadge(
                                                    label:
                                                        '缺 EP.${_activeEp.toString().padLeft(2, '0')}',
                                                    bg: p.surfaceSubtle,
                                                    fg: p.textMuted,
                                                  ),
                                                if (isHighBitrate)
                                                  _MiniStatusBadge(
                                                    label: '高码大包',
                                                    bg: const Color(0x2CEF4444),
                                                    fg: p.isDark
                                                        ? const Color(
                                                            0xFFFCA5A5)
                                                        : const Color(
                                                            0xFFDC2626),
                                                  ),
                                                _MiniStatusBadge(
                                                  label: rep
                                                      .formatCompactVolume(
                                                    fallbackEpisodeCount:
                                                        epCount,
                                                  ),
                                                  bg: p.surfaceSubtle,
                                                  fg: rep.hasKnownSize
                                                      ? p.textSecondary
                                                      : p.textMuted,
                                                ),
                                                if (rep.seeders != null)
                                                  _MiniStatusBadge(
                                                    label: seed.label,
                                                    bg: isGoodSpeed
                                                        ? const Color(
                                                            0x2610B981)
                                                        : p.surfaceSubtle,
                                                    fg: isGoodSpeed
                                                        ? (p.isDark
                                                            ? const Color(
                                                                0xFF34D399)
                                                            : const Color(
                                                                0xFF059669))
                                                        : p.textMuted,
                                                  ),
                                                if (rep.hasDirectTorrentUrl)
                                                  _MiniStatusBadge(
                                                    label: '种子直链',
                                                    bg: const Color(0x2238BDF8),
                                                    fg: p.isDark
                                                        ? const Color(
                                                            0xFF7DD3FC)
                                                        : const Color(
                                                            0xFF0284C7),
                                                  ),
                                                if (hasFailedEp)
                                                  _MiniStatusBadge(
                                                    label: '本集超时',
                                                    bg: const Color(0x22EF4444),
                                                    fg: p.isDark
                                                        ? const Color(
                                                            0xFFFCA5A5)
                                                        : const Color(
                                                            0xFFDC2626),
                                                  )
                                                else if (g.isConfirmedDead)
                                                  _MiniStatusBadge(
                                                    label: '0 做种 · 死种',
                                                    bg: p.surfaceSubtle,
                                                    fg: p.textMuted,
                                                  )
                                                else if (!g.isVerifiedActive &&
                                                    !isRawDisc)
                                                  _MiniStatusBadge(
                                                    label: '待验证',
                                                    bg: p.surfaceSubtle,
                                                    fg: p.textMuted,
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
                    ),
                  ),
                );
              }).toList(),
            ),

          const SizedBox(height: 4),
          Divider(height: 1, color: p.divider),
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
                    color: p.textMuted,
                  ),
                  const SizedBox(width: 2),
                  Expanded(
                    child: Text(
                      _btDetailsExpanded
                          ? '收起具体磁力明细 (${displayed.length})'
                          : '展开具体磁力明细 (${displayed.length})',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    'InfoHash 已去重',
                    style: RhodesPalette.mono(
                      fontSize: 10.5,
                      color: p.textMuted,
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
                  child: Opacity(
                    opacity: c.isLowHealth && !isPlayingThis ? 0.58 : 1.0,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () async {
                        if (c.isRawDiscDumpFor(fallbackEpisodeCount: epCount)) {
                          final decision = await _showRawDiscActionDialog(
                            groupOrTitle: c.subGroup,
                            rawCandidate: c,
                          );
                          if (!mounted) return;
                          switch (decision.action) {
                            case _RawDiscAction.switchRecommended:
                              if (decision.recommendedGroup != null) {
                                await _selectFixedBtGroup(
                                  decision.recommendedGroup!.subGroup,
                                );
                              }
                              return;
                            case _RawDiscAction.copyMagnet:
                              await _copyBtMagnetToClipboard(c);
                              return;
                            case _RawDiscAction.launchDownloader:
                              await _launchExternalMagnetDownloader(c);
                              return;
                            case _RawDiscAction.cancel:
                              return;
                            case _RawDiscAction.forceStream:
                              widget.onShowToast(
                                '正在强行解析原盘 BDMV/STREAM 最大 .m2ts 正片...',
                              );
                              break;
                          }
                        }
                        await _playBtCandidate(
                          c,
                          targetEpisodeOverride:
                              c.isBatchPack ? _activeEp : c.episodeNumber,
                        );
                      },
                      child: Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: isPlayingThis ? p.accentSoft : p.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isPlayingThis ? p.accent : p.borderSubtle,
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
                                  _MiniStatusBadge(
                                    label: '播放中',
                                    bg: p.accent,
                                    fg: p.onAccent,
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
                                if (c.hasDirectTorrentUrl)
                                  const _TagChip('种子直链'),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              c.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                height: 1.35,
                                color: p.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              c.formatSizeAndBitrate(
                                fallbackEpisodeCount: epCount,
                              ),
                              style: RhodesPalette.mono(
                                fontSize: 10,
                                color: p.textMuted,
                              ),
                            ),
                          ],
                        ),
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
    final pal = AppThemePalette.of(context);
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
              color: _isDropHovering ? pal.accent : pal.borderSubtle,
              radius: 12,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 22),
              decoration: BoxDecoration(
                color: _isDropHovering ? pal.accentSoft : pal.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.drive_folder_upload_rounded,
                    size: 28,
                    color: _isDropHovering ? pal.accentText : pal.textMuted,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '拖放本地 MKV / MP4 / ASS',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '原画直出不转码 · 自动防归零续播',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: pal.textMuted,
                    ),
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: pal.accent,
                      foregroundColor: pal.onAccent,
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
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: pal.textSecondary,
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

  // ==================== 4. V4.3 THEME-ADAPTIVE BOTTOM EPISODES CARD ====================

  Widget _buildBottomEpisodesCard({required double width}) {
    final p = AppThemePalette.of(context);
    final work = widget.item.work;
    final rules = widget.controller.enabledKazumiRules;
    final safeRuleIdx =
        rules.isEmpty ? 0 : _selectedRuleIndex.clamp(0, rules.length - 1);
    final onlineChapters = (_sourceMode == PlayerSourceMode.online &&
            _onlineRoads.isNotEmpty)
        ? _onlineRoads[_selectedRoadIndex.clamp(0, _onlineRoads.length - 1)]
            .chapters
        : const <KazumiChapter>[];

    final int totalCount;
    final String routeHint;
    if (_sourceMode == PlayerSourceMode.online) {
      totalCount = onlineChapters.length;
      if (rules.isEmpty) {
        routeHint = width < 700
            ? '请先在下方导入或选择在线站点'
            : '请先在右侧导入或选择在线站点';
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

    return SizedBox(
      width: width,
      child: _PlayerSurfaceCard(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
        backgroundColor: p.surface,
        borderColor: p.borderSubtle,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        width: 4,
                        height: 15,
                        decoration: BoxDecoration(
                          color: p.accent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '选集',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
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
                            color: p.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            routeHint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: p.accentText,
                            ),
                          ),
                        ),
                      ),
                      if (_sourceMode == PlayerSourceMode.bt &&
                          widget.item.work.totalEpisodes > 1 &&
                          _activeTorrStreamInfo != null &&
                          _activeTorrStreamInfo!.videoFiles.length > 1) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x2410B981),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '合集秒切 (${_activeTorrStreamInfo!.videoFiles.length}集)',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: p.isDark
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFF059669),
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
                    color: p.textMuted,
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
    final p = AppThemePalette.of(context);
    if (onlineChapters.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        decoration: BoxDecoration(
          color: p.surfaceElevated,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: p.borderSubtle),
        ),
        child: Text(
          _isBusy
              ? '正在从在线站点拉取选集...'
              : '暂无可播选集，请在右侧切换其他站点、微调搜索词或切换至「BT」。',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            color: p.textMuted,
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
    final sourceGroups = MagnetSourceResolver.summarizeSourceGroups(
      categoryFiltered,
      priority: widget.controller.btSourcePriority,
      fallbackEpisodeCount: _computeBtEpisodeCount(),
    );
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
    final p = AppThemePalette.of(context);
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
                  activeTrackColor: p.accent,
                  secondaryActiveTrackColor:
                      Colors.white.withValues(alpha: 0.42),
                  inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
                  thumbColor: p.accent,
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
    this.radius = 16,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? borderColor;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor ?? p.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: borderColor ?? p.borderSubtle,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: p.shadowColor.withValues(alpha: p.isDark ? 0.28 : 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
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
    final p = AppThemePalette.of(context);
    final textWidget = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: RhodesPalette.mono(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: active ? p.onAccent : p.textPrimary,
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
            color: active ? p.accent : p.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active ? p.accent : p.borderSubtle,
            ),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: p.accent.withValues(alpha: 0.28),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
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
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            color: active ? p.accent : Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active ? p.accent : Colors.white.withValues(alpha: 0.14),
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? p.onAccent : Colors.white,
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
    final p = AppThemePalette.of(context);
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
                  ? p.accent.withValues(alpha: 0.28)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6.5),
            ),
            child: Text(
              label,
              style: RhodesPalette.mono(
                fontSize: 10.5,
                fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
                color: highlighted
                    ? p.accent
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
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: highlight ? p.accentSoft : p.surfaceElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: highlight ? p.accent.withValues(alpha: 0.55) : p.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13,
                color: highlight ? p.accentText : p.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: highlight ? p.accentText : p.textPrimary,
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
    final p = AppThemePalette.of(context);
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
            color: active ? p.accent : p.surfaceElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? p.accent : p.borderSubtle,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: compact ? 10.5 : 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? p.onAccent : p.textSecondary,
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
    final p = AppThemePalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: highlight ? p.accent : p.surfaceSubtle,
        borderRadius: BorderRadius.circular(4),
        border: highlight ? null : Border.all(color: p.borderSubtle),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: highlight ? p.onAccent : p.textSecondary,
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
    final p = AppThemePalette.of(context);
    final bg = _hovered
        ? (widget.isClose
            ? const Color(0xFFE11D48)
            : p.textPrimary.withValues(alpha: 0.10))
        : Colors.transparent;
    final fg = _hovered && widget.isClose ? Colors.white : p.textSecondary;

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
