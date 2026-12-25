import 'dart:async';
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

/// 全局统一代理感知 HTTP 客户端（V4.1.1 加固）：
/// - 显式短空闲超时 (`idleTimeout: 10s`) + 短建连超时 (`connectionTimeout: 8s`) + 受控并发 (`maxConnectionsPerHost: 6`)，
///   杜绝复用已被本地代理（Clash/v2ray）或远端 CDN 关闭的半开僵死 Socket。
/// - 系统代理存活探测：自动校验本机系统代理端口是否真正在监听，防止代理软件关闭后注册表残留导致全盘死连，自动降级直连。
/// - 幂等请求（GET / Bangumi 搜索 POST）内置断连/握手异常自动重置连接池 + 独立新连接重试 1 次 + 直连兜底。
/// - 严格保证本地环回地址 (`127.0.0.1` / `localhost` / `::1`) 始终 `DIRECT` 直连。
class ProxyHttpClient {
  static String? _cachedSystemProxy;
  static NetworkProxyConfig _activeConfig = const NetworkProxyConfig();
  static DateTime? _lastSystemProxyCheckAt;
  static Future<void>? _refreshInFlight;
  static http.Client? _sharedPooledClient;
  static int _poolResetCount = 0;

  static const Duration _systemProxyCacheTtl = Duration(seconds: 15);
  static const Duration defaultConnectionTimeout = Duration(seconds: 8);
  static const Duration defaultIdleTimeout = Duration(seconds: 10);

  static NetworkProxyConfig get activeConfig => _activeConfig;
  static String? get detectedSystemProxy => _cachedSystemProxy;
  static int get poolResetCount => _poolResetCount;

  /// 全局连接池复用的短空闲 Keep-Alive HTTP 客户端
  static http.Client get sharedClient {
    return _sharedPooledClient ??= _buildPooledClient();
  }

  static http.Client _buildPooledClient() {
    final raw = createDartHttpClient(
      connectionTimeout: defaultConnectionTimeout,
    )
      ..idleTimeout = defaultIdleTimeout
      ..maxConnectionsPerHost = 6;
    return IOClient(raw);
  }

  /// 主动重置共享连接池（驱逐所有潜在半开/僵死空闲 Socket，不中断正在读取的流）
  static void resetSharedClient() {
    final old = _sharedPooledClient;
    _sharedPooledClient = null;
    _poolResetCount++;
    if (old != null) {
      Future<void>.delayed(const Duration(seconds: 6), () {
        try {
          old.close();
        } catch (_) {}
      });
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
      resetSharedClient();
    }
  }

