import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart' as wf;
import 'package:webview_flutter_android/webview_flutter_android.dart' as wf_android;
import 'package:webview_windows/webview_windows.dart';

import 'kazumi_engine.dart';
import 'kazumi_rule.dart';

/// 嗅探成功返回的纯净视频流与真实请求头
class SniffedStreamResult {
  final String streamUrl;
  final Map<String, String> headers;
  final String sourcePageUrl;
  final int elapsedMs;

  const SniffedStreamResult({
    required this.streamUrl,
    required this.headers,
    required this.sourcePageUrl,
    required this.elapsedMs,
  });
}

enum SniffSessionState {
  idle,
  running,
  captured,
  timedOut,
  failed,
  disposed,
}

/// 视频流 URL 与请求头过滤器（自动排除广告域名、统计追踪、图片/脚本与 TS 碎片）
class VideoStreamFilter {
  static const _adAndNoiseTokens = [
    'doubleclick.net',
    'googlesyndication',
    'google-analytics',
    'googletagmanager',
    'adservice.',
    'adsystem.',
    'adnxs.com',
    'popads.',
    'popcash.',
    'exoclick.',
    'juicyads.',
    'histats.com',
    'cnzz.com',
    'hm.baidu.com',
    '/ads/',
    '/advert/',
    'ad_video',
    'preroll',
    'banner',
    'analytics',
    'telemetry',
    'beacon',
  ];

  static const _blockedExtensions = [
    '.ts',
    '.m4s',
    '.key',
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.svg',
    '.ico',
    '.css',
    '.js',
    '.mjs',
    '.woff',
    '.woff2',
    '.ttf',
    '.json',
    '.xml',
    '.html',
    '.htm',
    '.php',
    '.vtt',
    '.srt',
    '.ass',
  ];

  static bool isAdOrNoiseUrl(String url) {
    final lower = url.toLowerCase();
    for (final token in _adAndNoiseTokens) {
      if (lower.contains(token)) return true;
    }
    return false;
  }

  /// 判断是否为干净的可直播视频流 URL（.m3u8 / .mp4 / .flv / .mkv / 常见视频 MIME 特征）
  static bool isCleanVideoStreamUrl(String rawUrl, {String? mimeType}) {
    final url = rawUrl.trim();
    if (url.isEmpty) return false;
    if (!(url.startsWith('http://') || url.startsWith('https://'))) {
      return false;
    }
    if (isAdOrNoiseUrl(url)) return false;

    final uri = Uri.tryParse(url);
    if (uri == null) return false;

    final pathLower = uri.path.toLowerCase();
    final fullLower = url.toLowerCase();

    for (final ext in _blockedExtensions) {
      if (pathLower.endsWith(ext) &&
          !fullLower.contains('.m3u8') &&
          !fullLower.contains('.mp4')) {
        return false;
      }
    }

    if (pathLower.endsWith('.m3u8') ||
        pathLower.endsWith('.mp4') ||
        pathLower.endsWith('.flv') ||
        pathLower.endsWith('.mkv') ||
        pathLower.endsWith('.webm') ||
        fullLower.contains('.m3u8?') ||
        fullLower.contains('.mp4?') ||
        fullLower.contains('playlist.m3u8') ||
        fullLower.contains('index.m3u8') ||
        fullLower.contains('master.m3u8')) {
      return true;
    }

    if (mimeType != null && mimeType.isNotEmpty) {
      final m = mimeType.toLowerCase();
      if (m.contains('mpegurl') ||
          m.contains('x-mpegurl') ||
          m.contains('video/mp4') ||
          m.contains('video/webm') ||
          m.contains('video/x-flv') ||
          m.contains('video/x-matroska')) {
        return true;
      }
    }

    if (fullLower.contains('mime=video') ||
        fullLower.contains('type=m3u8') ||
        fullLower.contains('format=m3u8')) {
      return true;
    }

    return false;
  }

