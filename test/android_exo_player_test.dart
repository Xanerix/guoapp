import 'dart:async';

import 'package:duanju_app/android_exo_player.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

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
    'surface experiment preserves software output and routes diagnostics',
    () async {
      const channel = MethodChannel('duanju/exoplayer');
      const codec = StandardMethodCodec();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requests = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'create') return null;
        requests.add(call.arguments as Map<Object?, Object?>);
        return {'id': requests.length, 'textureId': requests.length};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      for (final software in [false, true]) {
        final player = AndroidExoPlayer(
          configuration: const PlayerConfiguration(),
          software: software,
        );
        addTearDown(player.dispose);
        final id = await player.handle;
        const experiment = bool.fromEnvironment('EXO_SURFACE_TEXTURE');
        const diagnostics = bool.fromEnvironment('EXO_VIDEO_DIAGNOSTICS');
        expect(
          requests.last['surfaceTexture'],
          experiment && !software ? true : isNull,
        );
        expect(
          requests.last['videoDiagnostics'],
          experiment || diagnostics ? true : isNull,
        );
        final log = player.stream.log.first;
        await messenger.handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(
            MethodCall('event', {
              'id': id,
              'type': 'videoDiagnostic',
              'message': 'decoder=test-$id',
            }),
          ),
          (_) {},
        );
        expect((await log).text, 'decoder=test-$id');
        expect((await log).prefix, 'exoplayer');
      }
    },
  );
}
