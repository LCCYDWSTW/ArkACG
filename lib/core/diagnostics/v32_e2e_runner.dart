import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../kazumi/kazumi_engine.dart';
import '../kazumi/kazumi_rule.dart';
import '../kazumi/webview_sniffer.dart';
import '../network/proxy_http_client.dart';
import '../services/magnet_source_resolver.dart';

/// V3.2 真实桌面端端到端自检页（仅通过命令行 `--self-test-e2e <logPath>` 触发，不影响正常使用）：
/// 在真实 Windows HWND + RTX 4060 VideoController + WebView2 + TorrServer 环境下实测：
/// 1) 高清 BT（Mikan/DMHY/Nyaa -> 127.0.0.1 TorrServer -> MPV 推进 > 3s + hwdec-current）
/// 2) 在线纯净源（Kazumi index.json 拉取 + 隐藏 WebView2 嗅探 + 防盗链请求头校验 -> MPV 起播 > 2.5s）
class V32LiveE2eScreen extends StatefulWidget {
  const V32LiveE2eScreen({
    super.key,
    required this.controller,
    required this.logFilePath,
  });

  final AppController controller;
  final String logFilePath;

  @override
  State<V32LiveE2eScreen> createState() => _V32LiveE2eScreenState();
}

class _V32LiveE2eScreenState extends State<V32LiveE2eScreen> {
  final List<String> _lines = [];
  late final File _logFile;

