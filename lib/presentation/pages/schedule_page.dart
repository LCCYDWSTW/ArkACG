import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// 第 3 屏：每周放送表（真实 Bangumi /calendar 或 AniList 周表数据，按周一至周日切换）
class SchedulePage extends StatefulWidget {
  const SchedulePage({
    super.key,
    required this.items,
    required this.cacheManager,
    required this.onOpenPlayer,
  });

  final List<AnimeShowcaseItem> items;
  final TempCacheManager cacheManager;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> {
  late int _selectedDay;

  static const _weekdays = [
    (1, '周一'),
    (2, '周二'),
    (3, '周三'),
    (4, '周四'),
    (5, '周五'),
    (6, '周六'),
    (0, '周日'),
  ];

  @override
  void initState() {
    super.initState();
    _selectedDay = DateTime.now().weekday % 7;
  }

  @override
  Widget build(BuildContext context) {
    final matches =
        widget.items.where((a) => a.work.airDay == _selectedDay).toList();
    final displayList =
        matches.isNotEmpty ? matches : widget.items.take(6).toList();

    return RhodesArchitecturalBackground(
      watermarkText: 'SCHEDULE // WEEKLY',
      circleRight: false,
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
                          '每周放送表',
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
                      child: Wrap(
                        spacing: 4,
                        children: _weekdays.map((d) {
                          final active = d.$1 == _selectedDay;
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => setState(() => _selectedDay = d.$1),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: active
                                      ? RhodesPalette.accentCyan
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  d.$2,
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
                const SizedBox(height: 22),

                if (displayList.isEmpty)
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
                      final cols = constraints.maxWidth >= 980
                          ? 3
                          : (constraints.maxWidth >= 620 ? 2 : 1);
                      const spacing = 20.0;
                      final cardWidth =
                          (constraints.maxWidth - (cols - 1) * spacing) / cols;

                      return Wrap(
                        spacing: spacing,
                        runSpacing: spacing,
                        children: displayList.map((item) {
                          return SizedBox(
                            width: cardWidth,
                            child: _ScheduleCard(
                              item: item,
                              cacheManager: widget.cacheManager,
                              onTap: () => widget.onOpenPlayer(item),
                            ),
                          );
                        }).toList(),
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

class _ScheduleCard extends StatefulWidget {
  const _ScheduleCard({
    required this.item,
    required this.cacheManager,
    required this.onTap,
  });

  final AnimeShowcaseItem item;
  final TempCacheManager cacheManager;
  final VoidCallback onTap;

  @override
  State<_ScheduleCard> createState() => _ScheduleCardState();
}

class _ScheduleCardState extends State<_ScheduleCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (work.hasLandscapeBanner)
                        RhodesCachedImage(
                          url: work.bannerUrl,
                          cacheManager: widget.cacheManager,
                          fit: BoxFit.cover,
                        )
                      else ...[
                        // 无横版 Banner 时采用高斯模糊背景 + 居中清晰无裁切原画海报，绝不拉伸变形
                        RhodesCachedImage(
                          url: work.posterUrl,
                          cacheManager: widget.cacheManager,
                          fit: BoxFit.cover,
                        ),
                        BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                          child: Container(
                            color: Colors.black.withValues(alpha: 0.30),
                          ),
                        ),
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: AspectRatio(
                                aspectRatio: 0.72,
                                child: RhodesCachedImage(
                                  url: work.posterUrl,
                                  cacheManager: widget.cacheManager,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      Positioned(
                        top: 10,
                        left: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.90),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${work.airTime} 更新',
                            style: RhodesPalette.mono(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 10,
                        right: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '★ ${work.score}',
                            style: RhodesPalette.mono(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              work.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: RhodesPalette.textMain,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              work.originalTitle.isNotEmpty
                                  ? work.originalTitle
                                  : work.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: RhodesPalette.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${work.totalEpisodes} 话',
                        style: RhodesPalette.mono(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.accentCyan,
                        ),
                      ),
                    ],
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
