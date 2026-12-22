import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'app/app_controller.dart';
import 'app/rhodes_theme.dart';
import 'presentation/shell/main_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final controller = await AppController.bootstrap();

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    try {
      final win = WindowManager.instance.getCurrent();
      if (win != null) {
        win.title = '私人高清动漫终端 · Rhodes Island Terminal';
        win.minimumSize = const Size(960, 640).toNative();
        win.backgroundColor = RhodesPalette.bgCanvas.toNative();
      }
    } catch (_) {}
  }

  runApp(PrivateAnimeApp(controller: controller));
}

class PrivateAnimeApp extends StatefulWidget {
  const PrivateAnimeApp({super.key, required this.controller});

  final AppController controller;

  @override
  State<PrivateAnimeApp> createState() => _PrivateAnimeAppState();
}

class _PrivateAnimeAppState extends State<PrivateAnimeApp> {
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        await widget.controller.shutdownCleanly();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '私人高清动漫终端',
      debugShowCheckedModeBanner: false,
      theme: RhodesPalette.buildLightTheme(),
      home: MainShell(controller: widget.controller),
    );
  }
}
