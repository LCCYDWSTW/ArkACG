import 'dart:io';

class GpuEnvironmentInfo {
  final List<String> allAdapters;
  final String preferredAdapter;
  final bool hasNvidiaDiscrete;

  const GpuEnvironmentInfo({
    required this.allAdapters,
    required this.preferredAdapter,
    required this.hasNvidiaDiscrete,
  });

  static const unknown = GpuEnvironmentInfo(
    allAdapters: [],
    preferredAdapter: '自动检测中...',
    hasNvidiaDiscrete: false,
  );
}

/// 探测本机显卡列表，并在 Windows 双显卡机型上优先选中 NVIDIA RTX 4060 独显
class GpuDetector {
  static Future<GpuEnvironmentInfo> detect() async {
    if (Platform.isAndroid) {
      return const GpuEnvironmentInfo(
        allAdapters: ['Android MediaCodec'],
        preferredAdapter: 'Android 硬解',
        hasNvidiaDiscrete: false,
      );
    }
    if (!Platform.isWindows) {
      return const GpuEnvironmentInfo(
        allAdapters: ['Platform Default GPU'],
        preferredAdapter: '系统硬解',
        hasNvidiaDiscrete: false,
      );
    }

    try {
      final result = await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-Command',
          'Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name',
        ],
      ).timeout(const Duration(seconds: 5));

      if (result.exitCode == 0) {
        final raw = (result.stdout as String).trim();
        final adapters = raw
            .split(RegExp(r'\r?\n'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();

        String? nvidia;
        for (final name in adapters) {
          if (name.toUpperCase().contains('NVIDIA')) {
            nvidia = name;
            break;
          }
        }

        final preferred = nvidia ??
            (adapters.isNotEmpty ? adapters.first : 'Direct3D 11 Default');

        return GpuEnvironmentInfo(
          allAdapters: adapters,
          preferredAdapter: preferred,
          hasNvidiaDiscrete: nvidia != null,
        );
      }
    } catch (_) {}

    return const GpuEnvironmentInfo(
      allAdapters: [],
      preferredAdapter: 'Direct3D 11 Auto',
      hasNvidiaDiscrete: false,
    );
  }
}
