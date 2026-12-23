import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/anime_grid_card.dart';

/// 模块 E：独立「搜索结果页」
/// - 点击顶栏居中搜索框即切换进入并自动聚焦大搜索框，实现无缝输入
/// - 支持本地持久化搜索历史（点击复搜 / 单条删 / 清空历史）、高频快捷推荐词与直达「分类」入口
/// - 支持 仅日番/全部、年份快选、排序（相关度/热度/评分/最新）与 5/6/7/8 列密度 + 羽化卡片
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.controller,
    this.initialQuery = '',
    required this.onBack,
    required this.onGoCategory,
    required this.onOpenPlayer,
  });

  final AppController controller;
  final String initialQuery;
  final VoidCallback onBack;
  final VoidCallback onGoCategory;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  static const List<String> _hotSuggestions = [
    '葬送的芙莉莲',
    '药屋少女的呢喃',
    '孤独摇滚',
    '迷宫饭',
    '京都动画',
    'MAPPA',
    '命运石之门',
    '进击的巨人',
  ];

  static const List<String> _yearOptions = [
    '全部',
    '2026',
    '2025',
    '2020–2024',
    '2015–2019',
    '2010–2014',
    '2010以前',
  ];

  static const List<(String, String)> _sortOptions = [
    ('match', '相关度'),
    ('heat', '按热度'),
    ('score', '按评分'),
    ('latest', '按最新'),
  ];

  late final TextEditingController _queryCtrl;
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scrollCtrl = ScrollController();

  bool _onlyJapanese = true;
  String _yearFilter = '全部';
  String _sortBy = 'match';

  String _committedQuery = '';
  List<AnimeShowcaseItem> _results = const [];
  int _total = 0;
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  int _requestToken = 0;

  @override
  void initState() {
    super.initState();
    _queryCtrl = TextEditingController(text: widget.initialQuery);
    _scrollCtrl.addListener(_onScrollNearBottom);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
    if (widget.initialQuery.trim().isNotEmpty) {
      unawaited(_executeSearch(widget.initialQuery.trim(), reset: true));
    }
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuery != oldWidget.initialQuery &&
        widget.initialQuery.trim().isNotEmpty) {
      _queryCtrl.text = widget.initialQuery.trim();
      unawaited(_executeSearch(widget.initialQuery.trim(), reset: true));
    }
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScrollNearBottom);
    _scrollCtrl.dispose();
    _queryCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onScrollNearBottom() {
    if (!_scrollCtrl.hasClients || _loading || _loadingMore || !_hasMore) {
      return;
    }
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 360) {
      unawaited(_executeSearch(_committedQuery, reset: false));
    }
  }

  Future<void> _executeSearch(String keyword, {required bool reset}) async {
    final q = keyword.trim();
    if (q.isEmpty) {
      setState(() {
        _committedQuery = '';
        _results = const [];
        _total = 0;
        _hasMore = false;
        _loading = false;
      });
      return;
    }

    final token = ++_requestToken;
    if (reset) {
      setState(() {
        _committedQuery = q;
        _loading = true;
        _results = const [];
      });
      unawaited(widget.controller.addSearchHistory(q));
    } else {
      setState(() => _loadingMore = true);
    }

    final offset = reset ? 0 : _results.length;
    try {
      final res = await widget.controller.searchAnimePage(
        keyword: q,
        onlyJapanese: _onlyJapanese,
        yearFilter: _yearFilter,
        sortBy: _sortBy,
        limit: 24,
        offset: offset,
      );
      if (!mounted || token != _requestToken) return;
      final merged = reset
          ? res.items
          : [
              ..._results,
              ...res.items.where(
                (n) => !_results.any((e) => e.work.id == n.work.id),
              ),
            ];
      setState(() {
        _results = merged;
        _total = res.total;
        _hasMore = res.hasMore;
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  void _triggerQuickQuery(String kw) {
    _queryCtrl.text = kw;
    _queryCtrl.selection =
        TextSelection.fromPosition(TextPosition(offset: kw.length));
    unawaited(_executeSearch(kw, reset: true));
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final history = ctrl.searchHistory;

    return SingleChildScrollView(
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(28, 76, 28, 64),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 顶部大搜索框 + 返回按钮
          Row(
            children: [
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: widget.onBack,
                  child: FrostedGlassBox(
                    blur: 20,
                    borderRadius: BorderRadius.circular(999),
                    color: const Color(0xE0FFFFFF),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.arrow_back_rounded,
                          size: 16,
                          color: RhodesPalette.textMain,
                        ),
                        SizedBox(width: 5),
                        Text(
                          '返回',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.textMain,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Container(
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.96),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: RhodesPalette.accentCyan.withValues(alpha: 0.55),
                      width: 1.4,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x1418C8C4),
                        blurRadius: 18,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.search_rounded,
                        size: 20,
                        color: RhodesPalette.accentCyanDark,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _queryCtrl,
                          focusNode: _searchFocus,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: RhodesPalette.textMain,
                          ),
                          decoration: const InputDecoration(
                            hintText: '输入番剧中文名、日文原名、制作公司或标签，回车即搜...',
                            hintStyle: TextStyle(
                              fontSize: 14,
                              color: RhodesPalette.textPlaceholder,
                            ),
                            border: InputBorder.none,
                            isDense: true,
                          ),
                          onSubmitted: (v) =>
                              unawaited(_executeSearch(v, reset: true)),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      if (_queryCtrl.text.isNotEmpty)
                        IconButton(
                          tooltip: '清除输入',
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: RhodesPalette.textMuted,
                          ),
                          onPressed: () {
                            _queryCtrl.clear();
                            unawaited(_executeSearch('', reset: true));
                            _searchFocus.requestFocus();
                          },
                        ),
                      const SizedBox(width: 4),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: RhodesPalette.accentCyan,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 9,
                          ),
                        ),
                        onPressed: () => unawaited(
                          _executeSearch(_queryCtrl.text, reset: true),
                        ),
                        child: const Text(
                          '搜索',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // 筛选与排序条
          FrostedGlassBox(
            blur: 20,
            borderRadius: BorderRadius.circular(16),
            color: const Color(0xCCFFFFFF),
            borderColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 10,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // 仅日番 / 全部
                    Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEDF2F7),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _segChip('仅日番', _onlyJapanese, () {
                            if (!_onlyJapanese) {
                              setState(() => _onlyJapanese = true);
                              if (_committedQuery.isNotEmpty) {
                                unawaited(
                                  _executeSearch(_committedQuery, reset: true),
                                );
                              }
                            }
                          }),
                          _segChip('全部', !_onlyJapanese, () {
                            if (_onlyJapanese) {
                              setState(() => _onlyJapanese = false);
                              if (_committedQuery.isNotEmpty) {
                                unawaited(
                                  _executeSearch(_committedQuery, reset: true),
                                );
                              }
                            }
                          }),
                        ],
                      ),
                    ),

                    // 年份快选
                    PopupMenuButton<String>(
                      tooltip: '按年份筛选',
                      onSelected: (y) {
                        setState(() => _yearFilter = y);
                        if (_committedQuery.isNotEmpty) {
                          unawaited(
                            _executeSearch(_committedQuery, reset: true),
                          );
                        }
                      },
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      itemBuilder: (_) => _yearOptions
                          .map(
                            (y) => PopupMenuItem<String>(
                              value: y,
                              height: 34,
                              child: Text(y),
                            ),
                          )
                          .toList(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: _yearFilter == '全部'
                              ? const Color(0xFFF1F5F9)
                              : RhodesPalette.accentCyan.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '年份：$_yearFilter',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _yearFilter == '全部'
                                    ? RhodesPalette.textSecondary
                                    : RhodesPalette.accentCyanDark,
                              ),
                            ),
                            const SizedBox(width: 2),
                            const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 16,
                              color: RhodesPalette.textMuted,
                            ),
                          ],
                        ),
                      ),
                    ),

                    // 排序方式
                    ..._sortOptions.map((s) {
                      final active = _sortBy == s.$1;
                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () {
                            if (_sortBy == s.$1) return;
                            setState(() => _sortBy = s.$1);
                            if (_committedQuery.isNotEmpty) {
                              unawaited(
                                _executeSearch(_committedQuery, reset: true),
                              );
                            }
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? RhodesPalette.accentCyan
                                  : const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              s.$2,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: active
                                    ? Colors.white
                                    : RhodesPalette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ],
                ),
                GridDensitySelector(
                  preferredColumns: ctrl.settings.scheduleColumns,
                  onChangeColumns: (cols) => unawaited(
                    ctrl.updateScheduleAndCardLabSettings(
                      scheduleColumns: cols,
                      persist: true,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // 未搜索或空结果时：搜索历史 + 快捷推荐词 + 直达分类入口
          if (_committedQuery.isEmpty) ...[
            _buildHistoryAndDiscoveryCard(history),
          ] else if (_loading) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 80),
              child: Center(
                child: CircularProgressIndicator(
                  color: RhodesPalette.accentCyan,
                ),
              ),
            ),
          ] else if (_results.isEmpty) ...[
            FrostedGlassBox(
              blur: 20,
              borderRadius: BorderRadius.circular(18),
              color: const Color(0xC8FFFFFF),
              borderColor: Colors.white,
              padding: const EdgeInsets.all(36),
              child: Column(
                children: [
                  const Icon(
                    Icons.search_off_rounded,
                    size: 40,
                    color: RhodesPalette.textPlaceholder,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '未找到与「$_committedQuery」匹配的番剧',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '可尝试缩短关键词、切换「全部」地区，或前往「分类」按题材/制作公司探索。',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildHistoryAndDiscoveryCard(history),
          ] else ...[
            FrostedGlassBox(
              blur: 22,
              borderRadius: BorderRadius.circular(20),
              color: const Color(0xB8FFFFFF),
              borderColor: const Color(0xD9FFFFFF),
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      '「$_committedQuery」共找到 $_total 条结果（已展示 ${_results.length} 条）',
                      style: RhodesPalette.mono(
                        fontSize: 12,
                        color: RhodesPalette.textMuted,
                      ),
                    ),
                  ),
                  ResponsiveAnimePosterGrid(
                    items: _results,
                    cacheManager: ctrl.cacheManager,
                    preferredColumns: ctrl.settings.scheduleColumns,
                    seamlessFadeCardEnabled:
                        ctrl.settings.seamlessFadeCardEnabled,
                    seamlessFadeHeightRatio:
                        ctrl.settings.seamlessFadeHeightRatio,
                    onTapItem: widget.onOpenPlayer,
                  ),
                  if (_hasMore) ...[
                    const SizedBox(height: 24),
                    Center(
                      child: _loadingMore
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: RhodesPalette.accentCyan,
                              ),
                            )
                          : OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: RhodesPalette.accentCyanDark,
                                side: BorderSide(
                                  color: RhodesPalette.accentCyan
                                      .withValues(alpha: 0.45),
                                ),
                                shape: const StadiumBorder(),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 24,
                                  vertical: 10,
                                ),
                              ),
                              onPressed: () => _executeSearch(
                                _committedQuery,
                                reset: false,
                              ),
                              icon: const Icon(
                                Icons.expand_more_rounded,
                                size: 18,
                              ),
                              label: const Text('加载更多结果'),
                            ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHistoryAndDiscoveryCard(List<String> history) {
    return FrostedGlassBox(
      blur: 20,
      borderRadius: BorderRadius.circular(18),
      color: const Color(0xCCFFFFFF),
      borderColor: Colors.white,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (history.isNotEmpty) ...[
            Row(
              children: [
                const Icon(
                  Icons.history_rounded,
                  size: 17,
                  color: RhodesPalette.accentCyanDark,
                ),
                const SizedBox(width: 6),
                const Text(
                  '搜索历史',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMain,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => unawaited(widget.controller.clearSearchHistory()),
                  icon: const Icon(Icons.delete_outline_rounded, size: 15),
                  label: const Text('清空历史', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: history.map((kw) {
                return Container(
                  padding: const EdgeInsets.fromLTRB(12, 5, 8, 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => _triggerQuickQuery(kw),
                          child: Text(
                            kw,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => unawaited(
                            widget.controller.removeSearchHistory(kw),
                          ),
                          child: const Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Divider(height: 1, color: RhodesPalette.hairline),
            ),
          ],

          Row(
            children: [
              const Icon(
                Icons.local_fire_department_rounded,
                size: 17,
                color: RhodesPalette.accentFlame,
              ),
              const SizedBox(width: 6),
              const Text(
                '快捷探索',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMain,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: widget.onGoCategory,
                icon: const Icon(Icons.category_outlined, size: 15),
                label: const Text(
                  '前往「分类」多维筛选 →',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _hotSuggestions.map((kw) {
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => _triggerQuickQuery(kw),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: RhodesPalette.accentCyan.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: RhodesPalette.accentCyan.withValues(alpha: 0.28),
                      ),
                    ),
                    child: Text(
                      kw,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: RhodesPalette.accentCyanDark,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _segChip(String label, bool active, VoidCallback onTap) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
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
