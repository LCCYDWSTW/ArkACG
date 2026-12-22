import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../domain/models/anime_models.dart';
import '../../domain/slots/provider_slots.dart';
import '../widgets/scene_illustrations.dart';

/// 第 4 屏：个人空间（「我」）：
/// - 继续观看（真实 SQLite 防归零进度 + JSON 备份导出/导入）
/// - 本地片源直读（拖拽或选择 MKV/MP4/WebM + 外挂 ASS/SRT + 文件夹扫描）
/// - 临时缓存空间（2–5 GB 配额调控 + 退出自动清理 + 立即清理）
/// - RTX 4060 硬解渲染显卡状态 & 可插拔片源/字幕插槽管理（零写死外部站）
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

  Future<void> _showAddSlotDialog() async {
    final nameCtrl = TextEditingController();
    final urlOrPathCtrl = TextEditingController();
    String selectedType = 'rss_magnet';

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
              title: const Text(
                '新增可插拔源 / 字幕插槽',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '软件本体不写死任何外部站点，你可以按需自由配置本地目录、RSS/磁力订阅、官方公开频道或独立字幕目录。',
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
                          child: Text('RSS / 磁力索引规则 (用户自定义 URL)'),
                        ),
                        DropdownMenuItem(
                          value: 'official_channel',
                          child: Text('官方公开频道 Feed (用户自定义 URL)'),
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
                      onChanged: (v) {
                        if (v != null) setLocal(() => selectedType = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: '插槽名称',
                        hintText: '例如：我的新番 RSS 订阅',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: urlOrPathCtrl,
                      decoration: InputDecoration(
                        labelText: isLocalDir ? '本地文件夹路径' : 'RSS / Feed 地址',
                        hintText: isLocalDir
                            ? r'例如：E:\Anime\BD'
                            : 'https://example.com/rss.xml',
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
      final slot = SlotConfig(
        id: 'slot_${DateTime.now().millisecondsSinceEpoch}',
        name: nameCtrl.text.trim(),
        kind: isSub ? 'subtitle' : 'source',
        slotType: selectedType,
        enabled: true,
        config: isDir
            ? {'directories': [urlOrPathCtrl.text.trim()]}
            : {'url': urlOrPathCtrl.text.trim()},
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await widget.controller.addPluginSlot(slot);
      widget.onShowToast('已添加插槽：${slot.name}');
    }
    nameCtrl.dispose();
    urlOrPathCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final telemetry = ctrl.mpvService.telemetry;
    final gpuLabel = telemetry.activeRendererGpu.isNotEmpty
        ? telemetry.activeRendererGpu
        : ctrl.gpuInfo.preferredAdapter;
    final continueList = ctrl.items.take(4).toList();

    return RhodesArchitecturalBackground(
      watermarkText: 'PERSONAL // TERMINAL',
      circleRight: true,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 92, 32, 36),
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
                          '个人空间',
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
                        _StatusPill(
                          label: 'MPV · $gpuLabel',
                        ),
                        const _StatusPill(label: '零广告纯净模式'),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 22),

                // Main 12-Col Layout (7 : 5)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 900;
                    final leftCol = Column(
                      children: [
                        // 1. 继续观看（防归零续播 + JSON 备份）
                        FrostedGlassBox(
                          blur: 20,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.all(22),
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
                                        'RESUME READY',
                                        style: RhodesPalette.mono(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: RhodesPalette.accentCyan,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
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
                              const SizedBox(height: 14),
                              ...continueList.map(
                                (a) => Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _ContinueWatchTile(
                                    item: a,
                                    timeText:
                                        'EP.${a.lastEpisodeNumber.toString().padLeft(2, '0')} · ${_formatTime(a.lastPositionSeconds)}',
                                    onTap: () => widget.onOpenPlayer(a),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),

                        // 2. 可插拔片源与字幕插槽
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
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        '可插拔片源与字幕插槽',
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: RhodesPalette.textMain,
                                        ),
                                      ),
                                      Text(
                                        '本体零写死外部站 · 支持本地目录 / RSS 磁力 / 独立字幕 / 官方频道',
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
                                        onTap: _showAddSlotDialog,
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
                                    color: Colors.white.withValues(alpha: 0.72),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.9),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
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
                                            fontSize: 10.5,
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
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            Text(
                                              slot.slotType,
                                              style: RhodesPalette.mono(
                                                fontSize: 10.5,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: slot.enabled,
                                        activeThumbColor:
                                            RhodesPalette.accentCyan,
                                        onChanged: (v) => ctrl
                                            .togglePluginSlot(slot, v),
                                      ),
                                      if (!slot.id.startsWith('builtin_'))
                                        IconButton(
                                          icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            size: 18,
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
                                ? Colors.white.withValues(alpha: 0.92)
                                : const Color(0xC2F8FAFC),
                            borderColor: _isDragging
                                ? RhodesPalette.accentCyan
                                : const Color(0xFFCBD5E1),
                            borderWidth: 1.8,
                            padding: const EdgeInsets.all(22),
                            child: Column(
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: RhodesPalette.accentCyan
                                        .withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: const Icon(
                                    Icons.upload_file_rounded,
                                    color: RhodesPalette.accentCyan,
                                    size: 26,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  '本地片源直读',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: RhodesPalette.textMain,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                const Text(
                                  '支持拖拽或选择本地 MKV / MP4 / WebM 视频，零转码原画直出',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: RhodesPalette.textMuted,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 10,
                                  runSpacing: 8,
                                  children: [
                                    ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            RhodesPalette.accentCyan,
                                        foregroundColor: Colors.white,
                                        elevation: 0,
                                        shape: const StadiumBorder(),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 18,
                                          vertical: 10,
                                        ),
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
                                        backgroundColor:
                                            Colors.white.withValues(alpha: 0.85),
                                        foregroundColor: RhodesPalette.textMain,
                                        side: BorderSide(
                                          color: Colors.black
                                              .withValues(alpha: 0.10),
                                        ),
                                        shape: const StadiumBorder(),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 10,
                                        ),
                                      ),
                                      onPressed: _pickLocalSubtitle,
                                      child: const Text(
                                        '附加本地字幕 (.ass/.srt)',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  ctrl.attachedLocalSubPath != null
                                      ? '已加载字幕：${p.basename(ctrl.attachedLocalSubPath!)}'
                                      : '未加载外部字幕文件',
                                  style: RhodesPalette.mono(
                                    fontSize: 11,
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

                        // 2. 临时缓存空间（2-5 GB 受控配额 + 自动清理）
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
                                      fontSize: 13,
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
                              const SizedBox(height: 10),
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

                        // 3. RTX 4060 硬件加速与渲染显卡状态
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
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: RhodesPalette.textMain,
                                    ),
                                  ),
                                  Text(
                                    'GPU // D3D11VA',
                                    style: RhodesPalette.mono(
                                      fontSize: 11,
                                      color: RhodesPalette.accentCyan,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '当前优先渲染显卡：$gpuLabel',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: RhodesPalette.textMain,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '硬解后端：${telemetry.hwdecCurrent}  |  本机显卡：${ctrl.gpuInfo.allAdapters.join(' / ')}',
                                style: RhodesPalette.mono(
                                  fontSize: 10.5,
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
                                    child: Text(
                                      'd3d11va（推荐：RTX 4060 零拷贝，带安全回退）',
                                    ),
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
                                    child: Text('no（纯软件解码回退）'),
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
                          const SizedBox(width: 24),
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
              fontSize: 12,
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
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
    required this.timeText,
    required this.onTap,
  });

  final AnimeShowcaseItem item;
  final String timeText;
  final VoidCallback onTap;

  @override
  State<_ContinueWatchTile> createState() => _ContinueWatchTileState();
}

class _ContinueWatchTileState extends State<_ContinueWatchTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _hovered
                  ? RhodesPalette.accentCyan
                  : Colors.white.withValues(alpha: 0.92),
            ),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 96,
                  height: 54,
                  child: SceneIllustration(
                    sceneKey: widget.item.work.svgSceneKey,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            widget.item.work.title,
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
                    const SizedBox(height: 10),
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
