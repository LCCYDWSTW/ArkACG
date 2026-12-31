import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/app_motion.dart';
import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// SECTION 1: V3.6.1 极简高定首页 Hero 推荐区（100% 全幅氛围模糊背景 + 左极简三段信息 + 右顶满上下大封面）
/// - 氛围模糊背景强制 `Positioned.fill` → `Stack(fit: StackFit.expand)` → `ClipRect` → `ImageFiltered` → `Transform.scale(1.15)` → `width/height: double.infinity, BoxFit.cover`，彻底消灭竖直裁切接缝
/// - 右侧大封面海报高度几乎贴合 Hero 上下边界（上下仅留 14px 呼吸间距，0.71 标准海报比例），去除多余角标，纯粹高清呈现
/// - 左侧仅保留三段核心信息（大号标题 / 风格+评分+集数 / 简介），移除一切冗余胶囊、按钮与悬浮调试挂件
class HeroSection extends StatefulWidget {
  const HeroSection({
    super.key,
    required this.featuredItems,
    required this.heroIndex,
    required this.cacheManager,
    required this.isLoading,
    required this.sourceStatus,
    this.topInset = 58.0,
    required this.ambientBlurEnabled,
    required this.ambientBlurSigma,
    required this.ambientOpacity,
    required this.onPrevHero,
    required this.onNextHero,
    required this.onOpenPlayer,
    required this.onRefreshCatalog,
  });

  final List<AnimeShowcaseItem> featuredItems;
  final int heroIndex;
  final TempCacheManager cacheManager;
  final bool isLoading;
  final String sourceStatus;
  final double topInset;
  final bool ambientBlurEnabled;
  final double ambientBlurSigma;
  final double ambientOpacity;
  final VoidCallback onPrevHero;
  final VoidCallback onNextHero;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final VoidCallback onRefreshCatalog;

  @override
  State<HeroSection> createState() => _HeroSectionState();
}

class _HeroSectionState extends State<HeroSection> {
  bool _posterHovered = false;
  bool _titleHovered = false;

  List<String> _extractGenrePills(Work work) {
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
    final genres =
        work.categories.where((c) => !skip.contains(c)).take(4).toList();
    if (genres.isNotEmpty) return genres;
    return const ['高清番剧', '简中字幕', '高分精选'];
  }

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final viewportSize = MediaQuery.sizeOf(context);
    final viewportH = viewportSize.height;
    final isPhone = viewportSize.width < 760.0;
    final heroContentHeight = isPhone
        ? (viewportH * 0.44).clamp(310.0, 420.0)
        : (viewportH * 0.72).clamp(520.0, 760.0);
    final totalHeroHeight = heroContentHeight + widget.topInset;

