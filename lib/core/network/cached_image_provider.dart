import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../cache/temp_cache_manager.dart';
import '../network/proxy_http_client.dart';

class ValidatedImageResult {
  final File file;
  final int width;
  final int height;

  const ValidatedImageResult({
    required this.file,
    required this.width,
    required this.height,
  });

  double get aspectRatio => height > 0 ? width / height : 0.0;

  /// V2.1 严格高清 16:9 横图标准：实际宽高比 >= 1.5 且 宽度 >= 1280px
  bool get isQualifiedHdLandscape => width >= 1280 && aspectRatio >= 1.5;
}

/// 统一缓存下载 + 像素尺寸校验工具（支持网络图缓存与本地自定义壁纸文件）
class RhodesImageLoader {
  static final Map<String, Future<File?>> _inFlight = {};
  static final Map<String, ValidatedImageResult> _dimCache = {};

  /// 下载并缓存网络图片（或直接读取本地文件），并解码校验实际像素宽高
  static Future<ValidatedImageResult?> fetchAndValidate(
    String urlOrLocalPath,
    TempCacheManager cacheManager,
  ) async {
    final trimmed = urlOrLocalPath.trim();
    if (trimmed.isEmpty) return null;
    if (_dimCache.containsKey(trimmed)) return _dimCache[trimmed];

    File? targetFile;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final hash = md5.convert(utf8.encode(trimmed)).toString();
      final cached =
          File(p.join(cacheManager.thumbCacheDir.path, '$hash.img'));
      if (cached.existsSync() && cached.lengthSync() > 128) {
        targetFile = cached;
      } else {
        targetFile = await (_inFlight[trimmed] ??=
            _downloadToFile(trimmed, cached, cacheManager)
                .whenComplete(() => _inFlight.remove(trimmed)));
      }
    } else {
      final local = File(trimmed);
      if (local.existsSync()) {
        targetFile = local;
      }
    }

    if (targetFile == null || !targetFile.existsSync()) return null;
    try {
      final bytes = await targetFile.readAsBytes();
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final desc = await ui.ImageDescriptor.encoded(buffer);
      final res = ValidatedImageResult(
        file: targetFile,
        width: desc.width,
        height: desc.height,
      );
      desc.dispose();
      buffer.dispose();
      _dimCache[trimmed] = res;
      return res;
    } catch (_) {
      return null;
    }
  }

  static Future<File?> _downloadToFile(
    String url,
    File target,
    TempCacheManager cacheManager,
  ) async {
    final client = ProxyHttpClient.createClient(
      connectionTimeout: const Duration(seconds: 12),
    );
    try {
      await cacheManager.ensureSubDirs();
      final resp = await client
          .get(
            Uri.parse(url),
            headers: const {'User-Agent': 'PrivateAnimeTerminal/2.1'},
          )
          .timeout(const Duration(seconds: 16));
      if (resp.statusCode != 200 || resp.bodyBytes.length < 128) return null;
      await target.writeAsBytes(resp.bodyBytes, flush: true);
      return target;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }
}

/// 纳入本地受控缓存管理器的代理感知高清图片组件（同时支持网络 URL 与本地壁纸路径）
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
    final res = await RhodesImageLoader.fetchAndValidate(
      widget.url,
      widget.cacheManager,
    );
    if (!mounted) return;
    if (res != null && res.file.existsSync()) {
      setState(() => _localFile = res.file);
    } else {
      setState(() => _failed = true);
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
