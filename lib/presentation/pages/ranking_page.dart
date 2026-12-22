import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/scene_illustrations.dart';

/// 第 2 屏：番剧排行（罗德岛冷浅灰几何线框背景 + 分类胶囊 + 双列毛玻璃排行卡片）
class RankingPage extends StatefulWidget {
  const RankingPage({
    super.key,
    required this.items,
    required this.onOpenPlayer,
  });

  final List<AnimeShowcaseItem> items;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<RankingPage> createState() => _RankingPageState();
}

class _RankingPageState extends State<RankingPage> {
  String _selectedCategory = 'all';

  static const _filters = [
    ('all', '总榜'),
    ('hot', '新番热播'),
    ('bd', '蓝光推荐'),
  ];

  @override
  Widget build(BuildContext context) {
    final filtered = widget.items
        .where((item) => item.work.categories.contains(_selectedCategory))
        .toList();

    return RhodesArchitecturalBackground(
      watermarkText: 'RANKING // ARCHIVE',
      circleRight: true,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 92, 32, 36),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header + Category Filter Pills
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: 12,
                  spacing: 16,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 24,
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Text(
                          '番剧排行',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.textMain,
                          ),
                        ),
                      ],
                    ),
                    FrostedGlassBox(
                      blur: 18,
                      borderRadius: BorderRadius.circular(999),
                      padding: const EdgeInsets.all(4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: _filters.map((f) {
                          final active = f.$1 == _selectedCategory;
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () =>
                                  setState(() => _selectedCategory = f.$1),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: active
                                      ? RhodesPalette.accentCyan
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  f.$2,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: active
                                        ? Colors.white
                                        : RhodesPalette.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // 2-Column Responsive Grid
                LayoutBuilder(
                  builder: (context, constraints) {
                    final cols = constraints.maxWidth >= 780 ? 2 : 1;
                    final spacing = 16.0;
                    final cardWidth =
                        (constraints.maxWidth - (cols - 1) * spacing) / cols;

                    return Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: List.generate(filtered.length, (idx) {
                        final item = filtered[idx];
                        return SizedBox(
                          width: cardWidth,
                          child: _RankingCard(
                            rank: idx + 1,
                            item: item,
                            onTap: () => widget.onOpenPlayer(item),
                          ),
                        );
                      }),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RankingCard extends StatefulWidget {
  const _RankingCard({
    required this.rank,
    required this.item,
    required this.onTap,
  });

  final int rank;
  final AnimeShowcaseItem item;
  final VoidCallback onTap;

  @override
  State<_RankingCard> createState() => _RankingCardState();
}

class _RankingCardState extends State<_RankingCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isTop = widget.rank == 1;
    final edition = widget.item.primaryEdition;
    final isBd = edition == 'BD 原画';

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _hovered ? -3.0 : 0.0, 0),
          child: FrostedGlassBox(
            blur: 18,
            borderRadius: BorderRadius.circular(16),
            color: const Color(0xC7F8FAFC),
            borderColor: _hovered
                ? RhodesPalette.accentCyan.withValues(alpha: 0.65)
                : const Color(0xE0FFFFFF),
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // Rank Number Badge
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isTop
                        ? RhodesPalette.accentCyan
                        : Colors.white.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    widget.rank.toString().padLeft(2, '0'),
                    style: RhodesPalette.mono(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: isTop ? Colors.white : RhodesPalette.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 14),

                // 16:9 Thumbnail
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 112,
                    height: 63,
                    child: SceneIllustration(
                      sceneKey: widget.item.work.svgSceneKey,
                    ),
                  ),
                ),
                const SizedBox(width: 14),

                // Title & Edition / ASS Tags
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.item.work.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textMain,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: isBd
                                  ? RhodesPalette.accentCyan
                                  : RhodesPalette.textMuted
                                      .withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              edition,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: isBd
                                    ? Colors.white
                                    : RhodesPalette.textSecondary,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: RhodesPalette.accentCyan
                                  .withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              'ASS 特效',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: RhodesPalette.accentCyanDark,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),

                // Monospace Score
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    widget.item.work.score,
                    style: RhodesPalette.mono(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: RhodesPalette.accentCyan,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
