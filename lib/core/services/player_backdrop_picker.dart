import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';

/// 播放页封面来源描述符（区分用户导入本地文件与内置打包资源）
class BackdropImageSource {
  const BackdropImageSource({required this.path, required this.isLocalFile});

  final String path;
  final bool isLocalFile;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackdropImageSource &&
          other.path == path &&
          other.isLocalFile == isLocalFile;

  @override
  int get hashCode => Object.hash(path, isLocalFile);

  @override
  String toString() => isLocalFile ? 'file:$path' : 'asset:$path';
}

/// V4.0 播放页自定义随机封面加载器与防连抽选择器：
/// - 联合扫描持久化目录 `player_backdrops/`（用户在「我的」导入）+ 内置打包目录 `assets/player_backdrops/`（若存在）
/// - 支持 .png / .jpg / .jpeg / .webp，图库为空时返回 null 供上层平滑回退至原番剧封面
/// - 当图片总数 >= 2 时，记录上一次抽中的路径，严格避免连续两次随机到同一张图片
class PlayerBackdropPicker {
  PlayerBackdropPicker({math.Random? random}) : _random = random ?? math.Random();

  static const String assetPrefix = 'assets/player_backdrops/';
  static const Set<String> supportedExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
  };

  /// 应用级共享实例：跨次打开/切换不同番剧播放页时持续记住上一次索引，避免连抽同一张图
  static final PlayerBackdropPicker shared = PlayerBackdropPicker();

  final math.Random _random;
  int? _lastPickedIndex;
  String? _lastPickedKey;
  List<String>? _cachedAssets;

  int? get lastPickedIndex => _lastPickedIndex;
  String? get lastPickedKey => _lastPickedKey;

  /// 纯函数过滤合法内置资源图片路径
  static List<String> filterBackdropAssets(Iterable<String> allAssetKeys) {
    final matched = allAssetKeys.where((key) {
      final normalized = key.replaceAll('\\', '/');
      if (!normalized.startsWith(assetPrefix)) return false;
      final lower = normalized.toLowerCase();
      return supportedExtensions.any(lower.endsWith);
    }).toList()
      ..sort();
    return matched;
  }

  /// 通过 Flutter AssetManifest 自动扫描 `assets/player_backdrops/` 目录下所有图片
  Future<List<String>> discoverAssets({AssetBundle? bundle}) async {
    if (_cachedAssets != null) return _cachedAssets!;
    try {
      final manifest =
          await AssetManifest.loadFromAssetBundle(bundle ?? rootBundle);
      _cachedAssets = filterBackdropAssets(manifest.listAssets());
    } catch (_) {
      _cachedAssets = const [];
    }
    return _cachedAssets!;
  }

  /// 清理内存缓存与历史索引（供测试或热重载使用）
  void reset() {
    _cachedAssets = null;
    _lastPickedIndex = null;
    _lastPickedKey = null;
  }

  /// 从字符串路径列表随机抽取下一张封面；图数 >= 2 时严格避免连续重复
  String? pickNextFromList(List<String> assets, {math.Random? randomOverride}) {
    final picked = pickNextFromSources(
      assets
          .map((e) => BackdropImageSource(path: e, isLocalFile: false))
          .toList(),
      randomOverride: randomOverride,
    );
    return picked?.path;
  }

  /// 从混合来源（用户本地文件 + 内置资产）中抽取下一张封面，严格防连抽
  BackdropImageSource? pickNextFromSources(
    List<BackdropImageSource> sources, {
    math.Random? randomOverride,
  }) {
    if (sources.isEmpty) {
      _lastPickedIndex = null;
      _lastPickedKey = null;
      return null;
    }
    if (sources.length == 1) {
      _lastPickedIndex = 0;
      _lastPickedKey = sources.first.toString();
      return sources.first;
    }

    final rng = randomOverride ?? _random;
    int? prevIdx;
    if (_lastPickedKey != null) {
      final found = sources.indexWhere((s) => s.toString() == _lastPickedKey);
      if (found >= 0) prevIdx = found;
    }
    prevIdx ??= (_lastPickedIndex != null &&
            _lastPickedIndex! >= 0 &&
            _lastPickedIndex! < sources.length)
        ? _lastPickedIndex
        : null;

    final int nextIdx;
    if (prevIdx == null) {
      nextIdx = rng.nextInt(sources.length);
    } else {
      final raw = rng.nextInt(sources.length - 1);
      nextIdx = raw >= prevIdx ? raw + 1 : raw;
    }

    _lastPickedIndex = nextIdx;
    _lastPickedKey = sources[nextIdx].toString();
    return sources[nextIdx];
  }

  /// 联合扫描用户目录 `player_backdrops/` 与内置 `assets/player_backdrops/` 并抽取下一张封面
  Future<BackdropImageSource?> pickNextCombined({
    List<File> userBackdropFiles = const [],
    AssetBundle? bundle,
  }) async {
    final assets = await discoverAssets(bundle: bundle);
    final combined = <BackdropImageSource>[
      for (final f in userBackdropFiles)
        if (f.existsSync())
          BackdropImageSource(path: f.path, isLocalFile: true),
      for (final a in assets)
        BackdropImageSource(path: a, isLocalFile: false),
    ];
    return pickNextFromSources(combined);
  }

  /// 兼容旧签名：仅扫描内置资产并抽取
  Future<String?> pickNext({AssetBundle? bundle}) async {
    final assets = await discoverAssets(bundle: bundle);
    return pickNextFromList(assets);
  }
}