  /// 尝试从播放器 iframe URL 查询参数（如 `?url=https://.../index.m3u8`）解包真实视频流
  static String? tryExtractEmbeddedStreamUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.queryParameters.isEmpty) return null;
    for (final key in const ['url', 'v', 'src', 'play', 'm3u8', 'video']) {
      final val = uri.queryParameters[key];
      if (val == null || val.isEmpty) continue;
      final decoded = Uri.decodeComponent(val);
      if (isCleanVideoStreamUrl(decoded)) return decoded;
    }
    return null;
  }

  /// 识别流类型标签 (m3u8 / mp4 / flv / mkv / webm / stream)
  static String detectStreamType(String rawUrl, {String? mimeType}) {
    final lower = rawUrl.toLowerCase();
    final m = (mimeType ?? '').toLowerCase();
    if (lower.contains('.m3u8') || m.contains('mpegurl')) return 'm3u8';
    if (lower.contains('.mp4') || m.contains('video/mp4')) return 'mp4';
    if (lower.contains('.flv') || m.contains('video/x-flv')) return 'flv';
    if (lower.contains('.mkv') || m.contains('matroska')) return 'mkv';
    if (lower.contains('.webm') || m.contains('video/webm')) return 'webm';
    return 'stream';
  }

  /// 提取传给 MPV 的干净 HTTP 请求头（Referer / User-Agent / Origin / Cookie）
  static Map<String, String> buildPlaybackHeaders({
    required String fallbackReferer,
    required String fallbackUserAgent,
    String? sniffedReferer,
    String? sniffedUserAgent,
    String? sniffedOrigin,
    String? sniffedCookie,
  }) {
    final headers = <String, String>{};

    final ua = (sniffedUserAgent != null && sniffedUserAgent.trim().isNotEmpty)
        ? sniffedUserAgent.trim()
        : fallbackUserAgent.trim();
    if (ua.isNotEmpty) headers['User-Agent'] = ua;

    final ref = (sniffedReferer != null && sniffedReferer.trim().isNotEmpty)
        ? sniffedReferer.trim()
        : fallbackReferer.trim();
    if (ref.isNotEmpty) headers['Referer'] = ref;

    if (sniffedOrigin != null &&
        sniffedOrigin.trim().isNotEmpty &&
        sniffedOrigin.trim() != 'null') {
      headers['Origin'] = sniffedOrigin.trim();
    } else if (ref.isNotEmpty) {
      final refUri = Uri.tryParse(ref);
      if (refUri != null && refUri.hasScheme && refUri.host.isNotEmpty) {
        headers['Origin'] = '${refUri.scheme}://${refUri.host}';
      }
    }

    if (sniffedCookie != null && sniffedCookie.trim().isNotEmpty) {
      headers['Cookie'] = sniffedCookie.trim();
    }

    return headers;
  }
}

/// 可单元测试的嗅探状态机：默认 25 秒超时自动销毁、附带诊断上下文、保证单次释放
class SnifferSessionController {
  SnifferSessionController({
    this.timeout = const Duration(seconds: 25),
    required this._onDisposeBackend,
    this.diagnosticsProvider,
  });

  final Duration timeout;
  final Future<void> Function() _onDisposeBackend;
  final String Function()? diagnosticsProvider;

  SniffSessionState _state = SniffSessionState.idle;
  bool _backendDisposed = false;
  Timer? _timer;
  final Completer<SniffedStreamResult> _completer = Completer();

  SniffSessionState get state => _state;
  bool get isBackendDisposed => _backendDisposed;
  Future<SniffedStreamResult> get future => _completer.future;

  void start() {
    if (_state != SniffSessionState.idle) return;
    _state = SniffSessionState.running;
    _timer = Timer(timeout, () async {
      if (_state != SniffSessionState.running) return;
      _state = SniffSessionState.timedOut;
      final diag = diagnosticsProvider?.call().trim() ?? '';
      await disposeNow();
      if (!_completer.isCompleted) {
        final suffix = diag.isNotEmpty ? '（$diag）' : '';
        _completer.completeError(
          TimeoutException(
            '该线路嗅探超时（${timeout.inSeconds}秒）$suffix，已自动销毁后台实例，请切换下一条线路',
            timeout,
          ),
        );
      }
    });
  }

  Future<void> completeWithResult(SniffedStreamResult result) async {
    if (_state != SniffSessionState.running) return;
    _state = SniffSessionState.captured;
    _timer?.cancel();
    await disposeNow();
    if (!_completer.isCompleted) {
      _completer.complete(result);
    }
  }

  Future<void> failWithError(Object error) async {
    if (_state != SniffSessionState.running) return;
    _state = SniffSessionState.failed;
    _timer?.cancel();
    await disposeNow();
    if (!_completer.isCompleted) {
      _completer.completeError(error);
    }
  }

  Future<void> disposeNow() async {
    _timer?.cancel();
    if (_backendDisposed) return;
    _backendDisposed = true;
    try {
      await _onDisposeBackend();
    } catch (_) {}
    if (_state == SniffSessionState.idle || _state == SniffSessionState.running) {
      _state = SniffSessionState.disposed;
    }
  }
}

/// 全局离屏 WebView 宿主注册器（Windows WebView2 + Android WebView 双平台统一）：
/// 仅在挂载渲染树后才会分配真实 1280x720 视口尺寸，防止网页播放器因 0x0 视口拒绝初始化。
class HiddenWebViewHostRegistry {
  static final ValueNotifier<WebviewController?> activeController =
      ValueNotifier<WebviewController?>(null);

  static final ValueNotifier<wf.WebViewController?> activeAndroidController =
      ValueNotifier<wf.WebViewController?>(null);

  static void attach(WebviewController controller) {
    activeController.value = controller;
  }

  static void detach(WebviewController controller) {
    if (identical(activeController.value, controller)) {
      activeController.value = null;
    }
  }

  static void attachAndroid(wf.WebViewController controller) {
    activeAndroidController.value = controller;
  }

  static void detachAndroid(wf.WebViewController controller) {
    if (identical(activeAndroidController.value, controller)) {
      activeAndroidController.value = null;
    }
  }
}

