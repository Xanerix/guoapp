import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../header_preferences.dart';

class FrostedPageHeader extends StatefulWidget {
  const FrostedPageHeader({
    super.key,
    required this.child,
    this.topInset = 0,
    this.opacity = headerDefaultOpacity,
    this.feather = 22.0,
  });

  final Widget child;
  final double topInset;
  final double opacity;
  final double feather;

  @override
  State<FrostedPageHeader> createState() => _FrostedPageHeaderState();
}

class _FrostedPageHeaderState extends State<FrostedPageHeader> {
  static Future<ui.FragmentProgram>? _programCache;
  static Future<ui.FragmentProgram> _loadProgram() => _programCache ??=
      ui.FragmentProgram.fromAsset('shaders/header_glass.frag');
  static final _fallbackBlur = ui.ImageFilter.blur(
    sigmaX: 12,
    sigmaY: 12,
    tileMode: ui.TileMode.clamp,
  );

  _HeaderPass? _pass;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _ensureShaderLoaded();
  }

  void _ensureShaderLoaded() {
    if (_pass != null ||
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
        _pass = _HeaderPass(program);
        _loading = false;
      });
    } catch (error) {
      _loading = false;
      debugPrint('Header frost shader unavailable: $error');
    }
  }

  @override
  void dispose() {
    _pass?.dispose();
    super.dispose();
  }

  Widget _buildFallbackBackground({
    required bool active,
    required Color surface,
    required double opacity,
  }) => Stack(
    fit: StackFit.expand,
    children: [
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        bottom: widget.feather,
        child: ClipRect(
          child: BackdropFilter(
            enabled: active,
            filter: _fallbackBlur,
            child: const SizedBox.expand(),
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              surface.withValues(alpha: opacity),
              surface.withValues(alpha: opacity * 0.55),
              surface.withValues(alpha: 0),
            ],
            stops: const [0, 0.58, 1],
          ),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final contrast = MediaQuery.highContrastOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = theme.scaffoldBackgroundColor;
    final dark = colors.brightness == Brightness.dark;
    final active = TickerMode.valuesOf(context).enabled;
    final opacity = widget.opacity.clamp(headerOpacityMin, headerOpacityMax);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final useShader =
        active &&
        !contrast &&
        !MediaQuery.disableAnimationsOf(context) &&
        _pass != null;

    final Widget background;
    if (contrast) {
      background = DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(bottom: BorderSide(color: colors.onSurface, width: 1)),
        ),
      );
    } else if (useShader) {
      background = Builder(
        builder: (owner) => BackdropFilter(
          filterConfig: _HeaderBlurFilter(
            owner: owner,
            pass: _pass!,
            ratio: ratio,
            topInset: widget.topInset,
            feather: widget.feather,
            opacity: opacity,
            tint: surface,
            dark: dark,
          ),
          child: const SizedBox.expand(),
        ),
      );
    } else {
      background = _buildFallbackBackground(
        active: active,
        surface: surface,
        opacity: opacity,
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          bottom: contrast ? 0 : -widget.feather,
          child: IgnorePointer(child: ClipRect(child: background)),
        ),
        Padding(
          padding: EdgeInsets.only(top: widget.topInset),
          child: widget.child,
        ),
      ],
    );
  }
}

class _HeaderPass {
  _HeaderPass(ui.FragmentProgram program)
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

class _HeaderBlurFilter implements ImageFilterConfig {
  const _HeaderBlurFilter({
    required this.owner,
    required this.pass,
    required this.ratio,
    required this.topInset,
    required this.feather,
    required this.opacity,
    required this.tint,
    required this.dark,
  });

  final BuildContext owner;
  final _HeaderPass pass;
  final double ratio;
  final double topInset;
  final double feather;
  final double opacity;
  final Color tint;
  final bool dark;

  @override
  ui.ImageFilter? get filter => null;

  @override
  String get debugShortDescription => 'headerGlass';

  @override
  ui.ImageFilter resolve(ImageFilterContext context) {
    final renderObject = owner.findRenderObject();
    final origin = renderObject is RenderBox && renderObject.attached
        ? renderObject.localToGlobal(Offset.zero)
        : Offset.zero;
    final size = context.bounds.size;
    final shader = pass.next()
      ..setFloat(2, size.width)
      ..setFloat(3, size.height)
      ..setFloat(4, origin.dx)
      ..setFloat(5, origin.dy)
      ..setFloat(6, ratio)
      ..setFloat(7, topInset)
      ..setFloat(8, feather)
      ..setFloat(9, opacity)
      ..setFloat(10, tint.r)
      ..setFloat(11, tint.g)
      ..setFloat(12, tint.b)
      ..setFloat(13, dark ? 1 : 0);
    return ui.ImageFilter.shader(shader);
  }
}
