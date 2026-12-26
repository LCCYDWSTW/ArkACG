import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/app_controller.dart';
import '../../app/app_motion.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/network/proxy_http_client.dart';
import '../../core/services/bangumi_service.dart';
import '../../domain/models/anime_models.dart';

/// V4.1.2 播放页下滑详细资料模块（直连 Bangumi 官方 v0 API，绝不爬取萌娘百科）：
/// 1. 剧情简介与评分分布 + 常用制作信息（主标题、原名、评分与萌娘百科外链已收纳进上方「动画标题 + 选集」融合主卡片）
/// 2. 角色与声优（CV）横向卡片/网格
/// 3. 制作阵容（Staff）核心职位列表
/// 4. 系列关联（前作 / 续作 / OVA / 剧场版）海报横排卡片，点击直达对应番剧播放页
class BangumiDetailSection extends StatefulWidget {
  const BangumiDetailSection({
    super.key,
    required this.controller,
    required this.item,
    required this.width,
    required this.onOpenRelatedAnime,
    required this.onShowToast,
    this.onBundleLoaded,
    this.showSummaryInDetailCard = true,
  });

  final AppController controller;
  final AnimeShowcaseItem item;
  final double width;
  final ValueChanged<AnimeShowcaseItem> onOpenRelatedAnime;
  final ValueChanged<String> onShowToast;
  final ValueChanged<BangumiSubjectBundle?>? onBundleLoaded;
  final bool showSummaryInDetailCard;

  @override
  State<BangumiDetailSection> createState() => _BangumiDetailSectionState();
}

class _BangumiDetailSectionState extends State<BangumiDetailSection> {
  BangumiSubjectBundle? _bundle;
  bool _loading = false;
  String? _loadError;
  int? _loadedSubjectId;
  int _requestToken = 0;
  Timer? _deferLoadTimer;

  @override
  void initState() {
    super.initState();
    // V4.4.2 错峰 160ms 启动详情二次拉取，绝不与 190ms 详情页进场过渡争抢主线程
    _deferLoadTimer = Timer(AppMotion.deferHeavyLoad, () {
      if (mounted) unawaited(_loadBundleIfNeeded());
    });
  }

