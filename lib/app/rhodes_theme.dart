import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// 全站明暗基调枚举
enum AppThemeBaseMode {
  light('light', '浅色', '全站柔和浅色界面'),
  dark('dark', '深色', '全站低刺眼深色界面'),
  hybrid('hybrid', '观影深色', '浏览浅色，播片自动深色');

  const AppThemeBaseMode(this.key, this.label, this.subtitle);
  final String key;
  final String label;
  final String subtitle;

  static AppThemeBaseMode fromKey(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'dark' => AppThemeBaseMode.dark,
      'hybrid' => AppThemeBaseMode.hybrid,
      _ => AppThemeBaseMode.light,
    };
  }
}

/// 预设主题强调色条目
class ThemePresetColor {
  const ThemePresetColor({
    required this.name,
    required this.hex,
    required this.color,
  });

  final String name;
  final String hex;
  final Color color;
}

/// 内置 8 组预设强调色
const List<ThemePresetColor> kThemePresetColors = [
  ThemePresetColor(name: '青绿', hex: '#18C8C4', color: Color(0xFF18C8C4)),
  ThemePresetColor(name: '天蓝', hex: '#38BDF8', color: Color(0xFF38BDF8)),
  ThemePresetColor(name: '樱粉', hex: '#F472B6', color: Color(0xFFF472B6)),
  ThemePresetColor(name: '翠绿', hex: '#10B981', color: Color(0xFF10B981)),
  ThemePresetColor(name: '绯红', hex: '#F43F5E', color: Color(0xFFF43F5E)),
  ThemePresetColor(name: '琥珀', hex: '#F59E0B', color: Color(0xFFF59E0B)),
  ThemePresetColor(name: '紫罗兰', hex: '#8B5CF6', color: Color(0xFF8B5CF6)),
  ThemePresetColor(name: '石板灰', hex: '#64748B', color: Color(0xFF64748B)),
];

/// V4.3.1 持久化主题配置（保存于 `user_data/theme.json`；首次未保存时默认「昼夜剧场」）
class AppThemeConfig {
  const AppThemeConfig({
    this.baseMode = AppThemeBaseMode.hybrid,
    this.accentColorValue = defaultAccentValue,
  });

  static const int defaultAccentValue = 0xFF18C8C4;
  static const AppThemeConfig defaultConfig = AppThemeConfig();

  final AppThemeBaseMode baseMode;
  final int accentColorValue;

  Color get accentColor => Color(accentColorValue | 0xFF000000);
  String get accentHex => formatHexColor(accentColor);

  bool get isDefault =>
      baseMode == AppThemeBaseMode.hybrid &&
      (accentColorValue | 0xFF000000) == defaultAccentValue;

  bool isDarkFor({bool isPlayerPage = false}) {
    return switch (baseMode) {
      AppThemeBaseMode.dark => true,
      AppThemeBaseMode.hybrid => isPlayerPage,
      AppThemeBaseMode.light => false,
    };
  }

  AppThemeConfig copyWith({
    AppThemeBaseMode? baseMode,
    int? accentColorValue,
  }) =>
      AppThemeConfig(
        baseMode: baseMode ?? this.baseMode,
        accentColorValue:
            (accentColorValue ?? this.accentColorValue) | 0xFF000000,
      );

  /// 解析 `#RRGGBB` / `RRGGBB` / `0xFFRRGGBB` 十六进制色值；非法输入返回 null
  static Color? parseHexColor(String raw) {
    var s = raw.trim().toUpperCase();
    if (s.startsWith('#')) {
      s = s.substring(1);
    } else if (s.startsWith('0X')) {
      s = s.substring(2);
    }
    if (s.length == 6 && RegExp(r'^[0-9A-F]{6}$').hasMatch(s)) {
      final rgb = int.tryParse(s, radix: 16);
      if (rgb != null) return Color(0xFF000000 | rgb);
    }
    if (s.length == 8 && RegExp(r'^[0-9A-F]{8}$').hasMatch(s)) {
      final argb = int.tryParse(s, radix: 16);
      if (argb != null) return Color(0xFF000000 | (argb & 0x00FFFFFF));
    }
    return null;
  }

