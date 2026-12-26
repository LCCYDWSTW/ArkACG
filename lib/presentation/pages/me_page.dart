import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/network/proxy_http_client.dart';
import '../../core/streaming/torrserver_manager.dart';
import '../../domain/models/anime_models.dart';
import '../../domain/slots/provider_slots.dart';
import '../widgets/kazumi_rule_manager_dialog.dart';

/// 右侧滑出式「个人终端控制台」(Personal Console. Drawer)
/// - 1:1 还原新版样板：440px 毛玻璃侧滑抽屉 + 40px 纯白顶栏 + 亮青关闭圆钮
/// - 完整保留 V2.1 全部真实能力：防归零续播与备份、本地直读拖放、2-5GB 缓存管理、系统/自定义代理与 API 域名、127.0.0.1 TorrServer 引擎、可插拔插槽与 RTX 4060 硬解状态
class PersonalConsoleDrawer extends StatefulWidget {
  const PersonalConsoleDrawer({
    super.key,
    required this.controller,
    required this.onClose,
    required this.onOpenPlayer,
    required this.onShowToast,
  });

  final AppController controller;
  final VoidCallback onClose;
  final void Function(AnimeShowcaseItem item, {String? overrideVideoPath})
      onOpenPlayer;
  final ValueChanged<String> onShowToast;

  @override
  State<PersonalConsoleDrawer> createState() => _PersonalConsoleDrawerState();
}

class _PersonalConsoleDrawerState extends State<PersonalConsoleDrawer> {
  bool _isDragging = false;
  bool _isDownloadingTorrServer = false;
  double _downloadProgress = 0.0;

