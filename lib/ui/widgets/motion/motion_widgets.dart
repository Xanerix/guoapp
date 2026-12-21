import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app_scope.dart';
import '../../theme/motion.dart';

Widget _switcherLayout(
  Widget? current,
  List<Widget> previous,
  AlignmentGeometry alignment,
) => Stack(
  alignment: alignment,
  children: [
    for (final child in previous) _presence(child, leaving: true),
    if (current != null) _presence(current, leaving: false),
  ],
);

Widget _presence(Widget child, {required bool leaving}) => KeyedSubtree(
  key: child.key,
  child: HeroMode(
    enabled: !leaving,
    child: ExcludeFocus(
      excluding: leaving,
      child: IgnorePointer(
        ignoring: leaving,
        child: ExcludeSemantics(excluding: leaving, child: child),
      ),
    ),
  ),
);

class _ExitOnlyOpacity extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ExitOnlyOpacity(this.parent);

  @override
  final Animation<double> parent;

  @override
  double get value =>
      parent.status == AnimationStatus.reverse ||
          parent.status == AnimationStatus.dismissed
      ? parent.value
      : 1.0;
}

/// Cross-fades between children keyed by identity. Outgoing children are
/// excluded from focus, pointer input and semantics.
class FadeSwitcher extends StatelessWidget {
  const FadeSwitcher({
    super.key,
    required this.child,
    this.duration = Motion.medium,
    this.scale = false,
    this.fadeEnter = true,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final Duration duration;
  final bool scale;
  final bool fadeEnter;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.of(context, duration),
    switchInCurve: Motion.enter,
    switchOutCurve: Motion.exit,
    layoutBuilder: (current, previous) =>
        _switcherLayout(current, previous, alignment),
    transitionBuilder: (child, animation) {
      final opacity = fadeEnter ? animation : _ExitOnlyOpacity(animation);
      final fade = FadeTransition(opacity: opacity, child: child);
      if (!scale) return fade;
      return ScaleTransition(
        scale: Tween(begin: 0.96, end: 1.0).animate(animation),
        child: fade,
      );
    },
    child: child,
  );
}

/// Swaps an icon or small widget with a scale and fade. [child] must carry a
/// key that changes with its state.
class ToggleIconSwitcher extends StatelessWidget {
  const ToggleIconSwitcher({
    super.key,
    required this.child,
    this.duration = Motion.short,
  });

  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.of(context, duration),
    switchInCurve: Motion.enter,
    switchOutCurve: Motion.exit,
    layoutBuilder: (current, previous) =>
        _switcherLayout(current, previous, Alignment.center),
    transitionBuilder: (child, animation) => ScaleTransition(
      scale: Tween(begin: 0.7, end: 1.0).animate(animation),
      child: FadeTransition(opacity: animation, child: child),
    ),
    child: child,
  );
}

Widget fadeInFrameBuilder(
  BuildContext context,
  Widget child,
  int? frame,
  bool wasSynchronouslyLoaded, {
  Widget? placeholder,
}) {
  if (wasSynchronouslyLoaded) return child;
  return _ImageFadeOnce(
    ready: frame != null,
    placeholder: placeholder,
    child: child,
  );
}

class _ImageFadeOnce extends StatefulWidget {
  const _ImageFadeOnce({
    required this.ready,
    required this.child,
    this.placeholder,
  });
  final bool ready;
  final Widget child;
  final Widget? placeholder;

  @override
  State<_ImageFadeOnce> createState() => _ImageFadeOnceState();
}

class _ImageFadeOnceState extends State<_ImageFadeOnce>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _opacity;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    if (widget.ready) _done = true;
  }

  @override
  void didUpdateWidget(_ImageFadeOnce oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.ready && widget.ready && !_done && _controller == null) {
      final duration = Motion.of(context, Motion.medium);
      if (duration == Duration.zero) {
        _done = true;
        return;
      }
      final controller = _controller = AnimationController(
        vsync: this,
        duration: duration,
      );
      _opacity = CurvedAnimation(parent: controller, curve: Motion.standard);
      controller.addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        _opacity?.dispose();
        _opacity = null;
        _controller?.dispose();
        _controller = null;
        if (mounted) setState(() => _done = true);
      });
      controller.forward();
    }
  }

  @override
  void dispose() {
    _opacity?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;
    if (!widget.ready) return widget.placeholder ?? const SizedBox.shrink();
    final opacity = _opacity;
    if (opacity == null) return widget.child;
    final fading = FadeTransition(opacity: opacity, child: widget.child);
    if (widget.placeholder case final placeholder?) {
      return Stack(fit: StackFit.expand, children: [placeholder, fading]);
    }
    return fading;
  }
}