  /// 格式化为标准 `#RRGGBB` 大写字符串
  static String formatHexColor(Color color) {
    final r = (color.r * 255.0).round().clamp(0, 255);
    final g = (color.g * 255.0).round().clamp(0, 255);
    final b = (color.b * 255.0).round().clamp(0, 255);
    return '#${r.toRadixString(16).padLeft(2, '0')}'
            '${g.toRadixString(16).padLeft(2, '0')}'
            '${b.toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }

  Map<String, dynamic> toJson() => {
        'baseMode': baseMode.key,
        'accentHex': accentHex,
        'accentColorValue': accentColorValue | 0xFF000000,
      };

  factory AppThemeConfig.fromJson(Map<String, dynamic> json) {
    final mode = AppThemeBaseMode.fromKey(json['baseMode'] as String?);
    Color? parsed;
    final hexRaw = json['accentHex'] as String?;
    if (hexRaw != null && hexRaw.trim().isNotEmpty) {
      parsed = parseHexColor(hexRaw);
    }
    final intVal = parsed?.toARGB32() ??
        ((json['accentColorValue'] as num?)?.toInt() ?? defaultAccentValue) |
            0xFF000000;
    return AppThemeConfig(
      baseMode: mode,
      accentColorValue: intVal,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppThemeConfig &&
          baseMode == other.baseMode &&
          (accentColorValue | 0xFF000000) ==
              (other.accentColorValue | 0xFF000000);

  @override
  int get hashCode => Object.hash(baseMode, accentColorValue | 0xFF000000);
}

/// V4.3 全站统一主题 Token（ThemeExtension）：统一收口浅昼 / 暗夜 / 自定义强调色与高对比度前景色
class AppThemePalette extends ThemeExtension<AppThemePalette> {
  const AppThemePalette({
    required this.isDark,
    required this.canvasBg,
    required this.canvasStart,
    required this.canvasEnd,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceMuted,
    required this.navGlass,
    required this.navGlassOverHero,
    required this.glassBorder,
    required this.cardBorder,
    required this.hairline,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.textPlaceholder,
    required this.accent,
    required this.accentHover,
    required this.accentText,
    required this.onAccent,
    required this.heroMaskColor,
    required this.shadowColor,
    required this.wireframeColor,
  });

  final bool isDark;
  final Color canvasBg;
  final Color canvasStart;
  final Color canvasEnd;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceMuted;
  final Color navGlass;
  final Color navGlassOverHero;
  final Color glassBorder;
  final Color cardBorder;
  final Color hairline;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color textPlaceholder;
  final Color accent;
  final Color accentHover;
  final Color accentText;
  final Color onAccent;
  final Color heroMaskColor;
  final Color shadowColor;
  final Color wireframeColor;

  /// 语义化便捷别名（统一各页面卡片/顶栏/细描边/柔和强调底色）
  Color get glassTopBar => navGlass;
  Color get glassCard => surface;
  Color get glassPill => surface;
  Color get surfaceSubtle => surfaceMuted;
  Color get borderSubtle => cardBorder;
  Color get divider => hairline;
  Color get accentSoft => accent.withValues(alpha: isDark ? 0.16 : 0.13);

  /// 计算实心强调色底上的高对比度前景色（确保亮琥珀/浅粉/冰蓝等色上文字始终清晰可读）
  static Color computeOnAccent(Color accent) {
    return accent.computeLuminance() > 0.52
        ? const Color(0xFF0F172A)
        : Colors.white;
  }

  /// 计算用于浅/暗卡片表面文本的高可读强调色变体
  static Color computeAccentText(Color accent, {required bool isDark}) {
    final hsl = HSLColor.fromColor(accent);
    if (isDark) {
      final boostedL = hsl.lightness < 0.58 ? 0.64 : hsl.lightness;
      return hsl.withLightness(boostedL.clamp(0.55, 0.80)).toColor();
    } else {
      final deepenedL = hsl.lightness > 0.42 ? 0.36 : hsl.lightness;
      return hsl.withLightness(deepenedL.clamp(0.24, 0.42)).toColor();
    }
  }

  static Color _computeHover(Color accent, {required bool isDark}) {
    final hsl = HSLColor.fromColor(accent);
    final delta = isDark ? 0.06 : -0.06;
    return hsl
        .withLightness((hsl.lightness + delta).clamp(0.18, 0.84))
        .toColor();
  }

  factory AppThemePalette.light({
    Color accent = const Color(0xFF18C8C4),
  }) {
    final solidAccent = Color(accent.toARGB32() | 0xFF000000);
    return AppThemePalette(
      isDark: false,
      canvasBg: const Color(0xFFE6EAEE),
      canvasStart: const Color(0xFFEDF1F5),
      canvasEnd: const Color(0xFFDFE5EC),
      surface: const Color(0xEEFFFFFF),
      surfaceElevated: const Color(0xFAFFFFFF),
      surfaceMuted: const Color(0xFFF3F6FA),
      navGlass: const Color(0xC7F8FAFC),
      navGlassOverHero: const Color(0x9EF8FAFC),
      glassBorder: const Color(0xD9FFFFFF),
      cardBorder: const Color(0xFFE2E8F0),
      hairline: const Color(0x141C242B),
      textPrimary: const Color(0xFF1C242B),
      textSecondary: const Color(0xFF3B4854),
      textMuted: const Color(0xFF5A6774),
      textPlaceholder: const Color(0xFF8A98A8),
      accent: solidAccent,
      accentHover: _computeHover(solidAccent, isDark: false),
      accentText: computeAccentText(solidAccent, isDark: false),
      onAccent: computeOnAccent(solidAccent),
      heroMaskColor: const Color(0xFFEAF0F5),
      shadowColor: const Color(0x141C242B),
      wireframeColor: const Color(0xFF8A99A8),
    );
  }

  factory AppThemePalette.dark({
    Color accent = const Color(0xFF18C8C4),
  }) {
    final solidAccent = Color(accent.toARGB32() | 0xFF000000);
    return AppThemePalette(
      isDark: true,
      canvasBg: const Color(0xFF0D131C),
      canvasStart: const Color(0xFF111826),
      canvasEnd: const Color(0xFF090E15),
      surface: const Color(0xEB151E2B),
      surfaceElevated: const Color(0xF51B2637),
      surfaceMuted: const Color(0xFF1D283A),
      navGlass: const Color(0xE0111824),
      navGlassOverHero: const Color(0xA6111824),
      glassBorder: const Color(0xFF28364A),
      cardBorder: const Color(0xFF263449),
      hairline: const Color(0x22E2E8F0),
      textPrimary: const Color(0xFFF1F5F9),
      textSecondary: const Color(0xFFCBD5E1),
      textMuted: const Color(0xFF94A3B8),
      textPlaceholder: const Color(0xFF64748B),
      accent: solidAccent,
      accentHover: _computeHover(solidAccent, isDark: true),
      accentText: computeAccentText(solidAccent, isDark: true),
      onAccent: computeOnAccent(solidAccent),
      heroMaskColor: const Color(0xFF0D131C),
      shadowColor: const Color(0x45000000),
      wireframeColor: const Color(0xFF64748B),
    );
  }

  factory AppThemePalette.fromConfig(
    AppThemeConfig config, {
    bool isPlayerPage = false,
  }) {
    final dark = config.isDarkFor(isPlayerPage: isPlayerPage);
    return dark
        ? AppThemePalette.dark(accent: config.accentColor)
        : AppThemePalette.light(accent: config.accentColor);
  }

  static AppThemePalette of(BuildContext context) {
    return Theme.of(context).extension<AppThemePalette>() ??
        AppThemePalette.light();
  }

  @override
  AppThemePalette copyWith({
    bool? isDark,
    Color? canvasBg,
    Color? canvasStart,
    Color? canvasEnd,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceMuted,
    Color? navGlass,
    Color? navGlassOverHero,
    Color? glassBorder,
    Color? cardBorder,
    Color? hairline,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? textPlaceholder,
    Color? accent,
    Color? accentHover,
    Color? accentText,
    Color? onAccent,
    Color? heroMaskColor,
    Color? shadowColor,
    Color? wireframeColor,
  }) {
    return AppThemePalette(
      isDark: isDark ?? this.isDark,
      canvasBg: canvasBg ?? this.canvasBg,
      canvasStart: canvasStart ?? this.canvasStart,
      canvasEnd: canvasEnd ?? this.canvasEnd,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceMuted: surfaceMuted ?? this.surfaceMuted,
      navGlass: navGlass ?? this.navGlass,
      navGlassOverHero: navGlassOverHero ?? this.navGlassOverHero,
      glassBorder: glassBorder ?? this.glassBorder,
      cardBorder: cardBorder ?? this.cardBorder,
      hairline: hairline ?? this.hairline,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      textPlaceholder: textPlaceholder ?? this.textPlaceholder,
      accent: accent ?? this.accent,
      accentHover: accentHover ?? this.accentHover,
      accentText: accentText ?? this.accentText,
      onAccent: onAccent ?? this.onAccent,
      heroMaskColor: heroMaskColor ?? this.heroMaskColor,
      shadowColor: shadowColor ?? this.shadowColor,
      wireframeColor: wireframeColor ?? this.wireframeColor,
    );
  }

  @override
  AppThemePalette lerp(ThemeExtension<AppThemePalette>? other, double t) {
    if (other is! AppThemePalette) return this;
    return AppThemePalette(
      isDark: t < 0.5 ? isDark : other.isDark,
      canvasBg: Color.lerp(canvasBg, other.canvasBg, t)!,
      canvasStart: Color.lerp(canvasStart, other.canvasStart, t)!,
      canvasEnd: Color.lerp(canvasEnd, other.canvasEnd, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceMuted: Color.lerp(surfaceMuted, other.surfaceMuted, t)!,
      navGlass: Color.lerp(navGlass, other.navGlass, t)!,
      navGlassOverHero:
          Color.lerp(navGlassOverHero, other.navGlassOverHero, t)!,
      glassBorder: Color.lerp(glassBorder, other.glassBorder, t)!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      textPlaceholder: Color.lerp(textPlaceholder, other.textPlaceholder, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentHover: Color.lerp(accentHover, other.accentHover, t)!,
      accentText: Color.lerp(accentText, other.accentText, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      heroMaskColor: Color.lerp(heroMaskColor, other.heroMaskColor, t)!,
      shadowColor: Color.lerp(shadowColor, other.shadowColor, t)!,
      wireframeColor: Color.lerp(wireframeColor, other.wireframeColor, t)!,
    );
  }
}

/// 《明日方舟》罗德岛动态频道美学规范 — V4.3 兼容静态回退常量 + 动态 AppThemePalette 主题工厂
class RhodesPalette {
  static const Color bgCanvas = Color(0xFFE6EAEE);
  static const Color bgCanvasStart = Color(0xFFEDF1F5);
  static const Color bgCanvasEnd = Color(0xFFDFE5EC);

  static const Color textMain = Color(0xFF1C242B);
  static const Color textSecondary = Color(0xFF3B4854);
  static const Color textMuted = Color(0xFF5A6774);
  static const Color textPlaceholder = Color(0xFF8A98A8);
  static const Color rankNumberMuted = Color(0xFF7B8894);

  static const Color accentCyan = Color(0xFF18C8C4);
  static const Color accentCyanHover = Color(0xFF12B3AF);
  static const Color accentCyanDark = Color(0xFF0E9F9A);
  static const Color accentAmber = Color(0xFFD97706);
  static const Color accentGold = Color(0xFFF59E0B);
  static const Color accentFlame = Color(0xFFF97316);

  static const Color borderLight = Color(0xFFE2E8F0);
  static const Color hairline = Color(0x141C242B);
  static const Color sliderTrack = Color(0xFFCBD5E1);

  // 全屏暗黑影院模式配色
  static const Color cinemaBackdrop = Color(0xFF04060A);
  static const Color cinemaHeaderBg = Color(0xFF0B0F16);

  static const String sansFont = 'Microsoft YaHei UI';
  static const String monoFont = 'JetBrains Mono';
  static const List<String> monoFallbacks = [
    'Cascadia Mono',
    'Consolas',
    'monospace',
  ];

  static TextStyle mono({
    double fontSize = 12,
    FontWeight fontWeight = FontWeight.w500,
    Color color = textMuted,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontFamily: monoFont,
      fontFamilyFallback: monoFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
    );
  }

  /// V4.3 根据 [AppThemeConfig] 与页面场景构造统一 ThemeData（含 AppThemePalette 扩展）
  static ThemeData buildTheme(
    AppThemeConfig config, {
    bool isPlayerPage = false,
  }) {
    final palette = AppThemePalette.fromConfig(
      config,
      isPlayerPage: isPlayerPage,
    );
    final brightness = palette.isDark ? Brightness.dark : Brightness.light;
    final baseText =
        palette.isDark ? ThemeData.dark().textTheme : ThemeData.light().textTheme;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: palette.canvasBg,
      fontFamily: sansFont,
      colorScheme: ColorScheme.fromSeed(
        seedColor: palette.accent,
        brightness: brightness,
        primary: palette.accent,
        onPrimary: palette.onAccent,
        surface: palette.surface,
        onSurface: palette.textPrimary,
      ),
      dividerColor: palette.hairline,
      textTheme: baseText.apply(
        bodyColor: palette.textPrimary,
        displayColor: palette.textPrimary,
        fontFamily: sansFont,
      ),
      extensions: [palette],
    );
  }

  static ThemeData buildLightTheme() =>
      buildTheme(AppThemeConfig.defaultConfig);
}

/// 轻量质感半透明表面容器（V4.4 默认关闭高开销实时 BackdropFilter，采用微渐变玻璃表面实现 60fps 流畅渲染）
class FrostedGlassBox extends StatelessWidget {
  const FrostedGlassBox({
    super.key,
    required this.child,
    this.blur = 22,
    this.enableBlur = false,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.color,
    this.borderColor,
    this.borderWidth = 1.0,
    this.padding,
    this.boxShadow,
    this.showHorizontalBorder = true,
  });

  final Widget child;
  final double blur;
  final bool enableBlur;
  final BorderRadius borderRadius;
  final Color? color;
  final Color? borderColor;
  final double borderWidth;
  final EdgeInsetsGeometry? padding;
  final List<BoxShadow>? boxShadow;
  final bool showHorizontalBorder;

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final resolvedColor = color ?? palette.surface;
    final resolvedBorder = borderColor ?? palette.glassBorder;
    final border = showHorizontalBorder
        ? Border.all(color: resolvedBorder, width: borderWidth)
        : Border.symmetric(
            horizontal: BorderSide(color: resolvedBorder, width: borderWidth),
          );

    final topAlpha = (resolvedColor.a + (palette.isDark ? 0.04 : 0.05))
        .clamp(0.0, 0.99);
    final innerSurface = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: enableBlur ? resolvedColor : null,
        gradient: enableBlur
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  resolvedColor.withValues(alpha: topAlpha),
                  resolvedColor,
                ],
              ),
        borderRadius: borderRadius,
        border: border,
      ),
      child: child,
    );

    return Container(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: boxShadow ??
            [
              BoxShadow(
                color: palette.shadowColor,
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
      ),
      child: enableBlur && blur > 0
          ? ClipRRect(
              borderRadius: borderRadius,
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                child: innerSurface,
              ),
            )
          : innerSurface,
    );
  }
}

