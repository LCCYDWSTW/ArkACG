import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/app_motion.dart';
import '../../app/rhodes_theme.dart';
import '../../core/network/cached_image_provider.dart';
import '../../core/services/player_backdrop_picker.dart';
import '../../core/storage/user_data_store.dart';
import '../../domain/models/anime_models.dart';
import '../widgets/anime_grid_card.dart';

/// 模块 C：全新「我的」独立全宽个人主页
/// 1. 个性化资料横幅（支持换背景、换头像、行内编辑昵称/签名、快捷统计 + 唤起系统控制台）
/// 2. 最近观看（断点续播横向卡片 + 路线徽章 + 底部进度条）
/// 3. 我的收藏与快速分类（全部/在看/想看/看过 + 按收藏时间 / 按放送季度双维度分组 + 密度 & 羽化卡片）
/// 4. 随机起播加载封面图库管理（多选导入 + 拖拽导入 + 预览 + 单张删除）
class ProfileHomePage extends StatefulWidget {
  const ProfileHomePage({
    super.key,
    required this.controller,
    this.isActive = true,
    required this.onBackHome,
    required this.onOpenPlayer,
    required this.onOpenSystemConsole,
    required this.onShowToast,
  });

  final AppController controller;
  final bool isActive;
  final VoidCallback onBackHome;
  final void Function(AnimeShowcaseItem item, {String? overrideVideoPath})
      onOpenPlayer;
  final VoidCallback onOpenSystemConsole;
  final ValueChanged<String> onShowToast;

  @override
  State<ProfileHomePage> createState() => _ProfileHomePageState();
}

class _ProfileHomePageState extends State<ProfileHomePage> {
  bool _editingNickname = false;
  bool _editingSignature = false;
  late final TextEditingController _nickCtrl;
  late final TextEditingController _sigCtrl;
  final FocusNode _nickFocus = FocusNode();
  final FocusNode _sigFocus = FocusNode();

