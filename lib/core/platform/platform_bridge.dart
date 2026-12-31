import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

/// 跨平台桥接与响应式断点工具（V4.5 Windows 桌面 + Android 手机统一抽象）
abstract final class PlatformBridge {
  static const MethodChannel _channel =
      MethodChannel('dev.private.anime/platform');

  static bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  static bool get isMobile => Platform.isAndroid || Platform.isIOS;

  /// 判断当前窗口/屏幕是否进入手机紧凑布局断点
  /// - 移动端竖屏或任意窄窗（< 760px）均采用紧凑触控布局，同时允许在桌面缩窗预览移动端体验
  static bool isCompactLayout(BuildContext context) {
    return MediaQuery.sizeOf(context).width < 760.0;
  }

  /// 判断是否处于手机横屏沉浸态（宽大于高且短边 < 600px）
  static bool isMobileLandscape(BuildContext context) {
    final sz = MediaQuery.sizeOf(context);
    return isMobile && sz.width > sz.height && sz.shortestSide < 600.0;
  }

  /// Android 获取 `applicationInfo.nativeLibraryDir`（用于运行合规打包的 libtorrserver.so）
  static Future<String?> getAndroidNativeLibraryDir() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<String>('getNativeLibraryDir');
      if (res != null && res.trim().isNotEmpty) return res.trim();
    } catch (_) {}
    return null;
  }

  /// Android 播放视频时保持屏幕常亮，退出/暂停时释放
  static Future<void> setKeepScreenOn(bool enable) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('setKeepScreenOn', {'enable': enable});
    } catch (_) {}
  }

  /// 手机端进入全屏横屏沉浸模式（隐藏状态栏/导航栏 + 锁定横屏）
  static Future<void> enterMobileFullscreen() async {
    if (!isMobile) return;
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await setKeepScreenOn(true);
    } catch (_) {}
  }

  /// 手机端退出全屏并恢复系统栏与竖屏默认方向
  static Future<void> exitMobileFullscreen() async {
    if (!isMobile) return;
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } catch (_) {}
  }

  /// 恢复手机端正常竖屏方向（离开播放页时调用，避免卡在横屏）
  static Future<void> restoreMobilePortraitDefaults() async {
    if (!isMobile) return;
    try {
      await setKeepScreenOn(false);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
      // 稍后重新放开自由旋转支持，但当下立即回到竖屏
      Future<void>.delayed(const Duration(milliseconds: 350), () async {
        try {
          await SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.portraitUp,
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
        } catch (_) {}
      });
    } catch (_) {}
  }

  /// 跨平台打开外部链接（支持 https / http / magnet: 协议）
  static Future<bool> openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return false;
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (ok) return true;
    } catch (_) {}
    if (Platform.isWindows) {
      try {
        if (uri.scheme == 'magnet') {
          await Process.run('rundll32', ['url.dll,FileProtocolHandler', rawUrl]);
        } else {
          await Process.run('cmd', ['/c', 'start', '', rawUrl]);
        }
        return true;
      } catch (_) {}
    } else if (Platform.isMacOS) {
      try {
        await Process.run('open', [rawUrl]);
        return true;
      } catch (_) {}
    } else if (Platform.isLinux) {
      try {
        await Process.run('xdg-open', [rawUrl]);
        return true;
      } catch (_) {}
    }
    return false;
  }
}

/// 跨平台安全拖动区域：桌面端包装 `DragToMoveArea`，移动端/Web 直接透传子组件避免触发 window_manager 异常
class AppDragToMoveArea extends StatelessWidget {
  const AppDragToMoveArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!PlatformBridge.isDesktop) return child;
    return DragToMoveArea(child: child);
  }
}
