import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../app/app_controller.dart';
import '../../app/app_motion.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/platform/platform_bridge.dart';
import '../../core/services/bangumi_service.dart';
import '../../core/storage/user_data_store.dart';
import '../../domain/models/anime_models.dart';
import '../player_modal/bangumi_detail_section.dart';

/// V4.2 独立「动画标题详情页」：
/// - 顶部氛围模糊 Hero：左高清竖版大海报 + 右主标题/原名/年份集数标签/大号 Bangumi 评分/完整简介 + 「▶ 立即观看」「收藏」「萌娘百科 ↗」
/// - 下方主体区（统一 16px 圆角与间距）：紧凑横向选集网格（点击任意集数直接携带集数跳转播放页）+ 完整 Bangumi 评分分布/CV/Staff/系列关联
class AnimeDetailPage extends StatefulWidget {
  const AnimeDetailPage({
    super.key,
    required this.controller,
    required this.item,
    required this.onBack,
    required this.onStartPlay,
    required this.onOpenRelatedDetail,
    required this.onShowToast,
    required this.onMinimizeWindow,
    required this.onToggleMaximizeWindow,
    required this.onCloseApp,
    required this.isWindowMaximized,
  });

  final AppController controller;
  final AnimeShowcaseItem item;
  final VoidCallback onBack;
  final void Function(AnimeShowcaseItem item, {int? episode}) onStartPlay;
  final ValueChanged<AnimeShowcaseItem> onOpenRelatedDetail;
  final ValueChanged<String> onShowToast;
  final VoidCallback onMinimizeWindow;
  final VoidCallback onToggleMaximizeWindow;
  final VoidCallback onCloseApp;
  final bool isWindowMaximized;

  @override
  State<AnimeDetailPage> createState() => _AnimeDetailPageState();
}

class _AnimeDetailPageState extends State<AnimeDetailPage> {
  BangumiSubjectBundle? _bundle;
  int _epChunkIndex = 0;
  final ValueNotifier<bool> _posterHoverNotifier = ValueNotifier<bool>(false);
  bool _showOriginalSummary = false;