  String _collectionStatusFilter = 'all'; // 'all' | 'watching' | 'wish' | 'watched'
  String _collectionGroupMode = 'time'; // 'time' | 'season'
  bool _isDraggingBackdrops = false;
  List<String> _bundledBackdrops = const [];
  late final ValueNotifier<double> _bannerAlignYNotifier;
  final ValueNotifier<bool> _heroHoverNotifier = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    final p = widget.controller.userProfile;
    _nickCtrl = TextEditingController(text: p.nickname);
    _sigCtrl = TextEditingController(text: p.signature);
    _bannerAlignYNotifier = ValueNotifier<double>(p.bannerAlignY);
    unawaited(_loadBundledBackdrops());
  }

  @override
  void didUpdateWidget(covariant ProfileHomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isActive && oldWidget.isActive) {
      _nickFocus.unfocus();
      _sigFocus.unfocus();
      _heroHoverNotifier.value = false;
      if (_editingNickname || _editingSignature) {
        _editingNickname = false;
        _editingSignature = false;
      }
    }
    final latestAlignY = widget.controller.userProfile.bannerAlignY;
    if ((_bannerAlignYNotifier.value - latestAlignY).abs() > 0.001) {
      _bannerAlignYNotifier.value = latestAlignY;
    }
  }

  Future<void> _loadBundledBackdrops() async {
    final list = await PlayerBackdropPicker.shared.discoverAssets();
    if (mounted) setState(() => _bundledBackdrops = list);
  }

  @override
  void dispose() {
    _nickCtrl.dispose();
    _sigCtrl.dispose();
    _nickFocus.dispose();
    _sigFocus.dispose();
    _bannerAlignYNotifier.dispose();
    _heroHoverNotifier.dispose();
    super.dispose();
  }

  Future<void> _saveNickname() async {
    setState(() => _editingNickname = false);
    final v = _nickCtrl.text.trim();
    if (v.isNotEmpty) {
      await widget.controller.updateUserProfile(nickname: v);
      widget.onShowToast('已更新昵称');
    } else {
      _nickCtrl.text = widget.controller.userProfile.nickname;
    }
  }

  Future<void> _saveSignature() async {
    setState(() => _editingSignature = false);
    final v = _sigCtrl.text.trim();
    if (v.isNotEmpty) {
      await widget.controller.updateUserProfile(signature: v);
      widget.onShowToast('已更新个性签名');
    } else {
      _sigCtrl.text = widget.controller.userProfile.signature;
    }
  }

  Future<void> _pickAvatar() async {
    const group = XTypeGroup(
      label: '头像图片',
      extensions: ['png', 'jpg', 'jpeg', 'webp'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.controller.importUserAvatar(file.path);
    widget.onShowToast('已更新个人头像');
  }

  Future<void> _pickBanner() async {
    const group = XTypeGroup(
      label: '横幅背景图',
      extensions: ['png', 'jpg', 'jpeg', 'webp'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null) return;
    await widget.controller.importUserBanner(file.path);
    widget.onShowToast('已更新个人横幅背景');
  }

  Future<void> _pickBackdropImages() async {
    const group = XTypeGroup(
      label: '播放页加载封面',
      extensions: ['png', 'jpg', 'jpeg', 'webp'],
    );
    final files = await openFiles(acceptedTypeGroups: const [group]);
    if (files.isEmpty) return;
    final added =
        await widget.controller.importUserBackdrops(files.map((e) => e.path));
    if (added > 0) {
      widget.onShowToast('已导入 $added 张随机加载封面');
    }
  }

  Future<void> _openBackdropsDir() async {
    final dirPath = widget.controller.userDataStore.backdropsDir.path;
    try {
      if (Platform.isWindows) {
        await Process.run('explorer', [dirPath]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [dirPath]);
      } else {
        await Process.run('xdg-open', [dirPath]);
      }
    } catch (_) {}
  }

  void _previewBackdrop({required String path, required bool isFile}) {
    showDialog<void>(
      context: context,
      barrierColor: const Color(0xBF0A0E16),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.all(36),
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 960,
                  maxHeight: 580,
                ),
                child: isFile
                    ? Image.file(File(path), fit: BoxFit.contain)
                    : Image.asset(path, fit: BoxFit.contain),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => Navigator.of(ctx).pop(),
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: const BoxDecoration(
                      color: Color(0xCC0F172A),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.close_rounded,
                      color: Colors.white,
                      size: 18,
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

  String _fmt(int sec) {
    final s = sec < 0 ? 0 : sec;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final profile = ctrl.userProfile;
    final recent = ctrl.recentPlaybackHistory;
    final allCollections = ctrl.userCollections;
    final userBackdrops = ctrl.userBackdropFiles;
    final totalGalleryCount = userBackdrops.length + _bundledBackdrops.length;

    final filteredCollections = _collectionStatusFilter == 'all'
        ? allCollections
        : allCollections
            .where((e) => e.status.key == _collectionStatusFilter)
            .toList();

    final groupedCollections = _collectionGroupMode == 'season'
        ? CollectionEntry.groupBySeason(filteredCollections)
        : CollectionEntry.groupByTime(filteredCollections);

    final mediaPad = MediaQuery.paddingOf(context);
    final isCompact = MediaQuery.sizeOf(context).width < 760.0;

    return CustomScrollView(
      scrollCacheExtent: AppMotion.listScrollCacheExtent,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.only(
            bottom: isCompact ? (mediaPad.bottom + 88) : 64,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1. 方案 A：全页沉浸大画幅背景 + 底部身份信息栏
                _buildProfileBanner(
                  profile: profile,
                  watchingCount: ctrl.userDataStore
                      .countByStatus(CollectionStatus.watching),
                  wishCount:
                      ctrl.userDataStore.countByStatus(CollectionStatus.wish),
                  watchedCount: ctrl.userDataStore
                      .countByStatus(CollectionStatus.watched),
                  galleryCount: totalGalleryCount,
                ),
                const SizedBox(height: 18),

                // 2–4. 下方内容区居中收紧（maxWidth: 1440，避免宽屏空区过宽）
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1440),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: isCompact ? 14 : 28,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 2. 最近观看（断点续播）
                          _buildRecentSection(recent),
                          const SizedBox(height: 22),

                          // 3. 我的收藏与快速分类（按收藏时间 / 按放送季度）
                          _buildCollectionsSection(
                            ctrl: ctrl,
                            grouped: groupedCollections,
                            totalFiltered: filteredCollections.length,
                          ),
                          const SizedBox(height: 22),

                          // 4. 随机起播加载封面图库管理
                          _buildBackdropGallerySection(
                            userBackdrops: userBackdrops,
                            bundledBackdrops: _bundledBackdrops,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _setBannerAlignY(double y, {bool showToast = false}) async {
    final clamped = y.clamp(-1.0, 1.0).toDouble();
    _bannerAlignYNotifier.value = clamped;
    await widget.controller.updateUserProfile(bannerAlignY: clamped);
    if (showToast) {
      final label = clamped <= -0.3
          ? '偏上'
          : (clamped >= 0.3 ? '偏下' : '居中');
      widget.onShowToast('横幅构图已调整为：$label');
    }
  }

  Widget _buildBannerAlignSelector(double currentY) {
    final p = AppThemePalette.of(context);
    final activeKey = currentY <= -0.3
        ? 'top'
        : (currentY >= 0.3 ? 'bottom' : 'center');
    const presets = [
      ('top', '偏上', -0.65),
      ('center', '居中', 0.0),
      ('bottom', '偏下', 0.65),
    ];
    return Tooltip(
      message: '切换壁纸纵向焦点，也可直接在横幅上上下拖拽微调',
      child: Container(
        padding: const EdgeInsets.all(2.5),
        decoration: BoxDecoration(
          color: const Color(0x8A0F172A),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: presets.map((preset) {
            final selected = activeKey == preset.$1;
            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => _setBannerAlignY(preset.$3, showToast: true),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: selected ? p.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    preset.$2,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected
                          ? p.onAccent
                          : Colors.white.withValues(alpha: 0.88),
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildProfileBanner({
    required UserProfile profile,
    required int watchingCount,
    required int wishCount,
    required int watchedCount,
    required int galleryCount,
  }) {
    final p = AppThemePalette.of(context);
    final viewportSize = MediaQuery.sizeOf(context);
    final mediaPad = MediaQuery.paddingOf(context);
    final viewportHeight = viewportSize.height;
    final isCompact = viewportSize.width < 760.0;
    // 方案 A：桌面全页沉浸大画幅（440–640px）；手机端自适应紧凑高度（290–380px + 状态栏）
    final heroHeight = isCompact
        ? (viewportHeight * 0.36).clamp(290.0, 380.0) + mediaPad.top
        : (viewportHeight * 0.60).clamp(440.0, 640.0);

    return RepaintBoundary(
      child: MouseRegion(
        onEnter: (_) => _heroHoverNotifier.value = true,
        onExit: (_) => _heroHoverNotifier.value = false,
        child: SizedBox(
          width: double.infinity,
          height: heroHeight,
          child: ValueListenableBuilder<double>(
            valueListenable: _bannerAlignYNotifier,
            builder: (context, alignY, _) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  // 1. 整幅无边框沉浸背景（保留上下拖拽微调构图焦点）
                  if (profile.hasCustomBanner)
                    GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragUpdate: (details) {
                        final delta = -details.delta.dy / (heroHeight * 0.45);
                        _bannerAlignYNotifier.value =
                            (_bannerAlignYNotifier.value + delta)
                                .clamp(-1.0, 1.0);
                      },
                      onVerticalDragEnd: (_) {
                        unawaited(
                          _setBannerAlignY(_bannerAlignYNotifier.value),
                        );
                      },
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeUpDown,
                        child: Image.file(
                          File(profile.bannerPath),
                          fit: BoxFit.cover,
                          alignment: Alignment(0, alignY),
                          filterQuality: FilterQuality.medium,
                          gaplessPlayback: true,
                          width: double.infinity,
                          height: double.infinity,
                        ),
                      ),
                    )
                  else
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: p.isDark
                              ? const [
                                  Color(0xFF152030),
                                  Color(0xFF1C2D42),
                                  Color(0xFF134E5E),
                                ]
                              : const [
                                  Color(0xFF223347),
                                  Color(0xFF2B465E),
                                  Color(0xFF1A6D78),
                                ],
                        ),
                      ),
                    ),

                  // 2. 上方 70% 清晰通透不蒙灰，仅底部 30% 平滑垂直融入当前主题画布色
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0.0, 0.66, 0.80, 0.92, 1.0],
                            colors: [
                              Colors.transparent,
                              Colors.transparent,
                              p.canvasBg.withValues(alpha: 0.56),
                              p.canvasBg.withValues(alpha: 0.92),
                              p.canvasBg,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 3. 顶部左右操作条（避开固定顶栏；桌面悬停淡入换图工具，手机触控常显精简操作）
                  Positioned(
                    top: isCompact ? (mediaPad.top + 60) : 72,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1440),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompact ? 14 : 28,
                          ),
                          child: ValueListenableBuilder<bool>(
                            valueListenable: _heroHoverNotifier,
                            builder: (context, hovered, _) {
                              final showTools = isCompact || hovered;
                              return Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  if (!isCompact)
                                    AnimatedOpacity(
                                      opacity: hovered ? 1.0 : 0.45,
                                      duration: AppMotion.micro,
                                      curve: AppMotion.snappyCurve,
                                      child: _bannerActionPill(
                                        icon: Icons.arrow_back_rounded,
                                        label: '返回首页',
                                        onTap: widget.onBackHome,
                                      ),
                                    )
                                  else
                                    const SizedBox.shrink(),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      AnimatedOpacity(
                                        opacity: showTools ? 1.0 : 0.0,
                                        duration: AppMotion.micro,
                                        curve: AppMotion.snappyCurve,
                                        child: IgnorePointer(
                                          ignoring: !showTools,
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (!isCompact &&
                                                  profile.hasCustomBanner) ...[
                                                _buildBannerAlignSelector(
                                                  alignY,
                                                ),
                                                const SizedBox(width: 8),
                                              ],
                                              _bannerActionPill(
                                                icon: Icons.wallpaper_rounded,
                                                label: isCompact
                                                    ? '换背景'
                                                    : '更换背景',
                                                onTap: _pickBanner,
                                              ),
                                              if (!isCompact &&
                                                  profile.hasCustomBanner) ...[
                                                const SizedBox(width: 8),
                                                _bannerActionPill(
                                                  icon: Icons.restore_rounded,
                                                  label: '恢复默认',
                                                  onTap: () async {
                                                    _bannerAlignYNotifier.value =
                                                        0.0;
                                                    await widget.controller
                                                        .clearUserBanner();
                                                    await widget.controller
                                                        .updateUserProfile(
                                                      bannerAlignY: 0.0,
                                                    );
                                                    widget.onShowToast(
                                                      '已恢复默认背景',
                                                    );
                                                  },
                                                ),
                                              ],
                                              const SizedBox(width: 8),
                                            ],
                                          ),
                                        ),
                                      ),
                                      // 平时唯一常驻的极简半透明「设置」按钮（不挡人物脸部）
                                      _bannerActionPill(
                                        icon: Icons.tune_rounded,
                                        label: '设置',
                                        onTap: widget.onOpenSystemConsole,
                                      ),
                                    ],
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 4. 贴底个人身份栏（与下方内容区同宽居中对齐，手机端紧凑纵向排布不溢出）
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: isCompact ? 12 : 18,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1440),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompact ? 14 : 28,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  // 圆形大头像（点击更换头像）
                                  Tooltip(
                                    message: '点击更换本地头像',
                                    child: MouseRegion(
                                      cursor: SystemMouseCursors.click,
                                      child: GestureDetector(
                                        onTap: _pickAvatar,
                                        child: Stack(
                                          children: [
                                            Container(
                                              width: isCompact ? 64 : 90,
                                              height: isCompact ? 64 : 90,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                border: Border.all(
                                                  color: p.surfaceElevated,
                                                  width: 3.0,
                                                ),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: p.shadowColor
                                                        .withValues(alpha: 0.28),
                                                    blurRadius: 18,
                                                    offset: const Offset(0, 6),
                                                  ),
                                                ],
                                              ),
                                              child: ClipOval(
                                                child: profile.hasCustomAvatar
                                                    ? Image.file(
                                                        File(profile.avatarPath),
                                                        cacheWidth: 192,
                                                        filterQuality:
                                                            FilterQuality.medium,
                                                        gaplessPlayback: true,
                                                        fit: BoxFit.cover,
                                                      )
                                                    : Image.asset(
                                                        'assets/icons/app_icon.png',
                                                        cacheWidth: 192,
                                                        filterQuality:
                                                            FilterQuality.medium,
                                                        gaplessPlayback: true,
                                                        fit: BoxFit.cover,
                                                      ),
                                              ),
                                            ),
                                            Positioned(
                                              right: 0,
                                              bottom: 0,
                                              child: Container(
                                                width: isCompact ? 22 : 26,
                                                height: isCompact ? 22 : 26,
                                                decoration: BoxDecoration(
                                                  color: p.accent,
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                    color: p.surfaceElevated,
                                                    width: 1.8,
                                                  ),
                                                ),
                                                child: Icon(
                                                  Icons.camera_alt_rounded,
                                                  size: isCompact ? 11 : 13,
                                                  color: p.onAccent,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  SizedBox(width: isCompact ? 12 : 18),

                                  // 可行内编辑的昵称 & 个性签名
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (_editingNickname)
                                            SizedBox(
                                              width: isCompact ? 180 : 260,
                                              child: TextField(
                                                controller: _nickCtrl,
                                                focusNode: _nickFocus,
                                                autofocus: true,
                                                style: TextStyle(
                                                  fontSize: isCompact ? 18 : 22,
                                                  fontWeight: FontWeight.w800,
                                                  color: p.textPrimary,
                                                ),
                                                decoration: InputDecoration(
                                                  isDense: true,
                                                  contentPadding:
                                                      const EdgeInsets.symmetric(
                                                    vertical: 4,
                                                  ),
                                                  enabledBorder:
                                                      UnderlineInputBorder(
                                                    borderSide: BorderSide(
                                                      color: p.accent,
                                                    ),
                                                  ),
                                                  focusedBorder:
                                                      UnderlineInputBorder(
                                                    borderSide: BorderSide(
                                                      color: p.accent,
                                                      width: 2,
                                                    ),
                                                  ),
                                                ),
                                                onSubmitted: (_) =>
                                                    _saveNickname(),
                                                onTapOutside: (_) =>
                                                    _saveNickname(),
                                              ),
                                            )
                                          else
                                            Tooltip(
                                              message: '点击行内编辑昵称',
                                              child: MouseRegion(
                                                cursor:
                                                    SystemMouseCursors.click,
                                                child: GestureDetector(
                                                  onTap: () {
                                                    _nickCtrl.text =
                                                        profile.nickname;
                                                    setState(
                                                      () => _editingNickname =
                                                          true,
                                                    );
                                                  },
                                                  child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Flexible(
                                                        child: Text(
                                                          profile.nickname,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                            fontSize: isCompact
                                                                ? 19
                                                                : 24,
                                                            fontWeight:
                                                                FontWeight.w800,
                                                            color:
                                                                p.textPrimary,
                                                          ),
                                                        ),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      Icon(
                                                        Icons.edit_rounded,
                                                        size: 14,
                                                        color: p.textMuted,
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                          const SizedBox(height: 4),
                                          if (_editingSignature)
                                            SizedBox(
                                              width: isCompact ? 220 : 420,
                                              child: TextField(
                                                controller: _sigCtrl,
                                                focusNode: _sigFocus,
                                                autofocus: true,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: p.textSecondary,
                                                ),
                                                decoration: InputDecoration(
                                                  isDense: true,
                                                  contentPadding:
                                                      const EdgeInsets.symmetric(
                                                    vertical: 3,
                                                  ),
                                                  enabledBorder:
                                                      UnderlineInputBorder(
                                                    borderSide: BorderSide(
                                                      color: p.accent,
                                                    ),
                                                  ),
                                                  focusedBorder:
                                                      UnderlineInputBorder(
                                                    borderSide: BorderSide(
                                                      color: p.accent,
                                                      width: 1.5,
                                                    ),
                                                  ),
                                                ),
                                                onSubmitted: (_) =>
                                                    _saveSignature(),
                                                onTapOutside: (_) =>
                                                    _saveSignature(),
                                              ),
                                            )
                                          else
                                            Tooltip(
                                              message: '点击行内编辑个性签名',
                                              child: MouseRegion(
                                                cursor:
                                                    SystemMouseCursors.click,
                                                child: GestureDetector(
                                                  onTap: () {
                                                    _sigCtrl.text =
                                                        profile.signature;
                                                    setState(
                                                      () => _editingSignature =
                                                          true,
                                                    );
                                                  },
                                                  child: Text(
                                                    profile.signature,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize:
                                                          isCompact ? 12 : 13,
                                                      color: p.textSecondary,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (!isCompact) ...[
                                    const SizedBox(width: 16),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        _statBadge('在看', watchingCount),
                                        _statBadge('想看', wishCount),
                                        _statBadge('看过', watchedCount),
                                        _statBadge(
                                          '图库',
                                          galleryCount,
                                          unit: '张',
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                              if (isCompact) ...[
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    _statBadge('在看', watchingCount),
                                    _statBadge('想看', wishCount),
                                    _statBadge('看过', watchedCount),
                                    _statBadge('图库', galleryCount, unit: '张'),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _bannerActionPill({
    required IconData icon,
    required String label,
    bool highlight = false,
    required VoidCallback onTap,
  }) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: highlight
                ? p.accent.withValues(alpha: 0.94)
                : const Color(0x8A0F172A),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: highlight
                  ? p.accent
                  : Colors.white.withValues(alpha: 0.24),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: highlight ? p.onAccent : Colors.white),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: highlight ? p.onAccent : Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statBadge(String label, int value, {String unit = ''}) {
    final p = AppThemePalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
      decoration: BoxDecoration(
        color: p.surfaceElevated.withValues(alpha: p.isDark ? 0.86 : 0.88),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.cardBorder),
        boxShadow: [
          BoxShadow(
            color: p.shadowColor.withValues(alpha: 0.14),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$value$unit',
            style: RhodesPalette.mono(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              color: p.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentSection(List<PlaybackMemoryEntry> recent) {
    final p = AppThemePalette.of(context);
    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.circular(20),
      color: p.glassCard,
      borderColor: p.glassBorder,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.history_rounded,
                size: 18,
                color: p.accentText,
              ),
              const SizedBox(width: 8),
              Text(
                '最近观看（断点续播）',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${recent.length} 部',
                style: RhodesPalette.mono(
                  fontSize: 11.5,
                  color: p.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (recent.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text(
                '暂无观看记录。开始播放任意番剧后，将自动记录集数、秒数与所选片源路线。',
                style: TextStyle(fontSize: 13, color: p.textMuted),
              ),
            )
          else
            SizedBox(
              height: 138,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                scrollCacheExtent: AppMotion.listScrollCacheExtent,
                itemCount: recent.length,
                separatorBuilder: (_, _) => const SizedBox(width: 14),
                itemBuilder: (_, idx) {
                  final mem = recent[idx];
                  return _RecentPlaybackCard(
                    memory: mem,
                    cacheManager: widget.controller.cacheManager,
                    timeText: _fmt(mem.positionSeconds),
                    onTap: () => widget.onOpenPlayer(
                      mem.toShowcaseItem(),
                      overrideVideoPath: mem.localVideoPath.isNotEmpty &&
                              File(mem.localVideoPath).existsSync()
                          ? mem.localVideoPath
                          : null,
                    ),
                    onDelete: () =>
                        widget.controller.removePlaybackMemory(mem.subjectId),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCollectionsSection({
    required AppController ctrl,
    required Map<String, List<CollectionEntry>> grouped,
    required int totalFiltered,
  }) {
    final p = AppThemePalette.of(context);
    final isCompact = MediaQuery.sizeOf(context).width < 760.0;
    return FrostedGlassBox(
      blur: 22,
      borderRadius: BorderRadius.circular(20),
      color: p.glassCard,
      borderColor: p.glassBorder,
      padding: EdgeInsets.all(isCompact ? 14 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.star_rounded,
                        size: 19,
                        color: p.accentText,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '我的收藏',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 4),
                  // 状态筛选胶囊：全部 / 在看 / 想看 / 看过
                  ...[
                    ('all', '全部'),
                    ('watching', '在看'),
                    ('wish', '想看'),
                    ('watched', '看过'),
                  ].map((opt) {
                    final active = _collectionStatusFilter == opt.$1;
                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => setState(
                          () => _collectionStatusFilter = opt.$1,
                        ),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: active ? p.accent : p.surfaceSubtle,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            opt.$2,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: active ? p.onAccent : p.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  // 双维度分组切换：按收藏时间 / 按放送季度
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: p.surfaceSubtle,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: p.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _groupToggleChip('按收藏时间', 'time'),
                        _groupToggleChip('按放送季度', 'season'),
                      ],
                    ),
                  ),
                  if (!isCompact)
                    GridDensitySelector(
                      preferredColumns: ctrl.settings.scheduleColumns,
                      onChangeColumns: (cols) => unawaited(
                        ctrl.updateScheduleAndCardLabSettings(
                          scheduleColumns: cols,
                          persist: true,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (totalFiltered == 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Text(
                  '当前分类下暂无收藏番剧，可在播放页顶栏点击「收藏」一键加入追番清单。',
                  style: TextStyle(fontSize: 13, color: p.textMuted),
                ),
              ),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: grouped.entries.map((group) {
                final showcaseList =
                    group.value.map((e) => e.toShowcaseItem()).toList();
                final entryMap = {
                  for (final e in group.value) e.subjectId: e,
                };
                return Padding(
                  padding: const EdgeInsets.only(bottom: 22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 3,
                            height: 14,
                            decoration: BoxDecoration(
                              color: p.accent,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            group.key,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${group.value.length} 部',
                            style: RhodesPalette.mono(
                              fontSize: 11,
                              color: p.textMuted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      ResponsiveAnimePosterGrid(
                        items: showcaseList,
                        cacheManager: ctrl.cacheManager,
                        preferredColumns: ctrl.settings.scheduleColumns,
                        seamlessFadeCardEnabled:
                            ctrl.settings.seamlessFadeCardEnabled,
                        seamlessFadeHeightRatio:
                            ctrl.settings.seamlessFadeHeightRatio,
                        badgeBuilder: (item) =>
                            entryMap[item.work.id]?.status.label,
                        topRightOverlayBuilder: (item, hovered) {
                          if (!hovered) return null;
                          final entry = entryMap[item.work.id];
                          if (entry == null) return null;
                          return _CollectionCardQuickMenu(
                            entry: entry,
                            onChangeStatus: (st) =>
                                ctrl.setCollectionStatus(item, st),
                            onRemove: () =>
                                ctrl.removeCollectionById(entry.subjectId),
                          );
                        },
                        onTapItem: (item) => widget.onOpenPlayer(item),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  Widget _groupToggleChip(String label, String mode) {
    final p = AppThemePalette.of(context);
    final active = _collectionGroupMode == mode;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => setState(() => _collectionGroupMode = mode),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: active ? p.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              color: active ? p.onAccent : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBackdropGallerySection({
    required List<File> userBackdrops,
    required List<String> bundledBackdrops,
  }) {
    final pal = AppThemePalette.of(context);
    final total = userBackdrops.length + bundledBackdrops.length;
    return DropTarget(
      onDragEntered: (_) => setState(() => _isDraggingBackdrops = true),
      onDragExited: (_) => setState(() => _isDraggingBackdrops = false),
      onDragDone: (detail) async {
        setState(() => _isDraggingBackdrops = false);
        final added = await widget.controller
            .importUserBackdrops(detail.files.map((e) => e.path));
        if (added > 0) {
          widget.onShowToast('已拖入导入 $added 张加载封面');
        } else {
          widget.onShowToast('请拖入 .png / .jpg / .jpeg / .webp 图片文件');
        }
      },
      child: FrostedGlassBox(
        blur: 22,
        borderRadius: BorderRadius.circular(20),
        color: _isDraggingBackdrops
            ? pal.accentSoft
            : pal.glassCard,
        borderColor: _isDraggingBackdrops ? pal.accent : pal.glassBorder,
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 760 ? 14 : 20,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.photo_library_outlined,
                          size: 18,
                          color: pal.accentText,
                        ),
                        const SizedBox(width: 7),
                        Text(
                          '随机起播加载封面图库',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: pal.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '自定义 ${userBackdrops.length} 张 · 内置 ${bundledBackdrops.length} 张',
                      style: RhodesPalette.mono(
                        fontSize: 11,
                        color: pal.textMuted,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (Platform.isWindows ||
                        Platform.isLinux ||
                        Platform.isMacOS)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: pal.textPrimary,
                          side: BorderSide(color: pal.borderSubtle),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: _openBackdropsDir,
                        icon: const Icon(Icons.folder_open_rounded, size: 16),
                        label: const Text(
                          '打开目录',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: pal.accent,
                        foregroundColor: pal.onAccent,
                        elevation: 0,
                        shape: const StadiumBorder(),
                      ),
                      onPressed: _pickBackdropImages,
                      icon: const Icon(
                        Icons.add_photo_alternate_rounded,
                        size: 16,
                      ),
                      label: Text(
                        MediaQuery.sizeOf(context).width < 600
                            ? '添加图片'
                            : '添加本地图片（支持多选）',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (total == 0)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 34),
                decoration: BoxDecoration(
                  color: pal.surfaceSubtle,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: pal.borderSubtle),
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.cloud_upload_outlined,
                      size: 32,
                      color: pal.textMuted,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '点击右上角添加图片，或直接将本地壁纸拖拽到此处导入',
                      style: TextStyle(
                        fontSize: 13,
                        color: pal.textMuted,
                      ),
                    ),
                  ],
                ),
              )
            else
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  ...userBackdrops.map(
                    (f) => _BackdropThumbTile(
                      path: f.path,
                      isFile: true,
                      label: p.basename(f.path),
                      onPreview: () =>
                          _previewBackdrop(path: f.path, isFile: true),
                      onDelete: () async {
                        await widget.controller.deleteUserBackdrop(f.path);
                        widget.onShowToast('已删除该加载封面');
                      },
                    ),
                  ),
                  ...bundledBackdrops.map(
                    (assetPath) => _BackdropThumbTile(
                      path: assetPath,
                      isFile: false,
                      label: '内置默认',
                      onPreview: () =>
                          _previewBackdrop(path: assetPath, isFile: false),
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 12),
            Text(
              '每次打开播放页随机展示，至少 2 张时自动防连抽 · 也可直接拖拽图片文件到此区域导入（当前共 $total 张生效）。',
              style: TextStyle(
                fontSize: 11.5,
                color: pal.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentPlaybackCard extends StatefulWidget {
  const _RecentPlaybackCard({
    required this.memory,
    required this.cacheManager,
    required this.timeText,
    required this.onTap,
    required this.onDelete,
  });

  final PlaybackMemoryEntry memory;
  final dynamic cacheManager;
  final String timeText;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  State<_RecentPlaybackCard> createState() => _RecentPlaybackCardState();
}

class _RecentPlaybackCardState extends State<_RecentPlaybackCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    final m = widget.memory;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 304,
          decoration: BoxDecoration(
            color: p.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _hovered
                  ? p.accent.withValues(alpha: 0.65)
                  : p.borderSubtle,
            ),
            boxShadow: [
              BoxShadow(
                color: _hovered ? p.shadowColor : p.shadowColor.withValues(alpha: 0.06),
                blurRadius: _hovered ? 16 : 8,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(9),
                          child: SizedBox(
                            width: 74,
                            height: double.infinity,
                            child: RhodesCachedImage(
                              url: m.posterUrl.isNotEmpty
                                  ? m.posterUrl
                                  : m.bannerUrl,
                              cacheManager: widget.cacheManager,
                              width: 74,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      m.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: _hovered
                                            ? p.accentText
                                            : p.textPrimary,
                                      ),
                                    ),
                                  ),
                                  if (_hovered)
                                    GestureDetector(
                                      onTap: widget.onDelete,
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 15,
                                        color: p.textMuted,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '看到 EP.${m.episodeNumber.toString().padLeft(2, '0')} · ${widget.timeText}',
                                style: RhodesPalette.mono(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: p.accentText,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: p.surfaceSubtle,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  m.sourceRouteBadge,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: p.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: 3.5,
                  child: LinearProgressIndicator(
                    value: m.progressRatio.clamp(0.02, 1.0),
                    backgroundColor: p.surfaceSubtle,
                    valueColor: AlwaysStoppedAnimation(p.accent),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CollectionCardQuickMenu extends StatelessWidget {
  const _CollectionCardQuickMenu({
    required this.entry,
    required this.onChangeStatus,
    required this.onRemove,
  });

  final CollectionEntry entry;
  final ValueChanged<CollectionStatus> onChangeStatus;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: '调整收藏状态',
      onSelected: (v) {
        if (v == 'remove') {
          onRemove();
        } else {
          onChangeStatus(CollectionStatus.fromKey(v));
        }
      },
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'watching', height: 34, child: Text('标为「在看」')),
        PopupMenuItem(value: 'wish', height: 34, child: Text('标为「想看」')),
        PopupMenuItem(value: 'watched', height: 34, child: Text('标为「看过」')),
        PopupMenuItem(
          value: 'remove',
          height: 34,
          child: Text('移出收藏', style: TextStyle(color: Color(0xFFDC2626))),
        ),
      ],
      child: Container(
        width: 26,
        height: 26,
        decoration: const BoxDecoration(
          color: Color(0xBA0F172A),
          shape: BoxShape.circle,
        ),
        child: const Icon(
          Icons.more_horiz_rounded,
          size: 15,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _BackdropThumbTile extends StatefulWidget {
  const _BackdropThumbTile({
    required this.path,
    required this.isFile,
    required this.label,
    required this.onPreview,
    this.onDelete,
  });

  final String path;
  final bool isFile;
  final String label;
  final VoidCallback onPreview;
  final VoidCallback? onDelete;

  @override
  State<_BackdropThumbTile> createState() => _BackdropThumbTileState();
}

class _BackdropThumbTileState extends State<_BackdropThumbTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = AppThemePalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPreview,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 204,
          height: 116,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _hovered ? p.accent : p.borderSubtle,
              width: _hovered ? 1.5 : 1.0,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x141C242B),
                blurRadius: 8,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: Stack(
              fit: StackFit.expand,
              children: [
                widget.isFile
                    ? Image.file(
                        File(widget.path),
                        cacheWidth: 420,
                        filterQuality: FilterQuality.medium,
                        gaplessPlayback: true,
                        fit: BoxFit.cover,
                      )
                    : Image.asset(
                        widget.path,
                        cacheWidth: 420,
                        filterQuality: FilterQuality.medium,
                        gaplessPlayback: true,
                        fit: BoxFit.cover,
                      ),
                if (_hovered)
                  Container(
                    color: const Color(0x450F172A),
                    alignment: Alignment.center,
                    child: const Icon(
                      Icons.zoom_in_rounded,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                Positioned(
                  left: 7,
                  bottom: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xAD0F172A),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.onDelete != null && _hovered)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: widget.onDelete,
                        child: Container(
                          width: 24,
                          height: 24,
                          decoration: const BoxDecoration(
                            color: Color(0xD9DC2626),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
