import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../models.dart';
import '../app_scope.dart';
import '../widgets/cover_image.dart';

const _boxWidth = 640.0;
const _boxHeight = 460.0;
const _width = 320;
const _height = 230;
const _sigma = 36.0;
const _opacity = .45;
const _sampleWidth = 32;

class PosterGlow extends StatefulWidget {
  const PosterGlow({super.key, required this.drama, required this.background});
  final Drama drama;
  final Color background;

  @override
  State<PosterGlow> createState() => _PosterGlowState();
}

const _glowCacheLimit = 8;
final _glowPixelCache = <String, Uint8List>{};

Uint8List? _cachedGlowPixels(String key) {
  final cached = _glowPixelCache.remove(key);
  if (cached != null) _glowPixelCache[key] = cached;
  return cached;
}

void _rememberGlowPixels(String key, Uint8List pixels) {
  _glowPixelCache.remove(key);
  _glowPixelCache[key] = pixels;
  if (_glowPixelCache.length > _glowCacheLimit) {
    _glowPixelCache.remove(_glowPixelCache.keys.first);
  }
}

class _PosterGlowState extends State<PosterGlow> {
  ui.Image? _image;
  String _source = '';
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(PosterGlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final drama = widget.drama;
    final background = widget.background.toARGB32();
    final source = '${drama.id}\u0000${drama.cover}\u0000$background';
    if (source == _source) return;
    _source = source;
    final generation = ++_generation;
    if (DramaCover.imagesDisabled || drama.id.isEmpty) return;
    final repository = AppScope.of(context).repository;
    try {
      final cached = _cachedGlowPixels(source);
      final Uint8List pixels;
      if (cached != null) {
        pixels = cached;
      } else {
        final asset = await repository.cover(drama);
        final bytes = asset.bytes ?? await File(asset.path!).readAsBytes();
        final codec = await ui.instantiateImageCodec(
          bytes,
          targetWidth: _sampleWidth,
        );
        final frame = await codec.getNextFrame();
        codec.dispose();
        final sample = frame.image;
        final width = sample.width;
        final height = sample.height;
        final data = await sample.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        sample.dispose();
        if (data == null || generation != _generation) return;
        pixels = await compute(_render, (
          data.buffer.asUint8List(),
          width,
          height,
          background,
        ));
        _rememberGlowPixels(source, pixels);
      }
      if (generation != _generation) return;
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        pixels,
        _width,
        _height,
        ui.PixelFormat.rgba8888,
        completer.complete,
      );
      final image = await completer.future;
      if (!mounted || generation != _generation) {
        image.dispose();
        return;
      }
      final old = _image;
      setState(() => _image = image);
      old?.dispose();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => switch (_image) {
    final image? => RawImage(
      image: image,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.medium,
    ),
    null => const SizedBox.expand(),
  };
}

Uint8List _render((Uint8List, int, int, int) job) {
  final (source, sourceWidth, sourceHeight, background) = job;
  final scale = math.max(_width / sourceWidth, _height / sourceHeight);
  final left = (sourceWidth - _width / scale) / 2;
  final top = (sourceHeight - _height / scale) / 2;
  final sigma = _sigma * _width / _boxWidth / scale;
  final count = sourceWidth * sourceHeight;
  final rawR = Float64List(count);
  final rawG = Float64List(count);
  final rawB = Float64List(count);
  for (var i = 0; i < count; i++) {
    final p = i * 4;
    rawR[i] = source[p].toDouble();
    rawG[i] = source[p + 1].toDouble();
    rawB[i] = source[p + 2].toDouble();
  }
  final chR = _blur(rawR, sourceWidth, sourceHeight, sigma);
  final chG = _blur(rawG, sourceWidth, sourceHeight, sigma);
  final chB = _blur(rawB, sourceWidth, sourceHeight, sigma);

  final xIndices = Int32List(_width * 4);
  final xWeights = Float64List(_width * 4);
  for (var x = 0; x < _width; x++) {
    final sx = left + (x + .5) / scale - .5;
    final x0 = sx.floor();
    final t = sx - x0;
    final t2 = t * t;
    final t3 = t2 * t;
    final base = x * 4;
    xIndices[base] = (x0 - 1).clamp(0, sourceWidth - 1);
    xIndices[base + 1] = x0.clamp(0, sourceWidth - 1);
    xIndices[base + 2] = (x0 + 1).clamp(0, sourceWidth - 1);
    xIndices[base + 3] = (x0 + 2).clamp(0, sourceWidth - 1);
    final om = 1 - t;
    xWeights[base] = om * om * om / 6;
    xWeights[base + 1] = (3 * t3 - 6 * t2 + 4) / 6;
    xWeights[base + 2] = (-3 * t3 + 3 * t2 + 3 * t + 1) / 6;
    xWeights[base + 3] = t3 / 6;
  }

  final yRows = Int32List(_height * 4);
  final yWeights = Float64List(_height * 4);
  for (var y = 0; y < _height; y++) {
    final sy = top + (y + .5) / scale - .5;
    final y0 = sy.floor();
    final t = sy - y0;
    final t2 = t * t;
    final t3 = t2 * t;
    final base = y * 4;
    yRows[base] = (y0 - 1).clamp(0, sourceHeight - 1) * sourceWidth;
    yRows[base + 1] = y0.clamp(0, sourceHeight - 1) * sourceWidth;
    yRows[base + 2] = (y0 + 1).clamp(0, sourceHeight - 1) * sourceWidth;
    yRows[base + 3] = (y0 + 2).clamp(0, sourceHeight - 1) * sourceWidth;
    final om = 1 - t;
    yWeights[base] = om * om * om / 6;
    yWeights[base + 1] = (3 * t3 - 6 * t2 + 4) / 6;
    yWeights[base + 2] = (-3 * t3 + 3 * t2 + 3 * t + 1) / 6;
    yWeights[base + 3] = t3 / 6;
  }

  final baseR = (background >> 16) & 0xFF;
  final baseG = (background >> 8) & 0xFF;
  final baseB = background & 0xFF;
  final noise = math.Random(1);
  final out = Uint8List(_width * _height * 4);
  final rowR = Float64List(sourceWidth);
  final rowG = Float64List(sourceWidth);
  final rowB = Float64List(sourceWidth);
  for (var y = 0; y < _height; y++) {
    final yb = y * 4;
    final r0 = yRows[yb];
    final r1 = yRows[yb + 1];
    final r2 = yRows[yb + 2];
    final r3 = yRows[yb + 3];
    final wy0 = yWeights[yb];
    final wy1 = yWeights[yb + 1];
    final wy2 = yWeights[yb + 2];
    final wy3 = yWeights[yb + 3];
    for (var sx = 0; sx < sourceWidth; sx++) {
      rowR[sx] =
          chR[r0 + sx] * wy0 +
          chR[r1 + sx] * wy1 +
          chR[r2 + sx] * wy2 +
          chR[r3 + sx] * wy3;
      rowG[sx] =
          chG[r0 + sx] * wy0 +
          chG[r1 + sx] * wy1 +
          chG[r2 + sx] * wy2 +
          chG[r3 + sx] * wy3;
      rowB[sx] =
          chB[r0 + sx] * wy0 +
          chB[r1 + sx] * wy1 +
          chB[r2 + sx] * wy2 +
          chB[r3 + sx] * wy3;
    }
    final yOffset = y * _width;
    for (var x = 0; x < _width; x++) {
      final xb = x * 4;
      final i0 = xIndices[xb];
      final i1 = xIndices[xb + 1];
      final i2 = xIndices[xb + 2];
      final i3 = xIndices[xb + 3];
      final wx0 = xWeights[xb];
      final wx1 = xWeights[xb + 1];
      final wx2 = xWeights[xb + 2];
      final wx3 = xWeights[xb + 3];
      final r =
          rowR[i0] * wx0 + rowR[i1] * wx1 + rowR[i2] * wx2 + rowR[i3] * wx3;
      final g =
          rowG[i0] * wx0 + rowG[i1] * wx1 + rowG[i2] * wx2 + rowG[i3] * wx3;
      final b =
          rowB[i0] * wx0 + rowB[i1] * wx1 + rowB[i2] * wx2 + rowB[i3] * wx3;
      final sr = (1.1574 * r - .143 * g - .0144 * b).clamp(0.0, 255.0);
      final sg = (-.0426 * r + 1.057 * g - .0144 * b).clamp(0.0, 255.0);
      final sb = (-.0426 * r - .143 * g + 1.1856 * b).clamp(0.0, 255.0);
      final alpha = _opacity * _fade(x, y);
      final offset = (yOffset + x) * 4;
      out[offset] =
          (baseR +
                  (sr - baseR) * alpha +
                  noise.nextDouble() +
                  noise.nextDouble() -
                  1)
              .round()
              .clamp(0, 255);
      out[offset + 1] =
          (baseG +
                  (sg - baseG) * alpha +
                  noise.nextDouble() +
                  noise.nextDouble() -
                  1)
              .round()
              .clamp(0, 255);
      out[offset + 2] =
          (baseB +
                  (sb - baseB) * alpha +
                  noise.nextDouble() +
                  noise.nextDouble() -
                  1)
              .round()
              .clamp(0, 255);
      out[offset + 3] = 255;
    }
  }
  return out;
}

double _fade(int x, int y) {
  final dx = _boxWidth - (x + .5) * _boxWidth / _width;
  final dy = (y + .5) * _boxHeight / _height;
  final distance =
      math.sqrt(dx * dx + dy * dy) / (1.4 * math.min(_boxWidth, _boxHeight));
  if (distance <= .45) return 1;
  if (distance >= 1) return 0;
  final t = (distance - .45) / .55;
  return 1 - t * t * (3 - 2 * t);
}

Float64List _blur(Float64List values, int width, int height, double sigma) {
  final radius = (sigma * 3).ceil();
  final kernel = Float64List(radius * 2 + 1);
  var sum = 0.0;
  for (var i = -radius; i <= radius; i++) {
    sum += kernel[i + radius] = math.exp(-i * i / (2 * sigma * sigma));
  }
  for (var i = 0; i < kernel.length; i++) {
    kernel[i] /= sum;
  }
  final rows = Float64List(values.length);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var total = 0.0;
      for (var k = -radius; k <= radius; k++) {
        total +=
            values[y * width + (x + k).clamp(0, width - 1)] *
            kernel[k + radius];
      }
      rows[y * width + x] = total;
    }
  }
  final out = Float64List(values.length);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var total = 0.0;
      for (var k = -radius; k <= radius; k++) {
        total +=
            rows[(y + k).clamp(0, height - 1) * width + x] * kernel[k + radius];
      }
      out[y * width + x] = total;
    }
  }
  return out;
}
