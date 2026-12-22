import 'dart:ui';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../core/cache/temp_cache_manager.dart';
import '../../core/network/cached_image_provider.dart';
import '../../domain/models/anime_models.dart';

/// SECTION 1: V3.6 首页黄金比例 Hero 推荐区（左介绍 + 右大封面 + 实验性氛围模糊背景）
/// - 动态高度占主视口约 72%–75% (`clamp(viewportH * 0.72, 520, 760)`)，底部自然露出「更新表」顶栏
/// - 左侧信息区（~58% 宽，垂直居中）：元信息行 + 38–44px 大标题 + 风格/评分/集数 + 600px 限宽简介 + 主/次行动按钮
/// - 右侧大封面海报（~42% 宽）：高度 `clamp(heroH * 0.72, 340, 500)`、2:3 经典海报比例、20px 圆角与轻玻璃描边
/// - 实验性氛围模糊背景：基于 `ImageFiltered` + `AnimatedSwitcher(400ms)` + 左右/底部可读性保护渐变，右下角提供实时调节浮层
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
    required this.isFavorited,
    required this.onPrevHero,
    required this.onNextHero,
    required this.onSelectHeroIndex,
    required this.onOpenPlayer,
    required this.onToggleFavorite,
    required this.onRefreshCatalog,
    required this.onChangePoster,
    required this.onUpdateAmbient,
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
  final bool isFavorited;
  final VoidCallback onPrevHero;
  final VoidCallback onNextHero;
  final ValueChanged<int> onSelectHeroIndex;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;
  final ValueChanged<AnimeShowcaseItem> onToggleFavorite;
  final VoidCallback onRefreshCatalog;
  final Future<void> Function(AnimeShowcaseItem item, String localPath)
      onChangePoster;
  final void Function({
    bool? enabled,
    double? blurSigma,
    double? opacity,
    bool persist,
  }) onUpdateAmbient;

  @override
  State<HeroSection> createState() => _HeroSectionState();
}

class _HeroSectionState extends State<HeroSection> {
  bool _posterHovered = false;
  bool _ambientPopoverOpen = false;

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
    final viewportH = MediaQuery.sizeOf(context).height;
    final heroContentHeight = (viewportH * 0.72).clamp(520.0, 760.0);
    final totalHeroHeight = heroContentHeight + widget.topInset;

    final list = widget.featuredItems;
    if (list.isEmpty) {
      return Container(
        height: totalHeroHeight,
        padding: EdgeInsets.only(top: widget.topInset),
        color: const Color(0xB8FFFFFF),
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
                size: 40,
              ),
            const SizedBox(height: 14),
            Text(
              widget.sourceStatus,
              style: const TextStyle(
                color: RhodesPalette.textMuted,
                fontSize: 14,
              ),
            ),
            if (!widget.isLoading) ...[
              const SizedBox(height: 14),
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
      );
    }

    final safeIdx = widget.heroIndex % list.length;
    final current = list[safeIdx];
    final work = current.work;
    final genres = _extractGenrePills(work);
    final posterUrl =
        work.hasCustomWallpaper ? work.customWallpaperPath : work.posterUrl;

    // 氛围遮罩浓淡由「背景通透度 (0.0~1.0)」实时控制：
    // 默认 0.62 对应左侧 ~0.78 柔白过渡到右侧 ~0.35，确保文字清晰高对比度
    final t = widget.ambientOpacity.clamp(0.0, 1.0);
    final leftVeilAlpha = (0.94 - t * 0.28).clamp(0.58, 0.94);
    final midVeilAlpha = (0.86 - t * 0.46).clamp(0.32, 0.88);
    final rightVeilAlpha = (0.76 - t * 0.64).clamp(0.10, 0.78);

