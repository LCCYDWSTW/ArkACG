import 'package:material_ui/material_ui.dart';

import '../../app/rhodes_theme.dart';

/// V4.3 全站「调色盘」主题控制浮层面板：
/// - 3 种明暗基调一键切换：罗德岛浅昼 / 影院暗夜 / 昼夜剧场
/// - 8 组内置高质感预设强调色 + 色相滑块与 HEX 精准取色（自动高对比前景色）+ 恢复默认
class ThemePalettePanel extends StatefulWidget {
  const ThemePalettePanel({
    super.key,
    required this.config,
    required this.onChangeBaseMode,
    required this.onChangeAccentColor,
    required this.onReset,
    required this.onClose,
  });

  final AppThemeConfig config;
  final ValueChanged<AppThemeBaseMode> onChangeBaseMode;
  final ValueChanged<Color> onChangeAccentColor;
  final VoidCallback onReset;
  final VoidCallback onClose;

  @override
  State<ThemePalettePanel> createState() => _ThemePalettePanelState();
}

class _ThemePalettePanelState extends State<ThemePalettePanel> {
  late final TextEditingController _hexCtrl;
  String? _hexError;

  @override
  void initState() {
    super.initState();
    _hexCtrl = TextEditingController(text: widget.config.accentHex);
  }

