import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// SECTION 2: 更新表 — 季度下拉 + 7 天圆角胶囊标签 + 5 列 3:4 高清竖版海报网格
class ScheduleSection extends StatefulWidget {
  const ScheduleSection({
    super.key,
    required this.calendarItems,
    required this.cacheManager,
    required this.onLoadSeason,
    required this.onOpenPlayer,
  });

  final List<AnimeShowcaseItem> calendarItems;
  final TempCacheManager cacheManager;
  final Future<List<AnimeShowcaseItem>> Function(String seasonLabel)
      onLoadSeason;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<ScheduleSection> createState() => _ScheduleSectionState();
}

class _ScheduleSectionState extends State<ScheduleSection> {
  static const _seasons = [
    '当季新番',
    '2026年秋季',
    '2026年夏季',
    '2026年春季',
    '2026年冬季',
  ];
  static const _weekdays = [
    (1, '周一'),
    (2, '周二'),
    (3, '周三'),
    (4, '周四'),
    (5, '周五'),
    (6, '周六'),
    (0, '周日'),
  ];

  String _selectedSeason = '当季新番';
  late int _selectedDay;
  late final int _todayDay;
  List<AnimeShowcaseItem>? _overrideSeasonItems;
  bool _loadingSeason = false;

  @override
  void initState() {
    super.initState();
    _todayDay = DateTime.now().weekday % 7;
    _selectedDay = _todayDay;
  }

