import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/network/proxy_http_client.dart';
import '../../domain/models/anime_models.dart';
import '../../domain/slots/provider_slots.dart';

/// 第 4 屏：个人空间（「我」V2）：
/// - 继续观看（真实 SQLite 防归零进度 + JSON 备份导出/导入）
/// - 本地片源直读拖放区（MKV/MP4 + 外挂 ASS/SRT）
/// - 网络与代理设置（系统代理 / 自定义代理 / 直连 + 可自定义 Bangumi & AniList API 域名）
/// - 本机 TorrServer 受控边下边播引擎（127.0.0.1 绑定、一键官方下载校验、手动指定路径）
/// - 可插拔片源与字幕插槽（蜜柑 Mikan RSS / 通用 BT RSS / 本地目录 — 支持改域名/启停/新增）
/// - 2–5 GB 临时缓存空间管理 + RTX 4060 硬解状态
class MePage extends StatefulWidget {
  const MePage({
    super.key,
    required this.controller,
    required this.onOpenPlayer,
    required this.onShowToast,
  });

  final AppController controller;
  final void Function(AnimeShowcaseItem item, {String? overrideVideoPath})
      onOpenPlayer;
  final ValueChanged<String> onShowToast;

  @override
  State<MePage> createState() => _MePageState();
}

class _MePageState extends State<MePage> {
  bool _isDragging = false;
  bool _isDownloadingTorrServer = false;
  double _downloadProgress = 0.0;

