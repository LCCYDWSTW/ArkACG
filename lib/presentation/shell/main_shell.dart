import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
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

/// 主界面壳子（V2 无边框精修版）：
/// - 隐藏 Windows 原生黑色标题栏，顶部 68px 罗德岛磨砂顶栏融进最小化/最大化/关闭按钮并支持空白处拖动窗口
/// - 优化顶栏横向分布：左吉祥物预留位 -> 左中「首页/排行/周表」-> 中间可拖动弹性留白 -> 右侧实时搜索框 + 圆形「我」+ 窗口控制钮
/// - 4 屏全屏垂直吸附滚动，导航高亮双向同步
class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.controller});

  final AppController controller;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final PageController _pageController = PageController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _keyboardFocus = FocusNode();

  int _currentPage = 0;
  int _heroIndex = 0;
  DateTime _lastWheelSnap = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _heroTimer;

  AnimeShowcaseItem? _modalAnime;
  String? _modalOverrideVideoPath;

  String _searchQuery = '';
  bool _showSearchDropdown = false;
  bool _isSearching = false;
  List<AnimeShowcaseItem> _searchResults = const [];
  Timer? _searchDebounce;
  bool _mascotSlotHovered = false;
  bool _isWindowMaximized = false;

  String? _toastMessage;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerUpdate);

    _heroTimer = Timer.periodic(const Duration(seconds: 9), (_) {
      if (!mounted || _modalAnime != null) return;
      final count = widget.controller.featuredItems.length;
      if (count > 1) {
        setState(() => _heroIndex = (_heroIndex + 1) % count);
      }
    });
  }

  void _onControllerUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdate);
    _heroTimer?.cancel();
    _toastTimer?.cancel();
    _searchDebounce?.cancel();
    _pageController.dispose();
    _searchCtrl.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  void _showToast(String msg) {
    _toastTimer?.cancel();
    setState(() => _toastMessage = msg);
    _toastTimer = Timer(const Duration(milliseconds: 2800), () {
      if (mounted) setState(() => _toastMessage = null);
    });
  }

  void _jumpToPage(int index) {
    final target = index.clamp(0, 3);
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 460),
        curve: Curves.easeOutCubic,
      );
    }
    setState(() => _currentPage = target);
  }

  Future<void> _openPlayerModal(
    AnimeShowcaseItem item, {
    String? overrideVideoPath,
  }) async {
    setState(() => _showSearchDropdown = false);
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

  void _onSearchInputChanged(String value) {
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
    _searchDebounce = Timer(const Duration(milliseconds: 360), () async {
      final results = await widget.controller.searchRealAnime(value);
      if (!mounted || _searchQuery != value) return;
      setState(() {
        _searchResults = results;
        _isSearching = false;
      });
    });
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (_modalAnime != null || event is! PointerScrollEvent) return;
    final now = DateTime.now();
    if (now.difference(_lastWheelSnap).inMilliseconds < 420) return;

    final dy = event.scrollDelta.dy;
    if (dy > 18 && _currentPage < 3) {
      _lastWheelSnap = now;
      _jumpToPage(_currentPage + 1);
    } else if (dy < -18 && _currentPage > 0) {
      _lastWheelSnap = now;
      _jumpToPage(_currentPage - 1);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (_modalAnime != null) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _closePlayerModal();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final count = widget.controller.featuredItems.length;
    if (count > 1 && _currentPage == 0) {
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        setState(() => _heroIndex = (_heroIndex + 1) % count);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        setState(() => _heroIndex = (_heroIndex - 1 + count) % count);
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
    final featured = ctrl.featuredItems;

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
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 4 屏垂直整页吸附容器
              Listener(
                onPointerSignal: _handlePointerSignal,
                child: PageView(
                  controller: _pageController,
                  scrollDirection: Axis.vertical,
                  physics: const PageScrollPhysics(),
                  onPageChanged: (idx) => setState(() => _currentPage = idx),
                  children: [
                    // 第 1 屏：首页（5 部真实高清番剧全屏轮播）
                    HomePage(
                      featuredItems: featured,
                      heroIndex: _heroIndex,
                      cacheManager: ctrl.cacheManager,
                      isLoading: ctrl.isLoadingCatalog,
                      sourceStatus: ctrl.catalogSourceStatus,
                      onSelectHeroIndex: (idx) =>
                          setState(() => _heroIndex = idx),
                      onOpenPlayer: (item) => _openPlayerModal(item),
                      onScrollToRanking: () => _jumpToPage(1),
                      onRefreshCatalog: () => ctrl.refreshRemoteCatalog(),
                    ),

                    // 第 2 屏：排行（当季热门 / 历史高分 / 剧场版）
                    RankingPage(
                      seasonalItems: ctrl.rankingForTab('seasonal'),
                      topItems: ctrl.rankingForTab('top'),
                      movieItems: ctrl.rankingForTab('movie'),
                      cacheManager: ctrl.cacheManager,
                      sourceStatus: ctrl.catalogSourceStatus,
                      onOpenPlayer: (item) => _openPlayerModal(item),
                      onRefreshCatalog: () => ctrl.refreshRemoteCatalog(),
                    ),

                    // 第 3 屏：周表（真实周一～周日放送）
                    SchedulePage(
                      items: ctrl.calendarItems,
                      cacheManager: ctrl.cacheManager,
                      onOpenPlayer: (item) => _openPlayerModal(item),
                    ),

                    // 第 4 屏：我（个人空间 + 代理/API + TorrServer + 插槽 + 缓存）
                    MePage(
                      controller: ctrl,
                      onOpenPlayer: (item, {overrideVideoPath}) =>
                          _openPlayerModal(
                        item,
                        overrideVideoPath: overrideVideoPath,
                      ),
                      onShowToast: _showToast,
                    ),
                  ],
                ),
              ),

              // 顶部 68px 一体化无边框罗德岛磨砂顶栏（带 DragToMoveArea + 窗口控制按钮）
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 68,
                child: FrostedGlassBox(
                  blur: 22,
                  borderRadius: BorderRadius.zero,
                  color: const Color(0xC2F5F8FA),
                  borderColor: const Color(0xC7FFFFFF),
                  borderWidth: 0,
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x120F172A),
                      blurRadius: 24,
                      offset: Offset(0, 4),
                    ),
                  ],
                  child: Container(
                    decoration: const BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: Color(0xD4FFFFFF),
                          width: 1,
                        ),
                      ),
                    ),
                    padding: const EdgeInsets.only(left: 24, right: 14),
                    child: Row(
                      children: [
                        // a) 最左侧独立吉祥物预留位 (96px，可拖动窗口)
                        DragToMoveArea(
                          child: Tooltip(
                            message: '吉祥物预留位（按住可拖动窗口）',
                            child: MouseRegion(
                              onEnter: (_) =>
                                  setState(() => _mascotSlotHovered = true),
                              onExit: (_) =>
                                  setState(() => _mascotSlotHovered = false),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 200),
                                width: 96,
                                height: 40,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: _mascotSlotHovered
                                        ? RhodesPalette.textPlaceholder
                                            .withValues(alpha: 0.45)
                                        : Colors.transparent,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 24),

                        // b) 偏左大气排布：首页 / 排行 / 周表
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _NavPill(
                              label: '首页',
                              active: _currentPage == 0,
                              onTap: () => _jumpToPage(0),
                            ),
                            const SizedBox(width: 10),
                            _NavPill(
                              label: '排行',
                              active: _currentPage == 1,
                              onTap: () => _jumpToPage(1),
                            ),
                            const SizedBox(width: 10),
                            _NavPill(
                              label: '周表',
                              active: _currentPage == 2,
                              onTap: () => _jumpToPage(2),
                            ),
                          ],
                        ),

                        // 中间宽敞弹性拖动区（拉开视觉分布，鼠标按住即可顺滑拖动无边框窗口）
                        const Expanded(
                          child: DragToMoveArea(
                            child: SizedBox(height: 68),
                          ),
                        ),

                        // c) 右侧功能区：真实即时搜索框 + 圆形「我」+ 极简窗口控制钮
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 248,
                              height: 36,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.84),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: _showSearchDropdown
                                      ? RhodesPalette.accentCyan
                                      : Colors.white.withValues(alpha: 0.94),
                                ),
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
                                        hintText: '搜索真实番剧...',
                                        hintStyle: TextStyle(
                                          fontSize: 13,
                                          color: RhodesPalette.textPlaceholder,
                                        ),
                                        border: InputBorder.none,
                                        isDense: true,
                                        contentPadding: EdgeInsets.zero,
                                      ),
                                      onChanged: _onSearchInputChanged,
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
                            const SizedBox(width: 12),

                            // 圆形「我」按钮
                            Tooltip(
                              message: '个人空间与设置',
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () => _jumpToPage(3),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 180),
                                    width: 38,
                                    height: 38,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: _currentPage == 3
                                          ? RhodesPalette.accentCyan
                                          : Colors.white.withValues(alpha: 0.86),
                                      border: Border.all(
                                        color: _currentPage == 3
                                            ? RhodesPalette.accentCyan
                                            : Colors.white
                                                .withValues(alpha: 0.94),
                                      ),
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Color(0x0D0F172A),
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
                                        color: _currentPage == 3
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
                                height: 20,
                                width: 1,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 12),
                                color: RhodesPalette.textPlaceholder
                                    .withValues(alpha: 0.35),
                              ),
                              _WindowControlBtn(
                                tooltip: '最小化',
                                icon: Icons.remove_rounded,
                                onTap: _minimizeWindow,
                              ),
                              const SizedBox(width: 4),
                              _WindowControlBtn(
                                tooltip: _isWindowMaximized ? '还原' : '最大化',
                                icon: _isWindowMaximized
                                    ? Icons.filter_none_rounded
                                    : Icons.crop_square_rounded,
                                iconSize: _isWindowMaximized ? 14 : 15,
                                onTap: _toggleMaximizeWindow,
                              ),
                              const SizedBox(width: 4),
                              _WindowControlBtn(
                                tooltip: '关闭并自动清理临时缓存',
                                icon: Icons.close_rounded,
                                isClose: true,
                                onTap: _closeAppCleanly,
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // 顶栏实时搜索毛玻璃下拉联想
              if (_showSearchDropdown)
                Positioned(
                  top: 74,
                  right: 176,
                  width: 360,
                  child: FrostedGlassBox(
                    blur: 24,
                    borderRadius: BorderRadius.circular(16),
                    padding: const EdgeInsets.all(8),
                    child: _isSearching
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 20),
                            child: Center(
                              child: SizedBox(
                                width: 20,
                                height: 20,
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
                                  '未搜索到匹配番剧，可尝试日文/英文名或检查代理',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: RhodesPalette.textMuted,
                                  ),
                                ),
                              )
                            : ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxHeight: 360),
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
                                                  BorderRadius.circular(6),
                                              child: SizedBox(
                                                width: 34,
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
                                                      color: RhodesPalette
                                                          .textMain,
                                                    ),
                                                  ),
                                                  Text(
                                                    '${item.work.year} · ${item.work.originalTitle.isNotEmpty ? item.work.originalTitle : item.work.description}',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      color: RhodesPalette
                                                          .textMuted,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              item.work.score,
                                              style: RhodesPalette.mono(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w700,
                                                color: RhodesPalette.accentCyan,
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

              // 毛玻璃播放浮窗 + 纯黑全屏暗黑影院
              if (_modalAnime != null)
                PlayerModalOverlay(
                  controller: ctrl,
                  item: _modalAnime!,
                  initialVideoPath: _modalOverrideVideoPath,
                  onClose: _closePlayerModal,
                  onShowToast: _showToast,
                ),

              // Toast 浮层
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
    );
  }
}

class _NavPill extends StatefulWidget {
  const _NavPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_NavPill> createState() => _NavPillState();
}

class _NavPillState extends State<_NavPill> {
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
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
          decoration: BoxDecoration(
            color: widget.active
                ? RhodesPalette.accentCyan
                : (_hovered
                    ? Colors.white.withValues(alpha: 0.80)
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: widget.active
                  ? Colors.white
                  : (_hovered
                      ? RhodesPalette.textMain
                      : RhodesPalette.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

class _WindowControlBtn extends StatefulWidget {
  const _WindowControlBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.isClose = false,
    this.iconSize = 16,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final bool isClose;
  final double iconSize;

  @override
  State<_WindowControlBtn> createState() => _WindowControlBtnState();
}

class _WindowControlBtnState extends State<_WindowControlBtn> {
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
            duration: const Duration(milliseconds: 150),
            width: 30,
            height: 30,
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
                  : RhodesPalette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
