import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// V4.3.2 持久化网络模式（4 档）：
/// - `smart`: 智能分流（默认）— 本地环回、Bangumi、在线播放站、mikanime.tv 强制直连；仅海外 BT 索引站按需走代理
/// - `direct`: 纯直连 — 全站强制直连，不依赖任何代理/VPS
/// - `system`: 跟随系统代理 — 除本地环回外优先跟随系统代理，支持死代理自动降级直连
/// - `custom`: 自定义 HTTP 代理 — 除本地环回外走自定义代理，支持死代理自动降级直连
class NetworkProxyConfig {
  static const String modeSmart = 'smart';
  static const String modeDirect = 'direct';
  static const String modeSystem = 'system';
  static const String modeCustom = 'custom';

  final String mode; // 'smart' | 'direct' | 'system' | 'custom'
  final String customProxyUrl;

  const NetworkProxyConfig({
    this.mode = modeSmart,
    this.customProxyUrl = 'http://127.0.0.1:7890',
  });

  static String normalizeMode(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case modeDirect:
        return modeDirect;
      case modeSystem:
        return modeSystem;
      case modeCustom:
        return modeCustom;
      case modeSmart:
      default:
        return modeSmart;
    }
  }

  static String labelForMode(String mode) {
    switch (normalizeMode(mode)) {
      case modeDirect:
        return '纯直连';
      case modeSystem:
        return '跟随系统代理';
      case modeCustom:
        return '自定义代理';
      case modeSmart:
      default:
        return '智能分流（默认）';
    }
  }
}

/// 全局统一代理感知与智能分流 HTTP 客户端（V4.3.2 网络解耦版）：
/// - 默认「智能分流直连」：127.0.0.1 / localhost、Bangumi (`*.bgm.tv`)、所有在线播放站点及蜜柑直连镜像
///   (`mikanime.tv`) 默认直连，绝不被失效 VPS / 死代理拖死；仅对纯海外索引站 (`nyaa.si` / `share.dmhy.org` /
///   `mikanani.me`) 按需尝试系统代理或自定义代理。
/// - 死代理自动降级兜底：经代理出现连接超时、握手失败或拒绝连接时，对支持直连的域名自动无缝降级直连重试 1 次，
///   并通过 [onFallbackNotice] 发出轻量提示（如「代理暂不可用，已自动直连」）。
/// - 精简连接池防挂死：`connectionTimeout: 5s`、`idleTimeout: 5s`、`maxConnectionsPerHost: 4`，
///   遇到 Socket/Handshake/Timeout 异常立即重置连接池。
class ProxyHttpClient {
  static String? _cachedSystemProxy;
  static String? _reachableCustomProxy;
  static NetworkProxyConfig _activeConfig = const NetworkProxyConfig();
  static DateTime? _lastSystemProxyCheckAt;
  static Future<void>? _refreshInFlight;
  static http.Client? _sharedPooledClient;
  static int _poolResetCount = 0;

  static String? _lastFallbackNotice;
  static DateTime? _lastFallbackNoticeAt;
  static void Function(String notice)? onFallbackNotice;

  /// 测试钩子：允许单测注入虚拟客户端验证死代理自动降级直连逻辑
  static http.Client Function({
    required bool forceDirect,
    required bool allowBadCertificates,
  })? debugClientFactoryOverride;

  static const Duration _systemProxyCacheTtl = Duration(seconds: 15);
  static const Duration defaultConnectionTimeout = Duration(seconds: 5);
  static const Duration defaultIdleTimeout = Duration(seconds: 5);
  static const int defaultMaxConnectionsPerHost = 4;

  /// 智能分流模式下按需走代理的纯海外索引站域名（其余 Bangumi / 在线站 / mikanime.tv 均强制直连）
  static const List<String> _proxyOnDemandHosts = [
    'nyaa.si',
    'dmhy.org',
    'mikanani.me',
  ];

  /// 明确支持国内/本地直连的核心域名
  static const List<String> _explicitDirectHosts = [
    'bgm.tv',
    'chii.in',
    'bangumi.tv',
    'mikanime.tv',
  ];

  static NetworkProxyConfig get activeConfig => _activeConfig;
  static String? get detectedSystemProxy => _cachedSystemProxy;
  static String? get reachableCustomProxy => _reachableCustomProxy;
  static int get poolResetCount => _poolResetCount;
  static String? get lastFallbackNotice => _lastFallbackNotice;

  static void clearFallbackNotice() {
    _lastFallbackNotice = null;
    _lastFallbackNoticeAt = null;
  }

  static void _emitFallbackNotice(String message) {
    _lastFallbackNotice = message;
    final now = DateTime.now();
    if (_lastFallbackNoticeAt != null &&
        now.difference(_lastFallbackNoticeAt!) < const Duration(seconds: 20)) {
      return;
    }
    _lastFallbackNoticeAt = now;
    onFallbackNotice?.call(message);
  }

