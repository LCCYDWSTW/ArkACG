import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/app_controller.dart';
import '../../app/app_motion.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/proxy_http_client.dart';
import '../../core/services/bangumi_service.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/anime_grid_card.dart';

/// 模块 D：全新「分类」多维组合筛选页
/// - 题材/标签多选交集 + 自定义标签输入框
/// - 制作公司单选（内置中英日昵称别名映射）+ 自定义公司输入框
/// - 年份区间 + 排序（热度/评分/最新）+ 仅日番/全部开关 + 5/6/7/8 列密度与羽化卡片
class CategoryPage extends StatefulWidget {
  const CategoryPage({
    super.key,
    required this.controller,
    required this.onOpenPlayer,
  });

  final AppController controller;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<CategoryPage> {
  static const List<String> _formatOptions = [
    '全部',
    'TV 番剧',
    '剧场版',
    'OVA / 特别篇',
    'WEB 动画',
  ];

  static const List<String> _presetTags = [
    '奇幻',
    '战斗',
    '恋爱',
    '日常',
    '搞笑',
    '校园',
    '科幻',
    '悬疑',
    '治愈',
    '异世界',
    '催泪',
    '音乐',
    '运动',
    '原创',
    '漫改',
    '轻改',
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
    ('heat', '按热度'),
    ('score', '按评分'),
    ('latest', '按最新'),
  ];

  final ScrollController _scrollCtrl = ScrollController();
  final TextEditingController _customTagCtrl = TextEditingController();
  final TextEditingController _customStudioCtrl = TextEditingController();

  String _selectedFormat = '全部';
  final List<String> _selectedTags = [];
  String _selectedStudio = '全部';
  String _selectedYear = '全部';
  String _sortBy = 'heat';
  bool _onlyJapanese = true;

  List<AnimeShowcaseItem> _items = const [];
  int _total = 0;
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;
  int _requestToken = 0;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScrollNearBottom);
    unawaited(_fetch(reset: true));
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScrollNearBottom);
    _scrollCtrl.dispose();
    _customTagCtrl.dispose();
    _customStudioCtrl.dispose();
    super.dispose();
  }

  void _onScrollNearBottom() {
    if (!_scrollCtrl.hasClients || _loading || _loadingMore || !_hasMore) {
      return;
    }
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 360) {
      unawaited(_fetch(reset: false));
    }
  }

  Future<void> _fetch({required bool reset}) async {
    final token = ++_requestToken;
    if (reset) {
      setState(() {
        _loading = true;
        _errorMessage = null;
        _items = const [];
      });
    } else {
      setState(() {
        _loadingMore = true;
        _errorMessage = null;
      });
    }

    final offset = reset ? 0 : _items.length;
    try {
      final res = await widget.controller.fetchCategoryAnimePage(
        formatFilter: _selectedFormat,
        tags: _selectedTags,
        studio: _selectedStudio == '全部' ? null : _selectedStudio,
        yearFilter: _selectedYear,
        sortBy: _sortBy,
        onlyJapanese: _onlyJapanese,
        limit: 20,
        offset: offset,
      );
      if (!mounted || token != _requestToken) return;
      final merged = reset
          ? res.items
          : [
              ..._items,
              ...res.items.where(
                (n) => !_items.any((e) => e.work.id == n.work.id),
              ),
            ];
      setState(() {
        _items = merged;
        _total = res.total;
        _hasMore = res.hasMore;
        _loading = false;
        _loadingMore = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _errorMessage = ProxyHttpClient.formatErrorSummary(e);
      });
    }
  }

  void _toggleTag(String tag) {
    setState(() {
      if (_selectedTags.contains(tag)) {
        _selectedTags.remove(tag);
      } else {
        _selectedTags.add(tag);
      }
    });
    unawaited(_fetch(reset: true));
  }

  void _addCustomTag() {
    final raw = _customTagCtrl.text.trim();
    if (raw.isEmpty) return;
    _customTagCtrl.clear();
    if (!_selectedTags.contains(raw)) {
      setState(() => _selectedTags.add(raw));
      unawaited(_fetch(reset: true));
    }
  }

  void _selectCustomStudio() {
    final raw = _customStudioCtrl.text.trim();
    if (raw.isEmpty) return;
    _customStudioCtrl.clear();
    setState(() => _selectedStudio = raw);
    unawaited(_fetch(reset: true));
  }

  void _resetFilters() {
    setState(() {
      _selectedFormat = '全部';
      _selectedTags.clear();
      _selectedStudio = '全部';
      _selectedYear = '全部';
      _sortBy = 'heat';
      _onlyJapanese = true;
    });
    unawaited(_fetch(reset: true));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final ctrl = widget.controller;
    final customTags =
        _selectedTags.where((t) => !_presetTags.contains(t)).toList();
    final isCustomStudio = _selectedStudio != '全部' &&
        !StudioAliasMapper.presetStudios.contains(_selectedStudio);

    final mediaPad = MediaQuery.paddingOf(context);
    final isCompact = MediaQuery.sizeOf(context).width < 760.0;

    return SizedBox.expand(
      child: CustomScrollView(
        controller: _scrollCtrl,
        scrollCacheExtent: AppMotion.listScrollCacheExtent,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              isCompact ? 14 : 28,
              isCompact ? (mediaPad.top + 62) : 76,
              isCompact ? 14 : 28,
              isCompact ? (mediaPad.bottom + 88) : 64,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.start,
                crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 顶部标题与结果统计 + 重置
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FrostedGlassBox(
                    blur: 20,
                    borderRadius: BorderRadius.circular(999),
                    color: p.surfaceElevated,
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
                          '分类索引',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: p.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    _loading
                        ? '正在检索 Bangumi...'
                        : (_errorMessage != null && _items.isEmpty
                            ? '请求失败（点击下方重试或切至纯直连）'
                            : '共命中 $_total 部（已加载 ${_items.length} 部）'),
                    style: RhodesPalette.mono(
                      fontSize: 12,
                      color: _errorMessage != null && _items.isEmpty
                          ? (p.isDark
                              ? const Color(0xFFFCA5A5)
                              : const Color(0xFFDC2626))
                          : p.textMuted,
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 仅日番 / 全部切换
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: p.surfaceMuted,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: p.cardBorder),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _toggleChip('仅日番', _onlyJapanese, () {
                          if (!_onlyJapanese) {
                            setState(() => _onlyJapanese = true);
                            unawaited(_fetch(reset: true));
                          }
                        }),
                        _toggleChip('全部', !_onlyJapanese, () {
                          if (_onlyJapanese) {
                            setState(() => _onlyJapanese = false);
                            unawaited(_fetch(reset: true));
                          }
                        }),
                      ],
                    ),
                  ),
                  if (!isCompact) ...[
                    const SizedBox(width: 8),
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
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: p.textSecondary,
                      side: BorderSide(color: p.cardBorder),
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    onPressed: _resetFilters,
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label: const Text('重置筛选', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),

          // 多维筛选面板
          FrostedGlassBox(
            blur: 22,
            borderRadius: BorderRadius.circular(18),
            color: p.surface,
            borderColor: p.glassBorder,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 0. V4.2 形式 / 载体（含 剧场版 / TV / OVA / WEB）
                _filterRow(
                  label: '形式',
                  hint: '载体筛选',
                  child: Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: _formatOptions
                        .map(
                          (fmt) => _filterPill(
                            fmt,
                            active: _selectedFormat == fmt,
                            onTap: () {
                              if (_selectedFormat == fmt) return;
                              setState(() => _selectedFormat = fmt);
                              unawaited(_fetch(reset: true));
                            },
                          ),
                        )
                        .toList(),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Divider(height: 1, color: p.hairline),
                ),

                // 1. 题材 / 标签（多选交集 + 自定义）
                _filterRow(
                  label: '题材标签',
                  hint: '多选交集',
                  child: Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _filterPill(
                        '全部',
                        active: _selectedTags.isEmpty,
                        onTap: () {
                          if (_selectedTags.isNotEmpty) {
                            setState(() => _selectedTags.clear());
                            unawaited(_fetch(reset: true));
                          }
                        },
                      ),
                      ..._presetTags.map(
                        (t) => _filterPill(
                          t,
                          active: _selectedTags.contains(t),
                          onTap: () => _toggleTag(t),
                        ),
                      ),
                      ...customTags.map(
                        (t) => _filterPill(
                          '$t ×',
                          active: true,
                          onTap: () => _toggleTag(t),
                        ),
                      ),
                      _inlineCustomInput(
                        controller: _customTagCtrl,
                        hint: '+ 自定义标签',
                        onSubmit: _addCustomTag,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Divider(height: 1, color: p.hairline),
                ),

                // 2. 制作公司（单选 + 别名智能映射 + 自定义）
                _filterRow(
                  label: '制作公司',
                  hint: '别名自动映射',
                  child: Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ...StudioAliasMapper.presetStudios.map(
                        (st) => _filterPill(
                          st,
                          active: _selectedStudio == st,
                          onTap: () {
                            if (_selectedStudio == st) return;
                            setState(() => _selectedStudio = st);
                            unawaited(_fetch(reset: true));
                          },
                        ),
                      ),
                      if (isCustomStudio)
                        _filterPill(
                          '$_selectedStudio ×',
                          active: true,
                          onTap: () {
                            setState(() => _selectedStudio = '全部');
                            unawaited(_fetch(reset: true));
                          },
                        ),
                      _inlineCustomInput(
                        controller: _customStudioCtrl,
                        hint: '+ 自定义公司',
                        onSubmit: _selectCustomStudio,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Divider(height: 1, color: p.hairline),
                ),

                // 3. 年份 + 4. 排序（手机窄屏纵向堆叠防挤压）
                if (isCompact) ...[
                  _filterRow(
                    label: '放送年份',
                    child: Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: _yearOptions
                          .map(
                            (y) => _filterPill(
                              y,
                              active: _selectedYear == y,
                              onTap: () {
                                if (_selectedYear == y) return;
                                setState(() => _selectedYear = y);
                                unawaited(_fetch(reset: true));
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    child: Divider(height: 1, color: p.hairline),
                  ),
                  _filterRow(
                    label: '排序方式',
                    child: Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: _sortOptions
                          .map(
                            (s) => _filterPill(
                              s.$2,
                              active: _sortBy == s.$1,
                              onTap: () {
                                if (_sortBy == s.$1) return;
                                setState(() => _sortBy = s.$1);
                                unawaited(_fetch(reset: true));
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ] else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 6,
                        child: _filterRow(
                          label: '放送年份',
                          child: Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: _yearOptions
                                .map(
                                  (y) => _filterPill(
                                    y,
                                    active: _selectedYear == y,
                                    onTap: () {
                                      if (_selectedYear == y) return;
                                      setState(() => _selectedYear = y);
                                      unawaited(_fetch(reset: true));
                                    },
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 18),
                      Expanded(
                        flex: 4,
                        child: _filterRow(
                          label: '排序方式',
                          child: Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: _sortOptions
                                .map(
                                  (s) => _filterPill(
                                    s.$2,
                                    active: _sortBy == s.$1,
                                    onTap: () {
                                      if (_sortBy == s.$1) return;
                                      setState(() => _sortBy = s.$1);
                                      unawaited(_fetch(reset: true));
                                    },
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // 结果网格区
          FrostedGlassBox(
            blur: 22,
            borderRadius: BorderRadius.circular(20),
            color: p.surface,
            borderColor: p.glassBorder,
            padding: EdgeInsets.all(isCompact ? 12 : 22),
            child: _loading
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 64),
                    child: Center(
                      child: CircularProgressIndicator(color: p.accent),
                    ),
                  )
                : (_errorMessage != null && _items.isEmpty)
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 48,
                          horizontal: 20,
                        ),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.cloud_off_rounded,
                                size: 38,
                                color: p.isDark
                                    ? const Color(0xFFFCA5A5)
                                    : const Color(0xFFDC2626),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '分类索引加载失败',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '错误详情：$_errorMessage',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: p.isDark
                                      ? const Color(0xFFFCA5A5)
                                      : const Color(0xFFDC2626),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '当前网络模式：${ProxyHttpClient.describeNetworkMode()}',
                                textAlign: TextAlign.center,
                                style: RhodesPalette.mono(
                                  fontSize: 11,
                                  color: p.textMuted,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 10,
                                runSpacing: 8,
                                alignment: WrapAlignment.center,
                                children: [
                                  ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: p.accent,
                                      foregroundColor: p.onAccent,
                                      elevation: 0,
                                      shape: const StadiumBorder(),
                                    ),
                                    onPressed: () => _fetch(reset: true),
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('重试'),
                                  ),
                                  if (NetworkProxyConfig.normalizeMode(
                                        ctrl.settings.proxyMode,
                                      ) !=
                                      NetworkProxyConfig.modeDirect)
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: p.textPrimary,
                                        side: BorderSide(color: p.cardBorder),
                                        shape: const StadiumBorder(),
                                      ),
                                      onPressed: () async {
                                        await ctrl.switchToDirectNetworkMode();
                                        await _fetch(reset: true);
                                      },
                                      icon: const Icon(
                                        Icons.bolt_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('切至纯直连并重试'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      )
                    : _items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 56),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.filter_alt_off_outlined,
                                size: 36,
                                color: p.textPlaceholder,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '当前多维组合未匹配到番剧，可减少交集标签或重置筛选',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: p.textMuted,
                                ),
                              ),
                              const SizedBox(height: 12),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: p.accent,
                                  foregroundColor: p.onAccent,
                                  elevation: 0,
                                  shape: const StadiumBorder(),
                                ),
                                onPressed: _resetFilters,
                                child: const Text('重置全部条件'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ResponsiveAnimePosterGrid(
                            items: _items,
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
                                  ? SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.5,
                                        color: p.accent,
                                      ),
                                    )
                                  : OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: p.accentText,
                                        side: BorderSide(
                                          color:
                                              p.accent.withValues(alpha: 0.45),
                                        ),
                                        shape: const StadiumBorder(),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 24,
                                          vertical: 10,
                                        ),
                                      ),
                                      onPressed: () => _fetch(reset: false),
                                      icon: const Icon(
                                        Icons.expand_more_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('加载更多番剧'),
                                    ),
                            ),
                          ],
                        ],
                      ),
          ),
        ],
      ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterRow({
    required String label,
    String? hint,
    required Widget child,
  }) {
    final p = AppThemePalette.of(context);
    final isNarrow = MediaQuery.sizeOf(context).width < 600.0;
    if (isNarrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                ),
              ),
              if (hint != null) ...[
                const SizedBox(width: 6),
                Text(
                  hint,
                  style: TextStyle(
                    fontSize: 10,
                    color: p.textMuted,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 78,
          child: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                if (hint != null)
                  Text(
                    hint,
                    style: TextStyle(
                      fontSize: 9.5,
                      color: p.textMuted,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(child: child),
      ],
    );
  }

  Widget _filterPill(
    String label, {
    required bool active,
    required VoidCallback onTap,
  }) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: active ? p.accent : p.surfaceMuted,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? p.accent : p.cardBorder,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              color: active ? p.onAccent : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _toggleChip(String label, bool active, VoidCallback onTap) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: active
                ? (p.isDark ? p.accent : p.textPrimary)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              color: active
                  ? (p.isDark ? p.onAccent : Colors.white)
                  : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _inlineCustomInput({
    required TextEditingController controller,
    required String hint,
    required VoidCallback onSubmit,
  }) {
    final p = AppThemePalette.of(context);
    return Container(
      width: 122,
      height: 29,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.cardBorder),
      ),
      alignment: Alignment.center,
      child: TextField(
        controller: controller,
        style: TextStyle(fontSize: 11.5, color: p.textPrimary),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(
            fontSize: 11,
            color: p.textPlaceholder,
          ),
          border: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.zero,
        ),
        onSubmitted: (_) => onSubmit(),
      ),
    );
  }
}
