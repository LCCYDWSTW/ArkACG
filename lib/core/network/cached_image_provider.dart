import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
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

/// 统一缓存下载 + 魔法字节校验 + 并发队列 + 失效通知工具（支持网络图缓存与本地自定义壁纸文件）
class RhodesImageLoader {
  static const int _maxConcurrentDownloads = 6;
  static const int _maxFileCacheEntries = 360;
  static const int _maxDimCacheEntries = 180;
  static const String _browserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static final Map<String, Future<File?>> _inFlight = {};
  static final LinkedHashMap<String, File> _fileCache =
      LinkedHashMap<String, File>();
  static final LinkedHashMap<String, ValidatedImageResult> _dimCache =
      LinkedHashMap<String, ValidatedImageResult>();

  static void _putFileCache(String key, File file) {
    _fileCache.remove(key);
    _fileCache[key] = file;
    while (_fileCache.length > _maxFileCacheEntries) {
      _fileCache.remove(_fileCache.keys.first);
    }
  }

  static void _putDimCache(String key, ValidatedImageResult value) {
    _dimCache.remove(key);
    _dimCache[key] = value;
    while (_dimCache.length > _maxDimCacheEntries) {
      _dimCache.remove(_dimCache.keys.first);
    }
  }

  static final Queue<Completer<void>> _waitQueue = Queue<Completer<void>>();
  static int _activeDownloads = 0;

  /// 当缓存被手动/统一清理时递增，通知所有已挂载的 [RhodesCachedImage] 自动重新解析加载
  static final ValueNotifier<int> cacheRevision = ValueNotifier<int>(0);

  /// 清理内存缓存与 Flutter 图片缓存并通知所有已挂载封面组件自动重拉
  static void invalidateMemoryCache() {
    _dimCache.clear();
    _fileCache.clear();
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
    cacheRevision.value = cacheRevision.value + 1;
  }

