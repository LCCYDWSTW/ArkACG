import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// 代理配置模式：system（默认自动读取 Windows 系统代理） | custom（自定义如 http://127.0.0.1:7890） | direct（直连）
class NetworkProxyConfig {
  final String mode; // 'system' | 'custom' | 'direct'
  final String customProxyUrl;

  const NetworkProxyConfig({
    this.mode = 'system',
    this.customProxyUrl = 'http://127.0.0.1:7890',
  });
}

/// 全局统一代理感知 HTTP 客户端：
/// - 默认自动读取 Windows 注册表 Internet Settings (ProxyEnable + ProxyServer) 与环境变量
/// - 支持随时重新探测系统代理，避免用户开启代理软件后忘记手动填端口导致超时
/// - 严格保证本地环回地址 (127.0.0.1 / localhost / ::1) 始终 DIRECT 直连，确保本机 TorrServer 零延迟
class ProxyHttpClient {
  static String? _cachedSystemProxy;
  static NetworkProxyConfig _activeConfig = const NetworkProxyConfig();
  static DateTime? _lastSystemProxyCheckAt;
  static Future<void>? _refreshInFlight;
  static http.Client? _sharedPooledClient;

  static const Duration _systemProxyCacheTtl = Duration(seconds: 15);

  static NetworkProxyConfig get activeConfig => _activeConfig;
  static String? get detectedSystemProxy => _cachedSystemProxy;

  /// 全局连接池复用的 Keep-Alive HTTP 客户端（代理配置变更时自动平滑重建，避免每次请求重复握手）
  static http.Client get sharedClient {
    return _sharedPooledClient ??= _buildPooledClient();
  }

  static http.Client _buildPooledClient() {
    final raw = createDartHttpClient(
      connectionTimeout: const Duration(seconds: 12),
    )
      ..idleTimeout = const Duration(seconds: 25)
      ..maxConnectionsPerHost = 8;
    return IOClient(raw);
  }

  static void _resetSharedClient() {
    final old = _sharedPooledClient;
    _sharedPooledClient = null;
    if (old != null) {
      // 延迟释放旧连接池，避免正在传输的并发流被中断
      Future<void>.delayed(const Duration(seconds: 10), old.close);
    }
  }

  static Future<void> applyConfig(NetworkProxyConfig config) async {
    final changed = config.mode != _activeConfig.mode ||
        config.customProxyUrl != _activeConfig.customProxyUrl;
    _activeConfig = config;
    if (config.mode == 'system') {
      _cachedSystemProxy = await detectWindowsSystemProxy();
      _lastSystemProxyCheckAt = DateTime.now();
    }
    HttpOverrides.global = _RhodesHttpOverrides();
    if (changed) {
      _resetSharedClient();
    }
  }

  /// 刷新 Windows 系统代理（内置 15s TTL 与并发合并，避免并发请求重复拉起多个 reg.exe 子进程）
  static Future<void> refreshSystemProxyIfNeeded({bool force = false}) async {
    if (_activeConfig.mode != 'system') return;
    final now = DateTime.now();
    if (!force &&
        _lastSystemProxyCheckAt != null &&
        now.difference(_lastSystemProxyCheckAt!) < _systemProxyCacheTtl) {
      return;
    }
    await (_refreshInFlight ??= () async {
      try {
        final next = await detectWindowsSystemProxy();
        final proxyChanged = next != _cachedSystemProxy;
        _cachedSystemProxy = next;
        _lastSystemProxyCheckAt = DateTime.now();
        if (proxyChanged) {
          _resetSharedClient();
        }
      } finally {
        _refreshInFlight = null;
      }
    }());
  }

  /// 获取当前生效的外网代理 URL（用于需要传给子进程如 TorrServer tracker 代理的场景）
  static String? get effectiveExternalProxyUrl {
    if (_activeConfig.mode == 'direct') return null;
    if (_activeConfig.mode == 'custom') {
      final hp = _normalizeHostPort(_activeConfig.customProxyUrl);
      return hp != null ? 'http://$hp' : null;
    }
    if (_cachedSystemProxy != null && _cachedSystemProxy!.isNotEmpty) {
      return 'http://$_cachedSystemProxy';
    }
    return null;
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
          RegExp(r'ProxyEnable\s+REG_DWORD\s+0x([0-9a-fA-F]+)')
              .firstMatch(out);
      final enabled = enabledMatch != null &&
          int.tryParse(enabledMatch.group(1)!, radix: 16) == 1;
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
    if (s.contains('=')) {
      final parts = s.split(';');
      final httpsPart =
          parts.where((e) => e.toLowerCase().startsWith('https=')).firstOrNull;
      final httpPart =
          parts.where((e) => e.toLowerCase().startsWith('http=')).firstOrNull;
      s = (httpsPart ?? httpPart ?? parts.first).split('=').last.trim();
    }
    s = s.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    s = s.replaceFirst(RegExp(r'/.*$'), '');
    return s.isEmpty ? null : s;
  }

  static String resolveProxyDirectiveForUri(Uri uri) {
    final host = uri.host.toLowerCase();
    // 本地环回 (TorrServer 127.0.0.1) 始终强制直连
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
    if (_cachedSystemProxy != null && _cachedSystemProxy!.isNotEmpty) {
      return 'PROXY $_cachedSystemProxy; DIRECT';
    }
    return 'DIRECT';
  }

  static HttpClient createDartHttpClient({
    Duration connectionTimeout = const Duration(seconds: 12),
    bool allowBadCertificates = false,
  }) {
    final client = HttpClient()
      ..connectionTimeout = connectionTimeout
      ..findProxy = resolveProxyDirectiveForUri;
    if (allowBadCertificates) {
      client.badCertificateCallback = (X509Certificate cert, String host, int port) => true;
    }
    return client;
  }

  static http.Client createClient({
    Duration connectionTimeout = const Duration(seconds: 12),
    bool allowBadCertificates = false,
  }) {
    return IOClient(
      createDartHttpClient(
        connectionTimeout: connectionTimeout,
        allowBadCertificates: allowBadCertificates,
      ),
    );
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