class FadeIn extends StatefulWidget {
  const FadeIn({super.key, this.enabled = true, required this.child});
  final bool enabled;
  final Widget child;

  @override
  State<FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<FadeIn> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _opacity;
  var _started = false;
  var _done = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final duration = widget.enabled
        ? Motion.of(context, Motion.medium)
        : Duration.zero;
    if (duration == Duration.zero) {
      _done = true;
      return;
    }
    final controller = _controller = AnimationController(
      vsync: this,
      duration: duration,
    );
    _opacity = CurvedAnimation(parent: controller, curve: Motion.enter);
    controller.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      _opacity?.dispose();
      _opacity = null;
      _controller?.dispose();
      _controller = null;
      if (mounted) setState(() => _done = true);
    });
    controller.forward();
  }

  @override
  void dispose() {
    _opacity?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;
    final opacity = _opacity;
    if (opacity == null) return widget.child;
    return FadeTransition(opacity: opacity, child: widget.child);
  }
}

class StaggerSpec {
  const StaggerSpec({
    required this.totalDuration,
    required this.itemFraction,
    required this.stepFraction,
    required this.maxWave,
    required this.offsetY,
  });

  static const zero = StaggerSpec(
    totalDuration: Duration.zero,
    itemFraction: 1,
    stepFraction: 0,
    maxWave: 0,
    offsetY: 0,
  );

  final Duration totalDuration;
  final double itemFraction;
  final double stepFraction;
  final int maxWave;
  final double offsetY;

  bool get isZero => totalDuration == Duration.zero;

  static StaggerSpec of(
    BuildContext context, {
    int maxWave = 7,
    double offsetY = 18,
  }) {
    if (Motion.reduced(context)) return zero;
    final television =
        context.getInheritedWidgetOfExactType<AppScope>()?.television ?? false;
    if (television) {
      final capped = maxWave.clamp(0, 5);
      const itemMs = 100;
      const stepMs = 10;
      final totalMs = itemMs + capped * stepMs;
      return StaggerSpec(
        totalDuration: Duration(milliseconds: totalMs),
        itemFraction: itemMs / totalMs,
        stepFraction: stepMs / totalMs,
        maxWave: capped,
        offsetY: (offsetY * 0.45).roundToDouble(),
      );
    }
    final capped = maxWave.clamp(0, 8);
    const itemMs = 280;
    const stepMs = 36;
    final totalMs = itemMs + capped * stepMs;
    return StaggerSpec(
      totalDuration: Duration(milliseconds: totalMs),
      itemFraction: itemMs / totalMs,
      stepFraction: stepMs / totalMs,
      maxWave: capped,
      offsetY: offsetY,
    );
  }
}

class _WaveOpacity extends Animation<double>
    with AnimationWithParentMixin<double> {
  _WaveOpacity(this.parent, this.start, this.end);

  @override
  final Animation<double> parent;
  final double start;
  final double end;

  @override
  double get value {
    if (end <= start) return 1;
    final local = ((parent.value - start) / (end - start)).clamp(0.0, 1.0);
    if (local <= 0) return 0;
    if (local >= 0.85) return 1;
    return Curves.easeOut.transform(local / 0.85);
  }
}

class StaggeredItem extends StatelessWidget {
  const StaggeredItem({
    super.key,
    required this.progress,
    required this.wave,
    required this.spec,
    required this.child,
  });

