import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// 第 2 屏：番剧排行（真实 Bangumi / AniList 榜单：当季热门 / 历史高分 / 剧场版）
class RankingPage extends StatefulWidget {
  const RankingPage({
    super.key,
    required this.seasonalItems,
    required this.topItems,
    required this.movieItems,
    required this.cacheManager,
    required this.sourceStatus,
    required this.onOpenPlayer,
    required this.onRefreshCatalog,
  });

  final List<AnimeShowcaseItem> seasonalItems;
  final List<AnimeShowcaseItem> topItems;
  final List<AnimeShowcaseItem> movieItems;
  final TempCacheManager cacheManager;
  final String sourceStatus;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final VoidCallback onRefreshCatalog;

  @override
  State<RankingPage> createState() => _RankingPageState();
}

class _RankingPageState extends State<RankingPage> {
  String _selectedTab = 'seasonal';

  static const _tabs = [
    ('seasonal', '当季热门'),
    ('top', '历史高分'),
    ('movie', '剧场版'),
  ];

  @override
  Widget build(BuildContext context) {
    final list = switch (_selectedTab) {
      'top' => widget.topItems,
      'movie' => widget.movieItems,
      _ => widget.seasonalItems,
    };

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
                        const SizedBox(width: 12),
                        Text(
                          widget.sourceStatus,
                          style: RhodesPalette.mono(
                            fontSize: 11,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FrostedGlassBox(
                          blur: 18,
                          borderRadius: BorderRadius.circular(999),
                          padding: const EdgeInsets.all(4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: _tabs.map((f) {
                              final active = f.$1 == _selectedTab;
                              return MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () =>
                                      setState(() => _selectedTab = f.$1),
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
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: '刷新榜单',
                          onPressed: widget.onRefreshCatalog,
                          icon: const Icon(
                            Icons.refresh_rounded,
                            size: 18,
                            color: RhodesPalette.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 22),

                if (list.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 64),
                    child: Center(
                      child: CircularProgressIndicator(
                        color: RhodesPalette.accentCyan,
                      ),
                    ),
                  )
                else
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final cols = constraints.maxWidth >= 820 ? 2 : 1;
                      const spacing = 16.0;
                      final cardWidth =
                          (constraints.maxWidth - (cols - 1) * spacing) / cols;

                      return Wrap(
                        spacing: spacing,
                        runSpacing: spacing,
                        children: List.generate(list.length, (idx) {
                          final item = list[idx];
                          return SizedBox(
                            width: cardWidth,
                            child: _RankingCard(
                              rank: idx + 1,
                              item: item,
                              cacheManager: widget.cacheManager,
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
    required this.cacheManager,
    required this.onTap,
  });

  final int rank;
  final AnimeShowcaseItem item;
  final TempCacheManager cacheManager;
  final VoidCallback onTap;

  @override
  State<_RankingCard> createState() => _RankingCardState();
}

class _RankingCardState extends State<_RankingCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isTop = widget.rank <= 3;
    final work = widget.item.work;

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
            color: const Color(0xCCF8FAFC),
            borderColor: _hovered
                ? RhodesPalette.accentCyan.withValues(alpha: 0.72)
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
                        : Colors.white.withValues(alpha: 0.88),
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

                // Crisp Unstretched Vertical Poster Thumbnail (3:4)
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 62,
                    height: 86,
                    child: RhodesCachedImage(
                      url: work.hasPoster ? work.posterUrl : work.bannerUrl,
                      cacheManager: widget.cacheManager,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(width: 14),

                // Title, Year, Synopsis
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        work.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textMain,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        work.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: RhodesPalette.textMuted,
                          height: 1.4,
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
                              color: RhodesPalette.accentCyan
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${work.year} · ${work.totalEpisodes} 话',
                              style: RhodesPalette.mono(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: RhodesPalette.accentCyanDark,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: RhodesPalette.textMuted
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '支持磁力检索 / ASS',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w500,
                                color: RhodesPalette.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),

                // Score
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    work.score,
                    style: RhodesPalette.mono(
                      fontSize: 19,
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
