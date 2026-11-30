import 'dart:math' as math;
import 'dart:typed_data';

import 'package:duanju_app/slider_captcha_solver.dart';
import 'package:duanju_app/source_account.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _grayImage(int width, int height, int background) {
  final pixels = Uint8List(width * height * 4);
  for (var i = 0; i < width * height; i++) {
    final offset = i * 4;
    pixels[offset] = background;
    pixels[offset + 1] = background;
    pixels[offset + 2] = background;
    pixels[offset + 3] = 255;
  }
  return pixels;
}

void _fillRect(
  Uint8List pixels,
  int imageWidth,
  int left,
  int top,
  int width,
  int height,
  int r,
  int g,
  int b,
  int a,
) {
  for (var y = top; y < top + height; y++) {
    for (var x = left; x < left + width; x++) {
      final offset = (y * imageWidth + x) * 4;
      pixels[offset] = r;
      pixels[offset + 1] = g;
      pixels[offset + 2] = b;
      pixels[offset + 3] = a;
    }
  }
}

void main() {
  test('finds the slider offset from the puzzle outline', () {
    const backgroundWidth = 600;
    const backgroundHeight = 360;
    const templateWidth = 110;
    const templateHeight = 360;
    final background = _grayImage(backgroundWidth, backgroundHeight, 200);
    _fillRect(background, backgroundWidth, 250, 100, 80, 100, 40, 40, 40, 255);
    final template = Uint8List(templateWidth * templateHeight * 4);
    _fillRect(template, templateWidth, 10, 100, 80, 100, 128, 128, 128, 255);
    final offset = findSliderOffset((
      background,
      backgroundWidth,
      backgroundHeight,
      template,
      templateWidth,
      templateHeight,
    ));
    expect(offset, 240);
  });

  test(
    'returns 0 when template exceeds background height or size is invalid',
    () {
      final background = _grayImage(100, 80, 200);
      final taller = Uint8List(40 * 81 * 4);
      _fillRect(taller, 40, 5, 0, 20, 81, 128, 128, 128, 255);
      expect(findSliderOffset((background, 100, 80, taller, 40, 81)), 0);
      expect(findSliderOffset((Uint8List(0), 0, 80, taller, 40, 81)), 0);
      expect(findSliderOffset((background, 100, 80, Uint8List(0), -1, 10)), 0);
    },
  );

  test('scales decoded offset to captcha background width', () {
    expect(scaleSliderOffset(240, decodedWidth: 600, targetWidth: 300), 120);
    expect(scaleSliderOffset(240, decodedWidth: 600, targetWidth: 600), 240);
    expect(scaleSliderOffset(240, decodedWidth: 0, targetWidth: 300), 240);
  });

  test(
    'builds a captcha track with varied y, past stopTime and increasing time',
    () {
      final captcha = SliderCaptcha(
        id: 'captcha',
        background: Uint8List(0),
        template: Uint8List(0),
        backgroundWidth: 600,
        backgroundHeight: 360,
        templateWidth: 110,
        templateHeight: 360,
      );
      final now = DateTime.utc(2026, 12, 1, 12, 0, 0);
      final track = sliderCaptchaTrack(
        captcha,
        240,
        random: math.Random(42),
        now: now,
      );
      expect(track.points.length, inInclusiveRange(19, 29));
      expect(track.points.first.type, 'down');
      expect(track.points.last.type, 'up');
      expect(track.points.first.x, 0);
      expect(track.points.last.x, 240);
      expect(track.points.first.t, 0);
      expect(
        track.points.map((point) => point.y).toSet().length,
        greaterThan(1),
      );
      expect(track.stopTime, now.millisecondsSinceEpoch);
      final duration = track.stopTime - track.startTime;
      expect(duration, inInclusiveRange(480, 1200));
      expect(track.points.last.t, duration);
      for (var i = 1; i < track.points.length; i++) {
        expect(track.points[i].t, greaterThan(track.points[i - 1].t));
      }
      final json = track.toJson();
      expect(json['bgImageWidth'], 600);
      expect(json['templateImageWidth'], 110);
      expect(json['trackList'], hasLength(track.points.length));
    },
  );
}
