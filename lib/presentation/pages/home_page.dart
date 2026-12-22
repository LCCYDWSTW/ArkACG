import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// SECTION 1: 首页 — 一体化全宽无边距罗德岛毛玻璃首屏（无 Featured 顶条）
/// - 左侧：3:4 无裁切高清竖版原画海报 + 悬停切换箭头 + 悬停播放提示
/// - 右侧：顶部留白，底部沉稳锚定番剧简中标题、类型标签、评分集数元数据与 2–3 行简介
class HeroSection extends StatefulWidget {
  const HeroSection({
    super.key,
    required this.featuredItems,
    required this.heroIndex,
    required this.cacheManager,
    required this.isLoading,
    required this.sourceStatus,
    required this.onPrevHero,
    required this.onNextHero,
    required this.onOpenPlayer,
    required this.onRefreshCatalog,
    required this.onChangePoster,
  });

  final List<AnimeShowcaseItem> featuredItems;
  final int heroIndex;
  final TempCacheManager cacheManager;
  final bool isLoading;
  final String sourceStatus;
  final VoidCallback onPrevHero;
  final VoidCallback onNextHero;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final VoidCallback onRefreshCatalog;
  final Future<void> Function(AnimeShowcaseItem item, String localPath)
      onChangePoster;

  @override
  State<HeroSection> createState() => _HeroSectionState();
}

class _HeroSectionState extends State<HeroSection> {
  bool _posterHovered = false;
  bool _introHovered = false;