    return ClipRect(
      child: SizedBox(
        height: totalHeroHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ==================== LAYER 1: 实验性氛围模糊背景 ====================
            if (widget.ambientBlurEnabled) ...[
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 400),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: _AmbientBlurBackdrop(
                    key: ValueKey('ambient_${work.id}_$posterUrl'),
                    imageUrl: posterUrl,
                    cacheManager: widget.cacheManager,
                    blurSigma: widget.ambientBlurSigma,
                  ),
                ),
              ),
              // 左右柔白可读性保护渐变遮罩（左侧保文字高对比，右侧透出氛围色彩）
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Color.fromRGBO(242, 245, 248, leftVeilAlpha),
                          Color.fromRGBO(242, 245, 248, midVeilAlpha),
                          Color.fromRGBO(242, 245, 248, rightVeilAlpha),
                        ],
                        stops: const [0.0, 0.54, 1.0],
                      ),
                    ),
                  ),
                ),
              ),
              // 顶部轻微提亮，让半透明磨砂顶栏文字清晰舒适
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: widget.topInset + 36,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          const Color(0xFFF2F5F8).withValues(alpha: 0.48),
                          const Color(0xFFF2F5F8).withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // 底部平滑融入下方 #E6EAEE 画布，绝不生硬截断
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: heroContentHeight * 0.34,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          RhodesPalette.bgCanvas.withValues(alpha: 0.0),
                          RhodesPalette.bgCanvas.withValues(alpha: 0.58),
                          RhodesPalette.bgCanvas,
                        ],
                        stops: const [0.0, 0.62, 1.0],
                      ),
                    ),
                  ),
                ),
              ),
            ] else ...[
              // 关闭氛围背景时瞬间回退纯罗德岛浅灰画布
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        const Color(0xC8FFFFFF),
                        RhodesPalette.bgCanvas.withValues(alpha: 0.65),
                        RhodesPalette.bgCanvas,
                      ],
                    ),
                  ),
                ),
              ),
            ],

            // ==================== LAYER 2: 左信息区 + 右大封面海报主内容 ====================
            Positioned.fill(
              top: widget.topInset,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 820;
                  final availH = constraints.maxHeight;
                  // 封面按 Hero 高度等比放大至 clamp(heroH * 0.72, 340, 500)，保持 2:3 经典海报比例
                  final posterH = (heroContentHeight * 0.72)
                      .clamp(340.0, 500.0)
                      .clamp(280.0, (availH - 48.0).clamp(280.0, 500.0));
                  final posterW = posterH * 2.0 / 3.0;
                  final titleFontSize = constraints.maxWidth >= 1260
                      ? 42.0
                      : (wide ? 38.0 : 28.0);

                  final posterWidget = _buildBigPoster(
                    current: current,
                    work: work,
                    posterUrl: posterUrl,
                    safeIdx: safeIdx,
                    width: posterW,
                    height: posterH,
                  );

                  final infoWidget = _buildLeftInfoColumn(
                    current: current,
                    work: work,
                    genres: genres,
                    safeIdx: safeIdx,
                    totalCount: list.length,
                    titleFontSize: titleFontSize,
                    isWide: wide,
                  );

                  return Padding(
                    padding: EdgeInsets.fromLTRB(
                      wide ? 44 : 24,
                      18,
                      wide ? 44 : 24,
                      26,
                    ),
                    child: wide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(flex: 58, child: infoWidget),
                              const SizedBox(width: 36),
                              Expanded(
                                flex: 42,
                                child: Align(
                                  alignment: const Alignment(0.28, 0.0),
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
                                const SizedBox(height: 20),
                                Center(child: posterWidget),
                              ],
                            ),
                          ),
                  );
                },
              ),
            ),

            // 点击空白收起氛围背景调节浮层
            if (_ambientPopoverOpen)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () => setState(() => _ambientPopoverOpen = false),
                  child: const SizedBox.expand(),
                ),
              ),

            // ==================== LAYER 3: 右下角「✦ 氛围背景」极简胶囊与调节浮层 ====================
            if (_ambientPopoverOpen)
              Positioned(
                right: 28,
                bottom: 58,
                child: _buildAmbientControlPopover(),
              ),

            Positioned(
              right: 28,
              bottom: 18,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => setState(
                    () => _ambientPopoverOpen = !_ambientPopoverOpen,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: _ambientPopoverOpen
                              ? RhodesPalette.accentCyan.withValues(alpha: 0.90)
                              : Colors.white.withValues(alpha: 0.76),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: _ambientPopoverOpen
                                ? RhodesPalette.accentCyan
                                : Colors.white.withValues(alpha: 0.92),
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x161C242B),
                              blurRadius: 12,
                              offset: Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '✦',
                              style: TextStyle(
                                fontSize: 12,
                                color: _ambientPopoverOpen
                                    ? Colors.white
                                    : (widget.ambientBlurEnabled
                                        ? RhodesPalette.accentCyan
                                        : RhodesPalette.textMuted),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '氛围背景',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: _ambientPopoverOpen
                                    ? Colors.white
                                    : RhodesPalette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeftInfoColumn({
    required AnimeShowcaseItem current,
    required Work work,
    required List<String> genres,
    required int safeIdx,
    required int totalCount,
    required double titleFontSize,
    required bool isWide,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. 顶部元信息行：数据源徽章 + 状态标签 + 换一部 / 切换封面
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white.withValues(alpha: 0.9)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: RhodesPalette.accentCyan,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    'BANGUMI · ${work.year} · 已开播精选',
                    style: RhodesPalette.mono(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.9,
                      color: RhodesPalette.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (totalCount > 1)
              _HeroMiniPillBtn(
                icon: Icons.autorenew_rounded,
                label: '换一部',
                onTap: widget.onNextHero,
              ),
            _HeroMiniPillBtn(
              icon: Icons.image_outlined,
              label: '换封面',
              onTap: () => _pickLocalPoster(current),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // 2. 大号番剧标题 (36px–44px 粗体)
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660),
          child: Text(
            work.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: RhodesPalette.sansFont,
              fontSize: titleFontSize,
              fontWeight: FontWeight.w800,
              color: const Color(0xFF131A22),
              letterSpacing: -0.7,
              height: 1.16,
              shadows: const [
                Shadow(
                  color: Color(0x66FFFFFF),
                  blurRadius: 12,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // 3. 风格胶囊 + 评分 + 集数核心数据行
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ...genres.map(
              (g) => Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.80),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.95),
                  ),
                ),
                child: Text(
                  g,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: RhodesPalette.textSecondary,
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: RhodesPalette.accentCyan.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: RhodesPalette.accentCyan.withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                '★ ${work.score}',
                style: RhodesPalette.mono(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.accentCyanDark,
                ),
              ),
            ),
            Text(
              '全${work.totalEpisodes}集 · ${current.primaryEdition}',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: RhodesPalette.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),

        // 4. 简介文本（限宽 600px 最佳行长，3–4 行省略，行高 1.65）
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Text(
            work.description,
            maxLines: isWide ? 4 : 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14.5,
              color: Color(0xFF334155),
              height: 1.65,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
        const SizedBox(height: 26),

        // 5. 主行动按钮组：亮青「▶ 立即观看」 + 磨砂次级「追番 / 收藏」 + 轮播圆点
        Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => widget.onOpenPlayer(current),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12.5,
                  ),
                  decoration: BoxDecoration(
                    color: RhodesPalette.accentCyan,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x4218C8C4),
                        blurRadius: 20,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      SizedBox(width: 6),
                      Text(
                        '立即观看',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 次级磨砂按钮：追番 / 收藏
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => widget.onToggleFavorite(current),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: widget.isFavorited
                        ? RhodesPalette.accentCyan.withValues(alpha: 0.14)
                        : Colors.white.withValues(alpha: 0.78),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: widget.isFavorited
                          ? RhodesPalette.accentCyan
                          : Colors.white.withValues(alpha: 0.95),
                      width: 1.2,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x101C242B),
                        blurRadius: 12,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        widget.isFavorited
                            ? Icons.bookmark_added_rounded
                            : Icons.bookmark_add_outlined,
                        size: 18,
                        color: widget.isFavorited
                            ? RhodesPalette.accentCyanDark
                            : RhodesPalette.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        widget.isFavorited ? '已追番' : '追番 / 收藏',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: widget.isFavorited
                              ? RhodesPalette.accentCyanDark
                              : RhodesPalette.textMain,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            if (totalCount > 1) ...[
              const SizedBox(width: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: List.generate(totalCount, (idx) {
                  final active = idx == safeIdx;
                  return MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => widget.onSelectHeroIndex(idx),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: active ? 22 : 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: active
                              ? RhodesPalette.accentCyan
                              : RhodesPalette.textMuted.withValues(alpha: 0.32),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildBigPoster({
    required AnimeShowcaseItem current,
    required Work work,
    required String posterUrl,
    required int safeIdx,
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
            scale: _posterHovered ? 1.022 : 1.0,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.82),
                  width: 1.4,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0F172A)
                        .withValues(alpha: _posterHovered ? 0.34 : 0.24),
                    blurRadius: _posterHovered ? 48 : 38,
                    offset: Offset(0, _posterHovered ? 22 : 16),
                  ),
                  const BoxShadow(
                    color: Color(0x161C242B),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18.6),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 380),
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

                    // 极淡对角玻璃高光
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
                            stops: const [0.0, 0.38, 1.0],
                          ),
                        ),
                      ),
                    ),

                    // 左上角极简精选角标（不堆砌多余文字遮挡画面）
                    Positioned(
                      top: 14,
                      left: 14,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 4.5,
                        ),
                        decoration: BoxDecoration(
                          color: RhodesPalette.accentCyan
                              .withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x2B000000),
                              blurRadius: 8,
                              offset: Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Text(
                          '本季精选 #${(safeIdx + 1).toString().padLeft(2, '0')}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),

                    // 悬停播放微动效
                    AnimatedOpacity(
                      opacity: _posterHovered ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        color: Colors.black.withValues(alpha: 0.14),
                        alignment: Alignment.center,
                        child: AnimatedScale(
                          scale: _posterHovered ? 1.0 : 0.86,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutBack,
                          child: Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              color: RhodesPalette.accentCyan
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
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 32,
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
  }

  /// 右下角「✦ 氛围背景」实时调节浮层
  Widget _buildAmbientControlPopover() {
    final blurVal = widget.ambientBlurSigma.round();
    final opacityPct = (widget.ambientOpacity * 100).round();

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: Container(
          width: 292,
          padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
          decoration: BoxDecoration(
            color: const Color(0xE8F8FAFC),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white),
            boxShadow: const [
              BoxShadow(
                color: Color(0x261C242B),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Text(
                    '✦ 实验性 · 氛围模糊背景',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                  const Spacer(),
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => widget.onUpdateAmbient(
                      enabled: true,
                      blurSigma: 30.0,
                      opacity: 0.62,
                      persist: true,
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      child: Text(
                        '重置',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.accentCyanDark,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // 开关行
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '开启实验性氛围背景',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: RhodesPalette.textSecondary,
                      ),
                    ),
                  ),
                  Transform.scale(
                    scale: 0.85,
                    child: Switch(
                      value: widget.ambientBlurEnabled,
                      activeThumbColor: Colors.white,
                      activeTrackColor: RhodesPalette.accentCyan,
                      onChanged: (v) =>
                          widget.onUpdateAmbient(enabled: v, persist: true),
                    ),
                  ),
                ],
              ),

              if (widget.ambientBlurEnabled) ...[
                const Divider(height: 12, color: RhodesPalette.hairline),

                // 模糊度滑块 (0 ~ 60)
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
                    value: widget.ambientBlurSigma.clamp(0.0, 60.0),
                    onChanged: (v) => widget.onUpdateAmbient(
                      blurSigma: v,
                      persist: false,
                    ),
                    onChangeEnd: (v) => widget.onUpdateAmbient(
                      blurSigma: v,
                      persist: true,
                    ),
                  ),
                ),

                // 背景通透度滑块 (0% ~ 100%)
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
                    value: widget.ambientOpacity.clamp(0.0, 1.0),
                    onChanged: (v) => widget.onUpdateAmbient(
                      opacity: v,
                      persist: false,
                    ),
                    onChangeEnd: (v) => widget.onUpdateAmbient(
                      opacity: v,
                      persist: true,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 高性能氛围背景图层：使用 `ImageFiltered` + `Transform.scale(1.14)` 防止高模糊边缘露白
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
    final img = Transform.scale(
      scale: 1.14,
      child: RhodesCachedImage(
        url: imageUrl,
        cacheManager: cacheManager,
        fit: BoxFit.cover,
        alignment: const Alignment(0, -0.2),
      ),
    );

    if (blurSigma <= 0.5) {
      return img;
    }

    return ImageFiltered(
      imageFilter: ImageFilter.blur(
        sigmaX: blurSigma,
        sigmaY: blurSigma,
        tileMode: TileMode.clamp,
      ),
      child: img,
    );
  }
}

class _HeroMiniPillBtn extends StatelessWidget {
  const _HeroMiniPillBtn({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.92)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12.5, color: RhodesPalette.textSecondary),
              const SizedBox(width: 4),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: RhodesPalette.textSecondary,
                ),
              ),
            ],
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
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hover
                  ? RhodesPalette.accentCyan
                  : const Color(0x801C242B),
            ),
            child: Icon(widget.icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }
}
