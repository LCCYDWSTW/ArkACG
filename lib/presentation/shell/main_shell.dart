import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/proxy_http_client.dart';
import '../../domain/models/anime_models.dart';
import '../pages/anime_detail_page.dart';
import '../pages/category_page.dart';
import '../pages/home_page.dart';
import '../pages/me_page.dart';
import '../pages/profile_page.dart';
import '../pages/ranking_page.dart';
import '../pages/schedule_page.dart';
import '../pages/search_page.dart';
import '../player_modal/player_modal.dart';
import '../player_modal/player_shortcut_guard.dart';
import '../widgets/kazumi_rule_manager_dialog.dart';
import '../widgets/theme_palette_panel.dart';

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
  final FocusNode _keyboardFocus = FocusNode();

  final GlobalKey _homeKey = GlobalKey();
  final GlobalKey _scheduleKey = GlobalKey();
  final GlobalKey _rankingKey = GlobalKey();
  final GlobalKey<PlayerPageState> _playerPageKey =
      GlobalKey<PlayerPageState>();

  /// 当前主视图：'feed'（首页/更新表/排行） | 'category'（分类） | 'search'（搜索结果页） | 'profile'（我的独立主页）
  String _activePage = 'feed';
  String _previousPage = 'feed';
  String _activeSection = 'home'; // 'home' | 'schedule' | 'ranking'
  int _heroIndex = 0;

  final List<AnimeShowcaseItem> _detailStack = [];
  AnimeShowcaseItem? _modalAnime;
  int? _modalInitialEpisode;
  String? _modalOverrideVideoPath;
  bool _showMeDrawer = false; // 系统与片源设置侧滑抽屉（从「我的」主页唤起）
  bool _showLabsPanel = false;
  bool _showPalettePanel = false;

  AnimeShowcaseItem? get _activeDetailAnime =>
      _detailStack.isEmpty ? null : _detailStack.last;

  String _pendingSearchQuery = '';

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
    ProxyHttpClient.onFallbackNotice = (notice) {
      if (mounted) _showToast(notice);
    };
  }

  void _onControllerUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ProxyHttpClient.onFallbackNotice = null;
    widget.controller.removeListener(_onControllerUpdate);
    _scrollController.removeListener(_syncNavOnScroll);
    _scrollController.dispose();
    _toastTimer?.cancel();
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
    final wasOtherPage = _activePage != 'feed';
    setState(() {
      _activePage = 'feed';
      _showMeDrawer = false;
      _showLabsPanel = false;
      _showPalettePanel = false;
      _activeSection = section;
    });
    void doScroll() {
      if (!mounted) return;
      if (section == 'home') {
        if (_scrollController.hasClients) {
          _scrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutCubic,
          );
        }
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

    if (wasOtherPage) {
      WidgetsBinding.instance.addPostFrameCallback((_) => doScroll());
    } else {
      doScroll();
    }
  }

  void _openSubPage(String targetPage, {String? initialQuery}) {
    setState(() {
      if (_activePage != targetPage) {
        _previousPage = _activePage;
      }
      _activePage = targetPage;
      _showLabsPanel = false;
      _showPalettePanel = false;
      _showMeDrawer = false;
      if (initialQuery != null) {
        _pendingSearchQuery = initialQuery;
      }
    });
  }

  void _showToast(String msg) {
    _toastTimer?.cancel();
    setState(() => _toastMessage = msg);
    _toastTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _toastMessage = null);
    });
  }

  Future<void> _openAnimeDetail(AnimeShowcaseItem item) async {
    setState(() {
      _showMeDrawer = false;
      _showLabsPanel = false;
      _showPalettePanel = false;
      _modalAnime = null;
      _modalInitialEpisode = null;
      _modalOverrideVideoPath = null;
    });
    final persisted = await widget.controller.ensureItemPersisted(item);
    if (!mounted) return;
    setState(() {
      if (_detailStack.isNotEmpty &&
          _detailStack.last.work.id == persisted.work.id) {
        _detailStack[_detailStack.length - 1] = persisted;
      } else {
        _detailStack.add(persisted);
        if (_detailStack.length > 12) {
          _detailStack.removeAt(0);
        }
      }
    });
  }

  void _closeAnimeDetail() {
    if (_detailStack.isEmpty) return;
    setState(() => _detailStack.removeLast());
  }

  Future<void> _openPlayerModal(
    AnimeShowcaseItem item, {
    String? overrideVideoPath,
    int? initialEpisode,
  }) async {
    setState(() {
      _showMeDrawer = false;
      _showLabsPanel = false;
      _showPalettePanel = false;
    });
    final persisted = await widget.controller.ensureItemPersisted(item);
    if (!mounted) return;
    setState(() {
      _modalAnime = persisted;
      _modalOverrideVideoPath = overrideVideoPath;
      _modalInitialEpisode = initialEpisode;
    });
  }

  void _closePlayerModal() {
    setState(() {
      _modalAnime = null;
      _modalInitialEpisode = null;
      _modalOverrideVideoPath = null;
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
      if (_detailStack.isNotEmpty) {
        _closeAnimeDetail();
        return KeyEventResult.handled;
      }
      if (_showPalettePanel) {
        setState(() => _showPalettePanel = false);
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
      if (_activePage != 'feed') {
        setState(() => _activePage = 'feed');
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final isCtrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (_modalAnime == null &&
        _detailStack.isEmpty &&
        isCtrl &&
        (event.logicalKey == LogicalKeyboardKey.keyK ||
            event.logicalKey == LogicalKeyboardKey.keyF)) {
      _openSubPage('search');
      return KeyEventResult.handled;
    }

    if (_modalAnime == null &&
        _detailStack.isEmpty &&
        !_showMeDrawer &&
        _activePage == 'feed' &&
        !PlayerShortcutGuard.isTextInputFocused()) {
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
    final palette = AppThemePalette.of(context);
    final glow = _heroGlows[_heroIndex % _heroGlows.length];

    return Focus(
      focusNode: _keyboardFocus,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: palette.canvasBg,
        body: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () {
            if (_showLabsPanel || _showPalettePanel) {
              setState(() {
                _showLabsPanel = false;
                _showPalettePanel = false;
              });
            }
          },
          child: RhodesGlobalCanvas(
            glowColor1: palette.isDark
                ? palette.accent.withValues(alpha: 0.14)
                : glow.$1,
            glowColor2: palette.isDark
                ? glow.$2.withValues(alpha: 0.10)
                : glow.$2,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // ==================== MAIN ACTIVE VIEW (丝滑 220ms 淡入切换，严格顶部对齐防留白) ====================
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) {
                    return Stack(
                      alignment: Alignment.topCenter,
                      fit: StackFit.expand,
                      children: [
                        ...previousChildren,
                        ?currentChild,
                      ],
                    );
                  },
                  child: _activePage == 'category'
                      ? CategoryPage(
                          key: const ValueKey('page_category'),
                          controller: ctrl,
                          onOpenPlayer: (item) => _openAnimeDetail(item),
                        )
                      : _activePage == 'search'
                          ? SearchPage(
                              key: const ValueKey('page_search'),
                              controller: ctrl,
                              initialQuery: _pendingSearchQuery,
                              onBack: () => setState(() {
                                _activePage = _previousPage == 'search'
                                    ? 'feed'
                                    : _previousPage;
                              }),
                              onGoCategory: () => _openSubPage('category'),
                              onOpenPlayer: (item) => _openAnimeDetail(item),
                            )
                          : _activePage == 'profile'
                              ? ProfileHomePage(
                                  key: const ValueKey('page_profile'),
                                  controller: ctrl,
                                  onBackHome: () => _scrollToSection('home'),
                                  onOpenPlayer: (item, {overrideVideoPath}) {
                                    if (overrideVideoPath != null) {
                                      _openPlayerModal(
                                        item,
                                        overrideVideoPath: overrideVideoPath,
                                      );
                                    } else {
                                      _openAnimeDetail(item);
                                    }
                                  },
                                  onOpenSystemConsole: () =>
                                      setState(() => _showMeDrawer = true),
                                  onShowToast: _showToast,
                                )
                              : SingleChildScrollView(
                                  key: const ValueKey('page_feed'),
                                  controller: _scrollController,
                                  padding: const EdgeInsets.only(bottom: 64),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      KeyedSubtree(
                                        key: _homeKey,
                                        child: HeroSection(
                                          featuredItems: ctrl.featuredItems,
                                          heroIndex: _heroIndex,
                                          cacheManager: ctrl.cacheManager,
                                          isLoading: ctrl.isLoadingCatalog,
                                          sourceStatus:
                                              ctrl.catalogSourceStatus,
                                          topInset: 58,
                                          ambientBlurEnabled: ctrl.settings
                                              .heroAmbientBlurEnabled,
                                          ambientBlurSigma: ctrl.settings
                                              .heroAmbientBlurSigma,
                                          ambientOpacity:
                                              ctrl.settings.heroAmbientOpacity,
                                          onPrevHero: _prevHero,
                                          onNextHero: _nextHero,
                                          onOpenPlayer: (item) =>
                                              _openAnimeDetail(item),
                                          onRefreshCatalog: () =>
                                              ctrl.refreshRemoteCatalog(),
                                        ),
                                      ),
                                      KeyedSubtree(
                                        key: _scheduleKey,
                                        child: ScheduleSection(
                                          calendarItems: ctrl.calendarItems,
                                          calendarItemsAll:
                                              ctrl.calendarItemsAll,
                                          cacheManager: ctrl.cacheManager,
                                          preferredColumns:
                                              ctrl.settings.scheduleColumns,
                                          seamlessFadeCardEnabled: ctrl.settings
                                              .seamlessFadeCardEnabled,
                                          seamlessFadeHeightRatio: ctrl.settings
                                              .seamlessFadeHeightRatio,
                                          onChangeColumns: (cols) => unawaited(
                                            ctrl.updateScheduleAndCardLabSettings(
                                              scheduleColumns: cols,
                                              persist: true,
                                            ),
                                          ),
                                          onLoadSeason: (quarter,
                                                  {required onlyJapanese}) =>
                                              ctrl.loadSeasonSchedule(
                                            quarter,
                                            onlyJapanese: onlyJapanese,
                                          ),
                                          onOpenPlayer: (item) =>
                                              _openAnimeDetail(item),
                                        ),
                                      ),
                                      KeyedSubtree(
                                        key: _rankingKey,
                                        child: RankingSection(
                                          seasonItems:
                                              ctrl.rankingForTab('season'),
                                          pastItems: ctrl.rankingForTab('past'),
                                          allItems: ctrl.rankingForTab('all'),
                                          movieItems:
                                              ctrl.rankingForTab('movie'),
                                          selectedPastQuarter:
                                              ctrl.selectedPastQuarter,
                                          isLoadingPastQuarter:
                                              ctrl.isLoadingPastQuarter,
                                          onSelectPastQuarter: (q) =>
                                              ctrl.loadPastQuarterRanking(q),
                                          sortMode: ctrl.rankingSortMode,
                                          isLoadingSortMode:
                                              ctrl.isLoadingRankingMode,
                                          onSelectSortMode: (mode) =>
                                              ctrl.setRankingSortMode(mode),
                                          galleryStyle: ctrl.settings
                                              .rankingGalleryStyle,
                                          rankingError: ctrl.rankingError,
                                          isDirectMode:
                                              NetworkProxyConfig.normalizeMode(
                                                    ctrl.settings.proxyMode,
                                                  ) ==
                                                  NetworkProxyConfig.modeDirect,
                                          onRetryRanking: () =>
                                              ctrl.refreshRemoteCatalog(),
                                          onSwitchDirect: () async {
                                            await ctrl
                                                .switchToDirectNetworkMode();
                                            _showToast('已切至「纯直连」并重新同步榜单');
                                          },
                                          cacheManager: ctrl.cacheManager,
                                          onOpenPlayer: (item) =>
                                              _openAnimeDetail(item),
                                          onQuickPlay: (item) =>
                                              _openPlayerModal(item),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                ),

                // ==================== FIXED COMPACT 58PX TOP NAV BAR (V4.0 居中搜索栏 + 分类导航 + V4.3 调色盘) ====================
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
                            _activePage == 'feed' &&
                            _activeSection == 'home')
                        ? palette.navGlassOverHero
                        : palette.navGlass,
                    borderColor: palette.glassBorder,
                    boxShadow: [
                      BoxShadow(
                        color: palette.shadowColor,
                        blurRadius: 20,
                        offset: const Offset(0, 4),
                      ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.only(left: 18, right: 12),
                      child: LayoutBuilder(
                        builder: (context, barBox) {
                          final searchW =
                              (barBox.maxWidth * 0.30).clamp(240.0, 480.0);
                          final profile = ctrl.userProfile;

                          return Row(
                            children: [
                              // 1. 最左侧 ArkACG 吉祥物徽标位 (点击回到首页首屏，按住亦可拖动窗口)
                              DragToMoveArea(
                                child: Tooltip(
                                  message: 'ArkACG · 点击返回首屏',
                                  child: MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    onEnter: (_) =>
                                        setState(() => _mascotHovered = true),
                                    onExit: (_) =>
                                        setState(() => _mascotHovered = false),
                                    child: GestureDetector(
                                      onTap: () => _scrollToSection('home'),
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 180),
                                        width: 44,
                                        height: 36,
                                        alignment: Alignment.center,
                                        child: AnimatedScale(
                                          scale: _mascotHovered ? 1.07 : 1.0,
                                          duration:
                                              const Duration(milliseconds: 160),
                                          child: Container(
                                            width: 32,
                                            height: 32,
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              border: Border.all(
                                                color: _mascotHovered
                                                    ? palette.accent
                                                    : palette.glassBorder,
                                                width: 1.3,
                                              ),
                                              boxShadow: const [
                                                BoxShadow(
                                                  color: Color(0x141C242B),
                                                  blurRadius: 8,
                                                  offset: Offset(0, 2),
                                                ),
                                              ],
                                            ),
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(8.8),
                                              child: Image.asset(
                                                'assets/icons/app_icon.png',
                                                width: 32,
                                                height: 32,
                                                cacheWidth: 72,
                                                fit: BoxFit.cover,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),

                              // 2. 主导航胶囊：首页 | 更新表 | 排行 | 分类
                              _TopNavPill(
                                label: '首页',
                                active: _activePage == 'feed' &&
                                    _activeSection == 'home',
                                onTap: () => _scrollToSection('home'),
                              ),
                              const SizedBox(width: 5),
                              _TopNavPill(
                                label: '更新表',
                                active: _activePage == 'feed' &&
                                    _activeSection == 'schedule',
                                onTap: () => _scrollToSection('schedule'),
                              ),
                              const SizedBox(width: 5),
                              _TopNavPill(
                                label: '排行',
                                active: _activePage == 'feed' &&
                                    _activeSection == 'ranking',
                                onTap: () => _scrollToSection('ranking'),
                              ),
                              const SizedBox(width: 5),
                              _TopNavPill(
                                label: '分类',
                                active: _activePage == 'category',
                                onTap: () => _openSubPage('category'),
                              ),

                              // 3. 左侧弹性拖动区
                              const Expanded(
                                child: DragToMoveArea(
                                  child: SizedBox(height: 58),
                                ),
                              ),

                              // 4. V4.0 正中央拉长胶囊搜索框（点击直达独立「搜索结果页」无缝自动聚焦）
                              Tooltip(
                                message: '点击进入搜索页',
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.text,
                                  child: GestureDetector(
                                    onTap: () => _openSubPage('search'),
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 160),
                                      width: searchW,
                                      height: 36,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 15,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.surfaceElevated,
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: Border.all(
                                          color: _activePage == 'search'
                                              ? palette.accent
                                              : palette.cardBorder,
                                          width: _activePage == 'search'
                                              ? 1.4
                                              : 1.0,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: palette.shadowColor,
                                            blurRadius: 10,
                                            offset: const Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.search_rounded,
                                            size: 16,
                                            color: _activePage == 'search'
                                                ? palette.accentText
                                                : palette.textMuted,
                                          ),
                                          const SizedBox(width: 9),
                                          Expanded(
                                            child: Text(
                                              '搜索番剧、制作公司、标签...',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 13,
                                                color: palette.textPlaceholder,
                                              ),
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: palette.surfaceMuted,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              'Ctrl K',
                                              style: RhodesPalette.mono(
                                                fontSize: 9.5,
                                                fontWeight: FontWeight.w700,
                                                color: palette.textMuted,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                              // 5. 右侧弹性拖动区
                              const Expanded(
                                child: DragToMoveArea(
                                  child: SizedBox(height: 58),
                                ),
                              ),

                              // 6. 最右侧：V4.3.1 显性「主题」调色盘胶囊按钮 + Labs 烧瓶按钮 + 圆形「我」头像按钮 + 窗口控制钮
                              Tooltip(
                                message: '主题与调色盘（当前：${ctrl.themeConfig.baseMode.label}）',
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () => setState(() {
                                      _showPalettePanel = !_showPalettePanel;
                                      if (_showPalettePanel) {
                                        _showLabsPanel = false;
                                        _showMeDrawer = false;
                                      }
                                    }),
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 160),
                                      height: 34,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        color: _showPalettePanel
                                            ? palette.accent
                                            : palette.surfaceElevated,
                                        border: Border.all(
                                          color: _showPalettePanel
                                              ? palette.accent
                                              : palette.cardBorder,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: _showPalettePanel
                                                ? palette.accent
                                                    .withValues(alpha: 0.25)
                                                : palette.shadowColor,
                                            blurRadius: 8,
                                            offset: const Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color: _showPalettePanel
                                                  ? palette.onAccent
                                                  : palette.accent,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Icon(
                                            Icons.palette_outlined,
                                            size: 15.5,
                                            color: _showPalettePanel
                                                ? palette.onAccent
                                                : palette.textPrimary,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            '主题',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: _showPalettePanel
                                                  ? palette.onAccent
                                                  : palette.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),

                              Tooltip(
                                message: '实验性功能',
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () => setState(() {
                                      _showLabsPanel = !_showLabsPanel;
                                      if (_showLabsPanel) {
                                        _showPalettePanel = false;
                                        _showMeDrawer = false;
                                      }
                                    }),
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 160),
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: _showLabsPanel
                                            ? palette.accent
                                            : palette.surfaceElevated,
                                        border: Border.all(
                                          color: _showLabsPanel
                                              ? palette.accent
                                              : palette.cardBorder,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: palette.shadowColor,
                                            blurRadius: 8,
                                            offset: const Offset(0, 2),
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
                                                ? palette.onAccent
                                                : palette.textPrimary,
                                          ),
                                          if ((ctrl.settings
                                                      .heroAmbientBlurEnabled ||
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
                                                decoration: BoxDecoration(
                                                  color: palette.accent,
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

                              // 圆形「我」头像按钮（打开独立全宽「我的」主页）
                              Tooltip(
                                message: '我的个人主页（收藏 / 续播 / 图库 / 设置）',
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () {
                                      if (_activePage == 'profile') {
                                        setState(() => _activePage = 'feed');
                                      } else {
                                        _openSubPage('profile');
                                      }
                                    },
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 160),
                                      width: 36,
                                      height: 36,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: _activePage == 'profile'
                                            ? palette.accent
                                            : palette.surfaceElevated,
                                        border: Border.all(
                                          color: _activePage == 'profile'
                                              ? palette.accent
                                              : palette.cardBorder,
                                          width: _activePage == 'profile'
                                              ? 2.0
                                              : 1.0,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: palette.shadowColor,
                                            blurRadius: 8,
                                            offset: const Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      child: profile.hasCustomAvatar
                                          ? ClipOval(
                                              child: Image.file(
                                                File(profile.avatarPath),
                                                width: 34,
                                                height: 34,
                                                cacheWidth: 80,
                                                fit: BoxFit.cover,
                                              ),
                                            )
                                          : Text(
                                              '我',
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w600,
                                                color: _activePage == 'profile'
                                                    ? palette.onAccent
                                                    : palette.textPrimary,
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
                                  margin:
                                      const EdgeInsets.symmetric(horizontal: 10),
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
                          );
                        },
                      ),
                    ),
                  ),
                ),

                // ==================== V4.3 THEME & PALETTE POPOVER PANEL ====================
                if (_showPalettePanel)
                  Positioned(
                    top: 64,
                    right: (Platform.isWindows ||
                            Platform.isLinux ||
                            Platform.isMacOS)
                        ? 188
                        : 92,
                    width: 356,
                    child: ThemePalettePanel(
                      config: ctrl.themeConfig,
                      onChangeBaseMode: (m) =>
                          unawaited(ctrl.updateThemeConfig(baseMode: m)),
                      onChangeAccentColor: (c) =>
                          unawaited(ctrl.updateThemeConfig(accentColor: c)),
                      onReset: () => unawaited(ctrl.resetThemeConfig()),
                      onClose: () => setState(() => _showPalettePanel = false),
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

                // ==================== SYSTEM & SOURCE CONSOLE DRAWER (从「我的」主页唤起) ====================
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

                // ==================== V4.2 独立「动画标题详情页」 ====================
                if (_activeDetailAnime != null && _modalAnime == null)
                  Positioned.fill(
                    child: AnimeDetailPage(
                      key: ValueKey('detail_${_activeDetailAnime!.work.id}'),
                      controller: ctrl,
                      item: _activeDetailAnime!,
                      onBack: _closeAnimeDetail,
                      onStartPlay: (item, {episode}) => _openPlayerModal(
                        item,
                        initialEpisode: episode,
                      ),
                      onOpenRelatedDetail: (relItem) =>
                          _openAnimeDetail(relItem),
                      onShowToast: _showToast,
                      onMinimizeWindow: _minimizeWindow,
                      onToggleMaximizeWindow: _toggleMaximizeWindow,
                      onCloseApp: _closeAppCleanly,
                      isWindowMaximized: _isWindowMaximized,
                    ),
                  ),

                // ==================== FULL-WINDOW PLAYER PAGE (V4.3 响应全站浅昼/暗夜/昼夜剧场主题) ====================
                if (_modalAnime != null)
                  Positioned.fill(
                    child: Theme(
                      data: RhodesPalette.buildTheme(
                        ctrl.themeConfig,
                        isPlayerPage: true,
                      ),
                      child: PlayerPage(
                        key: _playerPageKey,
                        controller: ctrl,
                        item: _modalAnime!,
                        initialEpisode: _modalInitialEpisode,
                        initialVideoPath: _modalOverrideVideoPath,
                        onBack: _closePlayerModal,
                        onOpenDetail: () => _openAnimeDetail(_modalAnime!),
                        onSwitchAnime: (relItem) => _openAnimeDetail(relItem),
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
    final p = AppThemePalette.of(context);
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
              color: p.surfaceElevated,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: p.glassBorder, width: 1.2),
              boxShadow: [
                BoxShadow(
                  color: p.shadowColor,
                  blurRadius: 32,
                  offset: const Offset(0, 12),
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
                  decoration: BoxDecoration(
                    color: p.surface,
                    border: Border(
                      bottom: BorderSide(color: p.hairline),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.science_outlined,
                        size: 18,
                        color: p.accentText,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '实验性功能',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: p.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'LABS',
                          style: RhodesPalette.mono(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: p.accentText,
                          ),
                        ),
                      ),
                      const Spacer(),
                      InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: () => setState(() => _showLabsPanel = false),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: p.textMuted,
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
                        // 分组 0：网络路由模式（V4.3.2 智能分流直连 + 死代理降级）
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 8),
                          child: Text(
                            'NETWORK ROUTING',
                            style: RhodesPalette.mono(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                              color: p.textMuted,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                          decoration: BoxDecoration(
                            color: p.surfaceMuted,
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: p.accent.withValues(alpha: 0.30),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    '网络路由模式',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    NetworkProxyConfig.labelForMode(s.proxyMode),
                                    style: RhodesPalette.mono(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: p.accentText,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                ProxyHttpClient.describeNetworkMode(),
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: p.textMuted,
                                ),
                              ),
                              const SizedBox(height: 9),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: const [
                                  ('smart', '智能分流（默认）'),
                                  ('direct', '纯直连'),
                                  ('system', '跟随系统代理'),
                                  ('custom', '自定义代理'),
                                ].map((m) {
                                  final active =
                                      NetworkProxyConfig.normalizeMode(
                                            s.proxyMode,
                                          ) ==
                                          m.$1;
                                  return MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      onTap: () async {
                                        await ctrl.updateSettings(
                                          s.copyWith(proxyMode: m.$1),
                                        );
                                        _showToast('网络模式已切至：${m.$2}');
                                      },
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 150),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: active
                                              ? p.accent
                                              : p.surfaceElevated,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: active
                                                ? p.accent
                                                : p.cardBorder,
                                          ),
                                        ),
                                        child: Text(
                                          m.$2,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: active
                                                ? FontWeight.w700
                                                : FontWeight.w600,
                                            color: active
                                                ? p.onAccent
                                                : p.textSecondary,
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
                        const SizedBox(height: 14),

                        // 分组 1：视觉与渲染实验
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 8),
                          child: Text(
                            'VISUAL & RENDERING',
                            style: RhodesPalette.mono(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                              color: p.textMuted,
                            ),
                          ),
                        ),

                        // 实验项 #1：首页氛围模糊背景
                        Container(
                          padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
                          decoration: BoxDecoration(
                            color: p.surfaceMuted,
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: s.heroAmbientBlurEnabled
                                  ? p.accent.withValues(alpha: 0.40)
                                  : p.cardBorder,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '首页氛围模糊背景',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: p.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '基于推荐封面生成全幅动态高斯模糊底图',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: p.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Transform.scale(
                                    scale: 0.86,
                                    child: Switch(
                                      value: s.heroAmbientBlurEnabled,
                                      activeThumbColor: p.onAccent,
                                      activeTrackColor: p.accent,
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
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  child: Divider(height: 1, color: p.hairline),
                                ),
                                Row(
                                  children: [
                                    Text(
                                      '模糊度',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: p.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '$blurVal px',
                                      style: RhodesPalette.mono(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: p.accentText,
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
                                    activeTrackColor: p.accent,
                                    inactiveTrackColor: p.cardBorder,
                                    thumbColor: p.accent,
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
                                    Text(
                                      '背景通透度',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: p.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '$opacityPct%',
                                      style: RhodesPalette.mono(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: p.accentText,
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
                                    activeTrackColor: p.accent,
                                    inactiveTrackColor: p.cardBorder,
                                    thumbColor: p.accent,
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
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        '重置默认参数',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: p.accentText,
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
                            color: p.surfaceMuted,
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: s.seamlessFadeCardEnabled
                                  ? p.accent.withValues(alpha: 0.40)
                                  : p.cardBorder,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '开启羽化融合番剧卡片',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: p.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '更新表海报底部水彩渐变自然消融进卡片文字区',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: p.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Transform.scale(
                                    scale: 0.86,
                                    child: Switch(
                                      value: s.seamlessFadeCardEnabled,
                                      activeThumbColor: p.onAccent,
                                      activeTrackColor: p.accent,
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
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  child: Divider(height: 1, color: p.hairline),
                                ),
                                Row(
                                  children: [
                                    Text(
                                      '羽化过渡高度',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: p.textSecondary,
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '${(s.seamlessFadeHeightRatio * 100).round()}%',
                                      style: RhodesPalette.mono(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: p.accentText,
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
                                    activeTrackColor: p.accent,
                                    inactiveTrackColor: p.cardBorder,
                                    thumbColor: p.accent,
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
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        '重置默认羽化',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: p.accentText,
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
                            color: p.surfaceMuted,
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: s.rankingGalleryStyle == 'flat'
                                  ? p.accent.withValues(alpha: 0.40)
                                  : p.cardBorder,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                '排行页画廊风格',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '切换 TOP 01–05 的层叠景深或经典宽距平铺（均支持首尾无限循环）',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: p.textMuted,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  color: p.canvasBg,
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
                              color: p.textMuted.withValues(alpha: 0.8),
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
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: p.accent.withValues(alpha: 0.28),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              color: active ? p.onAccent : p.textSecondary,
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
    final p = AppThemePalette.of(context);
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
                ? p.accent
                : (_hovered ? p.surfaceElevated : Colors.transparent),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: widget.active ? FontWeight.w600 : FontWeight.w500,
              color: widget.active
                  ? p.onAccent
                  : (_hovered ? p.textPrimary : p.textSecondary),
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
            duration: const Duration(milliseconds: 140),
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hovered
                  ? (widget.isClose
                      ? const Color(0xFFEF4444)
                      : p.surfaceElevated)
                  : Colors.transparent,
            ),
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: _hovered && widget.isClose ? Colors.white : p.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
