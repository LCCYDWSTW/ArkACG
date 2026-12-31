import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// V4.1.2 播放器 HUD 播控条显示/隐藏状态机（小屏与纯黑全屏共用）：
/// 1. 4.0px 真实位移阈值过滤假 Hover，杜绝组件重建或微抖动无限重置倒计时；
/// 2. 进出全屏瞬间强制复位 `isHoveringControls = false` 并立即启动 1.8 秒自动隐藏倒计时；
/// 3. 鼠标离开视频画布后 180ms 内快速收起；
/// 4. 全屏模式下隐藏 HUD 时同步隐藏顶部/底部悬浮条与鼠标光标。
class PlayerHudController extends ChangeNotifier {
  PlayerHudController({
    this.autoHideDelay = const Duration(milliseconds: 1800),
    this.exitHideDelay = const Duration(milliseconds: 180),
    this.pointerMoveThresholdPx = 4.0,
  });

  final Duration autoHideDelay;
  final Duration exitHideDelay;
  final double pointerMoveThresholdPx;

  bool _hudVisible = true;
  bool _isRealMedia = false;
  bool _isPlaying = false;
  bool _isFullscreen = false;
  bool _isSubtitlePopoverOpen = false;
  bool _isHoveringControls = false;
  bool _isScrubbing = false;
  Offset? _lastPointerPos;

  Timer? _autoHideTimer;
  Timer? _exitHideTimer;
  bool _disposed = false;

  bool get isRealMedia => _isRealMedia;
  bool get isPlaying => _isPlaying;
  bool get isFullscreen => _isFullscreen;
  bool get isSubtitlePopoverOpen => _isSubtitlePopoverOpen;
  bool get isHoveringControls => _isHoveringControls;
  bool get isScrubbing => _isScrubbing;
  Offset? get lastPointerPosition => _lastPointerPos;

  /// 当前是否应当显示播控条与悬浮 HUD
  bool get effectiveHudVisible =>
      !_isRealMedia ||
      !_isPlaying ||
      _isSubtitlePopoverOpen ||
      _isScrubbing ||
      _hudVisible;

  /// 全屏模式下隐藏 HUD 时同步隐藏鼠标指针
  bool get shouldHideCursor => _isFullscreen && !effectiveHudVisible;

  bool get _canAutoHide =>
      _isRealMedia &&
      _isPlaying &&
      !_isSubtitlePopoverOpen &&
      !_isScrubbing;

  void _cancelTimers() {
    _autoHideTimer?.cancel();
    _autoHideTimer = null;
    _exitHideTimer?.cancel();
    _exitHideTimer = null;
  }

  void _scheduleAutoHide() {
    _cancelTimers();
    if (!_canAutoHide) return;
    _autoHideTimer = Timer(autoHideDelay, () {
      if (_disposed || !_canAutoHide) return;
      _isHoveringControls = false;
      if (_hudVisible) {
        _hudVisible = false;
        notifyListeners();
      }
    });
  }

  void _wakeAndSchedule() {
    final wasVisible = effectiveHudVisible;
    _hudVisible = true;
    _scheduleAutoHide();
    if (!wasVisible && !_disposed) {
      notifyListeners();
    }
  }

  /// 手机/平板触屏单击视频画布：播放中点击在显示/隐藏播控条间切换，唤起后自动开始隐藏倒计时
  void toggleTouchVisibility() {
    if (!_canAutoHide) {
      _wakeAndSchedule();
      return;
    }
    if (_hudVisible) {
      _cancelTimers();
      _isHoveringControls = false;
      _hudVisible = false;
      if (!_disposed) notifyListeners();
    } else {
      _wakeAndSchedule();
    }
  }

  /// 同步真实播放介质与播放/暂停状态；开始或恢复播放时立刻启动 1.8 秒自动隐藏计时
  void updatePlaybackState({
    bool? isRealMedia,
    bool? isPlaying,
  }) {
    final prevReal = _isRealMedia;
    final prevPlaying = _isPlaying;
    final prevEffective = effectiveHudVisible;

    if (isRealMedia != null) _isRealMedia = isRealMedia;
    if (isPlaying != null) _isPlaying = isPlaying;

    if (!_isRealMedia || !_isPlaying) {
      _cancelTimers();
      _hudVisible = true;
    } else if (!prevReal || !prevPlaying) {
      // 刚起播或从暂停恢复播放：立即启动 1.8 秒自动隐藏计时
      _isHoveringControls = false;
      _hudVisible = true;
      _scheduleAutoHide();
    }

    if ((prevEffective != effectiveHudVisible ||
            prevReal != _isRealMedia ||
            prevPlaying != _isPlaying) &&
        !_disposed) {
      notifyListeners();
    }
  }

  /// 进入或退出全屏瞬间：强制复位控制条悬停态并立刻开启 1.8 秒自动隐藏倒计时
  void onFullscreenChanged(bool fullscreen) {
    _isFullscreen = fullscreen;
    _isHoveringControls = false;
    _isSubtitlePopoverOpen = false;
    _lastPointerPos = null;
    _hudVisible = true;
    if (_canAutoHide) {
      _scheduleAutoHide();
    } else {
      _cancelTimers();
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 字幕浮层开关：打开期间暂停隐藏，关闭后立即开启 1.8 秒自动隐藏
  void setSubtitlePopoverOpen(bool open) {
    if (_isSubtitlePopoverOpen == open) return;
    _isSubtitlePopoverOpen = open;
    if (open) {
      _cancelTimers();
      _hudVisible = true;
    } else if (_canAutoHide) {
      _hudVisible = true;
      _scheduleAutoHide();
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 拖拽进度条期间暂停隐藏，松手后恢复 1.8 秒自动隐藏
  void setScrubbing(bool scrubbing) {
    if (_isScrubbing == scrubbing) return;
    _isScrubbing = scrubbing;
    if (scrubbing) {
      _cancelTimers();
      _hudVisible = true;
    } else if (_canAutoHide) {
      _hudVisible = true;
      _scheduleAutoHide();
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 主动交互唤醒（点击画面、调节音量、倍速、快进等）
  void wakeFromInteraction() {
    _wakeAndSchedule();
  }

  /// 视频画布指针移动：严格校验真实位移 > 4.0px，彻底免疫组件重建导致的假 Hover
  bool handlePointerHover(Offset position, {bool onControls = false}) {
    if (_lastPointerPos != null &&
        (position - _lastPointerPos!).distance <= pointerMoveThresholdPx) {
      return false;
    }
    _lastPointerPos = position;
    _isHoveringControls = onControls;
    _wakeAndSchedule();
    return true;
  }

  /// 鼠标离开控制条区域
  void onControlsPointerExit() {
    _isHoveringControls = false;
    if (_canAutoHide && _autoHideTimer == null) {
      _scheduleAutoHide();
    }
  }

  /// 鼠标移出整个视频画布后 180ms 内收起播控条
  void onViewportPointerExit() {
    _isHoveringControls = false;
    _lastPointerPos = null;
    _cancelTimers();
    if (!_canAutoHide) return;
    _exitHideTimer = Timer(exitHideDelay, () {
      if (_disposed || !_canAutoHide) return;
      if (_hudVisible) {
        _hudVisible = false;
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimers();
    super.dispose();
  }
}
