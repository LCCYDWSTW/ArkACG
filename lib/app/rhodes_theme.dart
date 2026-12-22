import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// 《明日方舟》罗德岛动态频道美学规范 — 1:1 对齐新版样板（EPOCUE 画廊 + 统一毛玻璃架构）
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

/// 磨砂毛玻璃容器（还原 .glass-nav / .glass-panel / .glass-card-strong）
class FrostedGlassBox extends StatelessWidget {
  const FrostedGlassBox({
    super.key,
    required this.child,
    this.blur = 22,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.color = const Color(0xB8FFFFFF),
    this.borderColor = const Color(0xD9FFFFFF),
    this.borderWidth = 1.0,
    this.padding,
    this.boxShadow,
    this.showHorizontalBorder = true,
  });

  final Widget child;
  final double blur;
  final BorderRadius borderRadius;
  final Color color;
  final Color borderColor;
  final double borderWidth;
  final EdgeInsetsGeometry? padding;
  final List<BoxShadow>? boxShadow;
  final bool showHorizontalBorder;

  @override
  Widget build(BuildContext context) {
    final border = showHorizontalBorder
        ? Border.all(color: borderColor, width: borderWidth)
        : Border.symmetric(
            horizontal: BorderSide(color: borderColor, width: borderWidth),
          );

    return Container(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: boxShadow ??
            const [
              BoxShadow(
                color: Color(0x121C242B),
                blurRadius: 34,
                offset: Offset(0, 12),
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
              border: border,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 全局固定罗德岛建筑线框背景（带动态氛围光斑、交叉准星、曲线、星芒与右上等宽水印）
class RhodesGlobalCanvas extends StatelessWidget {
  const RhodesGlobalCanvas({
    super.key,
    required this.child,
    this.glowColor1 = const Color(0x3318C8C4),
    this.glowColor2 = const Color(0x3893C5FD),
  });

  final Widget child;
  final Color glowColor1;
  final Color glowColor2;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment(-0.3, -1.0),
          end: Alignment(0.4, 1.0),
          colors: [
            RhodesPalette.bgCanvasStart,
            RhodesPalette.bgCanvas,
            RhodesPalette.bgCanvasEnd,
          ],
          stops: [0.0, 0.55, 1.0],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 动态双氛围光斑（随首页精选番剧柔和过渡）
          AnimatedContainer(
            duration: const Duration(milliseconds: 550),
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.56, -0.64),
                radius: 0.92,
                colors: [glowColor1, Colors.transparent],
              ),
            ),
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 550),
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.60, -0.32),
                radius: 0.96,
                colors: [glowColor2, Colors.transparent],
              ),
            ),
          ),
          // 建筑线框、曲线、准星与四芒星装饰
          IgnorePointer(
            child: CustomPaint(
              painter: _RhodesGlobalWireframePainter(),
            ),
          ),
          // 右上角复古终端水印
          Positioned(
            top: 84,
            right: 48,
            child: IgnorePointer(
              child: Text(
                'RHODES ISLAND // ANIME TERMINAL',
                style: RhodesPalette.mono(
                  fontSize: 11,
                  letterSpacing: 3.2,
                  color: RhodesPalette.textMuted.withValues(alpha: 0.30),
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

class _RhodesGlobalWireframePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = const Color(0xFF8A99A8).withValues(alpha: 0.18)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final crossPaint = Paint()
      ..color = const Color(0xFF8A99A8).withValues(alpha: 0.34)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final starPaint = Paint()
      ..color = const Color(0xFF8A99A8).withValues(alpha: 0.28)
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
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
