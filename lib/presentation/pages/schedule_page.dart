import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/services/bangumi_service.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/anime_grid_card.dart';

/// SECTION 2: V3.8 更新表 — 全历史季度选择器（2010年至今）+ 全部/周一～周日 + 仅日番/全部开关 + 5/6/7/8 列密度切换
class ScheduleSection extends StatefulWidget {
  const ScheduleSection({
    super.key,
    required this.calendarItems,
    required this.calendarItemsAll,
    required this.cacheManager,
    required this.preferredColumns,
    required this.seamlessFadeCardEnabled,
    required this.seamlessFadeHeightRatio,
    required this.onChangeColumns,
    required this.onLoadSeason,
    required this.onOpenPlayer,
  });

  final List<AnimeShowcaseItem> calendarItems;
  final List<AnimeShowcaseItem> calendarItemsAll;
  final TempCacheManager cacheManager;
  final int preferredColumns; // 5 | 6 | 7 | 8
  final bool seamlessFadeCardEnabled;
  final double seamlessFadeHeightRatio; // 0.10 ~ 0.35
  final ValueChanged<int> onChangeColumns;
  final Future<List<AnimeShowcaseItem>> Function(
    AnimeSeasonQuarter? quarter, {
    required bool onlyJapanese,
  }) onLoadSeason;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<ScheduleSection> createState() => _ScheduleSectionState();
}

class _ScheduleSectionState extends State<ScheduleSection> {
  static const _weekdays = [
    (-1, '全部'),
    (1, '周一'),
    (2, '周二'),
    (3, '周三'),
    (4, '周四'),
    (5, '周五'),
    (6, '周六'),
    (0, '周日'),
  ];

  AnimeSeasonQuarter? _selectedQuarter; // null = 当季新番
  bool _onlyJapanese = true; // 默认锁死「仅日番」
  late int _selectedDay;
  late final int _todayDay;
  List<AnimeShowcaseItem>? _overrideSeasonItems;
  bool _loadingSeason = false;

  String get _selectedSeasonLabel =>
      _selectedQuarter == null ? '当季新番' : _selectedQuarter!.shortLabel;

  @override
  void initState() {
    super.initState();
    _todayDay = DateTime.now().weekday % 7;
    _selectedDay = _todayDay;
  }

  Future<void> _selectQuarter(AnimeSeasonQuarter? quarter) async {
    setState(() {
      _selectedQuarter = quarter;
      _loadingSeason = quarter != null;
      // 切换历史季度默认切到「全部」一览整季新番，切回当季新番恢复今日星期
      _selectedDay = quarter == null ? _todayDay : -1;
    });
    if (quarter == null) {
      setState(() {
        _overrideSeasonItems = null;
        _loadingSeason = false;
      });
      return;
    }
    final list = await widget.onLoadSeason(
      quarter,
      onlyJapanese: _onlyJapanese,
    );
    if (!mounted || _selectedQuarter != quarter) return;
    setState(() {
      _overrideSeasonItems = list;
      _loadingSeason = false;
    });
  }

  Future<void> _toggleOnlyJapanese(bool onlyJp) async {
    if (_onlyJapanese == onlyJp) return;
    setState(() {
      _onlyJapanese = onlyJp;
      _loadingSeason = _selectedQuarter != null;
    });
    if (_selectedQuarter == null) return;
    final target = _selectedQuarter;
    final list = await widget.onLoadSeason(target, onlyJapanese: onlyJp);
    if (!mounted || _selectedQuarter != target || _onlyJapanese != onlyJp) {
      return;
    }
    setState(() {
      _overrideSeasonItems = list;
      _loadingSeason = false;
    });
  }