  late final TextEditingController _proxyUrlCtrl;
  late final TextEditingController _bgmUrlCtrl;

  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _proxyUrlCtrl = TextEditingController(text: s.customProxyUrl);
    _bgmUrlCtrl = TextEditingController(text: s.bangumiBaseUrl);
  }

  @override
  void dispose() {
    _proxyUrlCtrl.dispose();
    _bgmUrlCtrl.dispose();
    super.dispose();
  }

  String _fmt(int sec) {
    final s = sec < 0 ? 0 : sec;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  Future<void> _pickLocalVideo() async {
    const group = XTypeGroup(
      label: '高清动漫视频',
      extensions: ['mkv', 'mp4', 'webm', 'm4v', 'mov', 'ts', 'm2ts'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    final item = await widget.controller.ingestLocalVideoFile(file.path);
    widget.onClose();
    widget.onShowToast('已原画直读：${p.basename(file.path)}');
    widget.onOpenPlayer(item, overrideVideoPath: file.path);
  }

  Future<void> _pickLocalSubtitle() async {
    const group = XTypeGroup(
      label: 'ASS / SRT 字幕',
      extensions: ['ass', 'ssa', 'srt', 'vtt'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    widget.controller.setAttachedLocalSubtitle(file.path);
    widget.onShowToast('已挂载外挂字幕：${p.basename(file.path)}');
  }

  Future<void> _scanLocalFolder() async {
    final dirPath = await getDirectoryPath(confirmButtonText: '扫描该动漫目录');
    if (dirPath == null) return;
    final count = await widget.controller.scanLocalDirectory(dirPath);
    widget.onShowToast('已扫描导入 $count 个本地视频');
  }

  Future<void> _showTrackerEditorDialog() async {
    final ctrl = widget.controller;
    final currentText = ctrl.settings.customTrackers.trim().isNotEmpty
        ? ctrl.settings.customTrackers
        : TorrServerManager.defaultPublicTrackers.join('\n');
    final textCtrl = TextEditingController(text: currentText);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final pal = AppThemePalette.of(ctx);
        return AlertDialog(
          backgroundColor: pal.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: Text(
            'BT 高速公开 Tracker 列表',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: pal.textPrimary,
            ),
          ),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '每行一条 udp:// 或 http(s):// Tracker；添加磁力时自动注入加速找节点。P2P 始终强制直连不走代理。',
                  style: TextStyle(fontSize: 11.5, color: pal.textMuted),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: textCtrl,
                  maxLines: 9,
                  style: RhodesPalette.mono(
                    fontSize: 11,
                    color: pal.textPrimary,
                  ),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                textCtrl.text =
                    TorrServerManager.defaultPublicTrackers.join('\n');
              },
              child: const Text('恢复默认高速列表'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: pal.accent,
                foregroundColor: pal.onAccent,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存 Tracker'),
            ),
          ],
        );
      },
    );

    if (ok == true) {
      final list = TorrServerManager.parseTrackers(textCtrl.text);
      await ctrl.updateSettings(
        ctrl.settings.copyWith(customTrackers: list.join('\n')),
      );
      widget.onShowToast('已更新 ${list.length} 条 BT 高速 Tracker');
    }
    textCtrl.dispose();
  }

  Future<void> _pickTorrServerExe() async {
    const group = XTypeGroup(label: 'TorrServer 可执行文件', extensions: ['exe']);
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.controller.updateSettings(
      widget.controller.settings.copyWith(torrServerCustomPath: file.path),
    );
    widget.onShowToast('已指定 TorrServer：${p.basename(file.path)}');
  }

  Future<void> _downloadOfficialTorrServer() async {
    if (_isDownloadingTorrServer) return;
    setState(() {
      _isDownloadingTorrServer = true;
      _downloadProgress = 0.0;
    });
    try {
      final path = await widget.controller.torrServer.downloadOfficialBinary(
        onProgress: (p) {
          if (mounted) setState(() => _downloadProgress = p);
        },
      );
      await widget.controller.updateSettings(
        widget.controller.settings.copyWith(torrServerCustomPath: path),
      );
      widget.onShowToast('官方 TorrServer 下载校验完成');
    } catch (e) {
      widget.onShowToast('下载失败：$e');
    } finally {
      if (mounted) setState(() => _isDownloadingTorrServer = false);
    }
  }

  Future<void> _exportBackup() async {
    final loc = await getSaveLocation(
      suggestedName: 'anime_client_backup.json',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'JSON Backup', extensions: ['json']),
      ],
    );
    if (loc == null) return;
    await widget.controller.exportBackupToFile(loc.path);
    widget.onShowToast('已导出防归零进度备份');
  }

  Future<void> _importBackup() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'JSON Backup', extensions: ['json']),
      ],
    );
    if (file == null) return;
    try {
      final count = await widget.controller.importBackupFromFile(file.path);
      widget.onShowToast('已恢复 $count 条续播进度');
    } catch (e) {
      widget.onShowToast('导入失败：$e');
    }
  }

  Future<void> _showSlotEditor({SlotConfig? editing}) async {
    final nameCtrl = TextEditingController(text: editing?.name ?? '');
    final initialUrl = editing != null
        ? (editing.config['url'] as String? ??
            ((editing.config['directories'] as List?)?.join(';') ?? ''))
        : '';
    final urlCtrl = TextEditingController(text: initialUrl);
    String slotType = editing?.slotType ?? 'rss_magnet';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final pal = AppThemePalette.of(ctx);
          final isDir =
              slotType == 'local_directory' || slotType == 'local_subtitle';
          return AlertDialog(
            backgroundColor: pal.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            title: Text(
              editing == null ? '新增片源 / 字幕插槽' : '编辑插槽域名',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: pal.textPrimary,
              ),
            ),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: slotType,
                    decoration: const InputDecoration(
                      labelText: '插槽类型',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'rss_magnet',
                        child: Text('RSS / 磁力检索规则 ({query})'),
                      ),
                      DropdownMenuItem(
                        value: 'official_channel',
                        child: Text('官方公开频道 Feed'),
                      ),
                      DropdownMenuItem(
                        value: 'local_directory',
                        child: Text('本地动漫目录'),
                      ),
                      DropdownMenuItem(
                        value: 'local_subtitle',
                        child: Text('独立本地字幕目录'),
                      ),
                    ],
                    onChanged: editing != null
                        ? null
                        : (v) {
                            if (v != null) setLocal(() => slotType = v);
                          },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: '名称',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: urlCtrl,
                    decoration: InputDecoration(
                      labelText: isDir ? '本地路径' : 'RSS 模板 URL',
                      hintText: isDir
                          ? r'E:\Anime'
                          : 'https://mikanime.tv/RSS/Search?searchstr={query}',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: pal.accent,
                  foregroundColor: pal.onAccent,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );

    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      final isSub = slotType == 'local_subtitle';
      final isDir =
          slotType == 'local_directory' || slotType == 'local_subtitle';
      final raw = urlCtrl.text.trim();
      final cfg = isDir
          ? {
              'directories': raw
                  .split(';')
                  .map((e) => e.trim())
                  .where((e) => e.isNotEmpty)
                  .toList(),
            }
          : {'url': raw};
      await widget.controller.addOrUpdatePluginSlot(
        SlotConfig(
          id: editing?.id ?? 'slot_${DateTime.now().millisecondsSinceEpoch}',
          name: nameCtrl.text.trim(),
          kind: editing?.kind ?? (isSub ? 'subtitle' : 'source'),
          slotType: slotType,
          enabled: editing?.enabled ?? true,
          config: cfg,
          createdAt: editing?.createdAt ?? DateTime.now().millisecondsSinceEpoch,
        ),
      );
      widget.onShowToast('已保存插槽配置');
    }
    nameCtrl.dispose();
    urlCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = AppThemePalette.of(context);
    final ctrl = widget.controller;
    final history = ctrl.continueWatchingItems.take(5).toList();
    final telemetry = ctrl.mpvService.telemetry;
    final gpuLabel = telemetry.activeRendererGpu.isNotEmpty
        ? telemetry.activeRendererGpu
        : ctrl.gpuInfo.preferredAdapter;
    final tsBin = ctrl.torrServer.resolvedBinaryPath;

    return Stack(
      children: [
        // Dim translucent backdrop below 58px navbar (zero BackdropFilter GPU cost)
        Positioned.fill(
          top: 58,
          child: GestureDetector(
            onTap: widget.onClose,
            child: Container(color: const Color(0x520F172A)),
          ),
        ),

        // Right-hand 440px Settings & Source Drawer
        Positioned(
          top: 58,
          right: 0,
          bottom: 0,
          width: 440,
          child: RepaintBoundary(
            child: FrostedGlassBox(
              borderRadius: BorderRadius.zero,
              color: pal.glassTopBar.withValues(alpha: pal.isDark ? 0.96 : 0.95),
              borderColor: pal.glassBorder,
              boxShadow: [
                BoxShadow(
                  color: pal.shadowColor,
                  blurRadius: 40,
                  offset: const Offset(-10, 0),
                ),
              ],
              child: Column(
                children: [
                  // 40px Drawer Top Bar
                  Container(
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    decoration: BoxDecoration(
                      color: pal.surfaceElevated,
                      border: Border(
                        bottom: BorderSide(color: pal.divider),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: Image.asset(
                                'assets/icons/app_icon.png',
                                width: 20,
                                height: 20,
                                fit: BoxFit.cover,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '设置与片源',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: pal.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: widget.onClose,
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: pal.accent,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.close_rounded,
                              color: pal.onAccent,
                              size: 15,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Scrollable Console Cards
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 1. 继续观看（防归零续播）
                        _ConsoleCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    '继续观看（防归零续播）',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: pal.textPrimary,
                                    ),
                                  ),
                                  Row(
                                    children: [
                                      _TinyChip(label: '导出', onTap: _exportBackup),
                                      const SizedBox(width: 4),
                                      _TinyChip(label: '导入', onTap: _importBackup),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              if (history.isEmpty)
                                const Text(
                                  '暂无追番记录，点击任意番剧或拖入本地视频即可自动保存进度。',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: RhodesPalette.textMuted,
                                  ),
                                )
                              else
                                ...history.map(
                                  (a) => InkWell(
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: () {
                                      widget.onClose();
                                      widget.onOpenPlayer(a);
                                    },
                                    child: Container(
                                      margin: const EdgeInsets.only(bottom: 7),
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color:
                                            Colors.black.withValues(alpha: 0.03),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Row(
                                        children: [
                                          ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            child: SizedBox(
                                              width: 38,
                                              height: 52,
                                              child: RhodesCachedImage(
                                                url: a.work.hasPoster
                                                    ? a.work.posterUrl
                                                    : a.work.bannerUrl,
                                                cacheManager: ctrl.cacheManager,
                                                cacheWidth: 120,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment
                                                          .spaceBetween,
                                                  children: [
                                                    Expanded(
                                                      child: Text(
                                                        a.work.title,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                        ),
                                                      ),
                                                    ),
                                                    Text(
                                                      'EP.${a.lastEpisodeNumber.toString().padLeft(2, '0')} · ${_fmt(a.lastPositionSeconds)}',
                                                      style: RhodesPalette.mono(
                                                        fontSize: 10,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(height: 6),
                                                ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(999),
                                                  child: LinearProgressIndicator(
                                                    value: a.progressRatio,
                                                    minHeight: 5,
                                                    backgroundColor:
                                                        RhodesPalette.sliderTrack
                                                            .withValues(
                                                                alpha: 0.65),
                                                    color: RhodesPalette
                                                        .accentCyan,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 2. 在线纯净源规则管理（兼容 Kazumi JSON，支持导入/订阅/改域名/测连通）
                        _ConsoleCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '在线片源规则管理（Kazumi JSON）',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '${ctrl.enabledKazumiRules.length}/${ctrl.kazumiRules.length} 启用',
                                    style: RhodesPalette.mono(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: pal.accentText,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Text(
                                '本体零内置外站，支持导入本地 .json、粘贴规则、订阅仓库、换域名秒修与后台隐藏 WebView2 嗅探。',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: pal.textMuted,
                                  height: 1.4,
                                ),
                              ),
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: pal.accent,
                                    foregroundColor: pal.onAccent,
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  onPressed: () {
                                    showDialog<void>(
                                      context: context,
                                      builder: (_) => KazumiRuleManagerDialog(
                                        controller: ctrl,
                                        onShowToast: widget.onShowToast,
                                      ),
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.extension_outlined,
                                    size: 16,
                                  ),
                                  label: const Text(
                                    '打开在线规则管理器（导入 / 编辑域名 / 测速）',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 3. 本地直读（MPV 内核 + 拖拽支持）
                        DropTarget(
                          onDragEntered: (_) =>
                              setState(() => _isDragging = true),
                          onDragExited: (_) =>
                              setState(() => _isDragging = false),
                          onDragDone: (details) async {
                            setState(() => _isDragging = false);
                            for (final f in details.files) {
                              final ext = p.extension(f.path).toLowerCase();
                              if (const {'.ass', '.ssa', '.srt', '.vtt'}
                                  .contains(ext)) {
                                ctrl.setAttachedLocalSubtitle(f.path);
                                widget.onShowToast(
                                  '已挂载外挂字幕：${p.basename(f.path)}',
                                );
                              } else if (const {'.mkv', '.mp4', '.webm', '.ts'}
                                  .contains(ext)) {
                                final item =
                                    await ctrl.ingestLocalVideoFile(f.path);
                                widget.onClose();
                                widget.onOpenPlayer(
                                  item,
                                  overrideVideoPath: f.path,
                                );
                              }
                            }
                          },
                          child: _ConsoleCard(
                            highlightBorder: _isDragging,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Text(
                                      '本地直读（MPV 内核）',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    _TinyChip(
                                      label: '扫描目录',
                                      onTap: _scanLocalFolder,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: RhodesPalette
                                              .accentCyan
                                              .withValues(alpha: 0.14),
                                          foregroundColor:
                                              RhodesPalette.accentCyanDark,
                                          elevation: 0,
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            side: BorderSide(
                                              color: RhodesPalette.accentCyan
                                                  .withValues(alpha: 0.35),
                                            ),
                                          ),
                                        ),
                                        onPressed: _pickLocalVideo,
                                        child: const Text(
                                          '打开本地视频',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                          backgroundColor: Colors.black
                                              .withValues(alpha: 0.03),
                                          foregroundColor:
                                              RhodesPalette.textSecondary,
                                          side: BorderSide(
                                            color: Colors.black
                                                .withValues(alpha: 0.06),
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(12),
                                          ),
                                        ),
                                        onPressed: _pickLocalSubtitle,
                                        child: const Text(
                                          '挂载外挂 ASS',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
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
                        const SizedBox(height: 12),

                        // 3. 本地临时缓存管理 (2-5 GB)
                        _ConsoleCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '本地临时缓存管理',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    ctrl.cacheStats.formattedUsage,
                                    style: RhodesPalette.mono(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: RhodesPalette.accentCyan,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(999),
                                child: LinearProgressIndicator(
                                  value: ctrl.cacheStats.ratio,
                                  minHeight: 7,
                                  backgroundColor: RhodesPalette.sliderTrack
                                      .withValues(alpha: 0.65),
                                  color: RhodesPalette.accentCyan,
                                ),
                              ),
                              _IsolatedConsoleSlider(
                                label: '上限配额',
                                value: ctrl.settings.cacheLimitGb,
                                min: 2.0,
                                max: 5.0,
                                divisions: 3,
                                formatValue: (v) => '${v.toStringAsFixed(0)} GB',
                                onCommit: (v) => ctrl.updateSettings(
                                  ctrl.settings.copyWith(cacheLimitGb: v),
                                ),
                              ),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '退出自动回收 · 127.0.0.1 环回',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: RhodesPalette.textMuted,
                                    ),
                                  ),
                                  _TinyChip(
                                    label: '立即清理',
                                    accent: true,
                                    onTap: () async {
                                      await ctrl.clearCacheNow();
                                      widget.onShowToast('本地临时缓存已清空');
                                    },
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 4. 网络代理模式与 API 域名
                        _ConsoleCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '网络路由与代理模式',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    NetworkProxyConfig.labelForMode(
                                      ctrl.settings.proxyMode,
                                    ),
                                    style: RhodesPalette.mono(
                                      fontSize: 10,
                                      color: pal.accentText,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 5,
                                runSpacing: 5,
                                children: [
                                  ('smart', '智能分流（默认）'),
                                  ('direct', '纯直连'),
                                  ('system', '跟随系统代理'),
                                  ('custom', '自定义代理'),
                                ].map((m) {
                                  final active =
                                      NetworkProxyConfig.normalizeMode(
                                            ctrl.settings.proxyMode,
                                          ) ==
                                          m.$1;
                                  return MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      onTap: () => ctrl.updateSettings(
                                        ctrl.settings.copyWith(proxyMode: m.$1),
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: active
                                              ? pal.accent
                                              : pal.surfaceSubtle,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          m.$2,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: active
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: active
                                                ? pal.onAccent
                                                : pal.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '${ProxyHttpClient.describeNetworkMode()} · 127.0.0.1 始终直连',
                                style: RhodesPalette.mono(fontSize: 10),
                              ),
                              if (NetworkProxyConfig.normalizeMode(
                                    ctrl.settings.proxyMode,
                                  ) ==
                                  'smart') ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Bangumi / 在线站 / 蜜柑镜像默认直连；仅 Nyaa / DMHY 等海外索引站按需走代理，代理失效自动降级直连。',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: pal.textMuted,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                              if (ctrl.settings.proxyMode == 'custom') ...[
                                const SizedBox(height: 8),
                                TextField(
                                  controller: _proxyUrlCtrl,
                                  style: const TextStyle(fontSize: 12),
                                  decoration: const InputDecoration(
                                    labelText: 'HTTP 代理地址',
                                    hintText: 'http://127.0.0.1:7890',
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _bgmUrlCtrl,
                                      style: const TextStyle(fontSize: 11.5),
                                      decoration: const InputDecoration(
                                        labelText: 'Bangumi API 地址',
                                        border: OutlineInputBorder(),
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: pal.accent,
                                      foregroundColor: pal.onAccent,
                                      elevation: 0,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 11,
                                      ),
                                    ),
                                    onPressed: () async {
                                      await ctrl.updateSettings(
                                        ctrl.settings.copyWith(
                                          customProxyUrl:
                                              _proxyUrlCtrl.text.trim(),
                                          bangumiBaseUrl:
                                              _bgmUrlCtrl.text.trim().isEmpty
                                                  ? 'https://api.bgm.tv'
                                                  : _bgmUrlCtrl.text.trim(),
                                        ),
                                      );
                                      widget.onShowToast('已保存并刷新 Bangumi 番剧库');
                                    },
                                    child: const Text(
                                      '保存',
                                      style: TextStyle(fontSize: 11.5),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 5. 本机 TorrServer 引擎
                        _ConsoleCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '本机 TorrServer 边下边播',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '127.0.0.1',
                                    style: RhodesPalette.mono(
                                      fontSize: 10,
                                      color: RhodesPalette.accentCyan,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Text(
                                ctrl.torrServer.isRunning
                                    ? '运行中 · 127.0.0.1:${ctrl.torrServer.boundPort} (PID ${ctrl.torrServer.runningPid})'
                                    : (tsBin != null
                                        ? '已就绪 · ${p.basename(tsBin)}'
                                        : '未检测到本地可执行文件'),
                                style: RhodesPalette.mono(fontSize: 10.5),
                              ),
                              if (_isDownloadingTorrServer) ...[
                                const SizedBox(height: 6),
                                LinearProgressIndicator(
                                  value: _downloadProgress > 0
                                      ? _downloadProgress
                                      : null,
                                  color: RhodesPalette.accentCyan,
                                ),
                              ],
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                children: [
                                  _TinyChip(
                                    label: _isDownloadingTorrServer
                                        ? '下载中...'
                                        : '一键下载官方版',
                                    accent: true,
                                    onTap: _downloadOfficialTorrServer,
                                  ),
                                  _TinyChip(
                                    label: '指定 exe',
                                    onTap: _pickTorrServerExe,
                                  ),
                                  _TinyChip(
                                    label: 'BT Tracker 加速',
                                    onTap: _showTrackerEditorDialog,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 6. 可插拔片源与字幕插槽
                        _ConsoleCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '可插拔片源与字幕插槽',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  _TinyChip(
                                    label: '+ 新增',
                                    accent: true,
                                    onTap: () => _showSlotEditor(),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              ...ctrl.slots.map(
                                (slot) => Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          slot.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: RhodesPalette.textSecondary,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(
                                          Icons.edit_outlined,
                                          size: 14,
                                          color: RhodesPalette.textMuted,
                                        ),
                                        onPressed: () =>
                                            _showSlotEditor(editing: slot),
                                      ),
                                      Checkbox(
                                        value: slot.enabled,
                                        activeColor: RhodesPalette.accentCyan,
                                        visualDensity: VisualDensity.compact,
                                        onChanged: (v) {
                                          if (v != null) {
                                            ctrl.togglePluginSlot(slot, v);
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 7. 实验性功能（与顶栏「实验性功能 / Labs」面板实时双向同步并持久化）
                        _ConsoleCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Text(
                                    '实验性功能 · 氛围背景',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const Spacer(),
                                  Switch(
                                    value:
                                        ctrl.settings.heroAmbientBlurEnabled,
                                    activeThumbColor: Colors.white,
                                    activeTrackColor: RhodesPalette.accentCyan,
                                    onChanged: (v) =>
                                        ctrl.updateHeroAmbientSettings(
                                      enabled: v,
                                      persist: true,
                                    ),
                                  ),
                                ],
                              ),
                              const Text(
                                '首页 Hero 区基于当前推荐番剧封面动态生成全幅高斯模糊氛围背景。',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: RhodesPalette.textMuted,
                                ),
                              ),
                              if (ctrl.settings.heroAmbientBlurEnabled) ...[
                                const SizedBox(height: 8),
                                _IsolatedConsoleSlider(
                                  label: '模糊度',
                                  value: ctrl.settings.heroAmbientBlurSigma
                                      .clamp(0.0, 60.0),
                                  min: 0.0,
                                  max: 60.0,
                                  formatValue: (v) => '${v.round()} px',
                                  onCommit: (v) =>
                                      ctrl.updateHeroAmbientSettings(
                                    blurSigma: v,
                                    persist: true,
                                  ),
                                ),
                                _IsolatedConsoleSlider(
                                  label: '背景通透度',
                                  value: ctrl.settings.heroAmbientOpacity
                                      .clamp(0.0, 1.0),
                                  min: 0.0,
                                  max: 1.0,
                                  formatValue: (v) => '${(v * 100).round()}%',
                                  onCommit: (v) =>
                                      ctrl.updateHeroAmbientSettings(
                                    opacity: v,
                                    persist: true,
                                  ),
                                ),
                              ],
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 8),
                                child: Divider(
                                  height: 1,
                                  color: pal.hairline,
                                ),
                              ),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '开启羽化融合番剧卡片',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                  ),
                                  Switch(
                                    value:
                                        ctrl.settings.seamlessFadeCardEnabled,
                                    activeThumbColor: pal.onAccent,
                                    activeTrackColor: pal.accent,
                                    onChanged: (v) =>
                                        ctrl.updateScheduleAndCardLabSettings(
                                      seamlessFadeCardEnabled: v,
                                      persist: true,
                                    ),
                                  ),
                                ],
                              ),
                              if (ctrl.settings.seamlessFadeCardEnabled) ...[
                                _IsolatedConsoleSlider(
                                  label: '羽化过渡高度',
                                  value: ctrl.settings.seamlessFadeHeightRatio
                                      .clamp(0.10, 0.35),
                                  min: 0.10,
                                  max: 0.35,
                                  formatValue: (v) => '${(v * 100).round()}%',
                                  onCommit: (v) =>
                                      ctrl.updateScheduleAndCardLabSettings(
                                    seamlessFadeHeightRatio: v,
                                    persist: true,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 8. 硬件与 MPV 状态
                        _ConsoleCard(
                          child: Column(
                            children: [
                              _KvRow(
                                label: '渲染显卡',
                                value: gpuLabel,
                                dot: true,
                              ),
                              const SizedBox(height: 6),
                              _KvRow(
                                label: '播放引擎',
                                value: 'libmpv · ${ctrl.settings.hwdecMode}',
                                mono: true,
                              ),
                              const SizedBox(height: 6),
                              const _KvRow(
                                label: '繁转简引擎',
                                value: 'OpenCC (保留 ASS 特效)',
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          ),
        ),
      ],
    );
  }
}

/// 局部 ValueNotifier 隔离滑块：拖动时仅更新滑块与数字标签，松手后一次性提交并持久化
class _IsolatedConsoleSlider extends StatefulWidget {
  const _IsolatedConsoleSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.formatValue,
    required this.onCommit,
    this.divisions,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double) formatValue;
  final ValueChanged<double> onCommit;

  @override
  State<_IsolatedConsoleSlider> createState() => _IsolatedConsoleSliderState();
}

class _IsolatedConsoleSliderState extends State<_IsolatedConsoleSlider> {
  late final ValueNotifier<double> _localVal;

  @override
  void initState() {
    super.initState();
    _localVal = ValueNotifier<double>(widget.value.clamp(widget.min, widget.max));
  }

  @override
  void didUpdateWidget(covariant _IsolatedConsoleSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.value - widget.value).abs() > 0.0001) {
      _localVal.value = widget.value.clamp(widget.min, widget.max);
    }
  }

  @override
  void dispose() {
    _localVal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return ValueListenableBuilder<double>(
      valueListenable: _localVal,
      builder: (context, cur, _) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: p.textSecondary,
                  ),
                ),
                const Spacer(),
                Text(
                  widget.formatValue(cur),
                  style: RhodesPalette.mono(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: p.accentText,
                  ),
                ),
              ],
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3.2,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                activeTrackColor: p.accent,
                inactiveTrackColor: p.cardBorder,
                thumbColor: p.accent,
              ),
              child: Slider(
                min: widget.min,
                max: widget.max,
                divisions: widget.divisions,
                value: cur.clamp(widget.min, widget.max),
                onChanged: (v) => _localVal.value = v,
                onChangeEnd: (v) {
                  _localVal.value = v;
                  widget.onCommit(v);
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ConsoleCard extends StatelessWidget {
  const _ConsoleCard({required this.child, this.highlightBorder = false});
  final Widget child;
  final bool highlightBorder;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surfaceElevated.withValues(alpha: p.isDark ? 0.90 : 0.84),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: highlightBorder ? p.accent : p.borderSubtle,
          width: highlightBorder ? 1.6 : 1.0,
        ),
      ),
      child: child,
    );
  }
}

class _TinyChip extends StatelessWidget {
  const _TinyChip({
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
          decoration: BoxDecoration(
            color: accent ? p.accentSoft : p.surfaceSubtle,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: accent ? p.accentText : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _KvRow extends StatelessWidget {
  const _KvRow({
    required this.label,
    required this.value,
    this.dot = false,
    this.mono = false,
  });

  final String label;
  final String value;
  final bool dot;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12, color: p.textMuted),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot) ...[
                CircleAvatar(
                  radius: 3.5,
                  backgroundColor: p.accent,
                ),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mono
                      ? RhodesPalette.mono(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        )
                      : TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
