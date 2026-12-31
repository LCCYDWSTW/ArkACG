import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_controller.dart';
import '../../app/rhodes_theme.dart';
import '../../core/kazumi/kazumi_rule.dart';

/// 「在线片源规则管理」弹窗（兼容标准 Kazumi JSON 格式）：
/// - 一键导入本地 .json / 粘贴规则 JSON / 订阅规则仓库 URL
/// - 每条规则支持：启停、上下排序、一键改域名（换网址秒修）、连通性测速、删除
class KazumiRuleManagerDialog extends StatefulWidget {
  const KazumiRuleManagerDialog({
    super.key,
    required this.controller,
    required this.onShowToast,
  });

  final AppController controller;
  final ValueChanged<String> onShowToast;

  @override
  State<KazumiRuleManagerDialog> createState() =>
      _KazumiRuleManagerDialogState();
}

class _KazumiRuleManagerDialogState extends State<KazumiRuleManagerDialog> {
  final Map<String, KazumiDiagnosticReport> _diagReports = {};
  final Map<String, String> _diagLiveStep = {};
  final Set<String> _testingIds = {};
  bool _importingRepo = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_refresh);
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _importLocalJsonFile() async {
    const group = XTypeGroup(label: 'Kazumi JSON 规则', extensions: ['json']);
    final files = await openFiles(acceptedTypeGroups: const [group]);
    if (files.isEmpty) return;

    int total = 0;
    for (final f in files) {
      try {
        final raw = await File(f.path).readAsString();
        total += await widget.controller.importKazumiRulesFromJson(raw);
      } catch (e) {
        widget.onShowToast('解析 ${f.name} 失败：$e');
      }
    }
    if (total > 0) {
      widget.onShowToast('成功导入 $total 条 Kazumi 在线规则');
    }
  }

  Future<void> _showPasteJsonDialog() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final pal = AppThemePalette.of(ctx);
        return AlertDialog(
          backgroundColor: pal.surfaceElevated,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Text(
            '粘贴 Kazumi JSON 规则',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: pal.textPrimary,
            ),
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '支持粘贴单条规则对象 {...} 或多条规则数组 [...]（兼容标准 Kazumi 字段：name、baseURL、searchURL、searchList、chapterRoads 等）。',
                  style: TextStyle(fontSize: 11.5, color: pal.textMuted),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctrl,
                  maxLines: 10,
                  style: RhodesPalette.mono(
                    fontSize: 11.5,
                    color: pal.textPrimary,
                  ),
                  decoration: const InputDecoration(
                    hintText:
                        '{\n  "name": "示例纯净站",\n  "baseURL": "https://...",\n  ...\n}',
                    border: OutlineInputBorder(),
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
              child: const Text('解析并导入'),
            ),
          ],
        );
      },
    );

    if (ok == true && ctrl.text.trim().isNotEmpty) {
      try {
        final count =
            await widget.controller.importKazumiRulesFromJson(ctrl.text);
        widget.onShowToast('已导入 $count 条 Kazumi 在线规则');
      } catch (e) {
        widget.onShowToast('规则 JSON 格式错误：$e');
      }
    }
    ctrl.dispose();
  }

  Future<void> _showSubscribeRepoDialog() async {
    final urlCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final pal = AppThemePalette.of(ctx);
        return AlertDialog(
          backgroundColor: pal.surfaceElevated,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Text(
            '订阅自定义 Kazumi 规则仓库 URL',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: pal.textPrimary,
            ),
          ),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '输入指向 Kazumi JSON 规则文件或规则数组清单的 HTTP(S) 地址（软件本体不内置任何外站，完全由你自行订阅）。',
                  style: TextStyle(fontSize: 11.5, color: pal.textMuted),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: '规则 JSON / 仓库 URL',
                    hintText: 'https://raw.githubusercontent.com/.../rules.json',
                    border: OutlineInputBorder(),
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
              child: const Text('立即拉取'),
            ),
          ],
        );
      },
    );

    if (ok == true && urlCtrl.text.trim().isNotEmpty) {
      setState(() => _importingRepo = true);
      try {
        final entries = await widget.controller
            .fetchKazumiRepoEntries(urlCtrl.text.trim());
        if (!mounted) return;
        setState(() => _importingRepo = false);

        if (entries.length == 1) {
          final count = await widget.controller
              .importSelectedKazumiRepoEntries(entries);
          widget.onShowToast('已导入 $count 条 Kazumi 规则');
        } else {
          final selected = await _showRepoBatchPickerDialog(entries);
          if (selected != null && selected.isNotEmpty) {
            setState(() => _importingRepo = true);
            final count = await widget.controller
                .importSelectedKazumiRepoEntries(selected);
            widget.onShowToast('已批量同步并启用 $count 条 Kazumi 规则');
          }
        }
      } catch (e) {
        widget.onShowToast('订阅拉取失败：$e');
      } finally {
        if (mounted) setState(() => _importingRepo = false);
      }
    }
    urlCtrl.dispose();
  }

  Future<List<KazumiRepoIndexEntry>?> _showRepoBatchPickerDialog(
    List<KazumiRepoIndexEntry> entries,
  ) async {
    final checked = <int>{
      for (int i = 0; i < entries.length; i++)
        if (entries[i].useNativePlayer) i,
    };
    if (checked.isEmpty) {
      checked.addAll(List.generate(entries.length, (i) => i));
    }

    return showDialog<List<KazumiRepoIndexEntry>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final pal = AppThemePalette.of(ctx);
          return AlertDialog(
            backgroundColor: pal.surfaceElevated,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    '勾选要批量导入的规则',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setLocal(() {
                    if (checked.length == entries.length) {
                      checked.clear();
                    } else {
                      checked.addAll(List.generate(entries.length, (i) => i));
                    }
                  }),
                  child: Text(
                    checked.length == entries.length ? '全不选' : '全选',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 480,
              height: 360,
              child: ListView.separated(
                itemCount: entries.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: pal.hairline),
                itemBuilder: (_, idx) {
                  final e = entries[idx];
                  final isSel = checked.contains(idx);
                  return CheckboxListTile(
                    dense: true,
                    value: isSel,
                    activeColor: pal.accent,
                    title: Text(
                      e.name,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: pal.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      'v${e.version}${e.author.isNotEmpty ? ' · ${e.author}' : ''}${e.useNativePlayer ? ' · 支持原生MPV' : ''}',
                      style: RhodesPalette.mono(
                        fontSize: 10.5,
                        color: pal.textMuted,
                      ),
                    ),
                    onChanged: (v) => setLocal(() {
                      if (v == true) {
                        checked.add(idx);
                      } else {
                        checked.remove(idx);
                      }
                    }),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: pal.accent,
                  foregroundColor: pal.onAccent,
                ),
                onPressed: checked.isEmpty
                    ? null
                    : () => Navigator.pop(
                          ctx,
                          checked.map((i) => entries[i]).toList(),
                        ),
                child: Text('批量导入所选 (${checked.length})'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showEditDomainDialog(KazumiRule rule) async {
    final domainCtrl = TextEditingController(text: rule.baseURL);
    final jsonCtrl = TextEditingController(
      text: const JsonEncoder.withIndent('  ').convert(rule.toKazumiJson()),
    );
    bool advancedJson = false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final pal = AppThemePalette.of(ctx);
          return AlertDialog(
            backgroundColor: pal.surfaceElevated,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Text(
              '编辑规则：${rule.name}',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: pal.textPrimary,
              ),
            ),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: domainCtrl,
                    decoration: const InputDecoration(
                      labelText: '站点域名 / baseURL（换网址秒修，自动同步更新 searchURL）',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Checkbox(
                        value: advancedJson,
                        activeColor: pal.accent,
                        onChanged: (v) =>
                            setLocal(() => advancedJson = v ?? false),
                      ),
                      Text(
                        '展开编辑完整 Kazumi JSON（XPath / Referer / UA）',
                        style: TextStyle(
                          fontSize: 12,
                          color: pal.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  if (advancedJson)
                    TextField(
                      controller: jsonCtrl,
                      maxLines: 10,
                      style: RhodesPalette.mono(
                        fontSize: 11,
                        color: pal.textPrimary,
                      ),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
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
                child: const Text('保存修改'),
              ),
            ],
          );
        },
      ),
    );

    if (ok == true) {
      try {
        if (advancedJson) {
          final parsed = KazumiRule.fromKazumiJson(
            jsonDecode(jsonCtrl.text) as Map<String, dynamic>,
            idOverride: rule.id,
            enabledOverride: rule.enabled,
            sortOrderOverride: rule.sortOrder,
          );
          await widget.controller.updateKazumiRule(parsed);
        } else if (domainCtrl.text.trim().isNotEmpty) {
          await widget.controller
              .updateKazumiRule(rule.withReplacedDomain(domainCtrl.text));
        }
        widget.onShowToast('已更新规则「${rule.name}」');
      } catch (e) {
        widget.onShowToast('保存失败：$e');
      }
    }
    domainCtrl.dispose();
    jsonCtrl.dispose();
  }

  Future<void> _testSingleRule(KazumiRule rule) async {
    setState(() {
      _testingIds.add(rule.id);
      _diagLiveStep[rule.id] = '准备用《葬送的芙莉莲》实测连通与嗅探...';
    });
    final report = await widget.controller.diagnoseKazumiRule(
      rule,
      onStep: (step) {
        if (mounted) {
          setState(() => _diagLiveStep[rule.id] = step);
        }
      },
    );
    if (!mounted) return;
    setState(() {
      _testingIds.remove(rule.id);
      _diagLiveStep.remove(rule.id);
      _diagReports[rule.id] = report;
    });
  }

  @override
  Widget build(BuildContext context) {
    final rules = widget.controller.kazumiRules;

    final pal = AppThemePalette.of(context);
    final isCompact = MediaQuery.sizeOf(context).width < 680.0;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.all(isCompact ? 10 : 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 820,
          maxHeight: isCompact ? MediaQuery.sizeOf(context).height * 0.86 : 680,
        ),
        child: FrostedGlassBox(
          borderRadius: BorderRadius.circular(20),
          color: pal.surfaceElevated,
          borderColor: pal.glassBorder,
          child: Column(
            children: [
              // Themed header bar
              Container(
                height: 46,
                decoration: BoxDecoration(
                  color: pal.surface,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(19),
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Online Rules.',
                          style: RhodesPalette.mono(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: pal.accentText,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          '在线纯净源规则管理（兼容 Kazumi JSON）',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: pal.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: pal.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: pal.hairline),

              // Import toolbar
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: pal.accent,
                        foregroundColor: pal.onAccent,
                        elevation: 0,
                        shape: const StadiumBorder(),
                      ),
                      onPressed: _importLocalJsonFile,
                      icon: const Icon(Icons.file_open_outlined, size: 15),
                      label: const Text(
                        '① 导入本地规则 .json',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        backgroundColor: pal.surfaceMuted,
                        foregroundColor: pal.textPrimary,
                        side: BorderSide(color: pal.cardBorder),
                        shape: const StadiumBorder(),
                      ),
                      onPressed: _importingRepo ? null : _showSubscribeRepoDialog,
                      icon: const Icon(Icons.cloud_download_outlined, size: 15),
                      label: Text(
                        _importingRepo ? '正在拉取...' : '② 订阅规则链接在线拉取',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        backgroundColor: pal.surfaceMuted,
                        foregroundColor: pal.textPrimary,
                        side: BorderSide(color: pal.cardBorder),
                        shape: const StadiumBorder(),
                      ),
                      onPressed: _showPasteJsonDialog,
                      icon: const Icon(Icons.content_paste_rounded, size: 15),
                      label: const Text(
                        '③ 粘贴单条规则 JSON',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    Text(
                      '共 ${rules.length} 条（已启用 ${rules.where((r) => r.enabled).length} 条）',
                      style: RhodesPalette.mono(
                        fontSize: 11,
                        color: pal.textMuted,
                      ),
                    ),
                  ],
                ),
              ),

              // Rules List
              Expanded(
                child: rules.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.extension_outlined,
                                size: 42,
                                color: pal.accent.withValues(alpha: 0.75),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                '尚未导入任何在线规则',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: pal.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '在线纯净源通过可导入的站点规则文件（JSON）解析干净视频流，无需囤盘即点即看。\n支持上方三种方式快速导入，导入后与 BT 模式一样支持锁定路线点集数直接连播。',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: pal.textMuted,
                                  height: 1.55,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                        itemCount: rules.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, idx) {
                          final r = rules[idx];
                          final report = _diagReports[r.id];
                          final liveStep = _diagLiveStep[r.id];
                          final testing = _testingIds.contains(r.id);

                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: pal.surfaceElevated,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: r.enabled
                                    ? pal.accent.withValues(alpha: 0.36)
                                    : pal.cardBorder,
                              ),
                            ),
                            child: Row(
                              children: [
                                // Reorder arrows
                                Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    InkWell(
                                      onTap: idx > 0
                                          ? () => widget.controller
                                              .reorderKazumiRule(idx, -1)
                                          : null,
                                      child: Icon(
                                        Icons.keyboard_arrow_up_rounded,
                                        size: 16,
                                        color: idx > 0
                                            ? pal.textSecondary
                                            : pal.textPlaceholder
                                                .withValues(alpha: 0.35),
                                      ),
                                    ),
                                    InkWell(
                                      onTap: idx < rules.length - 1
                                          ? () => widget.controller
                                              .reorderKazumiRule(idx, 1)
                                          : null,
                                      child: Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                        size: 16,
                                        color: idx < rules.length - 1
                                            ? pal.textSecondary
                                            : pal.textPlaceholder
                                                .withValues(alpha: 0.35),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(width: 10),

                                // Rule info
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            r.name,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w700,
                                              color: pal.textPrimary,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 1.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: pal.accentSoft,
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              r.isApiSearchMode
                                                  ? 'API v${r.api}'
                                                  : (r.useWebview
                                                      ? 'WebView2 嗅探'
                                                      : '直链解析'),
                                              style: TextStyle(
                                                fontSize: 9.5,
                                                fontWeight: FontWeight.w600,
                                                color: pal.accentText,
                                              ),
                                            ),
                                          ),
                                          if (r.isTruncatedLegacyApiRule) ...[
                                            const SizedBox(width: 6),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 1.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: pal.isDark
                                                    ? const Color(0x38F59E0B)
                                                    : const Color(0xFFFEF3C7),
                                                borderRadius:
                                                    BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                '新版 API 规则 · 请重新订阅更新',
                                                style: TextStyle(
                                                  fontSize: 9.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: pal.isDark
                                                      ? const Color(0xFFFCD34D)
                                                      : const Color(0xFFB45309),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        r.baseURL,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: RhodesPalette.mono(
                                          fontSize: 11,
                                          color: pal.textMuted,
                                        ),
                                      ),
                                      if (liveStep != null) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          liveStep,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: RhodesPalette.mono(
                                            fontSize: 10.5,
                                            color: pal.accentText,
                                          ),
                                        ),
                                      ] else if (report != null) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          report.summary,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: RhodesPalette.mono(
                                            fontSize: 10.5,
                                            color: report.success
                                                ? (pal.isDark
                                                    ? const Color(0xFF34D399)
                                                    : const Color(0xFF059669))
                                                : (pal.isDark
                                                    ? const Color(0xFFFCA5A5)
                                                    : const Color(0xFFDC2626)),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),

                                // Actions: Test / Edit domain / Switch / Delete
                                TextButton(
                                  onPressed: testing
                                      ? null
                                      : () => _testSingleRule(r),
                                  child: Text(
                                    testing ? '实测中...' : '测试连通与嗅探',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: pal.accentText,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '改域名 / 编辑 JSON',
                                  icon: Icon(
                                    Icons.edit_outlined,
                                    size: 16,
                                    color: pal.textSecondary,
                                  ),
                                  onPressed: () => _showEditDomainDialog(r),
                                ),
                                Switch(
                                  value: r.enabled,
                                  activeThumbColor: pal.onAccent,
                                  activeTrackColor: pal.accent,
                                  onChanged: (v) => widget.controller
                                      .updateKazumiRule(r.copyWith(enabled: v)),
                                ),
                                IconButton(
                                  tooltip: '删除规则',
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 17,
                                    color: pal.textMuted,
                                  ),
                                  onPressed: () =>
                                      widget.controller.deleteKazumiRule(r.id),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