/// 在 `MaterialApp.builder` 中包裹一次即可为全应用提供 1280x720 离屏 WebView 渲染宿主
class HiddenWebViewOverlayHost extends StatelessWidget {
  const HiddenWebViewOverlayHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        if (Platform.isWindows)
          ValueListenableBuilder<WebviewController?>(
            valueListenable: HiddenWebViewHostRegistry.activeController,
            builder: (_, ctrl, _) {
              if (ctrl == null || !ctrl.value.isInitialized) {
                return const SizedBox.shrink();
              }
              return Positioned(
                left: -3200,
                top: -3200,
                width: 1280,
                height: 720,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: Opacity(
                      opacity: 0.01,
                      child: KeyedSubtree(
                        key: ValueKey(ctrl.hashCode),
                        child: Webview(
                          ctrl,
                          width: 1280,
                          height: 720,
                          scaleFactor: 1.0,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        if (Platform.isAndroid || Platform.isIOS)
          ValueListenableBuilder<wf.WebViewController?>(
            valueListenable: HiddenWebViewHostRegistry.activeAndroidController,
            builder: (_, ctrl, _) {
              if (ctrl == null) return const SizedBox.shrink();
              return Positioned(
                left: -3200,
                top: -3200,
                width: 1280,
                height: 720,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: Opacity(
                      opacity: 0.01,
                      child: KeyedSubtree(
                        key: ValueKey(ctrl.hashCode),
                        child: wf.WebViewWidget(controller: ctrl),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

/// Windows 后台离屏 1280x720 WebView2 无感视频流嗅探与 JS 渲染 DOM 抓取器：
/// - 使用真实 1280x720 离屏视口（`HiddenWebViewOverlayHost`）激活所有 JS 播放器与自动初始化
/// - 通过 `addScriptToExecuteOnDocumentCreated` + `window.top.postMessage` 中继穿透全部跨域嵌套 `iframe`
/// - 同步拦截 fetch / XHR / HTMLMediaElement.src / HTMLSourceElement.src / setAttribute / MediaSource / PerformanceObserver
/// - 25 秒超时附带当前 URL、iframe 数量与 WebError 诊断信息；结束或超时立即 stop + detach + dispose
class HiddenWebViewSniffer {
  static bool _envInitialized = false;
  static Future<void> _serialLock = Future.value();

  static Future<T> _runSerialized<T>(Future<T> Function() action) {
    final prev = _serialLock;
    final completer = Completer<void>();
    _serialLock = completer.future;
    return prev.then((_) => action()).whenComplete(completer.complete);
  }

  static Future<void> _ensureEnvironment() async {
    if (_envInitialized) return;
    _envInitialized = true;
    try {
      await WebviewController.initializeEnvironment(
        additionalArguments:
            '--ignore-certificate-errors --autoplay-policy=no-user-gesture-required --mute-audio --disable-features=BlockInsecurePrivateNetworkRequests',
      );
    } catch (_) {}
  }

  static Future<void> _attachAndWaitViewport(WebviewController webview) async {
    HiddenWebViewHostRegistry.attach(webview);
    // 等待两帧确保 Flutter 完成 Positioned 1280x720 布局并触发 Webview._reportSurfaceSize()
    final frameDone = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!frameDone.isCompleted) frameDone.complete();
      });
    });
    await frameDone.future.timeout(
      const Duration(milliseconds: 600),
      onTimeout: () {},
    );
  }

  static Future<void> _safeDispose(WebviewController webview) async {
    HiddenWebViewHostRegistry.detach(webview);
    try {
      if (webview.value.isInitialized) {
        await webview.stop();
        await webview.loadUrl('about:blank');
      }
    } catch (_) {}
    try {
      await webview.dispose();
    } catch (_) {}
  }

  /// 使用隐藏离屏 1280x720 WebView 加载页面并返回 JS 渲染后的完整 HTML（Cloudflare / SPA 搜索兜底）
  static Future<String> fetchRenderedHtml({
    required String url,
    required KazumiRule rule,
    Duration timeout = const Duration(seconds: 18),
  }) async {
    if (Platform.isAndroid || Platform.isIOS) {
      return _fetchRenderedHtmlMobile(url: url, rule: rule, timeout: timeout);
    }
    if (!Platform.isWindows) return '';
    return _runSerialized(() async {
      await _ensureEnvironment();
      final webview = WebviewController();
      StreamSubscription<LoadingState>? loadSub;
      StreamSubscription<WebErrorStatus>? errSub;
      final navDone = Completer<void>();
      bool failed = false;

      try {
        await webview.initialize();
        await webview.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
        final ua = rule.userAgent.isNotEmpty
            ? rule.userAgent
            : KazumiRuleEngine.defaultUserAgent;
        await webview.setUserAgent(ua);
        await _attachAndWaitViewport(webview);

        loadSub = webview.loadingState.listen((state) {
          if (state == LoadingState.navigationCompleted && !navDone.isCompleted) {
            navDone.complete();
          }
        });
        errSub = webview.onLoadError.listen((_) {
          failed = true;
          if (!navDone.isCompleted) navDone.complete();
        });

        await webview.loadUrl(url);
        await navDone.future.timeout(timeout, onTimeout: () {});
        if (failed) return '';

        // 等待 JS 渲染或 Cloudflare 挑战完成（最长额外轮询 6 秒）
        String bestHtml = '';
        for (int attempt = 0; attempt < 6; attempt++) {
          await Future<void>.delayed(
            Duration(milliseconds: attempt == 0 ? 700 : 1000),
          );
          try {
            final res = await webview.executeScript(
              'document.documentElement ? document.documentElement.outerHTML : ""',
            );
            final html = res is String ? res : (res?.toString() ?? '');
            if (html.length > bestHtml.length) {
              bestHtml = html;
            }
            if (html.isNotEmpty && !KazumiRuleEngine.looksLikeJsChallenge(html)) {
              return html;
            }
          } catch (_) {}
        }
        return bestHtml;
      } catch (_) {
        return '';
      } finally {
        await loadSub?.cancel();
        await errSub?.cancel();
        await _safeDispose(webview);
      }
    });
  }

  static Future<SniffedStreamResult> sniff({
    required String playPageUrl,
    required KazumiRule rule,
    Duration timeout = const Duration(seconds: 25),
    void Function(String status)? onStatus,
  }) async {
    // 若 URL 本身已是干净直链，直接返回无需启动 WebView2
    if (VideoStreamFilter.isCleanVideoStreamUrl(playPageUrl)) {
      return SniffedStreamResult(
        streamUrl: playPageUrl,
        headers: VideoStreamFilter.buildPlaybackHeaders(
          fallbackReferer:
              rule.referer.isNotEmpty ? rule.referer : rule.baseURL,
          fallbackUserAgent: rule.userAgent.isNotEmpty
              ? rule.userAgent
              : KazumiRuleEngine.defaultUserAgent,
        ),
        sourcePageUrl: playPageUrl,
        elapsedMs: 0,
      );
    }

    if (Platform.isAndroid || Platform.isIOS) {
      return _sniffMobile(
        playPageUrl: playPageUrl,
        rule: rule,
        timeout: timeout,
        onStatus: onStatus,
      );
    }

    if (!Platform.isWindows) {
      throw UnsupportedError('后台 WebView 嗅探当前支持 Windows 与 Android/iOS 端');
    }

    return _runSerialized(() async {
      final sw = Stopwatch()..start();
      onStatus?.call('正在启动后台离屏 WebView2（1280×720）嗅探纯净视频流...');
      await _ensureEnvironment();

      final webview = WebviewController();
      StreamSubscription<dynamic>? msgSub;
      StreamSubscription<String>? urlSub;
      StreamSubscription<WebErrorStatus>? errSub;

      String currentUrl = playPageUrl;
      String lastWebError = '';
      int seenCandidates = 0;
      final detectedIframes = <String>{};

      String buildDiagnostics() {
        final parts = <String>[];
        if (currentUrl.isNotEmpty) {
          final short = currentUrl.length > 72
              ? '${currentUrl.substring(0, 72)}...'
              : currentUrl;
          parts.add('停留: $short');
        }
        parts.add('iframe: ${detectedIframes.length}个');
        parts.add('候选: $seenCandidates');
        if (lastWebError.isNotEmpty) {
          parts.add('错误: $lastWebError');
        }
        return parts.join(' | ');
      }

      final session = SnifferSessionController(
        timeout: timeout,
        diagnosticsProvider: buildDiagnostics,
        onDisposeBackend: () async {
          await msgSub?.cancel();
          await urlSub?.cancel();
          await errSub?.cancel();
          await _safeDispose(webview);
        },
      );

      try {
        await webview.initialize();
        await webview.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
        final ua = rule.userAgent.isNotEmpty
            ? rule.userAgent
            : KazumiRuleEngine.defaultUserAgent;
        await webview.setUserAgent(ua);

        // 注入顶层 + 全层 iframe 嗅探与 postMessage 中继脚本
        await webview.addScriptToExecuteOnDocumentCreated(_snifferInjectionJs);
        await _attachAndWaitViewport(webview);

        urlSub = webview.url.listen((u) {
          if (u.isNotEmpty) currentUrl = u;
        });

        msgSub = webview.webMessage.listen((raw) {
          if (session.state != SniffSessionState.running) return;
          try {
            final Map<String, dynamic> data = raw is String
                ? jsonDecode(raw) as Map<String, dynamic>
                : (raw is Map ? Map<String, dynamic>.from(raw) : const {});
            final msgType = data['type'] as String? ?? '';

            if (msgType == 'iframe_detected') {
              final iframeUrl = (data['url'] as String? ?? '').trim();
              if (iframeUrl.isNotEmpty &&
                  iframeUrl.startsWith('http') &&
                  detectedIframes.add(iframeUrl)) {
                final embedded =
                    VideoStreamFilter.tryExtractEmbeddedStreamUrl(iframeUrl);
                if (embedded != null) {
                  sw.stop();
                  final headers = VideoStreamFilter.buildPlaybackHeaders(
                    fallbackReferer: iframeUrl,
                    fallbackUserAgent: ua,
                    sniffedReferer: iframeUrl,
                    sniffedUserAgent: data['userAgent'] as String?,
                    sniffedOrigin: data['origin'] as String?,
                    sniffedCookie: data['cookie'] as String?,
                  );
                  onStatus?.call(
                    '从 iframe 参数捕获直链 (${sw.elapsedMilliseconds}ms)，正在移交 MPV...',
                  );
                  session.completeWithResult(
                    SniffedStreamResult(
                      streamUrl: embedded,
                      headers: headers,
                      sourcePageUrl: playPageUrl,
                      elapsedMs: sw.elapsedMilliseconds,
                    ),
                  );
                }
              }
              return;
            }

            if (msgType != 'video_candidate') return;
            seenCandidates++;

            final candidateUrl = (data['url'] as String? ?? '').trim();
            final mime = data['mime'] as String?;
            if (!VideoStreamFilter.isCleanVideoStreamUrl(
              candidateUrl,
              mimeType: mime,
            )) {
              return;
            }

            final headers = VideoStreamFilter.buildPlaybackHeaders(
              fallbackReferer:
                  rule.referer.isNotEmpty ? rule.referer : playPageUrl,
              fallbackUserAgent: ua,
              sniffedReferer: data['referer'] as String?,
              sniffedUserAgent: data['userAgent'] as String?,
              sniffedOrigin: data['origin'] as String?,
              sniffedCookie: data['cookie'] as String?,
            );

            sw.stop();
            onStatus?.call(
              '嗅探成功 (${sw.elapsedMilliseconds}ms)，正在销毁后台 WebView2 并移交 MPV...',
            );
            session.completeWithResult(
              SniffedStreamResult(
                streamUrl: candidateUrl,
                headers: headers,
                sourcePageUrl: playPageUrl,
                elapsedMs: sw.elapsedMilliseconds,
              ),
            );
          } catch (_) {}
        });

        errSub = webview.onLoadError.listen((status) {
          lastWebError = status.name;
          if (session.state == SniffSessionState.running &&
              status != WebErrorStatus.WebErrorStatusConnectionAborted &&
              status != WebErrorStatus.WebErrorStatusOperationCanceled) {
            session.failWithError(
              StateError(
                '隐藏 WebView2 加载失败 (${status.name} | ${buildDiagnostics()})',
              ),
            );
          }
        });

        session.start();
        onStatus?.call(
          '正在后台穿透 iframe 解析播放页（最长 ${timeout.inSeconds}s）...',
        );
        await webview.loadUrl(playPageUrl);

        return await session.future;
      } catch (e) {
        await session.disposeNow();
        rethrow;
      }
    });
  }

  static Future<void> _attachAndroidAndWaitViewport(
    wf.WebViewController webview,
  ) async {
    HiddenWebViewHostRegistry.attachAndroid(webview);
    final frameDone = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!frameDone.isCompleted) frameDone.complete();
      });
    });
    await frameDone.future.timeout(
      const Duration(milliseconds: 500),
      onTimeout: () {},
    );
  }

  static Future<void> _safeDisposeAndroid(wf.WebViewController webview) async {
    try {
      await webview.loadRequest(Uri.parse('about:blank'));
    } catch (_) {}
    HiddenWebViewHostRegistry.detachAndroid(webview);
  }

  static Future<String> _fetchRenderedHtmlMobile({
    required String url,
    required KazumiRule rule,
    required Duration timeout,
  }) async {
    return _runSerialized(() async {
      final ua = rule.userAgent.isNotEmpty
          ? rule.userAgent
          : KazumiRuleEngine.defaultUserAgent;
      final navDone = Completer<void>();
      final webview = wf.WebViewController()
        ..setJavaScriptMode(wf.JavaScriptMode.unrestricted)
        ..setUserAgent(ua)
        ..setNavigationDelegate(
          wf.NavigationDelegate(
            onPageFinished: (_) {
              if (!navDone.isCompleted) navDone.complete();
            },
            onWebResourceError: (_) {
              if (!navDone.isCompleted) navDone.complete();
            },
          ),
        );
      if (webview.platform is wf_android.AndroidWebViewController) {
        final androidCtrl =
            webview.platform as wf_android.AndroidWebViewController;
        await androidCtrl.setMediaPlaybackRequiresUserGesture(false);
      }

      try {
        await _attachAndroidAndWaitViewport(webview);
        await webview.loadRequest(Uri.parse(url));
        await navDone.future.timeout(timeout, onTimeout: () {});

        String bestHtml = '';
        for (int attempt = 0; attempt < 5; attempt++) {
          await Future<void>.delayed(
            Duration(milliseconds: attempt == 0 ? 700 : 900),
          );
          try {
            final res = await webview.runJavaScriptReturningResult(
              'document.documentElement ? document.documentElement.outerHTML : ""',
            );
            String html = res is String ? res : res.toString();
            if (html.startsWith('"') && html.endsWith('"')) {
              try {
                final decoded = jsonDecode(html);
                if (decoded is String) html = decoded;
              } catch (_) {}
            }
            if (html.length > bestHtml.length) bestHtml = html;
            if (html.isNotEmpty &&
                !KazumiRuleEngine.looksLikeJsChallenge(html)) {
              return html;
            }
          } catch (_) {}
        }
        return bestHtml;
      } catch (_) {
        return '';
      } finally {
        await _safeDisposeAndroid(webview);
      }
    });
  }

  static Future<SniffedStreamResult> _sniffMobile({
    required String playPageUrl,
    required KazumiRule rule,
    required Duration timeout,
    void Function(String status)? onStatus,
  }) async {
    return _runSerialized(() async {
      final sw = Stopwatch()..start();
      onStatus?.call('正在启动手机后台 WebView 嗅探纯净视频流...');
      final ua = rule.userAgent.isNotEmpty
          ? rule.userAgent
          : KazumiRuleEngine.defaultUserAgent;

      String currentUrl = playPageUrl;
      String lastWebError = '';
      int seenCandidates = 0;
      final detectedIframes = <String>{};
      Timer? reinjectTimer;

      String buildDiagnostics() {
        final parts = <String>[];
        if (currentUrl.isNotEmpty) {
          final short = currentUrl.length > 64
              ? '${currentUrl.substring(0, 64)}...'
              : currentUrl;
          parts.add('停留: $short');
        }
        parts.add('iframe: ${detectedIframes.length}个');
        parts.add('候选: $seenCandidates');
        if (lastWebError.isNotEmpty) parts.add('错误: $lastWebError');
        return parts.join(' | ');
      }

      late final wf.WebViewController webview;
      final session = SnifferSessionController(
        timeout: timeout,
        diagnosticsProvider: buildDiagnostics,
        onDisposeBackend: () async {
          reinjectTimer?.cancel();
          await _safeDisposeAndroid(webview);
        },
      );

      void handleRawMessage(String raw) {
        if (session.state != SniffSessionState.running) return;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map) return;
          final data = Map<String, dynamic>.from(decoded);
          final msgType = data['type'] as String? ?? '';

          if (msgType == 'iframe_detected') {
            final iframeUrl = (data['url'] as String? ?? '').trim();
            if (iframeUrl.isNotEmpty &&
                iframeUrl.startsWith('http') &&
                detectedIframes.add(iframeUrl)) {
              final embedded =
                  VideoStreamFilter.tryExtractEmbeddedStreamUrl(iframeUrl);
              if (embedded != null) {
                sw.stop();
                final headers = VideoStreamFilter.buildPlaybackHeaders(
                  fallbackReferer: iframeUrl,
                  fallbackUserAgent: ua,
                  sniffedReferer: iframeUrl,
                  sniffedUserAgent: data['userAgent'] as String?,
                  sniffedOrigin: data['origin'] as String?,
                  sniffedCookie: data['cookie'] as String?,
                );
                onStatus?.call(
                  '从 iframe 捕获直链 (${sw.elapsedMilliseconds}ms)，正在移交 MPV...',
                );
                session.completeWithResult(
                  SniffedStreamResult(
                    streamUrl: embedded,
                    headers: headers,
                    sourcePageUrl: playPageUrl,
                    elapsedMs: sw.elapsedMilliseconds,
                  ),
                );
              }
            }
            return;
          }

          if (msgType != 'video_candidate') return;
          seenCandidates++;

          final candidateUrl = (data['url'] as String? ?? '').trim();
          final mime = data['mime'] as String?;
          if (!VideoStreamFilter.isCleanVideoStreamUrl(
            candidateUrl,
            mimeType: mime,
          )) {
            return;
          }

          final headers = VideoStreamFilter.buildPlaybackHeaders(
            fallbackReferer:
                rule.referer.isNotEmpty ? rule.referer : playPageUrl,
            fallbackUserAgent: ua,
            sniffedReferer: data['referer'] as String?,
            sniffedUserAgent: data['userAgent'] as String?,
            sniffedOrigin: data['origin'] as String?,
            sniffedCookie: data['cookie'] as String?,
          );

          sw.stop();
          onStatus?.call(
            '嗅探成功 (${sw.elapsedMilliseconds}ms)，正在移交 MPV 播放...',
          );
          session.completeWithResult(
            SniffedStreamResult(
              streamUrl: candidateUrl,
              headers: headers,
              sourcePageUrl: playPageUrl,
              elapsedMs: sw.elapsedMilliseconds,
            ),
          );
        } catch (_) {}
      }

      webview = wf.WebViewController()
        ..setJavaScriptMode(wf.JavaScriptMode.unrestricted)
        ..setUserAgent(ua)
        ..addJavaScriptChannel(
          'ArkSnifferChannel',
          onMessageReceived: (msg) => handleRawMessage(msg.message),
        )
        ..setNavigationDelegate(
          wf.NavigationDelegate(
            onNavigationRequest: (req) {
              final url = req.url.trim();
              if (session.state == SniffSessionState.running &&
                  VideoStreamFilter.isCleanVideoStreamUrl(url)) {
                sw.stop();
                final headers = VideoStreamFilter.buildPlaybackHeaders(
                  fallbackReferer:
                      rule.referer.isNotEmpty ? rule.referer : playPageUrl,
                  fallbackUserAgent: ua,
                );
                session.completeWithResult(
                  SniffedStreamResult(
                    streamUrl: url,
                    headers: headers,
                    sourcePageUrl: playPageUrl,
                    elapsedMs: sw.elapsedMilliseconds,
                  ),
                );
                return wf.NavigationDecision.prevent;
              }
              return wf.NavigationDecision.navigate;
            },
            onPageStarted: (u) {
              if (u.isNotEmpty) currentUrl = u;
              unawaited(
                webview.runJavaScript(_snifferInjectionJs).catchError((_) {}),
              );
            },
            onPageFinished: (u) {
              if (u.isNotEmpty) currentUrl = u;
              unawaited(
                webview.runJavaScript(_snifferInjectionJs).catchError((_) {}),
              );
            },
            onWebResourceError: (err) {
              if (err.isForMainFrame ?? false) {
                lastWebError = '${err.errorCode}:${err.description}';
              }
            },
          ),
        );

      if (webview.platform is wf_android.AndroidWebViewController) {
        final androidCtrl =
            webview.platform as wf_android.AndroidWebViewController;
        await androidCtrl.setMediaPlaybackRequiresUserGesture(false);
      }

      try {
        await _attachAndroidAndWaitViewport(webview);
        session.start();
        onStatus?.call(
          '正在手机后台解析播放页视频流（最长 ${timeout.inSeconds}s）...',
        );

        final reqHeaders = <String, String>{};
        final ref = rule.referer.isNotEmpty ? rule.referer : rule.baseURL;
        if (ref.isNotEmpty) reqHeaders['Referer'] = ref;
        await webview.loadRequest(Uri.parse(playPageUrl), headers: reqHeaders);

        reinjectTimer = Timer.periodic(const Duration(milliseconds: 900), (_) {
          if (session.state != SniffSessionState.running) return;
          unawaited(
            webview.runJavaScript(_snifferInjectionJs).catchError((_) {}),
          );
        });

        return await session.future;
      } catch (e) {
        await session.disposeNow();
        rethrow;
      }
    });
  }

