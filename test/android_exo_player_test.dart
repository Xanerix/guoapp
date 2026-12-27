import 'dart:async';

import 'package:duanju_app/android_exo_player.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
