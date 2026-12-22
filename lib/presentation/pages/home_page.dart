import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// 第 1 屏：首页（100% 全屏铺满零白边零圆角真实高清番剧轮播）
/// - 有 16:9 横版高清 Banner（AniList 匹配）时直接全屏高清呈现
/// - 无横版 Banner 时自动采用「高斯模糊氛围底图 + 右侧无裁切高清原画海报」排版，杜绝粗暴拉伸发糊
/// - 贴底克制渐变遮罩，保证左下角毛玻璃卡片与底部下滑提示在任何亮/暗壁纸上清晰易读
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.featuredItems,
    required this.heroIndex,
    required this.cacheManager,
    required this.isLoading,
    required this.sourceStatus,
    required this.onSelectHeroIndex,
    required this.onOpenPlayer,
    required this.onScrollToRanking,
    required this.onRefreshCatalog,
  });

  final List<AnimeShowcaseItem> featuredItems;
  final int heroIndex;
  final TempCacheManager cacheManager;
  final bool isLoading;
  final String sourceStatus;
  final ValueChanged<int> onSelectHeroIndex;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final VoidCallback onScrollToRanking;
  final VoidCallback onRefreshCatalog;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with SingleTickerProviderStateMixin {
  bool _cardHovered = false;
  late final AnimationController _bounceCtrl;
  late final Animation<double> _bounceAnim;

  @override
  void initState() {
    super.initState();
    _bounceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
    _bounceAnim = Tween<double>(begin: 0, end: 5).animate(
      CurvedAnimation(parent: _bounceCtrl, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _bounceCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.featuredItems;
    if (list.isEmpty) {
      return Container(
        color: const Color(0xFF0F172A),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.isLoading)
              const CircularProgressIndicator(color: RhodesPalette.accentCyan)
            else
              const Icon(
                Icons.cloud_off_rounded,
                color: RhodesPalette.accentCyan,
                size: 40,
              ),
            const SizedBox(height: 16),
            Text(
              widget.sourceStatus,
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
            if (!widget.isLoading) ...[
              const SizedBox(height: 14),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: RhodesPalette.accentCyan,
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                ),
                onPressed: widget.onRefreshCatalog,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重试加载番剧库'),
              ),
            ],
          ],
        ),
      );
    }

    final safeIdx = widget.heroIndex % list.length;
    final current = list[safeIdx];
    final work = current.work;

    return ColoredBox(
      color: const Color(0xFF0D1422),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 全屏零白边零圆角高清背景（横版真 Banner 直出 / 竖版封面采用高斯模糊底图 + 右侧无裁切海报）
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 520),
            child: _HeroBackdropLayer(
              key: ValueKey('${work.id}_${work.bannerUrl}_${work.posterUrl}'),
              work: work,
              cacheManager: widget.cacheManager,
            ),
          ),

          // 2. 顶部极浅暗角（保证悬浮毛玻璃导航文字边缘层次清晰）
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 120,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.28),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 3. 贴底极克制深色渐变遮罩（仅贴底边缘，确保在亮/暗壁纸上左下卡片与下滑文字都清晰易读）
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 240,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.66),
                      Colors.black.withValues(alpha: 0.26),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.45, 1.0],
                  ),
                ),
              ),
            ),
          ),

          // 4. 左下角悬浮毛玻璃番剧信息卡（点击直接弹出播放窗）
          Positioned(
            left: 42,
            bottom: 42,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _cardHovered = true),
              onExit: (_) => setState(() => _cardHovered = false),
              child: GestureDetector(
                onTap: () => widget.onOpenPlayer(current),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  transform: Matrix4.translationValues(
                    0,
                    _cardHovered ? -3.0 : 0.0,
                    0,
                  ),
                  constraints: const BoxConstraints(maxWidth: 530),
                  child: FrostedGlassBox(
                    blur: 24,
                    borderRadius: BorderRadius.circular(18),
                    color: _cardHovered
                        ? const Color(0xEBFFFFFF)
                        : const Color(0xCCF4F7FA),
                    borderColor: _cardHovered
                        ? RhodesPalette.accentCyan.withValues(alpha: 0.85)
                        : const Color(0xE8FFFFFF),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 20,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x470F172A),
                        blurRadius: 44,
                        offset: Offset(0, 18),
                      ),
                    ],
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: RhodesPalette.accentCyan
                                    .withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '${work.year} · ★ ${work.score}',
                                style: RhodesPalette.mono(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.accentCyanDark,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (work.hasLandscapeBanner)
                              Text(
                                '16:9 HD BANNER',
                                style: RhodesPalette.mono(
                                  fontSize: 10,
                                  color: RhodesPalette.textMuted,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                work.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 27,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.textMain,
                                  letterSpacing: -0.4,
                                  height: 1.2,
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Container(
                              width: 38,
                              height: 38,
                              decoration: const BoxDecoration(
                                color: RhodesPalette.accentCyan,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: Color(0x4418C8C4),
                                    blurRadius: 12,
                                    offset: Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 23,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          work.description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: RhodesPalette.textSecondary,
                            height: 1.55,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),

          // 5. 底部居中克制下滑提示
          Positioned(
            left: 0,
            right: 0,
            bottom: 24,
            child: Center(
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: widget.onScrollToRanking,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '下滑查看排行与周表',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          letterSpacing: 0.7,
                          color: Colors.white.withValues(alpha: 0.94),
                          shadows: const [
                            Shadow(
                              color: Colors.black87,
                              blurRadius: 8,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 2),
                      AnimatedBuilder(
                        animation: _bounceAnim,
                        builder: (_, child) => Transform.translate(
                          offset: Offset(0, _bounceAnim.value),
                          child: child,
                        ),
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: Colors.white.withValues(alpha: 0.94),
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 6. 右下角 5 圆点轮播切换胶囊
          Positioned(
            right: 42,
            bottom: 42,
            child: FrostedGlassBox(
              blur: 14,
              borderRadius: BorderRadius.circular(999),
              color: Colors.black.withValues(alpha: 0.34),
              borderColor: Colors.white.withValues(alpha: 0.42),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: List.generate(list.length, (idx) {
                  final active = idx == safeIdx;
                  return Padding(
                    padding: EdgeInsets.only(left: idx == 0 ? 0 : 8),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => widget.onSelectHeroIndex(idx),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 260),
                          height: 8,
                          width: active ? 28 : 8,
                          decoration: BoxDecoration(
                            color: active
                                ? RhodesPalette.accentCyan
                                : Colors.white.withValues(alpha: 0.80),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 智能背景渲染层：
/// - 拥有 16:9 横版 Banner -> 零裁切变形铺满全屏
/// - 仅有竖版海报 -> 高斯模糊氛围底图 + 右侧无裁切高清原画海报框（罗德岛终端视觉）
class _HeroBackdropLayer extends StatelessWidget {
  const _HeroBackdropLayer({
    super.key,
    required this.work,
    required this.cacheManager,
  });

  final Work work;
  final TempCacheManager cacheManager;

  @override
  Widget build(BuildContext context) {
    if (work.hasLandscapeBanner) {
      return SizedBox.expand(
        child: RhodesCachedImage(
          url: work.bannerUrl,
          cacheManager: cacheManager,
          fit: BoxFit.cover,
        ),
      );
    }

    // 仅有竖版高清海报时：绝不暴力拉伸，采用高斯模糊氛围底图 + 右侧精致无裁切原画海报
    if (work.hasPoster) {
      return Stack(
        fit: StackFit.expand,
        children: [
          RhodesCachedImage(
            url: work.posterUrl,
            cacheManager: cacheManager,
            fit: BoxFit.cover,
          ),
          BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    const Color(0xFF0E1726).withValues(alpha: 0.72),
                    const Color(0xFF0E1726).withValues(alpha: 0.36),
                  ],
                ),
              ),
            ),
          ),
          // 右侧无裁切高清原画海报框
          Positioned(
            right: 88,
            top: 108,
            bottom: 108,
            child: AspectRatio(
              aspectRatio: 0.71,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.45),
                    width: 1.5,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x66000000),
                      blurRadius: 42,
                      offset: Offset(0, 18),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16.5),
                  child: RhodesCachedImage(
                    url: work.posterUrl,
                    cacheManager: cacheManager,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return const ColoredBox(color: Color(0xFF111827));
  }
}