  /// 全局连接池复用的短空闲 Keep-Alive HTTP 客户端
  static http.Client get sharedClient {
    return _sharedPooledClient ??= _buildPooledClient();
  }

  static http.Client _buildPooledClient() {
    final raw = createDartHttpClient(
      connectionTimeout: defaultConnectionTimeout,
    )
      ..idleTimeout = defaultIdleTimeout
      ..maxConnectionsPerHost = defaultMaxConnectionsPerHost;
    return IOClient(raw);
  }

  /// 主动重置共享连接池（驱逐所有潜在半开/僵死空闲 Socket，不中断正在读取的流）
  static void resetSharedClient() {
    final old = _sharedPooledClient;
    _sharedPooledClient = null;
    _poolResetCount++;
    if (old != null) {
      Future<void>.delayed(const Duration(seconds: 4), () {
        try {
          old.close();
        } catch (_) {}
      });
    }
  }

  static Future<void> applyConfig(NetworkProxyConfig config) async {
    final normalized = NetworkProxyConfig(
      mode: NetworkProxyConfig.normalizeMode(config.mode),
      customProxyUrl: config.customProxyUrl,
    );
    final changed = normalized.mode != _activeConfig.mode ||
        normalized.customProxyUrl != _activeConfig.customProxyUrl;
    _activeConfig = normalized;

    if (normalized.mode == NetworkProxyConfig.modeSmart ||
        normalized.mode == NetworkProxyConfig.modeSystem) {
      _cachedSystemProxy = await detectWindowsSystemProxy();
      _reachableCustomProxy =
          normalized.mode == NetworkProxyConfig.modeSmart &&
                  _cachedSystemProxy == null
              ? await _probeReachableCustomProxy(normalized.customProxyUrl)
              : null;
      _lastSystemProxyCheckAt = DateTime.now();
    } else if (normalized.mode == NetworkProxyConfig.modeDirect) {
      _cachedSystemProxy = null;
      _reachableCustomProxy = null;
    }

    HttpOverrides.global = _RhodesHttpOverrides();
    if (changed) {
      resetSharedClient();
    }
  }

  static Future<String?> _probeReachableCustomProxy(String rawUrl) async {
    final hp = _normalizeHostPort(rawUrl);
    if (hp == null) return null;
    final ok = await _isProxyEndpointReachable(hp);
    return ok ? hp : null;
  }

  /// 刷新 Windows 系统代理（内置 15s TTL 与并发合并，避免重复拉起多个 reg.exe 子进程）
  static Future<void> refreshSystemProxyIfNeeded({bool force = false}) async {
    final mode = _activeConfig.mode;
    if (mode != NetworkProxyConfig.modeSmart &&
        mode != NetworkProxyConfig.modeSystem) {
      return;
    }
    final now = DateTime.now();
    if (!force &&
        _lastSystemProxyCheckAt != null &&
        now.difference(_lastSystemProxyCheckAt!) < _systemProxyCacheTtl) {
      return;
    }
    await (_refreshInFlight ??= () async {
      try {
        final next = await detectWindowsSystemProxy();
        final nextCustom = mode == NetworkProxyConfig.modeSmart && next == null
            ? await _probeReachableCustomProxy(_activeConfig.customProxyUrl)
            : null;
        final proxyChanged =
            next != _cachedSystemProxy || nextCustom != _reachableCustomProxy;
        _cachedSystemProxy = next;
        _reachableCustomProxy = nextCustom;
        _lastSystemProxyCheckAt = DateTime.now();
        if (proxyChanged) {
          resetSharedClient();
        }
      } catch (_) {
        // 系统代理探测异常时安全降级直连，绝不阻断业务请求
        _cachedSystemProxy = null;
        _reachableCustomProxy = null;
      } finally {
        _refreshInFlight = null;
      }
    }());
  }

  /// 获取当前生效的外网代理 URL（用于外部组件查询）
  static String? get effectiveExternalProxyUrl {
    final hp = _resolveCandidateProxyHostPort(_activeConfig);
    return hp != null ? 'http://$hp' : null;
  }