  final Animation<double>? progress;
  final int wave;
  final StaggerSpec spec;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final animation = progress;
    final active = animation != null && !spec.isZero && !animation.isCompleted;
    final clamped = active ? wave.clamp(0, spec.maxWave) : 0;
    final start = clamped * spec.stepFraction;
    final end = (start + spec.itemFraction).clamp(0.0, 1.0);
    final opacity = active
        ? _WaveOpacity(animation, start, end)
        : kAlwaysCompleteAnimation;
    final faded = FadeTransition(opacity: opacity, child: child);
    return AnimatedBuilder(
      animation: active ? animation : kAlwaysCompleteAnimation,
      child: faded,
      builder: (context, content) {
        if (!active || spec.offsetY == 0) {
          return Transform.translate(offset: Offset.zero, child: content);
        }
        final local = end <= start
            ? 1.0
            : ((animation.value - start) / (end - start)).clamp(0.0, 1.0);
        final offset = local >= 1.0
            ? 0.0
            : spec.offsetY * (1 - Curves.easeOutCubic.transform(local));
        return Transform.translate(offset: Offset(0, offset), child: content);
      },
    );
  }
}

class StaggeredEntrance extends StatefulWidget {
  const StaggeredEntrance({
    super.key,
    this.enabled = true,
    this.animateInitial = true,
    this.trigger = 0,
    this.wave = 0,
    this.offsetY = 18,
    required this.child,
  });

  final bool enabled;
  final bool animateInitial;
  final int trigger;
  final int wave;
  final double offsetY;
  final Widget child;

  @override
  State<StaggeredEntrance> createState() => _StaggeredEntranceState();
}

class _StaggeredEntranceState extends State<StaggeredEntrance>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  StaggerSpec _spec = StaggerSpec.zero;
  var _started = false;
  var _animating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      if (widget.enabled && widget.animateInitial) _play();
      return;
    }
    if (_animating && Motion.reduced(context)) {
      _stop();
    }
  }

  @override
  void didUpdateWidget(covariant StaggeredEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _stop();
      return;
    }
    if (widget.trigger != oldWidget.trigger) {
      _play();
    }
  }

  void _play() {
    _stop();
    final spec = StaggerSpec.of(
      context,
      maxWave: widget.wave,
      offsetY: widget.offsetY,
    );
    if (spec.isZero) return;
    _spec = spec;
    _animating = true;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed || !_animating) return;
        _stop();
        if (mounted) setState(() {});
      }));
    controller.duration = spec.totalDuration;
    unawaited(controller.forward(from: 0));
  }

  void _stop() {
    _animating = false;
    _controller?.stop();
    _spec = StaggerSpec.zero;
  }

  @override
  void dispose() {
    _stop();
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return StaggeredItem(
      progress: _animating ? _controller : null,
      wave: widget.wave,
      spec: _spec,
      child: widget.child,
    );
  }
}

class TabEntrance extends InheritedWidget {
  const TabEntrance({super.key, required this.epoch, required super.child});

  final ValueListenable<int> epoch;

  static ValueListenable<int>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TabEntrance>()?.epoch;

  @override
  bool updateShouldNotify(TabEntrance oldWidget) => epoch != oldWidget.epoch;
}

class _StaggerScopeData extends InheritedWidget {
  const _StaggerScopeData({
    required this.progress,
    required this.spec,
    required this.generation,
    required super.child,
  });

  final Animation<double>? progress;
  final StaggerSpec spec;
  final int generation;

  static _StaggerScopeData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_StaggerScopeData>();

  @override
  bool updateShouldNotify(_StaggerScopeData oldWidget) =>
      progress != oldWidget.progress ||
      spec != oldWidget.spec ||
      generation != oldWidget.generation;
}

class StaggerScope extends StatefulWidget {
  const StaggerScope({
    super.key,
    this.trigger,
    this.maxWave = 7,
    this.offsetY = 18,
    this.animateInitial = true,
    this.followEntrance = true,
    required this.child,
  });

  final Object? trigger;
  final int maxWave;
  final double offsetY;
  final bool animateInitial;
  final bool followEntrance;
  final Widget child;

  @override
  State<StaggerScope> createState() => _StaggerScopeState();
}

