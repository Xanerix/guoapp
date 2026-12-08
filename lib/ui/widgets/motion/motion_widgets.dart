import 'package:flutter/material.dart';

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

/// Cross-fades between children keyed by identity. Outgoing children are
/// excluded from focus, pointer input and semantics.
class FadeSwitcher extends StatelessWidget {
  const FadeSwitcher({
    super.key,
    required this.child,
    this.duration = Motion.medium,
    this.scale = false,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final Duration duration;
  final bool scale;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.of(context, duration),
    switchInCurve: Motion.enter,
    switchOutCurve: Motion.exit,
    layoutBuilder: (current, previous) =>
        _switcherLayout(current, previous, alignment),
    transitionBuilder: (child, animation) {
      final fade = FadeTransition(opacity: animation, child: child);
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

class EnterOnce extends StatefulWidget {
  const EnterOnce({
    super.key,
    required this.id,
    required this.played,
    required this.child,
    this.index = 0,
  });

  static const maxStagger = 8;

  final Object id;
  final Set<Object> played;
  final int index;
  final Widget child;

  @override
  State<EnterOnce> createState() => _EnterOnceState();
}

class _EnterOnceState extends State<EnterOnce>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curve;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null || widget.played.contains(widget.id)) return;
    widget.played.add(widget.id);
    if (widget.index >= EnterOnce.maxStagger) return;
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) return;
    final step = widget.index.clamp(0, EnterOnce.maxStagger);
    final delay = Duration(milliseconds: 30 * step);
    final total = duration + delay;
    final controller = AnimationController(vsync: this, duration: total);
    _controller = controller;
    _curve = CurvedAnimation(
      parent: controller,
      curve: Interval(
        delay.inMicroseconds / total.inMicroseconds,
        1,
        curve: Motion.enter,
      ),
    );
    controller.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      _curve?.dispose();
      _curve = null;
      _controller?.dispose();
      _controller = null;
      if (mounted) setState(() {});
    });
    controller.forward();
  }

  @override
  void dispose() {
    _curve?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = _curve;
    if (curve == null) return widget.child;
    return FadeTransition(
      opacity: curve,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).animate(curve),
        child: widget.child,
      ),
    );
  }
}
