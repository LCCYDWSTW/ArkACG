import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// 通用排版密度选择器（5 / 6 / 7 / 8 列，在更新表、分类、搜索、我的收藏复用）
class GridDensitySelector extends StatelessWidget {
  const GridDensitySelector({
    super.key,
    required this.preferredColumns,
    required this.onChangeColumns,
  });

  final int preferredColumns;
  final ValueChanged<int> onChangeColumns;

  static const _options = [
    (5, '大'),
    (6, '中'),
    (7, '小'),
    (8, '紧凑'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFFEDF2F7),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: _options.map((opt) {
          final colsVal = opt.$1;
          final active = preferredColumns == colsVal;
          return Tooltip(
            message: '${opt.$2}尺寸 · 每行 $colsVal 列',
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onChangeColumns(colsVal),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    color:
                        active ? RhodesPalette.accentCyan : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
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
                    '${opt.$2} $colsVal',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      color:
                          active ? Colors.white : RhodesPalette.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

/// 通用响应式番剧网格容器（同步 5/6/7/8 列密度与 Labs「羽化融合卡片」）
class ResponsiveAnimePosterGrid extends StatelessWidget {
  const ResponsiveAnimePosterGrid({
    super.key,
    required this.items,
    required this.cacheManager,
    required this.preferredColumns,
    required this.seamlessFadeCardEnabled,
    required this.seamlessFadeHeightRatio,
    required this.onTapItem,
    this.badgeBuilder,
    this.topRightOverlayBuilder,
  });

  final List<AnimeShowcaseItem> items;
  final TempCacheManager cacheManager;
  final int preferredColumns;
  final bool seamlessFadeCardEnabled;
  final double seamlessFadeHeightRatio;
  final ValueChanged<AnimeShowcaseItem> onTapItem;
  final String? Function(AnimeShowcaseItem item)? badgeBuilder;
  final Widget? Function(AnimeShowcaseItem item, bool hovered)?
      topRightOverlayBuilder;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const crossSpacing = 22.0;
        const mainSpacing = 26.0;
        final maxFitCols = math.max(
          2,
          ((constraints.maxWidth + crossSpacing) / (140.0 + crossSpacing))
              .floor(),
        );
        final cols = math.min(preferredColumns.clamp(5, 8), maxFitCols);
        final cardW =
            (constraints.maxWidth - (cols - 1) * crossSpacing) / cols;
        final isDense = cols >= 7;

        return Wrap(
          spacing: crossSpacing,
          runSpacing: mainSpacing,
          children: items.map((item) {
            return SizedBox(
              width: cardW,
              child: AnimePosterGridCard(
                item: item,
                cacheManager: cacheManager,
                seamlessFade: seamlessFadeCardEnabled,
                fadeHeightRatio: seamlessFadeHeightRatio,
                isDense: isDense,
                badgeText: badgeBuilder?.call(item),
                topRightOverlayBuilder: topRightOverlayBuilder == null
                    ? null
                    : (hovered) => topRightOverlayBuilder!(item, hovered),
                onTap: () => onTapItem(item),
              ),
            );
          }).toList(),
        );
      },
    );
  }
}

/// 通用番剧海报卡片（完整支持 Labs「羽化融合卡片」与标准分离卡片）
class AnimePosterGridCard extends StatefulWidget {
  const AnimePosterGridCard({
    super.key,
    required this.item,
    required this.cacheManager,
    required this.seamlessFade,
    required this.fadeHeightRatio,
    required this.isDense,
    required this.onTap,
    this.badgeText,
    this.topRightOverlayBuilder,
  });

  final AnimeShowcaseItem item;
  final TempCacheManager cacheManager;
  final bool seamlessFade;
  final double fadeHeightRatio;
  final bool isDense;
  final VoidCallback onTap;
  final String? badgeText;
  final Widget? Function(bool hovered)? topRightOverlayBuilder;

  @override
  State<AnimePosterGridCard> createState() => _AnimePosterGridCardState();
}

class _AnimePosterGridCardState extends State<AnimePosterGridCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final work = widget.item.work;
    if (widget.seamlessFade) {
      return _buildSeamlessFadeCard(work);
    }
    return _buildStandardCard(work);
  }

