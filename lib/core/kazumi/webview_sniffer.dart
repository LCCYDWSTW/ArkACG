import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

    // 显式排除碎片与非视频静态资源（但允许 path 含 .m3u8 或 .mp4 的查询串）
    for (final ext in _blockedExtensions) {
      if (pathLower.endsWith(ext) &&
          !fullLower.contains('.m3u8') &&
          !fullLower.contains('.mp4')) {
        return false;
      }
    }

    // 1. 强匹配常见流媒体/视频扩展名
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

    // 2. 匹配明确的视频 MIME 类型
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

    // 3. 匹配常见直链查询参数 (mime=video/mp4 等)
    if (fullLower.contains('mime=video') ||
        fullLower.contains('type=m3u8') ||
        fullLower.contains('format=m3u8')) {
      return true;
    }

    return false;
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

/// 可单元测试的嗅探状态机：严格保证 15 秒超时自动销毁与单次释放（防内存泄漏）
class SnifferSessionController {
  SnifferSessionController({
    this.timeout = const Duration(seconds: 15),
    required this._onDisposeBackend,
  });

  final Duration timeout;
  final Future<void> Function() _onDisposeBackend;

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
      await disposeNow();
      if (!_completer.isCompleted) {
        _completer.completeError(
          TimeoutException(
            '该线路嗅探超时（${timeout.inSeconds}秒），已自动销毁后台实例，请切换下一条线路',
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

/// Windows 后台完全不可见的 WebView2 无感视频流嗅探器：
/// - 不挂载任何可见 WebView Widget，全程屏蔽网页弹窗与广告脚本、静音网页内嵌播放器
/// - 通过 addScriptToExecuteOnDocumentCreated 在顶层页面与嵌套播放器 iframe 中同时拦截 fetch / XHR / PerformanceObserver / <video>
/// - 一旦捕获到干净 .m3u8/.mp4 与真实请求头，立即 stop + dispose 释放内存；15 秒超时自动销毁并报明确原因
class HiddenWebViewSniffer {
  static bool _envInitialized = false;

  static Future<SniffedStreamResult> sniff({
    required String playPageUrl,
    required KazumiRule rule,
    Duration timeout = const Duration(seconds: 15),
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

    if (!Platform.isWindows) {
      throw UnsupportedError('后台 WebView2 嗅探当前仅在 Windows 桌面端启用');
    }

    final sw = Stopwatch()..start();
    onStatus?.call('正在启动后台隐藏 WebView2 嗅探纯净视频流...');

    if (!_envInitialized) {
      try {
        await WebviewController.initializeEnvironment();
        _envInitialized = true;
      } catch (_) {}
    }

    final webview = WebviewController();
    StreamSubscription<dynamic>? msgSub;
    StreamSubscription<WebErrorStatus>? errSub;

    final session = SnifferSessionController(
      timeout: timeout,
      onDisposeBackend: () async {
        await msgSub?.cancel();
        await errSub?.cancel();
        try {
          if (webview.value.isInitialized) {
            await webview.stop();
            await webview.loadUrl('about:blank');
          }
        } catch (_) {}
        try {
          await webview.dispose();
        } catch (_) {}
      },
    );

    try {
      await webview.initialize();
      await webview.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      final ua = rule.userAgent.isNotEmpty
          ? rule.userAgent
          : KazumiRuleEngine.defaultUserAgent;
      await webview.setUserAgent(ua);

      // 注入跨 iframe 嗅探与广告拦截脚本（页面脚本执行前即生效）
      await webview.addScriptToExecuteOnDocumentCreated(_snifferInjectionJs);

      msgSub = webview.webMessage.listen((raw) {
        if (session.state != SniffSessionState.running) return;
        try {
          final Map<String, dynamic> data = raw is String
              ? jsonDecode(raw) as Map<String, dynamic>
              : (raw is Map ? Map<String, dynamic>.from(raw) : const {});
          if (data['type'] != 'video_candidate') return;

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
        if (session.state == SniffSessionState.running) {
          session.failWithError(
            StateError('隐藏 WebView2 页面加载失败 ($status)，请尝试切换其他线路或检查代理'),
          );
        }
      });

      session.start();
      onStatus?.call('正在后台解析播放页资源（屏蔽弹窗与广告脚本，最长 15s）...');
      await webview.loadUrl(playPageUrl);

      return await session.future;
    } catch (e) {
      await session.disposeNow();
      rethrow;
    }
  }

  /// 注入脚本：拦截 fetch / XHR / PerformanceObserver / <video> src，屏蔽 window.open 弹窗并自动静音
  static const String _snifferInjectionJs = r'''
(function() {
  if (window.__rhodesSnifferInstalled) return;
  window.__rhodesSnifferInstalled = true;

  // 1. 屏蔽所有广告弹窗
  try { window.open = function() { return null; }; } catch (_) {}

  function postCandidate(url, mime) {
    if (!url || typeof url !== 'string') return;
    try {
      var abs = new URL(url, window.location.href).href;
      if (!/^https?:\/\//i.test(abs)) return;
      if (window.chrome && window.chrome.webview && window.chrome.webview.postMessage) {
        window.chrome.webview.postMessage(JSON.stringify({
          type: 'video_candidate',
          url: abs,
          mime: mime || '',
          referer: window.location.href || document.referrer || '',
          origin: window.location.origin || '',
          cookie: document.cookie || '',
          userAgent: navigator.userAgent || ''
        }));
      }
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

  // 3. Hook XMLHttpRequest.open & send (同步监听响应 Content-Type，捕获无扩展名的 m3u8/mp4)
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

  // 3b. Hook HTMLMediaElement.src setter 实时捕获 <video> 赋值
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

  // 4. PerformanceObserver 捕获全量网络资源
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

  // 5. 巡检 <video>/<source> 并强制静音暂停（防止后台串音）
  function scanVideos() {
    try {
      var vids = document.querySelectorAll('video, source');
      for (var i = 0; i < vids.length; i++) {
        var el = vids[i];
        var src = el.currentSrc || el.src || el.getAttribute('src');
        if (src) postCandidate(src, el.getAttribute('type') || '');
        if (el.tagName === 'VIDEO') {
          el.muted = true;
          try { el.pause(); } catch (_) {}
        }
      }
    } catch (_) {}
  }

  setInterval(scanVideos, 450);
  document.addEventListener('DOMContentLoaded', scanVideos);
})();
''';
}
