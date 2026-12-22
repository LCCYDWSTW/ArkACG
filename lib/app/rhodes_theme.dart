import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// 《明日方舟》罗德岛动态频道美学规范 — 1:1 对齐 anime-channel-prototype.html
class RhodesPalette {
  static const Color bgCanvas = Color(0xFFE6EAEE);
  static const Color bgCanvasTop = Color(0xFFEAEFF3);
  static const Color bgCanvasBottom = Color(0xFFDDE3E9);

  static const Color textMain = Color(0xFF1F2937);
  static const Color textSecondary = Color(0xFF475569);
  static const Color textMuted = Color(0xFF64748B);
  static const Color textPlaceholder = Color(0xFF94A3B8);

  static const Color accentCyan = Color(0xFF18C8C4);
  static const Color accentCyanHover = Color(0xFF12B3AF);
  static const Color accentCyanDark = Color(0xFF0E9F9A);

  static const Color borderLight = Color(0xFFE2E8F0);
  static const Color sliderTrack = Color(0xFFCBD5E1);

  // 全屏暗黑影院模式配色
  static const Color cinemaBackdrop = Color(0xFA04060A);
  static const Color cinemaModalBg = Color(0xFA0B0E13);
  static const Color cinemaHeaderBg = Color(0xFF10141B);
  static const Color cinemaCardBg = Color(0xE0161B24);
  static const Color cinemaTextMain = Color(0xFFF8FAFC);
  static const Color cinemaTextMuted = Color(0xFF94A3B8);

  static const String sansFont = 'Microsoft YaHei UI';
  static const List<String> sansFallbacks = [
    'Noto Sans SC',
    'PingFang SC',
    'Microsoft YaHei',
    'Segoe UI',
  ];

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

  static ThemeData buildLightTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      scaffoldBackgroundColor: bgCanvas,
      fontFamily: sansFont,
      colorScheme: ColorScheme.fromSeed(
        seedColor: accentCyan,
        primary: accentCyan,
        surface: bgCanvas,
        onSurface: textMain,
      ),
      textTheme: const TextTheme().apply(
        bodyColor: textMain,
        displayColor: textMain,
        fontFamily: sansFont,
      ),
    );
  }
}

/// 磨砂毛玻璃容器（还原 .glass-nav / .glass-surface / .glass-hero-card / .glass-card）
class FrostedGlassBox extends StatelessWidget {
  const FrostedGlassBox({
    super.key,
    required this.child,
    this.blur = 20,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.color = const Color(0xC2F8FAFC),
    this.borderColor = const Color(0xE0FFFFFF),
    this.borderWidth = 1.0,
    this.padding,
    this.boxShadow,
  });

  final Widget child;
  final double blur;
  final BorderRadius borderRadius;
  final Color color;
  final Color borderColor;
  final double borderWidth;
  final EdgeInsetsGeometry? padding;
  final List<BoxShadow>? boxShadow;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: boxShadow ??
            const [
              BoxShadow(
                color: Color(0x0F0F172A),
                blurRadius: 24,
                offset: Offset(0, 8),
              ),
            ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: color,
              borderRadius: borderRadius,
              border: Border.all(color: borderColor, width: borderWidth),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 罗德岛冷浅灰建筑线框背景（第 2–4 屏）
class RhodesArchitecturalBackground extends StatelessWidget {
  const RhodesArchitecturalBackground({
    super.key,
    required this.watermarkText,
    required this.child,
    this.circleRight = true,
  });

  final String watermarkText;
  final Widget child;
  final bool circleRight;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment(-0.7, -1.0),
          end: Alignment(0.8, 1.0),
          colors: [
            RhodesPalette.bgCanvasTop,
            RhodesPalette.bgCanvas,
            RhodesPalette.bgCanvasBottom,
          ],
          stops: [0.0, 0.55, 1.0],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 柔和白光与右下亮青氛围光斑
          Positioned(
            top: -120,
            left: -80,
            child: IgnorePointer(
              child: Container(
                width: 560,
                height: 560,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      Colors.white.withValues(alpha: 0.65),
                      Colors.white.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: -140,
            right: -100,
            child: IgnorePointer(
              child: Container(
                width: 520,
                height: 520,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      RhodesPalette.accentCyan.withValues(alpha: 0.11),
                      RhodesPalette.accentCyan.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // 建筑线框与复古终端水印
          IgnorePointer(
            child: CustomPaint(
              painter: _RhodesWireframePainter(circleRight: circleRight),
            ),
          ),
          Positioned(
            top: 96,
            right: 40,
            child: IgnorePointer(
              child: Text(
                watermarkText,
                style: RhodesPalette.mono(
                  fontSize: 13,
                  letterSpacing: 4,
                  color: const Color(0xFF94A3B8).withValues(alpha: 0.42),
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _RhodesWireframePainter extends CustomPainter {
  const _RhodesWireframePainter({required this.circleRight});
  final bool circleRight;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF94A3B8).withValues(alpha: 0.20)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    canvas.drawLine(
      Offset(0, size.height * 0.18),
      Offset(size.width, size.height * 0.18),
      paint,
    );
    canvas.drawLine(
      Offset(0, size.height * 0.87),
      Offset(size.width, size.height * 0.87),
      paint,
    );

    final vX = circleRight ? size.width * 0.125 : size.width * 0.875;
    canvas.drawLine(Offset(vX, 0), Offset(vX, size.height), paint);

    // 虚线圆弧装饰
    final center = Offset(
      circleRight ? size.width * 0.92 : size.width * 0.09,
      size.height * 0.84,
    );
    const radius = 210.0;
    const segments = 44;
    for (int i = 0; i < segments; i += 2) {
      final start = (i / segments) * 6.2831853;
      const sweep = (1 / segments) * 6.2831853 * 0.85;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        start,
        sweep,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RhodesWireframePainter oldDelegate) =>
      oldDelegate.circleRight != circleRight;
}