/// 全局画布背景（支持浅色 / 深色双基调与柔和氛围光斑，静态装饰层使用 RepaintBoundary 缓存）
class RhodesGlobalCanvas extends StatelessWidget {
  const RhodesGlobalCanvas({
    super.key,
    required this.child,
    this.glowColor1,
    this.glowColor2,
  });

  final Widget child;
  final Color? glowColor1;
  final Color? glowColor2;

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final c1 = glowColor1 ??
        palette.accent.withValues(alpha: palette.isDark ? 0.14 : 0.20);
    final c2 = glowColor2 ??
        (palette.isDark
            ? const Color(0x2238BDF8)
            : const Color(0x3893C5FD));

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: const Alignment(-0.3, -1.0),
          end: const Alignment(0.4, 1.0),
          colors: [
            palette.canvasStart,
            palette.canvasBg,
            palette.canvasEnd,
          ],
          stops: const [0.0, 0.55, 1.0],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 动态双氛围光斑 + 极简几何线框（统一隔离在 RepaintBoundary 中避免滚动重绘）
          Positioned.fill(
            child: RepaintBoundary(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 550),
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(-0.56, -0.64),
                        radius: 0.92,
                        colors: [c1, Colors.transparent],
                      ),
                    ),
                  ),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 550),
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(0.60, -0.32),
                        radius: 0.96,
                        colors: [c2, Colors.transparent],
                      ),
                    ),
                  ),
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _RhodesGlobalWireframePainter(
                        baseColor: palette.wireframeColor,
                        isDark: palette.isDark,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _RhodesGlobalWireframePainter extends CustomPainter {
  const _RhodesGlobalWireframePainter({
    required this.baseColor,
    required this.isDark,
  });

  final Color baseColor;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = baseColor.withValues(alpha: isDark ? 0.14 : 0.18)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final crossPaint = Paint()
      ..color = baseColor.withValues(alpha: isDark ? 0.24 : 0.34)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final starPaint = Paint()
      ..color = baseColor.withValues(alpha: isDark ? 0.20 : 0.28)
      ..style = PaintingStyle.fill;

    final topY = size.height * 0.12;
    final botY = size.height * 0.88;
    final leftX = size.width * 0.076;
    final rightX = size.width * 0.924;

    canvas.drawLine(Offset(0, topY), Offset(size.width, topY), linePaint);
    canvas.drawLine(Offset(0, botY), Offset(size.width, botY), linePaint);
    canvas.drawLine(Offset(leftX, 58), Offset(leftX, size.height), linePaint);
    canvas.drawLine(Offset(rightX, 58), Offset(rightX, size.height), linePaint);

    // 柔和建筑曲线
    final curve1 = Path()
      ..moveTo(-40, size.height * 0.80)
      ..quadraticBezierTo(
        size.width * 0.22,
        size.height * 0.60,
        size.width * 0.45,
        size.height * 0.75,
      )
      ..quadraticBezierTo(
        size.width * 0.72,
        size.height * 0.88,
        size.width + 40,
        size.height * 0.64,
      );
    canvas.drawPath(curve1, linePaint);

    // 右上虚线圆 + 左下实线圆
    _drawDashedCircle(
      canvas,
      Offset(size.width * 0.90, size.height * 0.22),
      175,
      linePaint,
    );
    canvas.drawCircle(
      Offset(size.width * 0.10, size.height * 0.84),
      140,
      linePaint,
    );

    // 四角十字准星
    for (final pt in [
      Offset(leftX, topY),
      Offset(rightX, topY),
      Offset(leftX, botY),
      Offset(rightX, botY),
    ]) {
      canvas.drawLine(
        Offset(pt.dx - 6, pt.dy),
        Offset(pt.dx + 6, pt.dy),
        crossPaint,
      );
      canvas.drawLine(
        Offset(pt.dx, pt.dy - 6),
        Offset(pt.dx, pt.dy + 6),
        crossPaint,
      );
    }

    // 复古四芒星点缀
    _drawStar(canvas, Offset(44, 102), 6.5, starPaint);
    _drawStar(canvas, Offset(68, 90), 4.5, starPaint);
    _drawStar(
      canvas,
      Offset(size.width - 44, size.height - 64),
      6.5,
      starPaint,
    );
  }

  void _drawDashedCircle(
    Canvas canvas,
    Offset center,
    double radius,
    Paint paint,
  ) {
    const segments = 48;
    for (int i = 0; i < segments; i += 2) {
      final start = (i / segments) * 6.2831853;
      const sweep = (1 / segments) * 6.2831853 * 0.82;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        start,
        sweep,
        false,
        paint,
      );
    }
  }

  void _drawStar(Canvas canvas, Offset c, double r, Paint paint) {
    final inner = r * 0.30;
    final path = Path()
      ..moveTo(c.dx, c.dy - r)
      ..lineTo(c.dx + inner, c.dy - inner)
      ..lineTo(c.dx + r, c.dy)
      ..lineTo(c.dx + inner, c.dy + inner)
      ..lineTo(c.dx, c.dy + r)
      ..lineTo(c.dx - inner, c.dy + inner)
      ..lineTo(c.dx - r, c.dy)
      ..lineTo(c.dx - inner, c.dy - inner)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _RhodesGlobalWireframePainter oldDelegate) =>
      oldDelegate.baseColor != baseColor || oldDelegate.isDark != isDark;
}
