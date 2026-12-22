import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'app/app_controller.dart';
import 'app/rhodes_theme.dart';
import 'core/diagnostics/v32_e2e_runner.dart';
import 'presentation/shell/main_shell.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  String? e2eLogPath;
  final idx = args.indexOf('--self-test-e2e');
  if (idx >= 0 && idx + 1 < args.length) {
    e2eLogPath = args[idx + 1];
  }
  runApp(_BootstrapApp(e2eLogPath: e2eLogPath));
}

class _BootstrapApp extends StatefulWidget {
  const _BootstrapApp({this.e2eLogPath});

  final String? e2eLogPath;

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
    // 首帧后立即隐藏 Windows 原生黑色标题栏，实现真正一体化无边框罗德岛窗口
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
        win.title = '私人高清动漫终端 · Rhodes Island Terminal';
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

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '私人高清动漫终端',
      debugShowCheckedModeBanner: false,
      theme: RhodesPalette.buildLightTheme(),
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
          : _controller == null
              ? const Scaffold(
                  backgroundColor: RhodesPalette.bgCanvas,
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(
                          color: RhodesPalette.accentCyan,
                        ),
                        SizedBox(height: 16),
                        Text(
                          'RHODES TERMINAL // SYNCING ANIME CATALOG...',
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 12,
                            letterSpacing: 2,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : widget.e2eLogPath != null
                  ? V32LiveE2eScreen(
                      controller: _controller!,
                      logFilePath: widget.e2eLogPath!,
                    )
                  : MainShell(controller: _controller!),
    );
  }
}
