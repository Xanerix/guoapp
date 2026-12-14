import 'dart:ui';

import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('old payloads fall back to the danmaku defaults', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'speed': 1.5,
      'quality': 720,
    });
    expect(preferences.speed, 1.5);
    expect(preferences.quality, 720);
    expect(preferences.danmakuScale, 1);
    expect(preferences.danmakuOpacity, 1);
    expect(preferences.danmakuBold, isTrue);
    expect(preferences.danmakuStroke, 0);
    expect(preferences.danmakuShadow, 3);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuSpeed, 1);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuWords, isEmpty);
  });

  test('danmaku values round trip through json', () {
    const preferences = PlaybackPreferences(
      danmakuScale: 1.4,
      danmakuColor: 0xFFFFE066,
      danmakuOpacity: .6,
      danmakuBold: false,
      danmakuStroke: 2,
      danmakuShadow: 6,
      danmakuCoverage: DanmakuCoverage.full,
      danmakuSpeed: 1.5,
      danmakuMerge: DanmakuMerge.thirty,
      danmakuWords: ['剧透', '广告'],
    );
    final restored = PlaybackPreferences.fromJson(preferences.toJson());
    expect(restored.toJson(), preferences.toJson());
    expect(restored.danmakuColor, 0xFFFFE066);
    expect(restored.danmakuCoverage, DanmakuCoverage.full);
    expect(restored.danmakuMerge, DanmakuMerge.thirty);
    expect(restored.danmakuWords, ['剧透', '广告']);
  });

  test('out of range danmaku values are clamped', () {
    final preferences = PlaybackPreferences.fromJson(const {
      'danmakuScale': 9,
      'danmakuOpacity': 0,
      'danmakuStroke': -4,
      'danmakuShadow': 99,
      'danmakuSpeed': 9,
      'danmakuCoverage': 'unknown',
      'danmakuMerge': 'weekly',
      'danmakuColor': 0xFF123456,
    });
    expect(preferences.danmakuScale, danmakuScaleMax);
    expect(preferences.danmakuOpacity, .1);
    expect(preferences.danmakuStroke, danmakuStrokeMin);
    expect(preferences.danmakuShadow, danmakuShadowMax);
    expect(preferences.danmakuSpeed, danmakuSpeedMax);
    expect(preferences.danmakuCoverage, DanmakuCoverage.half);
    expect(preferences.danmakuMerge, DanmakuMerge.ten);
    expect(preferences.danmakuColor, 0xFFFFFFFF);
  });

  test('blocked words are trimmed, deduplicated and capped', () {
    expect(normalizeDanmakuWords(null), isEmpty);
    expect(normalizeDanmakuWords('剧透'), isEmpty);
    expect(normalizeDanmakuWords(const [' 剧透 ', '', '剧透', 12]), ['剧透']);
    expect(normalizeDanmakuWords(const ['SB', 'ｓｂ', '!!']), ['SB']);

    final many = [for (var i = 0; i < danmakuWordLimit + 5; i++) 'w$i'];
    expect(normalizeDanmakuWords(many), hasLength(danmakuWordLimit));

    final long = 'a' * (danmakuWordLength + 1);
    expect(normalizeDanmakuWords([long]), isEmpty);
  });

  test('custom speeds round trip in steps of 0.05 and remain selectable', () {
    for (var step = 10; step <= 60; step++) {
      final speed = step / 20;
      final saved = PlaybackPreferences(speed: speed).toJson();
      expect(PlaybackPreferences.fromJson(saved).speed, speed);
      expect(
        playbackSpeedOptions(speed).where((v) => v == speed),
        hasLength(1),
      );
    }
  });

  test('invalid or off-step speeds still reject the payload', () {
    for (final speed in [0.45, 1.31, 3.05, double.nan, double.infinity]) {
      expect(
        () => PlaybackPreferences.fromJson({'speed': speed}),
        throwsFormatException,
      );
    }
  });

  test('video fit defaults to auto and round trips through json', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).videoFit,
      VideoFit.auto,
    );
    expect(
      PlaybackPreferences.fromJson(const {'videoFit': 'unknown'}).videoFit,
      VideoFit.auto,
    );
    const preferences = PlaybackPreferences(videoFit: VideoFit.ratio4x3);
    expect(
      PlaybackPreferences.fromJson(preferences.toJson()).videoFit,
      VideoFit.ratio4x3,
    );
  });

  test('video fit sizes a 16:9 video inside a 400x400 box', () {
    const box = Size(400, 400);
    const video = Size(1920, 1080);
    Size size(VideoFit fit) => fit.size(box, video, 2);
    expect(size(VideoFit.auto), const Size(400, 225));
    expect(size(VideoFit.stretch), box);
    expect(size(VideoFit.crop).width, closeTo(711.1, .1));
    expect(size(VideoFit.crop).height, 400);
    expect(size(VideoFit.fitWidth), const Size(400, 225));
    expect(size(VideoFit.fitHeight).width, closeTo(711.1, .1));
    expect(size(VideoFit.original), const Size(960, 540));
    expect(size(VideoFit.ratio4x3), const Size(400, 300));
    expect(size(VideoFit.ratio16x9), const Size(400, 225));
  });

  test('video fit sizes a 9:16 video on a tall phone screen', () {
    const box = Size(360, 800);
    const video = Size(1080, 1920);
    Size size(VideoFit fit) => fit.size(box, video, 3);
    expect(size(VideoFit.auto), const Size(360, 640));
    expect(size(VideoFit.crop), const Size(450, 800));
    expect(size(VideoFit.fitWidth), const Size(360, 640));
    expect(size(VideoFit.fitHeight), const Size(450, 800));
    expect(size(VideoFit.original), const Size(360, 640));
    expect(size(VideoFit.ratio4x3), const Size(360, 480));
    expect(size(VideoFit.ratio16x9), const Size(360, 640));
  });

  test('android player engine defaults to exoplayer and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    expect(
      PlaybackPreferences.fromJson(const {
        'androidEngine': 'unknown',
      }).androidEngine,
      AndroidPlayerEngine.exoplayer,
    );
    const mpv = PlaybackPreferences(androidEngine: AndroidPlayerEngine.mpv);
    expect(
      PlaybackPreferences.fromJson(mpv.toJson()).androidEngine,
      AndroidPlayerEngine.mpv,
    );
  });

  test('keepPlayingOnExit defaults to false and round trips', () {
    expect(
      PlaybackPreferences.fromJson(const {'speed': 1}).keepPlayingOnExit,
      isFalse,
    );
    const enabled = PlaybackPreferences(keepPlayingOnExit: true);
    expect(
      PlaybackPreferences.fromJson(enabled.toJson()).keepPlayingOnExit,
      isTrue,
    );
  });
}
