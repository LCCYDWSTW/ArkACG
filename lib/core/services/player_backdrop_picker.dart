import 'dart:math' as math;

import 'package:flutter/services.dart';

/// V3.9 播放页自定义随机封面加载器与防连抽选择器：
/// - 启动/进入播放页时通过 AssetManifest 自动扫描 `assets/player_backdrops/` 下所有图片，无需硬编码文件名
/// - 支持 .png / .jpg / .jpeg / .webp，图库为空时返回 null 供上层平滑回退至原番剧封面
/// - 当图片数量 >= 2 时，记录上一次抽中的索引，保证不会连续两次随机到同一张图片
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
  List<String>? _cachedAssets;

  int? get lastPickedIndex => _lastPickedIndex;

  /// 纯函数过滤合法图片路径（便于单测直接覆盖）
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
  }

  /// 从给定图库中随机抽取下一张封面；图数 >= 2 时保证不与上一次重复
  String? pickNextFromList(List<String> assets, {math.Random? randomOverride}) {
    if (assets.isEmpty) {
      _lastPickedIndex = null;
      return null;
    }
    if (assets.length == 1) {
      _lastPickedIndex = 0;
      return assets.first;
    }

    final rng = randomOverride ?? _random;
    final prev = _lastPickedIndex;
    final int nextIdx;
    if (prev == null || prev < 0 || prev >= assets.length) {
      nextIdx = rng.nextInt(assets.length);
    } else {
      // 在剩余 length - 1 个候选中等概率抽取，O(1) 严格杜绝连续重复
      final raw = rng.nextInt(assets.length - 1);
      nextIdx = raw >= prev ? raw + 1 : raw;
    }

    _lastPickedIndex = nextIdx;
    return assets[nextIdx];
  }

  /// 异步自动扫描图库并抽取下一张不连重复的自定义封面
  Future<String?> pickNext({AssetBundle? bundle}) async {
    final assets = await discoverAssets(bundle: bundle);
    return pickNextFromList(assets);
  }
}
