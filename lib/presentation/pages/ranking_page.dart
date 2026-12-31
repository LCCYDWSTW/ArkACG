import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_motion.dart';
import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/network/proxy_http_client.dart';
import '../../core/services/bangumi_service.dart';
import '../../domain/models/anime_models.dart';

/// 环形取模映射：将任意虚拟索引（支持负数与超出 count）映射回 [0, count - 1]
int wrapCarouselIndex(int virtualIndex, int count) {
  if (count <= 0) return 0;
  return ((virtualIndex % count) + count) % count;
}

/// 计算环形最短路径目标虚拟索引：例如 5 张卡停留在 05(idx=4) 时点 01(idx=0)，向右前进 +1 而非倒退 -4
double shortestCarouselTarget(
  double currentPosition,
  int targetRealIndex,
  int count,
) {
  if (count <= 1) return 0.0;
  final baseVirtual = currentPosition.round();
  final currentReal = wrapCarouselIndex(baseVirtual, count);
  final safeTarget = wrapCarouselIndex(targetRealIndex, count);
  var diff = safeTarget - currentReal;
  if (count >= 3) {
    if (diff > count / 2) diff -= count;
    if (diff < -count / 2) diff += count;
  }
  return (baseVirtual + diff).toDouble();
}

/// 计算当前层叠舞台需要渲染的虚拟槽位，并严格按与中心距离由远及近排序（±2 -> ±1 -> 0 压顶）
List<int> sortedStackedVirtualSlots(double position, int count) {
  if (count <= 0) return const <int>[];
  if (count == 1) return const <int>[0];

  final loop = count >= 3;
  final centerFloor = position.floor();
  final candidates = <int>[];
  if (loop) {
    for (int v = centerFloor - 2; v <= centerFloor + 3; v++) {
      if ((v - position).abs() <= 2.2) {
        candidates.add(v);
      }
    }
  } else {
    for (int v = 0; v < count; v++) {
      candidates.add(v);
    }
  }

  candidates.sort((a, b) {
    final distA = (a - position).abs();
    final distB = (b - position).abs();
    final cmp = distB.compareTo(distA); // 距离远的先画，距离近（0）最后画压在最上层
    if (cmp != 0) return cmp;
    return a.compareTo(b);
  });
  return candidates;
}

/// SECTION 3: 排行 — V3.8 纯正日番榜单 + 过去季度全历史选择器 + 实验室画廊样式（层叠纵深 / 平铺分离）
class RankingSection extends StatefulWidget {
  const RankingSection({
    super.key,
    required this.seasonItems,
    required this.pastItems,
    required this.allItems,
    required this.movieItems,
    required this.cacheManager,
    required this.onOpenPlayer,
    this.onQuickPlay,
    this.selectedPastQuarter,
    this.isLoadingPastQuarter = false,
    this.onSelectPastQuarter,
    this.sortMode = 'heat',
    this.isLoadingSortMode = false,
    this.onSelectSortMode,
    this.rankingSource = 'bangumi',
    this.onSelectRankingSource,
    this.anilistAllSubMode = 'trending',
    this.onSelectAniListAllSubMode,
    this.bangumiEraFilter = 'recent3',
    this.onSelectBangumiEraFilter,
    this.galleryStyle = 'stacked',
    this.rankingError,
    this.onRetryRanking,
    this.onSwitchDirect,
    this.isDirectMode = false,
  });

  final List<AnimeShowcaseItem> seasonItems;
  final List<AnimeShowcaseItem> pastItems;
  final List<AnimeShowcaseItem> allItems;
  final List<AnimeShowcaseItem> movieItems;
  final TempCacheManager cacheManager;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final ValueChanged<AnimeShowcaseItem>? onQuickPlay;
  final AnimeSeasonQuarter? selectedPastQuarter;
  final bool isLoadingPastQuarter;
  final Future<void> Function(AnimeSeasonQuarter quarter)? onSelectPastQuarter;
  final String sortMode; // 'heat' | 'rank'
  final bool isLoadingSortMode;
  final Future<void> Function(String mode)? onSelectSortMode;
  final String rankingSource; // 'anilist' | 'bangumi'
  final Future<void> Function(String source)? onSelectRankingSource;
  final String anilistAllSubMode; // 'trending' | 'popularity'
  final Future<void> Function(String subMode)? onSelectAniListAllSubMode;
  final String bangumiEraFilter; // 'all' | 'recent3' | 'recent10'
  final Future<void> Function(String era)? onSelectBangumiEraFilter;
  final String galleryStyle; // 'stacked' | 'flat'
  final String? rankingError;
  final VoidCallback? onRetryRanking;
  final VoidCallback? onSwitchDirect;
  final bool isDirectMode;

  @override
  State<RankingSection> createState() => _RankingSectionState();
}

class _RankingSectionState extends State<RankingSection> {
  String _selectedCat = 'season';
  bool _expandTo50 = false;

  static const _categories = [
    ('season', '本季度排名'),
    ('past', '过去季度'),
    ('all', '总排行'),
    ('movie', '剧场排行'),
  ];

  AnimeSeasonQuarter get _activePastQuarter =>
      widget.selectedPastQuarter ?? AnimeSeasonQuarter.latestCompleted();

  List<AnimeShowcaseItem> get _activePool {
    if (_selectedCat == 'past') {
      return widget.pastItems;
    }
    final pool = switch (_selectedCat) {
      'all' => widget.allItems,
      'movie' => widget.movieItems,
      _ => widget.seasonItems,
    };
    if (pool.isNotEmpty) return pool;
    return widget.allItems.isNotEmpty ? widget.allItems : widget.seasonItems;
  }

