import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../dock_preferences.dart';

class DockGlass extends StatefulWidget {
  const DockGlass({
    super.key,
    required this.selection,
    required this.focusOffset,
    required this.lens,
    required this.lift,
    required this.touch,
    this.leftEdge = 4.0,
    this.style = DockStyle.floating,
    this.material = DockMaterial.liquidGlass,
    this.opacity = dockDefaultLiquidGlassOpacity,
    required this.child,
  });

  static const bleed = 8.0;
  final Rect selection;
  final Offset focusOffset;
  final Rect lens;
  final double lift;
  final Offset touch;
  final double leftEdge;
  final DockStyle style;
  final DockMaterial material;
  final double opacity;
  final Widget child;

  @override
  State<DockGlass> createState() => _DockGlassState();
}

class _DockGlassState extends State<DockGlass> {
  static Future<ui.FragmentProgram>? _programCache;
  static Future<ui.FragmentProgram> _loadProgram() =>
      _programCache ??= ui.FragmentProgram.fromAsset('shaders/dock_glass.frag');
  static final _frost = ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6);
  static final _frostedBlur = ui.ImageFilter.blur(
    sigmaX: 14,
    sigmaY: 14,
    tileMode: ui.TileMode.clamp,
  );
  static final _diffusion = ui.ImageFilter.blur(sigmaX: 1.1, sigmaY: 1.1);
  static final _tilt = const EventChannel('duanju/dock_tilt')
      .receiveBroadcastStream()
      .map((value) => Offset(value[0] as double, value[1] as double));
  _GlassPass? _base;
  _GlassPass? _lens;
  bool _loading = false;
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
    _ensureShaderLoaded();
  }

  @override
  void didUpdateWidget(DockGlass oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.material != oldWidget.material) {
      if (widget.material == DockMaterial.liquidGlass) {
        _ensureShaderLoaded();
      } else if (_pointer != Offset.zero) {
        _pointer = Offset.zero;
      }
    }
  }

  void _ensureShaderLoaded() {
    if (widget.material != DockMaterial.liquidGlass ||
        _base != null ||
        _loading ||
        !ui.ImageFilter.isShaderFilterSupported) {
      return;
    }
    _loading = true;
    _load();
  }

  Future<void> _load() async {
    try {
      final program = await _loadProgram();
      if (!mounted) return;
      setState(() {
        _base = _GlassPass(program);
        _lens = _GlassPass(program);
        _loading = false;
      });
    } catch (error) {
      _loading = false;
      debugPrint('Dock refraction unavailable: $error');
    }
  }

  @override
  void dispose() {
    _base?.dispose();
    _lens?.dispose();
    super.dispose();
  }

  Widget _buildBody(
    BuildContext context, {
    required Offset tilt,
    required bool glass,
    required bool contrast,
    required ColorScheme colors,
    required bool dark,
    required bool active,
    required double opacity,
    required double lift,
    required double ratio,
  }) {
    final classic = widget.style == DockStyle.classic;
    final radius = BorderRadius.circular(999);
    final tint = dark ? const Color(0xff1c1e23) : Colors.white;
    final solidColor = dark
        ? colors.surfaceContainer
        : colors.surfaceContainerLowest;

    Widget refract({required bool lens}) => Builder(
      builder: (owner) => BackdropFilter(
        filterConfig: _Refraction(
          owner: owner,
          pass: lens ? _lens! : _base!,
          ratio: ratio,
          tilt: tilt,
          touch: lens ? widget.touch - widget.lens.topLeft : widget.touch,
          lensRect: widget.lens,
          pitch: widget.selection.width,
          focusOffset: widget.focusOffset,
          lift: lift,
          dark: dark,
          lens: lens,
          opacity: opacity,
          classic: classic,
          leftEdge: widget.leftEdge,
        ),
        child: const SizedBox.expand(),
      ),
    );

    final background = switch (widget.material) {
      DockMaterial.solid => ColoredBox(
        color: contrast ? colors.surface : solidColor.withValues(alpha: opacity),
      ),
      DockMaterial.frosted => BackdropFilter(
        enabled: active && !contrast && opacity < .995,
        filter: _frostedBlur,
        child: ColoredBox(
          color: contrast || !active
              ? colors.surface
              : tint.withValues(alpha: opacity),
        ),
      ),
      DockMaterial.liquidGlass =>
        glass
            ? refract(lens: false)
            : BackdropFilter(
                enabled: active && !contrast && opacity < .995,
                filter: _frost,
                child: ColoredBox(
                  color: contrast || !active
                      ? colors.surface
                      : tint.withValues(alpha: opacity),
                ),
              ),
    };

    final borderColor = switch ((dark, widget.material)) {
      (true, _) => Colors.white.withValues(alpha: .10),
      (false, DockMaterial.frosted) => Colors.white.withValues(alpha: .55),
      (false, _) => colors.outlineVariant.withValues(alpha: .45),
    };

    final innerContent = Stack(
      fit: StackFit.expand,
      children: [
        background,
        Positioned.fromRect(
          rect: widget.selection,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: colors.onSurface.withValues(
                alpha: contrast ? .15 : (dark ? .16 : .12) * (1 - lift),
              ),
              shape: StadiumBorder(
                side: contrast
                    ? BorderSide(color: colors.onSurface, width: 2)
                    : BorderSide.none,
              ),
            ),
          ),
        ),
        RepaintBoundary(child: widget.child),
        if (!classic && !glass)
          IgnorePointer(
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: StadiumBorder(
                  side: BorderSide(color: borderColor, width: .5),
                ),
              ),
            ),
          ),
      ],
    );

    final shell = classic
        ? DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: glass
                  ? null
                  : Border(
                      top: BorderSide(
                        color: contrast
                            ? colors.onSurface
                            : colors.outlineVariant.withValues(
                                alpha: dark ? .35 : .60,
                              ),
                        width: contrast ? 1 : .5,
                      ),
                    ),
            ),
            child: ClipRect(child: innerContent),
          )
        : DecoratedBox(
            decoration: ShapeDecoration(
              shape: const StadiumBorder(),
              shadows: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? .32 : .14),
                  blurRadius: 12,
                  blurStyle: BlurStyle.outer,
                ),
              ],
            ),
            child: ClipRRect(borderRadius: radius, child: innerContent),
          );

    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        shell,
        if (lift > .001 && active && !contrast)
          Positioned.fromRect(
            rect: widget.lens,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  shadows: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: (dark ? .42 : .23) * lift,
                      ),
                      blurStyle: BlurStyle.outer,
                      blurRadius: 3 + 8 * lift,
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: radius,
                  child: glass
                      ? refract(lens: true)
                      : DecoratedBox(
                          decoration: ShapeDecoration(
                            color: colors.primary.withValues(alpha: .09 * lift),
                            shape: StadiumBorder(
                              side: BorderSide(
                                color: Colors.white.withValues(
                                  alpha: .65 * lift,
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final contrast = MediaQuery.highContrastOf(context);
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final active = TickerMode.valuesOf(context).enabled;
    final glass =
        widget.material == DockMaterial.liquidGlass &&
        active &&
        !contrast &&
        !MediaQuery.disableAnimationsOf(context) &&
        _base != null;
    final opacity = widget.opacity.clamp(dockOpacityMin, dockOpacityMax);
    final lift = widget.material == DockMaterial.liquidGlass
        ? widget.lift.clamp(0.0, 1.0)
        : 0.0;
    final ratio = MediaQuery.devicePixelRatioOf(context);

    if (!glass) {
      return _buildBody(
        context,
        tilt: Offset.zero,
        glass: false,
        contrast: contrast,
        colors: colors,
        dark: dark,
        active: active,
        opacity: opacity,
        lift: lift,
        ratio: ratio,
      );
    }

    return MouseRegion(
      onHover: _hover,
      onExit: (_) {
        if (_pointer != Offset.zero) setState(() => _pointer = Offset.zero);
      },
      child: StreamBuilder<Offset>(
        stream: Platform.isAndroid ? _tilt : null,
        builder: (context, snapshot) => _buildBody(
          context,
          tilt: snapshot.data ?? _pointer,
          glass: true,
          contrast: contrast,
          colors: colors,
          dark: dark,
          active: active,
          opacity: opacity,
          lift: lift,
          ratio: ratio,
        ),
      ),
    );
  }
}

class _GlassPass {
  _GlassPass(ui.FragmentProgram program)
    : _shaders = [program.fragmentShader(), program.fragmentShader()];

  final List<ui.FragmentShader> _shaders;
  int _index = 0;

  ui.FragmentShader next() => _shaders[_index ^= 1];

  void dispose() {
    for (final shader in _shaders) {
      shader.dispose();
    }
  }
}

class _Refraction implements ImageFilterConfig {
  const _Refraction({
    required this.owner,
    required this.pass,
    required this.ratio,
    required this.tilt,
    required this.touch,
    required this.lensRect,
    required this.pitch,
    required this.focusOffset,
    required this.lift,
    required this.dark,
    required this.lens,
    required this.opacity,
    required this.classic,
    required this.leftEdge,
  });

  final BuildContext owner;
  final _GlassPass pass;
  final double ratio;
  final Offset tilt;
  final Rect lensRect;
  final double pitch;
  final Offset focusOffset;
  final Offset touch;
  final double lift;
  final bool dark;
  final bool lens;
  final double opacity;
  final bool classic;
  final double leftEdge;

  @override
  ui.ImageFilter? get filter => null;

  @override
  String get debugShortDescription => lens ? 'dockLens' : 'dockGlass';

  @override
  ui.ImageFilter resolve(ImageFilterContext context) {
    final box = owner.findRenderObject()! as RenderBox;
    final origin = box.localToGlobal(Offset.zero);
    final size = context.bounds.size;
    final shader = pass.next()
      ..setFloat(2, size.width)
      ..setFloat(3, size.height)
      ..setFloat(4, origin.dx)
      ..setFloat(5, origin.dy)
      ..setFloat(6, tilt.dx)
      ..setFloat(7, tilt.dy)
      ..setFloat(8, touch.dx)
      ..setFloat(9, touch.dy)
      ..setFloat(10, ratio)
      ..setFloat(11, lift)
      ..setFloat(12, dark ? 1 : 0)
      ..setFloat(13, lens ? 1 : 0)
      ..setFloat(14, lensRect.center.dx)
      ..setFloat(15, lensRect.center.dy)
      ..setFloat(16, lensRect.width / 2)
      ..setFloat(17, lensRect.height / 2)
      ..setFloat(18, focusOffset.dx)
      ..setFloat(19, focusOffset.dy)
      ..setFloat(20, pitch)
      ..setFloat(21, opacity)
      ..setFloat(22, classic && !lens ? 1 : 0)
      ..setFloat(23, leftEdge);
    final refraction = ui.ImageFilter.shader(shader);
    if (lens) return refraction;
    return ui.ImageFilter.compose(
      inner: _DockGlassState._diffusion,
      outer: refraction,
    );
  }
}
