import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';

/// 纳入本地受控缓存管理器的代理感知高清图片组件：
/// - 首次加载走统一 ProxyHttpClient 下载并落盘至 TempCacheManager.thumbCacheDir
/// - 二次打开直接读本地文件秒出，无网时自动展示缓存图，零白屏
class RhodesCachedImage extends StatefulWidget {
  const RhodesCachedImage({
    super.key,
    required this.url,
    required this.cacheManager,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallbackColor = const Color(0xFF151E2E),
  });

  final String url;
  final TempCacheManager cacheManager;
  final BoxFit fit;
  final Alignment alignment;
  final Color fallbackColor;

  @override
  State<RhodesCachedImage> createState() => _RhodesCachedImageState();
}

class _RhodesCachedImageState extends State<RhodesCachedImage> {
  static final Map<String, Future<File?>> _inFlight = {};
  File? _localFile;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant RhodesCachedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _localFile = null;
      _failed = false;
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final url = widget.url.trim();
    if (url.isEmpty || !url.startsWith('http')) {
      if (mounted) setState(() => _failed = true);
      return;
    }

    final hash = md5.convert(utf8.encode(url)).toString();
    final targetFile =
        File(p.join(widget.cacheManager.thumbCacheDir.path, '$hash.img'));

    if (targetFile.existsSync() && targetFile.lengthSync() > 128) {
      if (mounted) setState(() => _localFile = targetFile);
      return;
    }

    final file = await (_inFlight[url] ??= _downloadToFile(url, targetFile)
        .whenComplete(() => _inFlight.remove(url)));

    if (!mounted) return;
    if (file != null && file.existsSync()) {
      setState(() => _localFile = file);
    } else {
      setState(() => _failed = true);
    }
  }

  Future<File?> _downloadToFile(String url, File target) async {
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 10),
    );
    try {
      await widget.cacheManager.ensureSubDirs();
      final resp = await client
          .get(
            Uri.parse(url),
            headers: const {'User-Agent': 'PrivateAnimeTerminal/2.0'},
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200 || resp.bodyBytes.length < 128) return null;
      await target.writeAsBytes(resp.bodyBytes, flush: true);
      return target;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_localFile != null) {
      return Image.file(
        _localFile!,
        fit: widget.fit,
        alignment: widget.alignment,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => ColoredBox(color: widget.fallbackColor),
      );
    }
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: _failed
              ? [const Color(0xFF1A2333), const Color(0xFF0F172A)]
              : [const Color(0xFF1F2B3E), const Color(0xFF121A28)],
        ),
      ),
    );
  }
}