  /// 可读网络模式摘要（用于报错卡片与状态展示）
  static String describeNetworkMode() {
    final mode = NetworkProxyConfig.normalizeMode(_activeConfig.mode);
    switch (mode) {
      case NetworkProxyConfig.modeDirect:
        return '纯直连';
      case NetworkProxyConfig.modeCustom:
        final hp = _normalizeHostPort(_activeConfig.customProxyUrl);
        return hp != null ? '自定义代理 ($hp)' : '自定义代理（未配置·直连）';
      case NetworkProxyConfig.modeSystem:
        final sp = _cachedSystemProxy;
        return (sp != null && sp.isNotEmpty)
            ? '跟随系统代理 ($sp)'
            : '跟随系统代理（未检测到·直连）';
      case NetworkProxyConfig.modeSmart:
      default:
        final hp = _cachedSystemProxy ?? _reachableCustomProxy;
        return (hp != null && hp.isNotEmpty)
            ? '智能分流（常规直连 · 海外索引走 $hp）'
            : '智能分流（常规直连 · 未检测到代理）';
    }
  }

  /// 简洁清晰的错误原因摘要（面向 UI 显性报错）
  static String formatErrorSummary(Object error) {
    if (error is HttpException) {
      return error.message;
    }
    if (error is TimeoutException) {
      return '请求超时（服务器无响应或代理不可达）';
    }
    if (error is HandshakeException || error is TlsException) {
      return 'TLS/SSL 握手失败（可能被代理拦截或证书异常）';
    }
    if (error is SocketException) {
      final msg = error.message.trim();
      return msg.isNotEmpty ? '网络连接失败：$msg' : '网络连接失败（DNS/端口不可达）';
    }
    if (error is http.ClientException) {
      return '网络传输中断：${error.message}';
    }
    final raw = error.toString().replaceFirst('Exception: ', '').trim();
    return raw.length > 120 ? '${raw.substring(0, 120)}...' : raw;
  }

  static bool _matchesDomain(String host, String domain) {
    final h = host.toLowerCase();
    final d = domain.toLowerCase();
    return h == d || h.endsWith('.$d');
  }

  /// 是否为智能分流中按需走代理的纯海外索引站（`nyaa.si` / `share.dmhy.org` / `mikanani.me`）
  static bool isProxyOnDemandHost(String host) {
    if (host.trim().isEmpty) return false;
    return _proxyOnDemandHosts.any((d) => _matchesDomain(host, d));
  }

  /// 是否支持在代理失效时自动降级直连（Bangumi / mikanime.tv / 所有在线播放站均支持）
  static bool supportsDirectFallback(Uri uri) {
    if (isLoopbackUri(uri)) return true;
    final host = uri.host.toLowerCase();
    if (_explicitDirectHosts.any((d) => _matchesDomain(host, d))) return true;
    return !isProxyOnDemandHost(host);
  }

  /// 智能分流核心路由判断：返回该 URI 在给定模式下是否应尝试走代理
  static bool shouldUseProxyForUri(
    Uri uri, {
    String? mode,
  }) {
    if (isLoopbackUri(uri)) return false;
    final m = NetworkProxyConfig.normalizeMode(mode ?? _activeConfig.mode);
    switch (m) {
      case NetworkProxyConfig.modeDirect:
        return false;
      case NetworkProxyConfig.modeSystem:
      case NetworkProxyConfig.modeCustom:
        return true;
      case NetworkProxyConfig.modeSmart:
      default:
        // 智能分流：仅纯海外索引站（nyaa.si / share.dmhy.org / mikanani.me）尝试走代理，
        // Bangumi / 在线站 / mikanime.tv 等一律直连
        return isProxyOnDemandHost(uri.host);
    }
  }

  static String? _resolveCandidateProxyHostPort(
    NetworkProxyConfig config, {
    String? systemProxyOverride,
  }) {
    final mode = NetworkProxyConfig.normalizeMode(config.mode);
    if (mode == NetworkProxyConfig.modeDirect) return null;
    if (mode == NetworkProxyConfig.modeCustom) {
      return _normalizeHostPort(config.customProxyUrl);
    }
    final sys = systemProxyOverride ?? _cachedSystemProxy;
    if (sys != null && sys.isNotEmpty) return sys;
    if (mode == NetworkProxyConfig.modeSmart &&
        _reachableCustomProxy != null &&
        _reachableCustomProxy!.isNotEmpty) {
      return _reachableCustomProxy;
    }
    return null;
  }

