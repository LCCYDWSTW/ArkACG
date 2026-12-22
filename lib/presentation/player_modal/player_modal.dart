import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/kazumi/kazumi_rule.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/services/magnet_source_resolver.dart';
import '../../core/streaming/torrserver_manager.dart';
import '../../domain/models/anime_models.dart';

enum PlayerSourceMode { online, bt, local }

/// V3.1 精修独立播放页（16:9 圆角视频卡片 + 上下同宽模块化双栏布局）：
/// - 52px 罗德岛磨砂顶栏：左「← 返回 + 标题 + 硬件徽章」| 中 Expanded 拖动区 | 右严格贴边的 `- □ ×`
/// - 全页延续罗德岛浅灰画布（零全宽纯黑侧边），统一居中 `stageWidth` 保证上下左右 100% 笔直对齐
/// - 上方：严格 16:9 圆角悬浮视频卡片 + 自动淡出深色毛玻璃底栏 HUD + 纯黑真全屏影院模式（ESC 优先退出）
/// - 下方：
///   1. 紧凑抬头条（标题/评分/元信息 + 分段控制器 `在线纯净源 | 高清 BT | 本地直读`）
///   2. 65% / 35% 响应式双栏卡片（左：片源与选集主卡；右：字幕与播控四段工具卡；< 840px 自动竖排）
class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.controller,
    required this.item,
    this.initialVideoPath,
    required this.onBack,
    required this.onOpenRuleManager,
    required this.onShowToast,
    required this.onMinimizeWindow,
    required this.onToggleMaximizeWindow,
    required this.onCloseApp,
    required this.isWindowMaximized,
  });

  final AppController controller;
  final AnimeShowcaseItem item;
  final String? initialVideoPath;
  final VoidCallback onBack;
  final VoidCallback onOpenRuleManager;
  final ValueChanged<String> onShowToast;
  final VoidCallback onMinimizeWindow;
  final VoidCallback onToggleMaximizeWindow;
  final VoidCallback onCloseApp;
  final bool isWindowMaximized;

  @override
  State<PlayerPage> createState() => PlayerPageState();
}

class PlayerPageState extends State<PlayerPage> {
  late PlayerSourceMode _sourceMode;
  late int _activeEp;
  bool _t2sEnabled = false;
  bool _cinemaMode = false;
  bool _isRealMedia = false;

  // Player controls & auto-fade HUD state
  double _volume = 100.0;
  bool _muted = false;
  double _playbackRate = 1.0;
  bool _hudVisible = true;
  Timer? _hudHideTimer;
  bool _isDropHovering = false;

  // Pipeline status & error (never silent)
  String _pipelineStatus = '准备就绪';
  String? _pipelineError;
  bool _isBusy = false;

  // ==================== Mode 1: Online Pure Kazumi Rules ====================
  int _selectedRuleIndex = 0;
  List<KazumiSearchHit> _onlineHits = const [];
  int _selectedHitIndex = 0;
  List<KazumiChapterRoad> _onlineRoads = const [];
  int _selectedRoadIndex = 0;
  int _selectedChunkIndex = 0; // 24集分段折叠
  String? _activeOnlinePlayPageUrl;

  // ==================== Mode 2: BT TorrServer ====================
  String _btCategory = 'best'; // 'best' | 'bd' | 'webdl' | 'batch'
  bool _btDetailsExpanded = false; // 原始磁力明细默认折叠
  List<TorrentSourceCandidate> _btCandidates = const [];
  String _btUsedQuery = '';
  String? _activeTorrHash;
  TorrServerStreamInfo? _activeTorrStreamInfo;
  TorrentSourceCandidate? _activeBtCandidate;
  String? _lockedBtSubGroup;
  String? _lockedBtSubtitleTag;
  String? _lockedBtReleaseType;
  String? _lockedBtResolution;
  int _btChunkIndex = 0;
  TorrServerLiveStats? _liveStats;

  // ==================== Mode 3: Local Direct ====================
  List<MediaStream> _localStreams = const [];

  // MPV streams
  Timer? _persistTimer;
  Timer? _statsTimer;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<Tracks>? _tracksSub;

  bool _realPlaying = false;
  bool _isMpvBuffering = false;
  Duration _realPos = Duration.zero;
  Duration _realDur = const Duration(seconds: 1440);
  Tracks _tracks = const Tracks();
  String? _selectedSubKey;
  String? _selectedAudioId;
  List<SubtitleTrackModel> _dbExternalSubs = const [];

  /// 供顶层键盘监听调用：若处于全屏纯黑影院模式，先退出影院模式；否则保存进度并退出播放页
  bool handleEscapeKey() {
    if (_cinemaMode) {
      unawaited(_toggleCinemaMode(false));
      return true;
    }
    unawaited(_handleBack());
    return true;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerUpdated);

    _activeEp = widget.item.lastEpisodeNumber;
    _t2sEnabled = widget.controller.settings.defaultT2sEnabled;

    _sourceMode = widget.initialVideoPath != null
        ? PlayerSourceMode.local
        : PlayerSourceMode.online;

    _bindMpvStreams();
    _bootstrapInitialMode();

