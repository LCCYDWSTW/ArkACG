import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// SECTION 3: 排行 — 上半区 EPOQUE Top 1–5 竖幅艺术手风琴 + 下半区 6–50 名紧凑双列榜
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
  int _activeEpoqueIdx = 1; // 默认展开第 2 名，呈现对称 EPOQUE 艺术画廊视觉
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

  String _wordmarkFor(Work w) {
    final raw = w.originalTitle.isNotEmpty ? w.originalTitle : w.title;
    final ascii = raw.replaceAll(RegExp(r'[^A-Za-z0-9\s\-:&!×]'), '').trim();
    if (ascii.length >= 3) {
      return ascii.toUpperCase().split(RegExp(r'\s+')).take(2).join(' ');
    }
    return 'ARCHIVE ${w.year}';
  }

  @override
  Widget build(BuildContext context) {
    final pool = _activePool;
    final top5 = pool.take(5).toList();
    final restAll = pool.length > 5 ? pool.sublist(5) : const <AnimeShowcaseItem>[];
    final maxRest = _expandTo50 ? 45 : 15; // ranks 6..50 or 6..20
    final displayRest = restAll.take(maxRest).toList();
    final endRank = 5 + displayRest.length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 36, 28, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section Header
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
              Text(
                'TOP 01–05 EPOQUE GALLERY & 06–50 LIST',
                style: RhodesPalette.mono(
                  fontSize: 11.5,
                  color: RhodesPalette.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // UPPER PART: Left 168px Category Sidebar + Right EPOQUE Top 1–5 Accordion
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 900;

              final sidebar = SizedBox(
                width: wide ? 168 : double.infinity,
                height: wide ? 440 : null,
                child: wide
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ..._categories.map((c) => _buildCatButton(c.$1, c.$2)),
                          const Spacer(),
                          FrostedGlassBox(
                            blur: 20,
                            borderRadius: BorderRadius.circular(16),
                            color: const Color(0xB8FFFFFF),
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'COLLECTION',
                                  style: RhodesPalette.mono(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: RhodesPalette.textMain,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                const Text(
                                  '点击右侧任意竖幅画面即可平滑展开，支持直接唤起播放。',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: RhodesPalette.textMuted,
                                    height: 1.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _categories
                            .map((c) => _buildCatButton(c.$1, c.$2, compact: true))
                            .toList(),
                      ),
              );

              final accordion = Container(
                height: 440,
                decoration: BoxDecoration(
                  color: const Color(0xFF0F141B),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.85),
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x291C242B),
                      blurRadius: 44,
                      offset: Offset(0, 18),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(17.5),
                  child: top5.isEmpty
                      ? const Center(
                          child: CircularProgressIndicator(
                            color: RhodesPalette.accentCyan,
                          ),
                        )
                      : LayoutBuilder(
                          builder: (context, stageBox) {
                            final count = top5.length;
                            final safeActive = _activeEpoqueIdx.clamp(0, count - 1);
                            const activeWeight = 3.4;
                            const collapsedWeight = 0.9;
                            final totalWeight =
                                activeWeight + (count - 1) * collapsedWeight;
                            final totalW = stageBox.maxWidth;

                            return Row(
                              children: List.generate(count, (idx) {
                                final isActive = idx == safeActive;
                                final targetW = totalW *
                                    ((isActive ? activeWeight : collapsedWeight) /
                                        totalWeight);
                                return _EpoqueStrip(
                                  key: ValueKey('epoque_${top5[idx].work.id}_$idx'),
                                  width: targetW,
                                  rankIndex: idx,
                                  isActive: isActive,
                                  isLast: idx == count - 1,
                                  item: top5[idx],
                                  wordmark: _wordmarkFor(top5[idx].work),
                                  cacheManager: widget.cacheManager,
                                  onExpand: () =>
                                      setState(() => _activeEpoqueIdx = idx),
                                  onPlay: () => widget.onOpenPlayer(top5[idx]),
                                );
                              }),
                            );
                          },
                        ),
                ),
              );

              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    sidebar,
                    const SizedBox(width: 20),
                    Expanded(child: accordion),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  sidebar,
                  const SizedBox(height: 14),
                  accordion,
                ],
              );
            },
          ),
          const SizedBox(height: 20),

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
          onTap: () => setState(() {
            _selectedCat = key;
            _activeEpoqueIdx = 1;
          }),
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