  void _pickPastQuarter(AnimeSeasonQuarter quarter) {
    setState(() => _expandTo50 = false);
    widget.onSelectPastQuarter?.call(quarter);
  }

  Widget _buildPastQuarterSelectorBar() {
    final p = AppThemePalette.of(context);
    final currentQ = AnimeSeasonQuarter.current();
    final activeQ = _activePastQuarter;
    final years = AnimeSeasonQuarter.supportedYears();

    return FrostedGlassBox(
      blur: 20,
      borderRadius: BorderRadius.circular(999),
      color: p.glassPill,
      borderColor: p.glassBorder,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 年份下拉选择（当前年回溯至 2010）
          PopupMenuButton<int>(
            tooltip: '选择历史年份（2010年至今）',
            onSelected: (newYear) {
              var targetQ = activeQ.quarter;
              // 若选到当前年且所选季度在未来，自动切回当前年最近已播季度
              while (targetQ > 1 &&
                  AnimeSeasonQuarter(year: newYear, quarter: targetQ)
                      .isAfter(currentQ)) {
                targetQ--;
              }
              _pickPastQuarter(
                AnimeSeasonQuarter(year: newYear, quarter: targetQ),
              );
            },
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            color: p.surfaceElevated,
            constraints: const BoxConstraints(maxHeight: 320),
            itemBuilder: (_) => years
                .map(
                  (y) => PopupMenuItem<int>(
                    value: y,
                    height: 36,
                    child: Text(
                      '$y年',
                      style: RhodesPalette.mono(
                        fontSize: 12.5,
                        fontWeight: y == activeQ.year
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: y == activeQ.year
                            ? p.accentText
                            : p.textPrimary,
                      ),
                    ),
                  ),
                )
                .toList(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
              decoration: BoxDecoration(
                color: p.surfaceSubtle,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${activeQ.year}年',
                    style: RhodesPalette.mono(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: p.textMuted,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),

          // 四季胶囊：冬(1月) / 春(4月) / 夏(7月) / 秋(10月)
          ...[1, 2, 3, 4].map((q) {
            final qObj = AnimeSeasonQuarter(year: activeQ.year, quarter: q);
            final isFuture = qObj.isAfter(currentQ);
            final selected = activeQ.quarter == q;
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: MouseRegion(
                cursor: isFuture
                    ? SystemMouseCursors.forbidden
                    : SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: isFuture ? null : () => _pickPastQuarter(qObj),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4.5,
                    ),
                    decoration: BoxDecoration(
                      color: isFuture
                          ? Colors.transparent
                          : (selected ? p.accent : Colors.transparent),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      qObj.pillLabel,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w600,
                        color: isFuture
                            ? p.textMuted.withValues(alpha: 0.45)
                            : (selected ? p.onAccent : p.textSecondary),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),

          if (widget.isLoadingPastQuarter) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: p.accent,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSortModeToggle() {
    final p = AppThemePalette.of(context);
    final isHeat = widget.sortMode == 'heat';
    return FrostedGlassBox(
      blur: 20,
      borderRadius: BorderRadius.circular(999),
      color: p.glassPill,
      borderColor: p.glassBorder,
      padding: const EdgeInsets.all(3.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _sortModePill(
            label: '人气热度',
            icon: Icons.local_fire_department_rounded,
            active: isHeat,
            onTap: () {
              if (!isHeat) {
                setState(() => _expandTo50 = false);
                widget.onSelectSortMode?.call('heat');
              }
            },
          ),
          const SizedBox(width: 3),
          _sortModePill(
            label: '口碑评分',
            icon: Icons.star_rounded,
            active: !isHeat,
            onTap: () {
              if (isHeat) {
                setState(() => _expandTo50 = false);
                widget.onSelectSortMode?.call('rank');
              }
            },
          ),
          if (widget.isLoadingSortMode) ...[
            const SizedBox(width: 8),
            SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: p.accent,
              ),
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }

  Widget _sortModePill({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5.5),
          decoration: BoxDecoration(
            color: active ? p.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: p.accent.withValues(alpha: 0.22),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13.5,
                color: active ? p.onAccent : p.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? p.onAccent : p.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSourceToggle() {
    final p = AppThemePalette.of(context);
    final isAniList = widget.rankingSource == 'anilist';
    return FrostedGlassBox(
      borderRadius: BorderRadius.circular(999),
      color: p.glassPill,
      borderColor: p.glassBorder,
      padding: const EdgeInsets.all(3.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _sortModePill(
            label: 'Bangumi',
            icon: Icons.auto_awesome_mosaic_rounded,
            active: !isAniList,
            onTap: () {
              if (isAniList) {
                setState(() => _expandTo50 = false);
                widget.onSelectRankingSource?.call('bangumi');
              }
            },
          ),
          const SizedBox(width: 3),
          _sortModePill(
            label: 'AniList',
            icon: Icons.trending_up_rounded,
            active: isAniList,
            onTap: () {
              if (!isAniList) {
                setState(() => _expandTo50 = false);
                widget.onSelectRankingSource?.call('anilist');
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildAniListAllSubModeToggle() {
    final p = AppThemePalette.of(context);
    final isTrending = widget.anilistAllSubMode == 'trending';
    return FrostedGlassBox(
      borderRadius: BorderRadius.circular(999),
      color: p.glassPill,
      borderColor: p.glassBorder,
      padding: const EdgeInsets.all(3.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _sortModePill(
            label: '当下热播',
            icon: Icons.bolt_rounded,
            active: isTrending,
            onTap: () {
              if (!isTrending) {
                setState(() => _expandTo50 = false);
                widget.onSelectAniListAllSubMode?.call('trending');
              }
            },
          ),
          const SizedBox(width: 3),
          _sortModePill(
            label: '人气总榜',
            icon: Icons.leaderboard_rounded,
            active: !isTrending,
            onTap: () {
              if (isTrending) {
                setState(() => _expandTo50 = false);
                widget.onSelectAniListAllSubMode?.call('popularity');
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildBangumiEraToggle() {
    final p = AppThemePalette.of(context);
    const eras = [
      ('recent3', '近 3 年'),
      ('recent10', '近 10 年'),
      ('all', '全历史'),
    ];
    return FrostedGlassBox(
      borderRadius: BorderRadius.circular(999),
      color: p.glassPill,
      borderColor: p.glassBorder,
      padding: const EdgeInsets.all(3.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: eras.map((e) {
          final active = widget.bangumiEraFilter == e.$1;
          return Padding(
            padding: EdgeInsets.only(right: e.$1 == 'all' ? 0 : 3),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () {
                  if (!active) {
                    setState(() => _expandTo50 = false);
                    widget.onSelectBangumiEraFilter?.call(e.$1);
                  }
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: active ? p.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    e.$2,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      color: active ? p.onAccent : p.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final pool = _activePool;
    final top5 = pool.take(5).toList();
    final restAll =
        pool.length > 5 ? pool.sublist(5) : const <AnimeShowcaseItem>[];
    final maxRest = _expandTo50 ? 45 : 15; // ranks 6..50 or 6..20
    final displayRest = restAll.take(maxRest).toList();
    final endRank = 5 + displayRest.length;

    final viewportSize = MediaQuery.sizeOf(context);
    final viewportHeight = viewportSize.height;
    final isCompact = viewportSize.width < 760.0;
    final galleryHeight = isCompact
        ? (viewportHeight * 0.34).clamp(248.0, 306.0)
        : (viewportHeight * 0.52).clamp(400.0, 480.0);
    final isAniList = widget.rankingSource == 'anilist';
    final galleryCategoryKey = _selectedCat == 'past'
        ? 'past_${_activePastQuarter.key}'
        : _selectedCat;
    final galleryResetToken =
        '${widget.rankingSource}_${widget.anilistAllSubMode}_${widget.bangumiEraFilter}_${widget.sortMode}';

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 14 : 28,
        isCompact ? 22 : 36,
        isCompact ? 14 : 28,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section Header + 数据源切换（「AniList 流行」|「Bangumi」）+ 维度/年代/过去季度快选
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 10,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 8,
                children: [
                  FrostedGlassBox(
                    borderRadius: BorderRadius.circular(999),
                    color: p.glassPill,
                    borderColor: p.glassBorder,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 7,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircleAvatar(
                          radius: 5,
                          backgroundColor: p.accent,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '排行',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: p.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _buildSourceToggle(),
                  if (!(isAniList &&
                      _selectedCat == 'all' &&
                      widget.anilistAllSubMode == 'trending'))
                    _buildSortModeToggle(),
                  if (isAniList && _selectedCat == 'all')
                    _buildAniListAllSubModeToggle(),
                  if (!isAniList &&
                      (_selectedCat == 'all' || _selectedCat == 'movie'))
                    _buildBangumiEraToggle(),
                ],
              ),
              if (_selectedCat == 'past') _buildPastQuarterSelectorBar(),
            ],
          ),
          const SizedBox(height: 18),

          // UPPER PART: Left 168px Category Sidebar + Right TOP 01–05 Infinite Carousel Gallery
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 900;

              final sidebar = SizedBox(
                width: wide ? 168 : double.infinity,
                child: wide
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: _categories
                            .map((c) => _buildCatButton(c.$1, c.$2))
                            .toList(),
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _categories
                            .map(
                              (c) => _buildCatButton(
                                c.$1,
                                c.$2,
                                compact: true,
                              ),
                            )
                            .toList(),
                      ),
              );

              final gallery = _RankingCarouselGallery(
                categoryKey: galleryCategoryKey,
                resetToken: galleryResetToken,
                items: top5,
                isLoading: widget.isLoadingSortMode ||
                    (_selectedCat == 'past' && widget.isLoadingPastQuarter),
                galleryHeight: galleryHeight,
                galleryStyle: widget.galleryStyle,
                cacheManager: widget.cacheManager,
                onOpenPlayer: widget.onOpenPlayer,
                onQuickPlay: widget.onQuickPlay,
              );

              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    sidebar,
                    const SizedBox(width: 20),
                    Expanded(child: gallery),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  sidebar,
                  const SizedBox(height: 14),
                  gallery,
                ],
              );
            },
          ),
          const SizedBox(height: 22),

          // LOWER PART: 6 - 50 名 Compact Two-Column Ranked List
          FrostedGlassBox(
            blur: 22,
            borderRadius: BorderRadius.circular(18),
            color: p.glassCard,
            borderColor: p.glassBorder,
            padding: EdgeInsets.all(isCompact ? 14 : 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header Row
                Container(
                  padding: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: p.divider),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.local_fire_department_rounded,
                            size: 18,
                            color: RhodesPalette.accentFlame,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '6 - 50 名',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'SHOWING 06–${endRank.toString().padLeft(2, '0')}',
                            style: RhodesPalette.mono(
                              fontSize: 11,
                              color: p.textMuted,
                            ),
                          ),
                        ],
                      ),
                      if (restAll.length > 15)
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () =>
                                setState(() => _expandTo50 = !_expandTo50),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: p.surfaceElevated,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: p.borderSubtle,
                                ),
                              ),
                              child: Text(
                                _expandTo50 ? '收起列表 (至20名)' : '展开更多 (至50名)',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: p.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                if (displayRest.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: (widget.rankingError != null && pool.isEmpty)
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '榜单加载失败：${widget.rankingError}',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: p.isDark
                                        ? const Color(0xFFFCA5A5)
                                        : const Color(0xFFDC2626),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '当前网络模式：${ProxyHttpClient.describeNetworkMode()}',
                                  style: RhodesPalette.mono(
                                    fontSize: 11,
                                    color: p.textMuted,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    if (widget.onRetryRanking != null)
                                      ElevatedButton.icon(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: p.accent,
                                          foregroundColor: p.onAccent,
                                          elevation: 0,
                                          shape: const StadiumBorder(),
                                        ),
                                        onPressed: widget.onRetryRanking,
                                        icon: const Icon(
                                          Icons.refresh_rounded,
                                          size: 15,
                                        ),
                                        label: const Text(
                                          '重试',
                                          style: TextStyle(fontSize: 12),
                                        ),
                                      ),
                                    if (!widget.isDirectMode &&
                                        widget.onSwitchDirect != null)
                                      OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: p.textPrimary,
                                          side: BorderSide(color: p.cardBorder),
                                          shape: const StadiumBorder(),
                                        ),
                                        onPressed: widget.onSwitchDirect,
                                        icon: const Icon(
                                          Icons.bolt_rounded,
                                          size: 15,
                                        ),
                                        label: const Text(
                                          '切至纯直连',
                                          style: TextStyle(fontSize: 12),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            )
                          : Text(
                              '正在同步更多榜单条目...',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: p.textMuted,
                              ),
                            ),
                    ),
                  )
                else
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final cols = constraints.maxWidth >= 740 ? 2 : 1;
                      const colGap = 28.0;
                      final itemW =
                          (constraints.maxWidth - (cols - 1) * colGap) / cols;

                      return Wrap(
                        spacing: colGap,
                        runSpacing: 8,
                        children: List.generate(displayRest.length, (i) {
                          final rank = 6 + i;
                          final item = displayRest[i];
                          return SizedBox(
                            width: itemW,
                            child: _CompactRankRow(
                              rank: rank,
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
        ],
      ),
    );
  }

  Widget _buildCatButton(String key, String label, {bool compact = false}) {
    final p = AppThemePalette.of(context);
    final active = _selectedCat == key;
    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 0 : 10),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () {
            if (_selectedCat == key) return;
            setState(() => _selectedCat = key);
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: active ? p.accent : p.glassPill,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: active ? p.accent : p.glassBorder,
              ),
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: p.accent.withValues(alpha: 0.22),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? p.onAccent : p.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// TOP 01–05 无限循环画廊（支持「层叠纵深」与「平铺分离」双风格，完整保留首尾无缝循环）
class _RankingCarouselGallery extends StatefulWidget {
  const _RankingCarouselGallery({
    required this.categoryKey,
    this.resetToken = '',
    required this.items,
    this.isLoading = false,
    required this.galleryHeight,
    required this.galleryStyle,
    required this.cacheManager,
    required this.onOpenPlayer,
    this.onQuickPlay,
  });

  final String categoryKey;
  final String resetToken;
  final List<AnimeShowcaseItem> items;
  final bool isLoading;
  final double galleryHeight;
  final String galleryStyle; // 'stacked' | 'flat'
  final TempCacheManager cacheManager;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final ValueChanged<AnimeShowcaseItem>? onQuickPlay;

  @override
  State<_RankingCarouselGallery> createState() =>
      _RankingCarouselGalleryState();
}

class _RankingCarouselGalleryState extends State<_RankingCarouselGallery>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animController;
  Animation<double>? _posAnimation;

  /// 连续虚拟位置（ValueNotifier 局部驱动，滑动与切换零整页 setState 重绘）
  final ValueNotifier<double> _posNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<bool> _galleryHoverNotifier = ValueNotifier<bool>(false);
  DateTime _lastWheelStepAt = DateTime.fromMillisecondsSinceEpoch(0);

  double get _position => _posNotifier.value;
  set _position(double v) => _posNotifier.value = v;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: AppMotion.carouselStep,
    )..addListener(() {
        final anim = _posAnimation;
        if (anim != null && mounted) {
          _posNotifier.value = anim.value;
        }
      });
  }

  @override
  void didUpdateWidget(covariant _RankingCarouselGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    final categoryChanged = widget.categoryKey != oldWidget.categoryKey ||
        widget.resetToken != oldWidget.resetToken;
    if (categoryChanged) {
      if (widget.items.length >= 3) {
        final target = shortestCarouselTarget(_position, 0, widget.items.length);
        if ((target - _position).abs() < 0.01) {
          _animController.stop();
          _position = 0.0;
        } else {
          _animateToVirtual(target, normalizeAfter: true);
        }
      } else {
        _animController.stop();
        _position = 0.0;
      }
    } else if (widget.items.length < 3 && widget.items.isNotEmpty) {
      _position = _position.clamp(0.0, (widget.items.length - 1).toDouble());
    }
  }

  @override
  void dispose() {
    _animController.dispose();
    _posNotifier.dispose();
    _galleryHoverNotifier.dispose();
    super.dispose();
  }

  void _animateToVirtual(
    double targetVirtual, {
    Duration duration = AppMotion.carouselStep,
    bool normalizeAfter = false,
  }) {
    final count = widget.items.length;
    if (count <= 1) return;
    final clampedTarget =
        count >= 3 ? targetVirtual : targetVirtual.clamp(0.0, (count - 1).toDouble());

    _animController.stop();
    _animController.duration = duration;
    _posAnimation = Tween<double>(
      begin: _position,
      end: clampedTarget,
    ).animate(
      CurvedAnimation(
        parent: _animController,
        curve: AppMotion.snappyCurve,
      ),
    );
    _animController.forward(from: 0.0).whenComplete(() {
      if (!mounted) return;
      if (normalizeAfter && count >= 3) {
        final real = wrapCarouselIndex(_position.round(), count);
        _position = real.toDouble();
      } else if (count >= 3 && _position.abs() > 1000) {
        final real = wrapCarouselIndex(_position.round(), count);
        _position = real.toDouble();
      }
    });
  }

  void _stepBy(int delta) {
    final count = widget.items.length;
    if (count <= 1) return;
    final base = _position.round();
    final next = base + delta;
    if (count < 3 && (next < 0 || next >= count)) return;
    _animateToVirtual(next.toDouble());
  }

  void _animateToRealIndex(int targetReal) {
    final count = widget.items.length;
    if (count <= 1) return;
    final targetVirtual = shortestCarouselTarget(_position, targetReal, count);
    _animateToVirtual(targetVirtual);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dx = event.scrollDelta.dx;
    final dy = event.scrollDelta.dy;
    // 仅拦截横向滚轮/触控板横滑，绝不抢占页面正常的纵向滚动
    if (dx.abs() <= dy.abs() || dx.abs() < 12) return;
    final now = DateTime.now();
    if (now.difference(_lastWheelStepAt).inMilliseconds < 240) return;
    _lastWheelStepAt = now;
    _stepBy(dx > 0 ? 1 : -1);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (widget.isLoading || items.isEmpty) {
      final p = AppThemePalette.of(context);
      return Container(
        height: widget.galleryHeight,
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: p.glassBorder),
        ),
        alignment: Alignment.center,
        child: widget.isLoading
            ? CircularProgressIndicator(
                color: p.accent,
              )
            : Text(
                '正在同步纯正日番榜单...',
                style: TextStyle(
                  fontSize: 13,
                  color: p.textMuted,
                ),
              ),
      );
    }

    final count = items.length;
    final loop = count >= 3;
    final isFlat = widget.galleryStyle == 'flat';

    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: _posNotifier,
        builder: (context, pos, _) {
          final activeRealIndex = wrapCarouselIndex(pos.round(), count);
          final slots = sortedStackedVirtualSlots(pos, count);

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MouseRegion(
                onEnter: (_) => _galleryHoverNotifier.value = true,
                onExit: (_) => _galleryHoverNotifier.value = false,
                child: Listener(
                  onPointerSignal: _handlePointerSignal,
                  child: SizedBox(
                    width: double.infinity,
                    height: widget.galleryHeight,
                    child: LayoutBuilder(
                      builder: (context, stageBox) {
                        final stageWidth = stageBox.maxWidth;
                        final stageHeight = widget.galleryHeight;
                        final cardWidth = stageWidth >= 580
                            ? (isFlat
                                ? (stageWidth * 0.56).clamp(520.0, 760.0)
                                : (stageWidth * 0.52).clamp(540.0, 740.0))
                            : math.max(264.0, stageWidth - 28.0);
                        final cardHeight = stageWidth >= 580
                            ? (stageHeight - 24.0).clamp(360.0, 440.0)
                            : (stageHeight - 16.0).clamp(224.0, 320.0);
                        final stepX = isFlat
                            ? (cardWidth * 0.96 + 24.0)
                            : (cardWidth * 0.56);

                        final canPrev = loop || activeRealIndex > 0;
                        final canNext = loop || activeRealIndex < count - 1;

                        return ClipRect(
                          clipper: const _HorizontalOnlyClipper(),
                          child: SizedBox(
                            width: stageWidth,
                            height: stageHeight,
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onHorizontalDragStart: (_) {
                                _animController.stop();
                              },
                              onHorizontalDragUpdate: (details) {
                                final deltaPx = details.primaryDelta ?? 0.0;
                                if (deltaPx == 0.0 || stepX <= 1.0) return;
                                var next = _position - (deltaPx / stepX);
                                if (!loop) {
                                  next = next.clamp(-0.22, (count - 1) + 0.22);
                                }
                                _position = next;
                              },
                              onHorizontalDragEnd: (details) {
                                final v = details.primaryVelocity ?? 0.0;
                                double target;
                                if (v < -240) {
                                  target = (_position + 0.45).ceilToDouble();
                                } else if (v > 240) {
                                  target = (_position - 0.45).floorToDouble();
                                } else {
                                  target = _position.roundToDouble();
                                }
                                _animateToVirtual(
                                  target,
                                  duration: AppMotion.carouselStep,
                                );
                              },
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  for (final virtualIdx in slots)
                                    _buildStackedCardSlot(
                                      virtualIdx: virtualIdx,
                                      items: items,
                                      isFlat: isFlat,
                                      stageWidth: stageWidth,
                                      stageHeight: stageHeight,
                                      cardWidth: cardWidth,
                                      cardHeight: cardHeight,
                                      stepX: stepX,
                                    ),

                                  // Left / Right Edge Hover Arrows (独立 ValueListenableBuilder)
                                  Positioned(
                                    left: 12,
                                    top: (stageHeight - 42) / 2,
                                    child: ValueListenableBuilder<bool>(
                                      valueListenable: _galleryHoverNotifier,
                                      builder: (_, hovered, child) =>
                                          AnimatedOpacity(
                                        duration: AppMotion.micro,
                                        curve: AppMotion.snappyCurve,
                                        opacity: hovered && canPrev ? 1.0 : 0.0,
                                        child: IgnorePointer(
                                          ignoring: !(hovered && canPrev),
                                          child: child,
                                        ),
                                      ),
                                      child: _GalleryArrowButton(
                                        icon: Icons.chevron_left_rounded,
                                        tooltip: '上一名',
                                        onTap: () => _stepBy(-1),
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    right: 12,
                                    top: (stageHeight - 42) / 2,
                                    child: ValueListenableBuilder<bool>(
                                      valueListenable: _galleryHoverNotifier,
                                      builder: (_, hovered, child) =>
                                          AnimatedOpacity(
                                        duration: AppMotion.micro,
                                        curve: AppMotion.snappyCurve,
                                        opacity: hovered && canNext ? 1.0 : 0.0,
                                        child: IgnorePointer(
                                          ignoring: !(hovered && canNext),
                                          child: child,
                                        ),
                                      ),
                                      child: _GalleryArrowButton(
                                        icon: Icons.chevron_right_rounded,
                                        tooltip: '下一名',
                                        onTap: () => _stepBy(1),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),

              // Bottom Rank Index Pills: 01 02 03 04 05
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(count, (idx) {
                  final active = idx == activeRealIndex;
                  final label = (idx + 1).toString().padLeft(2, '0');
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: _RankIndexPill(
                      label: label,
                      active: active,
                      onTap: () => _animateToRealIndex(idx),
                    ),
                  );
                }),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildStackedCardSlot({
    required int virtualIdx,
    required List<AnimeShowcaseItem> items,
    required bool isFlat,
    required double stageWidth,
    required double stageHeight,
    required double cardWidth,
    required double cardHeight,
    required double stepX,
  }) {
    final count = items.length;
    final realIdx = wrapCarouselIndex(virtualIdx, count);
    final item = items[realIdx];

    final delta = virtualIdx - _position;
    final absD = delta.abs();

    // 层叠模式：中心 1.0 / ±1 0.85 / opacity 0.82；平铺模式：中心 1.0 / ±1 0.92 / opacity 0.76
    final scale = isFlat
        ? (1.0 - absD * 0.08).clamp(0.84, 1.0)
        : (1.0 - absD * 0.15).clamp(0.72, 1.0);
    final sideOpacity = isFlat ? 0.76 : 0.82;
    final double opacity;
    if (absD <= 1.0) {
      opacity = lerpDouble(1.0, sideOpacity, absD)!;
    } else {
      final t = ((absD - 1.0) / 1.2).clamp(0.0, 1.0);
      opacity = lerpDouble(sideOpacity, 0.0, t)!;
    }

    final cardLeft = (stageWidth - cardWidth) / 2 + delta * stepX;
    final cardTop = (stageHeight - cardHeight) / 2;

    final focusAmount = (1.0 - absD).clamp(0.0, 1.0);
    final isCentered = absD < 0.35;
    final isInteractive = absD < 1.55;

    return Positioned(
      key: ValueKey('stacked_${widget.categoryKey}_v$virtualIdx'),
      left: cardLeft,
      top: cardTop,
      width: cardWidth,
      height: cardHeight,
      child: IgnorePointer(
        ignoring: !isInteractive,
        child: Transform.scale(
          scale: scale,
          alignment: Alignment.center,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: _CarouselRankCard(
              rankIndex: realIdx,
              item: item,
              isCentered: isCentered,
              focusAmount: focusAmount,
              cacheManager: widget.cacheManager,
              onTapCard: () {
                if (isCentered) {
                  widget.onOpenPlayer(item);
                } else {
                  _animateToVirtual(virtualIdx.toDouble());
                }
              },
              onPlay: () {
                if (isCentered) {
                  (widget.onQuickPlay ?? widget.onOpenPlayer)(item);
                } else {
                  _animateToVirtual(virtualIdx.toDouble());
                }
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 仅裁切画廊左右边界，避免外侧卡片溢出左侧栏，同时完整保留中心卡片上下悬浮投影
class _HorizontalOnlyClipper extends CustomClipper<Rect> {
  const _HorizontalOnlyClipper();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, -48, size.width, size.height + 48);

  @override
  bool shouldReclip(covariant CustomClipper<Rect> oldClipper) => false;
}

class _GalleryArrowButton extends StatefulWidget {
  const _GalleryArrowButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_GalleryArrowButton> createState() => _GalleryArrowButtonState();
}

class _GalleryArrowButtonState extends State<_GalleryArrowButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hovered
                  ? p.accent.withValues(alpha: 0.94)
                  : const Color(0xC90F172A),
              border: Border.all(
                color: _hovered
                    ? p.accent
                    : Colors.white.withValues(alpha: 0.28),
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x2E0F172A),
                  blurRadius: 14,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: 26,
              color: _hovered ? p.onAccent : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _RankIndexPill extends StatefulWidget {
  const _RankIndexPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_RankIndexPill> createState() => _RankIndexPillState();
}

class _RankIndexPillState extends State<_RankIndexPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.symmetric(
            horizontal: widget.active ? 18 : 12,
            vertical: 6,
          ),
          decoration: BoxDecoration(
            color: widget.active
                ? p.accent
                : (_hovered ? p.surfaceElevated : p.glassPill),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: widget.active
                  ? p.accent
                  : (_hovered
                      ? p.accent.withValues(alpha: 0.45)
                      : p.glassBorder),
            ),
            boxShadow: widget.active
                ? [
                    BoxShadow(
                      color: p.accent.withValues(alpha: 0.24),
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Text(
            widget.label,
            style: RhodesPalette.mono(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: widget.active
                  ? p.onAccent
                  : (_hovered ? p.accentText : p.textMuted),
            ),
          ),
        ),
      ),
    );
  }
}

/// 单张轮播卡片：全幅氛围模糊底图 + 左侧完整 2:3 原比例竖版海报 + 右侧高对比信息区
class _CarouselRankCard extends StatefulWidget {
  const _CarouselRankCard({
    required this.rankIndex,
    required this.item,
    required this.isCentered,
    required this.focusAmount,
    required this.cacheManager,
    required this.onTapCard,
    required this.onPlay,
  });

  final int rankIndex;
  final AnimeShowcaseItem item;
  final bool isCentered;
  final double focusAmount;
  final TempCacheManager cacheManager;
  final VoidCallback onTapCard;
  final VoidCallback onPlay;

  @override
  State<_CarouselRankCard> createState() => _CarouselRankCardState();
}

class _CarouselRankCardState extends State<_CarouselRankCard> {
  bool _hovered = false;

  List<String> _extractTags(Work work) {
    const skip = {
      'all',
      'season',
      'seasonal',
      'past',
      'top',
      'movie',
      'calendar',
      'local',
    };
    return work.categories.where((c) => !skip.contains(c)).take(3).toList();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final work = widget.item.work;
    final rankStr = (widget.rankIndex + 1).toString().padLeft(2, '0');
    final posterUrl = work.hasPoster ? work.posterUrl : work.bannerUrl;
    final tags = _extractTags(work);
    final focus = widget.focusAmount.clamp(0.0, 1.0);
    final sideDimAlpha =
        ((1.0 - focus) * (_hovered && !widget.isCentered ? 0.14 : 0.26))
            .clamp(0.0, 0.30);

    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTapCard,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              boxShadow: widget.isCentered
                  ? const [
                      BoxShadow(
                        color: Color(0x52000000),
                        blurRadius: 26,
                        offset: Offset(0, 12),
                      ),
                    ]
                  : const [
                      BoxShadow(
                        color: Color(0x28000000),
                        blurRadius: 14,
                        offset: Offset(0, 6),
                      ),
                    ],
            ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Ambient Blurred Poster Backdrop (RepaintBoundary 缓存模糊底图，滑动零重算)
                Positioned.fill(
                  child: RepaintBoundary(
                    child: ClipRect(
                      child: ImageFiltered(
                        imageFilter: ImageFilter.blur(
                          sigmaX: 28,
                          sigmaY: 28,
                          tileMode: TileMode.clamp,
                        ),
                        child: Transform.scale(
                          scale: 1.14,
                          child: RhodesCachedImage(
                            url: posterUrl,
                            cacheManager: widget.cacheManager,
                            width: double.infinity,
                            height: double.infinity,
                            cacheWidth: AppMotion.coverBlurBackdropCacheWidth,
                            fit: BoxFit.cover,
                            alignment: Alignment.center,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // Smooth Dark Gradient Overlay (rgba(15,23,42,0.52) -> rgba(15,23,42,0.84))
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        stops: [0.0, 0.48, 1.0],
                        colors: [
                          Color.fromRGBO(15, 23, 42, 0.52),
                          Color.fromRGBO(15, 23, 42, 0.72),
                          Color.fromRGBO(15, 23, 42, 0.84),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: Colors.white.withValues(
                          alpha: widget.isCentered && _hovered ? 0.36 : 0.18,
                        ),
                      ),
                    ),
                  ),
                ),

                // 2. Foreground: Left Complete 2:3 Portrait Poster + Right Info Column
                Padding(
                  padding: EdgeInsets.all(
                    MediaQuery.sizeOf(context).width < 600 ? 12 : 20,
                  ),
                  child: LayoutBuilder(
                    builder: (context, inner) {
                      final isTiny = inner.maxWidth < 400;
                      final maxPosterH = inner.maxHeight;
                      final idealPosterW = maxPosterH * (2 / 3);
                      final posterW = math.min(
                        idealPosterW,
                        inner.maxWidth * (isTiny ? 0.36 : 0.42),
                      );
                      final posterH = math.min(maxPosterH, posterW * 1.5);
                      final compactText = inner.maxWidth < 520;

                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          // Complete Uncropped 2:3 Portrait Poster
                          AnimatedScale(
                            duration: const Duration(milliseconds: 240),
                            curve: Curves.easeOutCubic,
                            scale: widget.isCentered && _hovered ? 1.02 : 1.0,
                            child: Container(
                              width: posterW,
                              height: posterH,
                              decoration: BoxDecoration(
                                borderRadius:
                                    BorderRadius.circular(isTiny ? 10 : 14),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.24),
                                ),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x52000000),
                                    blurRadius: 20,
                                    offset: Offset(0, 10),
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius:
                                    BorderRadius.circular(isTiny ? 9.2 : 13.2),
                                child: RhodesCachedImage(
                                  url: posterUrl,
                                  cacheManager: widget.cacheManager,
                                  width: posterW,
                                  height: posterH,
                                  cacheWidth: 420,
                                  fit: BoxFit.cover,
                                  alignment: Alignment.center,
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: isTiny ? 12 : (compactText ? 16 : 24)),

                          // Right Vertically Centered Info Column
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Minimal Badges Row: TOP 01 + Score + Episodes + Tags
                                Wrap(
                                  spacing: isTiny ? 5 : 8,
                                  runSpacing: isTiny ? 4 : 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: isTiny ? 7 : 10,
                                        vertical: isTiny ? 2.5 : 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: p.accent,
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        'TOP $rankStr',
                                        style: RhodesPalette.mono(
                                          fontSize: isTiny ? 10 : 11.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.6,
                                          color: p.onAccent,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: isTiny ? 7 : 9,
                                        vertical: isTiny ? 2.5 : 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.white
                                            .withValues(alpha: 0.14),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: Border.all(
                                          color: Colors.white
                                              .withValues(alpha: 0.16),
                                        ),
                                      ),
                                      child: Text(
                                        '★ ${work.score}',
                                        style: RhodesPalette.mono(
                                          fontSize: isTiny ? 10 : 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: const Color(0xFFFCD34D),
                                        ),
                                      ),
                                    ),
                                    if (!isTiny) ...[
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white
                                              .withValues(alpha: 0.11),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          '全${work.totalEpisodes}集',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.white
                                                .withValues(alpha: 0.90),
                                          ),
                                        ),
                                      ),
                                      ...tags.map(
                                        (tag) => Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 9,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.white
                                                .withValues(alpha: 0.10),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            tag,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Colors.white
                                                  .withValues(alpha: 0.84),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                SizedBox(height: isTiny ? 8 : 14),

                                // Large Bold White Title (max 2 lines)
                                Text(
                                  work.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize:
                                        isTiny ? 16 : (compactText ? 21 : 26),
                                    fontWeight: FontWeight.w800,
                                    height: 1.22,
                                    color: Colors.white,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                SizedBox(height: isTiny ? 6 : 12),

                                // 2–4 Lines Crisp Synopsis
                                Builder(
                                  builder: (_) {
                                    final cleanCn = sanitizeChineseSummary(
                                      work.description,
                                    );
                                    return Text(
                                      cleanCn.isNotEmpty
                                          ? cleanCn
                                          : '暂未收录中文简介，点击查看完整档案',
                                      maxLines:
                                          isTiny ? 2 : (compactText ? 3 : 4),
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: isTiny
                                            ? 11.5
                                            : (compactText ? 12.5 : 13.5),
                                        height: 1.48,
                                        color: Colors.white.withValues(
                                          alpha: cleanCn.isNotEmpty ? 0.84 : 0.66,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                SizedBox(height: isTiny ? 10 : 20),

                                // Clean Primary CTA Button
                                ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: p.accent,
                                    foregroundColor: p.onAccent,
                                    elevation: 0,
                                    shadowColor: Colors.transparent,
                                    shape: const StadiumBorder(),
                                    padding: EdgeInsets.symmetric(
                                      horizontal: isTiny ? 14 : 22,
                                      vertical: isTiny ? 8 : 13,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: widget.onPlay,
                                  icon: Icon(
                                    Icons.play_arrow_rounded,
                                    size: isTiny ? 16 : 19,
                                  ),
                                  label: Text(
                                    '立即观看',
                                    style: TextStyle(
                                      fontSize: isTiny ? 12 : 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),

                // 3. 两侧后层卡片轻度暗化蒙版（突出中间主卡片视觉焦点，悬停时微微提亮）
                if (sideDimAlpha > 0.005)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: Color.fromRGBO(15, 23, 42, sideDimAlpha),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class _CompactRankRow extends StatefulWidget {
  const _CompactRankRow({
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
  State<_CompactRankRow> createState() => _CompactRankRowState();
}

class _CompactRankRowState extends State<_CompactRankRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final work = widget.item.work;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            color: _hovered
                ? p.surfaceElevated.withValues(alpha: p.isDark ? 0.92 : 0.88)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              // Bold Muted Tabular Rank Number
              SizedBox(
                width: 42,
                child: Text(
                  '${widget.rank}',
                  textAlign: TextAlign.center,
                  style: RhodesPalette.mono(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: _hovered
                        ? p.accentText
                        : p.textMuted.withValues(alpha: 0.65),
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // Crisp Vertical Mini Poster (48x66)
              Container(
                width: 48,
                height: 66,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: p.glassBorder,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: p.shadowColor.withValues(alpha: 0.14),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(7.5),
                  child: RhodesCachedImage(
                    url: work.hasPoster ? work.posterUrl : work.bannerUrl,
                    cacheManager: widget.cacheManager,
                    cacheWidth: 120,
                    fit: BoxFit.cover,
                    alignment: const Alignment(0, -0.15),
                  ),
                ),
              ),
              const SizedBox(width: 14),

              // Title + Compact Year / Episodes & Amber Score
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      work.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: _hovered ? p.accentText : p.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const Icon(
                          Icons.local_fire_department_rounded,
                          size: 14,
                          color: RhodesPalette.accentFlame,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '${work.year} · 全${work.totalEpisodes}集',
                          style: TextStyle(
                            fontSize: 12,
                            color: p.textMuted,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Text(
                          '★ ${work.score}',
                          style: RhodesPalette.mono(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.accentAmber,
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
    );
  }
}