class _StaggerScopeState extends State<StaggerScope>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  StaggerSpec _spec = StaggerSpec.zero;
  ValueListenable<int>? _entrance;
  int _lastEntrance = 0;
  int _generation = 0;
  bool _started = false;
  bool _animating = false;
  bool _pendingPlay = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextEntrance = widget.followEntrance
        ? TabEntrance.maybeOf(context)
        : null;
    if (nextEntrance != _entrance) {
      _entrance?.removeListener(_onEntrance);
      _entrance = nextEntrance;
      _lastEntrance = nextEntrance?.value ?? 0;
      nextEntrance?.addListener(_onEntrance);
    }
    if (!_started) {
      _started = true;
      if (widget.animateInitial) _pendingPlay = true;
      return;
    }
    if (_animating && Motion.reduced(context)) {
      _stop();
    }
  }

  @override
  void didUpdateWidget(covariant StaggerScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.followEntrance != oldWidget.followEntrance) {
      final nextEntrance = widget.followEntrance
          ? TabEntrance.maybeOf(context)
          : null;
      if (nextEntrance != _entrance) {
        _entrance?.removeListener(_onEntrance);
        _entrance = nextEntrance;
        _lastEntrance = nextEntrance?.value ?? 0;
        nextEntrance?.addListener(_onEntrance);
      }
    }
    if (widget.trigger != oldWidget.trigger) {
      _pendingPlay = true;
    }
  }

  void _onEntrance() {
    final next = _entrance?.value ?? 0;
    if (next == _lastEntrance) return;
    _lastEntrance = next;
    if (!mounted) return;
    setState(() => _pendingPlay = true);
  }

  void _play() {
    _stop();
    final spec = StaggerSpec.of(
      context,
      maxWave: widget.maxWave,
      offsetY: widget.offsetY,
    );
    if (spec.isZero) return;
    _spec = spec;
    _animating = true;
    _generation++;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed || !_animating) return;
        _stop();
        if (mounted) setState(() {});
      }));
    controller.duration = spec.totalDuration;
    unawaited(controller.forward(from: 0));
  }

  void _stop() {
    _animating = false;
    _controller?.stop();
    _spec = StaggerSpec.zero;
  }

  @override
  void dispose() {
    _entrance?.removeListener(_onEntrance);
    _stop();
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_pendingPlay) {
      _pendingPlay = false;
      _play();
    }
    return _StaggerScopeData(
      progress: _animating ? _controller : null,
      spec: _spec,
      generation: _generation,
      child: widget.child,
    );
  }
}

class StaggerWave extends StatelessWidget {
  const StaggerWave({super.key, required this.wave, required this.child});

  final int wave;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = _StaggerScopeData.maybeOf(context);
    if (scope == null) return child;
    return StaggeredItem(
      progress: scope.progress,
      wave: wave,
      spec: scope.spec,
      child: child,
    );
  }
}

class SliverRevealSwitcher extends StatefulWidget {
  const SliverRevealSwitcher({
    super.key,
    this.status,
    this.statusSliver,
    this.gridSliver,
  }) : assert(
         (status != null ? 1 : 0) +
                 (statusSliver != null ? 1 : 0) +
                 (gridSliver != null ? 1 : 0) ==
             1,
       );

  final Widget? status;
  final Widget? statusSliver;
  final Widget? gridSliver;

  @override
  State<SliverRevealSwitcher> createState() => _SliverRevealSwitcherState();
}

