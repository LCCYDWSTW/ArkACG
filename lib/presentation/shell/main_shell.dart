import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';
import '../pages/home_page.dart';
import '../pages/me_page.dart';
import '../pages/ranking_page.dart';
import '../pages/schedule_page.dart';
import '../player_modal/player_modal.dart';
import '../widgets/kazumi_rule_manager_dialog.dart';

/// 主界面壳子（新版罗德岛动态频道 UI）：
/// - 紧凑 58px 一体化无边框毛玻璃顶栏：56px 吉祥物预留位 +「首页 | 更新表 | 排行」+ 宽敞拖动区 + 搜索框 + 圆形「我」(侧滑个人终端) + 极简窗口按钮
/// - 自然连续纵向滚动流（首页一体化首屏 → 更新表 5 列海报网格 → 排行 EPOQUE Top 1–5 竖幅手风琴 + 6–50 双列榜）
/// - 滚动自动同步顶栏高亮，点击顶栏平滑滚动直达对应分区
class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.controller});

  final AppController controller;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _keyboardFocus = FocusNode();

  final GlobalKey _homeKey = GlobalKey();
  final GlobalKey _scheduleKey = GlobalKey();
  final GlobalKey _rankingKey = GlobalKey();
  final GlobalKey<PlayerPageState> _playerPageKey =
      GlobalKey<PlayerPageState>();

  String _activeSection = 'home'; // 'home' | 'schedule' | 'ranking'
  int _heroIndex = 0;

  AnimeShowcaseItem? _modalAnime;
  String? _modalOverrideVideoPath;
  bool _showMeDrawer = false;
  bool _showLabsPanel = false;

  String _searchQuery = '';
  bool _showSearchDropdown = false;
  bool _isSearching = false;
  List<AnimeShowcaseItem> _searchResults = const [];
  Timer? _searchDebounce;

  bool _mascotHovered = false;
  bool _isWindowMaximized = false;

  String? _toastMessage;
  Timer? _toastTimer;

  static const _heroGlows = [
    (Color(0x3618C8C4), Color(0x3B7DD3FC)),
    (Color(0x3638BDF8), Color(0x38FDE68A)),
    (Color(0x30A3E635), Color(0x333F6212)),
    (Color(0x36F472B6), Color(0x2EBE185D)),
    (Color(0x30F59E0B), Color(0x38D97757)),
  ];

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerUpdate);
    _scrollController.addListener(_syncNavOnScroll);
  }

  void _onControllerUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdate);
    _scrollController.removeListener(_syncNavOnScroll);
    _scrollController.dispose();
    _toastTimer?.cancel();
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  void _syncNavOnScroll() {
    if (!_scrollController.hasClients) return;

    double? topOf(GlobalKey key) {
      final ctx = key.currentContext;
      if (ctx == null) return null;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null) return null;
      return box.localToGlobal(Offset.zero).dy;
    }

    final rankY = topOf(_rankingKey);
    final schedY = topOf(_scheduleKey);

    String next = 'home';
    if (rankY != null && rankY <= 180) {
      next = 'ranking';
    } else if (schedY != null && schedY <= 180) {
      next = 'schedule';
    }

    if (next != _activeSection) {
      setState(() => _activeSection = next);
    }
  }

  void _scrollToSection(String section) {
    setState(() {
      _showMeDrawer = false;
      _showLabsPanel = false;
      _activeSection = section;
    });
    if (section == 'home') {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
      return;
    }
    final targetKey = section == 'schedule' ? _scheduleKey : _rankingKey;
    final ctx = targetKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 460),
        curve: Curves.easeOutCubic,
        alignment: 0.0,
      );
    }
  }

  void _showToast(String msg) {
    _toastTimer?.cancel();
    setState(() => _toastMessage = msg);
    _toastTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _toastMessage = null);
    });
  }

  Future<void> _openPlayerModal(
    AnimeShowcaseItem item, {
    String? overrideVideoPath,
  }) async {
    setState(() {
      _showSearchDropdown = false;
      _showMeDrawer = false;
      _showLabsPanel = false;
    });
    final persisted = await widget.controller.ensureItemPersisted(item);
    if (!mounted) return;
    setState(() {
      _modalAnime = persisted;
      _modalOverrideVideoPath = overrideVideoPath;
    });
  }

  void _closePlayerModal() {
    setState(() {
      _modalAnime = null;
      _modalOverrideVideoPath = null;
    });
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    setState(() {
      _searchQuery = value;
      _showSearchDropdown = value.trim().isNotEmpty;
    });
    if (value.trim().isEmpty) {
      setState(() {
        _searchResults = const [];
        _isSearching = false;
      });
      return;
    }
    setState(() => _isSearching = true);
    _searchDebounce = Timer(const Duration(milliseconds: 350), () async {
      final results = await widget.controller.searchRealAnime(value);
      if (!mounted || _searchQuery != value) return;
      setState(() {
        _searchResults = results;
        _isSearching = false;
      });
    });
  }

  void _nextHero() {
    final len = widget.controller.featuredItems.length;
    if (len <= 1) return;
    setState(() => _heroIndex = (_heroIndex + 1) % len);
  }

  void _prevHero() {
    final len = widget.controller.featuredItems.length;
    if (len <= 1) return;
    setState(() => _heroIndex = (_heroIndex - 1 + len) % len);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_modalAnime != null) {
        final handled = _playerPageKey.currentState?.handleEscapeKey() ?? false;
        if (!handled) {
          _closePlayerModal();
        }
        return KeyEventResult.handled;
      }
      if (_showLabsPanel) {
        setState(() => _showLabsPanel = false);
        return KeyEventResult.handled;
      }
      if (_showMeDrawer) {
        setState(() => _showMeDrawer = false);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (_modalAnime == null && !_showMeDrawer && !_showSearchDropdown) {
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        _nextHero();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        _prevHero();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _minimizeWindow() {
    try {
      WindowManager.instance.getCurrent()?.minimize();
    } catch (_) {}
  }

  void _toggleMaximizeWindow() {
    try {
      final win = WindowManager.instance.getCurrent();
      if (win == null) return;
      if (win.isMaximized) {
        win.unmaximize();
        setState(() => _isWindowMaximized = false);
      } else {
        win.maximize();
        setState(() => _isWindowMaximized = true);
      }
    } catch (_) {}
  }

  Future<void> _closeAppCleanly() async {
    await widget.controller.shutdownCleanly();
    try {
      WindowManager.instance.getCurrent()?.close();
    } catch (_) {
      exit(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final glow = _heroGlows[_heroIndex % _heroGlows.length];

    return Focus(
      focusNode: _keyboardFocus,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: RhodesPalette.bgCanvas,
        body: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () {
            if (_showSearchDropdown || _showLabsPanel) {
              setState(() {
                _showSearchDropdown = false;
                _showLabsPanel = false;
              });
            }
          },
          child: RhodesGlobalCanvas(
            glowColor1: glow.$1,
            glowColor2: glow.$2,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // ==================== CONTINUOUS NATURAL VERTICAL SCROLL FLOW ====================
                SingleChildScrollView(
                  controller: _scrollController,
                  padding: const EdgeInsets.only(bottom: 64),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // SECTION 1: V3.6.1 极简高定首页 Hero（全幅氛围模糊背景自然延伸至半透明顶栏背后）
                      KeyedSubtree(
                        key: _homeKey,
                        child: HeroSection(
                          featuredItems: ctrl.featuredItems,
                          heroIndex: _heroIndex,
                          cacheManager: ctrl.cacheManager,
                          isLoading: ctrl.isLoadingCatalog,
                          sourceStatus: ctrl.catalogSourceStatus,
                          topInset: 58,
                          ambientBlurEnabled:
                              ctrl.settings.heroAmbientBlurEnabled,
                          ambientBlurSigma:
                              ctrl.settings.heroAmbientBlurSigma,
                          ambientOpacity: ctrl.settings.heroAmbientOpacity,
                          onPrevHero: _prevHero,
                          onNextHero: _nextHero,
                          onOpenPlayer: (item) => _openPlayerModal(item),
                          onRefreshCatalog: () => ctrl.refreshRemoteCatalog(),
                        ),
                      ),

                      // SECTION 2: V3.8 更新表（全历史季度选择器 + 全部/周一～周日 + 仅日番/全部开关 + 5/6/7/8 列密度切换）
                      KeyedSubtree(
                        key: _scheduleKey,
                        child: ScheduleSection(
                          calendarItems: ctrl.calendarItems,
                          calendarItemsAll: ctrl.calendarItemsAll,
                          cacheManager: ctrl.cacheManager,
                          preferredColumns: ctrl.settings.scheduleColumns,
                          seamlessFadeCardEnabled:
                              ctrl.settings.seamlessFadeCardEnabled,
                          seamlessFadeHeightRatio:
                              ctrl.settings.seamlessFadeHeightRatio,
                          onChangeColumns: (cols) => unawaited(
                            ctrl.updateScheduleAndCardLabSettings(
                              scheduleColumns: cols,
                              persist: true,
                            ),
                          ),
                          onLoadSeason: (quarter, {required onlyJapanese}) =>
                              ctrl.loadSeasonSchedule(
                            quarter,
                            onlyJapanese: onlyJapanese,
                          ),
                          onOpenPlayer: (item) => _openPlayerModal(item),
                        ),
                      ),

                      // SECTION 3: V3.8 排行（纯正日番榜单 + 过去季度选择器 + 层叠/平铺无限循环画廊）
                      KeyedSubtree(
                        key: _rankingKey,
                        child: RankingSection(
                          seasonItems: ctrl.rankingForTab('season'),
                          pastItems: ctrl.rankingForTab('past'),
                          allItems: ctrl.rankingForTab('all'),
                          movieItems: ctrl.rankingForTab('movie'),
                          selectedPastQuarter: ctrl.selectedPastQuarter,
                          isLoadingPastQuarter: ctrl.isLoadingPastQuarter,
                          onSelectPastQuarter: (q) =>
                              ctrl.loadPastQuarterRanking(q),
                          galleryStyle: ctrl.settings.rankingGalleryStyle,
                          cacheManager: ctrl.cacheManager,
                          onOpenPlayer: (item) => _openPlayerModal(item),
                        ),
                      ),
                    ],
                  ),
                ),

                // ==================== FIXED COMPACT 58PX TOP NAV BAR ====================
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 58,
                  child: FrostedGlassBox(
                    blur: 20,
                    borderRadius: BorderRadius.zero,
                    showHorizontalBorder: false,
                    color: (ctrl.settings.heroAmbientBlurEnabled &&
                            _activeSection == 'home')
                        ? const Color(0x9EF8FAFC)
                        : const Color(0xC7F8FAFC),
                    borderColor: const Color(0xCCFFFFFF),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x0D1C242B),
                        blurRadius: 20,
                        offset: Offset(0, 4),
                      ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.only(left: 18, right: 12),
                      child: Row(
                        children: [
                          // 1. 最左侧吉祥物预留位 (56px, 可拖动窗口)
                          DragToMoveArea(
                            child: Tooltip(
                              message: '吉祥物预留位（按住可拖动窗口）',
                              child: MouseRegion(
                                onEnter: (_) =>
                                    setState(() => _mascotHovered = true),
                                onExit: (_) =>
                                    setState(() => _mascotHovered = false),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  width: 56,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: _mascotHovered
                                          ? RhodesPalette.textPlaceholder
                                              .withValues(alpha: 0.5)
                                          : Colors.transparent,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),

                          // 2. 主导航胶囊：首页 | 更新表 | 排行
                          _TopNavPill(
                            label: '首页',
                            active: _activeSection == 'home',
                            onTap: () => _scrollToSection('home'),
                          ),
                          const SizedBox(width: 6),
                          _TopNavPill(
                            label: '更新表',
                            active: _activeSection == 'schedule',
                            onTap: () => _scrollToSection('schedule'),
                          ),
                          const SizedBox(width: 6),
                          _TopNavPill(
                            label: '排行',
                            active: _activeSection == 'ranking',
                            onTap: () => _scrollToSection('ranking'),
                          ),

                          // 3. 弹性开放拖动区
                          const Expanded(
                            child: DragToMoveArea(
                              child: SizedBox(height: 58),
                            ),
                          ),

                          // 4. 右侧：搜索框 + 圆形「我」+ 极简无边框窗口控制钮
                          Container(
                            width: 242,
                            height: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.95),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: _showSearchDropdown
                                    ? RhodesPalette.accentCyan
                                    : Colors.white,
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x0A1C242B),
                                  blurRadius: 8,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _searchCtrl,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: RhodesPalette.textMain,
                                    ),
                                    decoration: const InputDecoration(
                                      hintText: '搜索番剧...',
                                      hintStyle: TextStyle(
                                        fontSize: 13,
                                        color: RhodesPalette.textPlaceholder,
                                      ),
                                      border: InputBorder.none,
                                      isDense: true,
                                      contentPadding: EdgeInsets.zero,
                                    ),
                                    onChanged: _onSearchChanged,
                                  ),
                                ),
                                if (_isSearching)
                                  const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: RhodesPalette.accentCyan,
                                    ),
                                  )
                                else
                                  const Icon(
                                    Icons.search_rounded,
                                    size: 16,
                                    color: RhodesPalette.textMuted,
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),

                          // 紧邻搜索栏右侧：统一的「实验性功能 / Labs」入口按钮
                          Tooltip(
                            message: '实验性功能',
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () => setState(() {
                                  _showLabsPanel = !_showLabsPanel;
                                  if (_showLabsPanel) {
                                    _showSearchDropdown = false;
                                    _showMeDrawer = false;
                                  }
                                }),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _showLabsPanel
                                        ? RhodesPalette.accentCyan
                                        : Colors.white.withValues(alpha: 0.92),
                                    border: Border.all(
                                      color: _showLabsPanel
                                          ? RhodesPalette.accentCyan
                                          : Colors.white,
                                    ),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color(0x0D1C242B),
                                        blurRadius: 8,
                                        offset: Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      Icon(
                                        Icons.science_outlined,
                                        size: 18,
                                        color: _showLabsPanel
                                            ? Colors.white
                                            : RhodesPalette.textMain,
                                      ),
                                      if ((ctrl.settings.heroAmbientBlurEnabled ||
                                              ctrl.settings
                                                  .seamlessFadeCardEnabled ||
                                              ctrl.settings
                                                      .rankingGalleryStyle ==
                                                  'flat') &&
                                          !_showLabsPanel)
                                        Positioned(
                                          top: 6,
                                          right: 6,
                                          child: Container(
                                            width: 6.5,
                                            height: 6.5,
                                            decoration: const BoxDecoration(
                                              color: RhodesPalette.accentCyan,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),

                          // 圆形「我」按钮（唤起右侧 Personal Console. 抽屉）
                          Tooltip(
                            message: '个人终端控制台',
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () => setState(() {
                                  _showMeDrawer = !_showMeDrawer;
                                  if (_showMeDrawer) _showLabsPanel = false;
                                }),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  width: 36,
                                  height: 36,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _showMeDrawer
                                        ? RhodesPalette.accentCyan
                                        : Colors.white.withValues(alpha: 0.92),
                                    border: Border.all(
                                      color: _showMeDrawer
                                          ? RhodesPalette.accentCyan
                                          : Colors.white,
                                    ),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color(0x0D1C242B),
                                        blurRadius: 8,
                                        offset: Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Text(
                                    '我',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: _showMeDrawer
                                          ? Colors.white
                                          : RhodesPalette.textMain,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          if (Platform.isWindows ||
                              Platform.isLinux ||
                              Platform.isMacOS) ...[
                            Container(
                              height: 18,
                              width: 1,
                              margin: const EdgeInsets.symmetric(horizontal: 10),
                              color: RhodesPalette.textPlaceholder
                                  .withValues(alpha: 0.32),
                            ),
                            _WindowBtn(
                              tooltip: '最小化',
                              icon: Icons.remove_rounded,
                              onTap: _minimizeWindow,
                            ),
                            const SizedBox(width: 3),
                            _WindowBtn(
                              tooltip: _isWindowMaximized ? '还原' : '最大化',
                              icon: _isWindowMaximized
                                  ? Icons.filter_none_rounded
                                  : Icons.crop_square_rounded,
                              iconSize: _isWindowMaximized ? 13 : 14,
                              onTap: _toggleMaximizeWindow,
                            ),
                            const SizedBox(width: 3),
                            _WindowBtn(
                              tooltip: '关闭并自动清理缓存',
                              icon: Icons.close_rounded,
                              isClose: true,
                              onTap: _closeAppCleanly,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),

                // ==================== UNIFIED EXTENSIBLE LABS POPOVER PANEL ====================
                if (_showLabsPanel)
                  Positioned(
                    top: 64,
                    right: (Platform.isWindows ||
                            Platform.isLinux ||
                            Platform.isMacOS)
                        ? 148
                        : 52,
                    width: 344,
                    child: _buildLabsPopoverPanel(ctrl),
                  ),

                // ==================== INSTANT SEARCH DROPDOWN ====================
                if (_showSearchDropdown)
                  Positioned(
                    top: 64,
                    right: 204,
                    width: 340,
                    child: FrostedGlassBox(
                      blur: 24,
                      borderRadius: BorderRadius.circular(16),
                      color: const Color(0xE8FFFFFF),
                      padding: const EdgeInsets.all(8),
                      child: _isSearching
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 18),
                              child: Center(
                                child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: RhodesPalette.accentCyan,
                                  ),
                                ),
                              ),
                            )
                          : _searchResults.isEmpty
                              ? const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 16),
                                  child: Text(
                                    '未找到匹配番剧',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: RhodesPalette.textMuted,
                                    ),
                                  ),
                                )
                              : ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxHeight: 340),
                                  child: ListView.separated(
                                    shrinkWrap: true,
                                    itemCount: _searchResults.length,
                                    separatorBuilder: (_, _) =>
                                        const SizedBox(height: 4),
                                    itemBuilder: (_, idx) {
                                      final item = _searchResults[idx];
                                      return InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: () {
                                          _searchCtrl.clear();
                                          setState(() {
                                            _searchQuery = '';
                                            _showSearchDropdown = false;
                                          });
                                          _openPlayerModal(item);
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 6,
                                          ),
                                          child: Row(
                                            children: [
                                              ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                child: SizedBox(
                                                  width: 36,
                                                  height: 48,
                                                  child: RhodesCachedImage(
                                                    url: item.work.hasPoster
                                                        ? item.work.posterUrl
                                                        : item.work.bannerUrl,
                                                    cacheManager:
                                                        ctrl.cacheManager,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      item.work.title,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: const TextStyle(
                                                        fontSize: 13.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                    Text(
                                                      '${item.work.year} · ★ ${item.work.score}',
                                                      style: const TextStyle(
                                                        fontSize: 11,
                                                        color: RhodesPalette
                                                            .textMuted,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: RhodesPalette
                                                      .accentCyan
                                                      .withValues(alpha: 0.14),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          999),
                                                ),
                                                child: Text(
                                                  item.primaryEdition,
                                                  style: const TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w600,
                                                    color: RhodesPalette
                                                        .accentCyanDark,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                    ),
                  ),

                // ==================== PERSONAL CONSOLE DRAWER ('我') ====================
                if (_showMeDrawer)
                  PersonalConsoleDrawer(
                    controller: ctrl,
                    onClose: () => setState(() => _showMeDrawer = false),
                    onOpenPlayer: (item, {overrideVideoPath}) =>
                        _openPlayerModal(
                      item,
                      overrideVideoPath: overrideVideoPath,
                    ),
                    onShowToast: _showToast,
                  ),

                // ==================== FULL-WINDOW PLAYER PAGE (上视频、下信息控制) ====================
                if (_modalAnime != null)
                  Positioned.fill(
                    child: PlayerPage(
                      key: _playerPageKey,
                      controller: ctrl,
                      item: _modalAnime!,
                      initialVideoPath: _modalOverrideVideoPath,
                      onBack: _closePlayerModal,
                      onOpenRuleManager: () {
                        showDialog<void>(
                          context: context,
                          builder: (_) => KazumiRuleManagerDialog(
                            controller: ctrl,
                            onShowToast: _showToast,
                          ),
                        );
                      },
                      onShowToast: _showToast,
                      onMinimizeWindow: _minimizeWindow,
                      onToggleMaximizeWindow: _toggleMaximizeWindow,
                      onCloseApp: _closeAppCleanly,
                      isWindowMaximized: _isWindowMaximized,
                    ),
                  ),

                // ==================== TOAST NOTIFICATION ====================
                if (_toastMessage != null)
                  Positioned(
                    bottom: 24,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.textMain,
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x38000000),
                                blurRadius: 18,
                                offset: Offset(0, 6),
                              ),
                            ],
                          ),
                          child: Text(
                            _toastMessage!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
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
  /// 顶栏可扩展的「实验性功能 / Labs」模块化悬浮面板（支持滚动与后续持续追加新实验分组）
  Widget _buildLabsPopoverPanel(AppController ctrl) {
    final s = ctrl.settings;
    final blurVal = s.heroAmbientBlurSigma.round();
    final opacityPct = (s.heroAmbientOpacity * 100).round();

    return GestureDetector(
      // 阻止点击面板内部触发外层关闭
      onTap: () {},
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: Container(
            constraints: const BoxConstraints(maxHeight: 460),
            decoration: BoxDecoration(
              color: const Color(0xEEF8FAFC),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white, width: 1.2),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x281C242B),
                  blurRadius: 32,
                  offset: Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 面板顶栏
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  decoration: const BoxDecoration(
                    color: Color(0xCCFFFFFF),
                    border: Border(
                      bottom: BorderSide(color: RhodesPalette.hairline),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.science_outlined,
                        size: 18,
                        color: RhodesPalette.accentCyanDark,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        '实验性功能',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textMain,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color:
                              RhodesPalette.accentCyan.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'LABS',
                          style: RhodesPalette.mono(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.accentCyanDark,
                          ),
                        ),
                      ),
                      const Spacer(),
                      InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: () => setState(() => _showLabsPanel = false),
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // 可扩展的实验分组列表（后续新实验项直接往此 List 内追加）
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 分组 1：视觉与渲染实验
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 8),
                          child: Text(
                            'VISUAL & RENDERING',
                            style: RhodesPalette.mono(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                              color: RhodesPalette.textMuted,
                            ),
                          ),
                        ),

                        // 实验项 #1：首页氛围模糊背景
                        Container(
                          padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.90),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: s.heroAmbientBlurEnabled
                                  ? RhodesPalette.accentCyan
                                      .withValues(alpha: 0.35)
                                  : const Color(0xFFE5EAF0),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  const Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '首页氛围模糊背景',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: RhodesPalette.textMain,
                                          ),
                                        ),
                                        SizedBox(height: 2),
                                        Text(
                                          '基于推荐封面生成全幅动态高斯模糊底图',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: RhodesPalette.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Transform.scale(
                                    scale: 0.86,
                                    child: Switch(
                                      value: s.heroAmbientBlurEnabled,
                                      activeThumbColor: Colors.white,
                                      activeTrackColor:
                                          RhodesPalette.accentCyan,
                                      onChanged: (v) =>
                                          ctrl.updateHeroAmbientSettings(
                                        enabled: v,
                                        persist: true,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (s.heroAmbientBlurEnabled) ...[
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 8),
                                  child: Divider(
                                    height: 1,
                                    color: RhodesPalette.hairline,
                                  ),
                                ),
                                Row(
                                  children: [
                                    const Text(
                                      '模糊度',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: RhodesPalette.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '$blurVal px',
                                      style: RhodesPalette.mono(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: RhodesPalette.accentCyanDark,
                                      ),
                                    ),
                                  ],
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 3.2,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 6,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 12,
                                    ),
                                    activeTrackColor: RhodesPalette.accentCyan,
                                    inactiveTrackColor: const Color(0xFFD9E2EC),
                                    thumbColor: RhodesPalette.accentCyan,
                                  ),
                                  child: Slider(
                                    min: 0,
                                    max: 60,
                                    value:
                                        s.heroAmbientBlurSigma.clamp(0.0, 60.0),
                                    onChanged: (v) =>
                                        ctrl.updateHeroAmbientSettings(
                                      blurSigma: v,
                                      persist: false,
                                    ),
                                    onChangeEnd: (v) =>
                                        ctrl.updateHeroAmbientSettings(
                                      blurSigma: v,
                                      persist: true,
                                    ),
                                  ),
                                ),
                                Row(
                                  children: [
                                    const Text(
                                      '背景通透度',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: RhodesPalette.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '$opacityPct%',
                                      style: RhodesPalette.mono(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: RhodesPalette.accentCyanDark,
                                      ),
                                    ),
                                  ],
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 3.2,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 6,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 12,
                                    ),
                                    activeTrackColor: RhodesPalette.accentCyan,
                                    inactiveTrackColor: const Color(0xFFD9E2EC),
                                    thumbColor: RhodesPalette.accentCyan,
                                  ),
                                  child: Slider(
                                    min: 0.0,
                                    max: 1.0,
                                    value: s.heroAmbientOpacity.clamp(0.0, 1.0),
                                    onChanged: (v) =>
                                        ctrl.updateHeroAmbientSettings(
                                      opacity: v,
                                      persist: false,
                                    ),
                                    onChangeEnd: (v) =>
                                        ctrl.updateHeroAmbientSettings(
                                      opacity: v,
                                      persist: true,
                                    ),
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(999),
                                    onTap: () => ctrl.updateHeroAmbientSettings(
                                      enabled: true,
                                      blurSigma: 30.0,
                                      opacity: 0.62,
                                      persist: true,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        '重置默认参数',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: RhodesPalette.accentCyanDark,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),

                        // 实验项 #2：羽化融合番剧卡片（Seamless Fade Card）
                        Container(
                          padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.90),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: s.seamlessFadeCardEnabled
                                  ? RhodesPalette.accentCyan
                                      .withValues(alpha: 0.35)
                                  : const Color(0xFFE5EAF0),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  const Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '开启羽化融合番剧卡片',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: RhodesPalette.textMain,
                                          ),
                                        ),
                                        SizedBox(height: 2),
                                        Text(
                                          '更新表海报底部水彩渐变自然消融进纯白文字区',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: RhodesPalette.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Transform.scale(
                                    scale: 0.86,
                                    child: Switch(
                                      value: s.seamlessFadeCardEnabled,
                                      activeThumbColor: Colors.white,
                                      activeTrackColor:
                                          RhodesPalette.accentCyan,
                                      onChanged: (v) => ctrl
                                          .updateScheduleAndCardLabSettings(
                                        seamlessFadeCardEnabled: v,
                                        persist: true,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (s.seamlessFadeCardEnabled) ...[
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 8),
                                  child: Divider(
                                    height: 1,
                                    color: RhodesPalette.hairline,
                                  ),
                                ),
                                Row(
                                  children: [
                                    const Text(
                                      '羽化过渡高度',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: RhodesPalette.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '${(s.seamlessFadeHeightRatio * 100).round()}%',
                                      style: RhodesPalette.mono(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: RhodesPalette.accentCyanDark,
                                      ),
                                    ),
                                  ],
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 3.2,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 6,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 12,
                                    ),
                                    activeTrackColor: RhodesPalette.accentCyan,
                                    inactiveTrackColor: const Color(0xFFD9E2EC),
                                    thumbColor: RhodesPalette.accentCyan,
                                  ),
                                  child: Slider(
                                    min: 0.10,
                                    max: 0.35,
                                    value: s.seamlessFadeHeightRatio
                                        .clamp(0.10, 0.35),
                                    onChanged: (v) =>
                                        ctrl.updateScheduleAndCardLabSettings(
                                      seamlessFadeHeightRatio: v,
                                      persist: false,
                                    ),
                                    onChangeEnd: (v) =>
                                        ctrl.updateScheduleAndCardLabSettings(
                                      seamlessFadeHeightRatio: v,
                                      persist: true,
                                    ),
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(999),
                                    onTap: () =>
                                        ctrl.updateScheduleAndCardLabSettings(
                                      seamlessFadeCardEnabled: true,
                                      seamlessFadeHeightRatio: 0.22,
                                      persist: true,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        '重置默认羽化',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: RhodesPalette.accentCyanDark,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),

                        const SizedBox(height: 10),

                        // 实验项 #3：排行页画廊风格（层叠纵深 vs 平铺分离）
                        Container(
                          padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.90),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: s.rankingGalleryStyle == 'flat'
                                  ? RhodesPalette.accentCyan
                                      .withValues(alpha: 0.35)
                                  : const Color(0xFFE5EAF0),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text(
                                '排行页画廊风格',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.textMain,
                                ),
                              ),
                              const SizedBox(height: 2),
                              const Text(
                                '切换 TOP 01–05 的层叠景深或经典宽距平铺（均支持首尾无限循环）',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: RhodesPalette.textMuted,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFEDF2F7),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: _buildLabStyleOption(
                                        label: '层叠纵深（默认）',
                                        active:
                                            s.rankingGalleryStyle != 'flat',
                                        onTap: () => ctrl
                                            .updateScheduleAndCardLabSettings(
                                          rankingGalleryStyle: 'stacked',
                                          persist: true,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: _buildLabStyleOption(
                                        label: '平铺分离',
                                        active:
                                            s.rankingGalleryStyle == 'flat',
                                        onTap: () => ctrl
                                            .updateScheduleAndCardLabSettings(
                                          rankingGalleryStyle: 'flat',
                                          persist: true,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 10),
                        Center(
                          child: Text(
                            '更多实验特性将持续收纳于此面板',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: RhodesPalette.textMuted
                                  .withValues(alpha: 0.8),
                            ),
                          ),
                        ),
                      ],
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

  Widget _buildLabStyleOption({
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? RhodesPalette.accentCyan : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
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

class _TopNavPill extends StatefulWidget {
  const _TopNavPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_TopNavPill> createState() => _TopNavPillState();
}

class _TopNavPillState extends State<_TopNavPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            color: widget.active
                ? RhodesPalette.accentCyan
                : (_hovered
                    ? Colors.white.withValues(alpha: 0.84)
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: widget.active ? FontWeight.w600 : FontWeight.w500,
              color: widget.active
                  ? Colors.white
                  : (_hovered
                      ? RhodesPalette.textMain
                      : const Color(0xFF4B5866)),
            ),
          ),
        ),
      ),
    );
  }
}

class _WindowBtn extends StatefulWidget {
  const _WindowBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.isClose = false,
    this.iconSize = 15,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final bool isClose;
  final double iconSize;

  @override
  State<_WindowBtn> createState() => _WindowBtnState();
}

class _WindowBtnState extends State<_WindowBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hovered
                  ? (widget.isClose
                      ? const Color(0xFFEF4444)
                      : Colors.white.withValues(alpha: 0.90))
                  : Colors.transparent,
            ),
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: _hovered && widget.isClose
                  ? Colors.white
                  : RhodesPalette.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
