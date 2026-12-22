import 'dart:async';
import 'dart:io';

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
            if (_showSearchDropdown) {
              setState(() => _showSearchDropdown = false);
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
                      // SECTION 1: V3.6 黄金比例 Hero 推荐区（氛围背景自然延伸至半透明顶栏背后）
                      KeyedSubtree(
                        key: _homeKey,
                        child: Builder(
                          builder: (_) {
                            final featured = ctrl.featuredItems;
                            final activeWorkId = featured.isNotEmpty
                                ? featured[_heroIndex % featured.length].work.id
                                : '';
                            return HeroSection(
                              featuredItems: featured,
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
                              isFavorited: ctrl.isWorkFavorited(activeWorkId),
                              onPrevHero: _prevHero,
                              onNextHero: _nextHero,
                              onSelectHeroIndex: (idx) =>
                                  setState(() => _heroIndex = idx),
                              onOpenPlayer: (item) => _openPlayerModal(item),
                              onToggleFavorite: (item) async {
                                final fav = await ctrl.toggleFavoriteWork(item);
                                _showToast(
                                  fav
                                      ? '已追番收藏「${item.work.title}」'
                                      : '已取消追番「${item.work.title}」',
                                );
                              },
                              onRefreshCatalog: () =>
                                  ctrl.refreshRemoteCatalog(),
                              onChangePoster: (item, path) async {
                                await ctrl.setCustomWallpaperForWork(
                                  item,
                                  path,
                                );
                                _showToast('已更新「${item.work.title}」的本地高清封面');
                              },
                              onUpdateAmbient: ({
                                bool? enabled,
                                double? blurSigma,
                                double? opacity,
                                bool persist = true,
                              }) {
                                unawaited(
                                  ctrl.updateHeroAmbientSettings(
                                    enabled: enabled,
                                    blurSigma: blurSigma,
                                    opacity: opacity,
                                    persist: persist,
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),

                      // SECTION 2: 更新表（季度下拉 + 周一～周日 + 5 列 3:4 竖版海报网格）
                      KeyedSubtree(
                        key: _scheduleKey,
                        child: ScheduleSection(
                          calendarItems: ctrl.calendarItems,
                          cacheManager: ctrl.cacheManager,
                          onLoadSeason: (season) =>
                              ctrl.loadSeasonSchedule(season),
                          onOpenPlayer: (item) => _openPlayerModal(item),
                        ),
                      ),

                      // SECTION 3: 排行（EPOQUE Top 1–5 竖幅手风琴 + 6–50 名紧凑双列榜）
                      KeyedSubtree(
                        key: _rankingKey,
                        child: RankingSection(
                          seasonItems: ctrl.rankingForTab('season'),
                          pastItems: ctrl.rankingForTab('past'),
                          allItems: ctrl.rankingForTab('all'),
                          movieItems: ctrl.rankingForTab('movie'),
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

                          // 圆形「我」按钮（唤起右侧 Personal Console. 抽屉）
                          Tooltip(
                            message: '个人终端控制台',
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () => setState(
                                  () => _showMeDrawer = !_showMeDrawer,
                                ),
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

                // ==================== INSTANT SEARCH DROPDOWN ====================
                if (_showSearchDropdown)
                  Positioned(
                    top: 64,
                    right: 162,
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
