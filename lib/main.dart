import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'app/app_controller.dart';
import 'app/rhodes_theme.dart';
import 'core/kazumi/webview_sniffer.dart';
import 'presentation/shell/main_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // 收敛解码位图缓存上限（最多 180 张 / 48 MB），确保长时间浏览海量封面依然轻巧省内存
  PaintingBinding.instance.imageCache
    ..maximumSize = 180
    ..maximumSizeBytes = 48 << 20;

  runApp(const _BootstrapApp());
}

class _BootstrapApp extends StatefulWidget {
  const _BootstrapApp();

  @override
  State<_BootstrapApp> createState() => _BootstrapAppState();
}

class _BootstrapAppState extends State<_BootstrapApp> {
  AppController? _controller;
  Object? _error;
  AppLifecycleListener? _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _configureFramelessWindow();
    });

    try {
      final ctrl = await AppController.bootstrap();
      if (!mounted) return;
      _lifecycleListener = AppLifecycleListener(
        onExitRequested: () async {
          await ctrl.shutdownCleanly();
          return AppExitResponse.exit;
        },
      );
      setState(() => _controller = ctrl);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _configureFramelessWindow();
      });
    } catch (e, st) {
      debugPrint('Bootstrap error: $e\n$st');
      if (mounted) setState(() => _error = e);
    }
  }

  void _configureFramelessWindow() {
    if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    try {
      final win = WindowManager.instance.getCurrent();
      if (win != null) {
        win.title = 'ArkACG · 私人高清动漫终端';
        win.titleBarStyle = TitleBarStyle.hidden;
        win.isWindowControlButtonsVisible = false;
        win.minimumSize = const Size(980, 640).toNative();
        win.backgroundColor = RhodesPalette.bgCanvas.toNative();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    super.dispose();
  }

  void _syncWindowBackground(AppThemeConfig config) {
    if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    try {
      final win = WindowManager.instance.getCurrent();
      if (win != null) {
        final p = AppThemePalette.fromConfig(config);
        win.backgroundColor = p.canvasBg.toNative();
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    if (ctrl == null) {
      return MaterialApp(
        title: 'ArkACG',
        debugShowCheckedModeBanner: false,
        theme: RhodesPalette.buildLightTheme(),
        builder: (_, child) => HiddenWebViewOverlayHost(
          child: child ?? const SizedBox.shrink(),
        ),
        home: _error != null
            ? Scaffold(
                backgroundColor: RhodesPalette.bgCanvas,
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      '初始化失败：$_error',
                      style: const TextStyle(color: RhodesPalette.textMain),
                    ),
                  ),
                ),
              )
            : _buildSplashScreen(),
      );
    }

    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final themeCfg = ctrl.themeConfig;
        _syncWindowBackground(themeCfg);
        return MaterialApp(
          title: 'ArkACG',
          debugShowCheckedModeBanner: false,
          theme: RhodesPalette.buildTheme(themeCfg),
          builder: (_, child) => HiddenWebViewOverlayHost(
            child: child ?? const SizedBox.shrink(),
          ),
          home: MainShell(
            key: const ValueKey('shell'),
            controller: ctrl,
          ),
        );
      },
    );
  }

  Widget _buildSplashScreen() {
    return Scaffold(
      key: const ValueKey('splash'),
      backgroundColor: RhodesPalette.bgCanvas,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
                              height: 68,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(18),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x2818C8C4),
                                    blurRadius: 24,
                                    offset: Offset(0, 8),
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(18),
                                child: Image.asset(
                                  'assets/icons/app_icon.png',
                                  width: 68,
                                  height: 68,
                                  cacheWidth: 136,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                            const SizedBox(height: 18),
                            const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                                color: RhodesPalette.accentCyan,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              'ARKACG // INITIALIZING HD TERMINAL',
                              style: RhodesPalette.mono(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 1.8,
                                color: RhodesPalette.textMuted,
                              ),
                            ),
          ],
        ),
      ),
    );
  }
}
