import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/scene_illustrations.dart';

/// 第 1 屏：首页（100% 铺满全屏零白边零圆角背景 + 左下毛玻璃信息卡 + 底部下滑提示 + 右下圆点轮播）
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.featuredItems,
    required this.heroIndex,
    required this.onSelectHeroIndex,
    required this.onOpenPlayer,
    required this.onScrollToRanking,
  });

  final List<AnimeShowcaseItem> featuredItems;
  final int heroIndex;
  final ValueChanged<int> onSelectHeroIndex;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final VoidCallback onScrollToRanking;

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
      return const SizedBox.expand(child: ColoredBox(color: Color(0xFF111827)));
    }
    final safeIdx = widget.heroIndex % list.length;
    final current = list[safeIdx];

    return ColoredBox(
      color: const Color(0xFF111827),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 100% Edge-to-Edge Full-Screen Hero Illustration (零白边、零圆角)
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 450),
            child: SizedBox.expand(
              key: ValueKey(current.work.id),
              child: SceneIllustration(sceneKey: current.work.svgSceneKey),
            ),
          ),

          // Bottom Atmospheric Scrim
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 224,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.45),
                      Colors.black.withValues(alpha: 0.15),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Bottom-Left Floating Frosted-Glass Info Card (点击直接弹出播放窗)
          Positioned(
            left: 40,
            bottom: 40,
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
                    _cardHovered ? -2.0 : 0.0,
                    0,
                  ),
                  constraints: const BoxConstraints(maxWidth: 512),
                  child: FrostedGlassBox(
                    blur: 24,
                    borderRadius: BorderRadius.circular(16),
                    color: _cardHovered
                        ? const Color(0xE0FFFFFF)
                        : const Color(0xBDF4F7FA),
                    borderColor: _cardHovered
                        ? RhodesPalette.accentCyan.withValues(alpha: 0.78)
                        : const Color(0xE0FFFFFF),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 20,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x380F172A),
                        blurRadius: 42,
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
                            Flexible(
                              child: Text(
                                current.work.title,
                                style: const TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.textMain,
                                  letterSpacing: -0.4,
                                  height: 1.2,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Container(
                              width: 36,
                              height: 36,
                              decoration: const BoxDecoration(
                                color: RhodesPalette.accentCyan,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: Color(0x3318C8C4),
                                    blurRadius: 10,
                                    offset: Offset(0, 3),
                                  ),
                                ],
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 22,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          current.work.description,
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

          // Bottom-Center Subtle Scroll-Down Cue
          Positioned(
            left: 0,
            right: 0,
            bottom: 28,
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
                          fontSize: 11,
                          letterSpacing: 0.6,
                          color: Colors.white.withValues(alpha: 0.88),
                          shadows: const [
                            Shadow(
                              color: Colors.black54,
                              blurRadius: 6,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 3),
                      AnimatedBuilder(
                        animation: _bounceAnim,
                        builder: (_, child) => Transform.translate(
                          offset: Offset(0, _bounceAnim.value),
                          child: child,
                        ),
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: Colors.white.withValues(alpha: 0.9),
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Bottom-Right 3-Dot Hero Switcher Pill
          Positioned(
            right: 40,
            bottom: 40,
            child: FrostedGlassBox(
              blur: 14,
              borderRadius: BorderRadius.circular(999),
              color: Colors.white.withValues(alpha: 0.30),
              borderColor: Colors.white.withValues(alpha: 0.50),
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
                          duration: const Duration(milliseconds: 280),
                          height: 8,
                          width: active ? 28 : 8,
                          decoration: BoxDecoration(
                            color: active
                                ? RhodesPalette.accentCyan
                                : Colors.white.withValues(alpha: 0.82),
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