    _persistTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistCurrentProgress();
    });

    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted) return;
      if (_isRealMedia) {
        await widget.controller.mpvService.refreshRuntimeTelemetry();
      }
      if (_activeTorrHash != null) {
        final stats = await widget.controller.torrServer
            .fetchLiveStats(_activeTorrHash!);
        if (mounted && stats != null) {
          setState(() => _liveStats = stats);
        }
      } else if (mounted && _isRealMedia) {
        setState(() {});
      }
    });
  }

  void _onControllerUpdated() {
    if (mounted) setState(() {});
  }

  void _bumpHudVisibility() {
    if (!_hudVisible) {
      setState(() => _hudVisible = true);
    }
    _hudHideTimer?.cancel();
    if (_isRealMedia && _realPlaying) {
      _hudHideTimer = Timer(const Duration(seconds: 3), () {
        if (mounted && _isRealMedia && _realPlaying) {
          setState(() => _hudVisible = false);
        }
      });
    }
  }

  void _bindMpvStreams() {
    final player = widget.controller.mpvService.player;
    _playingSub = player.stream.playing.listen((v) {
      if (mounted) {
        setState(() {
          _realPlaying = v;
          if (v) _pipelineError = null;
        });
        if (v) {
          _bumpHudVisibility();
        } else {
          _hudHideTimer?.cancel();
          if (!_hudVisible) setState(() => _hudVisible = true);
        }
      }
    });
    _bufferingSub = player.stream.buffering.listen((b) {
      if (mounted) setState(() => _isMpvBuffering = b);
    });
    _errorSub = player.stream.error.listen((err) {
      if (mounted && err.trim().isNotEmpty) {
        setState(() {
          _pipelineError = 'MPV 播放异常：$err';
          _pipelineStatus = 'MPV 播放出错（可切换线路重试）';
        });
      }
    });
    _posSub = player.stream.position.listen((d) {
      if (mounted) setState(() => _realPos = d);
    });
    _durSub = player.stream.duration.listen((d) {
      if (mounted && d.inSeconds > 0) setState(() => _realDur = d);
    });
    _tracksSub = player.stream.tracks.listen((t) {
      if (mounted) setState(() => _tracks = t);
    });
  }

  Future<void> _bootstrapInitialMode() async {
    await _loadSavedSubtitlesAndLocalStreams();
    if (widget.initialVideoPath != null) {
      await _openLocalMedia(widget.initialVideoPath!);
      return;
    }

    if (_sourceMode == PlayerSourceMode.online) {
      final rules = widget.controller.enabledKazumiRules;
      if (rules.isNotEmpty) {
        await _loadOnlineRuleAt(0);
      } else {
        setState(() {
          _pipelineStatus = '等待导入 Kazumi 规则，或切换至高清 BT / 本地直读';
        });
      }
    }
  }

  Future<void> _loadSavedSubtitlesAndLocalStreams() async {
    final streams = await widget.controller.db
        .getStreamsForWorkEpisode(widget.item.work.id, _activeEp);
    final subs = await widget.controller.db
        .getSubtitlesForWorkEpisode(widget.item.work.id, _activeEp);
    if (mounted) {
      setState(() {
        _localStreams = streams;
        _dbExternalSubs = subs;
      });
    }
  }

  // ==================== MODE 1: KAZUMI ONLINE PURE RULES ====================

  Future<void> _loadOnlineRuleAt(int ruleIdx) async {
    final rules = widget.controller.enabledKazumiRules;
    if (rules.isEmpty || ruleIdx < 0 || ruleIdx >= rules.length) return;

    final rule = rules[ruleIdx];
    setState(() {
      _selectedRuleIndex = ruleIdx;
      _onlineHits = const [];
      _onlineRoads = const [];
      _selectedHitIndex = 0;
      _selectedRoadIndex = 0;
      _selectedChunkIndex = 0;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在规则「${rule.name}」中检索...';
    });

    try {
      final hits = await widget.controller.searchOnlineWithKazumiRule(
        rule: rule,
        work: widget.item.work,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );

      if (!mounted) return;
      if (hits.isEmpty) {
        setState(() {
          _isBusy = false;
          _pipelineStatus = '规则「${rule.name}」未搜到该番剧，可换规则或切高清 BT';
        });
        return;
      }

      setState(() {
        _onlineHits = hits;
        _selectedHitIndex = 0;
        _pipelineStatus = '已命中「${hits.first.title}」，正在解析线路与选集...';
      });

      await _loadRoadsForHit(rule, hits.first);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '规则「${rule.name}」搜索失败：$e';
          _pipelineStatus = '在线检索失败，可切换其他规则';
        });
      }
    }
  }

  Future<void> _loadRoadsForHit(KazumiRule rule, KazumiSearchHit hit) async {
    setState(() {
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在解析「${hit.title}」的线路与选集...';
    });
    try {
      final roads = await widget.controller.fetchOnlineRoads(
        rule: rule,
        detailUrl: hit.detailUrl,
      );
      if (!mounted) return;
      setState(() {
        _onlineRoads = roads;
        _selectedRoadIndex = 0;
        _selectedChunkIndex = 0;
        _isBusy = false;
        _pipelineStatus = roads.isEmpty
            ? '未解析出选集，请检查规则 chapterRoads XPath'
            : '已就绪 · ${roads.length} 条线路，共 ${roads.first.chapters.length} 集';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '拉取选集失败：$e';
          _pipelineStatus = '详情页解析失败';
        });
      }
    }
  }

  Future<void> _playOnlineChapter(KazumiChapter chapter) async {
    final rules = widget.controller.enabledKazumiRules;
    if (rules.isEmpty || _selectedRuleIndex >= rules.length) return;
    final rule = rules[_selectedRuleIndex];

    await _persistCurrentProgress();
    setState(() {
      _activeEp = chapter.index;
      _activeOnlinePlayPageUrl = chapter.playPageUrl;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus =
          '正在后台嗅探第 ${chapter.index.toString().padLeft(2, '0')} 集...';
    });

    try {
      if (_activeTorrHash != null) {
        await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
        _activeTorrHash = null;
        _activeTorrStreamInfo = null;
        _activeBtCandidate = null;
        _liveStats = null;
      }

      final sniffed = await widget.controller.sniffOnlineChapter(
        rule: rule,
        playPageUrl: chapter.playPageUrl,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );

      final savedProg = await widget.controller.db
          .getWatchProgress(widget.item.work.id, _activeEp);
      final resumeSec = savedProg?.positionSeconds ?? 0;

      if (mounted) {
        setState(() {
          _isRealMedia = true;
          _pipelineStatus =
              '已捕获纯净流 (${sniffed.elapsedMs}ms)，MPV 正在起播...';
        });
      }

      await widget.controller.mpvService.openMedia(
        sniffed.streamUrl,
        httpHeaders: sniffed.headers,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );

      await _loadSavedSubtitlesAndLocalStreams();
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineStatus = '在线纯净源 · ${rule.name} · ${chapter.title}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = '第 ${chapter.index} 集嗅探/起播失败：$e';
          _pipelineStatus = '嗅探失败，可点击切换下一线路/规则';
        });
      }
    }
  }

  Future<void> _switchToNextOnlineRoute() async {
    if (_onlineRoads.length > 1 &&
        _selectedRoadIndex + 1 < _onlineRoads.length) {
      setState(() {
        _selectedRoadIndex++;
        _selectedChunkIndex = 0;
        _pipelineError = null;
        _pipelineStatus = '已切换至 ${_onlineRoads[_selectedRoadIndex].roadName}';
      });
      return;
    }
    final rules = widget.controller.enabledKazumiRules;
    if (rules.length > 1) {
      final nextIdx = (_selectedRuleIndex + 1) % rules.length;
      await _loadOnlineRuleAt(nextIdx);
      return;
    }
    widget.onShowToast('暂无更多可用线路，可切换高清 BT 或导入更多规则');
  }

  // ==================== MODE 2: BT TORRSERVER ====================

  int _computeBtEpisodeCount() {
    int maxEp = widget.item.work.totalEpisodes.clamp(1, 200);
    for (final c in _btCandidates) {
      if (!c.isBatchPack && c.episodeNumber != null && c.episodeNumber! > maxEp) {
        maxEp = c.episodeNumber!;
      }
      if (c.isBatchPack &&
          c.episodeRangeEnd != null &&
          c.episodeRangeEnd! > maxEp &&
          c.episodeRangeEnd! <= 200) {
        maxEp = c.episodeRangeEnd!;
      }
    }
    final activeFiles = _activeTorrStreamInfo?.videoFiles ?? const [];
    for (final f in activeFiles) {
      if (f.episodeNumber != null &&
          f.episodeNumber! > maxEp &&
          f.episodeNumber! <= 200) {
        maxEp = f.episodeNumber!;
      }
    }
    return maxEp.clamp(1, 200);
  }

  Future<void> _selectFixedBtGroup(String? subGroup) async {
    if (subGroup == null || subGroup.trim().isEmpty) {
      setState(() {
        _lockedBtSubGroup = null;
        _lockedBtSubtitleTag = null;
        _lockedBtReleaseType = null;
        _lockedBtResolution = null;
        _pipelineStatus = '已取消固定片源，恢复全部字幕组优选';
      });
      widget.onShowToast('已取消固定片源');
      return;
    }

    final key = subGroup.trim().toLowerCase();
    final groupItems = _btCandidates
        .where((c) => c.subGroup.trim().toLowerCase() == key)
        .toList();
    final pickedForCurrent = MagnetSourceResolver.pickBestFromLockedGroup(
      _btCandidates,
      lockedSubGroup: subGroup,
      episode: _activeEp,
    );
    final seed = pickedForCurrent ??
        (groupItems.isNotEmpty
            ? (List<TorrentSourceCandidate>.from(groupItems)
                  ..sort((a, b) => b.priorityScore.compareTo(a.priorityScore)))
                .first
            : null);

    setState(() {
      _lockedBtSubGroup = subGroup;
      _lockedBtSubtitleTag = seed?.subtitleTag;
      _lockedBtReleaseType = seed?.releaseType;
      _lockedBtResolution = seed?.resolution;
      _pipelineStatus = '已锁定固定片源：$subGroup（切集始终保持此字幕组）';
    });
    widget.onShowToast('已锁定固定片源：$subGroup');

    if (pickedForCurrent != null &&
        _activeBtCandidate?.subGroup.trim().toLowerCase() != key) {
      await _playBtCandidate(
        pickedForCurrent,
        targetEpisodeOverride: _activeEp,
      );
    }
  }

  Future<void> _switchBtEpisode(int ep, {bool autoPlay = true}) async {
    await _persistCurrentProgress();
    if (!mounted) return;
    setState(() {
      _activeEp = ep;
      _btChunkIndex = (ep - 1) ~/ 24;
      _pipelineError = null;
    });

    // 1. 快路径：若当前已加载多集/合集种子，直接秒切同 hash 下目标集数的 file_id 流地址
    final currentStream = _activeTorrStreamInfo;
    if (currentStream != null && currentStream.videoFiles.length > 1) {
      final nextStream = TorrServerManager.buildStreamForEpisodeInActiveTorrent(
        currentStream,
        ep,
      );
      if (nextStream != null) {
        final savedProg = await widget.controller.db
            .getWatchProgress(widget.item.work.id, ep);
        final resumeSec = savedProg?.positionSeconds ?? 0;
        await widget.controller.mpvService.openMedia(
          nextStream.streamUrl,
          startPositionSeconds: resumeSec,
          autoPlay: true,
        );
        if (!mounted) return;
        setState(() {
          _activeTorrStreamInfo = nextStream;
          _isRealMedia = true;
          _pipelineStatus =
              '已秒切合集内第 ${ep.toString().padLeft(2, '0')} 集 · ${nextStream.fileName}';
        });
        widget.onShowToast('已秒切第 ${ep.toString().padLeft(2, '0')} 集');
        return;
      }
    }

    // 2. 确保候选列表已拉取
    if (_btCandidates.isEmpty) {
      await _searchBtSources();
      if (!mounted) return;
    }

    // 3. 固定片源锁定路径：优先当前版本大类内的该字幕组，若无则回退同字幕组全集包/其他规格，绝不静默跳组
    final lockedGroup = _lockedBtSubGroup;
    if (lockedGroup != null && lockedGroup.isNotEmpty) {
      final categoryPool =
          MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
      final lockedPick = MagnetSourceResolver.pickBestFromLockedGroup(
            categoryPool,
            lockedSubGroup: lockedGroup,
            episode: ep,
            preferredSubtitleTag: _lockedBtSubtitleTag,
            preferredReleaseType: _lockedBtReleaseType,
            preferredResolution: _lockedBtResolution,
          ) ??
          MagnetSourceResolver.pickBestFromLockedGroup(
            _btCandidates,
            lockedSubGroup: lockedGroup,
            episode: ep,
            preferredSubtitleTag: _lockedBtSubtitleTag,
            preferredReleaseType: _lockedBtReleaseType,
            preferredResolution: _lockedBtResolution,
          );
      if (lockedPick != null) {
        if (autoPlay) {
          await _playBtCandidate(lockedPick, targetEpisodeOverride: ep);
        } else {
          setState(() {
            _pipelineStatus =
                '固定片源「$lockedGroup」已定位 EP.${ep.toString().padLeft(2, '0')}';
          });
        }
        return;
      }

      setState(() {
        _pipelineStatus =
            '固定片源「$lockedGroup」暂未收录 EP.${ep.toString().padLeft(2, '0')}（可点击上方切换其他字幕组）';
      });
      widget.onShowToast(
        '「$lockedGroup」暂无 EP.${ep.toString().padLeft(2, '0')}',
      );
      return;
    }

    // 4. 未锁定时的默认优选路径：按当前版本大类与目标集数重排匹配并直接起播
    final baseList =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final matched = MagnetSourceResolver.rankAndFilterForEpisode(
      baseList.isNotEmpty ? baseList : _btCandidates,
      episode: ep,
      preferredSubGroup: _activeBtCandidate?.subGroup,
      onlyMatching: true,
    );

    if (matched.isNotEmpty && matched.first.matchesEpisode(ep)) {
      if (autoPlay) {
        await _playBtCandidate(matched.first, targetEpisodeOverride: ep);
      } else {
        setState(() {
          _pipelineStatus =
              '已切换至第 ${ep.toString().padLeft(2, '0')} 集（共匹配 ${matched.length} 条源）';
        });
      }
      return;
    }

    setState(() {
      _pipelineStatus =
          '当前 BT 列表中暂未找到第 ${ep.toString().padLeft(2, '0')} 集，可点「重新检索」或切换其他源';
    });
    widget.onShowToast('当前列表暂无 EP.${ep.toString().padLeft(2, '0')}，已展示全部片源');
  }

  void _selectBtCategory(String category) {
    if (_btCategory == category) return;
    final filtered = MagnetSourceResolver.filterByCategory(
      _btCandidates,
      category,
    );
    final groups = MagnetSourceResolver.summarizeSourceGroups(filtered);
    setState(() {
      _btCategory = category;
      final currentKey = _lockedBtSubGroup?.trim().toLowerCase();
      final stillExists = currentKey != null &&
          groups.any((g) => g.subGroup.trim().toLowerCase() == currentKey);
      if (!stillExists) {
        if (groups.isNotEmpty) {
          final top = groups.first;
          _lockedBtSubGroup = top.subGroup;
          _lockedBtSubtitleTag = top.representative.subtitleTag;
          _lockedBtReleaseType = top.representative.releaseType;
          _lockedBtResolution = top.representative.resolution;
        } else {
          _lockedBtSubGroup = null;
          _lockedBtSubtitleTag = null;
          _lockedBtReleaseType = null;
          _lockedBtResolution = null;
        }
      }
    });
  }

  String _btCategoryLabel(String category) => switch (category) {
        'bd' => 'BD 蓝光原盘压制',
        'webdl' => 'WEB-DL 1080p',
        'batch' => '全集打包',
        _ => '综合最佳（推荐）',
      };

  Future<void> _searchBtSources() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus = '正在检索高清简中 BT 磁力源...';
    });
    try {
      final res = await widget.controller.searchTorrentSources(
        work: widget.item.work,
        targetEpisode: _activeEp,
        onProgress: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );
      if (mounted) {
        final groups =
            MagnetSourceResolver.summarizeSourceGroups(res.candidates);
        final curLockedKey = _lockedBtSubGroup?.trim().toLowerCase();
        final lockedValid = curLockedKey != null &&
            groups.any((g) => g.subGroup.trim().toLowerCase() == curLockedKey);

        setState(() {
          _btCandidates = res.candidates;
          _btUsedQuery = res.usedQuery;
          _isBusy = false;
          // 检索后默认自动选中口碑与评分最高的一组作为固定路线，直接点集数即可连播
          if (!lockedValid && groups.isNotEmpty) {
            final top = groups.first;
            _lockedBtSubGroup = top.subGroup;
            _lockedBtSubtitleTag = top.representative.subtitleTag;
            _lockedBtReleaseType = top.representative.releaseType;
            _lockedBtResolution = top.representative.resolution;
          }
          _pipelineStatus = res.candidates.isEmpty
              ? '关键词「${res.usedQuery}」未找到 BT 源'
              : '已合并去重为 ${res.candidates.length} 条唯一片源（已自动推荐路线：${_lockedBtSubGroup ?? '全部'}）';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = 'BT 检索失败：$e';
        });
      }
    }
  }

  Future<void> _playBtCandidate(
    TorrentSourceCandidate c, {
    int? targetEpisodeOverride,
  }) async {
    if (_isBusy) return;
    final epToPlay = targetEpisodeOverride ??
        (!c.isBatchPack && c.episodeNumber != null
            ? c.episodeNumber!
            : _activeEp);

    setState(() {
      _activeEp = epToPlay;
      _btChunkIndex = (epToPlay - 1) ~/ 24;
      _isBusy = true;
      _pipelineError = null;
      _pipelineStatus =
          '正在为第 ${epToPlay.toString().padLeft(2, '0')} 集连接 127.0.0.1 TorrServer...';
    });
    try {
      if (_activeTorrHash != null) {
        await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
        _activeTorrHash = null;
        _activeTorrStreamInfo = null;
      }
      final streamInfo = await widget.controller.resolveTorrServerStream(
        candidate: c,
        targetEpisode: epToPlay,
        onStatus: (s) {
          if (mounted) setState(() => _pipelineStatus = s);
        },
      );
      final savedProg = await widget.controller.db
          .getWatchProgress(widget.item.work.id, epToPlay);
      final resumeSec = savedProg?.positionSeconds ?? 0;

      if (mounted) {
        setState(() {
          _activeTorrHash = streamInfo.hash;
          _activeTorrStreamInfo = streamInfo;
          _activeBtCandidate = c;
          // 播放某条 BT 片源时自动锁定该字幕组及语言/画质偏好，后续切集始终沿用此固定片源
          _lockedBtSubGroup = c.subGroup;
          _lockedBtSubtitleTag = c.subtitleTag;
          _lockedBtReleaseType = c.releaseType;
          _lockedBtResolution = c.resolution;
          _isRealMedia = true;
          _pipelineStatus =
              'TorrServer 起流中 (${streamInfo.formattedSize})...';
        });
      }

      await widget.controller.mpvService.openMedia(
        streamInfo.streamUrl,
        startPositionSeconds: resumeSec,
        autoPlay: true,
      );

      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineStatus =
              'BT 流式播放 · EP.${epToPlay.toString().padLeft(2, '0')} · ${c.subGroup} [${c.subtitleTag}]';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _pipelineError = 'TorrServer 起流失败：$e';
          _pipelineStatus = 'BT 起流失败，可切换其他字幕组';
        });
      }
    }
  }

  // ==================== MODE 3: LOCAL DIRECT ====================

  Future<void> _openLocalMedia(String filePath) async {
    final savedProg = await widget.controller.db
        .getWatchProgress(widget.item.work.id, _activeEp);
    final resumeSec = savedProg?.positionSeconds ?? 0;

    setState(() {
      _sourceMode = PlayerSourceMode.local;
      _pipelineError = null;
      _pipelineStatus = '本地原画直出：${p.basename(filePath)}';
    });

    await widget.controller.mpvService.openMedia(
      filePath,
      startPositionSeconds: resumeSec,
      autoPlay: true,
    );

    final autoSub = _dbExternalSubs.isNotEmpty
        ? _dbExternalSubs.first.filePath
        : widget.controller.attachedLocalSubPath;
    if (autoSub != null && File(autoSub).existsSync()) {
      await widget.controller.mpvService.loadExternalSubtitle(
        autoSub,
        applyT2s: _t2sEnabled,
      );
      _selectedSubKey = 'ext:$autoSub';
    }

    if (mounted) {
      setState(() {
        _isRealMedia = true;
        _pipelineStatus = '本地直读 · ${p.basename(filePath)}';
      });
    }
  }

  Future<void> _handleDroppedLocalFiles(List<XFile> files) async {
    for (final f in files) {
      final ext = p.extension(f.path).toLowerCase();
      if (['.ass', '.ssa', '.srt', '.vtt'].contains(ext)) {
        widget.controller.setAttachedLocalSubtitle(f.path);
        if (_isRealMedia) {
          await widget.controller.mpvService.loadExternalSubtitle(
            f.path,
            applyT2s: _t2sEnabled,
          );
          setState(() => _selectedSubKey = 'ext:${f.path}');
          await widget.controller.refreshCacheStats();
        }
        widget.onShowToast('已挂载拖入字幕：${p.basename(f.path)}');
      } else if (['.mkv', '.mp4', '.webm', '.m4v', '.mov', '.ts', '.m2ts']
          .contains(ext)) {
        await widget.controller.ingestLocalVideoFile(f.path);
        await _loadSavedSubtitlesAndLocalStreams();
        await _openLocalMedia(f.path);
        widget.onShowToast('已加载本地原画：${p.basename(f.path)}');
      }
    }
  }

  Future<void> _pickLocalVideo() async {
    const group = XTypeGroup(
      label: '高清动漫视频',
      extensions: ['mkv', 'mp4', 'webm', 'm4v', 'mov', 'ts', 'm2ts'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.controller.ingestLocalVideoFile(file.path);
    await _loadSavedSubtitlesAndLocalStreams();
    await _openLocalMedia(file.path);
    widget.onShowToast('已加载本地原画：${p.basename(file.path)}');
  }

  Future<void> _pickExternalSubtitle() async {
    const group = XTypeGroup(
      label: 'ASS / SRT 字幕',
      extensions: ['ass', 'ssa', 'srt', 'vtt'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    widget.controller.setAttachedLocalSubtitle(file.path);
    if (_isRealMedia) {
      await widget.controller.mpvService.loadExternalSubtitle(
        file.path,
        applyT2s: _t2sEnabled,
      );
      setState(() => _selectedSubKey = 'ext:${file.path}');
      await widget.controller.refreshCacheStats();
    }
    widget.onShowToast('已挂载外挂字幕：${p.basename(file.path)}');
  }

  Future<void> _toggleT2s() async {
    final next = !_t2sEnabled;
    setState(() => _t2sEnabled = next);
    if (_isRealMedia) {
      final msg =
          await widget.controller.mpvService.setTraditionalToSimplified(next);
      await widget.controller.refreshCacheStats();
      widget.onShowToast(msg);
    } else {
      widget.onShowToast(next ? '一键繁转简已预开启' : '一键繁转简已关闭');
    }
  }

  Future<void> _adjustSubDelay(double delta) async {
    final current = widget.controller.mpvService.subDelaySeconds;
    final next = delta == 0 ? 0.0 : (current + delta);
    await widget.controller.mpvService.setSubDelay(next);
    setState(() {});
    widget.onShowToast(
      '字幕时间轴偏移：${next >= 0 ? '+' : ''}${next.toStringAsFixed(1)}s',
    );
  }

  Future<void> _stepEpisode(int delta) async {
    if (_sourceMode == PlayerSourceMode.online && _onlineRoads.isNotEmpty) {
      final chapters = _onlineRoads[_selectedRoadIndex].chapters;
      final curIdx = chapters.indexWhere((c) => c.index == _activeEp);
      final nextIdx =
          (curIdx < 0 ? 0 : curIdx + delta).clamp(0, chapters.length - 1);
      await _playOnlineChapter(chapters[nextIdx]);
      return;
    }
    if (_sourceMode == PlayerSourceMode.bt) {
      final maxEp = _computeBtEpisodeCount();
      final nextEp = (_activeEp + delta).clamp(1, maxEp);
      if (nextEp == _activeEp) return;
      await _switchBtEpisode(nextEp, autoPlay: true);
      return;
    }
    final maxEp = widget.item.work.totalEpisodes.clamp(1, 999);
    final nextEp = (_activeEp + delta).clamp(1, maxEp);
    if (nextEp == _activeEp) return;
    await _persistCurrentProgress();
    setState(() => _activeEp = nextEp);
    await _loadSavedSubtitlesAndLocalStreams();
  }

  Future<void> _persistCurrentProgress() async {
    if (!_isRealMedia) return;
    final pos = _realPos.inSeconds;
    final dur = _realDur.inSeconds;
    if (pos <= 2) return;
    await widget.controller.saveEpisodeProgress(
      workId: widget.item.work.id,
      episodeNumber: _activeEp,
      positionSeconds: pos,
      durationSeconds: dur > 0 ? dur : 1440,
      releaseType: _sourceMode == PlayerSourceMode.online
          ? '在线纯净源'
          : _btCategoryLabel(_btCategory),
    );
  }

  Future<void> _toggleCinemaMode([bool? force]) async {
    final next = force ?? !_cinemaMode;
    setState(() => _cinemaMode = next);
    _bumpHudVisibility();
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      try {
        final win = WindowManager.instance.getCurrent();
        if (win != null) {
          win.isFullScreen = next;
        }
      } catch (_) {}
    }
  }

  Future<void> _handleBack() async {
    await _persistCurrentProgress();
    if (_cinemaMode) {
      await _toggleCinemaMode(false);
    }
    await widget.controller.mpvService.stopRealMedia();
    if (_activeTorrHash != null) {
      await widget.controller.torrServer.dropTorrent(_activeTorrHash!);
      _activeTorrHash = null;
      _activeTorrStreamInfo = null;
      _activeBtCandidate = null;
      _lockedBtSubGroup = null;
      _lockedBtSubtitleTag = null;
      _lockedBtReleaseType = null;
      _lockedBtResolution = null;
    }
    widget.onBack();
  }

  void _switchSourceMode(PlayerSourceMode mode) {
    if (_sourceMode == mode) return;
    setState(() => _sourceMode = mode);
    if (mode == PlayerSourceMode.online &&
        _onlineRoads.isEmpty &&
        widget.controller.enabledKazumiRules.isNotEmpty) {
      _loadOnlineRuleAt(_selectedRuleIndex);
    } else if (mode == PlayerSourceMode.bt && _btCandidates.isEmpty) {
      _searchBtSources();
    }
  }

  String _fmt(int sec) {
    final s = sec < 0 ? 0 : sec;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  String _shortGpuLabel(String raw) {
    if (raw.toUpperCase().contains('4060')) return 'RTX 4060';
    if (raw.toUpperCase().contains('NVIDIA')) return 'NVIDIA 独显';
    return raw.isNotEmpty ? raw : 'GPU';
  }

  String _currentSubtitleLabel() {
    if (_selectedSubKey == 'off') return '已关闭字幕';
    if (_selectedSubKey != null && _selectedSubKey!.startsWith('ext:')) {
      return p.basename(_selectedSubKey!.substring(4));
    }
    if (widget.controller.attachedLocalSubPath != null) {
      return p.basename(widget.controller.attachedLocalSubPath!);
    }
    if (_selectedSubKey != null && _selectedSubKey!.startsWith('emb:')) {
      final id = _selectedSubKey!.substring(4);
      final found = _tracks.subtitle.where((e) => e.id == id).firstOrNull;
      if (found != null) {
        return '内封 · ${found.title ?? found.language ?? found.id}';
      }
    }
    return '自动匹配内封字幕';
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdated);
    _hudHideTimer?.cancel();
    _persistTimer?.cancel();
    _statsTimer?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _errorSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _tracksSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final telemetry = widget.controller.mpvService.telemetry;
    final gpuShort = _shortGpuLabel(
      telemetry.activeRendererGpu.isNotEmpty
          ? telemetry.activeRendererGpu
          : widget.controller.gpuInfo.preferredAdapter,
    );
    final gpuStatusBadge = '$gpuShort · ${telemetry.hwdecCurrent}';
    final curSec = _realPos.inSeconds;
    final durSec = _realDur.inSeconds.clamp(1, 360000);

    // 1. 真全屏纯黑影院模式（ESC 优先退出）
    if (_cinemaMode) {
      return Material(
        color: RhodesPalette.cinemaBackdrop,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: _buildVideoViewport(
                  curSec: curSec,
                  durSec: durSec,
                  inCinemaMode: true,
                ),
              ),
            ),
            Positioned(
              top: 16,
              left: 20,
              right: 20,
              child: AnimatedOpacity(
                opacity: (!_isRealMedia || !_realPlaying || _hudVisible)
                    ? 1.0
                    : 0.0,
                duration: const Duration(milliseconds: 220),
                child: IgnorePointer(
                  ignoring: _isRealMedia && _realPlaying && !_hudVisible,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: Text(
                          '${widget.item.work.title} · EP.${_activeEp.toString().padLeft(2, '0')} · $gpuStatusBadge',
                          style: RhodesPalette.mono(
                            fontSize: 12,
                            color: Colors.white.withValues(alpha: 0.92),
                          ),
                        ),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor:
                              RhodesPalette.accentCyan.withValues(alpha: 0.18),
                          foregroundColor: RhodesPalette.accentCyan,
                          side: BorderSide(
                            color:
                                RhodesPalette.accentCyan.withValues(alpha: 0.5),
                          ),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () => _toggleCinemaMode(false),
                        icon:
                            const Icon(Icons.fullscreen_exit_rounded, size: 16),
                        label: const Text(
                          '退出纯黑影院 (ESC)',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // 2. 常规播放页：全页统一罗德岛冷浅灰画布 + 严格对齐的 16:9 卡片与下方双栏
    return Material(
      color: RhodesPalette.bgCanvas,
      child: RhodesGlobalCanvas(
        child: Column(
          children: [
            // ==================== 52px 罗德岛磨砂顶栏（窗口钮严格贴右） ====================
            _buildTopBar(gpuStatusBadge),

            // ==================== 居中同宽主内容流（上下 100% 笔直对齐） ====================
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final viewportW = constraints.maxWidth;
                  final viewportH = constraints.maxHeight;
                  final maxVideoH = (viewportH * 0.64).clamp(360.0, 680.0);
                  final availableW = math.max(320.0, viewportW - 64.0);
                  final stageWidth = math.min(
                    availableW,
                    math.min(1220.0, maxVideoH * 16.0 / 9.0),
                  );
                  final isCompact = stageWidth < 840;

                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(0, 18, 0, 44),
                    child: Center(
                      child: SizedBox(
                        width: stageWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 1. 严格 16:9 圆角悬浮视频卡片（零外部黑边）
                            _buildRoundedVideoCard(
                              curSec: curSec,
                              durSec: durSec,
                            ),
                            const SizedBox(height: 16),

                            // 2. 第一行：紧凑番剧抬头条 + 分段片源控制器
                            _buildCompactHeaderCard(isCompact: isCompact),
                            const SizedBox(height: 16),

                            // 3. 第二行：左 65% 片源与选集 / 右 35% 字幕与播控（< 840px 自动堆叠）
                            if (isCompact) ...[
                              _buildLeftSourceAndEpisodesCard(),
                              const SizedBox(height: 16),
                              _buildRightSubtitleAndControlCard(
                                telemetrySpec: telemetry.videoSpecSummary,
                                gpuStatusBadge: gpuStatusBadge,
                              ),
                            ] else
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 65,
                                    child: _buildLeftSourceAndEpisodesCard(),
                                  ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    flex: 35,
                                    child: _buildRightSubtitleAndControlCard(
                                      telemetrySpec: telemetry.videoSpecSummary,
                                      gpuStatusBadge: gpuStatusBadge,
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== 1. 52PX TOP BAR (STRICT RIGHT WINDOW CONTROLS) ====================

  Widget _buildTopBar(String gpuStatusBadge) {
    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.zero,
      showHorizontalBorder: false,
      color: const Color(0xD8F8FAFC),
      borderColor: const Color(0xEBFFFFFF),
      boxShadow: const [
        BoxShadow(
          color: Color(0x0D1C242B),
          blurRadius: 14,
          offset: Offset(0, 2),
        ),
      ],
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.only(left: 18, right: 12),
          child: Row(
            children: [
              // 左侧：← 返回 胶囊
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: _handleBack,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: RhodesPalette.accentCyan,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x2818C8C4),
                          blurRadius: 8,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.arrow_back_rounded,
                          size: 15,
                          color: Colors.white,
                        ),
                        SizedBox(width: 5),
                        Text(
                          '返回',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),

              // 标题 · EP.XX（使用非 Flex 的 ConstrainedBox，绝不抢占中间 Expanded 拖动区）
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  '${widget.item.work.title}  ·  EP.${_activeEp.toString().padLeft(2, '0')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMain,
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // 硬件状态小徽章
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: RhodesPalette.accentCyan.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: RhodesPalette.accentCyan.withValues(alpha: 0.28),
                  ),
                ),
                child: Text(
                  gpuStatusBadge,
                  style: RhodesPalette.mono(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.accentCyanDark,
                  ),
                ),
              ),

              // 中间：唯一 Expanded 吃满全部剩余空白用于拖动窗口，保证右侧按钮严格贴边
              const Expanded(
                child: DragToMoveArea(
                  child: SizedBox.expand(),
                ),
              ),

              // 最右侧：最小化 / 最大化 / 关闭严格靠右边缘对齐
              if (Platform.isWindows ||
                  Platform.isLinux ||
                  Platform.isMacOS) ...[
                _TopBarWinBtn(
                  icon: Icons.remove_rounded,
                  tooltip: '最小化',
                  onTap: widget.onMinimizeWindow,
                ),
                const SizedBox(width: 3),
                _TopBarWinBtn(
                  icon: widget.isWindowMaximized
                      ? Icons.filter_none_rounded
                      : Icons.crop_square_rounded,
                  iconSize: widget.isWindowMaximized ? 13 : 14,
                  tooltip: widget.isWindowMaximized ? '还原' : '最大化',
                  onTap: widget.onToggleMaximizeWindow,
                ),
                const SizedBox(width: 3),
                _TopBarWinBtn(
                  icon: Icons.close_rounded,
                  tooltip: '关闭并自动清理缓存',
                  isClose: true,
                  onTap: widget.onCloseApp,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ==================== 2. STRICT 16:9 ROUNDED VIDEO CARD ====================

  Widget _buildRoundedVideoCard({
    required int curSec,
    required int durSec,
  }) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.78),
          width: 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x221C242B),
            blurRadius: 28,
            offset: Offset(0, 12),
          ),
          BoxShadow(
            color: Color(0x0D1C242B),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(17),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: _buildVideoViewport(
            curSec: curSec,
            durSec: durSec,
            inCinemaMode: false,
          ),
        ),
      ),
    );
  }

  Widget _buildVideoViewport({
    required int curSec,
    required int durSec,
    required bool inCinemaMode,
  }) {
    final work = widget.item.work;
    final showHud = !_isRealMedia || !_realPlaying || _hudVisible;

    return MouseRegion(
      onEnter: (_) => _bumpHudVisibility(),
      onHover: (_) => _bumpHudVisibility(),
      child: Container(
        color: const Color(0xFF0A0E16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 视频层 / 待播高清封面铺满
            if (_isRealMedia)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  widget.controller.mpvService.player.playOrPause();
                  _bumpHudVisibility();
                },
                onDoubleTap: () => _toggleCinemaMode(!_cinemaMode),
                child: Video(
                  controller: widget.controller.mpvService.videoController,
                  controls: NoVideoControls,
                  fill: Colors.black,
                ),
              )
            else ...[
              if (work.hasLandscapeBanner || work.hasPoster)
                Positioned.fill(
                  child: RhodesCachedImage(
                    url: work.hasLandscapeBanner
                        ? work.bannerUrl
                        : work.posterUrl,
                    cacheManager: widget.controller.cacheManager,
                    fit: BoxFit.cover,
                    alignment: const Alignment(0, -0.2),
                  ),
                ),
              // 克制深色渐变遮罩，让居中极简待播信息清晰高级
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        const Color(0xFF0A0F18).withValues(alpha: 0.45),
                        const Color(0xFF0A0F18).withValues(alpha: 0.58),
                        const Color(0xFF0A0F18).withValues(alpha: 0.72),
                      ],
                    ),
                  ),
                ),
              ),
              // 极简居中待播遮罩（不堆砌文字）
              Center(
                child: _isBusy
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 34,
                            height: 34,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.8,
                              color: RhodesPalette.accentCyan,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 32),
                            child: Text(
                              _pipelineStatus,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: _handleCenterIdleAction,
                              child: Container(
                                width: 64,
                                height: 64,
                                decoration: BoxDecoration(
                                  color: RhodesPalette.accentCyan
                                      .withValues(alpha: 0.92),
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: RhodesPalette.accentCyan
                                          .withValues(alpha: 0.42),
                                      blurRadius: 24,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: const Icon(
                                  Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 36,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 36),
                            child: Text(
                              work.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 40),
                            child: Text(
                              _pipelineStatus,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],

            // 贴合卡片底部的半透明深色毛玻璃悬浮播控条（播放时鼠标静置 3 秒自动淡出）
            Positioned(
              left: inCinemaMode ? 24 : 14,
              right: inCinemaMode ? 24 : 14,
              bottom: inCinemaMode ? 20 : 12,
              child: AnimatedOpacity(
                opacity: showHud ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 220),
                child: IgnorePointer(
                  ignoring: !showHud,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                        decoration: BoxDecoration(
                          color: const Color(0xB80E1520),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 进度条行
                            Row(
                              children: [
                                Text(
                                  _fmt(curSec),
                                  style: RhodesPalette.mono(
                                    fontSize: 11,
                                    color: Colors.white.withValues(alpha: 0.9),
                                  ),
                                ),
                                Expanded(
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 3.5,
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 5.5,
                                      ),
                                      overlayShape:
                                          const RoundSliderOverlayShape(
                                        overlayRadius: 11,
                                      ),
                                      activeTrackColor:
                                          RhodesPalette.accentCyan,
                                      inactiveTrackColor:
                                          Colors.white.withValues(alpha: 0.24),
                                      thumbColor: RhodesPalette.accentCyan,
                                    ),
                                    child: Slider(
                                      min: 0,
                                      max: durSec.toDouble(),
                                      value: curSec.clamp(0, durSec).toDouble(),
                                      onChanged: (v) {
                                        _bumpHudVisibility();
                                        if (_isRealMedia) {
                                          widget.controller.mpvService.player
                                              .seek(
                                            Duration(seconds: v.round()),
                                          );
                                        }
                                      },
                                      onChangeEnd: (_) =>
                                          _persistCurrentProgress(),
                                    ),
                                  ),
                                ),
                                Text(
                                  _fmt(durSec),
                                  style: RhodesPalette.mono(
                                    fontSize: 11,
                                    color: Colors.white.withValues(alpha: 0.9),
                                  ),
                                ),
                              ],
                            ),

                            // 播控按钮行
                            Row(
                              children: [
                                _HudIconBtn(
                                  icon: Icons.skip_previous_rounded,
                                  tooltip: '上一集',
                                  onTap: () => _stepEpisode(-1),
                                ),
                                const SizedBox(width: 6),
                                MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () {
                                      _bumpHudVisibility();
                                      if (_isRealMedia) {
                                        widget.controller.mpvService.player
                                            .playOrPause();
                                      } else {
                                        _handleCenterIdleAction();
                                      }
                                    },
                                    child: Container(
                                      width: 30,
                                      height: 30,
                                      decoration: const BoxDecoration(
                                        color: RhodesPalette.accentCyan,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        _realPlaying
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        color: Colors.white,
                                        size: 19,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                _HudIconBtn(
                                  icon: Icons.skip_next_rounded,
                                  tooltip: '下一集',
                                  onTap: () => _stepEpisode(1),
                                ),
                                const SizedBox(width: 12),

                                // 音量
                                _HudIconBtn(
                                  icon: _muted || _volume == 0
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  tooltip: '静音切换',
                                  onTap: () {
                                    setState(() => _muted = !_muted);
                                    widget.controller.mpvService
                                        .setVolume(_muted ? 0 : _volume);
                                  },
                                ),
                                SizedBox(
                                  width: 82,
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 2.5,
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 4.5,
                                      ),
                                      overlayShape:
                                          const RoundSliderOverlayShape(
                                        overlayRadius: 9,
                                      ),
                                      activeTrackColor:
                                          RhodesPalette.accentCyan,
                                      inactiveTrackColor:
                                          Colors.white.withValues(alpha: 0.24),
                                      thumbColor: Colors.white,
                                    ),
                                    child: Slider(
                                      min: 0,
                                      max: 100,
                                      value: _muted ? 0 : _volume,
                                      onChanged: (v) {
                                        _bumpHudVisibility();
                                        setState(() {
                                          _volume = v;
                                          _muted = v == 0;
                                        });
                                        widget.controller.mpvService
                                            .setVolume(v);
                                      },
                                    ),
                                  ),
                                ),
                                const Spacer(),

                                // 倍速
                                PopupMenuButton<double>(
                                  tooltip: '播放倍速',
                                  onSelected: (rate) {
                                    setState(() => _playbackRate = rate);
                                    widget.controller.mpvService.setRate(rate);
                                  },
                                  itemBuilder: (_) =>
                                      const [0.75, 1.0, 1.25, 1.5, 2.0]
                                          .map(
                                            (r) => PopupMenuItem<double>(
                                              value: r,
                                              child: Text('${r}x'),
                                            ),
                                          )
                                          .toList(),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.white.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '${_playbackRate}x',
                                      style: RhodesPalette.mono(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),

                                // 纯黑全屏影院模式按钮
                                MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () =>
                                        _toggleCinemaMode(!_cinemaMode),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 4.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: RhodesPalette.accentCyan
                                            .withValues(alpha: 0.22),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border: Border.all(
                                          color: RhodesPalette.accentCyan
                                              .withValues(alpha: 0.52),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            _cinemaMode
                                                ? Icons.fullscreen_exit_rounded
                                                : Icons.fullscreen_rounded,
                                            size: 15,
                                            color: RhodesPalette.accentCyan,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            _cinemaMode ? '退出影院' : '纯黑全屏',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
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

  /// 点击居中大播放钮的智能行为
  void _handleCenterIdleAction() {
    if (_sourceMode == PlayerSourceMode.online) {
      if (widget.controller.enabledKazumiRules.isEmpty) {
        widget.onOpenRuleManager();
        return;
      }
      if (_onlineRoads.isNotEmpty) {
        final chapters = _onlineRoads[_selectedRoadIndex].chapters;
        if (chapters.isNotEmpty) {
          final target =
              chapters.where((c) => c.index == _activeEp).firstOrNull ??
                  chapters.first;
          _playOnlineChapter(target);
          return;
        }
      }
      _loadOnlineRuleAt(_selectedRuleIndex);
    } else if (_sourceMode == PlayerSourceMode.bt) {
      if (_btCandidates.isNotEmpty) {
        _playBtCandidate(_btCandidates.first);
      } else {
        _searchBtSources();
      }
    } else {
      if (_localStreams.isNotEmpty) {
        _openLocalMedia(_localStreams.first.uri);
      } else {
        _pickLocalVideo();
      }
    }
  }

  // ==================== 3. ROW 1: COMPACT HEADER & SEGMENTED CONTROL ====================

  Widget _buildCompactHeaderCard({required bool isCompact}) {
    final work = widget.item.work;

    final infoCol = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                work.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMain,
                  height: 1.2,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: RhodesPalette.accentGold.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '★ ${work.score}',
                style: RhodesPalette.mono(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.accentAmber,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          [
            if (work.originalTitle.isNotEmpty) work.originalTitle,
            if (work.year > 0) '${work.year}年',
            '全${work.totalEpisodes}集',
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 12,
            color: RhodesPalette.textMuted,
          ),
        ),
      ],
    );

    final segmented = _SourceSegmentedControl(
      activeMode: _sourceMode,
      onChanged: _switchSourceMode,
    );

    return _PlayerSurfaceCard(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                infoCol,
                const SizedBox(height: 12),
                segmented,
              ],
            )
          : Row(
              children: [
                Expanded(child: infoCol),
                const SizedBox(width: 18),
                segmented,
              ],
            ),
    );
  }

  // ==================== 4. ROW 2 LEFT (65%): SOURCE & EPISODES CARD ====================

  Widget _buildLeftSourceAndEpisodesCard() {
    final modeTitle = switch (_sourceMode) {
      PlayerSourceMode.online => '选集与线路',
      PlayerSourceMode.bt => '高清 BT 片源',
      PlayerSourceMode.local => '本地直读',
    };

    return _PlayerSurfaceCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 顶部标题栏 + 右侧模式专属操作区
          Row(
            children: [
              Container(
                width: 4,
                height: 16,
                decoration: BoxDecoration(
                  color: RhodesPalette.accentCyan,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 9),
              Text(
                modeTitle,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMain,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _buildLeftCardHeaderActions(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const Divider(height: 1, color: RhodesPalette.hairline),
          const SizedBox(height: 16),

          // 模式内容体
          switch (_sourceMode) {
            PlayerSourceMode.online => _buildOnlineModeBody(),
            PlayerSourceMode.bt => _buildBtModeBody(),
            PlayerSourceMode.local => _buildLocalModeBody(),
          },
        ],
      ),
    );
  }

  Widget _buildLeftCardHeaderActions() {
    switch (_sourceMode) {
      case PlayerSourceMode.online:
        return Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.end,
          children: [
            if (widget.controller.enabledKazumiRules.isNotEmpty)
              _CompactActionBtn(
                label: '切下一线路',
                icon: Icons.swap_horiz_rounded,
                onTap: _switchToNextOnlineRoute,
              ),
            _CompactActionBtn(
              label: '管理 / 导入规则',
              icon: Icons.tune_rounded,
              highlight: widget.controller.enabledKazumiRules.isEmpty,
              onTap: widget.onOpenRuleManager,
            ),
          ],
        );
      case PlayerSourceMode.bt:
        return _CompactActionBtn(
          label: _isBusy ? '检索中...' : '重新检索',
          icon: Icons.refresh_rounded,
          onTap: _searchBtSources,
        );
      case PlayerSourceMode.local:
        return Text(
          'MKV / MP4 / WebM 原画直出',
          style: RhodesPalette.mono(
            fontSize: 11,
            color: RhodesPalette.textMuted,
          ),
        );
    }
  }

  Widget _buildOnlineModeBody() {
    final rules = widget.controller.enabledKazumiRules;

    // 精致居中空状态引导（不拉成长条）
    if (rules.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 34),
        decoration: BoxDecoration(
          color: const Color(0xFFF6F8FA),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE5EAF0)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: RhodesPalette.accentCyan.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.extension_outlined,
                size: 26,
                color: RhodesPalette.accentCyanDark,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '尚未导入在线纯净源规则',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMain,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '在线纯净源通过可导入的站点规则文件（JSON）解析干净视频流，无需囤盘即点即看。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: RhodesPalette.textMuted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: RhodesPalette.accentCyan,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 11,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: widget.onOpenRuleManager,
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
                  label: const Text(
                    '导入规则',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: RhodesPalette.textMain,
                    side: const BorderSide(color: Color(0xFFD6DEE7)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: () => _switchSourceMode(PlayerSourceMode.bt),
                  icon: const Icon(
                    Icons.bolt_rounded,
                    size: 16,
                    color: RhodesPalette.accentCyanDark,
                  ),
                  label: const Text(
                    '先试高清 BT',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final safeRuleIdx = _selectedRuleIndex.clamp(0, rules.length - 1);
    final activeChapters = _onlineRoads.isNotEmpty
        ? _onlineRoads[_selectedRoadIndex.clamp(0, _onlineRoads.length - 1)]
            .chapters
        : const <KazumiChapter>[];

    const chunkSize = 24;
    final chunkCount =
        activeChapters.isEmpty ? 0 : (activeChapters.length / chunkSize).ceil();
    final safeChunk =
        chunkCount == 0 ? 0 : _selectedChunkIndex.clamp(0, chunkCount - 1);
    final chunkChapters = activeChapters.isEmpty
        ? const <KazumiChapter>[]
        : activeChapters.sublist(
            safeChunk * chunkSize,
            math.min((safeChunk + 1) * chunkSize, activeChapters.length),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 规则站点胶囊行
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              '站点',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: RhodesPalette.textMuted,
              ),
            ),
            ...List.generate(rules.length, (i) {
              return _SmallPill(
                label: rules[i].name,
                active: i == safeRuleIdx,
                onTap: () => _loadOnlineRuleAt(i),
              );
            }),
          ],
        ),

        if (_onlineHits.length > 1) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                '匹配',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMuted,
                ),
              ),
              ...List.generate(math.min(_onlineHits.length, 6), (i) {
                final hit = _onlineHits[i];
                return _SmallPill(
                  label: hit.title,
                  active: i == _selectedHitIndex,
                  onTap: () {
                    setState(() => _selectedHitIndex = i);
                    _loadRoadsForHit(rules[safeRuleIdx], hit);
                  },
                );
              }),
            ],
          ),
        ],

        if (_onlineRoads.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                '线路',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMuted,
                ),
              ),
              ...List.generate(_onlineRoads.length, (i) {
                return _SmallPill(
                  label: _onlineRoads[i].roadName,
                  active: i == _selectedRoadIndex,
                  onTap: () => setState(() {
                    _selectedRoadIndex = i;
                    _selectedChunkIndex = 0;
                  }),
                );
              }),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: RhodesPalette.accentCyan.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '已锁定：${rules[safeRuleIdx].name} · 点集数直接连播',
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: RhodesPalette.accentCyanDark,
                  ),
                ),
              ),
            ],
          ),
        ],

        if (chunkCount > 1) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: List.generate(chunkCount, (c) {
              final start = c * chunkSize + 1;
              final end = math.min((c + 1) * chunkSize, activeChapters.length);
              return _SmallPill(
                label:
                    '${start.toString().padLeft(2, '0')}–${end.toString().padLeft(2, '0')}',
                active: c == safeChunk,
                onTap: () => setState(() => _selectedChunkIndex = c),
              );
            }),
          ),
        ],

        const SizedBox(height: 14),
        if (chunkChapters.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
            decoration: BoxDecoration(
              color: const Color(0xFFF6F8FA),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _isBusy
                  ? '正在从规则站点拉取选集...'
                  : '当前规则暂未返回选集，可切换上方其他站点或点击右上角切换至「高清 BT」。',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12,
                color: RhodesPalette.textMuted,
              ),
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: chunkChapters.map((ch) {
              final active = ch.playPageUrl == _activeOnlinePlayPageUrl;
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => _playOnlineChapter(ch),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    constraints: const BoxConstraints(
                      minWidth: 72,
                      minHeight: 36,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: active
                          ? RhodesPalette.accentCyan
                          : const Color(0xFFF6F8FA),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: active
                            ? RhodesPalette.accentCyan
                            : const Color(0xFFE2E8F0),
                      ),
                    ),
                    child: Text(
                      ch.title,
                      textAlign: TextAlign.center,
                      style: RhodesPalette.mono(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: active
                            ? Colors.white
                            : RhodesPalette.textSecondary,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildBtModeBody() {
    final epCount = _computeBtEpisodeCount();
    const chunkSize = 24;
    final chunkCount = (epCount / chunkSize).ceil();
    final safeChunk =
        _btChunkIndex.clamp(0, math.max(0, chunkCount - 1)).toInt();
    final epStart = safeChunk * chunkSize + 1;
    final epEnd = math.min((safeChunk + 1) * chunkSize, epCount);

    final categoryFiltered =
        MagnetSourceResolver.filterByCategory(_btCandidates, _btCategory);
    final sourceGroups =
        MagnetSourceResolver.summarizeSourceGroups(categoryFiltered);
    final lockedKey = _lockedBtSubGroup?.trim().toLowerCase();
    final lockedSummary = lockedKey == null
        ? null
        : sourceGroups
            .where((g) => g.subGroup.trim().toLowerCase() == lockedKey)
            .firstOrNull;
    final poolForDisplay = lockedKey != null
        ? categoryFiltered
            .where((c) => c.subGroup.trim().toLowerCase() == lockedKey)
            .toList()
        : categoryFiltered;
    final displayed = MagnetSourceResolver.rankAndFilterForEpisode(
      poolForDisplay,
      episode: _activeEp,
      preferredSubGroup: _lockedBtSubGroup ?? _activeBtCandidate?.subGroup,
      onlyMatching: false,
    );

    // 为当前锁定路线挑选代表片源（优先当前集匹配项），用于展示清晰画质指标卡
    final activeRouteCandidate = lockedKey != null
        ? (MagnetSourceResolver.pickBestFromLockedGroup(
              poolForDisplay,
              lockedSubGroup: _lockedBtSubGroup!,
              episode: _activeEp,
              preferredSubtitleTag: _lockedBtSubtitleTag,
              preferredReleaseType: _lockedBtReleaseType,
              preferredResolution: _lockedBtResolution,
            ) ??
            lockedSummary?.representative)
        : (displayed.isNotEmpty ? displayed.first : null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ==================== 第一层：版本大类（仅 4 个干净标签） ====================
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ('best', '综合最佳（推荐）'),
            ('bd', 'BD 蓝光原盘压制'),
            ('webdl', 'WEB-DL 1080p'),
            ('batch', '全集打包'),
          ].map((tab) {
            return _SmallPill(
              label: tab.$2,
              active: _btCategory == tab.$1,
              onTap: () => _selectBtCategory(tab.$1),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),

        if (_btCandidates.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
            decoration: BoxDecoration(
              color: const Color(0xFFF6F8FA),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE5EAF0)),
            ),
            child: Text(
              _isBusy
                  ? '正在并发检索 Nyaa / Mikan / DMHY 并按 InfoHash 合并去重...'
                  : (_btUsedQuery.isNotEmpty
                      ? '关键词「$_btUsedQuery」暂未找到匹配的 BT 片源'
                      : '点击右上角「重新检索」，系统将自动合并重复种子并推荐最佳路线'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.5,
                color: RhodesPalette.textMuted,
              ),
            ),
          )
        else ...[
          // ==================== 第二层：字幕组 / 压制组路线胶囊 ====================
          if (sourceGroups.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  '字幕组路线',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMuted,
                  ),
                ),
                ...sourceGroups.take(10).map((g) {
                  final isSelected = lockedKey != null &&
                      g.subGroup.trim().toLowerCase() == lockedKey;
                  final subLabel = g.sampleSubtitleTag.isNotEmpty &&
                          g.sampleSubtitleTag != '外挂/未知'
                      ? ' · ${g.sampleSubtitleTag}'
                      : '';
                  return _SmallPill(
                    label: '${g.isPriorityFansub ? '★ ' : ''}${g.subGroup}$subLabel',
                    active: isSelected,
                    onTap: () => _selectFixedBtGroup(g.subGroup),
                  );
                }),
              ],
            ),
            const SizedBox(height: 12),
          ] else
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              decoration: BoxDecoration(
                color: const Color(0xFFF6F8FA),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Text(
                '当前版本大类暂无匹配片源，请切换至「综合最佳（推荐）」。',
                style: TextStyle(fontSize: 12, color: RhodesPalette.textMuted),
              ),
            ),

          // 当前锁定路线的清晰质量指标卡（把晦涩文件名翻译成人话）
          if (activeRouteCandidate != null) ...[
            _buildQualityIndicatorCard(
              activeRouteCandidate,
              fallbackEpisodeCount: epCount,
            ),
            const SizedBox(height: 14),
          ],

          // ==================== 第三层：干净的集数连播网格 ====================
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '选集连播 · 当前 EP.${_activeEp.toString().padLeft(2, '0')}',
                style: RhodesPalette.mono(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.textMain,
                ),
              ),
              if (_activeTorrStreamInfo != null &&
                  _activeTorrStreamInfo!.videoFiles.length > 1)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: RhodesPalette.accentCyan.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '合集秒切 (${_activeTorrStreamInfo!.videoFiles.length} 集)',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: RhodesPalette.accentCyanDark,
                    ),
                  ),
                ),
              if (_lockedBtSubGroup != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: RhodesPalette.accentCyan.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '路线已锁定：$_lockedBtSubGroup（切集直接连播）',
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.accentCyanDark,
                    ),
                  ),
                ),
            ],
          ),
          if (chunkCount > 1) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: List.generate(chunkCount, (c) {
                final s = c * chunkSize + 1;
                final e = math.min((c + 1) * chunkSize, epCount);
                return _SmallPill(
                  label:
                      '${s.toString().padLeft(2, '0')}–${e.toString().padLeft(2, '0')}',
                  active: c == safeChunk,
                  onTap: () => setState(() => _btChunkIndex = c),
                );
              }),
            ),
          ],
          const SizedBox(height: 9),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: List.generate(epEnd - epStart + 1, (i) {
              final ep = epStart + i;
              final active = ep == _activeEp;
              final coveredByActiveBatch = _activeTorrStreamInfo != null &&
                  _activeTorrStreamInfo!.videoFiles
                      .any((f) => f.episodeNumber == ep);
              final coveredByLocked = lockedSummary == null ||
                  coveredByActiveBatch ||
                  lockedSummary.coversEpisode(ep);
              final btn = MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => _switchBtEpisode(ep, autoPlay: true),
                  child: Opacity(
                    opacity: coveredByLocked ? 1.0 : 0.42,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      width: 48,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: active
                            ? RhodesPalette.accentCyan
                            : const Color(0xFFF6F8FA),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: active
                              ? RhodesPalette.accentCyan
                              : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: Text(
                        ep.toString().padLeft(2, '0'),
                        style: RhodesPalette.mono(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: active
                              ? Colors.white
                              : RhodesPalette.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              );
              return coveredByLocked
                  ? btn
                  : Tooltip(
                      message:
                          '「$_lockedBtSubGroup」暂未收录第 ${ep.toString().padLeft(2, '0')} 集',
                      child: btn,
                    );
            }),
          ),

          const SizedBox(height: 14),
          const Divider(height: 1, color: RhodesPalette.hairline),
          const SizedBox(height: 10),

          // ==================== 默认折叠的具体文件与磁力明细 ====================
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () =>
                setState(() => _btDetailsExpanded = !_btDetailsExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    _btDetailsExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_right_rounded,
                    size: 18,
                    color: RhodesPalette.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _btDetailsExpanded
                        ? '收起具体文件与磁力明细（共 ${displayed.length} 条）'
                        : '展开具体文件与磁力明细（共 ${displayed.length} 条）',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '已按 InfoHash 合并去重',
                    style: RhodesPalette.mono(
                      fontSize: 10,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),

          if (_btDetailsExpanded && displayed.isNotEmpty) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: math.min(displayed.length, 30),
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (_, idx) {
                  final c = displayed[idx];
                  final isPlayingThis = _activeBtCandidate?.link == c.link ||
                      (c.infoHash.isNotEmpty &&
                          _activeBtCandidate?.infoHash == c.infoHash);
                  final grade = c.qualityGrade;
                  final seed = c.seederStatus;
                  final epLabel = c.episodeBadgeLabel;
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _playBtCandidate(
                      c,
                      targetEpisodeOverride:
                          c.isBatchPack ? _activeEp : c.episodeNumber,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: isPlayingThis
                            ? RhodesPalette.accentCyan.withValues(alpha: 0.08)
                            : const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isPlayingThis
                              ? RhodesPalette.accentCyan
                              : const Color(0xFFE5EAF0),
                          width: isPlayingThis ? 1.4 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (isPlayingThis)
                                _MiniStatusBadge(
                                  label: '播放中',
                                  bg: RhodesPalette.accentCyan,
                                  fg: Colors.white,
                                ),
                              _MiniStatusBadge(
                                label: grade.label,
                                bg: grade.tier == 'S'
                                    ? const Color(0x1FF59E0B)
                                    : (grade.tier == 'A'
                                        ? const Color(0x1F18C8C4)
                                        : const Color(0x1864748B)),
                                fg: grade.tier == 'S'
                                    ? const Color(0xFFB45309)
                                    : (grade.tier == 'A'
                                        ? RhodesPalette.accentCyanDark
                                        : RhodesPalette.textSecondary),
                              ),
                              if (epLabel.isNotEmpty)
                                _TagChip(
                                  epLabel,
                                  highlight: c.matchesEpisode(_activeEp),
                                ),
                              _TagChip(
                                c.subtitleTag,
                                highlight: c.isSimplified,
                              ),
                              _MiniStatusBadge(
                                label: seed.label,
                                bg: seed.level == 'fast' || seed.level == 'ok'
                                    ? const Color(0x18059669)
                                    : const Color(0x1464748B),
                                fg: seed.level == 'fast' || seed.level == 'ok'
                                    ? const Color(0xFF047857)
                                    : RhodesPalette.textMuted,
                              ),
                              _TagChip(c.mergedSourcesLabel),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  c.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: RhodesPalette.textMain,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                c.formatSizeAndBitrate(
                                  fallbackEpisodeCount: epCount,
                                ),
                                style: RhodesPalette.mono(
                                  fontSize: 10.5,
                                  color: RhodesPalette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildQualityIndicatorCard(
    TorrentSourceCandidate c, {
    required int fallbackEpisodeCount,
  }) {
    final grade = c.qualityGrade;
    final seed = c.seederStatus;
    final isGoodSpeed = seed.level == 'fast' || seed.level == 'ok';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F7FA),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _MiniStatusBadge(
            label: grade.label,
            bg: grade.tier == 'S'
                ? const Color(0x22F59E0B)
                : (grade.tier == 'A'
                    ? const Color(0x2018C8C4)
                    : const Color(0x1864748B)),
            fg: grade.tier == 'S'
                ? const Color(0xFFB45309)
                : (grade.tier == 'A'
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textSecondary),
          ),
          Text(
            c.formatSizeAndBitrate(fallbackEpisodeCount: fallbackEpisodeCount),
            style: RhodesPalette.mono(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: RhodesPalette.textMain,
            ),
          ),
          _MiniStatusBadge(
            label: seed.label,
            bg: isGoodSpeed
                ? const Color(0x18059669)
                : const Color(0x1864748B),
            fg: isGoodSpeed
                ? const Color(0xFF047857)
                : RhodesPalette.textMuted,
          ),
          _MiniStatusBadge(
            label: c.mergedSourcesLabel,
            bg: Colors.white,
            fg: RhodesPalette.textSecondary,
          ),
        ],
      ),
    );
  }

  Widget _buildLocalModeBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 虚线圆角拖拽区（支持直接拖入 MKV / MP4 / ASS 文件）
        DropTarget(
          onDragEntered: (_) => setState(() => _isDropHovering = true),
          onDragExited: (_) => setState(() => _isDropHovering = false),
          onDragDone: (details) async {
            setState(() => _isDropHovering = false);
            await _handleDroppedLocalFiles(details.files);
          },
          child: CustomPaint(
            painter: _DashedRRectPainter(
              color: _isDropHovering
                  ? RhodesPalette.accentCyan
                  : const Color(0xFFCBD5E1),
              radius: 14,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
              decoration: BoxDecoration(
                color: _isDropHovering
                    ? RhodesPalette.accentCyan.withValues(alpha: 0.08)
                    : const Color(0xFFF6F8FA),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.drive_folder_upload_rounded,
                    size: 32,
                    color: _isDropHovering
                        ? RhodesPalette.accentCyan
                        : RhodesPalette.textMuted,
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '拖放本地 MKV / MP4 视频或 ASS / SRT 字幕到此处',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: RhodesPalette.textMain,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    '不经任何转码压缩，由内置 MPV + RTX 4060 原画直出并自动记录防归零续播进度',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: RhodesPalette.textMuted,
                    ),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: RhodesPalette.accentCyan,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 11,
                      ),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: _pickLocalVideo,
                    icon: const Icon(Icons.folder_open_rounded, size: 16),
                    label: const Text(
                      '选择本地 MKV / MP4 文件',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        if (_localStreams.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            '已关联本地文件 (${_localStreams.length})',
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: RhodesPalette.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _localStreams.map((s) {
              return _SmallPill(
                label: p.basename(s.uri),
                onTap: () => _openLocalMedia(s.uri),
              );
            }).toList(),
          ),
        ],
      ],
    );
  }

  // ==================== 5. ROW 2 RIGHT (35%): SUBTITLE & CONTROL CARD ====================

  Widget _buildRightSubtitleAndControlCard({
    required String telemetrySpec,
    required String gpuStatusBadge,
  }) {
    final embeddedSubs = _tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final audioTracks =
        _tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final subDelay = widget.controller.mpvService.subDelaySeconds;
    final subDelayText =
        '${subDelay >= 0 ? '+' : ''}${subDelay.toStringAsFixed(1)}s';

    return _PlayerSurfaceCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 区块 1：外挂字幕与轨道
          Row(
            children: [
              const Expanded(
                child: Text(
                  '字幕轨道',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMain,
                  ),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: RhodesPalette.textMain,
                  side: const BorderSide(color: Color(0xFFD6DEE7)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: const StadiumBorder(),
                ),
                onPressed: _pickExternalSubtitle,
                icon: const Icon(
                  Icons.subtitles_outlined,
                  size: 14,
                  color: RhodesPalette.accentCyanDark,
                ),
                label: const Text(
                  '外挂 ASS / SRT',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _currentSubtitleLabel(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              color: RhodesPalette.textMuted,
            ),
          ),

          if (_isRealMedia && (embeddedSubs.isNotEmpty || _dbExternalSubs.isNotEmpty)) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _selectedSubKey,
              isDense: true,
              isExpanded: true,
              hint: const Text('切换内封/外挂字幕轨', style: TextStyle(fontSize: 12)),
              decoration: InputDecoration(
                filled: true,
                fillColor: const Color(0xFFF6F8FA),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              style: const TextStyle(
                fontSize: 12,
                color: RhodesPalette.textMain,
              ),
              items: [
                const DropdownMenuItem(value: 'off', child: Text('关闭字幕')),
                ...embeddedSubs.map(
                  (t) => DropdownMenuItem(
                    value: 'emb:${t.id}',
                    child: Text(
                      '内封 · ${t.title ?? t.language ?? t.id}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                ..._dbExternalSubs.map(
                  (s) => DropdownMenuItem(
                    value: 'ext:${s.filePath}',
                    child: Text(
                      '外挂 · ${s.label}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: (v) async {
                if (v == null) return;
                setState(() => _selectedSubKey = v);
                if (v == 'off') {
                  await widget.controller.mpvService.player
                      .setSubtitleTrack(SubtitleTrack.no());
                } else if (v.startsWith('emb:')) {
                  final id = v.substring(4);
                  final t = embeddedSubs.where((e) => e.id == id).firstOrNull;
                  if (t != null) {
                    await widget.controller.mpvService.player
                        .setSubtitleTrack(t);
                  }
                } else if (v.startsWith('ext:')) {
                  await widget.controller.mpvService.loadExternalSubtitle(
                    v.substring(4),
                    applyT2s: _t2sEnabled,
                  );
                }
              },
            ),
          ],

          if (_isRealMedia && audioTracks.length > 1) ...[
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _selectedAudioId,
              isDense: true,
              isExpanded: true,
              hint: const Text('音轨切换', style: TextStyle(fontSize: 12)),
              decoration: InputDecoration(
                filled: true,
                fillColor: const Color(0xFFF6F8FA),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              style: const TextStyle(
                fontSize: 12,
                color: RhodesPalette.textMain,
              ),
              items: audioTracks
                  .map(
                    (a) => DropdownMenuItem(
                      value: a.id,
                      child: Text(
                        '音轨 · ${a.title ?? a.language ?? a.id}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (id) async {
                if (id == null) return;
                final t = audioTracks.where((a) => a.id == id).firstOrNull;
                if (t != null) {
                  setState(() => _selectedAudioId = id);
                  await widget.controller.mpvService.player.setAudioTrack(t);
                }
              },
            ),
          ],

          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Divider(height: 1, color: RhodesPalette.hairline),
          ),

          // 区块 2：OpenCC 一键繁转简开关
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'OpenCC 一键繁转简',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: RhodesPalette.textMain,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      '保留 ASS 特效与样式标签',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: RhodesPalette.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _t2sEnabled,
                activeThumbColor: Colors.white,
                activeTrackColor: RhodesPalette.accentCyan,
                onChanged: (_) => _toggleT2s(),
              ),
            ],
          ),

          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Divider(height: 1, color: RhodesPalette.hairline),
          ),

          // 区块 3：时间轴微调（5 等分紧凑分段按钮）
          Row(
            children: [
              const Expanded(
                child: Text(
                  '时间轴偏移',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: RhodesPalette.textMain,
                  ),
                ),
              ),
              Text(
                subDelayText,
                style: RhodesPalette.mono(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: RhodesPalette.accentCyanDark,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: const Color(0xFFEDF1F5),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                _SubDelaySegment(
                  label: '-0.5',
                  onTap: () => _adjustSubDelay(-0.5),
                ),
                _SubDelaySegment(
                  label: '-0.1',
                  onTap: () => _adjustSubDelay(-0.1),
                ),
                _SubDelaySegment(
                  label: '0',
                  highlighted: subDelay.abs() < 0.05,
                  onTap: () => _adjustSubDelay(0),
                ),
                _SubDelaySegment(
                  label: '+0.1',
                  onTap: () => _adjustSubDelay(0.1),
                ),
                _SubDelaySegment(
                  label: '+0.5',
                  onTap: () => _adjustSubDelay(0.5),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // 紧凑状态胶囊（自动换行不溢出，出错清晰标红并附快速切线路）
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: _pipelineError != null
                  ? const Color(0x14EF4444)
                  : const Color(0xFFF4F7FA),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: _pipelineError != null
                    ? const Color(0x44EF4444)
                    : const Color(0xFFE4EAEF),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _pipelineError != null
                              ? const Color(0xFFDC2626)
                              : (_isBusy || _isMpvBuffering
                                  ? RhodesPalette.accentAmber
                                  : RhodesPalette.accentCyan),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _pipelineError ??
                            (_liveStats != null
                                ? '${_isMpvBuffering ? '[缓冲] ' : ''}${_liveStats!.formattedSpeed} · 节点 ${_liveStats!.activePeers}/${_liveStats!.totalPeers} · $_pipelineStatus'
                                : '${_isMpvBuffering ? '[缓冲] ' : ''}$_pipelineStatus'),
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.4,
                          fontWeight: FontWeight.w600,
                          color: _pipelineError != null
                              ? const Color(0xFFB91C1C)
                              : RhodesPalette.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '$gpuStatusBadge · $telemetrySpec',
                      style: RhodesPalette.mono(
                        fontSize: 10.5,
                        color: RhodesPalette.accentCyanDark,
                      ),
                    ),
                    if (_pipelineError != null &&
                        _sourceMode == PlayerSourceMode.online)
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: _switchToNextOnlineRoute,
                          child: const Text(
                            '切下一线路 →',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: RhodesPalette.accentCyanDark,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ==================== REUSABLE V3.1 UI COMPONENTS ====================

/// 统一罗德岛播放页白底毛玻璃卡片（16px 圆角 + 极细浅灰描边 + 轻柔层次阴影）
class _PlayerSurfaceCard extends StatelessWidget {
  const _PlayerSurfaceCard({
    required this.child,
    this.padding = const EdgeInsets.all(18),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE3E8EE), width: 1),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0B1C242B),
            blurRadius: 16,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// 分段控制器（Segmented Control）：浅灰底槽 + 选中项亮青色滑块
class _SourceSegmentedControl extends StatelessWidget {
  const _SourceSegmentedControl({
    required this.activeMode,
    required this.onChanged,
  });

  final PlayerSourceMode activeMode;
  final ValueChanged<PlayerSourceMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFFEDF1F5),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFE1E7EE)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segment(PlayerSourceMode.online, '在线纯净源'),
          _segment(PlayerSourceMode.bt, '高清 BT'),
          _segment(PlayerSourceMode.local, '本地直读'),
        ],
      ),
    );
  }

  Widget _segment(PlayerSourceMode mode, String label) {
    final active = activeMode == mode;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => onChanged(mode),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: active ? RhodesPalette.accentCyan : Colors.transparent,
            borderRadius: BorderRadius.circular(8.5),
            boxShadow: active
                ? const [
                    BoxShadow(
                      color: Color(0x2E18C8C4),
                      blurRadius: 8,
                      offset: Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? Colors.white : RhodesPalette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SubDelaySegment extends StatelessWidget {
  const _SubDelaySegment({
    required this.label,
    required this.onTap,
    this.highlighted = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 6.5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: highlighted ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(7.5),
              boxShadow: highlighted
                  ? const [
                      BoxShadow(
                        color: Color(0x121C242B),
                        blurRadius: 4,
                        offset: Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              label,
              style: RhodesPalette.mono(
                fontSize: 11,
                fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
                color: highlighted
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactActionBtn extends StatelessWidget {
  const _CompactActionBtn({
    required this.label,
    required this.icon,
    required this.onTap,
    this.highlight = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: highlight
                ? RhodesPalette.accentCyan.withValues(alpha: 0.14)
                : const Color(0xFFF6F8FA),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: highlight
                  ? RhodesPalette.accentCyan.withValues(alpha: 0.45)
                  : const Color(0xFFDCE3EC),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13.5,
                color: highlight
                    ? RhodesPalette.accentCyanDark
                    : RhodesPalette.textSecondary,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: highlight
                      ? RhodesPalette.accentCyanDark
                      : RhodesPalette.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SmallPill extends StatelessWidget {
  const _SmallPill({
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active ? RhodesPalette.accentCyan : const Color(0xFFF6F8FA),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color:
                  active ? RhodesPalette.accentCyan : const Color(0xFFE2E8F0),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? Colors.white : RhodesPalette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniStatusBadge extends StatelessWidget {
  const _MiniStatusBadge({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip(this.label, {this.highlight = false});
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: highlight
            ? RhodesPalette.accentCyan
            : RhodesPalette.textMuted.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: highlight ? Colors.white : RhodesPalette.textSecondary,
        ),
      ),
    );
  }
}

class _HudIconBtn extends StatelessWidget {
  const _HudIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Colors.white, size: 17),
          ),
        ),
      ),
    );
  }
}

class _TopBarWinBtn extends StatefulWidget {
  const _TopBarWinBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.isClose = false,
    this.iconSize = 15,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool isClose;
  final double iconSize;

  @override
  State<_TopBarWinBtn> createState() => _TopBarWinBtnState();
}

class _TopBarWinBtnState extends State<_TopBarWinBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = _hovered
        ? (widget.isClose
            ? const Color(0xFFE11D48)
            : Colors.black.withValues(alpha: 0.08))
        : Colors.transparent;
    final fg = _hovered && widget.isClose
        ? Colors.white
        : RhodesPalette.textSecondary;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(widget.icon, size: widget.iconSize, color: fg),
          ),
        ),
      ),
    );
  }
}

/// 虚线圆角矩形边框绘制器（用于本地直读拖放区）
class _DashedRRectPainter extends CustomPainter {
  const _DashedRRectPainter({
    required this.color,
    required this.radius,
  });

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;

    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);

    const dashLen = 6.0;
    const gapLen = 4.5;
    for (final metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = math.min(dist + dashLen, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRRectPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