  Future<void> _openHistoricalQuarterPicker() async {
    final currentQ = AnimeSeasonQuarter.current();
    final years = AnimeSeasonQuarter.supportedYears();
    int pickerYear = _selectedQuarter?.year ?? currentQ.year;

    final result = await showDialog<_QuarterPickResult>(
      context: context,
      barrierColor: const Color(0x450F172A),
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return Dialog(
              backgroundColor: Colors.transparent,
              elevation: 0,
              insetPadding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: FrostedGlassBox(
                  blur: 24,
                  borderRadius: BorderRadius.circular(20),
                  color: const Color(0xF5F8FAFC),
                  borderColor: Colors.white,
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x301C242B),
                      blurRadius: 36,
                      offset: Offset(0, 14),
                    ),
                  ],
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 弹窗标题栏
                      Row(
                        children: [
                          const Icon(
                            Icons.calendar_month_rounded,
                            size: 18,
                            color: RhodesPalette.accentCyanDark,
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            '选择更新表季度',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '2010 – ${currentQ.year}',
                            style: RhodesPalette.mono(
                              fontSize: 11,
                              color: RhodesPalette.textMuted,
                            ),
                          ),
                          const Spacer(),
                          InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () => Navigator.of(dialogCtx).pop(),
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: RhodesPalette.textMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 顶部快捷项：当季新番
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => Navigator.of(dialogCtx)
                              .pop(const _QuarterPickResult(null)),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            decoration: BoxDecoration(
                              color: _selectedQuarter == null
                                  ? RhodesPalette.accentCyan
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(13),
                              border: Border.all(
                                color: _selectedQuarter == null
                                    ? RhodesPalette.accentCyan
                                    : const Color(0xFFE2E8F0),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.bolt_rounded,
                                  size: 17,
                                  color: _selectedQuarter == null
                                      ? Colors.white
                                      : RhodesPalette.accentCyanDark,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '当季新番（实时放送表）',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: _selectedQuarter == null
                                        ? Colors.white
                                        : RhodesPalette.textMain,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  '默认',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: _selectedQuarter == null
                                        ? Colors.white.withValues(alpha: 0.9)
                                        : RhodesPalette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // 年份快选（当前年回溯至 2010）
                      Text(
                        '历史年份',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 146),
                        child: SingleChildScrollView(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: years.map((y) {
                              final selected = y == pickerYear;
                              return MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () =>
                                      setDialogState(() => pickerYear = y),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 140),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? RhodesPalette.textMain
                                          : Colors.white,
                                      borderRadius: BorderRadius.circular(9),
                                      border: Border.all(
                                        color: selected
                                            ? RhodesPalette.textMain
                                            : const Color(0xFFE2E8F0),
                                      ),
                                    ),
                                    child: Text(
                                      '$y',
                                      style: RhodesPalette.mono(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: selected
                                            ? Colors.white
                                            : RhodesPalette.textMain,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // 该年份的四季快选（冬1月 / 春4月 / 夏7月 / 秋10月）
                      Text(
                        '$pickerYear 年季度',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [1, 2, 3, 4].map((q) {
                          final qObj =
                              AnimeSeasonQuarter(year: pickerYear, quarter: q);
                          final isFuture = qObj.isAfter(currentQ);
                          final isActive = _selectedQuarter == qObj;
                          return Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(right: q == 4 ? 0 : 8),
                              child: MouseRegion(
                                cursor: isFuture
                                    ? SystemMouseCursors.forbidden
                                    : SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: isFuture
                                      ? null
                                      : () => Navigator.of(dialogCtx)
                                          .pop(_QuarterPickResult(qObj)),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 11,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isFuture
                                          ? const Color(0xFFF1F5F9)
                                          : (isActive
                                              ? RhodesPalette.accentCyan
                                              : Colors.white),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: isFuture
                                            ? const Color(0xFFE2E8F0)
                                            : (isActive
                                                ? RhodesPalette.accentCyan
                                                : const Color(0xFFD5E0EC)),
                                      ),
                                    ),
                                    child: Column(
                                      children: [
                                        Text(
                                          '${qObj.seasonChar}番',
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: isFuture
                                                ? RhodesPalette.textPlaceholder
                                                : (isActive
                                                    ? Colors.white
                                                    : RhodesPalette.textMain),
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          qObj.monthTag,
                                          style: RhodesPalette.mono(
                                            fontSize: 10.5,
                                            color: isFuture
                                                ? RhodesPalette.textPlaceholder
                                                : (isActive
                                                    ? Colors.white
                                                        .withValues(alpha: 0.88)
                                                    : RhodesPalette.textMuted),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );

    if (result != null) {
      await _selectQuarter(result.quarter);
    }
  }

  @override
  Widget build(BuildContext context) {
    final baseCalendar =
        _onlyJapanese ? widget.calendarItems : widget.calendarItemsAll;
    final sourcePool =
        _selectedQuarter == null ? baseCalendar : (_overrideSeasonItems ?? const []);
    final items = _selectedDay == -1
        ? sourcePool
        : sourcePool.where((a) => a.work.airDay == _selectedDay).toList();
    final dayLabel = _weekdays
        .firstWhere((d) => d.$1 == _selectedDay, orElse: () => (-1, '全部'))
        .$2;

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 30, 28, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row: '更新表' Pill + 全历史季度选择器 + Summary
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
                  // 全历史年份 + 季度选择器按钮
                  Tooltip(
                    message: '切换当季或任意历史季度（2010年至今）',
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: _openHistoricalQuarterPicker,
                        child: FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(999),
                          color: _selectedQuarter != null
                              ? RhodesPalette.accentCyan.withValues(alpha: 0.14)
                              : const Color(0xD6FFFFFF),
                          borderColor: _selectedQuarter != null
                              ? RhodesPalette.accentCyan.withValues(alpha: 0.55)
                              : const Color(0xD9FFFFFF),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 7,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _selectedSeasonLabel,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: _selectedQuarter != null
                                      ? RhodesPalette.accentCyanDark
                                      : RhodesPalette.textMain,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 17,
                                color: _selectedQuarter != null
                                    ? RhodesPalette.accentCyanDark
                                    : RhodesPalette.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Text(
                '$_selectedSeasonLabel · ${_onlyJapanese ? "仅日番" : "全地区"} · $dayLabel ${items.length} 部',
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
                // Top Row: 全部 + 周一～周日 (Left) + 仅日番/全部 + 排版密度 5/6/7/8 (Right)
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
                            final isToday =
                                _selectedQuarter == null && d.$1 == _todayDay;
                            return MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () =>
                                    setState(() => _selectedDay = d.$1),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 13,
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
                      const SizedBox(width: 10),

                      // V3.8 极简开关：仅日番 / 全部（默认仅日番）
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
                          children: [
                            _buildRegionChip('仅日番', true),
                            _buildRegionChip('全部', false),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),

                      // 复用统一排版密度选择器：大(5列) / 中(6列) / 小(7列) / 紧凑(8列)
                      GridDensitySelector(
                        preferredColumns: widget.preferredColumns,
                        onChangeColumns: widget.onChangeColumns,
                      ),
                    ],
                  ),
                ),

                // Responsive 5/6/7/8-Column Poster Grid (Unified Component)
                Padding(
                  padding: const EdgeInsets.all(22),
                  child: _loadingSeason
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 48),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: RhodesPalette.accentCyan,
                            ),
                          ),
                        )
                      : items.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 44),
                              child: Center(
                                child: Text(
                                  sourcePool.isEmpty
                                      ? '正在同步 Bangumi 番剧更新表...'
                                      : '该筛选条件下暂无番剧，可切换其他星期或「全部」查看',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: RhodesPalette.textMuted,
                                  ),
                                ),
                              ),
                            )
                          : ResponsiveAnimePosterGrid(
                              items: items
                                  .take(_selectedDay == -1 ? 48 : 24)
                                  .toList(),
                              cacheManager: widget.cacheManager,
                              preferredColumns: widget.preferredColumns,
                              seamlessFadeCardEnabled:
                                  widget.seamlessFadeCardEnabled,
                              seamlessFadeHeightRatio:
                                  widget.seamlessFadeHeightRatio,
                              onTapItem: widget.onOpenPlayer,
                            ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRegionChip(String label, bool onlyJpValue) {
    final active = _onlyJapanese == onlyJpValue;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => _toggleOnlyJapanese(onlyJpValue),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: active ? RhodesPalette.textMain : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              color: active ? Colors.white : RhodesPalette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _QuarterPickResult {
  const _QuarterPickResult(this.quarter);
  final AnimeSeasonQuarter? quarter;
}