  @override
  void didUpdateWidget(covariant ThemePalettePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.accentColorValue != widget.config.accentColorValue) {
      final expected = widget.config.accentHex;
      if (_hexCtrl.text.trim().toUpperCase() != expected) {
        _hexCtrl.text = expected;
      }
      _hexError = null;
    }
  }

  @override
  void dispose() {
    _hexCtrl.dispose();
    super.dispose();
  }

  void _applyHexText(String raw) {
    final parsed = AppThemeConfig.parseHexColor(raw);
    if (parsed == null) {
      setState(() => _hexError = '请输入 6 位 HEX 色值，如 #18C8C4');
      return;
    }
    setState(() => _hexError = null);
    widget.onChangeAccentColor(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final hsl = HSLColor.fromColor(widget.config.accentColor);
    final currentHex = widget.config.accentHex;

    return GestureDetector(
      onTap: () {}, // 拦截点击穿透，避免误关面板
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: 320,
          maxWidth: 368,
          maxHeight: 560,
        ),
        child: SizedBox(
          width: 356,
          child: FrostedGlassBox(
        blur: 26,
        borderRadius: BorderRadius.circular(18),
        color: p.surfaceElevated,
        borderColor: p.glassBorder,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        boxShadow: [
          BoxShadow(
            color: p.shadowColor,
            blurRadius: 30,
            offset: const Offset(0, 14),
          ),
        ],
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // 顶部标题栏
              Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: p.accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      Icons.palette_outlined,
                      size: 16,
                      color: p.accentText,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '主题与调色盘',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: p.textPrimary,
                          ),
                        ),
                        Text(
                          'THEME & PALETTE · 实时联动并持久化',
                          style: RhodesPalette.mono(
                            fontSize: 9.5,
                            color: p.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!widget.config.isDefault)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: widget.onReset,
                      child: Text(
                        '恢复默认',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: p.accentText,
                        ),
                      ),
                    ),
                  const SizedBox(width: 4),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: widget.onClose,
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: p.surfaceMuted,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: p.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 12),
              Divider(height: 1, color: p.hairline),
              const SizedBox(height: 12),

              // 1. 三种明暗基调切换
              Text(
                '明暗基调',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: AppThemeBaseMode.values.map((mode) {
                  final active = widget.config.baseMode == mode;
                  final icon = switch (mode) {
                    AppThemeBaseMode.light => Icons.wb_sunny_outlined,
                    AppThemeBaseMode.dark => Icons.dark_mode_outlined,
                    AppThemeBaseMode.hybrid => Icons.contrast_rounded,
                  };
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: mode == AppThemeBaseMode.hybrid ? 0 : 7,
                      ),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => widget.onChangeBaseMode(mode),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? p.accent.withValues(alpha: 0.16)
                                  : p.surfaceMuted,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: active ? p.accent : p.cardBorder,
                                width: active ? 1.4 : 1.0,
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  icon,
                                  size: 16,
                                  color: active ? p.accentText : p.textMuted,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  mode.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: active
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color:
                                        active ? p.accentText : p.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 6),
              Text(
                widget.config.baseMode.subtitle,
                style: TextStyle(
                  fontSize: 11,
                  color: p.textMuted,
                ),
              ),

              const SizedBox(height: 14),

              // 2. 8 组高质感预设强调色
              Row(
                children: [
                  Text(
                    '主题强调色',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: p.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: p.accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      currentHex,
                      style: RhodesPalette.mono(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: p.onAccent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),
              GridView.count(
                crossAxisCount: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
                childAspectRatio: 1.30,
                children: kThemePresetColors.map((preset) {
                  final active =
                      preset.color.toARGB32() == widget.config.accentColor.toARGB32();
                  final onSwatch = AppThemePalette.computeOnAccent(preset.color);
                  return Tooltip(
                    message: '${preset.name} ${preset.hex}',
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => widget.onChangeAccentColor(preset.color),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: active
                                ? preset.color.withValues(alpha: 0.16)
                                : p.surfaceMuted,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: active ? preset.color : p.cardBorder,
                              width: active ? 1.5 : 1.0,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: preset.color,
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: preset.color.withValues(alpha: 0.35),
                                      blurRadius: 6,
                                    ),
                                  ],
                                ),
                                child: active
                                    ? Icon(
                                        Icons.check_rounded,
                                        size: 12,
                                        color: onSwatch,
                                      )
                                    : null,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                preset.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: active
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: active ? p.textPrimary : p.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),

              const SizedBox(height: 14),

              // 3. 自定义色相滑块 + HEX 输入框
              Text(
                '自定义色相与 HEX',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              // 彩虹色相滑轨
              Container(
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  gradient: const LinearGradient(
                    colors: [
                      Color(0xFFFF4D6D),
                      Color(0xFFF59E0B),
                      Color(0xFF10B981),
                      Color(0xFF18C8C4),
                      Color(0xFF38BDF8),
                      Color(0xFF6366F1),
                      Color(0xFFA855F7),
                      Color(0xFFEC4899),
                      Color(0xFFFF4D6D),
                    ],
                  ),
                ),
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 10,
                    activeTrackColor: Colors.transparent,
                    inactiveTrackColor: Colors.transparent,
                    thumbColor: Colors.white,
                    overlayColor: p.accent.withValues(alpha: 0.22),
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 9),
                  ),
                  child: Slider(
                    min: 0,
                    max: 360,
                    value: hsl.hue.clamp(0.0, 360.0),
                    onChanged: (hue) {
                      final sat = hsl.saturation < 0.35 ? 0.72 : hsl.saturation;
                      final light = hsl.lightness.clamp(0.42, 0.56);
                      final next = HSLColor.fromAHSL(1.0, hue, sat, light)
                          .toColor();
                      widget.onChangeAccentColor(next);
                    },
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: widget.config.accentColor,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: p.cardBorder),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 34,
                      child: TextField(
                        controller: _hexCtrl,
                        style: RhodesPalette.mono(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                        textInputAction: TextInputAction.done,
                        onSubmitted: _applyHexText,
                        decoration: InputDecoration(
                          hintText: '#18C8C4',
                          hintStyle: RhodesPalette.mono(
                            fontSize: 12,
                            color: p.textPlaceholder,
                          ),
                          filled: true,
                          fillColor: p.surfaceMuted,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: p.cardBorder),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: p.cardBorder),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: p.accent, width: 1.4),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    height: 34,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: p.onAccent,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () => _applyHexText(_hexCtrl.text),
                      child: const Text(
                        '应用',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_hexError != null) ...[
                const SizedBox(height: 5),
                Text(
                  _hexError!,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: Color(0xFFEF4444),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
        ),
      ),
    );
  }
}