class _SliverRevealSwitcherState extends State<SliverRevealSwitcher>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _statusCurve;
  Animation<double>? _statusOpacity;
  Widget? _leavingStatus;
  Widget? _leavingSliver;

  @override
  void didUpdateWidget(covariant SliverRevealSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.status != null || widget.statusSliver != null) {
      _clearReveal();
      return;
    }
    if (widget.gridSliver != null) {
      if (oldWidget.status != null) {
        _startReveal(status: oldWidget.status);
      } else if (oldWidget.statusSliver != null) {
        _startReveal(sliver: oldWidget.statusSliver);
      }
    }
  }

  void _startReveal({Widget? status, Widget? sliver}) {
    _clearReveal();
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) return;
    _leavingStatus = status;
    _leavingSliver = sliver;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        _clearReveal();
        if (mounted) setState(() {});
      }));
    controller.duration = duration;
    final curve = _statusCurve = CurvedAnimation(
      parent: controller,
      curve: Motion.exit,
    );
    _statusOpacity = Tween(begin: 1.0, end: 0.0).animate(curve);
    unawaited(controller.forward(from: 0));
  }

  void _clearReveal() {
    _leavingStatus = null;
    _leavingSliver = null;
    _statusOpacity = null;
    _statusCurve?.dispose();
    _statusCurve = null;
    _controller?.stop();
  }

  @override
  void dispose() {
    _clearReveal();
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeStatus = widget.status ?? _leavingStatus;
    final activeSliver = widget.statusSliver ?? _leavingSliver;
    final revealing =
        (_leavingStatus != null || _leavingSliver != null) &&
        widget.gridSliver != null;
    final grid = widget.gridSliver;
    return _SliverRevealStack(
      children: [
        if (activeStatus != null)
          KeyedSubtree(
            key: const ValueKey('status'),
            child: SliverFadeTransition(
              opacity: _statusOpacity ?? kAlwaysCompleteAnimation,
              sliver: SliverFillRemaining(
                hasScrollBody: true,
                child: ExcludeFocus(
                  excluding: revealing,
                  child: IgnorePointer(
                    ignoring: revealing,
                    child: ExcludeSemantics(
                      excluding: revealing,
                      child: FadeSwitcher(child: activeStatus),
                    ),
                  ),
                ),
              ),
            ),
          )
        else if (activeSliver != null)
          KeyedSubtree(
            key: const ValueKey('status-sliver'),
            child: SliverFadeTransition(
              opacity: _statusOpacity ?? kAlwaysCompleteAnimation,
              sliver: activeSliver,
            ),
          ),
        if (grid != null)
          KeyedSubtree(key: const ValueKey('grid'), child: grid),
      ],
    );
  }
}

class _SliverRevealStack extends MultiChildRenderObjectWidget {
  const _SliverRevealStack({required super.children});

  @override
  _RenderSliverRevealStack createRenderObject(BuildContext context) =>
      _RenderSliverRevealStack();
}

class _RenderSliverRevealStack extends RenderSliver
    with
        ContainerRenderObjectMixin<
          RenderSliver,
          SliverPhysicalContainerParentData
        >,
        RenderSliverHelpers {
  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! SliverPhysicalContainerParentData) {
      child.parentData = SliverPhysicalContainerParentData();
    }
  }

  @override
  void performLayout() {
    final primary = lastChild;
    if (primary == null) {
      geometry = SliverGeometry.zero;
      return;
    }
    primary.layout(constraints, parentUsesSize: true);
    (primary.parentData! as SliverPhysicalContainerParentData).paintOffset =
        Offset.zero;
    geometry = primary.geometry;

    var child = firstChild;
    while (child != null && child != primary) {
      child.layout(constraints, parentUsesSize: true);
      (child.parentData! as SliverPhysicalContainerParentData).paintOffset =
          Offset.zero;
      child = childAfter(child);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    var child = firstChild;
    while (child != null) {
      if (child.geometry?.visible ?? false) {
        context.paintChild(child, offset);
      }
      child = childAfter(child);
    }
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    final primary = lastChild;
    final primaryGeometry = primary?.geometry;
    if (primary == null ||
        primaryGeometry == null ||
        primaryGeometry.hitTestExtent <= 0) {
      return false;
    }
    return primary.hitTest(
      result,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition,
    );
  }

  @override
  double childMainAxisPosition(RenderSliver child) => 0;

  @override
  void applyPaintTransform(RenderSliver child, Matrix4 transform) {
    (child.parentData! as SliverPhysicalParentData).applyPaintTransform(
      transform,
    );
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (lastChild case final primary?) visitor(primary);
  }
}

class SpinningIcon extends StatefulWidget {
  const SpinningIcon({
    super.key,
    required this.spinning,
    required this.icon,
    this.size,
  });

  final bool spinning;
  final IconData icon;
  final double? size;

  @override
  State<SpinningIcon> createState() => _SpinningIconState();
}

