import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

class DockGlass extends StatefulWidget {
  const DockGlass({
    super.key,
    required this.lens,
    required this.lift,
    required this.travel,
    required this.child,
  });

  static const bleed = 8.0;
  final Rect lens;
  final double lift;
  final double travel;
  final Widget child;

  @override
  State<DockGlass> createState() => _DockGlassState();
}

class _DockGlassState extends State<DockGlass> {
  static final _program = ui.FragmentProgram.fromAsset(
    'shaders/dock_glass.frag',
  );
  static final _frost = ui.ImageFilter.blur(sigmaX: 2.6, sigmaY: 2.6);
  static final _tilt = const EventChannel('duanju/dock_tilt')
      .receiveBroadcastStream()
      .map((value) => Offset(value[0] as double, value[1] as double));
  ui.FragmentShader? _shader;
  Offset _pointer = Offset.zero;

  void _hover(PointerEvent event) {
    final size = context.size!;
    final point = event.localPosition;
    final next = Offset(
      2 * point.dx / size.width - 1,
      2 * point.dy / size.height - 1,
    );
    if ((_pointer - next).distanceSquared > .0004) {
      setState(() => _pointer = next);
    }
  }

  @override
  void initState() {
    super.initState();
    if (ui.ImageFilter.isShaderFilterSupported) _load();
  }

  Future<void> _load() async {
    try {
      final program = await _program;
      if (mounted) setState(() => _shader = program.fragmentShader());
    } catch (error) {
      debugPrint('Dock refraction unavailable: $error');
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final contrast = MediaQuery.highContrastOf(context);
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final active = TickerMode.valuesOf(context).enabled;
    final shader =
        contrast || MediaQuery.disableAnimationsOf(context) || !active
        ? null
        : _shader;
    final strength = widget.lift + (1 - widget.lift) * widget.travel;
    final tint = (dark ? const Color(0xff1c1e23) : Colors.white).withValues(
      alpha: dark ? .72 : .65,
    );
    return MouseRegion(
      onHover: shader == null ? null : _hover,
      onExit: (_) {
        if (_pointer != Offset.zero) setState(() => _pointer = Offset.zero);
      },
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          shadows: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? .28 : .13),
              blurRadius: 7,
              blurStyle: BlurStyle.outer,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (shader != null)
                StreamBuilder<Offset>(
                  stream: Platform.isAndroid ? _tilt : null,
                  builder: (context, snapshot) => BackdropFilter(
                    filterConfig: _Refraction(
                      context,
                      MediaQuery.sizeOf(context),
                      shader,
                      widget.lens,
                      strength,
                      snapshot.data ?? _pointer,
                      dark,
                      tint,
                    ),
                    child: const SizedBox.expand(),
                  ),
                )
              else
                BackdropFilter(
                  enabled: active && !contrast,
                  filter: _frost,
                  child: ColoredBox(
                    color: contrast || !active ? colors.surface : tint,
                    child: CustomPaint(
                      painter: _FallbackSelection(
                        widget.lens,
                        colors,
                        contrast,
                      ),
                    ),
                  ),
                ),
              RepaintBoundary(child: widget.child),
            ],
          ),
        ),
      ),
    );
  }
}

class _Refraction implements ImageFilterConfig {
  const _Refraction(
    this.owner,
    this.viewport,
    this.shader,
    this.lens,
    this.lift,
    this.direction,
    this.dark,
    this.tint,
  );
  final bool dark;
  final Color tint;
  final Offset direction;
  final BuildContext owner;
  final Size viewport;
  final ui.FragmentShader shader;
  final Rect lens;
  final double lift;

  @override
  ui.ImageFilter? get filter => null;

  @override
  String get debugShortDescription => 'dockRefraction';

  @override
  ui.ImageFilter resolve(ImageFilterContext context) {
    final size = context.bounds.size;
    final dock = owner.findRenderObject()! as RenderBox;
    final origin = dock.localToGlobal(Offset.zero);
    shader
      ..setFloat(2, size.width)
      ..setFloat(3, size.height)
      ..setFloat(4, lens.center.dx)
      ..setFloat(5, lens.center.dy)
      ..setFloat(6, lens.width / 2)
      ..setFloat(7, lens.height / 2)
      ..setFloat(8, viewport.width)
      ..setFloat(9, viewport.height)
      ..setFloat(10, origin.dx)
      ..setFloat(11, origin.dy)
      ..setFloat(12, direction.dx)
      ..setFloat(13, direction.dy)
      ..setFloat(14, lift)
      ..setFloat(15, dark ? 1 : 0)
      ..setFloat(16, tint.r)
      ..setFloat(17, tint.g)
      ..setFloat(18, tint.b)
      ..setFloat(19, tint.a);
    return ui.ImageFilter.shader(shader);
  }
}

class _FallbackSelection extends CustomPainter {
  const _FallbackSelection(this.lens, this.colors, this.contrast);

  final Rect lens;
  final ColorScheme colors;
  final bool contrast;

  @override
  void paint(Canvas canvas, Size size) {
    final shape = RRect.fromRectAndRadius(
      lens,
      Radius.circular(lens.height / 2),
    );
    final dark = colors.brightness == Brightness.dark;
    canvas.drawRRect(
      shape,
      Paint()..color = colors.onSurface.withValues(alpha: contrast ? .15 : .07),
    );
    if (contrast) {
      canvas.drawRRect(
        shape.deflate(1),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = colors.onSurface,
      );
    } else {
      canvas.save();
      canvas.clipRRect(shape);
      canvas.drawRRect(
        shape.shift(const Offset(0, -2)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2)
          ..color = (dark ? Colors.white : Colors.black).withValues(alpha: .16),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_FallbackSelection old) =>
      lens != old.lens || colors != old.colors || contrast != old.contrast;
}