  /// V4.3 拆分 Bangumi 简介中的中文简介与 `[简介原文]` 日文段落（默认仅展示中文，支持点击展开/收起）
  static ({String cnPart, String? originalPart}) _splitSummaryOriginal(
    String raw,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return (cnPart: '', originalPart: null);
    final m = RegExp(
      r'(?:\r?\n)*\s*(?:\[|【)\s*(?:简介原文|簡介原文|原文简介|原文簡介|日文原文)\s*(?:\]|】)\s*[:：]?\s*',
    ).firstMatch(trimmed);
    if (m == null) return (cnPart: trimmed, originalPart: null);
    final cn = trimmed.substring(0, m.start).trim();
    final orig = trimmed.substring(m.end).trim();
    if (cn.isEmpty || orig.isEmpty) {
      return (cnPart: trimmed, originalPart: null);
    }
    return (cnPart: cn, originalPart: orig);
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant AnimeDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.work.id != oldWidget.item.work.id) {
      _bundle = null;
      _epChunkIndex = 0;
      _showOriginalSummary = false;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _posterHoverNotifier.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _openMoegirlWiki(String title) async {
    final encoded = Uri.encodeComponent(title.trim());
    final url = 'https://zh.moegirl.org.cn/$encoded';
    final ok = await PlatformBridge.openExternalUrl(url);
    if (ok) {
      widget.onShowToast('已在浏览器打开萌娘百科：$title');
    } else {
      widget.onShowToast('无法打开浏览器：$url');
    }
  }

  String _fmtTime(int sec) {
    final s = sec < 0 ? 0 : sec;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final work = widget.item.work;
    final detail = _bundle?.detail;
    final mem = widget.controller.getPlaybackMemory(work.id);
    final resumeEp = mem != null && mem.episodeNumber > 0
        ? mem.episodeNumber
        : widget.item.lastEpisodeNumber;

    final displayTitle = (detail?.displayTitle.isNotEmpty == true)
        ? detail!.displayTitle
        : work.title;
    final originalSub = (detail?.name.isNotEmpty == true &&
            detail!.name != displayTitle)
        ? detail.name
        : (work.originalTitle.isNotEmpty && work.originalTitle != displayTitle
            ? work.originalTitle
            : '');
    final posterUrl = (detail?.posterUrl.isNotEmpty == true)
        ? detail!.posterUrl
        : (work.hasPoster ? work.posterUrl : work.bannerUrl);
    final airDateLabel = (detail?.date.isNotEmpty == true)
        ? '放送 ${detail!.date}'
        : '${work.year}年';
    final totalEps = (detail?.eps != null && detail!.eps > 0)
        ? detail.eps
        : work.totalEpisodes.clamp(1, 200);
    final scoreStr = (detail != null && detail.score > 0)
        ? detail.score.toStringAsFixed(1)
        : (work.score.trim().isNotEmpty &&
                work.score.trim() != '0' &&
                work.score.trim() != '0.0'
            ? work.score.trim()
            : '暂无');
    final ratingTotal = detail?.ratingTotal ?? 0;
    final summaryText = (detail?.summary.isNotEmpty == true)
        ? detail!.summary
        : (work.description.isNotEmpty ? work.description : '暂无详细剧情简介');

    final genreTags = ((detail != null && detail.tags.isNotEmpty)
            ? detail.tags
            : work.categories)
        .where(
          (c) => !const {
            'all',
            'season',
            'seasonal',
            'past',
            'top',
            'movie',
            'calendar',
            'local',
            'category',
            'search',
            '日本',
            'TV',
          }.contains(c),
        )
        .take(6)
        .toList();

    final palette = AppThemePalette.of(context);
    return Material(
      color: palette.canvasBg,
      child: RhodesGlobalCanvas(
        child: Stack(
          fit: StackFit.expand,
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 48),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ==================== 1. 顶部氛围模糊 Hero 区 ====================
                  _buildHeroBanner(
                    posterUrl: posterUrl,
                    displayTitle: displayTitle,
                    originalSub: originalSub,
                    airDateLabel: airDateLabel,
                    totalEps: totalEps,
                    scoreStr: scoreStr,
                    ratingTotal: ratingTotal,
                    rank: detail?.rank ?? 0,
                    summaryText: summaryText,
                    genreTags: genreTags,
                    resumeEp: resumeEp,
                    memory: mem,
                  ),

                  // ==================== 2. 下方主体内容区（选集 + 完整 Bangumi 资料） ====================
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      MediaQuery.sizeOf(context).width < 760 ? 14 : 28,
                      0,
                      MediaQuery.sizeOf(context).width < 760 ? 14 : 28,
                      MediaQuery.paddingOf(context).bottom + 24,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1260),
                        child: LayoutBuilder(
                          builder: (context, box) {
                            final contentW = box.maxWidth;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const SizedBox(height: 16),
                                _buildEpisodesCard(
                                  totalEps: totalEps,
                                  resumeEp: resumeEp,
                                  memory: mem,
                                ),
                                BangumiDetailSection(
                                  controller: widget.controller,
                                  item: widget.item,
                                  width: contentW,
                                  showSummaryInDetailCard: false,
                                  onBundleLoaded: (b) {
                                    if (mounted) {
                                      setState(() => _bundle = b);
                                    }
                                  },
                                  onOpenRelatedAnime: widget.onOpenRelatedDetail,
                                  onShowToast: widget.onShowToast,
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // ==================== 3. 悬浮轻磨砂顶栏（安全区自适应 + 返回 + 拖动 + 窗口控制） ====================
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: MediaQuery.paddingOf(context).top + 52,
              child: _buildTopBar(displayTitle),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(String displayTitle) {
    final p = AppThemePalette.of(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    final isCompact = MediaQuery.sizeOf(context).width < 760.0;
    return FrostedGlassBox(
      blur: 20,
      borderRadius: BorderRadius.zero,
      showHorizontalBorder: false,
      color: p.navGlass,
      borderColor: p.glassBorder,
      boxShadow: [
        BoxShadow(
          color: p.shadowColor,
          blurRadius: 12,
          offset: const Offset(0, 2),
        ),
      ],
      child: Padding(
        padding: EdgeInsets.only(
          top: safeTop,
          left: isCompact ? 12 : 18,
          right: 12,
        ),
        child: Row(
          children: [
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: widget.onBack,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: p.accent,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                        color: p.accent.withValues(alpha: 0.28),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.arrow_back_rounded,
                        size: 15,
                        color: p.onAccent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '返回',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: p.onAccent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: AppDragToMoveArea(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: p.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
            if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) ...[
              _DetailWinBtn(
                icon: Icons.remove_rounded,
                tooltip: '最小化',
                onTap: widget.onMinimizeWindow,
              ),
              const SizedBox(width: 3),
              _DetailWinBtn(
                icon: widget.isWindowMaximized
                    ? Icons.filter_none_rounded
                    : Icons.crop_square_rounded,
                iconSize: widget.isWindowMaximized ? 13 : 14,
                tooltip: widget.isWindowMaximized ? '还原' : '最大化',
                onTap: widget.onToggleMaximizeWindow,
              ),
              const SizedBox(width: 3),
              _DetailWinBtn(
                icon: Icons.close_rounded,
                tooltip: '关闭并自动清理缓存',
                isClose: true,
                onTap: widget.onCloseApp,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeroBanner({
    required String posterUrl,
    required String displayTitle,
    required String originalSub,
    required String airDateLabel,
    required int totalEps,
    required String scoreStr,
    required int ratingTotal,
    required int rank,
    required String summaryText,
    required List<String> genreTags,
    required int resumeEp,
    required PlaybackMemoryEntry? memory,
  }) {
    final p = AppThemePalette.of(context);
    final summaryParts = _splitSummaryOriginal(summaryText);
    final playButtonLabel = (memory != null && memory.episodeNumber > 0)
        ? '继续观看 EP.${memory.episodeNumber.toString().padLeft(2, '0')}'
        : '立即观看';

    return Stack(
      children: [
        // 底层全幅高斯模糊氛围背景（RepaintBoundary 缓存模糊纹理，滚动零重算）
        if (posterUrl.isNotEmpty)
          Positioned.fill(
            child: RepaintBoundary(
              child: ClipRect(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
                  child: Transform.scale(
                    scale: 1.16,
                    child: RhodesCachedImage(
                      url: posterUrl,
                      cacheManager: widget.controller.cacheManager,
                      cacheWidth: AppMotion.coverBlurBackdropCacheWidth,
                      fit: BoxFit.cover,
                      alignment: Alignment.center,
                    ),
                  ),
                ),
              ),
            ),
          ),

        // 横向 + 底部平滑渐变可读性保护遮罩（随浅昼 / 暗夜主题自动适配）
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  p.heroMaskColor.withValues(alpha: p.isDark ? 0.90 : 0.88),
                  p.heroMaskColor.withValues(alpha: p.isDark ? 0.78 : 0.72),
                  p.heroMaskColor.withValues(alpha: p.isDark ? 0.64 : 0.56),
                ],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.62, 1.0],
                colors: [
                  p.heroMaskColor.withValues(alpha: p.isDark ? 0.50 : 0.42),
                  p.canvasBg.withValues(alpha: 0.28),
                  p.canvasBg,
                ],
              ),
            ),
          ),
        ),

        // 前景内容：左大海报 + 右标题/元数据/评分/简介/主行动按钮组（手机端安全区与紧凑尺寸自适应）
        Padding(
          padding: EdgeInsets.fromLTRB(
            MediaQuery.sizeOf(context).width < 760 ? 14 : 28,
            MediaQuery.paddingOf(context).top + 68,
            MediaQuery.sizeOf(context).width < 760 ? 14 : 28,
            22,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1260),
              child: LayoutBuilder(
                builder: (context, box) {
                  final wide = box.maxWidth >= 740;
                  final isNarrow = box.maxWidth < 520;
                  final posterW = wide ? 216.0 : (isNarrow ? 128.0 : 156.0);
                  final posterH = wide ? 306.0 : (isNarrow ? 182.0 : 222.0);

                  final posterWidget = MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onEnter: (_) => _posterHoverNotifier.value = true,
                    onExit: (_) => _posterHoverNotifier.value = false,
                    child: GestureDetector(
                      onTap: () => widget.onStartPlay(
                        widget.item,
                        episode: resumeEp,
                      ),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _posterHoverNotifier,
                        builder: (context, hovered, child) => AnimatedScale(
                          scale: hovered ? 1.02 : 1.0,
                          duration: AppMotion.micro,
                          curve: AppMotion.snappyCurve,
                          child: child,
                        ),
                        child: Container(
                          width: posterW,
                          height: posterH,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: p.glassBorder,
                              width: 1.5,
                            ),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x300F172A),
                                blurRadius: 28,
                                offset: Offset(0, 12),
                              ),
                              BoxShadow(
                                color: Color(0x140F172A),
                                blurRadius: 8,
                                offset: Offset(0, 3),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14.5),
                            child: posterUrl.isNotEmpty
                                ? RhodesCachedImage(
                                    url: posterUrl,
                                    cacheManager:
                                        widget.controller.cacheManager,
                                    width: posterW,
                                    height: posterH,
                                    cacheWidth:
                                        AppMotion.coverHeroPosterCacheWidth,
                                    fit: BoxFit.cover,
                                    alignment: const Alignment(0, -0.15),
                                  )
                                : Container(
                                    color: const Color(0xFF151E2E),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      Icons.movie_filter_rounded,
                                      size: 44,
                                      color: p.accent,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  );

                  final infoWidget = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 标题 + 大号 Bangumi 评分徽章
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  displayTitle,
                                  style: TextStyle(
                                    fontSize: wide ? 30 : 21,
                                    fontWeight: FontWeight.w800,
                                    height: 1.2,
                                    color: p.textPrimary,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                if (originalSub.isNotEmpty) ...[
                                  const SizedBox(height: 5),
                                  Text(
                                    originalSub,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: p.textSecondary,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 16),
                          // 大号 Bangumi 评分与排名徽章
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: p.surfaceElevated,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: RhodesPalette.accentGold
                                    .withValues(alpha: 0.42),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: p.shadowColor,
                                  blurRadius: 12,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.star_rounded,
                                      size: 20,
                                      color: RhodesPalette.accentGold,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      scoreStr,
                                      style: RhodesPalette.mono(
                                        fontSize: 21,
                                        fontWeight: FontWeight.w800,
                                        color: p.isDark
                                            ? RhodesPalette.accentGold
                                            : RhodesPalette.accentAmber,
                                      ),
                                    ),
                                  ],
                                ),
                                if (ratingTotal > 0 || rank > 0) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    [
                                      if (ratingTotal > 0) '$ratingTotal人评',
                                      if (rank > 0) 'Bangumi #$rank',
                                    ].join(' · '),
                                    style: RhodesPalette.mono(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: p.textSecondary,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 元信息胶囊行（放送日期 / 全集数 / 核心题材）
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: [
                          _metaChip(airDateLabel, strong: true),
                          _metaChip('全 $totalEps 话', strong: true),
                          for (final tag in genreTags) _metaChip(tag),
                        ],
                      ),
                      const SizedBox(height: 16),

                      // 完整剧情简介（V4.3：[简介原文] 默认折叠，点击「展开原文 ▾ / 收起原文 ▴」切换）
                      Container(
                        constraints: const BoxConstraints(maxWidth: 820),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(
                              summaryParts.cnPart,
                              style: TextStyle(
                                fontSize: 13.8,
                                height: 1.72,
                                color: p.textPrimary,
                              ),
                            ),
                            if (summaryParts.originalPart != null) ...[
                              const SizedBox(height: 8),
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () => setState(
                                    () => _showOriginalSummary =
                                        !_showOriginalSummary,
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: p.surfaceElevated,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: p.cardBorder),
                                    ),
                                    child: Text(
                                      _showOriginalSummary
                                          ? '收起原文 ▴'
                                          : '展开原文 ▾',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: p.accentText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (_showOriginalSummary) ...[
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: p.surfaceMuted,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: p.cardBorder),
                                  ),
                                  child: SelectableText(
                                    summaryParts.originalPart!,
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      height: 1.68,
                                      color: p.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),

                      // 主行动按钮组：▶ 立即观看（自动接断点集数）+ 收藏/追番状态 + 萌娘百科 ↗
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => widget.onStartPlay(
                                widget.item,
                                episode: resumeEp,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 22,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: p.accent,
                                  borderRadius: BorderRadius.circular(999),
                                  boxShadow: [
                                    BoxShadow(
                                      color: p.accent.withValues(alpha: 0.34),
                                      blurRadius: 16,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.play_arrow_rounded,
                                      size: 20,
                                      color: p.onAccent,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      playButtonLabel,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: p.onAccent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          _buildCollectionButton(),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => _openMoegirlWiki(displayTitle),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 15,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: p.surfaceElevated,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: p.accent.withValues(alpha: 0.42),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '萌娘百科',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: p.accentText,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.north_east_rounded,
                                      size: 14.5,
                                      color: p.accentText,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  );

                  if (!wide) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        posterWidget,
                        const SizedBox(height: 18),
                        infoWidget,
                      ],
                    );
                  }

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      posterWidget,
                      const SizedBox(width: 28),
                      Expanded(child: infoWidget),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEpisodesCard({
    required int totalEps,
    required int resumeEp,
    required PlaybackMemoryEntry? memory,
  }) {
    final p = AppThemePalette.of(context);
    const chunkSize = 30;
    final safeTotal = totalEps.clamp(1, 200);
    final chunkCount = (safeTotal / chunkSize).ceil();
    final activeChunk = _epChunkIndex.clamp(0, chunkCount - 1);
    final startEp = activeChunk * chunkSize + 1;
    final endEp = math.min((activeChunk + 1) * chunkSize, safeTotal);

    final hintLabel = (memory != null && memory.episodeNumber > 0)
        ? '上次看到 EP.${memory.episodeNumber.toString().padLeft(2, '0')} · ${_fmtTime(memory.positionSeconds)}（${memory.sourceRouteBadge}）'
        : '点击任意集数直接进入播放页';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.cardBorder),
        boxShadow: [
          BoxShadow(
            color: p.shadowColor,
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 3.5,
                height: 16,
                decoration: BoxDecoration(
                  color: p.accent,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '选集',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: p.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    hintLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: p.accentText,
                    ),
                  ),
                ),
              ),
              const Spacer(),
              if (chunkCount > 1) ...[
                Wrap(
                  spacing: 5,
                  children: List.generate(math.min(chunkCount, 6), (c) {
                    final s = c * chunkSize + 1;
                    final e = math.min((c + 1) * chunkSize, safeTotal);
                    final active = c == activeChunk;
                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => setState(() => _epChunkIndex = c),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: active ? p.accent : p.surfaceMuted,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${s.toString().padLeft(2, '0')}–${e.toString().padLeft(2, '0')}',
                            style: RhodesPalette.mono(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: active ? p.onAccent : p.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
                const SizedBox(width: 12),
              ],
              Text(
                '共 $safeTotal 集',
                style: RhodesPalette.mono(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: p.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: List.generate(endEp - startEp + 1, (i) {
              final ep = startEp + i;
              final isLastWatched =
                  memory != null && memory.episodeNumber == ep;
              return _DetailEpisodeButton(
                label: ep.toString().padLeft(2, '0'),
                highlighted: isLastWatched,
                onTap: () => widget.onStartPlay(widget.item, episode: ep),
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildCollectionButton() {
    final p = AppThemePalette.of(context);
    final currentStatus =
        widget.controller.getCollectionStatus(widget.item.work.id);
    final isCollected = currentStatus != null;

    return PopupMenuButton<String>(
      tooltip: '收藏与追番状态',
      onSelected: (val) async {
        if (val == 'none') {
          await widget.controller.setCollectionStatus(widget.item, null);
          widget.onShowToast('已移出收藏');
        } else {
          final st = CollectionStatus.fromKey(val);
          await widget.controller.setCollectionStatus(widget.item, st);
          widget.onShowToast('已标记为「${st.label}」');
        }
      },
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      color: p.surfaceElevated,
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'watching',
          height: 36,
          child: Row(
            children: [
              Icon(
                Icons.play_circle_outline_rounded,
                size: 16,
                color: currentStatus == CollectionStatus.watching
                    ? p.accentText
                    : p.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                '在看',
                style: TextStyle(fontSize: 12.5, color: p.textPrimary),
              ),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'wish',
          height: 36,
          child: Row(
            children: [
              Icon(
                Icons.bookmark_border_rounded,
                size: 16,
                color: currentStatus == CollectionStatus.wish
                    ? p.accentText
                    : p.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                '想看',
                style: TextStyle(fontSize: 12.5, color: p.textPrimary),
              ),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'watched',
          height: 36,
          child: Row(
            children: [
              Icon(
                Icons.check_circle_outline_rounded,
                size: 16,
                color: currentStatus == CollectionStatus.watched
                    ? p.accentText
                    : p.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                '看过',
                style: TextStyle(fontSize: 12.5, color: p.textPrimary),
              ),
            ],
          ),
        ),
        if (isCollected)
          const PopupMenuItem(
            value: 'none',
            height: 36,
            child: Row(
              children: [
                Icon(
                  Icons.star_outline_rounded,
                  size: 16,
                  color: Color(0xFFEF4444),
                ),
                SizedBox(width: 8),
                Text(
                  '取消收藏',
                  style: TextStyle(fontSize: 12.5, color: Color(0xFFEF4444)),
                ),
              ],
            ),
          ),
      ],
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: isCollected
              ? p.accent.withValues(alpha: 0.16)
              : p.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isCollected ? p.accent.withValues(alpha: 0.55) : p.cardBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isCollected ? Icons.star_rounded : Icons.star_border_rounded,
              size: 16,
              color: isCollected ? p.accentText : p.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              isCollected ? currentStatus.label : '收藏 / 追番',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: isCollected ? p.accentText : p.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metaChip(String text, {bool strong = false}) {
    final p = AppThemePalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: strong ? p.surfaceElevated : p.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.cardBorder),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
          color: strong ? p.textPrimary : p.textSecondary,
        ),
      ),
    );
  }
}

class _DetailEpisodeButton extends StatefulWidget {
  const _DetailEpisodeButton({
    required this.label,
    required this.highlighted,
    required this.onTap,
  });

  final String label;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  State<_DetailEpisodeButton> createState() => _DetailEpisodeButtonState();
}

class _DetailEpisodeButtonState extends State<_DetailEpisodeButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final active = widget.highlighted;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 70,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? p.accent
                : (_hovered ? p.accent.withValues(alpha: 0.14) : p.surfaceMuted),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active
                  ? p.accent
                  : (_hovered ? p.accent.withValues(alpha: 0.55) : p.cardBorder),
            ),
          ),
          child: Text(
            widget.label,
            style: RhodesPalette.mono(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: active
                  ? p.onAccent
                  : (_hovered ? p.accentText : p.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailWinBtn extends StatefulWidget {
  const _DetailWinBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.isClose = false,
    this.iconSize = 15,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool isClose;
  final double iconSize;

  @override
  State<_DetailWinBtn> createState() => _DetailWinBtnState();
}

class _DetailWinBtnState extends State<_DetailWinBtn> {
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
            width: 30,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered
                  ? (widget.isClose
                      ? const Color(0xFFE11D48)
                      : p.surfaceElevated)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: _hovered && widget.isClose ? Colors.white : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
