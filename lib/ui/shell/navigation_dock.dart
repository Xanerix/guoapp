import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/motion.dart';
import 'dock_glass.dart';
import 'page_transition.dart';

class NavigationDock extends StatefulWidget {
  const NavigationDock({
    super.key,
    this.backgroundKey,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  static double _barHeight(BuildContext context) =>
      68.0 + (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(0.0, 3.6);
  static const _bottomGap = 10.0;
  static double extentOf(BuildContext context) =>
      DockGlass.bleed + _barHeight(context) + _bottomGap;

  final GlobalKey? backgroundKey;
  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<NavigationDock> createState() => _NavigationDockState();
}

class _NavigationDockState extends State<NavigationDock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _lift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 200),
  )..addStatusListener(_onLiftStatus);
  static const _inset = 6.0;
  final _dockKey = GlobalKey();
  ui.Image? _page;
  int? _pointer;
  double? _position;
  double _origin = 0;
  bool _dragging = false;
  VelocityTracker? _velocity;

  void _onLiftStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _pointer == null) {
      _page?.dispose();
      _page = null;
    }
  }

  @override
  void didUpdateWidget(NavigationDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.destinations.length != oldWidget.destinations.length) {
      _reset();
    }
  }

  @override
  void dispose() {
    _lift.dispose();
    _page?.dispose();
    super.dispose();
  }

  void _reset() {
    _pointer = null;
    _position = null;
    _velocity = null;
    _dragging = false;
    if (_lift.isDismissed) {
      _page?.dispose();
      _page = null;
    } else {
      _lift.reverse();
    }
  }

  double _index(double dx, double width) =>
      ((dx - _inset) / (width - 2 * _inset / widget.destinations.length) - .5)
          .clamp(0.0, widget.destinations.length - 1.0);

  void _down(PointerDownEvent event, double width) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _origin = event.localPosition.dx;
    _velocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.localPosition);
    setState(() => _position = _index(_origin, width).roundToDouble());
    if (!Motion.reduced(context)) {
      _page?.dispose();
      _page = null;
      final dock = _dockKey.currentContext?.findRenderObject();
      if (dock is RenderBox && !MediaQuery.highContrastOf(context)) {
        _page = DockBackground.sample(widget.backgroundKey, dock);
      }
      _lift.forward();
    }
  }

  void _move(PointerMoveEvent event, double width) {
    if (event.pointer != _pointer) return;
    _velocity!.addPosition(event.timeStamp, event.localPosition);
    final x = event.localPosition.dx;
    if (!_dragging && (x - _origin).abs() < 4) return;
    final next = _index(x, width);
    if (next.round() != _position!.round() &&
        event.kind == PointerDeviceKind.touch) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _dragging = true;
      _position = next;
    });
  }

  void _up(PointerUpEvent event, double width) {
    if (event.pointer != _pointer) return;
    _velocity!.addPosition(event.timeStamp, event.localPosition);
    final velocity = _velocity!.getVelocity().pixelsPerSecond.dx;
    final travel = _dragging && velocity.abs() > 650
        ? (velocity * .06).clamp(-width, width)
        : 0.0;
    final target = _index(event.localPosition.dx + travel, width).round();
    final cancel = event.localPosition.dy > 110 || event.localPosition.dy < -48;
    setState(_reset);
    if (!cancel) widget.onSelected(target);
  }

  Widget _glass(double width, double barHeight, double index, double lift) {
    final count = widget.destinations.length;
    final span = width * count;
    final pitch = (span - 2 * _inset) / count;
    final center = _inset + (index + .5) * pitch;
    final fraction = index - index.floor();
    final stretch = 4 * fraction * (1 - fraction) * lift;
    final extent = pitch + 4 * lift + 8 * stretch;
    final height = barHeight - 2 * _inset + 4 * lift - 2 * stretch;
    return DockGlass(
      key: const ValueKey('navigation-dock'),
      lens: Rect.fromCenter(
        center: Offset(center, barHeight / 2),
        width: extent,
        height: height,
      ),
      lift: lift.clamp(0.0, 1.0),
      backdrop: _page,
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.destinations.length;
    assert(count >= 2);
    final reduced = Motion.reduced(context);
    final current = _position ?? widget.selectedIndex.toDouble();
    final padding = MediaQuery.paddingOf(context);
    final side = MediaQuery.sizeOf(context).width < 600 ? 26.0 : 42.0;
    final barHeight = NavigationDock._barHeight(context);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          side + padding.left,
          DockGlass.bleed,
          side + padding.right,
          NavigationDock._bottomGap + padding.bottom,
        ),
        child: Center(
          heightFactor: 1,
          child: SizedBox(
            width: 480,
            height: barHeight,
            child: RepaintBoundary(
              key: _dockKey,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth / count;
                  if (width < 12) return const SizedBox.shrink();
                  return Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (event) => _down(event, width),
                    onPointerMove: (event) => _move(event, width),
                    onPointerUp: (event) => _up(event, width),
                    onPointerCancel: (event) {
                      if (event.pointer == _pointer) setState(_reset);
                    },
                    child: Stack(
                      clipBehavior: Clip.none,
                      fit: StackFit.expand,
                      children: [
                        TweenAnimationBuilder<double>(
                          tween: Tween(end: current),
                          duration: _dragging
                              ? Duration.zero
                              : Motion.of(context, Motion.long),
                          curve: PageMotion.nonlinearCurve,
                          builder: (context, index, _) => AnimatedBuilder(
                            animation: _lift,
                            builder: (context, _) => _glass(
                              width,
                              barHeight,
                              index,
                              reduced
                                  ? 0
                                  : Curves.easeInOut.transform(_lift.value),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: _inset,
                          ),
                          child: Row(
                            children: [
                              for (final (index, item)
                                  in widget.destinations.indexed)
                                Expanded(
                                  child: _DockButton(
                                    key: item.key,
                                    item: item,
                                    active: current.round() == index,
                                    selected: widget.selectedIndex == index,
                                    lifted:
                                        !reduced &&
                                        _pointer != null &&
                                        current.round() == index,
                                    onTap: () => widget.onSelected(index),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DockButton extends StatefulWidget {
  const _DockButton({
    super.key,
    required this.item,
    required this.active,
    required this.selected,
    required this.lifted,
    required this.onTap,
  });
  final NavigationDestination item;
  final bool active;
  final bool selected;
  final bool lifted;
  final VoidCallback onTap;

  @override
  State<_DockButton> createState() => _DockButtonState();
}

class _DockButtonState extends State<_DockButton> {
  bool _highlight = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final item = widget.item;
    final color = widget.active ? colors.primary : colors.onSurfaceVariant;
    final duration = Motion.of(context, Motion.long);
    return Semantics(
      button: true,
      selected: widget.selected,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (value) => setState(() => _highlight = value),
        onShowHoverHighlight: (value) => setState(() => _hover = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: AnimatedContainer(
          duration: Motion.of(context, Motion.short),
          margin: const EdgeInsets.all(4),
          decoration: ShapeDecoration(
            color: _hover && !widget.active
                ? colors.onSurface.withValues(alpha: .06)
                : Colors.transparent,
            shape: StadiumBorder(
              side: _highlight
                  ? BorderSide(color: colors.primary, width: 2)
                  : BorderSide.none,
            ),
          ),
          child: AnimatedScale(
            scale: widget.lifted ? 1.055 : 1,
            duration: Motion.of(context, Motion.short),
            curve: Curves.easeOutCubic,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 2,
              children: [
                TweenAnimationBuilder<Color?>(
                  duration: duration,
                  tween: ColorTween(end: color),
                  builder: (context, value, child) => IconTheme(
                    data: IconThemeData(color: value, size: 24),
                    child: child!,
                  ),
                  child: widget.active
                      ? item.selectedIcon ?? item.icon
                      : item.icon,
                ),
                Flexible(
                  child: AnimatedDefaultTextStyle(
                    duration: duration,
                    curve: PageMotion.nonlinearCurve,
                    style: Theme.of(context).textTheme.labelSmall!.copyWith(
                      color: color,
                      fontWeight: widget.active
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