class _SpinningIconState extends State<SpinningIcon>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );
  bool _reduced = false;
  bool _repeating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = Motion.reduced(context);
    _sync();
  }

  @override
  void didUpdateWidget(covariant SpinningIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spinning != widget.spinning) _sync();
  }

  void _sync() {
    if (_reduced) {
      _repeating = false;
      _controller
        ..stop()
        ..value = 0;
      return;
    }
    if (widget.spinning) {
      if (!_repeating) {
        _repeating = true;
        unawaited(_controller.repeat());
      }
      return;
    }
    _repeating = false;
    if (_controller.value == 0) {
      _controller.stop();
      return;
    }
    final remaining = (1 - _controller.value).clamp(0.0, 1.0);
    unawaited(
      _controller
          .animateTo(
            1,
            duration: Duration(
              milliseconds: (remaining * 480).round().clamp(120, 480),
            ),
            curve: Curves.easeOutCubic,
          )
          .then((_) {
            if (mounted && !widget.spinning) _controller.value = 0;
          }),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _controller,
    child: Icon(widget.icon, size: widget.size),
  );
}

class SlotText extends StatefulWidget {
  const SlotText({
    super.key,
    required this.template,
    required this.value,
    this.order = 0,
    this.style,
    this.textAlign = TextAlign.start,
    this.duration = const Duration(milliseconds: 220),
  });

  final String template;
  final String value;
  final int order;
  final TextStyle? style;
  final TextAlign textAlign;
  final Duration duration;

  @override
  State<SlotText> createState() => _SlotTextState();
}

