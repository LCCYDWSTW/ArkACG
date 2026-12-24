import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/network/proxy_http_client.dart';
import '../../core/services/bangumi_service.dart';
import '../../domain/models/anime_models.dart';

/// V4.0 播放页下滑详细资料模块（直连 Bangumi 官方 v0 API，绝不爬取萌娘百科）：
/// 1. 完整番剧介绍、标签、评分分布与制作常用信息 + 「萌娘百科 ↗」默认浏览器外链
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
  });

  final AppController controller;
  final AnimeShowcaseItem item;
  final double width;
  final ValueChanged<AnimeShowcaseItem> onOpenRelatedAnime;
  final ValueChanged<String> onShowToast;

  @override
  State<BangumiDetailSection> createState() => _BangumiDetailSectionState();
}

class _BangumiDetailSectionState extends State<BangumiDetailSection> {
  BangumiSubjectBundle? _bundle;
  bool _loading = false;
  String? _loadError;
  int? _loadedSubjectId;
  int _requestToken = 0;

  @override
  void initState() {
    super.initState();
    _loadBundleIfNeeded();
  }

  @override
  void didUpdateWidget(covariant BangumiDetailSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.work.id != oldWidget.item.work.id ||
        widget.item.work.bangumiId != oldWidget.item.work.bangumiId) {
      _loadBundleIfNeeded();
    }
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
    final subjectId = _resolveBangumiId();
    if (subjectId == null) {
      setState(() {
        _bundle = null;
        _loadedSubjectId = null;
        _loading = false;
        _loadError = null;
      });
      return;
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
    final token = ++_requestToken;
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
        _loadError = bundle.isEmpty ? '详细资料加载超时或网络波动' : null;
      });
    } catch (_) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _loading = false;
        _loadError = '详细资料加载超时，请点击重新加载';
      });
    }
  }

  Future<void> _openMoegirlWiki(String title) async {
    final encoded = Uri.encodeComponent(title.trim());
    final url = 'https://zh.moegirl.org.cn/$encoded';
    try {
      if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [url]);
      } else {
        await Process.run('xdg-open', [url]);
      }
      widget.onShowToast('已在浏览器打开萌娘百科：$title');
    } catch (e) {
      widget.onShowToast('无法打开浏览器：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final work = widget.item.work;
    final detail = _bundle?.detail;
    final characters = _bundle?.characters ?? const <BangumiCharacterItem>[];
    final staff = _bundle?.staff ?? const <BangumiStaffItem>[];
    final relations = _bundle?.relations ?? const <BangumiRelationItem>[];

    final summaryText = (detail?.summary.isNotEmpty == true)
        ? detail!.summary
        : (work.description.isNotEmpty ? work.description : '暂无详细剧情简介');
    final displayTitle =
        detail?.displayTitle.isNotEmpty == true ? detail!.displayTitle : work.title;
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
          const SizedBox(height: 14),
          // 1. 完整番剧介绍、标签、评分分布与常用信息 + 萌娘百科外链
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
                        color: RhodesPalette.accentCyan,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      '番剧资料与简介',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: RhodesPalette.textMain,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_loading)
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: RhodesPalette.accentCyan,
                        ),
                      )
                    else if (_loadError != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _loadError!,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFFB45309),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 8),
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
                                  color: RhodesPalette.accentCyan
                                      .withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: RhodesPalette.accentCyan
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.refresh_rounded,
                                      size: 12.5,
                                      color: RhodesPalette.accentCyanDark,
                                    ),
                                    SizedBox(width: 3),
                                    Text(
                                      '重新加载',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: RhodesPalette.accentCyanDark,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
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
                            color: RhodesPalette.accentAmber,
                          ),
                        ),
                      ),
                    const Spacer(),
                    // 极简外链按钮：萌娘百科 ↗（默认浏览器打开，零爬虫）
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => _openMoegirlWiki(displayTitle),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan
                                .withValues(alpha: 0.11),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: RhodesPalette.accentCyan
                                  .withValues(alpha: 0.34),
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '萌娘百科',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.accentCyanDark,
                                ),
                              ),
                              SizedBox(width: 3),
                              Icon(
                                Icons.north_east_rounded,
                                size: 13,
                                color: RhodesPalette.accentCyanDark,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // 元信息行 + 评分分布
                LayoutBuilder(
                  builder: (context, box) {
                    final wide = box.maxWidth >= 780;
                    final leftInfo = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 10,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (work.originalTitle.isNotEmpty)
                              Text(
                                work.originalTitle,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: RhodesPalette.textSecondary,
                                ),
                              ),
                            _metaPill(
                              detail?.date.isNotEmpty == true
                                  ? '放送 ${detail!.date}'
                                  : '${work.year}年',
                            ),
                            _metaPill(
                              '全 ${detail?.eps ?? work.totalEpisodes} 话',
                            ),
                            if (detail != null && detail.score > 0)
                              _metaPill(
                                '★ ${detail.score.toStringAsFixed(1)} (${detail.ratingTotal}人评)',
                                accent: true,
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SelectableText(
                          summaryText,
                          style: const TextStyle(
                            fontSize: 13.5,
                            height: 1.72,
                            color: RhodesPalette.textMain,
                          ),
                        ),
                        if (tags.isNotEmpty) ...[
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
                                      color: const Color(0xFFF1F5F9),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: const Color(0xFFE2E8F0),
                                      ),
                                    ),
                                    child: Text(
                                      t,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: RhodesPalette.textSecondary,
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
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Divider(height: 1, color: RhodesPalette.hairline),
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
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFFE6ECF2)),
                        ),
                        child: RichText(
                          text: TextSpan(
                            style: const TextStyle(fontSize: 12),
                            children: [
                              TextSpan(
                                text: '${entry.key}：',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.textMuted,
                                ),
                              ),
                              TextSpan(
                                text: entry.value,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                  color: RhodesPalette.textMain,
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
            const SizedBox(height: 14),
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
            const SizedBox(height: 14),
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
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFE5ECF3)),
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
                                color: RhodesPalette.accentCyan
                                    .withValues(alpha: 0.13),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                s.relation,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: RhodesPalette.accentCyanDark,
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              s.name,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: RhodesPalette.textMain,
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
            const SizedBox(height: 14),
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
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0F1C242B),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _sectionTitle(String title, {int? count}) {
    return Row(
      children: [
        Container(
          width: 3.5,
          height: 16,
          decoration: BoxDecoration(
            color: RhodesPalette.accentCyan,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: RhodesPalette.textMain,
          ),
        ),
        if (count != null) ...[
          const SizedBox(width: 8),
          Text(
            '$count',
            style: RhodesPalette.mono(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: RhodesPalette.textMuted,
            ),
          ),
        ],
      ],
    );
  }

  Widget _metaPill(String text, {bool accent = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: accent
            ? RhodesPalette.accentGold.withValues(alpha: 0.16)
            : const Color(0xFFEEF3F8),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: RhodesPalette.mono(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: accent ? RhodesPalette.accentAmber : RhodesPalette.textSecondary,
        ),
      ),
    );
  }

  Widget _buildRatingHistogram(BangumiSubjectDetail detail) {
    final maxCount = detail.ratingHistogram.values.fold<int>(
      1,
      (prev, e) => e > prev ? e : prev,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE6ECF2)),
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
                  color: RhodesPalette.accentCyanDark,
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Bangumi 评分分布',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                  Text(
                    '${detail.ratingTotal} 人参与评分',
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: RhodesPalette.textMuted,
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
                                        ? RhodesPalette.accentCyan
                                        : const Color(0xFF94A3B8),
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
                              color: RhodesPalette.textMuted,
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
    final isMain = ch.relation == '主角';
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE6ECF2)),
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
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: RhodesPalette.textMain,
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
                            ? RhodesPalette.accentCyan.withValues(alpha: 0.16)
                            : const Color(0xFFE2E8F0),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        ch.relation,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: isMain
                              ? RhodesPalette.accentCyanDark
                              : RhodesPalette.textSecondary,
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
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: RhodesPalette.textMuted,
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
                          color: RhodesPalette.accentCyanDark,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          ch.displayCv,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: RhodesPalette.textSecondary,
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
    final radius = circular ? BorderRadius.circular(999) : BorderRadius.circular(9);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: const Color(0xFFE6ECF2),
        borderRadius: radius,
        border: Border.all(color: Colors.white),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: url.startsWith('http')
            ? RhodesCachedImage(
                url: url,
                cacheManager: widget.controller.cacheManager,
                width: size,
                height: size,
                fit: BoxFit.cover,
                alignment: const Alignment(0, -0.2),
              )
            : Icon(
                fallbackIcon,
                size: size * 0.48,
                color: RhodesPalette.textPlaceholder,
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
    return MouseRegion(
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
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 162,
                width: 122,
                transform: Matrix4.translationValues(0, _hovered ? -3.0 : 0, 0),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(
                    color: _hovered
                        ? RhodesPalette.accentCyan
                        : const Color(0xFFE2E8F0),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: _hovered
                          ? const Color(0x221C242B)
                          : const Color(0x101C242B),
                      blurRadius: _hovered ? 14 : 6,
                      offset: const Offset(0, 4),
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
              const SizedBox(height: 6),
              Text(
                widget.rel.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  color: _hovered
                      ? RhodesPalette.accentCyanDark
                      : RhodesPalette.textMain,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
