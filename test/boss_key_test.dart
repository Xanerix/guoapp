import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/boss_key.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/media_controls.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <Object?>[];
  var registerResult = true;

  setUp(() {
    calls.clear();
    registerResult = true;
    bossKey.value = null;
    bossKeyEnabled.value = false;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppDevice.channel, (call) async {
          if (call.method == 'setBossKey') {
            calls.add(call.arguments);
            return call.arguments == null ? true : registerResult;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AppDevice.channel, null);
  });

  group('boss key playback', () {
    final media = MediaControls.instance;
    final commands = <MediaCommand>[];
    final owner = Object();

    Future<void> send(String method) async {
      final channel = AppDevice.channel;
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(MethodCall(method)),
            null,
          );
    }

    void track(Object session, bool playing) {
      media.track(session, playing, (command, _) {
        commands.add(command);
        track(session, command == MediaCommand.play);
      });
    }

    setUp(() async {
      commands.clear();
      SharedPreferences.setMockInitialValues({'bossKey': 'ctrl+B'});
      await restoreBossKey();
      track(owner, true);
    });

    tearDown(() => media.release(owner));

    test('pauses without resuming by default', () async {
      expect(bossKeyResume.value, isFalse);
      await send('bossKeyHidden');
      await send('bossKeyRestored');
      expect(commands, [MediaCommand.pause]);
    });

    test('saves the preference and resumes once per hide', () async {
      await setBossKeyResume(true);
      bossKeyResume.value = false;
      await restoreBossKey();
      expect(bossKeyResume.value, isTrue);
      await send('bossKeyRestored');
      await send('bossKeyHidden');
      await send('bossKeyRestored');
      await send('bossKeyRestored');
      expect(commands, [MediaCommand.pause, MediaCommand.play]);
    });

    test('does not start previously paused playback', () async {
      await setBossKeyResume(true);
      track(owner, false);
      await send('bossKeyHidden');
      await send('bossKeyRestored');
      expect(commands, isNot(contains(MediaCommand.play)));
    });

    test('does not resume a different session', () async {
      await setBossKeyResume(true);
      await send('bossKeyHidden');
      media.release(owner);
      final other = Object();
      addTearDown(() => media.release(other));
      track(other, false);
      await send('bossKeyRestored');
      expect(commands, [MediaCommand.pause]);
    });
  });

  test('legacy saved boss key defaults to enabled on restore', () async {
    SharedPreferences.setMockInitialValues({'bossKey': 'ctrl+B'});
    await restoreBossKey();
    expect(bossKey.value?.encoded, 'ctrl+B');
    expect(bossKeyEnabled.value, isTrue);
    expect(calls, [
      {'key': 'B', 'ctrl': true, 'alt': false, 'shift': false, 'meta': false},
    ]);
  });

  test(
    'disabled boss key is preserved on restore without registering',
    () async {
      SharedPreferences.setMockInitialValues({
        'bossKey': 'ctrl+B',
        'bossKeyEnabled': false,
      });
      await restoreBossKey();
      expect(bossKey.value?.encoded, 'ctrl+B');
      expect(bossKeyEnabled.value, isFalse);
      expect(calls, isEmpty);
    },
  );

  test(
    'toggling boss key registers and unregisters while keeping key',
    () async {
      const key = BossKey(key: 'B', ctrl: true);
      await setBossKey(key);
      expect(bossKey.value?.encoded, 'ctrl+B');
      expect(bossKeyEnabled.value, isTrue);

      calls.clear();
      await setBossKeyEnabled(false);
      expect(bossKey.value?.encoded, 'ctrl+B');
      expect(bossKeyEnabled.value, isFalse);
      expect(calls, [null]);

      calls.clear();
      await setBossKeyEnabled(true);
      expect(bossKeyEnabled.value, isTrue);
      expect(calls, [
        {'key': 'B', 'ctrl': true, 'alt': false, 'shift': false, 'meta': false},
      ]);
    },
  );

  test(
    'changing key while disabled updates shortcut without enabling',
    () async {
      await setBossKey(const BossKey(key: 'B', ctrl: true));
      await setBossKeyEnabled(false);
      calls.clear();

      await setBossKey(const BossKey(key: 'Q', alt: true));
      expect(bossKey.value?.encoded, 'alt+Q');
      expect(bossKeyEnabled.value, isFalse);
      expect(calls, [null]);
    },
  );

  test('failed re-enable throws and keeps disabled state', () async {
    await setBossKey(const BossKey(key: 'B', ctrl: true));
    await setBossKeyEnabled(false);
    registerResult = false;

    await expectLater(setBossKeyEnabled(true), throwsA(isA<AppFailure>()));
    expect(bossKeyEnabled.value, isFalse);
  });
}
