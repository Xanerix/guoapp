import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../theme/app_theme.dart';

class DockBackground extends RepaintBoundary {
  const DockBackground({super.key, required super.child});

  @override
  RenderRepaintBoundary createRenderObject(BuildContext context) =>
      _BackgroundBoundary();

  static ui.Image? sample(GlobalKey? key, RenderBox dock) {
    final page = key?.currentContext?.findRenderObject();
    if (page is! _BackgroundBoundary || !page.attached || !page.hasSize) {
      return null;
    }
    final origin = page.globalToLocal(dock.localToGlobal(Offset.zero));
    return page.sample((origin & dock.size).inflate(DockGlass.bleed));
  }
}

class _BackgroundBoundary extends RenderRepaintBoundary {
  ui.Image? sample(Rect bounds) {
    final source = layer;
    if (source is! OffsetLayer || !(Offset.zero & size).overlaps(bounds)) {
      return null;
    }
    final origin = bounds.topLeft + source.offset;
    final builder = ui.SceneBuilder()
      ..pushImageFilter(ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8))
      ..pushOffset(-origin.dx, -origin.dy);
    final scene = source.buildScene(builder);
    try {
      return scene.toImageSync(bounds.width.ceil(), bounds.height.ceil());
    } finally {
      scene.dispose();
    }
  }
}

class DockGlass extends StatefulWidget {
  const DockGlass({
    super.key,
    required this.lens,
    required this.lift,
    required this.backdrop,
  });

  static const bleed = 10.0;
  final Rect lens;
  final double lift;
  final ui.Image? backdrop;

  @override
  State<DockGlass> createState() => _DockGlassState();
}

class _DockGlassState extends State<DockGlass> {
  static final _program = ui.FragmentProgram.fromAsset(
    'shaders/dock_glass.frag',
  );
  ui.FragmentShader? _shader;
  final _transparent = _emptyTexture();

  static ui.Image _emptyTexture() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(1, 1);
    picture.dispose();
    return image;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final program = await _program;
      if (mounted) setState(() => _shader = program.fragmentShader());
    } catch (error) {
      debugPrint('Dock glass lighting unavailable: $error');
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _transparent.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final lens = widget.lens.shift(
      const Offset(DockGlass.bleed, DockGlass.bleed),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -DockGlass.bleed,
          right: -DockGlass.bleed,
          top: -DockGlass.bleed,
          bottom: -DockGlass.bleed,
          child: CustomPaint(
            painter: _DockShadow(dark),
            child: ClipRRect(
              clipper: const _GlassClip(),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                enabled: !highContrast && widget.lift > 0,
                child: CustomPaint(
                  painter: _MaterialPainter(
                    shader: highContrast ? null : _shader,
                    texture: widget.backdrop ?? _transparent,
                    bar: colors.navBar,
                    thumb: colors.accentOn(
                      colors.navBar,
                      dark: .22,
                      light: .12,
                    ),
                    lens: lens,
                    lift: widget.lift,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

RRect _capsule(Rect rect) =>
    RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));

RRect _bar(Size size) =>
    _capsule((Offset.zero & size).deflate(DockGlass.bleed));

class _GlassClip extends CustomClipper<RRect> {
  const _GlassClip();

  @override
  RRect getClip(Size size) => _bar(size);

  @override
  bool shouldReclip(_GlassClip old) => false;
}

class _DockShadow extends CustomPainter {
  const _DockShadow(this.dark);
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black.withValues(alpha: dark ? .22 : .10)
      ..maskFilter = const MaskFilter.blur(BlurStyle.outer, 5);
    canvas.drawRRect(_bar(size), paint);
  }

  @override
  bool shouldRepaint(_DockShadow old) => old.dark != dark;
}

class _MaterialPainter extends CustomPainter {
  const _MaterialPainter({
    required this.shader,
    required this.texture,
    required this.bar,
    required this.thumb,
    required this.lens,
    required this.lift,
  });

  final ui.FragmentShader? shader;
  final ui.Image texture;
  final Color bar;
  final Color thumb;
  final Rect lens;
  final double lift;

  @override
  void paint(Canvas canvas, Size size) {
    final effect = shader;
    if (effect == null || lift == 0) {
      canvas.drawColor(bar, BlendMode.srcOver);
      canvas.drawRRect(_capsule(lens), Paint()..color = thumb);
      return;
    }
    effect
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, DockGlass.bleed)
      ..setFloat(3, lens.center.dx)
      ..setFloat(4, lens.center.dy)
      ..setFloat(5, lens.width / 2)
      ..setFloat(6, lens.height / 2)
      ..setFloat(7, lift)
      ..setFloat(8, bar.r)
      ..setFloat(9, bar.g)
      ..setFloat(10, bar.b)
      ..setFloat(11, thumb.r)
      ..setFloat(12, thumb.g)
      ..setFloat(13, thumb.b)
      ..setImageSampler(0, texture, filterQuality: ui.FilterQuality.low);
    canvas.drawRect(Offset.zero & size, Paint()..shader = effect);
  }

  @override
  bool shouldRepaint(_MaterialPainter old) =>
      shader != old.shader ||
      texture != old.texture ||
      bar != old.bar ||
      thumb != old.thumb ||
      lens != old.lens ||
      lift != old.lift;
}