class _SlotTextState extends State<SlotText>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  late String _current = widget.value;
  String? _previous;
  int _direction = 1;
  bool _animating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_animating && Motion.reduced(context)) {
      _finish();
    }
  }

  @override
  void didUpdateWidget(covariant SlotText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value == oldWidget.value) return;
    final duration = Motion.of(context, widget.duration);
    if (duration == Duration.zero) {
      _current = widget.value;
      _finish();
      return;
    }
    _direction = widget.order < oldWidget.order ? -1 : 1;
    _previous = _current;
    _current = widget.value;
    _animating = true;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed || !_animating) return;
        _finish();
        if (mounted) setState(() {});
      }));
    controller.duration = duration;
    unawaited(controller.forward(from: 0));
  }

  void _finish() {
    _previous = null;
    _animating = false;
    _controller?.stop();
  }

  @override
  void dispose() {
    _finish();
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, widget.duration);
    final marker = widget.template.indexOf('{0}');
    final prefix = marker >= 0 ? widget.template.substring(0, marker) : '';
    final suffix = marker >= 0 ? widget.template.substring(marker + 3) : '';
    final style = widget.style;
    final currentText = Text(
      _current,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    final previous = _previous;
    final controller = _controller;
    final slotContent = _animating && previous != null && controller != null
        ? AnimatedBuilder(
            animation: controller,
            child: currentText,
            builder: (context, currentChild) {
              final t = controller.value.clamp(0.0, 1.0);
              final outT = (t / 0.48).clamp(0.0, 1.0);
              final outOpacity = 1.0 - Curves.easeOut.transform(outT);
              final outDy =
                  -_direction * 0.45 * Curves.easeOutCubic.transform(outT);
              final inT = ((t - 0.14) / 0.86).clamp(0.0, 1.0);
              final inOpacity = Curves.easeOut.transform(
                (inT / 0.8).clamp(0.0, 1.0),
              );
              final inDy =
                  _direction *
                  0.48 *
                  (1.0 - Curves.easeOutCubic.transform(inT));
              return Stack(
                alignment: AlignmentDirectional.centerStart,
                clipBehavior: Clip.none,
                children: [
                  PositionedDirectional(
                    start: 0,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: ExcludeSemantics(
                        child: FractionalTranslation(
                          translation: Offset(0, outDy),
                          child: Opacity(
                            opacity: outOpacity,
                            child: Text(
                              previous,
                              maxLines: 1,
                              softWrap: false,
                              style: style,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  FractionalTranslation(
                    translation: Offset(0, inDy),
                    child: Opacity(opacity: inOpacity, child: currentChild),
                  ),
                ],
              );
            },
          )
        : currentText;

    final clipped = ClipRect(
      clipBehavior: _animating ? Clip.hardEdge : Clip.none,
      child: slotContent,
    );
    final resolved = marker >= 0 ? '$prefix$_current$suffix' : _current;
    return Semantics(
      label: resolved,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: widget.textAlign == TextAlign.center
            ? MainAxisAlignment.center
            : MainAxisAlignment.start,
        children: [
          if (prefix.isNotEmpty)
            Text(prefix, maxLines: 1, softWrap: false, style: style),
          Flexible(
            child: duration == Duration.zero
                ? clipped
                : AnimatedSize(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    alignment: AlignmentDirectional.centerStart,
                    child: clipped,
                  ),
          ),
          if (suffix.isNotEmpty)
            Text(suffix, maxLines: 1, softWrap: false, style: style),
        ],
      ),
    );
  }
}

class CollapsibleBar extends StatefulWidget {
  const CollapsibleBar({
    super.key,
    required this.visible,
    this.duration = Motion.medium,
    required this.child,
  });

  final bool visible;
  final Duration duration;
  final Widget child;

  @override
  State<CollapsibleBar> createState() => _CollapsibleBarState();
}

class _CollapsibleBarState extends State<CollapsibleBar>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  late double _heightFrom = widget.visible ? 1.0 : 0.0;
  late double _heightTo = widget.visible ? 1.0 : 0.0;
  late double _opacityFrom = widget.visible ? 1.0 : 0.0;
  late double _opacityTo = widget.visible ? 1.0 : 0.0;
  bool _animating = false;

  double get _height {
    if (!_animating) return _heightTo;
    final t = (_controller?.value ?? 1.0).clamp(0.0, 1.0);
    return _heightFrom +
        (_heightTo - _heightFrom) * Curves.easeOutCubic.transform(t);
  }

  double get _opacity {
    if (!_animating) return _opacityTo;
    final t = (_controller?.value ?? 1.0).clamp(0.0, 1.0);
    if (_opacityTo > _opacityFrom) {
      final delay = _heightFrom <= 0.01 ? 0.18 : 0.0;
      final local = ((t - delay) / (1.0 - delay)).clamp(0.0, 1.0);
      return (_opacityFrom +
              (_opacityTo - _opacityFrom) * Curves.easeOut.transform(local))
          .clamp(0.0, 1.0);
    }
    final local = (t / 0.36).clamp(0.0, 1.0);
    return (_opacityFrom +
            (_opacityTo - _opacityFrom) * Curves.easeOut.transform(local))
        .clamp(0.0, 1.0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_animating && Motion.reduced(context)) {
      _snap(widget.visible);
    }
  }

  @override
  void didUpdateWidget(covariant CollapsibleBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    final duration = Motion.of(context, widget.duration);
    if (duration == Duration.zero) {
      _snap(widget.visible);
      return;
    }
    _heightFrom = _height;
    _opacityFrom = _opacity;
    _heightTo = widget.visible ? 1.0 : 0.0;
    _opacityTo = widget.visible ? 1.0 : 0.0;
    _animating = true;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed || !_animating) return;
        _animating = false;
        _heightFrom = _heightTo;
        _opacityFrom = _opacityTo;
        if (mounted) setState(() {});
      }));
    controller.duration = duration;
    unawaited(controller.forward(from: 0));
  }

  void _snap(bool visible) {
    _animating = false;
    _controller?.stop();
    final target = visible ? 1.0 : 0.0;
    _heightFrom = target;
    _heightTo = target;
    _opacityFrom = target;
    _opacityTo = target;
  }

  @override
  void dispose() {
    _animating = false;
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: !widget.visible,
    child: ExcludeSemantics(
      excluding: !widget.visible,
      child: IgnorePointer(
        ignoring: !widget.visible,
        child: AnimatedBuilder(
          animation: _animating && _controller != null
              ? _controller!
              : kAlwaysCompleteAnimation,
          child: widget.child,
          builder: (context, child) {
            final height = _height.clamp(0.0, 1.0);
            final opacity = _opacity.clamp(0.0, 1.0);
            final hidden = !widget.visible && height <= 0;
            return Offstage(
              offstage: hidden,
              child: TickerMode(
                enabled: !hidden,
                child: ClipRect(
                  clipBehavior: height >= 1 ? Clip.none : Clip.hardEdge,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    heightFactor: height >= 1 ? null : height,
                    child: Opacity(opacity: opacity, child: child),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