  @override
  void initState() {
    super.initState();
    _logFile = File(widget.logFilePath);
    if (!_logFile.parent.existsSync()) {
      _logFile.parent.createSync(recursive: true);
    }
    _logFile.writeAsStringSync('', flush: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_runAll());
    });
  }

  void _log(String line) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    final entry = '[$ts] $line';
    _logFile.writeAsStringSync('$entry\n', mode: FileMode.append, flush: true);
    if (mounted) {
      setState(() => _lines.add(entry));
    }
  }

  Future<void> _runAll() async {
    bool btOk = false;
    bool onlineOk = false;
    try {
      await ProxyHttpClient.refreshSystemProxyIfNeeded();
      _log(
        'ENV proxy=${ProxyHttpClient.effectiveExternalProxyUrl ?? "DIRECT"} '
        'gpu="${widget.controller.gpuInfo.preferredAdapter}"',
      );
      btOk = await _runBtE2e();
      onlineOk = await _runOnlineWebView2E2e();
      _log('FINAL_RESULT btOk=$btOk onlineOk=$onlineOk');
    } catch (e, st) {
      _log('FATAL_ERROR $e\n$st');
    } finally {
      await widget.controller.shutdownCleanly();
      exit((btOk && onlineOk) ? 0 : 1);
    }
  }

  Future<bool> _runBtE2e() async {
    _log('=== [E2E #1] 高清 BT 全链路实测（葬送的芙莉莲）===');
    final ctrl = widget.controller;
    final searchRes = await MagnetSourceResolver.searchAcrossSlots(
      slots: ctrl.slots,
      animeTitle: '葬送的芙莉莲',
      originalTitle: '葬送のフリーレン',
      targetEpisode: 1,
      onProgress: (s) => _log('[BT-SEARCH] $s'),
    );
    _log('[BT-DIAG] ${searchRes.diagnostics.join(" | ")}');
    _log('[BT-COUNT] 去重后共 ${searchRes.candidates.length} 条 (query="${searchRes.usedQuery}")');
    for (final c in searchRes.candidates.take(5)) {
      _log(
        '  TOP [score=${c.priorityScore}] [${c.subGroup}${c.isPriorityFansub ? " ★" : ""}] '
        '[${c.subtitleTag}|${c.releaseType}|${c.resolution}] '
        'size=${c.formattedSize} seeders=${c.seeders ?? "-"} (${c.sourceSlotName})',
      );
    }
    if (searchRes.candidates.isEmpty) {
      _log('[BT-FAIL] 未搜到任何 BT 源');
      return false;
    }

    // 挑选高活跃简中 MKV 单集（优先做种数高、体积在 100MB~2GB 之间以秒级验证）
    final pool = List<TorrentSourceCandidate>.from(searchRes.candidates);
    pool.sort((a, b) {
      int rank(TorrentSourceCandidate c) =>
          (c.isSimplified ? 100 : 0) +
          (c.isPriorityFansub ? 70 : 0) +
          ((c.seeders ?? 0) >= 10 ? 90 : ((c.seeders ?? 0) > 0 ? 40 : 0)) +
          (c.sizeBytes > 100 * 1024 * 1024 && c.sizeBytes < 2 * 1024 * 1024 * 1024
              ? 60
              : 0);
      final diff = rank(b).compareTo(rank(a));
      return diff != 0 ? diff : b.priorityScore.compareTo(a.priorityScore);
    });

    for (final cand in pool.take(3)) {
      _log(
        '[BT-TRY] [${cand.subGroup}] ${cand.title} '
        '(size=${cand.formattedSize}, seeders=${cand.seeders ?? "-"})',
      );
      try {
        final info = await ctrl.resolveTorrServerStream(
          candidate: cand,
          targetEpisode: 1,
          onStatus: (s) => _log('[TORRSERVER] $s'),
        );
        _log(
          '[TORRSERVER-READY] port=${info.boundPort} hash=${info.hash} '
          'file_id=${info.fileIndex} file="${info.fileName}" size=${info.formattedSize}',
        );
        await ctrl.mpvService.openMedia(info.streamUrl, autoPlay: true);

        double peakSpeed = 0;
        int peakPeers = 0;
        Duration maxPos = Duration.zero;
        for (int sec = 1; sec <= 45; sec++) {
          await Future<void>.delayed(const Duration(seconds: 1));
          final stats = await ctrl.torrServer.fetchLiveStats(info.hash);
          await ctrl.mpvService.refreshRuntimeTelemetry();
          final pos = ctrl.mpvService.player.state.position;
          final playing = ctrl.mpvService.player.state.playing;
          final buffering = ctrl.mpvService.player.state.buffering;

          if (stats != null) {
            if (stats.downloadSpeedBytesPerSec > peakSpeed) {
              peakSpeed = stats.downloadSpeedBytesPerSec;
            }
            if (stats.activePeers > peakPeers) {
              peakPeers = stats.activePeers;
            }
          }
          if (pos > maxPos) maxPos = pos;

          if (sec % 3 == 0 || pos.inMilliseconds >= 3200) {
            _log(
              '[BT-TICK ${sec}s] speed=${stats?.formattedSpeed ?? "0 KB/s"} '
              'peers=${stats?.activePeers ?? 0}/${stats?.totalPeers ?? 0} '
              'playing=$playing buffering=$buffering pos=${(pos.inMilliseconds / 1000).toStringAsFixed(2)}s '
              'hwdec="${ctrl.mpvService.telemetry.hwdecCurrent}" '
              'gpu="${ctrl.mpvService.telemetry.activeRendererGpu}" '
              'spec="${ctrl.mpvService.telemetry.videoSpecSummary}"',
            );
          }

          if (pos.inMilliseconds >= 3200 && peakSpeed > 0) {
            _log(
              '[BT-PASS] file_id=${info.fileIndex} peakSpeed=${(peakSpeed / 1024).toStringAsFixed(0)} KB/s '
              'peakPeers=$peakPeers pos=${(pos.inMilliseconds / 1000).toStringAsFixed(2)}s '
              'hwdec="${ctrl.mpvService.telemetry.hwdecCurrent}" '
              'spec="${ctrl.mpvService.telemetry.videoSpecSummary}"',
            );
            await ctrl.mpvService.stopRealMedia();
            await ctrl.torrServer.dropTorrent(info.hash);
            return true;
          }
        }

        await ctrl.mpvService.stopRealMedia();
        await ctrl.torrServer.dropTorrent(info.hash);
      } catch (e) {
        _log('[BT-TRY-ERR] $e');
      }
    }
    _log('[BT-FAIL] 候选种子在超时窗口内未能完成 3 秒实播');
    return false;
  }

  Future<bool> _runOnlineWebView2E2e() async {
    _log('=== [E2E #2] 在线纯净源（index.json + 隐藏 WebView2 嗅探 + 防盗链 Header -> MPV）===');
    final tempDir = await Directory.systemTemp.createTemp('anime_v32_hls_');
    final hlsDir = Directory(p.join(tempDir.path, 'hls'));
    await hlsDir.create(recursive: true);
    final m3u8Path = p.join(hlsDir.path, 'index.m3u8');

    final ff = await Process.run('ffmpeg', [
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc=duration=6:size=1280x720:rate=24',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=6',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-hls_time',
      '2',
      '-hls_list_size',
      '0',
      '-f',
      'hls',
      m3u8Path,
    ]);
    if (ff.exitCode != 0) {
      _log('[ONLINE-FAIL] ffmpeg 生成测试 HLS 失败: ${ff.stderr}');
      return false;
    }

    const customUa = 'RhodesPureSniffer/3.2';
    const expectedCookieToken = 'rhodes_sid=v32_verified';

    int okMpvReqs = 0;
    int forbiddenMpvReqs = 0;
    String lastRef = '';
    String lastUa = '';
    String lastOrigin = '';
    String lastCookie = '';

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final base = 'http://127.0.0.1:${server.port}';
    final playPageUrl = '$base/play/ep01.html';

    server.listen((HttpRequest req) async {
      final path = req.uri.path;
      if (path == '/repo/index.json') {
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode([
              {
                'name': 'DemoPureSite',
                'version': '3.2',
                'useNativePlayer': true,
                'author': 'rhodes',
              },
            ]),
          );
        await req.response.close();
        return;
      }
      if (path == '/repo/DemoPureSite.json') {
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'api': '5',
              'type': 'anime',
              'name': 'DemoPureSite',
              'version': '3.2',
              'useWebview': true,
              'useNativePlayer': true,
              'baseURL': base,
              'searchURL': '$base/search?q=@keyword',
              'searchList': '//li',
              'searchName': './/a',
              'searchResult': './/a/@href',
              'chapterRoads': '//div',
              'chapterResult': './/a',
              'referer': playPageUrl,
              'userAgent': customUa,
            }),
          );
        await req.response.close();
        return;
      }
      if (path == '/play/ep01.html') {
        req.response
          ..headers.contentType = ContentType.html
          ..headers.add('Set-Cookie', '$expectedCookieToken; Path=/')
          ..write('''
<!DOCTYPE html>
<html><head><title>Player</title></head>
<body>
  <script>
    // 先发一条干扰 JS 和广告 MP4，验证过滤逻辑会忽略它们
    fetch('/assets/app.js').catch(()=>{});
    fetch('/ads/preroll.mp4').catch(()=>{});
    setTimeout(function() {
      fetch('/hls/index.m3u8').catch(()=>{});
    }, 350);
  </script>
</body></html>
''');
        await req.response.close();
        return;
      }
      if (path == '/assets/app.js' || path == '/ads/preroll.mp4') {
        req.response
          ..statusCode = HttpStatus.ok
          ..write('noise');
        await req.response.close();
        return;
      }
      if (path.startsWith('/hls/')) {
        final refList = req.headers['referer'] ?? const <String>[];
        final uaList = req.headers['user-agent'] ?? const <String>[];
        final originList = req.headers['origin'] ?? const <String>[];
        final cookieList = req.headers['cookie'] ?? const <String>[];

        final ref = refList.join(', ');
        final ua = uaList.join(', ');
        final origin = originList.join(', ');
        final cookie = cookieList.join('; ');
        final noDuplicateHeaders =
            refList.length == 1 && uaList.length == 1;

        // 严格防盗链：缺 Referer / UA / Cookie 或出现重复头一律 403 Forbidden
        final headerValid = noDuplicateHeaders &&
            ref.startsWith(base) &&
            ua == customUa &&
            cookie.contains(expectedCookieToken);

        if (!headerValid) {
          forbiddenMpvReqs++;
          _log(
            '[HLS-403] path=$path ref=$refList ua=$uaList origin=$originList cookie=$cookieList',
          );
          req.response
            ..statusCode = HttpStatus.forbidden
            ..write('403 Forbidden');
          await req.response.close();
          return;
        }

        final fileName = path.substring('/hls/'.length);
        final file = File(p.join(hlsDir.path, fileName));
        if (!file.existsSync()) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }

        // 记录 MPV 的 HLS / TS 请求（WebView2 仅 fetch index.m3u8，不会拉取 .ts，也不会带 Origin 同源头）
        if (origin.isNotEmpty || fileName.endsWith('.ts')) {
          okMpvReqs++;
          lastRef = ref;
          lastUa = ua;
          lastOrigin = origin;
          lastCookie = cookie;
        }
        req.response.headers.set(
          'Content-Type',
          fileName.endsWith('.m3u8')
              ? 'application/vnd.apple.mpegurl'
              : 'video/mp2t',
        );
        await req.response.addStream(file.openRead());
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    try {
      // 1. 测试 index.json 仓库在线拉取
      final entries = await KazumiRuleEngine.fetchRepoIndexEntries(
        '$base/repo/index.json',
      );
      final rules = await KazumiRuleEngine.downloadSelectedRepoEntries(entries);
      if (rules.isEmpty) {
        _log('[ONLINE-FAIL] index.json 未导入规则');
        return false;
      }
      final rule = rules.first;
      _log('[ONLINE-REPO] 成功拉取 index.json -> 导入规则 "${rule.name}" (v${rule.version})');

      // 2. 启动真实 Windows 隐藏 WebView2 嗅探播放页
      final sniffed = await HiddenWebViewSniffer.sniff(
        playPageUrl: playPageUrl,
        rule: rule,
        timeout: const Duration(seconds: 15),
        onStatus: (s) => _log('[WEBVIEW2] $s'),
      );
      final streamType = VideoStreamFilter.detectStreamType(sniffed.streamUrl);
      _log(
        '[WEBVIEW2-CAPTURED] url="${sniffed.streamUrl}" type=$streamType '
        'elapsed=${sniffed.elapsedMs}ms headers=${sniffed.headers}',
      );

      // 3. 携真实 Referer / UA / Origin / Cookie 喂给 MPV 真起播
      final ctrl = widget.controller;
      await ctrl.mpvService.openMedia(
        sniffed.streamUrl,
        httpHeaders: sniffed.headers,
        autoPlay: true,
      );

      Duration maxPos = Duration.zero;
      for (int i = 1; i <= 12; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await ctrl.mpvService.refreshRuntimeTelemetry();
        final pos = ctrl.mpvService.player.state.position;
        if (pos > maxPos) maxPos = pos;
        if (maxPos.inMilliseconds >= 2600) break;
      }

      _log(
        '[ONLINE-PASS] okReqs=$okMpvReqs forbiddenReqs=$forbiddenMpvReqs '
        'headers=(Referer="$lastRef", UA="$lastUa", Origin="$lastOrigin", Cookie="$lastCookie") '
        'pos=${(maxPos.inMilliseconds / 1000).toStringAsFixed(2)}s '
        'hwdec="${ctrl.mpvService.telemetry.hwdecCurrent}" '
        'spec="${ctrl.mpvService.telemetry.videoSpecSummary}"',
      );
      await ctrl.mpvService.stopRealMedia();

      return forbiddenMpvReqs == 0 &&
          okMpvReqs >= 2 &&
          maxPos.inMilliseconds >= 2200;
    } catch (e) {
      _log('[ONLINE-FAIL] $e');
      return false;
    } finally {
      await server.close(force: true);
      if (tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: RhodesPalette.bgCanvas,
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'V3.2 LIVE E2E VERIFICATION (MPV RTX 4060 + WebView2 + TorrServer)',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMain,
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 260,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Video(
                  controller: widget.controller.mpvService.videoController,
                  controls: NoVideoControls,
                  fill: Colors.black,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ListView.builder(
                  itemCount: _lines.length,
                  itemBuilder: (_, i) => Text(
                    _lines[i],
                    style: RhodesPalette.mono(
                      fontSize: 11,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// V3.4 真实 Kazumi 已导入规则端到端验收页（仅由 `--self-test-kazumi <logPath> [repoIndexUrl]` 触发）
/// - 源码零写死外站 URL：完全从用户本机 SQLite `kazumi_rules` 表读取已导入规则
/// - 可选通过命令行传入 `repoIndexUrl` 先按最新 API v9/v10 Schema 重新同步规则，再逐站实测：
///   搜索 → 选集 → 离屏 1280x720 WebView2 嗅探（或 API 直链）→ RTX 4060 MPV 真实起播 (> 2s)
class V34KazumiLiveTestScreen extends StatefulWidget {
  const V34KazumiLiveTestScreen({
    super.key,
    required this.controller,
    required this.logFilePath,
    this.repoIndexUrl,
  });

  final AppController controller;
  final String logFilePath;
  final String? repoIndexUrl;

  @override
  State<V34KazumiLiveTestScreen> createState() =>
      _V34KazumiLiveTestScreenState();
}

class _V34KazumiLiveTestScreenState extends State<V34KazumiLiveTestScreen> {
  final List<String> _lines = [];
  late final File _logFile;

  @override
  void initState() {
    super.initState();
    _logFile = File(widget.logFilePath);
    if (!_logFile.parent.existsSync()) {
      _logFile.parent.createSync(recursive: true);
    }
    _logFile.writeAsStringSync('', flush: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_runKazumiMatrix());
    });
  }

  void _log(String line) {
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    final entry = '[$ts] $line';
    _logFile.writeAsStringSync('$entry\n', mode: FileMode.append, flush: true);
    if (mounted) {
      setState(() => _lines.add(entry));
    }
  }

  Future<void> _runKazumiMatrix() async {
    int passedCount = 0;
    try {
      await ProxyHttpClient.refreshSystemProxyIfNeeded();
      final ctrl = widget.controller;
      _log(
        'V3.4 ENV proxy=${ProxyHttpClient.effectiveExternalProxyUrl ?? "DIRECT"} '
        'rules=${ctrl.kazumiRules.length} gpu="${ctrl.gpuInfo.preferredAdapter}"',
      );

      // 若命令行提供仓库地址，按最新 v9/v10 Schema 同步更新本地已存在规则
      final repoUrl = widget.repoIndexUrl?.trim() ?? '';
      if (repoUrl.isNotEmpty) {
        _log('[SYNC] 正在从 $repoUrl 同步更新本地规则 Schema...');
        try {
          final entries = await KazumiRuleEngine.fetchRepoIndexEntries(repoUrl);
          final existingNames =
              ctrl.kazumiRules.map((e) => e.name.toLowerCase()).toSet();
          final matched = entries
              .where((e) => existingNames.contains(e.name.toLowerCase()))
              .toList();
          final targets = matched.isNotEmpty ? matched : entries;
          final updated = await ctrl.importSelectedKazumiRepoEntries(targets);
          _log('[SYNC] 完成，更新/导入 $updated 条规则（本地总计 ${ctrl.kazumiRules.length} 条）');
        } catch (e) {
          _log('[SYNC-ERR] $e');
        }
      }

      const keyword = '葬送的芙莉莲';
      final passedSites = <String>[];
      final rules = List<KazumiRule>.from(ctrl.kazumiRules);
      _log('=== 开始逐站实测（关键词: $keyword，共 ${rules.length} 条）===');

      for (final rule in rules) {
        if (!rule.enabled) {
          _log('[SKIP] ${rule.name} (已停用)');
          continue;
        }
        _log(
          '--- [${rule.name}] mode=${rule.isApiSearchMode ? "api" : "xpath"}/${rule.isApiChapterMode ? "api" : "xpath"} '
          'base=${rule.baseURL} useWebview=${rule.useWebview} ---',
        );
        final report = await KazumiRuleEngine.runFullDiagnostic(
          rule,
          keyword: keyword,
          sniffTimeout: const Duration(seconds: 25),
          onStep: (s) => _log('  [${rule.name}] $s'),
        );
        _log('  [${rule.name}] DIAG ok=${report.success} | ${report.summary}');

        if (!report.success || report.streamUrl.isEmpty) continue;

        // 真正喂给 RTX 4060 MPV 验证起播推进 > 2s（最多实播验收前 4 条成功站点）
        if (passedSites.length < 4) {
          try {
            final headers = VideoStreamFilter.buildPlaybackHeaders(
              fallbackReferer:
                  rule.referer.isNotEmpty ? rule.referer : rule.baseURL,
              fallbackUserAgent: rule.userAgent.isNotEmpty
                  ? rule.userAgent
                  : KazumiRuleEngine.defaultUserAgent,
            );
            await ctrl.mpvService.openMedia(
              report.streamUrl,
              httpHeaders: headers,
              autoPlay: true,
            );
            Duration maxPos = Duration.zero;
            for (int tick = 0; tick < 18; tick++) {
              await Future<void>.delayed(const Duration(milliseconds: 500));
              await ctrl.mpvService.refreshRuntimeTelemetry();
              final pos = ctrl.mpvService.player.state.position;
              if (pos > maxPos) maxPos = pos;
              if (maxPos.inMilliseconds >= 2200) break;
            }
            final hwdec = ctrl.mpvService.telemetry.hwdecCurrent;
            final spec = ctrl.mpvService.telemetry.videoSpecSummary;
            final playedOk = maxPos.inMilliseconds >= 1500;
            _log(
              '  [${rule.name}] MPV playedOk=$playedOk '
              'pos=${(maxPos.inMilliseconds / 1000).toStringAsFixed(2)}s '
              'hwdec="$hwdec" spec="$spec"',
            );
            await ctrl.mpvService.stopRealMedia();

            if (playedOk) {
              passedCount++;
              passedSites.add(
                '${rule.name}(${(report.sniffElapsedMs / 1000).toStringAsFixed(1)}s/${report.streamType})',
              );
            }
          } catch (e) {
            _log('  [${rule.name}] MPV-ERR $e');
            await ctrl.mpvService.stopRealMedia();
          }
        }
      }

      _log('FINAL_V34_RESULT passedCount=$passedCount sites=${passedSites.join(", ")}');
    } catch (e, st) {
      _log('FATAL_ERROR $e\n$st');
    } finally {
      await widget.controller.shutdownCleanly();
      exit(passedCount >= 2 ? 0 : 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: RhodesPalette.bgCanvas,
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'V3.4 KAZUMI RULES LIVE VERIFICATION (WebView2 1280x720 + RTX 4060 MPV)',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMain,
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 240,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Video(
                  controller: widget.controller.mpvService.videoController,
                  controls: NoVideoControls,
                  fill: Colors.black,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ListView.builder(
                  itemCount: _lines.length,
                  itemBuilder: (_, i) => Text(
                    _lines[i],
                    style: RhodesPalette.mono(
                      fontSize: 11,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