    final list = widget.featuredItems;
    if (list.isEmpty) {
      return Container(
        height: totalHeroHeight,
        padding: EdgeInsets.only(top: widget.topInset),
        color: p.surface,
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.isLoading)
              CircularProgressIndicator(color: p.accent)
            else
              Icon(
                Icons.cloud_off_rounded,
                color: p.accent,
                size: 40,
              ),
            const SizedBox(height: 14),
            Text(
              widget.sourceStatus,
              style: TextStyle(
                color: p.textMuted,
                fontSize: 14,
              ),
            ),
            if (!widget.isLoading) ...[
              const SizedBox(height: 14),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: p.accent,
                  foregroundColor: p.onAccent,
                  shape: const StadiumBorder(),
                ),
                onPressed: widget.onRefreshCatalog,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('重新加载 Bangumi 番剧库'),
              ),
            ],
          ],
        ),
      );
    }

    final safeIdx = widget.heroIndex % list.length;
    final current = list[safeIdx];
    final work = current.work;
    final genres = _extractGenrePills(work);
    final posterUrl =
        work.hasCustomWallpaper ? work.customWallpaperPath : work.posterUrl;

    // 氛围遮罩浓淡由「背景通透度 (0.0~1.0)」控制：
    // 默认 0.62 对应左侧 ~0.78 柔白保护文字清晰锐利，过渡至右侧 ~0.35 透出色彩
    final t = widget.ambientOpacity.clamp(0.0, 1.0);
    final leftVeilAlpha = (0.94 - t * 0.28).clamp(0.56, 0.94);
    final midVeilAlpha = (0.86 - t * 0.46).clamp(0.30, 0.88);
    final rightVeilAlpha = (0.76 - t * 0.64).clamp(0.10, 0.78);

    return ClipRect(
      child: SizedBox(
        width: double.infinity,
        height: totalHeroHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ==================== LAYER 1: 100% 全幅铺满氛围模糊背景 ====================
            if (widget.ambientBlurEnabled) ...[
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: AppMotion.carouselStep,
                  switchInCurve: AppMotion.snappyCurve,
                  switchOutCurve: AppMotion.exitCurve,
                  // 关键：必须使用 StackFit.expand，否则默认 loose 约束会让竖版海报缩成居中竖条！
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    fit: StackFit.expand,
                    children: [
                      ...previousChildren,
                      ?currentChild,
                    ],
                  ),
                  child: _AmbientBlurBackdrop(
                    key: ValueKey('ambient_${work.id}_$posterUrl'),
                    imageUrl: posterUrl,
                    cacheManager: widget.cacheManager,
                    blurSigma: widget.ambientBlurSigma,
                  ),
                ),
              ),
              // 从左到右平滑可读性保护遮罩（随浅昼 / 暗夜主题自动切换底色）
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          p.heroMaskColor.withValues(alpha: leftVeilAlpha),
                          p.heroMaskColor.withValues(alpha: midVeilAlpha),
                          p.heroMaskColor.withValues(alpha: rightVeilAlpha),
                        ],
                        stops: const [0.0, 0.52, 1.0],
                      ),
                    ),
                  ),
                ),
              ),
              // 顶部轻柔过渡（让半透明顶栏文字始终清晰）
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: widget.topInset + 32,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          p.heroMaskColor.withValues(alpha: 0.44),
                          p.heroMaskColor.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // 底部平滑融入下方画布与更新表区域
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: heroContentHeight * 0.30,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          p.canvasBg.withValues(alpha: 0.0),
                          p.canvasBg.withValues(alpha: 0.56),
                          p.canvasBg,
                        ],
                        stops: const [0.0, 0.62, 1.0],
                      ),
                    ),
                  ),
                ),
              ),
            ] else ...[
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        p.surface,
                        p.canvasBg.withValues(alpha: 0.65),
                        p.canvasBg,
                      ],
                    ),
                  ),
                ),
              ),
            ],

            // ==================== LAYER 2: 左极简三段介绍 + 右顶满上下大封面（手机端支持左右滑动切换） ====================
            Positioned.fill(
              top: widget.topInset,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragEnd: isPhone && list.length > 1
                    ? (details) {
                        final v = details.primaryVelocity ?? 0;
                        if (v < -180) {
                          widget.onNextHero();
                        } else if (v > 180) {
                          widget.onPrevHero();
                        }
                      }
                    : null,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 820;
                    final availH = constraints.maxHeight;

                    if (isPhone) {
                      final posterW =
                          (constraints.maxWidth * 0.36).clamp(112.0, 148.0);
                      final posterH =
                          math.min(availH - 44.0, posterW / 0.71);
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Column(
                          children: [
                            Expanded(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  _buildBigPoster(
                                    current: current,
                                    work: work,
                                    posterUrl: posterUrl,
                                    width: posterW,
                                    height: posterH,
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () => widget.onOpenPlayer(current),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            work.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 20,
                                              fontWeight: FontWeight.w800,
                                              color: p.textPrimary,
                                              height: 1.2,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 5,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: [
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: p.accent,
                                                  borderRadius:
                                                      BorderRadius.circular(999),
                                                ),
                                                child: Text(
                                                  '★ ${work.score}',
                                                  style: RhodesPalette.mono(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w800,
                                                    color: p.onAccent,
                                                  ),
                                                ),
                                              ),
                                              ...genres.take(2).map(
                                                    (g) => Container(
                                                      padding:
                                                          const EdgeInsets
                                                              .symmetric(
                                                        horizontal: 8,
                                                        vertical: 3,
                                                      ),
                                                      decoration: BoxDecoration(
                                                        color: p.surfaceElevated
                                                            .withValues(
                                                          alpha: 0.85,
                                                        ),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(999),
                                                        border: Border.all(
                                                          color: p.cardBorder,
                                                        ),
                                                      ),
                                                      child: Text(
                                                        g,
                                                        style: TextStyle(
                                                          fontSize: 11,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: p.textSecondary,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            work.description.trim().isNotEmpty
                                                ? work.description.trim()
                                                : '点击查看详情与在线/高清片源',
                                            maxLines: 4,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              height: 1.5,
                                              color: p.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (list.length > 1) ...[
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: List.generate(list.length, (i) {
                                  final active = i == safeIdx;
                                  return AnimatedContainer(
                                    duration: AppMotion.micro,
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 3,
                                    ),
                                    width: active ? 18 : 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: active
                                          ? p.accent
                                          : p.textMuted.withValues(alpha: 0.32),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                  );
                                }),
                              ),
                            ],
                          ],
                        ),
                      );
                    }

                    // 右侧封面海报纵向几乎顶满 Hero 上下边界（上下仅留 14px 呼吸间距），0.71 标准海报比例
                    final posterH = math.max(360.0, availH - 28.0);
                    final maxPosterW = wide
                        ? (constraints.maxWidth * 0.42 - 32.0)
                            .clamp(240.0, 560.0)
                        : (constraints.maxWidth - 48.0).clamp(220.0, 420.0);
                    final rawPosterW = posterH * 0.71;
                    final posterW = math.min(rawPosterW, maxPosterW);
                    final finalPosterH =
                        posterW < rawPosterW ? posterW / 0.71 : posterH;

                    final titleFontSize = constraints.maxWidth >= 1260
                        ? 44.0
                        : (wide ? 38.0 : 28.0);

                    final posterWidget = _buildBigPoster(
                      current: current,
                      work: work,
                      posterUrl: posterUrl,
                      width: posterW,
                      height: finalPosterH,
                    );

                    final infoWidget = _buildMinimalLeftInfo(
                      current: current,
                      work: work,
                      genres: genres,
                      titleFontSize: titleFontSize,
                      isWide: wide,
                    );

                    return Padding(
                      padding: EdgeInsets.fromLTRB(
                        wide ? 44 : 24,
                        14,
                        wide ? 44 : 24,
                        14,
                      ),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(flex: 56, child: infoWidget),
                                const SizedBox(width: 36),
                                Expanded(
                                  flex: 44,
                                  child: Align(
                                    alignment: const Alignment(0.35, 0.0),
                                    child: posterWidget,
                                  ),
                                ),
                              ],
                            )
                          : SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  infoWidget,
                                  const SizedBox(height: 18),
                                  Center(child: posterWidget),
                                ],
                              ),
                            ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 极简三段式左侧信息区：大号标题 / 风格+评分+集数 / 简洁简介（点击直达播放页）
  Widget _buildMinimalLeftInfo({
    required AnimeShowcaseItem current,
    required Work work,
    required List<String> genres,
    required double titleFontSize,
    required bool isWide,
  }) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _titleHovered = true),
      onExit: (_) => setState(() => _titleHovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.onOpenPlayer(current),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 1. 大号番剧标题
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 660),
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 180),
                style: TextStyle(
                  fontFamily: RhodesPalette.sansFont,
                  fontSize: titleFontSize,
                  fontWeight: FontWeight.w800,
                  color: _titleHovered ? p.accentText : p.textPrimary,
                  letterSpacing: -0.7,
                  height: 1.15,
                  shadows: [
                    Shadow(
                      color: p.isDark
                          ? const Color(0x70000000)
                          : const Color(0x70FFFFFF),
                      blurRadius: 14,
                    ),
                  ],
                ),
                child: Text(
                  work.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(height: 18),

            // 2. 风格标签 + 评分 + 集数
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ...genres.map(
                  (g) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4.5,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: p.cardBorder),
                    ),
                    child: Text(
                      g,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    color: p.accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: p.accent.withValues(alpha: 0.38),
                    ),
                  ),
                  child: Text(
                    '★ ${work.score}',
                    style: RhodesPalette.mono(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: p.accentText,
                    ),
                  ),
                ),
                Text(
                  '${work.year}年 · 全${work.totalEpisodes}集 · ${current.primaryEdition}',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: p.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // 3. 简洁番剧简介
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Text(
                work.description,
                maxLines: isWide ? 4 : 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  color: p.textSecondary,
                  height: 1.7,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 右侧顶满上下边界的纯净高清大封面海报（去角标、柔和投影、悬停播放与左右切番）
  Widget _buildBigPoster({
    required AnimeShowcaseItem current,
    required Work work,
    required String posterUrl,
    required double width,
    required double height,
  }) {
    return SizedBox(
      width: width,
      height: height,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _posterHovered = true),
        onExit: (_) => setState(() => _posterHovered = false),
        child: GestureDetector(
          onTap: () => widget.onOpenPlayer(current),
          child: AnimatedScale(
            scale: _posterHovered ? 1.018 : 1.0,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: AppThemePalette.of(context).glassBorder,
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0F172A)
                        .withValues(alpha: _posterHovered ? 0.32 : 0.22),
                    blurRadius: _posterHovered ? 46 : 36,
                    offset: Offset(0, _posterHovered ? 20 : 14),
                  ),
                  const BoxShadow(
                    color: Color(0x161C242B),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18.5),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedSwitcher(
                      duration: AppMotion.pageEnter,
                      switchInCurve: AppMotion.snappyCurve,
                      switchOutCurve: AppMotion.exitCurve,
                      layoutBuilder: (cur, prev) => Stack(
                        fit: StackFit.expand,
                        children: [...prev, ?cur],
                      ),
                      child: RhodesCachedImage(
                        key: ValueKey('${work.id}_$posterUrl'),
                        url: posterUrl,
                        cacheManager: widget.cacheManager,
                        cacheWidth: AppMotion.coverHeroPosterCacheWidth,
                        width: double.infinity,
                        height: double.infinity,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.15),
                      ),
                    ),

                    // 极淡玻璃斜向高光
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Colors.white.withValues(alpha: 0.20),
                              Colors.transparent,
                              Colors.transparent,
                            ],
                            stops: const [0.0, 0.36, 1.0],
                          ),
                        ),
                      ),
                    ),

                    // 悬停播放微动效
                    AnimatedOpacity(
                      opacity: _posterHovered ? 1.0 : 0.0,
                      duration: AppMotion.micro,
                      curve: AppMotion.snappyCurve,
                      child: Container(
                        color: Colors.black.withValues(alpha: 0.14),
                        alignment: Alignment.center,
                        child: AnimatedScale(
                          scale: _posterHovered ? 1.0 : 0.86,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutBack,
                          child: Container(
                            width: 58,
                            height: 58,
                            decoration: BoxDecoration(
                              color: AppThemePalette.of(context)
                                  .accent
                                  .withValues(alpha: 0.94),
                              shape: BoxShape.circle,
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x44000000),
                                  blurRadius: 18,
                                  offset: Offset(0, 6),
                                ),
                              ],
                            ),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              color: AppThemePalette.of(context).onAccent,
                              size: 34,
                            ),
                          ),
                        ),
                      ),
                    ),

                    // 悬停左右切番箭头
                    AnimatedOpacity(
                      opacity: _posterHovered ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      child: Stack(
                        children: [
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 12),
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
                              padding: const EdgeInsets.only(right: 12),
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
  }
}

