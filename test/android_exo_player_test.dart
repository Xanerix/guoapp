import 'dart:async';

import 'package:duanju_app/android_exo_player.dart';
import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('decoder warmup is optional, retried on failure and shared', () async {
    const channel = MethodChannel('duanju/exoplayer');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await AndroidExoPlayer.warmUp();

    final calls = <String>[];
    final ready = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (calls.length == 1) throw PlatformException(code: 'unavailable');
      await ready.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await AndroidExoPlayer.warmUp();
    final pending = AndroidExoPlayer.warmUp();
    final concurrent = AndroidExoPlayer.warmUp();
    ready.complete();
    await Future.wait([pending, concurrent]);
    await AndroidExoPlayer.warmUp();
    expect(calls, ['warmUp', 'warmUp']);
  });

  test(
    'auto requires a recognized S1 and H726; manual choices override it',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var info = <String, Object>{};
      messenger.setMockMethodCallHandler(
        AppDevice.channel,
        (_) async => {'television': true, ...info},
      );
      addTearDown(() async {
        info = {};
        await AppDevice.detect();
        messenger.setMockMethodCallHandler(AppDevice.channel, null);
        debugDefaultTargetPlatformOverride = null;
      });
      for (final (brand, model, soc, expected) in [
        ('海精灵', 'S1', 'H726', true),
        ('', '海精灵 S1', 'Allwinner H726', true),
        ('', 'S1', 'H726', false),
        ('海精灵', 'S1', 'unknown', false),
        ('海精灵', 'S2', 'H726', false),
      ]) {
        info = {'brand': brand, 'model': model, 'soc': soc};
        await AppDevice.detect();
        bool usesTexture(AndroidVideoOutput mode) => mode.useSurfaceTexture(
          devicePrefersTexture: AppDevice.prefersSurfaceTexture,
        );
        expect(usesTexture(AndroidVideoOutput.auto), expected);
        expect(usesTexture(AndroidVideoOutput.standard), isFalse);
        expect(usesTexture(AndroidVideoOutput.compatible), isTrue);
      }
    },
  );

  test('only Exo hardware-first and mpv direct allow changing output', () {
    for (final decoder in TelevisionDecoder.values) {
      expect(
        AndroidPlayerEngine.exoplayer.supportsVideoOutput(decoder),
        decoder != TelevisionDecoder.software,
      );
      expect(
        AndroidPlayerEngine.mpv.supportsVideoOutput(decoder),
        decoder == TelevisionDecoder.hardwareDirect,
      );
    }
    const direct = VideoControllerConfiguration(
      vo: 'mediacodec_embed',
      hwdec: 'mediacodec',
      androidUseSurfaceTexture: true,
    );
    expect(direct.copyWith(vo: direct.vo).androidUseSurfaceTexture, isTrue);
    expect(
      const VideoControllerConfiguration().androidUseSurfaceTexture,
      isFalse,
    );
  });

  test(
    'Exo requests SurfaceTexture only for compatible hardware output',
    () async {
      const channel = MethodChannel('duanju/exoplayer');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requests = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'create') return null;
        requests.add(call.arguments as Map<Object?, Object?>);
        return {'id': requests.length, 'textureId': requests.length};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      for (final (software, compatible) in [
        (false, false),
        (false, true),
        (true, true),
      ]) {
        final player = AndroidExoPlayer(
          configuration: const PlayerConfiguration(),
          software: software,
          surfaceTexture: compatible,
        );
        addTearDown(player.dispose);
        await player.handle;
        expect(
          requests.last['surfaceTexture'] == true,
          compatible && !software,
        );
      }
    },
  );
}
