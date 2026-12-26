import 'package:material_ui/material_ui.dart';

/// V4.4.2 全站统一「极速顺滑」动效规范：
/// - 统一采用起步极快、刹停柔和的指数减速曲线 `Cubic(0.16, 1.0, 0.3, 1.0)`，彻底消除拖沓感
/// - 严控三档时长：微交互 90–120ms、Tab/视图切换 140–160ms、页面/弹窗进场 180–200ms / 退场 130–150ms
abstract final class AppMotion {
  /// 核心进场 / 切换曲线：起步极快、刹停柔和
  static const Curve snappyCurve = Cubic(0.16, 1.0, 0.3, 1.0);

  /// 退场曲线：利落收尾
  static const Curve exitCurve = Curves.easeOutCubic;

  /// 微交互时长：鼠标悬停、胶囊选中、按钮反馈、悬停工具条 (110ms)
  static const Duration micro = Duration(milliseconds: 110);

  /// 极轻触觉微动效 (95ms)
  static const Duration microFast = Duration(milliseconds: 95);

  /// 顶栏 Tab 切换 / 内部视图切换时长 (150ms)
  static const Duration tabSwitch = Duration(milliseconds: 150);

  /// 详情页 / 播放页 / 弹窗 / 设置抽屉进场时长 (190ms)
  static const Duration pageEnter = Duration(milliseconds: 190);

  /// 详情页 / 播放页 / 弹窗 / 设置抽屉退场时长 (140ms)
  static const Duration pageExit = Duration(milliseconds: 140);

  /// 排行轮播切页时长 (240ms)
  static const Duration carouselStep = Duration(milliseconds: 240);

  /// 重负载任务（详情 CV/Staff、BT 检索/TorrServer 探活）相对进场动画的错峰延迟 (160ms)
  static const Duration deferHeavyLoad = Duration(milliseconds: 160);

  /// 主滚动列表/网格视口外预热缓存区 (900px ≈ 1.5 屏)
  static const double listCacheExtent = 900.0;
  static const ScrollCacheExtent listScrollCacheExtent =
      ScrollCacheExtent.pixels(listCacheExtent);

  /// 封面图片解码建议宽度档位
  static const int coverThumbCacheWidth = 140;
  static const int coverCardCacheWidth = 360;
  static const int coverHeroPosterCacheWidth = 480;
  static const int coverBlurBackdropCacheWidth = 180;
}

/// 纯 GPU 合成进场包装器：用于详情页、播放页与轻量浮层（仅使用 Fade + 微幅 Scale/Slide，绝不触发布局或 blur 重算）
class SnappySurfaceEntrance extends StatefulWidget {
  const SnappySurfaceEntrance({
    super.key,
    required this.child,
    this.duration = AppMotion.pageEnter,
    this.beginOpacity = 0.0,
    this.beginScale = 0.985,
    this.beginOffset = const Offset(0, 0.012),
  });

  final Widget child;
  final Duration duration;
  final double beginOpacity;
  final double beginScale;
  final Offset beginOffset;

  @override
  State<SnappySurfaceEntrance> createState() => _SnappySurfaceEntranceState();
}

class _SnappySurfaceEntranceState extends State<SnappySurfaceEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<double> _scale;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    final curved = CurvedAnimation(parent: _ctrl, curve: AppMotion.snappyCurve);
    _opacity = Tween<double>(
      begin: widget.beginOpacity,
      end: 1.0,
    ).animate(curved);
    _scale = Tween<double>(
      begin: widget.beginScale,
      end: 1.0,
    ).animate(curved);
    _slide = Tween<Offset>(
      begin: widget.beginOffset,
      end: Offset.zero,
    ).animate(curved);
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget current = widget.child;
    if (widget.beginScale != 1.0) {
      current = ScaleTransition(scale: _scale, child: current);
    }
    if (widget.beginOffset != Offset.zero) {
      current = SlideTransition(position: _slide, child: current);
    }
    return FadeTransition(opacity: _opacity, child: current);
  }
}

/// 懒加载保活页面槽位：首次访问时构建，后续通过 `Offstage` + `TickerMode` 保活且零重建、不耗电；
/// 每次切入激活时叠加 150ms 纯 GPU 合成轻转场（Fade 0.92 -> 1.0 + 轻微 6px 位移）
class KeepAliveMotionPage extends StatefulWidget {
  const KeepAliveMotionPage({
    super.key,
    required this.active,
    required this.hasVisited,
    required this.builder,
  });

  final bool active;
  final bool hasVisited;
  final WidgetBuilder builder;

  @override
  State<KeepAliveMotionPage> createState() => _KeepAliveMotionPageState();
}

class _KeepAliveMotionPageState extends State<KeepAliveMotionPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enterCtrl;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _enterCtrl = AnimationController(
      vsync: this,
      duration: AppMotion.tabSwitch,
      value: widget.active ? 1.0 : 0.0,
    );
    final curved = CurvedAnimation(
      parent: _enterCtrl,
      curve: AppMotion.snappyCurve,
    );
    _fade = Tween<double>(begin: 0.92, end: 1.0).animate(curved);
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.008),
      end: Offset.zero,
    ).animate(curved);
  }

  @override
  void didUpdateWidget(covariant KeepAliveMotionPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _enterCtrl.forward(from: 0.0);
    } else if (!widget.active && oldWidget.active) {
      _enterCtrl.stop();
    }
  }

  @override
  void dispose() {
    _enterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.hasVisited && !widget.active) {
      return const SizedBox.shrink();
    }
    return Offstage(
      offstage: !widget.active,
      child: ExcludeFocus(
        excluding: !widget.active,
        child: TickerMode(
          enabled: widget.active,
          child: RepaintBoundary(
            child: FadeTransition(
              opacity: _fade,
              child: SlideTransition(
                position: _slide,
                child: widget.builder(context),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
