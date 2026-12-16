import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../dock_preferences.dart';
import '../theme/motion.dart';
import 'dock_glass.dart';
import 'dock_motion.dart';
import 'page_transition.dart';

class NavigationDock extends StatefulWidget {
  const NavigationDock({
    super.key,
    this.translation,
    this.preferences = const DockPreferences(),
    this.bottomInset = 0,
    this.preview = false,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  static double _barHeight(BuildContext context) =>
      62.0 + (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(0.0, 3.6);
  static const _bottomGap = 10.0;
  static const _floatingItemWidth = 74.0;
  static const _floatingSideGap = 24.0;
  static const _classicMaxItemWidth = 82.0;
  static const _classicMinSideGap = 20.0;

  static double extentOf(
    BuildContext context, {
    DockStyle style = DockStyle.floating,
  }) =>
      DockGlass.bleed +
      _barHeight(context) +
      (style == DockStyle.floating ? _bottomGap : 0.0);

  final Animation<double>? translation;
  final DockPreferences preferences;
  final double bottomInset;
  final bool preview;
  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<NavigationDock> createState() => _NavigationDockState();
}

class _NavigationDockState extends State<NavigationDock>
    with SingleTickerProviderStateMixin {
  static const _inset = 4.0;
  bool get _isLiquid => widget.preferences.material == DockMaterial.liquidGlass;
  late final _motion = DockMotion(this, widget.selectedIndex, liquid: _isLiquid)
    ..addListener(_syncHighlight);
  late int _highlighted = widget.selectedIndex;
  int? _pointer;
  Offset _downAt = Offset.zero;
  Offset _touch = Offset.zero;
  int? _preview;
  bool _dragging = false;
  VelocityTracker? _velocity;
  bool _reduced = false;

  void _syncHighlight() {
    final nearest = _motion.position.round().clamp(
      0,
      widget.destinations.length - 1,
    );
    if (!_dragging && nearest != (_preview ?? widget.selectedIndex)) return;
    if (_highlighted != nearest) setState(() => _highlighted = nearest);
  }

  void _jump(int index) {
    _highlighted = index;
    _motion.jump(index);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    _reduced =
        !active ||
        Motion.reduced(context) ||
        MediaQuery.highContrastOf(context);
    if (!active) _clearTouch();
    if (_reduced) _jump(_preview ?? widget.selectedIndex);
  }

  @override
  void didUpdateWidget(NavigationDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.preferences.material != oldWidget.preferences.material) {
      _motion.setLiquid(_isLiquid);
    }
    if (widget.destinations.length != oldWidget.destinations.length) {
      _clearTouch();
      _jump(widget.selectedIndex);
    } else if (_pointer == null &&
        widget.selectedIndex != oldWidget.selectedIndex) {
      _moveLens(widget.selectedIndex.toDouble());
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  void _clearTouch() {
    _pointer = null;
    _preview = null;
    _velocity = null;
    _dragging = false;
  }

  double _index(double dx, double pitch, double leftEdge) {
    final raw = (dx - leftEdge) / pitch - .5;
    final edge = raw.clamp(0.0, widget.destinations.length - 1.0);
    if (!_isLiquid) return edge;
    final over = raw - edge;
    return edge + over / (1 + over.abs() * 8);
  }

  void _moveLens(double index, {double? releaseSpeed}) {
    if (_reduced) {
      _jump(index.round());
    } else {
      _motion.move(index, held: _pointer != null, releaseSpeed: releaseSpeed);
    }
  }

  void _down(PointerDownEvent event, double pitch, double leftEdge) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _downAt = _touch = event.localPosition;
    _velocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, _touch);
    setState(() => _preview = _index(_touch.dx, pitch, leftEdge).round());
    _moveLens(_preview!.toDouble());
  }

  void _move(PointerMoveEvent event, double pitch, double leftEdge) {
    if (event.pointer != _pointer) return;
    _touch = event.localPosition;
    _velocity!.addPosition(event.timeStamp, _touch);
    if (!_dragging && (_touch.dx - _downAt.dx).abs() < 4) return;
    _dragging = true;
    final next = _index(_touch.dx, pitch, leftEdge);
    if (next.round() != _preview && event.kind == PointerDeviceKind.touch) {
      HapticFeedback.selectionClick();
    }
    setState(() => _preview = next.round());
    _moveLens(next);
  }

  void _release(PointerEvent event, double pitch, double leftEdge) {
    if (event.pointer != _pointer) return;
    final point = event.localPosition;
    final cancel =
        event is PointerCancelEvent || point.dy > 110 || point.dy < -48;
    double? speed;
    if (_dragging && !cancel) {
      _velocity!.addPosition(event.timeStamp, point);
      speed = _velocity!.getVelocity().pixelsPerSecond.dx;
    }
    final travel = speed != null && speed.abs() > 650
        ? (speed * .06).clamp(-pitch, pitch)
        : 0.0;
    final target = cancel
        ? widget.selectedIndex
        : _index(point.dx + travel, pitch, leftEdge).round();
    setState(_clearTouch);
    _moveLens(
      target.toDouble(),
      releaseSpeed: speed == null ? null : speed / pitch,
    );
    if (!cancel) widget.onSelected(target);
  }

  Widget _glass(
    double width,
    double pitch,
    double barHeight,
    double leftEdge,
    Widget buttons,
  ) {
    final classic = widget.preferences.style == DockStyle.classic;
    final liquid = _isLiquid;
    final lift = liquid ? _motion.lift.clamp(0.0, 1.05) : 0.0;
    final stretch = liquid ? _motion.stretch.clamp(-.05, .22) : 0.0;
    final drag = (_touch.dx - _downAt.dx) / width;
    final pull = (classic || !liquid)
        ? 0.0
        : (drag * 8).clamp(-2.5, 2.5) * lift;
    final center = leftEdge + (_motion.position + .5) * pitch;
    final rest = Rect.fromCenter(
      center: Offset(center, barHeight / 2),
      width: pitch,
      height: barHeight - 2 * _inset,
    );
    final Rect lens;
    if (liquid) {
      final lensWidth = (pitch * (1 + stretch) + 12 * lift).clamp(1.0, width);
      final half = lensWidth / 2;
      lens = Rect.fromCenter(
        center: Offset(
          center.clamp(half - 2 - pull, width - half + 2 - pull),
          barHeight / 2 - lift,
        ),
        width: lensWidth,
        height: rest.height + 16 * lift - 23 * stretch,
      );
    } else {
      lens = rest;
    }
    return Transform.translate(
      offset: Offset(pull, 0),
      child: DockGlass(
        selection: rest,
        lens: lens,
        focusOffset:
            lens.center -
            Offset(
              leftEdge + (_motion.position.round() + .5) * pitch,
              barHeight / 2,
            ),
        lift: lift,
        touch: _touch - Offset(pull, 0),
        leftEdge: leftEdge,
        style: widget.preferences.style,
        material: widget.preferences.material,
        opacity: widget.preferences.opacity,
        child: buttons,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.destinations.length;
    assert(count >= 2);
    final classic = widget.preferences.style == DockStyle.classic;
    final padding = widget.preview
        ? EdgeInsets.zero
        : MediaQuery.paddingOf(context);
    final barHeight = NavigationDock._barHeight(context);
    final extraBottom = classic && !widget.preview ? widget.bottomInset : 0.0;
    final dockHeight = barHeight + extraBottom;
    final watchTranslation =
        widget.preferences.material == DockMaterial.liquidGlass &&
        widget.translation != null;

    final dockBox = RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final double leftEdge;
          final double rightEdge;
          final double pitch;
          if (classic) {
            final minLeft = NavigationDock._classicMinSideGap + padding.left;
            final minRight = NavigationDock._classicMinSideGap + padding.right;
            final available = math.max(0.0, width - minLeft - minRight);
            pitch = math.min(
              NavigationDock._classicMaxItemWidth,
              available / count,
            );
            final groupWidth = pitch * count;
            leftEdge = minLeft + (available - groupWidth) / 2;
            rightEdge = width - leftEdge - groupWidth;
          } else {
            leftEdge = _inset;
            rightEdge = _inset;
            pitch = (width - leftEdge - rightEdge) / count;
          }
          if (pitch < 12) return const SizedBox.shrink();
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) {
              final point = event.localPosition;
              if (classic &&
                  (point.dx < leftEdge ||
                      point.dx >= width - rightEdge ||
                      point.dy >= barHeight)) {
                return;
              }
              _down(event, pitch, leftEdge);
            },
            onPointerMove: (event) => _move(event, pitch, leftEdge),
            onPointerUp: (event) => _release(event, pitch, leftEdge),
            onPointerCancel: (event) => _release(event, pitch, leftEdge),
            child: AnimatedBuilder(
              animation: watchTranslation
                  ? Listenable.merge([_motion, widget.translation])
                  : _motion,
              builder: (context, child) =>
                  _glass(width, pitch, barHeight, leftEdge, child!),
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  height: barHeight,
                  child: Padding(
                    padding: EdgeInsets.only(left: leftEdge, right: rightEdge),
                    child: Row(
                      children: [
                        for (final (index, item) in widget.destinations.indexed)
                          Expanded(
                            child: _DockButton(
                              key: item.key,
                              item: item,
                              active: _highlighted == index,
                              selected: widget.selectedIndex == index,
                              onTap: () => widget.onSelected(index),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: classic
          ? Padding(
              padding: const EdgeInsets.only(top: DockGlass.bleed),
              child: SizedBox(
                width: double.infinity,
                height: dockHeight,
                child: dockBox,
              ),
            )
          : Padding(
              padding: EdgeInsets.fromLTRB(
                NavigationDock._floatingSideGap + padding.left,
                DockGlass.bleed,
                NavigationDock._floatingSideGap + padding.right,
                widget.preview
                    ? NavigationDock._bottomGap
                    : NavigationDock._bottomGap + padding.bottom,
              ),
              child: Center(
                heightFactor: 1,
                child: SizedBox(
                  width: count * NavigationDock._floatingItemWidth + 2 * _inset,
                  height: barHeight,
                  child: dockBox,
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
    required this.onTap,
  });
  final NavigationDestination item;
  final bool active;
  final bool selected;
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
    final color = widget.active
        ? Color.lerp(colors.onSurface, colors.primary, .64)!
        : Color.lerp(colors.onSurface, colors.onSurfaceVariant, .46)!;
    final duration = Motion.of(context, Motion.short);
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
          duration: duration,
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
    );
  }
}