  /// 刷新 Windows 系统代理（内置 15s TTL 与并发合并，避免重复拉起多个 reg.exe 子进程）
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
          resetSharedClient();
        }
      } finally {
        _refreshInFlight = null;
      }
    }());
  }

  /// 获取当前生效的外网代理 URL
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

  /// 幂等 GET 请求：断连 / TLS 握手失败 / 半开超时自动重置连接池并用全新连接重试 1 次（系统代理异常时自动直连兜底）
  static Future<http.Response> getWithRetry(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 11),
    bool allowBadCertificates = false,
    bool isolatedClient = false,
  }) async {
    return _sendIdempotentWithRetry(
      uri: uri,
      timeout: timeout,
      allowBadCertificates: allowBadCertificates,
      isolatedClient: isolatedClient,
      execute: (client) => client.get(uri, headers: headers),
    );
  }

  /// 幂等只读查询 POST 请求（如 Bangumi `/v0/search/subjects`）：断连/半开自动重置连接池并重试 1 次
  static Future<http.Response> postWithRetry(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    Duration timeout = const Duration(seconds: 14),
    bool allowBadCertificates = false,
    bool isolatedClient = false,
  }) async {
    return _sendIdempotentWithRetry(
      uri: uri,
      timeout: timeout,
      allowBadCertificates: allowBadCertificates,
      isolatedClient: isolatedClient,
      execute: (client) => client.post(uri, headers: headers, body: body),
    );
  }

  static Future<http.Response> _sendIdempotentWithRetry({
    required Uri uri,
    required Duration timeout,
    required bool allowBadCertificates,
    required bool isolatedClient,
    required Future<http.Response> Function(http.Client client) execute,
  }) async {
    // 第一次尝试：普通请求优先走共享短空闲连接池；需要证书宽松或源隔离（如各 BT 站）时走独立短连接
    if (!isolatedClient && !allowBadCertificates) {
      try {
        return await execute(sharedClient).timeout(timeout);
      } catch (e) {
        if (!_isRecoverableTransportError(e)) rethrow;
        resetSharedClient();
      }
    } else {
      final firstClient = createClient(
        connectionTimeout: defaultConnectionTimeout,
        allowBadCertificates: allowBadCertificates,
      );
      try {
        return await execute(firstClient).timeout(timeout);
      } catch (e) {
        if (!_isRecoverableTransportError(e)) rethrow;
      } finally {
        firstClient.close();
      }
    }

    // 第二次尝试（重试 1 次）：若处于 system 代理模式且本机代理端口已不可达，自动降级为 DIRECT 直连兜底
    bool forceDirectRetry = false;
    if (_activeConfig.mode == 'system' &&
        _cachedSystemProxy != null &&
        _cachedSystemProxy!.isNotEmpty) {
      final alive = await _isProxyEndpointReachable(_cachedSystemProxy!);
      if (!alive) {
        _cachedSystemProxy = null;
        resetSharedClient();
        forceDirectRetry = true;
      }
    }

    final retryClient = createClient(
      connectionTimeout: defaultConnectionTimeout,
      allowBadCertificates: allowBadCertificates,
      forceDirect: forceDirectRetry,
    );
    try {
      return await execute(retryClient).timeout(timeout);
    } finally {
      retryClient.close();
    }
  }

  static bool _isRecoverableTransportError(Object error) {
    return error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is TlsException ||
        error is http.ClientException ||
        error is TimeoutException;
  }

  /// 快速探测本地系统代理端口是否真正在监听（避免代理软件退出后注册表未复位导致所有请求卡死）
  static Future<bool> _isProxyEndpointReachable(String hostPort) async {
    final parts = hostPort.split(':');
    if (parts.length != 2) return false;
    final host = parts[0].trim();
    final port = int.tryParse(parts[1].trim());
    if (host.isEmpty || port == null || port <= 0 || port > 65535) {
      return false;
    }
    Socket? sock;
    try {
      sock = await Socket.connect(
        host,
        port,
        timeout: const Duration(milliseconds: 400),
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        sock?.destroy();
      } catch (_) {}
    }
  }

  static Future<String?> detectWindowsSystemProxy() async {
    final envProxy = Platform.environment['HTTPS_PROXY'] ??
        Platform.environment['HTTP_PROXY'] ??
        Platform.environment['https_proxy'] ??
        Platform.environment['http_proxy'];
    if (envProxy != null && envProxy.trim().isNotEmpty) {
      final normalized = _normalizeHostPort(envProxy.trim());
      if (normalized != null && await _isProxyEndpointReachable(normalized)) {
        return normalized;
      }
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
      final hostPort = _normalizeHostPort(serverMatch.group(1)!.trim());
      if (hostPort == null) return null;

      // 若系统代理指向本机环回但端口未监听（代理软件已关闭），自动降级为 null (DIRECT)
      final lower = hostPort.toLowerCase();
      if (lower.startsWith('127.0.0.1:') || lower.startsWith('localhost:')) {
        final reachable = await _isProxyEndpointReachable(hostPort);
        if (!reachable) return null;
      }
      return hostPort;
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

  /// 判断 URI 是否指向本机环回地址（127.0.0.1 / localhost / ::1）
  static bool isLoopbackUri(Uri uri) {
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' ||
        host == 'localhost' ||
        host == '::1' ||
        host == '[::1]';
  }

  /// 判断字符串地址是否为本机环回 URL（如 TorrServer 127.0.0.1 视频流）
  static bool isLoopbackUrlString(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !uri.hasScheme) return false;
    return isLoopbackUri(uri);
  }

  static String resolveProxyDirectiveForUri(Uri uri) {
    // 本地环回 (TorrServer 127.0.0.1 / localhost) 始终强制直连，绝不经过系统代理或自定义代理
    if (isLoopbackUri(uri)) {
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

  /// 专为本机环回服务（TorrServer 127.0.0.1）打造的绝对直连客户端，彻底隔离外网代理池与系统代理
  static http.Client createLoopbackDirectClient({
    Duration connectionTimeout = const Duration(seconds: 6),
  }) {
    final client = HttpClient()
      ..connectionTimeout = connectionTimeout
      ..idleTimeout = const Duration(seconds: 8)
      ..maxConnectionsPerHost = 8
      ..findProxy = ((_) => 'DIRECT');
    return IOClient(client);
  }

  static HttpClient createDartHttpClient({
    Duration connectionTimeout = defaultConnectionTimeout,
    bool allowBadCertificates = false,
    bool forceDirect = false,
  }) {
    final client = HttpClient()
      ..connectionTimeout = connectionTimeout
      ..idleTimeout = defaultIdleTimeout
      ..maxConnectionsPerHost = 6
      ..findProxy =
          forceDirect ? ((_) => 'DIRECT') : resolveProxyDirectiveForUri;
    if (allowBadCertificates) {
      client.badCertificateCallback =
          (X509Certificate cert, String host, int port) => true;
    }
    return client;
  }

  static http.Client createClient({
    Duration connectionTimeout = defaultConnectionTimeout,
    bool allowBadCertificates = false,
    bool forceDirect = false,
  }) {
    return IOClient(
      createDartHttpClient(
        connectionTimeout: connectionTimeout,
        allowBadCertificates: allowBadCertificates,
        forceDirect: forceDirect,
      ),
    );
  }
}

class _RhodesHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = ProxyHttpClient.resolveProxyDirectiveForUri;
    client.connectionTimeout = ProxyHttpClient.defaultConnectionTimeout;
    client.idleTimeout = ProxyHttpClient.defaultIdleTimeout;
    return client;
  }
}