/// 100% 全幅铺满氛围模糊背景图层：
/// `ClipRect` → `ImageFiltered` → `Transform.scale(1.15)` → `width/height: double.infinity, BoxFit.cover, Alignment.center`
class _AmbientBlurBackdrop extends StatelessWidget {
  const _AmbientBlurBackdrop({
    super.key,
    required this.imageUrl,
    required this.cacheManager,
    required this.blurSigma,
  });

  final String imageUrl;
  final TempCacheManager cacheManager;
  final double blurSigma;

  @override
  Widget build(BuildContext context) {
    final fullCoverImage = Transform.scale(
      scale: 1.15,
      child: RhodesCachedImage(
        url: imageUrl,
        cacheManager: cacheManager,
        cacheWidth: AppMotion.coverBlurBackdropCacheWidth,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
        alignment: Alignment.center,
      ),
    );

    return RepaintBoundary(
      child: ClipRect(
        child: SizedBox.expand(
          child: blurSigma <= 0.5
              ? fullCoverImage
              : ImageFiltered(
                  imageFilter: ImageFilter.blur(
                    sigmaX: blurSigma,
                    sigmaY: blurSigma,
                    tileMode: TileMode.clamp,
                  ),
                  child: fullCoverImage,
                ),
        ),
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
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hover
                  ? AppThemePalette.of(context).accent
                  : const Color(0x801C242B),
            ),
            child: Icon(
              widget.icon,
              color: _hover
                  ? AppThemePalette.of(context).onAccent
                  : Colors.white,
              size: 22,
            ),
          ),
        ),
      ),
    );
  }
}