  late final TextEditingController _proxyUrlCtrl;
  late final TextEditingController _bgmUrlCtrl;
  late final TextEditingController _alUrlCtrl;

  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _proxyUrlCtrl = TextEditingController(text: s.customProxyUrl);
    _bgmUrlCtrl = TextEditingController(text: s.bangumiBaseUrl);
    _alUrlCtrl = TextEditingController(text: s.anilistEndpoint);
  }

  @override
  void dispose() {
    _proxyUrlCtrl.dispose();
    _bgmUrlCtrl.dispose();
    _alUrlCtrl.dispose();
    super.dispose();
  }

  String _formatTime(int sec) {
    final s = sec < 0 ? 0 : sec;
    final m = s ~/ 60;
    final r = s % 60;
    return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  }

  Future<void> _pickLocalVideo() async {
    const group = XTypeGroup(
      label: '高清动漫视频',
      extensions: ['mkv', 'mp4', 'webm', 'm4v', 'mov', 'ts', 'm2ts'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    final item = await widget.controller.ingestLocalVideoFile(file.path);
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
    widget.onShowToast('已附加本地字幕：${p.basename(file.path)}');
  }

  Future<void> _scanLocalFolder() async {
    final dirPath = await getDirectoryPath(confirmButtonText: '扫描该动漫文件夹');
    if (dirPath == null) return;
    final count = await widget.controller.scanLocalDirectory(dirPath);
    widget.onShowToast('已扫描导入 $count 个本地视频文件');
  }

  Future<void> _pickTorrServerExe() async {
    const group = XTypeGroup(label: 'TorrServer 可执行文件', extensions: ['exe']);
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.controller.updateSettings(
      widget.controller.settings.copyWith(torrServerCustomPath: file.path),
    );
    widget.onShowToast('已指定本机 TorrServer：${p.basename(file.path)}');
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
      widget.onShowToast('官方 TorrServer 下载并校验完成');
    } catch (e) {
      widget.onShowToast('下载失败：$e（可开启代理后重试或手动指定路径）');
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
    widget.onShowToast('续播进度与设置已导出备份');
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
      widget.onShowToast('备份恢复成功，已还原 $count 条防归零续播记录');
    } catch (e) {
      widget.onShowToast('导入备份失败：$e');
    }
  }

  Future<void> _handleDroppedFiles(List<XFile> files) async {
    String? videoPath;
    String? subPath;
    for (final f in files) {
      final ext = p.extension(f.path).toLowerCase();
      if (const {'.ass', '.ssa', '.srt', '.vtt'}.contains(ext)) {
        subPath = f.path;
      } else if (const {'.mkv', '.mp4', '.webm', '.m4v', '.mov', '.ts'}
          .contains(ext)) {
        videoPath = f.path;
      }
    }
    if (subPath != null) {
      widget.controller.setAttachedLocalSubtitle(subPath);
      widget.onShowToast('已拖入外挂字幕：${p.basename(subPath)}');
    }
    if (videoPath != null) {
      final item = await widget.controller.ingestLocalVideoFile(
        videoPath,
        explicitSubtitlePath: subPath,
      );
      widget.onShowToast('已原画直读：${p.basename(videoPath)}');
      widget.onOpenPlayer(item, overrideVideoPath: videoPath);
    }
  }

  Future<void> _showSlotEditorDialog({SlotConfig? editing}) async {
    final nameCtrl = TextEditingController(text: editing?.name ?? '');
    final initialUrl = editing != null
        ? (editing.config['url'] as String? ??
            ((editing.config['directories'] as List?)?.join(';') ?? ''))
        : '';
    final urlOrPathCtrl = TextEditingController(text: initialUrl);
    String selectedType = editing?.slotType ?? 'rss_magnet';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final isLocalDir = selectedType == 'local_directory' ||
                selectedType == 'local_subtitle';
            return AlertDialog(
              backgroundColor: const Color(0xFFF4F7FA),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              title: Text(
                editing == null ? '新增可插拔源 / 字幕插槽' : '编辑插槽规则与域名',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              content: SizedBox(
                width: 460,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '支持 {query} 关键词占位符，所有域名完全由你自定义，不写死在程序内。',
                      style: TextStyle(
                        fontSize: 12,
                        color: RhodesPalette.textMuted,
                      ),
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: selectedType,
                      decoration: const InputDecoration(
                        labelText: '插槽类型',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'rss_magnet',
                          child: Text('RSS / 磁力检索模板（支持 {query}）'),
                        ),
                        DropdownMenuItem(
                          value: 'official_channel',
                          child: Text('官方公开频道 Feed'),
                        ),
                        DropdownMenuItem(
                          value: 'local_directory',
                          child: Text('本地动漫目录直读槽'),
                        ),
                        DropdownMenuItem(
                          value: 'local_subtitle',
                          child: Text('独立本地字幕目录槽'),
                        ),
                      ],
                      onChanged: editing != null
                          ? null
                          : (v) {
                              if (v != null) setLocal(() => selectedType = v);
                            },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: '插槽名称',
                        hintText: '例如：蜜柑计划备用镜像',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: urlOrPathCtrl,
                      decoration: InputDecoration(
                        labelText: isLocalDir ? '本地目录（多目录用分号分隔）' : 'RSS / 搜索模板 URL',
                        hintText: isLocalDir
                            ? r'E:\Anime\BD'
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
                    backgroundColor: RhodesPalette.accentCyan,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('保存插槽'),
                ),
              ],
            );
          },
        );
      },
    );

    if (confirmed == true && nameCtrl.text.trim().isNotEmpty) {
      final isSub = selectedType == 'local_subtitle';
      final isDir =
          selectedType == 'local_directory' || selectedType == 'local_subtitle';
      final rawVal = urlOrPathCtrl.text.trim();
      final cfg = isDir
          ? {
              'directories': rawVal
                  .split(';')
                  .map((e) => e.trim())
                  .where((e) => e.isNotEmpty)
                  .toList(),
            }
          : {'url': rawVal};

      final slot = SlotConfig(
        id: editing?.id ?? 'slot_${DateTime.now().millisecondsSinceEpoch}',
        name: nameCtrl.text.trim(),
        kind: editing?.kind ?? (isSub ? 'subtitle' : 'source'),
        slotType: selectedType,
        enabled: editing?.enabled ?? true,
        config: cfg,
        createdAt: editing?.createdAt ?? DateTime.now().millisecondsSinceEpoch,
      );
      await widget.controller.addOrUpdatePluginSlot(slot);
      widget.onShowToast('已保存插槽：${slot.name}');
    }
    nameCtrl.dispose();
    urlOrPathCtrl.dispose();
  }

  Future<void> _saveNetworkSettings() async {
    final s = widget.controller.settings;
    await widget.controller.updateSettings(
      s.copyWith(
        customProxyUrl: _proxyUrlCtrl.text.trim(),
        bangumiBaseUrl: _bgmUrlCtrl.text.trim().isEmpty
            ? 'https://api.bgm.tv'
            : _bgmUrlCtrl.text.trim(),
        anilistEndpoint: _alUrlCtrl.text.trim().isEmpty
            ? 'https://graphql.anilist.co'
            : _alUrlCtrl.text.trim(),
      ),
    );
    widget.onShowToast('网络与代理设置已保存，正在刷新真实番剧库...');
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final telemetry = ctrl.mpvService.telemetry;
    final gpuLabel = telemetry.activeRendererGpu.isNotEmpty
        ? telemetry.activeRendererGpu
        : ctrl.gpuInfo.preferredAdapter;
    final continueList = ctrl.continueWatchingItems.take(5).toList();
    final tsBin = ctrl.torrServer.resolvedBinaryPath;
    final sysProxy = ProxyHttpClient.detectedSystemProxy;

    return RhodesArchitecturalBackground(
      watermarkText: 'PERSONAL // TERMINAL',
      circleRight: true,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 92, 32, 42),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header & Status Pills
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: 10,
                  spacing: 16,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 24,
                          decoration: BoxDecoration(
                            color: RhodesPalette.accentCyan,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Text(
                          '个人空间与终端配置',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: RhodesPalette.textMain,
                          ),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _StatusPill(label: 'MPV · $gpuLabel'),
                        _StatusPill(
                          label: ctrl.torrServer.isRunning
                              ? 'TorrServer 127.0.0.1:${ctrl.torrServer.boundPort}'
                              : (tsBin != null ? 'TorrServer 已就绪' : 'TorrServer 未安装'),
                        ),
                        const _StatusPill(label: '零广告纯净模式'),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 22),

                LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 920;

                    final leftCol = Column(
                      children: [
                        // 1. 继续观看（真实 SQLite 防归零续播）
                        FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '继续观看',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.textMain,
                                    ),
                                  ),
                                  Row(
                                    children: [
                                      Text(
                                        'SQLITE ANTI-ZERO',
                                        style: RhodesPalette.mono(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: RhodesPalette.accentCyan,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      _MiniActionChip(
                                        label: '导出备份',
                                        onTap: _exportBackup,
                                      ),
                                      const SizedBox(width: 6),
                                      _MiniActionChip(
                                        label: '导入恢复',
                                        onTap: _importBackup,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              if (continueList.isEmpty)
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(18),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.65),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: const Text(
                                    '暂无追番续播记录 —— 在首页/排行/周表点开任意真实番剧，或拖入本地 MKV/MP4 后将自动按集数防归零保存进度。',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: RhodesPalette.textMuted,
                                    ),
                                  ),
                                )
                              else
                                ...continueList.map(
                                  (a) => Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: _ContinueWatchTile(
                                      item: a,
                                      cacheManager: ctrl.cacheManager,
                                      timeText:
                                          'EP.${a.lastEpisodeNumber.toString().padLeft(2, '0')} · ${_formatTime(a.lastPositionSeconds)}',
                                      onTap: () => widget.onOpenPlayer(a),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 2. 网络与代理设置（支持系统代理 / 127.0.0.1:7890 / 自定义 Bangumi & AniList 域名）
                        FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '网络代理与 API 域名设置',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.textMain,
                                    ),
                                  ),
                                  _MiniActionChip(
                                    label: '保存并刷新番剧库',
                                    accent: true,
                                    onTap: _saveNetworkSettings,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  ('system', '跟随系统代理'),
                                  ('custom', '自定义本机代理'),
                                  ('direct', '直连 (无代理)'),
                                ].map((m) {
                                  final active =
                                      ctrl.settings.proxyMode == m.$1;
                                  return ChoiceChip(
                                    label: Text(
                                      m.$2,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: active
                                            ? Colors.white
                                            : RhodesPalette.textMain,
                                      ),
                                    ),
                                    selected: active,
                                    selectedColor: RhodesPalette.accentCyan,
                                    onSelected: (_) => ctrl.updateSettings(
                                      ctrl.settings.copyWith(proxyMode: m.$1),
                                    ),
                                  );
                                }).toList(),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                ctrl.settings.proxyMode == 'system'
                                    ? '当前系统代理探测：${sysProxy ?? '未开启系统代理（直连）'} · 本地 127.0.0.1 始终强制直连'
                                    : '提示：本地 TorrServer (127.0.0.1) 始终强制直连不绕代理',
                                style: RhodesPalette.mono(
                                  fontSize: 10.5,
                                  color: RhodesPalette.textMuted,
                                ),
                              ),
                              if (ctrl.settings.proxyMode == 'custom') ...[
                                const SizedBox(height: 10),
                                TextField(
                                  controller: _proxyUrlCtrl,
                                  style: const TextStyle(fontSize: 12.5),
                                  decoration: const InputDecoration(
                                    labelText: 'HTTP 代理地址',
                                    hintText: 'http://127.0.0.1:7890',
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _bgmUrlCtrl,
                                      style: const TextStyle(fontSize: 12),
                                      decoration: const InputDecoration(
                                        labelText: 'Bangumi API 域名',
                                        border: OutlineInputBorder(),
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: TextField(
                                      controller: _alUrlCtrl,
                                      style: const TextStyle(fontSize: 12),
                                      decoration: const InputDecoration(
                                        labelText: 'AniList GraphQL 地址',
                                        border: OutlineInputBorder(),
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 3. 可插拔片源与字幕插槽（蜜柑 Mikan RSS / 通用 BT RSS / 本地目录）
                        FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '可插拔片源与字幕插槽',
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: RhodesPalette.textMain,
                                        ),
                                      ),
                                      Text(
                                        '支持随时修改域名、启停或新增 RSS/磁力/本地目录规则',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: RhodesPalette.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                  Row(
                                    children: [
                                      _MiniActionChip(
                                        label: '扫描目录',
                                        onTap: _scanLocalFolder,
                                      ),
                                      const SizedBox(width: 6),
                                      _MiniActionChip(
                                        label: '+ 新增插槽',
                                        accent: true,
                                        onTap: () => _showSlotEditorDialog(),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              ...ctrl.slots.map(
                                (slot) => Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.74),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color:
                                          Colors.white.withValues(alpha: 0.92),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: RhodesPalette.accentCyan
                                              .withValues(alpha: 0.14),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          slot.kind == 'subtitle'
                                              ? '字幕槽'
                                              : '片源槽',
                                          style: const TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color: RhodesPalette.accentCyanDark,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              slot.name,
                                              style: const TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            Text(
                                              slot.config['url']?.toString() ??
                                                  slot.slotType,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: RhodesPalette.mono(
                                                fontSize: 10,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '编辑域名 / 配置',
                                        icon: const Icon(
                                          Icons.edit_outlined,
                                          size: 16,
                                          color: RhodesPalette.textSecondary,
                                        ),
                                        onPressed: () =>
                                            _showSlotEditorDialog(editing: slot),
                                      ),
                                      Switch(
                                        value: slot.enabled,
                                        activeThumbColor:
                                            RhodesPalette.accentCyan,
                                        onChanged: (v) =>
                                            ctrl.togglePluginSlot(slot, v),
                                      ),
                                      if (!slot.id.startsWith('builtin_'))
                                        IconButton(
                                          tooltip: '删除插槽',
                                          icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            size: 17,
                                            color: RhodesPalette.textMuted,
                                          ),
                                          onPressed: () =>
                                              ctrl.deletePluginSlot(slot.id),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );

                    final rightCol = Column(
                      children: [
                        // 1. 本地片源直读拖放区
                        DropTarget(
                          onDragEntered: (_) =>
                              setState(() => _isDragging = true),
                          onDragExited: (_) =>
                              setState(() => _isDragging = false),
                          onDragDone: (details) {
                            setState(() => _isDragging = false);
                            _handleDroppedFiles(details.files);
                          },
                          child: FrostedGlassBox(
                            blur: 20,
                            borderRadius: BorderRadius.circular(24),
                            color: _isDragging
                                ? Colors.white.withValues(alpha: 0.94)
                                : const Color(0xC7F8FAFC),
                            borderColor: _isDragging
                                ? RhodesPalette.accentCyan
                                : const Color(0xFFCBD5E1),
                            borderWidth: 1.8,
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: RhodesPalette.accentCyan
                                        .withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: const Icon(
                                    Icons.upload_file_rounded,
                                    color: RhodesPalette.accentCyan,
                                    size: 24,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                const Text(
                                  '本地片源直读',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                    color: RhodesPalette.textMain,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  '拖拽或选择本地 MKV / MP4 / WebM 与 ASS/SRT，原画直出',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: RhodesPalette.textMuted,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            RhodesPalette.accentCyan,
                                        foregroundColor: Colors.white,
                                        elevation: 0,
                                        shape: const StadiumBorder(),
                                      ),
                                      onPressed: _pickLocalVideo,
                                      child: const Text(
                                        '选择本地视频',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        backgroundColor: Colors.white
                                            .withValues(alpha: 0.85),
                                        foregroundColor: RhodesPalette.textMain,
                                        shape: const StadiumBorder(),
                                      ),
                                      onPressed: _pickLocalSubtitle,
                                      child: const Text(
                                        '附加字幕 (.ass/.srt)',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  ctrl.attachedLocalSubPath != null
                                      ? '已加载字幕：${p.basename(ctrl.attachedLocalSubPath!)}'
                                      : '未加载外部字幕文件',
                                  style: RhodesPalette.mono(
                                    fontSize: 10.5,
                                    color: ctrl.attachedLocalSubPath != null
                                        ? RhodesPalette.accentCyanDark
                                        : RhodesPalette.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 2. 本机 TorrServer 边下边播引擎管理（严格 127.0.0.1 绑定 + PID 隔离）
                        FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '本机 TorrServer 边下边播引擎',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.textMain,
                                    ),
                                  ),
                                  Text(
                                    '127.0.0.1 ONLY',
                                    style: RhodesPalette.mono(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.accentCyan,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                tsBin != null
                                    ? '状态：已就绪 (${p.basename(tsBin)})'
                                    : '状态：未检测到本地二进制文件',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: RhodesPalette.textMain,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                ctrl.torrServer.isRunning
                                    ? '运行中 · http://127.0.0.1:${ctrl.torrServer.boundPort} (PID: ${ctrl.torrServer.runningPid})'
                                    : '按需启动 · 仅绑定 127.0.0.1 环回 + 只读模式 (--rdb) · 退出精确回收自身 PID',
                                style: RhodesPalette.mono(
                                  fontSize: 10.5,
                                  color: RhodesPalette.textMuted,
                                ),
                              ),
                              if (_isDownloadingTorrServer) ...[
                                const SizedBox(height: 10),
                                LinearProgressIndicator(
                                  value: _downloadProgress > 0
                                      ? _downloadProgress
                                      : null,
                                  color: RhodesPalette.accentCyan,
                                ),
                              ],
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  _MiniActionChip(
                                    label: _isDownloadingTorrServer
                                        ? '下载中...'
                                        : '一键下载官方 Release',
                                    accent: true,
                                    onTap: _downloadOfficialTorrServer,
                                  ),
                                  _MiniActionChip(
                                    label: '手动指定 exe 路径',
                                    onTap: _pickTorrServerExe,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 3. 临时缓存空间（2-5 GB 受控配额）
                        FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    '临时缓存空间',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.textMain,
                                    ),
                                  ),
                                  Text(
                                    ctrl.cacheStats.formattedUsage,
                                    style: RhodesPalette.mono(
                                      fontSize: 12,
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
                                  minHeight: 8,
                                  backgroundColor: RhodesPalette.sliderTrack
                                      .withValues(alpha: 0.6),
                                  color: RhodesPalette.accentCyan,
                                ),
                              ),
                              Row(
                                children: [
                                  const Text(
                                    '上限配额 (2–5 GB):',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: RhodesPalette.textMuted,
                                    ),
                                  ),
                                  Expanded(
                                    child: Slider(
                                      value: ctrl.settings.cacheLimitGb,
                                      min: 2.0,
                                      max: 5.0,
                                      divisions: 6,
                                      activeColor: RhodesPalette.accentCyan,
                                      label:
                                          '${ctrl.settings.cacheLimitGb.toStringAsFixed(1)} GB',
                                      onChanged: (v) => ctrl.updateSettings(
                                        ctrl.settings.copyWith(cacheLimitGb: v),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Row(
                                    children: [
                                      Checkbox(
                                        value:
                                            ctrl.settings.autoClearCacheOnExit,
                                        activeColor: RhodesPalette.accentCyan,
                                        visualDensity: VisualDensity.compact,
                                        onChanged: (v) {
                                          if (v != null) {
                                            ctrl.updateSettings(
                                              ctrl.settings.copyWith(
                                                autoClearCacheOnExit: v,
                                              ),
                                            );
                                          }
                                        },
                                      ),
                                      const Text(
                                        '正常退出自动清理 · 不囤大硬盘',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: RhodesPalette.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                  TextButton(
                                    onPressed: () async {
                                      await ctrl.clearCacheNow();
                                      widget.onShowToast('本地临时缓存已清空');
                                    },
                                    child: const Text(
                                      '立即清理',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: RhodesPalette.accentCyan,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),

                        // 4. RTX 4060 硬解调度
                        FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    'MPV 硬解与显卡调度',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.textMain,
                                    ),
                                  ),
                                  Text(
                                    'GPU // D3D11VA',
                                    style: RhodesPalette.mono(
                                      fontSize: 10.5,
                                      color: RhodesPalette.accentCyan,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '优先渲染显卡：$gpuLabel',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: RhodesPalette.textMain,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '硬解模式：${telemetry.hwdecCurrent} | 全部适配器：${ctrl.gpuInfo.allAdapters.join(' / ')}',
                                style: RhodesPalette.mono(
                                  fontSize: 10,
                                  color: RhodesPalette.textMuted,
                                ),
                              ),
                              const SizedBox(height: 10),
                              DropdownButtonFormField<String>(
                                initialValue: ctrl.settings.hwdecMode,
                                decoration: const InputDecoration(
                                  labelText: '硬件解码模式 (优先 RTX 4060)',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: 'd3d11va',
                                    child: Text('d3d11va（推荐：RTX 4060 零拷贝）'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'd3d11va-copy',
                                    child: Text('d3d11va-copy（兼容滤镜模式）'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'auto-safe',
                                    child: Text('auto-safe（自动安全硬解）'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'no',
                                    child: Text('no（软件解码回退）'),
                                  ),
                                ],
                                onChanged: (v) async {
                                  if (v != null) {
                                    await ctrl.updateSettings(
                                      ctrl.settings.copyWith(hwdecMode: v),
                                    );
                                    widget.onShowToast('已切换 MPV 硬解策略：$v');
                                  }
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    );

                    if (wide) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 7, child: leftCol),
                          const SizedBox(width: 22),
                          Expanded(flex: 5, child: rightCol),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        leftCol,
                        const SizedBox(height: 20),
                        rightCol,
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return FrostedGlassBox(
      blur: 16,
      borderRadius: BorderRadius.circular(999),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              color: RhodesPalette.accentCyan,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: RhodesPalette.textMain,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniActionChip extends StatelessWidget {
  const _MiniActionChip({
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: accent
                ? RhodesPalette.accentCyan
                : Colors.white.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: accent
                  ? RhodesPalette.accentCyan
                  : Colors.black.withValues(alpha: 0.08),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: accent ? Colors.white : RhodesPalette.textMain,
            ),
          ),
        ),
      ),
    );
  }
}

class _ContinueWatchTile extends StatefulWidget {
  const _ContinueWatchTile({
    required this.item,
    required this.cacheManager,
    required this.timeText,
    required this.onTap,
  });

  final AnimeShowcaseItem item;
  final dynamic cacheManager;
  final String timeText;
  final VoidCallback onTap;

  @override
  State<_ContinueWatchTile> createState() => _ContinueWatchTileState();
}

class _ContinueWatchTileState extends State<_ContinueWatchTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final work = widget.item.work;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.80),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _hovered
                  ? RhodesPalette.accentCyan
                  : Colors.white.withValues(alpha: 0.92),
            ),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 46,
                  height: 62,
                  child: RhodesCachedImage(
                    url: work.hasPoster ? work.posterUrl : work.bannerUrl,
                    cacheManager: widget.cacheManager,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            work.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: RhodesPalette.textMain,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          widget.timeText,
                          style: RhodesPalette.mono(
                            fontSize: 11,
                            color: RhodesPalette.textMuted,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: widget.item.progressRatio,
                        minHeight: 6,
                        backgroundColor:
                            RhodesPalette.sliderTrack.withValues(alpha: 0.6),
                        color: RhodesPalette.accentCyan,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