class _EpoqueStrip extends StatefulWidget {
  const _EpoqueStrip({
    super.key,
    required this.width,
    required this.rankIndex,
    required this.isActive,
    required this.isLast,
    required this.item,
    required this.wordmark,
    required this.cacheManager,
    required this.onExpand,
    required this.onPlay,
  });

  final double width;
  final int rankIndex;
  final bool isActive;
  final bool isLast;
  final AnimeShowcaseItem item;
  final String wordmark;
  final TempCacheManager cacheManager;
  final VoidCallback onExpand;
  final VoidCallback onPlay;

  @override
  State<_EpoqueStrip> createState() => _EpoqueStripState();
}

class _EpoqueStripState extends State<_EpoqueStrip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final work = widget.item.work;
    final rankStr = (widget.rankIndex + 1).toString().padLeft(2, '0');

    return MouseRegion(
      cursor: widget.isActive
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.isActive ? null : widget.onExpand,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
          width: widget.width,
          height: 440,
          decoration: BoxDecoration(
            border: widget.isLast
                ? null
                : Border(
                    right: BorderSide(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
          ),
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Full-Bleed Artwork with smooth brightness transition
                AnimatedScale(
                  duration: const Duration(milliseconds: 520),
                  curve: Curves.easeOutCubic,
                  scale: widget.isActive ? 1.0 : (_hovered ? 1.06 : 1.03),
                  child: RhodesCachedImage(
                    url: work.hasPoster ? work.posterUrl : work.bannerUrl,
                    cacheManager: widget.cacheManager,
                    fit: BoxFit.cover,
                    alignment: const Alignment(0, -0.2),
                  ),
                ),

                // Collapsed dark dim veil (lifts on hover / active)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 400),
                  color: widget.isActive
                      ? Colors.black.withValues(alpha: 0.08)
                      : (_hovered
                          ? Colors.black.withValues(alpha: 0.22)
                          : Colors.black.withValues(alpha: 0.42)),
                ),

                // Collapsed Overlay: Top-left rank pill + bottom gradient title
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 220),
                  opacity: widget.isActive ? 0.0 : 1.0,
                  child: IgnorePointer(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.topLeft,
                          child: Container(
                            margin: const EdgeInsets.all(12),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.56),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.22),
                              ),
                            ),
                            child: Text(
                              rankStr,
                              style: RhodesPalette.mono(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.fromLTRB(10, 26, 10, 12),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [
                                Color(0xCC000000),
                                Color(0x66000000),
                                Colors.transparent,
                              ],
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                work.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '★ ${work.score}',
                                style: RhodesPalette.mono(
                                  fontSize: 10,
                                  color: const Color(0xFF5EEAD4),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Expanded EPOQUE Showcase Overlay (Wordmark + Dark-Glass Bottom Band)
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 300),
                  opacity: widget.isActive ? 1.0 : 0.0,
                  child: IgnorePointer(
                    ignoring: !widget.isActive,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Serif Magazine Wordmark
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.wordmark,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: 'Georgia',
                                  fontSize: 30,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 4.5,
                                  color: Colors.white,
                                  shadows: [
                                    Shadow(
                                      color: Color(0xB8000000),
                                      blurRadius: 20,
                                      offset: Offset(0, 4),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Container(
                                    width: 28,
                                    height: 1,
                                    color: Colors.white.withValues(alpha: 0.72),
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    'TOP $rankStr · COLLECTION · ★ ${work.score}',
                                    style: RhodesPalette.mono(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 1.8,
                                      color: Colors.white.withValues(alpha: 0.92),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Container(
                                      height: 1,
                                      color:
                                          Colors.white.withValues(alpha: 0.36),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),

                        // Dark-Glass Bottom Band (Arknights EPOQUE style)
                        ClipRect(
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 16,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.62),
                                border: Border(
                                  top: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.16),
                                  ),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                work.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 20,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: Colors.white
                                                    .withValues(alpha: 0.15),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                              child: Text(
                                                widget.item.primaryEdition,
                                                style: RhodesPalette.mono(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                  color:
                                                      const Color(0xFF5EEAD4),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          work.description,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.white
                                                .withValues(alpha: 0.78),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: RhodesPalette.accentCyan,
                                      foregroundColor: Colors.white,
                                      elevation: 0,
                                      shape: const StadiumBorder(),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 18,
                                        vertical: 11,
                                      ),
                                    ),
                                    onPressed: widget.onPlay,
                                    icon: const Icon(
                                      Icons.play_arrow_rounded,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      '立即观看',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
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