  @override
  void didUpdateWidget(covariant BangumiDetailSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.work.id != oldWidget.item.work.id ||
        widget.item.work.bangumiId != oldWidget.item.work.bangumiId) {
      _deferLoadTimer?.cancel();
      _deferLoadTimer = Timer(AppMotion.deferHeavyLoad, () {
        if (mounted) unawaited(_loadBundleIfNeeded());
      });
    }
  }

  @override
  void dispose() {
    _deferLoadTimer?.cancel();
    super.dispose();
  }

  int? _resolveBangumiId() {
    if (widget.item.work.bangumiId != null &&
        widget.item.work.bangumiId! > 0) {
      return widget.item.work.bangumiId;
    }
    final m = RegExp(r'^bgm_(\d+)$').firstMatch(widget.item.work.id);
    if (m != null) return int.tryParse(m.group(1)!);
    return null;
  }

  Future<void> _loadBundleIfNeeded({bool forceReload = false}) async {
    int? subjectId = _resolveBangumiId();
    final token = ++_requestToken;
    if (subjectId == null) {
      // AniList 条目若尚未完成后台中文匹配，打开详情页时即时按日文原名补齐 Bangumi ID
      setState(() {
        _loading = true;
        _loadError = null;
      });
      subjectId = await widget.controller.resolveBangumiIdForWork(
        widget.item.work,
      );
      if (!mounted || token != _requestToken) return;
      if (subjectId == null) {
        setState(() {
          _bundle = null;
          _loadedSubjectId = null;
          _loading = false;
          _loadError = null;
        });
        widget.onBundleLoaded?.call(null);
        return;
      }
    }
    if (!forceReload &&
        _loadedSubjectId == subjectId &&
        _bundle != null &&
        !_bundle!.isEmpty) {
      return;
    }
    if (forceReload) {
      ProxyHttpClient.resetSharedClient();
    }
    setState(() {
      _loading = true;
      _loadError = null;
      _loadedSubjectId = subjectId;
    });
    try {
      final bundle = await widget.controller
          .fetchBangumiSubjectBundle(subjectId, forceRefresh: forceReload)
          .timeout(const Duration(seconds: 13));
      if (!mounted || token != _requestToken) return;
      setState(() {
        _bundle = bundle;
        _loading = false;
        _loadError = bundle.isEmpty
            ? '详细资料为空（${ProxyHttpClient.describeNetworkMode()}）'
            : null;
      });
      widget.onBundleLoaded?.call(bundle.isEmpty ? null : bundle);
    } catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _loading = false;
        _loadError =
            '${ProxyHttpClient.formatErrorSummary(e)} · ${ProxyHttpClient.describeNetworkMode()}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final work = widget.item.work;
    final detail = _bundle?.detail;
    final characters = _bundle?.characters ?? const <BangumiCharacterItem>[];
    final staff = _bundle?.staff ?? const <BangumiStaffItem>[];
    final relations = _bundle?.relations ?? const <BangumiRelationItem>[];

    final summaryText = (detail?.summary.isNotEmpty == true)
        ? detail!.summary
        : (work.description.isNotEmpty ? work.description : '暂无详细剧情简介');
    final tags = (detail != null && detail.tags.isNotEmpty)
        ? detail.tags
        : work.categories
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
              }.contains(c),
            )
            .toList();

    return SizedBox(
      width: widget.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          // 1. 剧情简介与评分分布 + 制作常用信息（无重复标题与萌娘外链，统一 16px 圆角 / 20px 内边距）
          _buildGlassCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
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
                      widget.showSummaryInDetailCard
                          ? '剧情简介与评分分布'
                          : '评分分布与制作档案',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_loading)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: p.accent,
                        ),
                      )
                    else if (_loadError != null)
                      Flexible(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              _loadError!,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: p.isDark
                                    ? RhodesPalette.accentGold
                                    : const Color(0xFFB45309),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () =>
                                    _loadBundleIfNeeded(forceReload: true),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 3.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.accent.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: p.accent.withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.refresh_rounded,
                                        size: 12.5,
                                        color: p.accentText,
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        '重试',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: p.accentText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            if (NetworkProxyConfig.normalizeMode(
                                  widget.controller.settings.proxyMode,
                                ) !=
                                NetworkProxyConfig.modeDirect)
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () async {
                                    await widget.controller
                                        .switchToDirectNetworkMode();
                                    widget.onShowToast('已切至纯直连，正在重载详情...');
                                    await _loadBundleIfNeeded(
                                      forceReload: true,
                                    );
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: p.surfaceElevated,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: p.cardBorder),
                                    ),
                                    child: Text(
                                      '切至纯直连',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: p.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      )
                    else if (detail != null && detail.rank > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: RhodesPalette.accentGold.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Bangumi #${detail.rank}',
                          style: RhodesPalette.mono(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: p.isDark
                                ? RhodesPalette.accentGold
                                : RhodesPalette.accentAmber,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),

                // 剧情简介 + 评分分布（在独立详情页中简介已在顶部 Hero 展示，此处聚焦评分分布与标签/制作档案）
                LayoutBuilder(
                  builder: (context, box) {
                    final wide = box.maxWidth >= 780;
                    final leftInfo = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.showSummaryInDetailCard)
                          SelectableText(
                            summaryText,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.72,
                              color: p.textPrimary,
                            ),
                          ),
                        if (tags.isNotEmpty) ...[
                          if (widget.showSummaryInDetailCard)
                            const SizedBox(height: 12),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: tags
                                .map(
                                  (t) => Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: p.surfaceMuted,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: p.cardBorder),
                                    ),
                                    child: Text(
                                      t,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: p.textSecondary,
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                        ],
                      ],
                    );

                    final histogramWidget =
                        (detail != null && detail.ratingHistogram.isNotEmpty)
                            ? _buildRatingHistogram(detail)
                            : null;

                    if (wide && histogramWidget != null) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: leftInfo),
                          const SizedBox(width: 24),
                          SizedBox(width: 260, child: histogramWidget),
                        ],
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        leftInfo,
                        if (histogramWidget != null) ...[
                          const SizedBox(height: 14),
                          histogramWidget,
                        ],
                      ],
                    );
                  },
                ),

                // 常用制作信息（Infobox 精选前 8 项）
                if (detail != null && detail.infobox.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Divider(height: 1, color: p.hairline),
                  ),
                  Wrap(
                    spacing: 14,
                    runSpacing: 8,
                    children: detail.infobox.take(8).map((entry) {
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: p.surfaceMuted,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: p.cardBorder),
                        ),
                        child: RichText(
                          text: TextSpan(
                            style: const TextStyle(fontSize: 12),
                            children: [
                              TextSpan(
                                text: '${entry.key}：',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: p.textMuted,
                                ),
                              ),
                              TextSpan(
                                text: entry.value,
                                style: TextStyle(
                                  fontWeight: FontWeight.w500,
                                  color: p.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ],
            ),
          ),

          // 2. 角色与声优（CV）横向卡片网格
          if (characters.isNotEmpty) ...[
            const SizedBox(height: 16),
            _buildGlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle('角色与声优 (CV)', count: characters.length),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, box) {
                      final cols = box.maxWidth >= 1040
                          ? 3
                          : (box.maxWidth >= 660 ? 2 : 1);
                      const gap = 12.0;
                      final itemW = (box.maxWidth - (cols - 1) * gap) / cols;
                      return Wrap(
                        spacing: gap,
                        runSpacing: 10,
                        children: characters.take(12).map((ch) {
                          return SizedBox(
                            width: itemW,
                            child: _buildCharacterCard(ch),
                          );
                        }).toList(),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],

          // 3. 制作阵容（Staff）
          if (staff.isNotEmpty) ...[
            const SizedBox(height: 16),
            _buildGlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle('制作阵容 (STAFF)', count: staff.length),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: staff.take(18).map((s) {
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: p.surfaceMuted,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: p.cardBorder),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: p.accent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                s.relation,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: p.accentText,
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              s.name,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: p.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ],

          // 4. 系列关联（仅动画条目，点击直达播放页）
          if (relations.isNotEmpty) ...[
            const SizedBox(height: 16),
            _buildGlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle('系列关联（前作 / 续作 / OVA / 剧场版）',
                      count: relations.length),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 214,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      scrollCacheExtent: AppMotion.listScrollCacheExtent,
                      itemCount: relations.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, idx) {
                        final rel = relations[idx];
                        return _RelationPosterTile(
                          rel: rel,
                          cacheManager: widget.controller.cacheManager,
                          onTap: () {
                            final target =
                                widget.controller.showcaseFromRelation(rel);
                            widget.onOpenRelatedAnime(target);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildGlassCard({required Widget child}) {
    final p = AppThemePalette.of(context);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.cardBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: p.shadowColor,
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _sectionTitle(String title, {int? count}) {
    final p = AppThemePalette.of(context);
    return Row(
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
          title,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: p.textPrimary,
          ),
        ),
        if (count != null) ...[
          const SizedBox(width: 8),
          Text(
            '$count',
            style: RhodesPalette.mono(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: p.textMuted,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildRatingHistogram(BangumiSubjectDetail detail) {
    final p = AppThemePalette.of(context);
    final maxCount = detail.ratingHistogram.values.fold<int>(
      1,
      (prev, e) => e > prev ? e : prev,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                detail.score > 0 ? detail.score.toStringAsFixed(1) : '暂无',
                style: RhodesPalette.mono(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: p.accentText,
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Bangumi 评分分布',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  Text(
                    '${detail.ratingTotal} 人参与评分',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: p.textMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 54,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: List.generate(10, (i) {
                final scoreKey = 10 - i;
                final count = detail.ratingHistogram[scoreKey] ?? 0;
                final ratio = (count / maxCount).clamp(0.06, 1.0);
                return Expanded(
                  child: Tooltip(
                    message: '$scoreKey 分：$count 人',
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.bottomCenter,
                              child: FractionallySizedBox(
                                heightFactor: ratio,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: scoreKey >= 8
                                        ? p.accent
                                        : p.textPlaceholder,
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(3),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '$scoreKey',
                            style: RhodesPalette.mono(
                              fontSize: 9,
                              color: p.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCharacterCard(BangumiCharacterItem ch) {
    final p = AppThemePalette.of(context);
    final isMain = ch.relation == '主角';
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: p.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.cardBorder),
      ),
      child: Row(
        children: [
          // 角色头像
          _avatarBox(
            url: ch.avatarUrl,
            size: 46,
            fallbackIcon: Icons.person_outline_rounded,
          ),
          const SizedBox(width: 10),
          // 角色名 & 定位
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        ch.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5.5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: isMain
                            ? p.accent.withValues(alpha: 0.18)
                            : p.cardBorder,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        ch.relation,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: isMain ? p.accentText : p.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                if (ch.name.isNotEmpty && ch.name != ch.displayName)
                  Text(
                    ch.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: p.textMuted,
                    ),
                  ),
                if (ch.displayCv.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Text(
                        'CV ',
                        style: RhodesPalette.mono(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: p.accentText,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          ch.displayCv,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: p.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (ch.cvAvatarUrl.isNotEmpty) ...[
            const SizedBox(width: 8),
            _avatarBox(
              url: ch.cvAvatarUrl,
              size: 38,
              fallbackIcon: Icons.mic_none_rounded,
              circular: true,
            ),
          ],
        ],
      ),
    );
  }

  Widget _avatarBox({
    required String url,
    required double size,
    required IconData fallbackIcon,
    bool circular = false,
  }) {
    final p = AppThemePalette.of(context);
    final radius = circular ? BorderRadius.circular(999) : BorderRadius.circular(9);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: p.canvasBg,
        borderRadius: radius,
        border: Border.all(color: p.cardBorder),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: url.startsWith('http')
            ? RhodesCachedImage(
                url: url,
                cacheManager: widget.controller.cacheManager,
                width: size,
                height: size,
                cacheWidth: AppMotion.coverThumbCacheWidth,
                fit: BoxFit.cover,
                alignment: const Alignment(0, -0.2),
              )
            : Icon(
                fallbackIcon,
                size: size * 0.48,
                color: p.textPlaceholder,
              ),
      ),
    );
  }
}

class _RelationPosterTile extends StatefulWidget {
  const _RelationPosterTile({
    required this.rel,
    required this.cacheManager,
    required this.onTap,
  });

  final BangumiRelationItem rel;
  final dynamic cacheManager;
  final VoidCallback onTap;

  @override
  State<_RelationPosterTile> createState() => _RelationPosterTileState();
}

class _RelationPosterTileState extends State<_RelationPosterTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: SizedBox(
            width: 122,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnimatedScale(
                  scale: _hovered ? 1.02 : 1.0,
                  duration: AppMotion.micro,
                  curve: AppMotion.snappyCurve,
                  child: Container(
                    height: 162,
                    width: 122,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: _hovered ? p.accent : p.cardBorder,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: p.shadowColor,
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          RhodesCachedImage(
                            url: widget.rel.posterUrl,
                            cacheManager: widget.cacheManager,
                            cacheWidth: 260,
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -0.15),
                          ),
                      Positioned(
                        top: 6,
                        left: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xC20F172A),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            widget.rel.relation,
                            style: const TextStyle(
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
              const SizedBox(height: 6),
              Text(
                widget.rel.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  color: _hovered ? p.accentText : p.textPrimary,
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
