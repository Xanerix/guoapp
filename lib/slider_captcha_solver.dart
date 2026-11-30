import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'source_account.dart';

typedef SliderCaptchaSolverInput = (
  Uint8List background,
  int backgroundWidth,
  int backgroundHeight,
  Uint8List template,
  int templateWidth,
  int templateHeight,
);

int scaleSliderOffset(
  int offset, {
  required int decodedWidth,
  required int targetWidth,
}) {
  if (decodedWidth <= 0 || targetWidth <= 0 || decodedWidth == targetWidth) {
    return offset;
  }
  return (offset * targetWidth / decodedWidth).round();
}

Future<SliderCaptchaTrack> solveSliderCaptcha(SliderCaptcha captcha) async {
  final background = await _decode(captcha.background);
  final template = await _decode(captcha.template);
  final offset =
      await compute<SliderCaptchaSolverInput, int>(findSliderOffset, (
        background.pixels,
        background.width,
        background.height,
        template.pixels,
        template.width,
        template.height,
      ));
  final scaledOffset = scaleSliderOffset(
    offset,
    decodedWidth: background.width,
    targetWidth: captcha.backgroundWidth,
  );
  return sliderCaptchaTrack(
    captcha,
    scaledOffset,
    decodedBackgroundWidth: background.width,
    decodedBackgroundHeight: background.height,
    decodedTemplateWidth: template.width,
    decodedTemplateHeight: template.height,
  );
}

int findSliderOffset(SliderCaptchaSolverInput input) {
  final background = input.$1;
  final backgroundWidth = input.$2;
  final backgroundHeight = input.$3;
  final template = input.$4;
  final templateWidth = input.$5;
  final templateHeight = input.$6;
  if (backgroundWidth <= 0 ||
      backgroundHeight <= 0 ||
      templateWidth <= 0 ||
      templateHeight <= 0 ||
      templateHeight > backgroundHeight ||
      background.length < backgroundWidth * backgroundHeight * 4 ||
      template.length < templateWidth * templateHeight * 4) {
    return 0;
  }
  final shape = Uint8List(templateWidth * templateHeight);
  var maxX = 0;
  for (var y = 0; y < templateHeight; y++) {
    for (var x = 0; x < templateWidth; x++) {
      if (template[(y * templateWidth + x) * 4 + 3] > 128) {
        shape[y * templateWidth + x] = 1;
        if (x > maxX) maxX = x;
      }
    }
  }
  final eroded = Uint8List(templateWidth * templateHeight);
  for (var y = 1; y < templateHeight - 1; y++) {
    for (var x = 1; x < templateWidth - 1; x++) {
      final index = y * templateWidth + x;
      if (shape[index] == 0) {
        continue;
      }
      var solid = true;
      for (var dy = -1; dy <= 1 && solid; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (shape[(y + dy) * templateWidth + (x + dx)] == 0) {
            solid = false;
            break;
          }
        }
      }
      if (solid) {
        eroded[index] = 1;
      }
    }
  }
  final ringX = <int>[];
  final ringY = <int>[];
  for (var y = 0; y < templateHeight; y++) {
    for (var x = 0; x < templateWidth; x++) {
      final index = y * templateWidth + x;
      if (shape[index] != 0 && eroded[index] == 0) {
        ringX.add(x);
        ringY.add(y);
      }
    }
  }
  if (ringX.isEmpty || backgroundWidth <= maxX) {
    return 0;
  }
  final gray = Float32List(backgroundWidth * backgroundHeight);
  for (var i = 0; i < gray.length; i++) {
    final offset = i * 4;
    gray[i] =
        background[offset] * 0.299 +
        background[offset + 1] * 0.587 +
        background[offset + 2] * 0.114;
  }
  final gradient = Float32List(backgroundWidth * backgroundHeight);
  for (var y = 0; y < backgroundHeight; y++) {
    final above = y > 0 ? y - 1 : 0;
    final below = y < backgroundHeight - 1 ? y + 1 : backgroundHeight - 1;
    for (var x = 0; x < backgroundWidth; x++) {
      final left = x > 0 ? x - 1 : 0;
      final right = x < backgroundWidth - 1 ? x + 1 : backgroundWidth - 1;
      gradient[y * backgroundWidth + x] =
          (gray[y * backgroundWidth + right] - gray[y * backgroundWidth + left])
                  .abs() /
              2 +
          (gray[below * backgroundWidth + x] -
                      gray[above * backgroundWidth + x])
                  .abs() /
              2;
    }
  }
  var bestScore = -1.0;
  var bestX = 0;
  final limit = backgroundWidth - 1 - maxX;
  for (var candidate = 0; candidate <= limit; candidate++) {
    var sum = 0.0;
    for (var i = 0; i < ringX.length; i++) {
      sum += gradient[ringY[i] * backgroundWidth + ringX[i] + candidate];
    }
    final score = sum / ringX.length;
    if (score > bestScore) {
      bestScore = score;
      bestX = candidate;
    }
  }
  return bestX;
}

