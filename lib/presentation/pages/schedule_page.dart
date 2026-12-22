import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// SECTION 2: V3.6.2 更新表 — 季度下拉 + 7 天胶囊 + 5/6/7/8 列排版密度切换 + 实验性羽化融合卡片
class ScheduleSection extends StatefulWidget {
  const ScheduleSection({
    super.key,
    required this.calendarItems,
    required this.cacheManager,
    required this.preferredColumns,
    required this.seamlessFadeCardEnabled,
    required this.seamlessFadeHeightRatio,
    required this.onChangeColumns,
    required this.onLoadSeason,
    required this.onOpenPlayer,
  });

  final List<AnimeShowcaseItem> calendarItems;
  final TempCacheManager cacheManager;
  final int preferredColumns; // 5 | 6 | 7 | 8
  final bool seamlessFadeCardEnabled;
  final double seamlessFadeHeightRatio; // 0.10 ~ 0.35
  final ValueChanged<int> onChangeColumns;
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
  static const _densityOptions = [
    (5, '大'),
    (6, '中'),
    (7, '小'),
    (8, '紧凑'),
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
        dayMatches.isNotEmpty ? dayMatches : sourcePool.take(18).toList();
    final dayLabel = _weekdays
        .firstWhere((d) => d.$1 == _selectedDay, orElse: () => (1, '周一'))
        .$2;

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 30, 28, 0),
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
                // Top Row: 7 Rounded Weekday Tabs (Left) + Density Selector 5/6/7/8 (Right)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.78),
                    border: const Border(
                      bottom: BorderSide(color: RhodesPalette.hairline),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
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
                      const SizedBox(width: 12),

                      // V3.6.2 排版密度选择器：大(5列) / 中(6列) / 小(7列) / 紧凑(8列)
                      Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEDF2F7),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: const Color(0xFFE2E8F0),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: _densityOptions.map((opt) {
                            final colsVal = opt.$1;
                            final active = widget.preferredColumns == colsVal;
                            return Tooltip(
                              message: '${opt.$2}尺寸 · 每行 $colsVal 列',
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () => widget.onChangeColumns(colsVal),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: active
                                          ? RhodesPalette.accentCyan
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(999),
                                      boxShadow: active
                                          ? const [
                                              BoxShadow(
                                                color: Color(0x2618C8C4),
                                                blurRadius: 6,
                                                offset: Offset(0, 2),
                                              ),
                                            ]
                                          : null,
                                    ),
                                    child: Text(
                                      '${opt.$2} $colsVal',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: active
                                            ? FontWeight.w700
                                            : FontWeight.w600,
                                        color: active
                                            ? Colors.white
                                            : RhodesPalette.textSecondary,
                                      ),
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
                ),

                // Responsive 5/6/7/8-Column Poster Grid with Generous Breathing Space
                Padding(
                  padding: const EdgeInsets.all(22),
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
                            const crossSpacing = 22.0; // 20–24px
                            const mainSpacing = 26.0; // 24–28px

                            // 桌面宽屏严格按用户选择的 5/6/7/8 列排布，小窗优雅降级防挤压
                            final maxFitCols = math.max(
                              2,
                              ((constraints.maxWidth + crossSpacing) /
                                      (140.0 + crossSpacing))
                                  .floor(),
                            );
                            final cols = math.min(
                              widget.preferredColumns.clamp(5, 8),
                              maxFitCols,
                            );
                            final cardW =
                                (constraints.maxWidth - (cols - 1) * crossSpacing) /
                                    cols;
                            final isDense = cols >= 7;

                            return Wrap(
                              spacing: crossSpacing,
                              runSpacing: mainSpacing,
                              children: items.take(24).map((item) {
                                return SizedBox(
                                  width: cardW,
                                  child: _SchedulePosterCard(
                                    item: item,
                                    cacheManager: widget.cacheManager,
                                    seamlessFade: widget.seamlessFadeCardEnabled,
                                    fadeHeightRatio:
                                        widget.seamlessFadeHeightRatio,
                                    isDense: isDense,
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
    required this.seamlessFade,
    required this.fadeHeightRatio,
    required this.isDense,
    required this.onTap,
  });

  final AnimeShowcaseItem item;
  final TempCacheManager cacheManager;
  final bool seamlessFade;
  final double fadeHeightRatio;
  final bool isDense;
  final VoidCallback onTap;

  @override
  State<_SchedulePosterCard> createState() => _SchedulePosterCardState();
}

class _SchedulePosterCardState extends State<_SchedulePosterCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final work = widget.item.work;
    if (widget.seamlessFade) {
      return _buildSeamlessFadeCard(work);
    }
    return _buildStandardSeparatedCard(work);
  }

  /// 实验性功能 #2：「羽化融合卡片（Seamless Fade Card）」
  /// - 纯白圆角统一实体卡片 (radius 16 + 极细 1px 描边 + 柔和多层阴影 + 悬浮上浮 4px)
  /// - 上方 ~76% 封面铺满顶部与左右，底部 10%–35%（默认 22%）叠加多段纯白羽化渐变，像水彩般自然消融进底部纯白信息区
  Widget _buildSeamlessFadeCard(Work work) {
    final titleFontSize = widget.isDense ? 13.0 : 14.0;
    final metaFontSize = widget.isDense ? 10.5 : 11.5;
    final badgeText = work.airTime.trim().isNotEmpty
        ? work.airTime.trim()
        : '全${work.totalEpisodes}集';
    final hasScore = work.score.trim().isNotEmpty &&
        work.score.trim() != '0' &&
        work.score.trim() != '0.0';

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _hovered ? -4.0 : 0.0, 0),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _hovered
                  ? RhodesPalette.accentCyan.withValues(alpha: 0.42)
                  : const Color(0x0F0F172A), // rgba(15,23,42,0.06)
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: _hovered
                    ? const Color(0x220F172A)
                    : const Color(0x100F172A),
                blurRadius: _hovered ? 26 : 16,
                offset: Offset(0, _hovered ? 12 : 6),
              ),
              BoxShadow(
                color: _hovered
                    ? const Color(0x1218C8C4)
                    : const Color(0x080F172A),
                blurRadius: _hovered ? 10 : 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                // 上方封面区（约占整体 76% 高度）
                AspectRatio(
                  aspectRatio: 0.74,
                  child: LayoutBuilder(
                    builder: (_, box) {
                      final fadeH = (box.maxHeight *
                              widget.fadeHeightRatio.clamp(0.10, 0.35))
                          .clamp(24.0, box.maxHeight * 0.45);
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          RhodesCachedImage(
                            url: work.hasPoster
                                ? work.posterUrl
                                : work.bannerUrl,
                            cacheManager: widget.cacheManager,
                            width: double.infinity,
                            height: double.infinity,
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -0.15),
                          ),

                          // 左上角极简半透明更新日期/集数小角标
                          Positioned(
                            top: 9,
                            left: 9,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x9E0F172A),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                badgeText,
                                style: RhodesPalette.mono(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),

                          // 核心衔接：多段纵向羽化渐变遮罩，自然消融进底部纯白区
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: -1,
                            height: fadeH + 1,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: const [
                                      Color.fromRGBO(255, 255, 255, 0.0),
                                      Color.fromRGBO(255, 255, 255, 0.45),
                                      Color.fromRGBO(255, 255, 255, 0.92),
                                      Color.fromRGBO(255, 255, 255, 1.0),
                                    ],
                                    stops: const [0.0, 0.42, 0.80, 1.0],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),

                // 下方纯白文字信息区（约占 24% 高度）
                Container(
                  color: Colors.white,
                  padding: EdgeInsets.fromLTRB(
                    widget.isDense ? 10 : 12,
                    4,
                    widget.isDense ? 10 : 12,
                    widget.isDense ? 10 : 12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        height: titleFontSize * 1.38 * 2,
                        child: Text(
                          work.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: titleFontSize,
                            fontWeight: FontWeight.w700,
                            height: 1.35,
                            color: _hovered
                                ? RhodesPalette.accentCyanDark
                                : const Color(0xFF1E293B),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (hasScore) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: RhodesPalette.accentCyan
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '★ ${work.score}',
                                style: RhodesPalette.mono(
                                  fontSize: metaFontSize - 0.5,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.accentCyanDark,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: Text(
                              '全${work.totalEpisodes}集',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: metaFontSize,
                                fontWeight: FontWeight.w500,
                                color: RhodesPalette.textMuted,
                              ),
                            ),
                          ),
                        ],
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

  /// 标准分离式番剧卡片（关闭实验室 #2 开关时回退）
  Widget _buildStandardSeparatedCard(Work work) {
    final titleFontSize = widget.isDense ? 12.5 : 13.5;
    final subFontSize = widget.isDense ? 10.5 : 11.0;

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
              transform: Matrix4.translationValues(0, _hovered ? -5.0 : 0.0, 0),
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
                        width: double.infinity,
                        height: double.infinity,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.15),
                      ),
                      Positioned(
                        top: 9,
                        left: 9,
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
                              fontSize: 9.5,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 9,
                        bottom: 9,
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
                              fontSize: 9.5,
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
                      fontSize: titleFontSize,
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
                    fontSize: subFontSize,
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
              style: TextStyle(
                fontSize: subFontSize,
                color: RhodesPalette.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
