import 'dart:ui' show AppLifecycleState;

import 'package:duanju_app/background_playback.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _TestRepository extends FakeRepository {
  var _nextSession = 0;

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    _nextSession++;
    return PlaybackPlan(
      url: 'https://media.test/$_nextSession.m3u8',
      decryptedUrl: 'https://media.test/$_nextSession.m3u8?decrypt=1',
      session: 'session-$_nextSession',
      routeIndex: 0,
      routeCount: 1,
      quality: 1080,
      qualities: const [1080],
    );
  }
}

Future<(PlaybackHandle, FakePlayer)> _createHandle(
  LocalStore store, {
  required String id,
  List<int> episodeNumbers = const [1, 2, 3],
  int index = 0,
}) async {
  final player = FakePlayer();
  final show = drama(id, title: id, episodes: episodeNumbers.length);
  final detail = DramaDetail(show, [
    for (final number in episodeNumbers)
      Episode({'id': '$id-$number', 'episode': number}, number),
  ]);
  final session = PlaybackSession(
    repository: _TestRepository(),
    store: store,
    detail: detail,
    player: player,
    index: index,
    autoplay: true,
  );
  await pumpEventQueue();
  return (PlaybackHandle.forSession(session), player);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'dock marks session docked and take restores without disposing',
    () async {
      final store = await openStore();
      final controller = BackgroundPlaybackController();
      addTearDown(controller.dispose);
      final (handle, player) = await _createHandle(store, id: 'alpha');
      addTearDown(handle.dispose);

      controller.dock(handle);
      expect(controller.active, isTrue);
      expect(controller.session, same(handle.session));
      expect(handle.session.docked, isTrue);
      expect(player.disposed, isFalse);

      final restored = controller.take();
      expect(restored, same(handle));
      expect(controller.active, isFalse);
      expect(handle.session.docked, isFalse);
      expect(player.disposed, isFalse);
    },
  );

  test(
    'takeMatching checks drama id, episode count and episode number',
    () async {
      final store = await openStore();
      final controller = BackgroundPlaybackController();
      addTearDown(controller.dispose);
      final (handle, _) = await _createHandle(
        store,
        id: 'alpha',
        episodeNumbers: const [5, 6],
      );
      addTearDown(handle.dispose);

      controller.dock(handle);
      expect(
        controller.takeMatching(
          'hongguo:alpha',
          episodeCount: 10,
          index: 0,
          episodeNumber: 1,
        ),
        isNull,
      );
      expect(
        controller.takeMatching(
          'hongguo:alpha',
          episodeCount: 2,
          index: 0,
          episodeNumber: 1,
        ),
        isNull,
      );
      expect(controller.active, isTrue);

      final matched = controller.takeMatching(
        'hongguo:alpha',
        episodeCount: 2,
        index: 0,
        episodeNumber: 5,
      );
      expect(matched, same(handle));
      expect(controller.active, isFalse);
    },
  );

  test('docking a new handle disposes the previous handle', () async {
    final store = await openStore();
    final controller = BackgroundPlaybackController();
    addTearDown(controller.dispose);
    final (first, firstPlayer) = await _createHandle(store, id: 'first');
    final (second, secondPlayer) = await _createHandle(store, id: 'second');

    controller.dock(first);
    controller.dock(second);
    await pumpEventQueue();

    expect(firstPlayer.disposed, isTrue);
    expect(secondPlayer.disposed, isFalse);
    expect(controller.session, same(second.session));
  });

  test(
    'app lifecycle pauses docked session unless backgroundPlayback is enabled',
    () async {
      final store = await openStore();
      final controller = BackgroundPlaybackController();
      addTearDown(controller.dispose);
      final (handle, _) = await _createHandle(store, id: 'alpha');

      controller.dock(handle);
      expect(handle.session.paused, isFalse);

      controller.syncAppLifecycle(AppLifecycleState.paused);
      expect(handle.session.paused, isTrue);

      controller.syncAppLifecycle(AppLifecycleState.resumed);
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(backgroundPlayback: true),
      );
      handle.session.setPlaying(true);
      expect(handle.session.paused, isFalse);

      controller.syncAppLifecycle(AppLifecycleState.paused);
      expect(handle.session.paused, isFalse);
    },
  );

  test(
    'syncEnvironment stops docked playback on lock or television mode',
    () async {
      final store = await openStore();
      final controller = BackgroundPlaybackController();
      addTearDown(controller.dispose);

      final (first, firstPlayer) = await _createHandle(store, id: 'locked');
      controller.dock(first);
      controller.syncEnvironment(
        locked: true,
        television: false,
        profileEpoch: store.profileEpoch,
      );
      await pumpEventQueue();
      expect(controller.active, isFalse);
      expect(firstPlayer.disposed, isTrue);

      final (second, secondPlayer) = await _createHandle(store, id: 'tv');
      controller.dock(second);
      controller.syncEnvironment(
        locked: false,
        television: true,
        profileEpoch: store.profileEpoch,
      );
      await pumpEventQueue();
      expect(controller.active, isFalse);
      expect(secondPlayer.disposed, isTrue);
    },
  );
}
