import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// SECTION 3: 排行 — V3.7 上半区 TOP 01–05 横向滑动轮播画廊 + 下半区 6–50 名紧凑双列榜
class RankingSection extends StatefulWidget {
  const RankingSection({
    super.key,
    required this.seasonItems,
    required this.pastItems,
    required this.allItems,
    required this.movieItems,
    required this.cacheManager,
    required this.onOpenPlayer,
  });

  final List<AnimeShowcaseItem> seasonItems;
  final List<AnimeShowcaseItem> pastItems;
  final List<AnimeShowcaseItem> allItems;
  final List<AnimeShowcaseItem> movieItems;
  final TempCacheManager cacheManager;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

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

  List<AnimeShowcaseItem> get _activePool {
    final pool = switch (_selectedCat) {
      'past' => widget.pastItems,
      'all' => widget.allItems,
      'movie' => widget.movieItems,
      _ => widget.seasonItems,
    };
    if (pool.isNotEmpty) return pool;
    return widget.allItems.isNotEmpty ? widget.allItems : widget.seasonItems;
  }

  @override
  Widget build(BuildContext context) {
    final pool = _activePool;
    final top5 = pool.take(5).toList();
    final restAll =
        pool.length > 5 ? pool.sublist(5) : const <AnimeShowcaseItem>[];
    final maxRest = _expandTo50 ? 45 : 15; // ranks 6..50 or 6..20
    final displayRest = restAll.take(maxRest).toList();
    final endRank = 5 + displayRest.length;

    final viewportHeight = MediaQuery.sizeOf(context).height;
    final galleryHeight = (viewportHeight * 0.52).clamp(380.0, 480.0);

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 36, 28, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section Header (clean, no redundant right English text)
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
                  '排行',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMain,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // UPPER PART: Left 168px Category Sidebar + Right TOP 01–05 Sliding Carousel Gallery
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

              final availableStageW =
                  wide ? (constraints.maxWidth - 168 - 20) : constraints.maxWidth;
              final viewportFraction = availableStageW >= 1180
                  ? 0.62
                  : (availableStageW >= 880
                      ? 0.65
                      : (availableStageW >= 640 ? 0.74 : 0.88));

              final gallery = _RankingCarouselGallery(
                categoryKey: _selectedCat,
                items: top5,
                galleryHeight: galleryHeight,
                viewportFraction: viewportFraction,
                cacheManager: widget.cacheManager,
                onOpenPlayer: widget.onOpenPlayer,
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
            color: const Color(0xB8FFFFFF),
            borderColor: const Color(0xD9FFFFFF),
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header Row
                Container(
                  padding: const EdgeInsets.only(bottom: 12),
                  decoration: const BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: RhodesPalette.hairline),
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
                          const Text(
                            '6 - 50 名',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'SHOWING 06–${endRank.toString().padLeft(2, '0')}',
                            style: RhodesPalette.mono(
                              fontSize: 11,
                              color: RhodesPalette.textMuted,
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
                                color: Colors.white.withValues(alpha: 0.88),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: Colors.black.withValues(alpha: 0.08),
                                ),
                              ),
                              child: Text(
                                _expandTo50 ? '收起列表 (至20名)' : '展开更多 (至50名)',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF4B5866),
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
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Text(
                        '正在同步更多榜单条目...',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: RhodesPalette.textMuted,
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
              color: active
                  ? RhodesPalette.accentCyan
                  : Colors.white.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: active ? RhodesPalette.accentCyan : Colors.white,
              ),
              boxShadow: active
                  ? const [
                      BoxShadow(
                        color: Color(0x2818C8C4),
                        blurRadius: 10,
                        offset: Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? Colors.white : const Color(0xFF4B5866),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 允许桌面端使用鼠标左键拖拽横向滑动轮播
class _DesktopCarouselScrollBehavior extends MaterialScrollBehavior {
  const _DesktopCarouselScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
      };
}

/// TOP 01–05 居中聚焦 + 两侧露头 + 点击平滑滑动轮播画廊
class _RankingCarouselGallery extends StatefulWidget {
  const _RankingCarouselGallery({
    required this.categoryKey,
    required this.items,
    required this.galleryHeight,
    required this.viewportFraction,
    required this.cacheManager,
    required this.onOpenPlayer,
  });

  final String categoryKey;
  final List<AnimeShowcaseItem> items;
  final double galleryHeight;
  final double viewportFraction;
  final TempCacheManager cacheManager;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<_RankingCarouselGallery> createState() =>
      _RankingCarouselGalleryState();
}

class _RankingCarouselGalleryState extends State<_RankingCarouselGallery> {
  late PageController _pageController;
  int _currentIndex = 0;
  bool _galleryHovered = false;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(
      initialPage: 0,
      viewportFraction: widget.viewportFraction,
    );
  }

  @override
  void didUpdateWidget(covariant _RankingCarouselGallery oldWidget) {
    super.didUpdateWidget(oldWidget);

    final categoryChanged = widget.categoryKey != oldWidget.categoryKey;
    final fractionChanged =
        (widget.viewportFraction - oldWidget.viewportFraction).abs() > 0.001;

    if (fractionChanged) {
      final int targetPage = categoryChanged
          ? 0
          : _currentIndex
              .clamp(0, math.max(0, widget.items.length - 1))
              .toInt();
      final oldController = _pageController;
      _pageController = PageController(
        initialPage: targetPage,
        viewportFraction: widget.viewportFraction,
      );
      _currentIndex = targetPage;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldController.dispose();
      });
    } else if (categoryChanged) {
      _currentIndex = 0;
      if (_pageController.hasClients) {
        _pageController.animateToPage(
          0,
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
        );
      }
    } else if (widget.items.isNotEmpty &&
        _currentIndex >= widget.items.length) {
      _currentIndex = widget.items.length - 1;
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _animateToRank(int index) {
    if (widget.items.isEmpty) return;
    final safeIdx = index.clamp(0, widget.items.length - 1);
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        safeIdx,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    } else {
      setState(() => _currentIndex = safeIdx);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) {
      return Container(
        height: widget.galleryHeight,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
        ),
        alignment: Alignment.center,
        child: const CircularProgressIndicator(
          color: RhodesPalette.accentCyan,
        ),
      );
    }

    final safeCurrent = _currentIndex.clamp(0, items.length - 1);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          onEnter: (_) => setState(() => _galleryHovered = true),
          onExit: (_) => setState(() => _galleryHovered = false),
          child: SizedBox(
            height: widget.galleryHeight,
            child: Stack(
              alignment: Alignment.center,
              children: [
                ScrollConfiguration(
                  behavior: const _DesktopCarouselScrollBehavior(),
                  child: PageView.builder(
                    controller: _pageController,
                    itemCount: items.length,
                    clipBehavior: Clip.hardEdge,
                    physics: const BouncingScrollPhysics(
                      parent: PageScrollPhysics(),
                    ),
                    onPageChanged: (idx) {
                      if (_currentIndex != idx) {
                        setState(() => _currentIndex = idx);
                      }
                    },
                    itemBuilder: (context, idx) {
                      final item = items[idx];
                      return AnimatedBuilder(
                        animation: _pageController,
                        builder: (context, _) {
                          final page = (_pageController.hasClients &&
                                  _pageController.position.haveDimensions)
                              ? (_pageController.page ??
                                  safeCurrent.toDouble())
                              : safeCurrent.toDouble();
                          final delta = (page - idx).abs().clamp(0.0, 1.0);
                          final scale = lerpDouble(1.0, 0.90, delta)!;
                          final opacity = lerpDouble(1.0, 0.55, delta)!;
                          final isCentered = idx == safeCurrent;

                          return Center(
                            child: Transform.scale(
                              scale: scale,
                              child: Opacity(
                                opacity: opacity,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 12,
                                  ),
                                  child: _CarouselRankCard(
                                    key: ValueKey(
                                      'carousel_${widget.categoryKey}_${item.work.id}_$idx',
                                    ),
                                    rankIndex: idx,
                                    item: item,
                                    isCentered: isCentered,
                                    focusAmount: 1.0 - delta,
                                    cacheManager: widget.cacheManager,
                                    onTapCard: () {
                                      if (isCentered) {
                                        widget.onOpenPlayer(item);
                                      } else {
                                        _animateToRank(idx);
                                      }
                                    },
                                    onPlay: () {
                                      if (isCentered) {
                                        widget.onOpenPlayer(item);
                                      } else {
                                        _animateToRank(idx);
                                      }
                                    },
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),

                // Left Edge Hover Arrow (<)
                Positioned(
                  left: 10,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: _galleryHovered && safeCurrent > 0 ? 1.0 : 0.0,
                    child: IgnorePointer(
                      ignoring: !(_galleryHovered && safeCurrent > 0),
                      child: _GalleryArrowButton(
                        icon: Icons.chevron_left_rounded,
                        tooltip: '上一名',
                        onTap: () => _animateToRank(safeCurrent - 1),
                      ),
                    ),
                  ),
                ),

                // Right Edge Hover Arrow (>)
                Positioned(
                  right: 10,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: _galleryHovered && safeCurrent < items.length - 1
                        ? 1.0
                        : 0.0,
                    child: IgnorePointer(
                      ignoring:
                          !(_galleryHovered && safeCurrent < items.length - 1),
                      child: _GalleryArrowButton(
                        icon: Icons.chevron_right_rounded,
                        tooltip: '下一名',
                        onTap: () => _animateToRank(safeCurrent + 1),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Bottom Rank Index Pills: 01 02 03 04 05
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(items.length, (idx) {
            final active = idx == safeCurrent;
            final label = (idx + 1).toString().padLeft(2, '0');
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: _RankIndexPill(
                label: label,
                active: active,
                onTap: () => _animateToRank(idx),
              ),
            );
          }),
        ),
      ],
    );
  }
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
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: ClipOval(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _hovered
                      ? RhodesPalette.accentCyan.withValues(alpha: 0.92)
                      : const Color(0x990F172A),
                  border: Border.all(
                    color: _hovered
                        ? RhodesPalette.accentCyan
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
                  color: Colors.white,
                ),
              ),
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
                ? RhodesPalette.accentCyan
                : (_hovered
                    ? Colors.white.withValues(alpha: 0.96)
                    : Colors.white.withValues(alpha: 0.72)),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: widget.active
                  ? RhodesPalette.accentCyan
                  : (_hovered
                      ? RhodesPalette.accentCyan.withValues(alpha: 0.45)
                      : Colors.white.withValues(alpha: 0.9)),
            ),
            boxShadow: widget.active
                ? const [
                    BoxShadow(
                      color: Color(0x3018C8C4),
                      blurRadius: 12,
                      offset: Offset(0, 3),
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
                  ? Colors.white
                  : (_hovered
                      ? RhodesPalette.accentCyan
                      : RhodesPalette.textMuted),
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
    super.key,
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
    final work = widget.item.work;
    final rankStr = (widget.rankIndex + 1).toString().padLeft(2, '0');
    final posterUrl = work.hasPoster ? work.posterUrl : work.bannerUrl;
    final tags = _extractTags(work);
    final shadowAlpha = (0.28 * widget.focusAmount).clamp(0.04, 0.30);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTapCard,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Color.fromRGBO(15, 23, 42, shadowAlpha),
                blurRadius: 28 * widget.focusAmount + 8,
                offset: Offset(0, 12 * widget.focusAmount + 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Ambient Blurred Poster Backdrop (100% full-bleed, zero seam)
                Positioned.fill(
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
                          fit: BoxFit.cover,
                          alignment: Alignment.center,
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
                  padding: const EdgeInsets.all(20),
                  child: LayoutBuilder(
                    builder: (context, inner) {
                      final maxPosterH = inner.maxHeight;
                      final idealPosterW = maxPosterH * (2 / 3);
                      final posterW =
                          math.min(idealPosterW, inner.maxWidth * 0.42);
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
                                borderRadius: BorderRadius.circular(14),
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
                                borderRadius: BorderRadius.circular(13.2),
                                child: RhodesCachedImage(
                                  url: posterUrl,
                                  cacheManager: widget.cacheManager,
                                  width: posterW,
                                  height: posterH,
                                  fit: BoxFit.cover,
                                  alignment: Alignment.center,
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: compactText ? 16 : 24),

                          // Right Vertically Centered Info Column
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Minimal Badges Row: TOP 01 + Score + Episodes + Tags
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: RhodesPalette.accentCyan,
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        'TOP $rankStr',
                                        style: RhodesPalette.mono(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.8,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 9,
                                        vertical: 4,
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
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: const Color(0xFFFCD34D),
                                        ),
                                      ),
                                    ),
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
                                ),
                                const SizedBox(height: 14),

                                // Large Bold White Title (max 2 lines)
                                Text(
                                  work.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: compactText ? 21 : 26,
                                    fontWeight: FontWeight.w800,
                                    height: 1.24,
                                    color: Colors.white,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                const SizedBox(height: 12),

                                // 3–4 Lines Crisp Synopsis
                                Text(
                                  work.description.trim().isNotEmpty
                                      ? work.description.trim()
                                      : '暂无剧情简介，点击立即观看探索本作。',
                                  maxLines: compactText ? 3 : 4,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: compactText ? 12.5 : 13.5,
                                    height: 1.6,
                                    color: Colors.white.withValues(alpha: 0.84),
                                  ),
                                ),
                                const SizedBox(height: 20),

                                // Clean Primary Cyan CTA Button
                                ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: RhodesPalette.accentCyan,
                                    foregroundColor: Colors.white,
                                    elevation: 0,
                                    shadowColor: Colors.transparent,
                                    shape: const StadiumBorder(),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 22,
                                      vertical: 13,
                                    ),
                                  ),
                                  onPressed: widget.onPlay,
                                  icon: const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 19,
                                  ),
                                  label: const Text(
                                    '立即观看',
                                    style: TextStyle(
                                      fontSize: 13.5,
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
              ],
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
                ? Colors.white.withValues(alpha: 0.84)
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
                        ? RhodesPalette.accentCyan
                        : RhodesPalette.rankNumberMuted,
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
                    color: Colors.white.withValues(alpha: 0.88),
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x141C242B),
                      blurRadius: 6,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(7.5),
                  child: RhodesCachedImage(
                    url: work.hasPoster ? work.posterUrl : work.bannerUrl,
                    cacheManager: widget.cacheManager,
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
                        color: _hovered
                            ? RhodesPalette.accentCyan
                            : RhodesPalette.textMain,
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
                          style: const TextStyle(
                            fontSize: 12,
                            color: RhodesPalette.textMuted,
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