SliderCaptchaTrack sliderCaptchaTrack(
  SliderCaptcha captcha,
  int offset, {
  int? decodedBackgroundWidth,
  int? decodedBackgroundHeight,
  int? decodedTemplateWidth,
  int? decodedTemplateHeight,
  math.Random? random,
  DateTime? now,
}) {
  final rng = random ?? math.Random();
  final backgroundWidth = captcha.backgroundWidth > 0
      ? captcha.backgroundWidth
      : decodedBackgroundWidth ?? 0;
  final backgroundHeight = captcha.backgroundHeight > 0
      ? captcha.backgroundHeight
      : decodedBackgroundHeight ?? 0;
  final templateWidth = captcha.templateWidth > 0
      ? captcha.templateWidth
      : decodedTemplateWidth ?? 0;
  final templateHeight = captcha.templateHeight > 0
      ? captcha.templateHeight
      : decodedTemplateHeight ?? 0;
  final steps = 18 + rng.nextInt(11);
  final ratio = backgroundWidth > 0
      ? (offset.abs() / backgroundWidth).clamp(0.0, 1.0)
      : 0.5;
  final durationMs = (480 + ratio * 420 + rng.nextInt(260)).round();
  final stop = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final start = stop - durationMs;
  final points = <SliderCaptchaPoint>[];
  var y = 0;
  var movedY = false;
  var previousT = 0;
  for (var i = 0; i <= steps; i++) {
    final progress = i / steps;
    final int x;
    final int t;
    if (i == 0) {
      x = 0;
      t = 0;
    } else if (i == steps) {
      x = offset;
      t = durationMs;
    } else {
      final eased = 1 - math.pow(1 - progress, 2.2);
      x = (offset * eased).round();
      final ideal = (durationMs * progress * (0.85 + 0.3 * progress)).round();
      final jitter = rng.nextInt(15) - 7;
      final minT = previousT + 1;
      final maxT = durationMs - (steps - i);
      t = (ideal + jitter).clamp(minT, math.max(minT, maxT));
      if (i % 2 == 1) {
        final delta = rng.nextInt(3) - 1;
        y = (y + delta).clamp(-3, 3);
        if (y != 0) movedY = true;
      }
      if (!movedY && i == steps ~/ 2) {
        y = rng.nextBool() ? 1 : -1;
        movedY = true;
      }
    }
    previousT = t;
    points.add(
      SliderCaptchaPoint(
        x,
        y,
        i == 0
            ? 'down'
            : i == steps
            ? 'up'
            : 'move',
        t,
      ),
    );
  }
  return SliderCaptchaTrack(
    backgroundWidth: backgroundWidth,
    backgroundHeight: backgroundHeight,
    templateWidth: templateWidth,
    templateHeight: templateHeight,
    startTime: start,
    stopTime: stop,
    points: points,
  );
}

Future<({int width, int height, Uint8List pixels})> _decode(
  Uint8List bytes,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  codec.dispose();
  final image = frame.image;
  try {
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (data == null) {
      throw const FormatException('无法读取验证码图片');
    }
    return (
      width: image.width,
      height: image.height,
      pixels: Uint8List.view(
        data.buffer,
        data.offsetInBytes,
        data.lengthInBytes,
      ),
    );
  } finally {
    image.dispose();
  }
}
