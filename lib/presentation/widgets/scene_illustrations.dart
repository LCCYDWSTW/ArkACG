import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// 1:1 还原 anime-channel-prototype.html 中的高精矢量场景图（夏末电车 / 星轨观测者 / 雨季咖啡馆）
class SceneIllustration extends StatelessWidget {
  const SceneIllustration({
    super.key,
    required this.sceneKey,
    this.fit = BoxFit.cover,
  });

  final String sceneKey;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final svg = _sceneSvgMap[sceneKey] ?? _trainStationSvg;
    return SvgPicture.string(
      svg,
      fit: fit,
      width: double.infinity,
      height: double.infinity,
    );
  }

  static const Map<String, String> _sceneSvgMap = {
    'trainStation': _trainStationSvg,
    'starryObservatory': _starryObservatorySvg,
    'rainyAlley': _rainyAlleySvg,
  };

  static const String _trainStationSvg = '''
<svg viewBox="0 0 1280 720" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="gTrainSky" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#25315E"/>
      <stop offset="38%" stop-color="#7A5280"/>
      <stop offset="72%" stop-color="#E58872"/>
      <stop offset="100%" stop-color="#FBD08E"/>
    </linearGradient>
    <radialGradient id="gSunGlow" cx="70%" cy="62%" r="36%">
      <stop offset="0%" stop-color="#FFF5D6" stop-opacity="0.95"/>
      <stop offset="45%" stop-color="#FBBF77" stop-opacity="0.45"/>
      <stop offset="100%" stop-color="#E58872" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1280" height="720" fill="url(#gTrainSky)"/>
  <rect width="1280" height="720" fill="url(#gSunGlow)"/>
  <path d="M-40 310 Q140 230 330 270 Q510 190 710 265 Q910 215 1120 285 Q1220 265 1320 290 L1320 420 L-40 420 Z" fill="#F4A28C" opacity="0.42"/>
  <path d="M120 385 Q320 315 540 365 Q760 295 980 355 Q1150 325 1300 375 L1300 470 L120 470 Z" fill="#FFD1A9" opacity="0.55"/>
  <path d="M0 475 Q240 420 510 462 T1020 448 T1280 470 L1280 560 L0 560 Z" fill="#3B3E61"/>
  <g stroke="#24273E" stroke-width="1.5" opacity="0.55">
    <line x1="0" y1="115" x2="1280" y2="235"/>
    <line x1="0" y1="145" x2="1280" y2="252"/>
    <line x1="0" y1="185" x2="1280" y2="275"/>
  </g>
  <polygon points="0,85 590,260 590,286 0,140" fill="#23283D"/>
  <rect x="135" y="155" width="16" height="395" fill="#1E2336"/>
  <rect x="420" y="232" width="12" height="318" fill="#262C42"/>
  <g transform="translate(560, 345)">
    <rect x="0" y="20" width="660" height="135" rx="8" fill="#2C354D"/>
    <rect x="0" y="88" width="660" height="14" fill="#18C8C4" opacity="0.9"/>
    <rect x="28" y="38" width="88" height="42" rx="4" fill="#FFE8B6"/>
    <rect x="134" y="38" width="88" height="42" rx="4" fill="#FFE8B6"/>
    <rect x="240" y="38" width="88" height="42" rx="4" fill="#FFE8B6"/>
    <rect x="346" y="38" width="88" height="42" rx="4" fill="#FFE8B6"/>
    <rect x="452" y="38" width="88" height="42" rx="4" fill="#FFE8B6"/>
    <rect x="558" y="38" width="76" height="42" rx="4" fill="#FFE8B6"/>
  </g>
  <polygon points="0,535 1280,500 1280,720 0,720" fill="#262B3E"/>
  <polygon points="0,558 1280,516 1280,524 0,570" fill="#F5C451" opacity="0.88"/>
  <rect x="215" y="255" width="146" height="46" rx="4" fill="#F8FAFC" opacity="0.92"/>
  <rect x="215" y="276" width="146" height="6" fill="#18C8C4"/>
</svg>
''';

  static const String _starryObservatorySvg = '''
<svg viewBox="0 0 1280 720" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="gStarSky" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#070D21"/>
      <stop offset="55%" stop-color="#15264E"/>
      <stop offset="100%" stop-color="#274472"/>
    </linearGradient>
    <radialGradient id="gNebula" cx="32%" cy="28%" r="45%">
      <stop offset="0%" stop-color="#18C8C4" stop-opacity="0.32"/>
      <stop offset="60%" stop-color="#6366F1" stop-opacity="0.14"/>
      <stop offset="100%" stop-color="#070D21" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1280" height="720" fill="url(#gStarSky)"/>
  <rect width="1280" height="720" fill="url(#gNebula)"/>
  <g fill="#FFFFFF" opacity="0.9">
    <circle cx="140" cy="95" r="2.2"/><circle cx="265" cy="145" r="1.5"/><circle cx="380" cy="70" r="2.5"/>
    <circle cx="540" cy="120" r="1.8"/><circle cx="690" cy="85" r="2.2"/><circle cx="845" cy="150" r="1.6"/>
    <circle cx="990" cy="95" r="2.4"/><circle cx="1140" cy="135" r="1.8"/><circle cx="210" cy="240" r="1.4"/>
    <circle cx="490" cy="210" r="2"/><circle cx="760" cy="225" r="1.5"/><circle cx="1060" cy="230" r="2.1"/>
  </g>
  <line x1="940" y1="80" x2="770" y2="175" stroke="#7FF5EC" stroke-width="2.5" stroke-linecap="round" opacity="0.88"/>
  <rect x="0" y="490" width="1280" height="230" fill="#0F1F3D"/>
  <ellipse cx="640" cy="545" rx="420" ry="38" fill="#18C8C4" opacity="0.18"/>
  <g fill="#FDE68A" opacity="0.85">
    <rect x="180" y="472" width="10" height="16"/><rect x="200" y="478" width="8" height="10"/>
    <rect x="235" y="468" width="12" height="20"/><rect x="280" y="476" width="14" height="12"/>
    <rect x="340" y="472" width="10" height="16"/><rect x="410" y="475" width="12" height="13"/>
  </g>
  <path d="M580 560 Q850 370 1280 430 L1280 720 L480 720 Z" fill="#0D1426"/>
  <g transform="translate(860, 295)">
    <path d="M25 130 A110 110 0 0 1 245 130 Z" fill="#E6EAEE"/>
    <path d="M120 22 L152 22 L152 130 L120 130 Z" fill="#1E293B"/>
    <rect x="15" y="130" width="240" height="58" rx="6" fill="#CBD5E1"/>
    <rect x="55" y="148" width="32" height="22" rx="3" fill="#18C8C4"/>
    <rect x="108" y="148" width="32" height="22" rx="3" fill="#FDE68A"/>
  </g>
</svg>
''';

  static const String _rainyAlleySvg = '''
<svg viewBox="0 0 1280 720" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="gRainSky" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#0F172A"/>
      <stop offset="50%" stop-color="#1E293B"/>
      <stop offset="100%" stop-color="#0F2937"/>
    </linearGradient>
    <radialGradient id="gCafeGlow" cx="62%" cy="62%" r="35%">
      <stop offset="0%" stop-color="#F59E0B" stop-opacity="0.45"/>
      <stop offset="55%" stop-color="#18C8C4" stop-opacity="0.18"/>
      <stop offset="100%" stop-color="#0F172A" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1280" height="720" fill="url(#gRainSky)"/>
  <rect width="1280" height="720" fill="url(#gCafeGlow)"/>
  <rect x="0" y="0" width="320" height="580" fill="#111827"/>
  <rect x="920" y="0" width="360" height="580" fill="#0F172A"/>
  <rect x="320" y="120" width="600" height="440" fill="#1E293B"/>
  <rect x="540" y="340" width="280" height="175" rx="8" fill="#FEF3C7" opacity="0.9"/>
  <rect x="530" y="325" width="300" height="22" rx="4" fill="#18C8C4"/>
  <line x1="680" y1="340" x2="680" y2="515" stroke="#1E293B" stroke-width="6"/>
  <rect x="210" y="160" width="68" height="190" rx="8" fill="#0F172A" stroke="#18C8C4" stroke-width="3"/>
  <rect x="955" y="190" width="130" height="46" rx="8" fill="#0F172A" stroke="#F472B6" stroke-width="2.5"/>
  <polygon points="0,560 1280,560 1280,720 0,720" fill="#0B1320"/>
  <ellipse cx="680" cy="635" rx="220" ry="26" fill="#FBBF24" opacity="0.22"/>
  <ellipse cx="260" cy="645" rx="110" ry="18" fill="#18C8C4" opacity="0.25"/>
  <ellipse cx="1020" cy="640" rx="120" ry="18" fill="#F472B6" opacity="0.18"/>
  <g stroke="#BAE6FD" stroke-opacity="0.32" stroke-width="1.5" stroke-linecap="round">
    <line x1="180" y1="60" x2="160" y2="140"/><line x1="390" y1="90" x2="370" y2="170"/>
    <line x1="620" y1="40" x2="600" y2="120"/><line x1="840" y1="110" x2="820" y2="190"/>
    <line x1="1080" y1="70" x2="1060" y2="150"/><line x1="480" y1="240" x2="460" y2="320"/>
    <line x1="760" y1="210" x2="740" y2="290"/><line x1="910" y1="320" x2="890" y2="400"/>
  </g>
</svg>
''';
}
