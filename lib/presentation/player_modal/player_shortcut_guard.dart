import 'package:material_ui/material_ui.dart';

/// V4.0 播放器键盘快捷键焦点守卫：
/// 当焦点位于任何 TextField / EditableText 内时禁用全部播放器快捷键，避免打字误触快进、暂停或截图。
class PlayerShortcutGuard {
  /// 检测当前 Flutter 焦点树是否处于文本输入态
  static bool isTextInputFocused() {
    final focus = FocusManager.instance.primaryFocus;
    final ctx = focus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// 纯函数判定：是否允许分发播放器快捷键（便于单元测试直接覆盖）
  static bool shouldHandleShortcut({
    required bool isEditableTextFocused,
    bool isModalDialogOpen = false,
  }) {
    if (isEditableTextFocused || isModalDialogOpen) return false;
    return true;
  }
}