  Future<void> _selectSeason(String season) async {
    setState(() {
      _selectedSeason = season;
      _loadingSeason = season != '当季新番';
    });
    if (season == '当季新番') {
      setState(() {
        _overrideSeasonItems = null;
        _loadingSeason = false;
      });
      return;
    }
    final list = await widget.onLoadSeason(season);
    if (!mounted) return;
    setState(() {
      _overrideSeasonItems = list;
      _loadingSeason = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final sourcePool = _overrideSeasonItems ?? widget.calendarItems;
    final dayMatches =
        sourcePool.where((a) => a.work.airDay == _selectedDay).toList();
    final items =
        dayMatches.isNotEmpty ? dayMatches : sourcePool.take(10).toList();
    final dayLabel = _weekdays
        .firstWhere((d) => d.$1 == _selectedDay, orElse: () => (1, '周一'))
        .$2;

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 32, 28, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row: '更新表' Pill + Season Dropdown + Summary
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 10,
            spacing: 12,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FrostedGlassBox(
                    blur: 20,
                    borderRadius: BorderRadius.circular(999),
                    color: const Color(0xD6FFFFFF),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 7,
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircleAvatar(
                          radius: 5,
                          backgroundColor: RhodesPalette.accentCyan,
                        ),
                        SizedBox(width: 8),
                        Text(
                          '更新表',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.textMain,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  // Season Selector Dropdown Pill
                  PopupMenuButton<String>(
                    tooltip: '切换季度',
                    onSelected: _selectSeason,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    color: const Color(0xF5FFFFFF),
                    itemBuilder: (_) => _seasons
                        .map(
                          (s) => PopupMenuItem<String>(
                            value: s,
                            child: Text(
                              s,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: s == _selectedSeason
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: s == _selectedSeason
                                    ? RhodesPalette.accentCyanDark
                                    : RhodesPalette.textMain,
                              ),
                            ),
                          ),
                        )
                        .toList(),
                    child: FrostedGlassBox(
                      blur: 20,
                      borderRadius: BorderRadius.circular(999),
                      color: const Color(0xD6FFFFFF),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _selectedSeason,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                          const SizedBox(width: 6),
                          const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 17,
                            color: RhodesPalette.textMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                '$_selectedSeason · $dayLabel更新 ${items.length} 部',
                style: RhodesPalette.mono(
                  fontSize: 12,
                  color: RhodesPalette.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Main Frosted-Glass Schedule Panel
          FrostedGlassBox(
            blur: 22,
            borderRadius: BorderRadius.circular(20),
            color: const Color(0xB8FFFFFF),
            borderColor: const Color(0xD9FFFFFF),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top Row: 7 Rounded Weekday Tabs + Hint
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.76),
                    border: const Border(
                      bottom: BorderSide(color: RhodesPalette.hairline),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: _weekdays.map((d) {
                            final active = d.$1 == _selectedDay;
                            final isToday = d.$1 == _todayDay;
                            return MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () =>
                                    setState(() => _selectedDay = d.$1),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 15,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: active
                                        ? RhodesPalette.accentCyan
                                        : const Color(0xFFF1F5F9),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        d.$2,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: active
                                              ? Colors.white
                                              : const Color(0xFF4B5866),
                                        ),
                                      ),
                                      if (isToday) ...[
                                        const SizedBox(width: 5),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: active
                                                ? Colors.white
                                                    .withValues(alpha: 0.25)
                                                : RhodesPalette.accentCyan
                                                    .withValues(alpha: 0.20),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            '今',
                                            style: TextStyle(
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                              color: active
                                                  ? Colors.white
                                                  : RhodesPalette.accentCyanDark,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      Text(
                        'CLICK CARD TO PLAY',
                        style: RhodesPalette.mono(
                          fontSize: 11,
                          color: RhodesPalette.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),

                // 5-Column Vertical 3:4 Poster Grid
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: _loadingSeason || items.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 48),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: RhodesPalette.accentCyan,
                            ),
                          ),
                        )
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            final cols = constraints.maxWidth >= 1060
                                ? 5
                                : (constraints.maxWidth >= 780
                                    ? 4
                                    : (constraints.maxWidth >= 520 ? 3 : 2));
                            const spacing = 16.0;
                            final cardW =
                                (constraints.maxWidth - (cols - 1) * spacing) /
                                    cols;

                            return Wrap(
                              spacing: spacing,
                              runSpacing: 18,
                              children: items.take(10).map((item) {
                                return SizedBox(
                                  width: cardW,
                                  child: _SchedulePosterCard(
                                    item: item,
                                    cacheManager: widget.cacheManager,
                                    onTap: () => widget.onOpenPlayer(item),
                                  ),
                                );
                              }).toList(),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SchedulePosterCard extends StatefulWidget {
  const _SchedulePosterCard({
    required this.item,
    required this.cacheManager,
    required this.onTap,
  });

  final AnimeShowcaseItem item;
  final TempCacheManager cacheManager;
  final VoidCallback onTap;

  @override
  State<_SchedulePosterCard> createState() => _SchedulePosterCardState();
}

class _SchedulePosterCardState extends State<_SchedulePosterCard> {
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              transform: Matrix4.translationValues(0, _hovered ? -6.0 : 0.0, 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _hovered
                      ? RhodesPalette.accentCyan.withValues(alpha: 0.75)
                      : Colors.white.withValues(alpha: 0.88),
                ),
                boxShadow: [
                  BoxShadow(
                    color: _hovered
                        ? const Color(0x2E1C242B)
                        : const Color(0x161C242B),
                    blurRadius: _hovered ? 24 : 12,
                    offset: Offset(0, _hovered ? 12 : 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(13.5),
                child: AspectRatio(
                  aspectRatio: 3 / 4,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      RhodesCachedImage(
                        url: work.hasPoster ? work.posterUrl : work.bannerUrl,
                        cacheManager: widget.cacheManager,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.15),
                      ),
                      Positioned(
                        top: 10,
                        left: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xBF1C242B),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            work.airTime,
                            style: RhodesPalette.mono(
                              fontSize: 10,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 10,
                        bottom: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '全 ${work.totalEpisodes} 集',
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    work.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: _hovered
                          ? RhodesPalette.accentCyan
                          : RhodesPalette.textMain,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '★ ${work.score}',
                  style: RhodesPalette.mono(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.accentGold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              work.originalTitle.isNotEmpty
                  ? work.originalTitle
                  : work.description,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: RhodesPalette.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