  Future<void> _pickLocalPoster(AnimeShowcaseItem item) async {
    const group = XTypeGroup(
      label: '高清封面图片',
      extensions: ['jpg', 'jpeg', 'png', 'webp'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.onChangePoster(item, file.path);
  }

  List<String> _extractGenrePills(Work work) {
    const skip = {'all', 'season', 'seasonal', 'past', 'top', 'movie', 'calendar', 'local'};
    final genres = work.categories.where((c) => !skip.contains(c)).take(4).toList();
    if (genres.isNotEmpty) return genres;
    return const ['高清番剧', '简中字幕', '高分精选'];
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.featuredItems;
    if (list.isEmpty) {
      return FrostedGlassBox(
        blur: 22,
        borderRadius: BorderRadius.zero,
        showHorizontalBorder: false,
        color: const Color(0xB8FFFFFF),
        borderColor: const Color(0xD9FFFFFF),
        child: Container(
          height: 500,
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.isLoading)
                const CircularProgressIndicator(color: RhodesPalette.accentCyan)
              else
                const Icon(
                  Icons.cloud_off_rounded,
                  color: RhodesPalette.accentCyan,
                  size: 38,
                ),
              const SizedBox(height: 14),
              Text(
                widget.sourceStatus,
                style: const TextStyle(
                  color: RhodesPalette.textMuted,
                  fontSize: 13.5,
                ),
              ),
              if (!widget.isLoading) ...[
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: RhodesPalette.accentCyan,
                    foregroundColor: Colors.white,
                    shape: const StadiumBorder(),
                  ),
                  onPressed: widget.onRefreshCatalog,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('重新加载 Bangumi 番剧库'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final safeIdx = widget.heroIndex % list.length;
    final current = list[safeIdx];
    final work = current.work;
    final genres = _extractGenrePills(work);
    final posterUrl =
        work.hasCustomWallpaper ? work.customWallpaperPath : work.posterUrl;

    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.zero,
      showHorizontalBorder: false,
      color: const Color(0xB8FFFFFF),
      borderColor: const Color(0xD9FFFFFF),
      boxShadow: const [
        BoxShadow(
          color: Color(0x101C242B),
          blurRadius: 34,
          offset: Offset(0, 12),
        ),
      ],
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 780;
          final posterW = constraints.maxWidth >= 1120 ? 310.0 : 276.0;

          final posterWidget = SizedBox(
            width: posterW,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _posterHovered = true),
              onExit: (_) => setState(() => _posterHovered = false),
              child: GestureDetector(
                onTap: () => widget.onOpenPlayer(current),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  transform: Matrix4.translationValues(
                    0,
                    _posterHovered ? -4.0 : 0.0,
                    0,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.88),
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x291C242B),
                        blurRadius: 36,
                        offset: Offset(0, 16),
                      ),
                      BoxShadow(
                        color: Color(0x141C242B),
                        blurRadius: 10,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(13.5),
                    child: AspectRatio(
                      aspectRatio: 3 / 4,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 350),
                            child: SizedBox.expand(
                              key: ValueKey('${work.id}_$posterUrl'),
                              child: RhodesCachedImage(
                                url: posterUrl,
                                cacheManager: widget.cacheManager,
                                fit: BoxFit.cover,
                                alignment: const Alignment(0, -0.15),
                              ),
                            ),
                          ),
                          // Subtle Diagonal Poster Glass Sheen
                          IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Colors.white.withValues(alpha: 0.22),
                                    Colors.transparent,
                                    Colors.transparent,
                                  ],
                                  stops: const [0.0, 0.40, 1.0],
                                ),
                              ),
                            ),
                          ),
                          // Top-Left Cyan Badge (#01)
                          Positioned(
                            top: 12,
                            left: 12,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: RhodesPalette.accentCyan,
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x26000000),
                                    blurRadius: 6,
                                    offset: Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Text(
                                '本季精选 #${(safeIdx + 1).toString().padLeft(2, '0')}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          // Bottom-Right Edition Badge
                          Positioned(
                            right: 12,
                            bottom: 12,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xC71C242B),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                current.primaryEdition,
                                style: RhodesPalette.mono(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          // Hover Play Cue
                          AnimatedOpacity(
                            opacity: _posterHovered ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 200),
                            child: Container(
                              color: Colors.black.withValues(alpha: 0.16),
                              alignment: Alignment.center,
                              child: Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: RhodesPalette.accentCyan
                                      .withValues(alpha: 0.92),
                                  shape: BoxShape.circle,
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x40000000),
                                      blurRadius: 16,
                                      offset: Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: const Icon(
                                  Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 28,
                                ),
                              ),
                            ),
                          ),
                          // Hover-Only Prev / Next Switchers on Poster Edges
                          AnimatedOpacity(
                            opacity: _posterHovered ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 180),
                            child: Stack(
                              children: [
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: Padding(
                                    padding: const EdgeInsets.only(left: 10),
                                    child: _PosterNavArrow(
                                      icon: Icons.chevron_left_rounded,
                                      tooltip: '上一部 (←)',
                                      onTap: widget.onPrevHero,
                                    ),
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: Padding(
                                    padding: const EdgeInsets.only(right: 10),
                                    child: _PosterNavArrow(
                                      icon: Icons.chevron_right_rounded,
                                      tooltip: '下一部 (→)',
                                      onTap: widget.onNextHero,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final introColumn = MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _introHovered = true),
            onExit: (_) => setState(() => _introHovered = false),
            child: GestureDetector(
              onTap: () => widget.onOpenPlayer(current),
              child: Padding(
                padding: EdgeInsets.only(top: wide ? 118 : 20, bottom: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'BANGUMI · ${work.year} · 已开播精选',
                          style: RhodesPalette.mono(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 1.2,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                        const SizedBox(width: 14),
                        InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => _pickLocalPoster(current),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: Colors.white),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.image_outlined,
                                  size: 12,
                                  color: RhodesPalette.textMuted,
                                ),
                                SizedBox(width: 4),
                                Text(
                                  '换封面',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: RhodesPalette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 180),
                      style: TextStyle(
                        fontFamily: RhodesPalette.sansFont,
                        fontSize: wide ? 36 : 26,
                        fontWeight: FontWeight.w700,
                        color: _introHovered
                            ? RhodesPalette.accentCyan
                            : RhodesPalette.textMain,
                        letterSpacing: -0.5,
                        height: 1.2,
                      ),
                      child: Text(
                        work.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: genres
                          .map(
                            (g) => Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: Colors.white),
                              ),
                              child: Text(
                                g,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: RhodesPalette.textSecondary,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${work.year}年',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                        Text(
                          '·',
                          style: TextStyle(
                            color: RhodesPalette.textMuted.withValues(alpha: 0.4),
                          ),
                        ),
                        Text(
                          '★ ${work.score}',
                          style: RhodesPalette.mono(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.accentCyanDark,
                          ),
                        ),
                        Text(
                          '·',
                          style: TextStyle(
                            color: RhodesPalette.textMuted.withValues(alpha: 0.4),
                          ),
                        ),
                        Text(
                          '全${work.totalEpisodes}集',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                        Text(
                          '·',
                          style: TextStyle(
                            color: RhodesPalette.textMuted.withValues(alpha: 0.4),
                          ),
                        ),
                        Text(
                          current.primaryEdition,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 740),
                      child: Text(
                        work.description,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          color: RhodesPalette.textSecondary,
                          height: 1.65,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );

          return Container(
            constraints: const BoxConstraints(minHeight: 510),
            padding: EdgeInsets.symmetric(
              horizontal: wide ? 42 : 24,
              vertical: 30,
            ),
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      posterWidget,
                      const SizedBox(width: 44),
                      Expanded(child: introColumn),
                    ],
                  )
                : Column(
                    children: [
                      posterWidget,
                      introColumn,
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class _PosterNavArrow extends StatefulWidget {
  const _PosterNavArrow({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_PosterNavArrow> createState() => _PosterNavArrowState();
}

class _PosterNavArrowState extends State<_PosterNavArrow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hover
                  ? RhodesPalette.accentCyan
                  : const Color(0x731C242B),
            ),
            child: Icon(widget.icon, color: Colors.white, size: 20),
          ),
        ),
      ),
    );
  }
}