  /// 规范化图片 URL：将 http://lain.bgm.tv/ 等自动升级为 HTTPS，减少 301 重定向与失败
  static String normalizeImageUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('//')) {
      return 'https:$trimmed';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.scheme == 'http') {
      final host = uri.host.toLowerCase();
      if (host == 'lain.bgm.tv' ||
          host.endsWith('.bgm.tv') ||
          host == 'bgm.tv' ||
          host.endsWith('.anilist.co') ||
          host == 'anilist.co') {
        return uri.replace(scheme: 'https').toString();
      }
    }
    return trimmed;
  }

  /// 构造适合图片 CDN 的请求头（含浏览器 UA、Accept 与 Bangumi Referer）
  static Map<String, String> buildRequestHeaders(String url) {
    final headers = <String, String>{
      'User-Agent': _browserUserAgent,
      'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
    };
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.contains('bgm.tv')) {
      headers['Referer'] = 'https://bgm.tv/';
    }
    return headers;
  }

  /// 校验图片字节头（JPEG / PNG / WebP / GIF），防止将 HTML 错误页或截断数据写入缓存
  static bool hasValidImageMagicBytes(Uint8List bytes) {
    if (bytes.length < 12) return false;
    // JPEG: FF D8 FF
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true;
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // WebP: RIFF....WEBP
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // GIF: GIF8
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true;
    }
    return false;
  }

  static Future<bool> _hasValidFileHeader(File file) async {
    try {
      if (!file.existsSync()) return false;
      final len = file.lengthSync();
      if (len < 128) return false;
      final raf = await file.open(mode: FileMode.read);
      try {
        final head = await raf.read(12);
        return hasValidImageMagicBytes(head);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  /// 解析并缓存图片文件（不运行 ui.ImageDescriptor 解码，避免 UI 线程阻塞与误杀）
  static Future<File?> resolveImageFile(
    String urlOrLocalPath,
    TempCacheManager cacheManager, {
    bool forceRefresh = false,
  }) async {
    final normalized = normalizeImageUrl(urlOrLocalPath);
    if (normalized.isEmpty) return null;

    if (!forceRefresh) {
      final memFile = _fileCache[normalized];
      if (memFile != null && memFile.existsSync()) {
        try {
          if (memFile.lengthSync() > 128) {
            return memFile;
          }
        } catch (_) {}
      }
      _fileCache.remove(normalized);
    }

    File? targetFile;
    if (normalized.startsWith('http://') || normalized.startsWith('https://')) {
      final hash = md5.convert(utf8.encode(normalized)).toString();
      final cached =
          File(p.join(cacheManager.thumbCacheDir.path, '$hash.img'));

      if (forceRefresh && cached.existsSync()) {
        try {
          await cached.delete();
        } catch (_) {}
      }

      if (!forceRefresh && cached.existsSync()) {
        final valid = await _hasValidFileHeader(cached);
        if (valid) {
          _putFileCache(normalized, cached);
          return cached;
        }
        try {
          await cached.delete();
        } catch (_) {}
      }

      targetFile = await (_inFlight[normalized] ??=
          _downloadWithQueue(normalized, cached, cacheManager).whenComplete(() {
        _inFlight.remove(normalized);
      }));
    } else {
      final local = File(normalized);
      if (local.existsSync()) {
        targetFile = local;
      }
    }

    if (targetFile != null && targetFile.existsSync()) {
      _putFileCache(normalized, targetFile);
      return targetFile;
    }
    return null;
  }

  /// 删除指定 URL 对应的本地缓存文件与内存记录（用于损坏自愈）
  static Future<void> evictUrl(
    String urlOrLocalPath,
    TempCacheManager cacheManager,
  ) async {
    final normalized = normalizeImageUrl(urlOrLocalPath);
    if (normalized.isEmpty) return;
    _fileCache.remove(normalized);
    _dimCache.remove(normalized);
    if (normalized.startsWith('http://') || normalized.startsWith('https://')) {
      final hash = md5.convert(utf8.encode(normalized)).toString();
      final cached =
          File(p.join(cacheManager.thumbCacheDir.path, '$hash.img'));
      try {
        if (cached.existsSync()) {
          await cached.delete();
        }
      } catch (_) {}
    }
  }

  /// 下载并缓存网络图片（或直接读取本地文件），并解码校验实际像素宽高
  static Future<ValidatedImageResult?> fetchAndValidate(
    String urlOrLocalPath,
    TempCacheManager cacheManager,
  ) async {
    final normalized = normalizeImageUrl(urlOrLocalPath);
    if (normalized.isEmpty) return null;

    final cached = _dimCache[normalized];
    if (cached != null) {
      if (cached.file.existsSync()) {
        return cached;
      }
      _dimCache.remove(normalized);
    }

    final targetFile = await resolveImageFile(normalized, cacheManager);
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
      _putDimCache(normalized, res);
      return res;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _acquireSlot() async {
    if (_activeDownloads < _maxConcurrentDownloads) {
      _activeDownloads++;
      return;
    }
    final completer = Completer<void>();
    _waitQueue.add(completer);
    await completer.future;
  }

  static void _releaseSlot() {
    if (_waitQueue.isNotEmpty) {
      final next = _waitQueue.removeFirst();
      next.complete();
    } else if (_activeDownloads > 0) {
      _activeDownloads--;
    }
  }

  static Future<File?> _downloadWithQueue(
    String url,
    File target,
    TempCacheManager cacheManager,
  ) async {
    await _acquireSlot();
    try {
      return await _downloadToFileWithRetry(url, target, cacheManager);
    } finally {
      _releaseSlot();
    }
  }

  static Future<File?> _downloadToFileWithRetry(
    String url,
    File target,
    TempCacheManager cacheManager,
  ) async {
    const backoffs = [
      Duration(milliseconds: 400),
      Duration(milliseconds: 1200),
    ];
    final headers = buildRequestHeaders(url);

    for (int attempt = 0; attempt <= backoffs.length; attempt++) {
      File? partFile;
      try {
        await cacheManager.ensureSubDirs();
        final resp = await ProxyHttpClient.getWithRetry(
          Uri.parse(url),
          headers: headers,
          timeout: const Duration(seconds: 14),
        );
        if (resp.statusCode == 200 &&
            resp.bodyBytes.length >= 128 &&
            hasValidImageMagicBytes(resp.bodyBytes)) {
          partFile = File(
            '${target.path}.part.${DateTime.now().microsecondsSinceEpoch}',
          );
          await partFile.writeAsBytes(resp.bodyBytes, flush: true);
          if (target.existsSync()) {
            try {
              await target.delete();
            } catch (_) {}
          }
          final renamed = await partFile.rename(target.path);
          return renamed;
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[RhodesImageLoader] download error ($url): $e\n$st');
        }
        if (partFile != null && partFile.existsSync()) {
          try {
            await partFile.delete();
          } catch (_) {}
        }
      }

      if (attempt < backoffs.length) {
        await Future<void>.delayed(backoffs[attempt]);
      }
    }
    return null;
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
    this.width,
    this.height,
    this.fallbackColor = const Color(0xFF151E2E),
    this.cacheWidth,
  });

  final String url;
  final TempCacheManager cacheManager;
  final BoxFit fit;
  final Alignment alignment;
  final double? width;
  final double? height;
  final Color fallbackColor;
  final int? cacheWidth;

  @override
  State<RhodesCachedImage> createState() => _RhodesCachedImageState();
}

class _RhodesCachedImageState extends State<RhodesCachedImage> {
  File? _localFile;
  bool _failed = false;
  bool _useNetworkFallback = false;
  int _retryCount = 0;
  int _resolveToken = 0;

  @override
  void initState() {
    super.initState();
    RhodesImageLoader.cacheRevision.addListener(_onCacheInvalidated);
    _resolve();
  }

  @override
  void didUpdateWidget(covariant RhodesCachedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _localFile = null;
      _failed = false;
      _useNetworkFallback = false;
      _retryCount = 0;
      _resolve();
    }
  }

  @override
  void dispose() {
    RhodesImageLoader.cacheRevision.removeListener(_onCacheInvalidated);
    super.dispose();
  }

  void _onCacheInvalidated() {
    if (!mounted) return;
    _localFile = null;
    _failed = false;
    _useNetworkFallback = false;
    _retryCount = 0;
    _resolve();
  }

  Future<void> _resolve({bool forceRefresh = false}) async {
    final token = ++_resolveToken;
    final file = await RhodesImageLoader.resolveImageFile(
      widget.url,
      widget.cacheManager,
      forceRefresh: forceRefresh,
    );
    if (!mounted || token != _resolveToken) return;
    if (file != null && file.existsSync()) {
      setState(() {
        _localFile = file;
        _failed = false;
        _useNetworkFallback = false;
      });
    } else {
      final normalized = RhodesImageLoader.normalizeImageUrl(widget.url);
      if (normalized.startsWith('http://') ||
          normalized.startsWith('https://')) {
        setState(() {
          _localFile = null;
          _useNetworkFallback = true;
          _failed = false;
        });
      } else {
        setState(() {
          _localFile = null;
          _useNetworkFallback = false;
          _failed = true;
        });
      }
    }
  }

  void _handleFileDecodeError() {
    final normalized = RhodesImageLoader.normalizeImageUrl(widget.url);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (_retryCount < 1) {
        _retryCount++;
        await RhodesImageLoader.evictUrl(normalized, widget.cacheManager);
        if (!mounted) return;
        await _resolve(forceRefresh: true);
      } else if (normalized.startsWith('http://') ||
          normalized.startsWith('https://')) {
        setState(() {
          _localFile = null;
          _useNetworkFallback = true;
          _failed = false;
        });
      } else {
        setState(() {
          _localFile = null;
          _failed = true;
        });
      }
    });
  }

  Widget _buildPlaceholder() {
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

  /// V4.1.1：仅对有明确有限小尺寸的小组件按需缩放解码（上限放宽至 2560px）；
  /// 对 `Positioned.fill` 全幅壁纸 / 播放页 16:9 宽屏封面返回 `null`（按原图完整高清分辨率解码，绝不压糊）。
  int? _effectiveDecodeWidth(BuildContext context) {
    if (widget.cacheWidth != null) return widget.cacheWidth!;
    final w = widget.width;
    if (w != null && w.isFinite && w > 0) {
      final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.5);
      return (w * dpr * 1.25).round().clamp(120, 2560);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final decodeWidth = _effectiveDecodeWidth(context);
    final quality = (decodeWidth == null || decodeWidth >= 960)
        ? FilterQuality.high
        : FilterQuality.medium;
    final local = _localFile;
    if (local != null && local.existsSync()) {
      return Image.file(
        local,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        alignment: widget.alignment,
        cacheWidth: decodeWidth,
        filterQuality: quality,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) {
          _handleFileDecodeError();
          return _buildPlaceholder();
        },
      );
    }

    if (_useNetworkFallback) {
      final normalized = RhodesImageLoader.normalizeImageUrl(widget.url);
      return Image.network(
        normalized,
        headers: RhodesImageLoader.buildRequestHeaders(normalized),
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        alignment: widget.alignment,
        cacheWidth: decodeWidth,
        filterQuality: quality,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => ColoredBox(color: widget.fallbackColor),
      );
    }

    return _buildPlaceholder();
  }
}