  /// 幂等 GET 请求：
  /// - 捕获 Socket/Handshake/Timeout 立即重置失效连接池；
  /// - 若走代理失败且目标域名支持直连（如 Bangumi / 在线站 / mikanime.tv），自动无缝降级直连重试 1 次并提示。
  static Future<http.Response> getWithRetry(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 9),
    bool allowBadCertificates = false,
    bool isolatedClient = false,
    bool forceDirect = false,
    int maxRetries = 1,
  }) async {
    return _sendIdempotentWithRetry(
      uri: uri,
      timeout: timeout,
      allowBadCertificates: allowBadCertificates,
      isolatedClient: isolatedClient,
      forceDirect: forceDirect,
      maxRetries: maxRetries,
      execute: (client) => client.get(uri, headers: headers),
    );
  }

  /// 幂等只读查询 POST 请求（如 Bangumi `/v0/search/subjects`）：支持死代理自动直连降级与连接池重置重试
  static Future<http.Response> postWithRetry(
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    Duration timeout = const Duration(seconds: 10),
    bool allowBadCertificates = false,
    bool isolatedClient = false,
    bool forceDirect = false,
    int maxRetries = 1,
  }) async {
    return _sendIdempotentWithRetry(
      uri: uri,
      timeout: timeout,
      allowBadCertificates: allowBadCertificates,
      isolatedClient: isolatedClient,
      forceDirect: forceDirect,
      maxRetries: maxRetries,
      execute: (client) => client.post(uri, headers: headers, body: body),
    );
  }

  static http.Client _createManagedClient({
    required bool allowBadCertificates,
    required bool forceDirect,
  }) {
    final override = debugClientFactoryOverride;
    if (override != null) {
      return override(
        forceDirect: forceDirect,
        allowBadCertificates: allowBadCertificates,
      );
    }
    return createClient(
      connectionTimeout: defaultConnectionTimeout,
      allowBadCertificates: allowBadCertificates,
      forceDirect: forceDirect,
    );
  }

  static Future<http.Response> _sendIdempotentWithRetry({
    required Uri uri,
    required Duration timeout,
    required bool allowBadCertificates,
    required bool isolatedClient,
    required bool forceDirect,
    required int maxRetries,
    required Future<http.Response> Function(http.Client client) execute,
  }) async {
    final usedProxyInitially = !forceDirect &&
        resolveProxyDirectiveForUri(uri) != 'DIRECT';

    // 第一次尝试
    if (!isolatedClient &&
        !allowBadCertificates &&
        !forceDirect &&
        debugClientFactoryOverride == null) {
      try {
        return await execute(sharedClient).timeout(timeout);
      } catch (e) {
        if (!_isRecoverableTransportError(e)) rethrow;
        resetSharedClient();
        if (maxRetries <= 0 && !(usedProxyInitially && supportsDirectFallback(uri))) {
          rethrow;
        }
      }
    } else {
      final firstClient = _createManagedClient(
        allowBadCertificates: allowBadCertificates,
        forceDirect: forceDirect,
      );
      try {
        return await execute(firstClient).timeout(timeout);
      } catch (e) {
        if (!_isRecoverableTransportError(e)) rethrow;
        resetSharedClient();
        if (maxRetries <= 0 && !(usedProxyInitially && supportsDirectFallback(uri))) {
          rethrow;
        }
      } finally {
        firstClient.close();
      }
    }

    // 第二次尝试：若首次经代理失败且域名支持直连，无缝降级为强制直连并给出轻量提示
    final shouldFallbackDirect =
        forceDirect || (usedProxyInitially && supportsDirectFallback(uri));

    final retryClient = _createManagedClient(
      allowBadCertificates: allowBadCertificates,
      forceDirect: shouldFallbackDirect,
    );
    try {
      final resp = await execute(retryClient).timeout(timeout);
      if (usedProxyInitially && shouldFallbackDirect && !forceDirect) {
        _emitFallbackNotice('代理暂不可用，已自动直连');
      }
      return resp;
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

  /// 快速探测本地系统代理端口是否真正在监听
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
        timeout: const Duration(milliseconds: 350),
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
    try {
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
      final result = await Process.run(
        'reg',
        [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        ],
      ).timeout(const Duration(milliseconds: 1500));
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

  static String resolveProxyDirectiveForUri(
    Uri uri, {
    NetworkProxyConfig? configOverride,
    String? systemProxyOverride,
  }) {
    final cfg = configOverride ?? _activeConfig;
    // 1. 本地环回 (TorrServer 127.0.0.1 / localhost) 与无需代理域名始终强制 DIRECT
    if (!shouldUseProxyForUri(uri, mode: cfg.mode)) {
      return 'DIRECT';
    }
    // 2. 命中需要代理的域名，按模式提取可用代理地址
    final hp = _resolveCandidateProxyHostPort(
      cfg,
      systemProxyOverride: systemProxyOverride,
    );
    if (hp != null && hp.isNotEmpty) {
      return 'PROXY $hp; DIRECT';
    }
    return 'DIRECT';
  }

  /// 专为本机环回服务（TorrServer 127.0.0.1）打造的绝对直连客户端，彻底隔离外网代理池与系统代理
  static http.Client createLoopbackDirectClient({
    Duration connectionTimeout = const Duration(seconds: 5),
  }) {
    final client = HttpClient()
      ..connectionTimeout = connectionTimeout
      ..idleTimeout = const Duration(seconds: 6)
      ..maxConnectionsPerHost = 6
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
      ..maxConnectionsPerHost = defaultMaxConnectionsPerHost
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
