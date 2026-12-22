import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// 代理配置模式：direct（直连） | system（自动读取 Windows 系统代理） | custom（自定义如 http://127.0.0.1:7890）
class NetworkProxyConfig {
  final String mode; // 'system' | 'custom' | 'direct'
  final String customProxyUrl;

  const NetworkProxyConfig({
    this.mode = 'system',
    this.customProxyUrl = 'http://127.0.0.1:7890',
  });
}

/// 全局统一代理感知 HTTP 客户端：
/// - 支持自动读取 Windows 注册表系统代理 & 环境变量
/// - 支持用户自定义本机代理（如 http://127.0.0.1:7890）
/// - 保证本地环回地址 (127.0.0.1 / localhost) 始终直连，绝不绕代理（确保本机 TorrServer 零延迟）
class ProxyHttpClient {
  static String? _cachedSystemProxy;
  static NetworkProxyConfig _activeConfig = const NetworkProxyConfig();

  static NetworkProxyConfig get activeConfig => _activeConfig;
  static String? get detectedSystemProxy => _cachedSystemProxy;

  static Future<void> applyConfig(NetworkProxyConfig config) async {
    _activeConfig = config;
    if (config.mode == 'system') {
      _cachedSystemProxy = await detectWindowsSystemProxy();
    }
    HttpOverrides.global = _RhodesHttpOverrides();
  }

  static Future<String?> detectWindowsSystemProxy() async {
    final envProxy = Platform.environment['HTTPS_PROXY'] ??
        Platform.environment['HTTP_PROXY'] ??
        Platform.environment['https_proxy'] ??
        Platform.environment['http_proxy'];
    if (envProxy != null && envProxy.trim().isNotEmpty) {
      return _normalizeHostPort(envProxy.trim());
    }

    if (!Platform.isWindows) return null;
    try {
      final result = await Process.run(
        'reg',
        [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        ],
      ).timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) return null;
      final out = result.stdout.toString();
      final enabledMatch =
          RegExp(r'ProxyEnable\s+REG_DWORD\s+0x([0-9a-fA-F]+)').firstMatch(out);
      final enabled =
          enabledMatch != null && int.tryParse(enabledMatch.group(1)!, radix: 16) == 1;
      if (!enabled) return null;

      final serverMatch =
          RegExp(r'ProxyServer\s+REG_SZ\s+([^\r\n]+)').firstMatch(out);
      if (serverMatch == null) return null;
      return _normalizeHostPort(serverMatch.group(1)!.trim());
    } catch (_) {
      return null;
    }
  }

  static String? _normalizeHostPort(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    // 处理形如 "http=127.0.0.1:7890;https=127.0.0.1:7890" 的 Windows 复合代理串
    if (s.contains('=')) {
      final parts = s.split(';');
      final httpsPart = parts.where((e) => e.toLowerCase().startsWith('https=')).firstOrNull;
      final httpPart = parts.where((e) => e.toLowerCase().startsWith('http=')).firstOrNull;
      s = (httpsPart ?? httpPart ?? parts.first).split('=').last.trim();
    }
    s = s.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    s = s.replaceFirst(RegExp(r'/.*$'), '');
    return s.isEmpty ? null : s;
  }

  static String resolveProxyDirectiveForUri(Uri uri) {
    final host = uri.host.toLowerCase();
    // 127.0.0.1 / localhost（例如本机 TorrServer）强制直连，绝不走代理
    if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
      return 'DIRECT';
    }
    if (_activeConfig.mode == 'direct') {
      return 'DIRECT';
    }
    if (_activeConfig.mode == 'custom') {
      final hp = _normalizeHostPort(_activeConfig.customProxyUrl);
      if (hp != null) return 'PROXY $hp; DIRECT';
      return 'DIRECT';
    }
    // system 模式
    if (_cachedSystemProxy != null && _cachedSystemProxy!.isNotEmpty) {
      return 'PROXY $_cachedSystemProxy; DIRECT';
    }
    return 'DIRECT';
  }

  static HttpClient createDartHttpClient({
    Duration connectionTimeout = const Duration(seconds: 10),
  }) {
    final client = HttpClient()
      ..connectionTimeout = connectionTimeout
      ..findProxy = resolveProxyDirectiveForUri;
    return client;
  }

  static http.Client createClient({
    Duration connectionTimeout = const Duration(seconds: 10),
  }) {
    return IOClient(createDartHttpClient(connectionTimeout: connectionTimeout));
  }
}

class _RhodesHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = ProxyHttpClient.resolveProxyDirectiveForUri;
    client.connectionTimeout = const Duration(seconds: 12);
    return client;
  }
}