  Widget _buildSeamlessFadeCard(Work work) {
    final titleFontSize = widget.isDense ? 13.0 : 14.0;
    final metaFontSize = widget.isDense ? 10.5 : 11.5;
    final badge = (widget.badgeText != null && widget.badgeText!.isNotEmpty)
        ? widget.badgeText!
        : (work.airTime.trim().isNotEmpty
            ? work.airTime.trim()
            : '${work.year}');
    final hasScore = work.score.trim().isNotEmpty &&
        work.score.trim() != '0' &&
        work.score.trim() != '0.0' &&
        work.score.trim() != '暂无';
    final topRight = widget.topRightOverlayBuilder?.call(_hovered);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _hovered ? -4.0 : 0.0, 0),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _hovered
                  ? RhodesPalette.accentCyan.withValues(alpha: 0.42)
                  : const Color(0x0F0F172A),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: _hovered
                    ? const Color(0x220F172A)
                    : const Color(0x100F172A),
                blurRadius: _hovered ? 26 : 16,
                offset: Offset(0, _hovered ? 12 : 6),
              ),
              BoxShadow(
                color: _hovered
                    ? const Color(0x1218C8C4)
                    : const Color(0x080F172A),
                blurRadius: _hovered ? 10 : 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                AspectRatio(
                  aspectRatio: 0.74,
                  child: LayoutBuilder(
                    builder: (_, box) {
                      final fadeH = (box.maxHeight *
                              widget.fadeHeightRatio.clamp(0.10, 0.35))
                          .clamp(24.0, box.maxHeight * 0.45);
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          RhodesCachedImage(
                            url: work.hasPoster
                                ? work.posterUrl
                                : work.bannerUrl,
                            cacheManager: widget.cacheManager,
                            width: double.infinity,
                            height: double.infinity,
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -0.15),
                          ),
                          Positioned(
                            top: 9,
                            left: 9,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x9E0F172A),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                badge,
                                style: RhodesPalette.mono(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          if (topRight != null)
                            Positioned(top: 8, right: 8, child: topRight),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: -1,
                            height: fadeH + 1,
                            child: const IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Color.fromRGBO(255, 255, 255, 0.0),
                                      Color.fromRGBO(255, 255, 255, 0.45),
                                      Color.fromRGBO(255, 255, 255, 0.92),
                                      Color.fromRGBO(255, 255, 255, 1.0),
                                    ],
                                    stops: [0.0, 0.42, 0.80, 1.0],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                Container(
                  color: Colors.white,
                  padding: EdgeInsets.fromLTRB(
                    widget.isDense ? 10 : 12,
                    4,
                    widget.isDense ? 10 : 12,
                    widget.isDense ? 10 : 12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        height: titleFontSize * 1.38 * 2,
                        child: Text(
                          work.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: titleFontSize,
                            fontWeight: FontWeight.w700,
                            height: 1.35,
                            color: _hovered
                                ? RhodesPalette.accentCyanDark
                                : const Color(0xFF1E293B),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (hasScore) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: RhodesPalette.accentCyan
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '★ ${work.score}',
                                style: RhodesPalette.mono(
                                  fontSize: metaFontSize - 0.5,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.accentCyanDark,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: Text(
                              '全${work.totalEpisodes}集',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: metaFontSize,
                                fontWeight: FontWeight.w500,
                                color: RhodesPalette.textMuted,
                              ),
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
      ),
    );
  }

  Widget _buildStandardCard(Work work) {
    final titleFontSize = widget.isDense ? 12.5 : 13.5;
    final subFontSize = widget.isDense ? 10.5 : 11.0;
    final badge = (widget.badgeText != null && widget.badgeText!.isNotEmpty)
        ? widget.badgeText!
        : (work.airTime.trim().isNotEmpty ? work.airTime.trim() : '${work.year}');
    final topRight = widget.topRightOverlayBuilder?.call(_hovered);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              transform: Matrix4.translationValues(0, _hovered ? -5.0 : 0.0, 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _hovered
                      ? RhodesPalette.accentCyan.withValues(alpha: 0.75)
                      : Colors.white.withValues(alpha: 0.88),
                ),
                boxShadow: [
                  BoxShadow(
                    color: _hovered
                        ? const Color(0x2E1C242B)
                        : const Color(0x161C242B),
                    blurRadius: _hovered ? 24 : 12,
                    offset: Offset(0, _hovered ? 12 : 6),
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
                      RhodesCachedImage(
                        url: work.hasPoster ? work.posterUrl : work.bannerUrl,
                        cacheManager: widget.cacheManager,
                        width: double.infinity,
                        height: double.infinity,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.15),
                      ),
                      Positioned(
                        top: 9,
                        left: 9,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xBF1C242B),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            badge,
                            style: RhodesPalette.mono(
                              fontSize: 9.5,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      if (topRight != null)
                        Positioned(top: 8, right: 8, child: topRight),
                      Positioned(
                        left: 9,
                        bottom: 9,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '★ ${work.score}',
                            style: RhodesPalette.mono(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              work.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: titleFontSize,
                fontWeight: FontWeight.w700,
                color: _hovered
                    ? RhodesPalette.accentCyan
                    : RhodesPalette.textMain,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              '${work.year} · 全${work.totalEpisodes}集',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: subFontSize,
                color: RhodesPalette.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
