import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../theme/motion.dart';

/// Fades [child] in when non-null and fades the last shown child out when it
/// becomes null. Hidden content ignores pointer and focus.
class FadePresence extends StatefulWidget {
  const FadePresence({
    super.key,
    required this.child,
    this.duration = Motion.short,
    this.scaleFrom = 1,
    this.alignment = Alignment.center,
    this.slideFrom = Offset.zero,
  });

  final Widget? child;
  final Duration duration;
  final double scaleFrom;
  final Alignment alignment;
  final Offset slideFrom;

  @override
  State<FadePresence> createState() => _FadePresenceState();
}

class _FadePresenceState extends State<FadePresence>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curve;
  Widget? _last;

  AnimationController _ensureController() {
    final existing = _controller;
    if (existing != null) return existing;
    final controller = _controller = AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.dismissed || widget.child != null) return;
        if (SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks) {
          _last = null;
        } else if (mounted) {
          setState(() => _last = null);
        }
      });
    _curve = CurvedAnimation(
      parent: controller,
      curve: Motion.enter,
      reverseCurve: Motion.exit,
    );
    return controller;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(FadePresence oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (widget.child == null && _controller == null) return;
    final d = Motion.of(context, widget.duration);
    final controller = _ensureController()
      ..duration = d
      ..reverseDuration = d;
    if (widget.child != null) {
      _last = widget.child;
      if (controller.status != AnimationStatus.completed &&
          controller.status != AnimationStatus.forward) {
        controller.forward();
      }
    } else if (controller.status == AnimationStatus.completed ||
        controller.status == AnimationStatus.forward) {
      controller.reverse();
    }
  }

  @override
  void dispose() {
    _curve?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final last = _last;
    final curve = _curve;
    if (last == null || curve == null) return const SizedBox.shrink();
    final visible = widget.child != null;
    Widget body = FadeTransition(opacity: curve, child: last);
    if (widget.scaleFrom != 1) {
      body = ScaleTransition(
        scale: Tween(begin: widget.scaleFrom, end: 1.0).animate(curve),
        alignment: widget.alignment,
        child: body,
      );
    }
    if (widget.slideFrom != Offset.zero) {
      body = SlideTransition(
        position: Tween(
          begin: widget.slideFrom,
          end: Offset.zero,
        ).animate(curve),
        child: body,
      );
    }
    return IgnorePointer(
      ignoring: !visible,
      child: ExcludeFocus(
        excluding: !visible,
        child: ExcludeSemantics(excluding: !visible, child: body),
      ),
    );
  }
}
