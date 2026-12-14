import 'package:flutter/material.dart';

import '../../page_animation.dart';

// Adapted from LimbusCalc's lib/shell/page_transition.dart (GPL-3.0).

abstract final class PageMotion {
  static const Duration entranceDuration = Duration(milliseconds: 220);
  static const Curve entranceCurve = Curves.easeOutCubic;

  static const double entranceDistance = 24;

  static const Duration nonlinearDuration = Duration(milliseconds: 320);
  static const Curve nonlinearCurve = Curves.easeInOutCubic;

  static const Duration railIndicatorDuration = Duration(milliseconds: 380);
  static const Curve railIndicatorCurve = Curves.easeInOutCubic;

  static Duration durationFor(PageAnimation mode) =>
      mode == PageAnimation.nonlinear ? nonlinearDuration : entranceDuration;
}

class PageAnimationScope extends InheritedWidget {
  const PageAnimationScope({
    super.key,
    required this.animation,
    required super.child,
  });

  final PageAnimation animation;

  static PageAnimation of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PageAnimationScope>()
          ?.animation ??
      PageAnimation.defaultMode;

  @override
  bool updateShouldNotify(PageAnimationScope oldWidget) =>
      oldWidget.animation != animation;
}

class _Motion {
  const _Motion(this.index, this.from, this.to);

  final int index;
  final double from;
  final double to;

  double at(double t) => from + (to - from) * t;
}

class AnimatedPageStack extends StatefulWidget {
  const AnimatedPageStack({
    super.key,
    required this.index,
    required this.animation,
    required this.children,
    this.keepAlive = true,
    this.fullWidthSlide = false,
    this.fadeLeadingEdge = false,
  });

  final int index;
  final PageAnimation animation;
  final List<Widget> children;

  final bool keepAlive;
  final bool fullWidthSlide;
  final bool fadeLeadingEdge;

  @override
  State<AnimatedPageStack> createState() => _AnimatedPageStackState();
}

class _AnimatedPageStackState extends State<AnimatedPageStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: PageMotion.durationFor(widget.animation),
    value: 1,
  )..addStatusListener(_onStatus);

  double _direction = 1;

  _Motion? _incoming;
  _Motion? _outgoing;

  Curve get _slideCurve => widget.animation == PageAnimation.nonlinear
      ? PageMotion.nonlinearCurve
      : PageMotion.entranceCurve;

  double get _t => _slideCurve.transform(_controller.value);

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _outgoing != null) {
      setState(() => _outgoing = null);
    }
  }

  @override
  void didUpdateWidget(AnimatedPageStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation ||
        oldWidget.fullWidthSlide != widget.fullWidthSlide) {
      _incoming = _outgoing = null;
      _controller.value = 1;
    }
    if (oldWidget.index == widget.index) return;
    final next = widget.index;
    _direction = next > oldWidget.index ? 1 : -1;

    switch (widget.animation) {
      case PageAnimation.none:
        _incoming = _outgoing = null;
        _controller.value = 1;
        return;
      case PageAnimation.fadeSlide when widget.fullWidthSlide:
        _retargetSlide(oldWidget.index, next);
        _controller.duration = PageMotion.entranceDuration;
      case PageAnimation.fadeSlide || PageAnimation.fade:
        _incoming = _outgoing = null;
        _controller.duration = widget.keepAlive
            ? PageMotion.entranceDuration
            : const Duration(milliseconds: 200);
      case PageAnimation.nonlinear:
        _retargetSlide(oldWidget.index, next);
        _controller.duration = PageMotion.nonlinearDuration;
    }
    _controller.forward(from: 0);
  }

  void _retargetSlide(int previous, int next) {
    final visible = <int, double>{};
    if (_controller.isAnimating && _incoming != null) {
      visible[_incoming!.index] = _incoming!.at(_t);
      if (_outgoing case final out?) visible[out.index] = out.at(_t);
    } else {
      visible[previous] = 0;
    }
    int? leaving;
    for (final MapEntry(key: i, value: x) in visible.entries) {
      if (i == next) continue;
      if (leaving == null || x.abs() < visible[leaving]!.abs()) leaving = i;
    }
    final direction = leaving == null || next > leaving ? 1.0 : -1.0;
    _incoming = _Motion(next, visible[next] ?? direction, 0);
    _outgoing = leaving == null
        ? null
        : _Motion(leaving, visible[leaving]!, -direction);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (final (i, child) in widget.children.indexed)
            _PageSlot(
              active: i == widget.index,
              visible: i == widget.index || i == _outgoing?.index,
              child: _SlotTransition(
                animation: _controller,
                slideCurve: _slideCurve,
                motion: switch (i) {
                  _ when _incoming?.index == i => _incoming,
                  _ when _outgoing?.index == i => _outgoing,
                  _ => null,
                },
                entering: i == widget.index && _incoming == null,
                mode: widget.animation,
                direction: _direction,
                distance: widget.keepAlive ? PageMotion.entranceDistance : 12,
                child:
                    widget.keepAlive ||
                        i == widget.index ||
                        i == _outgoing?.index
                    ? child
                    : const SizedBox.shrink(),
              ),
            ),
          if (widget.fadeLeadingEdge && _outgoing != null)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 32,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        Theme.of(context).scaffoldBackgroundColor,
                        Theme.of(context).scaffoldBackgroundColor.withAlpha(0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PageSlot extends StatelessWidget {
  const _PageSlot({
    required this.active,
    required this.visible,
    required this.child,
  });

  final bool active;
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Offstage(
      offstage: !visible,
      child: TickerMode(
        enabled: active,
        child: ExcludeFocus(
          excluding: !active,
          child: ExcludeSemantics(
            excluding: !active,
            child: IgnorePointer(ignoring: !active, child: child),
          ),
        ),
      ),
    );
  }
}

class _SlotTransition extends AnimatedWidget {
  const _SlotTransition({
    required Animation<double> animation,
    required this.motion,
    required this.slideCurve,
    required this.entering,
    required this.mode,
    required this.direction,
    required this.distance,
    required this.child,
  }) : super(listenable: animation);

  final _Motion? motion;
  final Curve slideCurve;

  final bool entering;
  final PageAnimation mode;
  final double direction;
  final double distance;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final value = (listenable as Animation<double>).value;
    var opacity = 1.0;
    var dx = 0.0;
    var fraction = 0.0;
    if (motion case final m?) {
      fraction = m.at(slideCurve.transform(value));
    } else if (entering && mode != PageAnimation.none) {
      final t = PageMotion.entranceCurve.transform(value);
      opacity = t;
      if (mode == PageAnimation.fadeSlide) {
        dx = (1 - t) * distance * direction;
      }
    }
    return Opacity(
      opacity: opacity,
      child: Transform.translate(
        offset: Offset(dx, 0),
        child: FractionalTranslation(
          translation: Offset(fraction, 0),
          child: child,
        ),
      ),
    );
  }
}