  /// 全层 iframe 穿透注入脚本（兼容 Windows WebView2 `chrome.webview` 与 Android `ArkSnifferChannel`）：
  /// 1. 屏蔽弹窗，自动静音视频并在 2.5s 后触发暂停视频 .play() 促使其发起流请求
  /// 2. 子 iframe 捕获后通过 window.top.postMessage 中继给顶层窗口，再统一转发给原生宿主通道
  /// 3. Hook fetch / XHR / HTMLMediaElement.src / HTMLSourceElement.src / setAttribute / MediaSource / PerformanceObserver
  /// 4. 扫描所有 <iframe> src 上报用于诊断与直链参数解包
  static const String _snifferInjectionJs = r'''
(function() {
  if (window.__rhodesSnifferInstalled) return;
  window.__rhodesSnifferInstalled = true;

  var isTop = false;
  try { isTop = (window === window.top); } catch (_) { isTop = false; }

  // 1. 屏蔽所有广告弹窗
  try { window.open = function() { return null; }; } catch (_) {}

  function postNative(payload) {
    try {
      var str = JSON.stringify(payload);
      if (window.chrome && window.chrome.webview && window.chrome.webview.postMessage) {
        window.chrome.webview.postMessage(str);
        return true;
      }
      if (window.ArkSnifferChannel && window.ArkSnifferChannel.postMessage) {
        window.ArkSnifferChannel.postMessage(str);
        return true;
      }
    } catch (_) {}
    return false;
  }

  function sendToHost(payload) {
    try {
      if (isTop && postNative(payload)) return true;
      if (!isTop && window.top && window.top.postMessage) {
        window.top.postMessage({ __rhodesSniff: true, payload: payload }, '*');
        return true;
      }
      if (postNative(payload)) return true;
    } catch (_) {}
    return false;
  }

  // 顶层窗口接收所有跨域子 iframe 的嗅探中继消息
  if (isTop) {
    try {
      window.addEventListener('message', function(ev) {
        try {
          var d = ev && ev.data;
          if (d && d.__rhodesSniff && d.payload) {
            postNative(d.payload);
          }
        } catch (_) {}
      }, false);
    } catch (_) {}
  }

  var sentCache = {};
  function postCandidate(url, mime) {
    if (!url || typeof url !== 'string') return;
    if (url.indexOf('blob:') === 0 || url.indexOf('data:') === 0) return;
    try {
      var abs = new URL(url, window.location.href).href;
      if (!/^https?:\/\//i.test(abs)) return;
      var key = abs + '|' + (mime || '');
      if (sentCache[key]) return;
      sentCache[key] = 1;
      sendToHost({
        type: 'video_candidate',
        url: abs,
        mime: mime || '',
        referer: window.location.href || document.referrer || '',
        origin: window.location.origin || '',
        cookie: (function(){ try { return document.cookie || ''; } catch (_) { return ''; } })(),
        userAgent: navigator.userAgent || ''
      });
    } catch (_) {}
  }

  // 2. Hook window.fetch
  try {
    var origFetch = window.fetch;
    if (typeof origFetch === 'function') {
      window.fetch = function(input, init) {
        try {
          var u = (typeof input === 'string') ? input : (input && input.url);
          if (u) postCandidate(u, '');
        } catch (_) {}
        return origFetch.apply(this, arguments).then(function(resp) {
          try {
            if (resp && resp.url) {
              var ct = resp.headers ? (resp.headers.get('content-type') || '') : '';
              postCandidate(resp.url, ct);
            }
          } catch (_) {}
          return resp;
        });
      };
    }
  } catch (_) {}

  // 3. Hook XMLHttpRequest.open & send
  try {
    var origOpen = XMLHttpRequest.prototype.open;
    var origSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function(method, url) {
      try {
        this.__rhodesUrl = url;
        if (url) postCandidate(url, '');
      } catch (_) {}
      return origOpen.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function() {
      try {
        var self = this;
        self.addEventListener('readystatechange', function() {
          try {
            if (self.readyState >= 2) {
              var ct = self.getResponseHeader('content-type') || '';
              var target = self.responseURL || self.__rhodesUrl || '';
              if (target) postCandidate(target, ct);
            }
          } catch (_) {}
        });
      } catch (_) {}
      return origSend.apply(this, arguments);
    };
  } catch (_) {}

  // 4. Hook HTMLMediaElement.src & HTMLSourceElement.src & setAttribute('src', ...)
  try {
    var mediaDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
    if (mediaDesc && mediaDesc.set) {
      Object.defineProperty(HTMLMediaElement.prototype, 'src', {
        get: mediaDesc.get,
        set: function(v) {
          try { if (v) postCandidate(v, ''); } catch (_) {}
          return mediaDesc.set.call(this, v);
        }
      });
    }
  } catch (_) {}

  try {
    var srcDesc = Object.getOwnPropertyDescriptor(HTMLSourceElement.prototype, 'src');
    if (srcDesc && srcDesc.set) {
      Object.defineProperty(HTMLSourceElement.prototype, 'src', {
        get: srcDesc.get,
        set: function(v) {
          try { if (v) postCandidate(v, this.type || ''); } catch (_) {}
          return srcDesc.set.call(this, v);
        }
      });
    }
  } catch (_) {}

  try {
    var origSetAttr = Element.prototype.setAttribute;
    Element.prototype.setAttribute = function(name, value) {
      try {
        if (name && String(name).toLowerCase() === 'src' && typeof value === 'string') {
          var tag = (this.tagName || '').toUpperCase();
          if (tag === 'VIDEO' || tag === 'SOURCE' || tag === 'AUDIO') {
            postCandidate(value, '');
          } else if (tag === 'IFRAME') {
            var absIf = new URL(value, window.location.href).href;
            sendToHost({
              type: 'iframe_detected',
              url: absIf,
              origin: window.location.origin || '',
              userAgent: navigator.userAgent || ''
            });
          }
        }
      } catch (_) {}
      return origSetAttr.apply(this, arguments);
    };
  } catch (_) {}

  // 5. PerformanceObserver + 历史资源扫描
  function scanPerformance() {
    try {
      var entries = performance.getEntriesByType('resource') || [];
      for (var i = 0; i < entries.length; i++) {
        if (entries[i] && entries[i].name) {
          postCandidate(entries[i].name, '');
        }
      }
    } catch (_) {}
  }

  try {
    var po = new PerformanceObserver(function(list) {
      var entries = list.getEntries();
      for (var i = 0; i < entries.length; i++) {
        if (entries[i] && entries[i].name) {
          postCandidate(entries[i].name, '');
        }
      }
    });
    po.observe({ entryTypes: ['resource'] });
  } catch (_) {}

  var tickCount = 0;
  function scanDom() {
    tickCount++;
    scanPerformance();
    try {
      var vids = document.querySelectorAll('video, source');
      for (var i = 0; i < vids.length; i++) {
        var el = vids[i];
        var src = el.currentSrc || el.src || el.getAttribute('src');
        if (src) postCandidate(src, el.getAttribute('type') || '');
        if (el.tagName === 'VIDEO') {
          el.muted = true;
          if (tickCount >= 5 && el.paused) {
            // 某些播放器延迟到用户点击/play() 才真正请求 m3u8，静音尝试触发加载
            try { var p = el.play(); if (p && p.catch) p.catch(function(){}); } catch (_) {}
          } else {
            try { el.pause(); } catch (_) {}
          }
        }
      }
    } catch (_) {}

    try {
      var frames = document.querySelectorAll('iframe');
      for (var j = 0; j < frames.length; j++) {
        var fsrc = frames[j].src || frames[j].getAttribute('src') || '';
        if (fsrc && fsrc !== 'about:blank') {
          var absF = new URL(fsrc, window.location.href).href;
          var fKey = 'iframe|' + absF;
          if (!sentCache[fKey]) {
            sentCache[fKey] = 1;
            sendToHost({
              type: 'iframe_detected',
              url: absF,
              origin: window.location.origin || '',
              userAgent: navigator.userAgent || ''
            });
          }
        }
      }
    } catch (_) {}
  }

  setInterval(scanDom, 500);
  document.addEventListener('DOMContentLoaded', scanDom);
  window.addEventListener('load', scanDom);
})();
''';
}
