import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../domain/models/anime_models.dart';
import '../pages/home_page.dart';
import '../pages/me_page.dart';
import '../pages/ranking_page.dart';
import '../pages/schedule_page.dart';
import '../player_modal/player_modal.dart';

/// 主界面壳子（1:1 还原 anime-channel-prototype.html）：
/// - 顶部 68px 悬浮磨砂毛玻璃导航栏：左 96px 吉祥物预留空位 + 中间 首页/排行/周表 + 右侧搜索框 + 圆形「我」
/// - 4 屏全屏垂直整页吸附滚动（PageView + 桌面滚轮防抖吸附），顶部导航自动高亮同步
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
  bool _mascotSlotHovered = false;

  String? _toastMessage;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerUpdate);

    // 每 8 秒自动切换首屏大图（仅当播放浮窗关闭时）
    _heroTimer = Timer.periodic(const Duration(seconds: 8), (_) {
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
    _pageController.dispose();
    _searchCtrl.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  void _showToast(String msg) {
    _toastTimer?.cancel();
    setState(() => _toastMessage = msg);
    _toastTimer = Timer(const Duration(milliseconds: 2600), () {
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

  void _openPlayerModal(AnimeShowcaseItem item, {String? overrideVideoPath}) {
    setState(() {
      _showSearchDropdown = false;
      _modalAnime = item;
      _modalOverrideVideoPath = overrideVideoPath;
    });
  }

  void _closePlayerModal() {
    setState(() {
      _modalAnime = null;
      _modalOverrideVideoPath = null;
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

  @override
  Widget build(BuildContext context) {
    final items = widget.controller.items;
    final featured = widget.controller.featuredItems;

    final searchMatches = _searchQuery.trim().isEmpty
        ? const <AnimeShowcaseItem>[]
        : items.where((a) {
            final q = _searchQuery.trim().toLowerCase();
            return a.work.title.toLowerCase().contains(q) ||
                a.work.description.toLowerCase().contains(q);
          }).toList();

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
              // 4-Screen Full-Page Vertical Scroll-Snap Container
              Listener(
                onPointerSignal: _handlePointerSignal,
                child: PageView(
                  controller: _pageController,
                  scrollDirection: Axis.vertical,
                  physics: const PageScrollPhysics(),
                  onPageChanged: (idx) => setState(() => _currentPage = idx),
                  children: [
                    // 第 1 屏：首页（100% 铺满全屏零白边零圆角）
                    HomePage(
                      featuredItems: featured,
                      heroIndex: _heroIndex,
                      onSelectHeroIndex: (idx) =>
                          setState(() => _heroIndex = idx),
                      onOpenPlayer: (item) => _openPlayerModal(item),
                      onScrollToRanking: () => _jumpToPage(1),
                    ),

                    // 第 2 屏：排行
                    RankingPage(
                      items: items,
                      onOpenPlayer: (item) => _openPlayerModal(item),
                    ),

                    // 第 3 屏：周表
                    SchedulePage(
                      items: items,
                      onOpenPlayer: (item) => _openPlayerModal(item),
                    ),

                    // 第 4 屏：我（个人空间）
                    MePage(
                      controller: widget.controller,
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

              // Fixed Floating 68px Translucent Top Nav Bar
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 68,
                child: FrostedGlassBox(
                  blur: 22,
                  borderRadius: BorderRadius.zero,
                  color: const Color(0xB8F5F8FA),
                  borderColor: const Color(0xC7FFFFFF),
                  borderWidth: 0,
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x0F0F172A),
                      blurRadius: 24,
                      offset: Offset(0, 4),
                    ),
                  ],
                  child: Container(
                    decoration: const BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: Color(0xC7FFFFFF),
                          width: 1,
                        ),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1280),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            // a) 最左侧：吉祥物预留空位 (~96px)
                            Tooltip(
                              message: '吉祥物预留位',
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

                            // b) 中间主导航：首页 / 排行 / 周表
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

                            // c) 右侧功能区：搜索框 + 圆形「我」按钮
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 230,
                                  height: 36,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.80),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: _showSearchDropdown
                                          ? RhodesPalette.accentCyan
                                          : Colors.white.withValues(alpha: 0.92),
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
                                            hintText: '搜索',
                                            hintStyle: TextStyle(
                                              fontSize: 13,
                                              color:
                                                  RhodesPalette.textPlaceholder,
                                            ),
                                            border: InputBorder.none,
                                            isDense: true,
                                            contentPadding: EdgeInsets.zero,
                                          ),
                                          onChanged: (v) {
                                            setState(() {
                                              _searchQuery = v;
                                              _showSearchDropdown =
                                                  v.trim().isNotEmpty;
                                            });
                                          },
                                        ),
                                      ),
                                      const Icon(
                                        Icons.search_rounded,
                                        size: 16,
                                        color: RhodesPalette.textMuted,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),

                                // d) 圆形「我」按钮
                                Tooltip(
                                  message: '个人空间',
                                  child: MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      onTap: () => _jumpToPage(3),
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 180),
                                        width: 40,
                                        height: 40,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: _currentPage == 3
                                              ? RhodesPalette.accentCyan
                                              : Colors.white
                                                  .withValues(alpha: 0.82),
                                          border: Border.all(
                                            color: _currentPage == 3
                                                ? RhodesPalette.accentCyan
                                                : Colors.white
                                                    .withValues(alpha: 0.92),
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
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // Instant Frosted Search Dropdown
              if (_showSearchDropdown)
                Positioned(
                  top: 74,
                  right: 78,
                  width: 310,
                  child: FrostedGlassBox(
                    blur: 22,
                    borderRadius: BorderRadius.circular(16),
                    padding: const EdgeInsets.all(8),
                    child: searchMatches.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Text(
                              '未找到相关番剧',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: RhodesPalette.textMuted,
                              ),
                            ),
                          )
                        : ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 300),
                            child: ListView.separated(
                              shrinkWrap: true,
                              itemCount: searchMatches.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 4),
                              itemBuilder: (_, idx) {
                                final item = searchMatches[idx];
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
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                item.work.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: RhodesPalette.textMain,
                                                ),
                                              ),
                                              Text(
                                                item.work.description,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color:
                                                      RhodesPalette.textMuted,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: RhodesPalette.accentCyan
                                                .withValues(alpha: 0.15),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            item.primaryEdition,
                                            style: const TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w600,
                                              color:
                                                  RhodesPalette.accentCyanDark,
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

              // Frosted-Glass Player Modal & Pure-Black Fullscreen Cinema Mode
              if (_modalAnime != null)
                PlayerModalOverlay(
                  controller: widget.controller,
                  item: _modalAnime!,
                  initialVideoPath: _modalOverrideVideoPath,
                  onClose: _closePlayerModal,
                  onShowToast: _showToast,
                ),

              // Toast Notification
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
                    ? Colors.white.withValues(alpha: 0.78)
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
