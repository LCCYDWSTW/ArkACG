import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/scene_illustrations.dart';

/// 第 3 屏：每周放送表（周一至周日切换胶囊 + 三列毛玻璃更新卡片）
class SchedulePage extends StatefulWidget {
  const SchedulePage({
    super.key,
    required this.items,
    required this.onOpenPlayer,
  });

  final List<AnimeShowcaseItem> items;
  final ValueChanged<AnimeShowcaseItem> onOpenPlayer;

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> {
  // DateTime.weekday: 1=Mon..7=Sun -> convert to 0=Sun, 1=Mon..6=Sat
  late int _selectedDay;

  static const _weekdays = [
    (1, '周一'),
    (2, '周二'),
    (3, '周三'),
    (4, '周四'),
    (5, '周五'),
    (6, '周六'),
    (0, '周日'),
  ];

  @override
  void initState() {
    super.initState();
    _selectedDay = DateTime.now().weekday % 7;
  }

  @override
  Widget build(BuildContext context) {
    final matches =
        widget.items.where((a) => a.work.airDay == _selectedDay).toList();
    final displayList =
        matches.isNotEmpty ? matches : widget.items.take(2).toList();

    return RhodesArchitecturalBackground(
      watermarkText: 'SCHEDULE // WEEKLY',
      circleRight: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 92, 32, 36),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: 12,
                  spacing: 16,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 24,
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Text(
                          '每周放送表',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.textMain,
                          ),
                        ),
                      ],
                    ),
                    FrostedGlassBox(
                      blur: 18,
                      borderRadius: BorderRadius.circular(999),
                      padding: const EdgeInsets.all(4),
                      child: Wrap(
                        spacing: 4,
                        children: _weekdays.map((d) {
                          final active = d.$1 == _selectedDay;
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => setState(() => _selectedDay = d.$1),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: active
                                      ? RhodesPalette.accentCyan
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  d.$2,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: active
                                        ? Colors.white
                                        : RhodesPalette.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                LayoutBuilder(
                  builder: (context, constraints) {
                    final cols = constraints.maxWidth >= 980
                        ? 3
                        : (constraints.maxWidth >= 620 ? 2 : 1);
                    const spacing = 20.0;
                    final cardWidth =
                        (constraints.maxWidth - (cols - 1) * spacing) / cols;

                    return Wrap(
                      spacing: spacing,
                      runSpacing: spacing,
                      children: displayList.map((item) {
                        return SizedBox(
                          width: cardWidth,
                          child: _ScheduleCard(
                            item: item,
                            onTap: () => widget.onOpenPlayer(item),
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ScheduleCard extends StatefulWidget {
  const _ScheduleCard({required this.item, required this.onTap});

  final AnimeShowcaseItem item;
  final VoidCallback onTap;

  @override
  State<_ScheduleCard> createState() => _ScheduleCardState();
}

class _ScheduleCardState extends State<_ScheduleCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _hovered ? -3.0 : 0.0, 0),
          child: FrostedGlassBox(
            blur: 18,
            borderRadius: BorderRadius.circular(16),
            color: const Color(0xC7F8FAFC),
            borderColor: _hovered
                ? RhodesPalette.accentCyan.withValues(alpha: 0.65)
                : const Color(0xE0FFFFFF),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      SceneIllustration(sceneKey: item.work.svgSceneKey),
                      Positioned(
                        top: 12,
                        left: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.88),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${item.work.airTime} 更新',
                            style: RhodesPalette.mono(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 12,
                        right: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            item.primarySubGroup,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.work.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                color: RhodesPalette.textMain,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              item.work.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: RhodesPalette.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'EP.${item.lastEpisodeNumber.toString().padLeft(2, '0')}',
                        style: RhodesPalette.mono(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: RhodesPalette.accentCyan,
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
    );
  }
}
