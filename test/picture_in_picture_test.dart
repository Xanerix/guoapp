import 'package:duanju_app/picture_in_picture.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';

class _PictureInPicturePlayer extends FakePlayer {
  @override
  Future<int> get handle async => 42;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('duanju/ios_pip');
  const codec = StandardMethodCodec();

  test('iOS sends each episode timeline and handles a system skip', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final updates = <Map<Object?, Object?>>[];
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pictureInPictureStatus') {
        return {'supported': true, 'possible': true};
      }
      if (call.arguments case final Map<Object?, Object?> arguments) {
        updates.add(arguments);
      }
      return null;
    });
    final player = _PictureInPicturePlayer();
    final pip = PictureInPicture.instance;
    addTearDown(() async {
      pip.onSeek = null;
      pip.clear();
      await player.dispose();
      await pumpEventQueue();
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    await pumpEventQueue();

    IOSPictureInPicturePlayback playback(
      int generation, {
      bool opened = true,
      bool continues = true,
      Duration? position,
      double? rate,
    }) => (
      player: player,
      generation: generation,
      acceptingFrames: opened,
      opened: opened,
      failed: false,
      playing: true,
      autoEnter: opened,
      continues: continues,
      position:
          position ?? (opened ? const Duration(seconds: 12) : Duration.zero),
      duration: opened ? const Duration(seconds: 90) : Duration.zero,
      rate: rate ?? (opened ? 1.5 : 0.0),
    );

    pip.updateIOS(playback(1));
    await pumpEventQueue();
    pip.updateIOS(playback(1));
    pip.updateIOS(playback(2, opened: false));
    await pumpEventQueue();
    pip.updateIOS(playback(2));
    await pumpEventQueue();

    expect(updates, hasLength(3));
    expect(updates.map((update) => update['handle']), everyElement(42));
    expect(updates.map((update) => update['generation']), [1, 2, 2]);
    expect(updates.map((update) => update['playing']), everyElement(true));
    expect(updates.map((update) => update['opened']), [true, false, true]);
    expect(updates.last['position'], 12000000);
    expect(updates.last['duration'], 90000000);
    expect(updates.last['rate'], 1.5);
    expect(updates.map((update) => update['continues']), everyElement(true));
    pip.updateIOS(playback(2, continues: false));
    await pumpEventQueue();
    expect(updates.last['continues'], isFalse);

    final countBeforeTicks = updates.length;
    pip.updateIOS(
      playback(
        2,
        continues: false,
        position: const Duration(milliseconds: 12040),
      ),
    );
    await pumpEventQueue();
    expect(updates, hasLength(countBeforeTicks));

    pip.updateIOS(
      playback(2, continues: false, position: const Duration(seconds: 25)),
    );
    await pumpEventQueue();
    expect(updates, hasLength(countBeforeTicks + 1));
    expect(updates.last['position'], 25000000);

    pip.updateIOS(
      playback(2, continues: false, position: const Duration(seconds: 10)),
    );
    await pumpEventQueue();
    expect(updates, hasLength(countBeforeTicks + 2));
    expect(updates.last['position'], 10000000);

    pip.updateIOS(
      playback(
        2,
        continues: false,
        position: const Duration(seconds: 10),
        rate: 0.0,
      ),
    );
    await pumpEventQueue();
    pip.updateIOS(
      playback(
        2,
        continues: false,
        position: const Duration(milliseconds: 10050),
        rate: 0.0,
      ),
    );
    await pumpEventQueue();
    expect(updates.last['position'], 10050000);

    pip.onSeek = (generation, offset) async {
      expect(generation, 2);
      expect(offset, const Duration(seconds: -10));
      return const Duration(seconds: 2);
    };
    const skip = MethodCall('pictureInPictureSeek', {
      'generation': 2,
      'offset': -10000000,
    });
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(skip),
      (reply) => expect(codec.decodeEnvelope(reply!), 2000000),
    );
  });
}
