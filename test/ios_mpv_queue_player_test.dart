import 'dart:io';

import 'package:duanju_app/ios_mpv_queue_player.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fakes.dart';

class _QueueRepository extends FakeRepository {
  _QueueRepository(this.first, this.second);
  final PlaybackPlan first, second;
  int preloadCalls = 0;
  final diagnostics = <String>[];

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => first;

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async {
    preloadCalls++;
    return second;
  }

  @override
  Future<void> recordVideoDiagnostic(String message) async =>
      diagnostics.add(message);

  @override
  Future<void> release(String session) async {}
}

class _TrackedQueuePlayer extends IOSMpvQueuePlayer {
  _TrackedQueuePlayer()
    : super(
        configuration: const PlayerConfiguration(logLevel: MPVLogLevel.error),
      );

  int opens = 0, stops = 0;

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) {
    opens++;
    return super.open(playable, play: play, synchronized: synchronized);
  }

  @override
  Future<void> stop({
    bool open = false,
    bool notify = true,
    bool synchronized = true,
  }) {
    stops++;
    return super.stop(open: open, notify: notify, synchronized: synchronized);
  }
}

// Opt-in integration coverage against real libmpv (headless video output).
// MPV_QUEUE_INTEGRATION=1 flutter test test/ios_mpv_queue_player_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final enabled = Platform.environment['MPV_QUEUE_INTEGRATION'] == '1';
  late Directory directory;
  final keys = [
    '00112233445566778899aabbccddeeff',
    'ffeeddccbbaa99887766554433221100',
  ];

  setUpAll(() async {
    if (!enabled) return;
    directory = await Directory.systemTemp.createTemp('mpv-queue-test-');
    MediaKit.ensureInitialized(libmpv: Platform.environment['MPV_LIBRARY']);
    NativePlayer.test = true;
    for (var index = 0; index < keys.length; index++) {
      final result = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=${index == 0 ? 'red' : 'blue'}:s=160x90:r=25:d=1.2',
        '-c:v',
        'libx264',
        '-pix_fmt',
        'yuv420p',
        '-encryption_scheme',
        'cenc-aes-ctr',
        '-encryption_key',
        keys[index],
        '-encryption_kid',
        '11223344556677889900112233445566',
        '${directory.path}/$index.mp4',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }
    final plain = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-decryption_key',
      keys[0],
      '-i',
      '${directory.path}/0.mp4',
      '-c',
      'copy',
      '${directory.path}/plain.mp4',
    ]);
    expect(plain.exitCode, 0, reason: '${plain.stderr}');
    final long = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'color=c=red:s=160x90:r=25:d=8',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '${directory.path}/long.mp4',
    ]);
    expect(long.exitCode, 0, reason: '${long.stderr}');
  });
  tearDownAll(() async {
    if (enabled) await directory.delete(recursive: true);
  });

  Future<void> until(bool Function() predicate) async {
    for (var attempt = 0; attempt < 200; attempt++) {
      if (predicate()) return;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    fail('Timed out waiting for mpv state');
  }

  _TrackedQueuePlayer create() => _TrackedQueuePlayer();

  Future<void> open(IOSMpvQueuePlayer player) async {
    await player.setProperty('cache-on-disk', 'no');
    await player.setProperty('demuxer-lavf-o', 'decryption_key=${keys[0]}');
    await player.open(Media('${directory.path}/0.mp4'), play: false);
    await until(() => player.state.duration > Duration.zero);
  }

  test(
    'mpv automatically advances with the next file decryption key',
    () async {
      final player = create();
      final errors = <String>[];
      final errorSubscription = player.stream.error.listen(errors.add);
      final logs = player.stream.log.listen((log) {
        if (log.level == 'error') errors.add(log.text);
      });
      addTearDown(() async {
        await errorSubscription.cancel();
        await logs.cancel();
        await player.dispose();
      });
      final version = await player.getProperty('mpv-version');
      final expectedVersion = Platform.environment['MPV_EXPECTED_VERSION'];
      if (expectedVersion != null) expect(version, contains(expectedVersion));
      // The pinned Apple build has no Lua/OSC. media_kit's initialization
      // attempts to disable OSC anyway; keep this existing startup warning
      // separate from errors during decryption and the queued transition.
      expect(
        errors,
        everyElement('error: property not found _setProperty(osc, 1)'),
        reason: 'Unexpected initialization error',
      );
      errors.clear();
      await open(player);
      final stops = player.stops;
      final handle = await player.handle;
      final transition = player.onQueueTransition.first;
      await player.setNextPlan(
        PlaybackPlan(url: '${directory.path}/1.mp4', decryptionKey: keys[1]),
        tag: 'episode-2',
      );
      expect(player.state.playlist.medias, hasLength(2));
      expect(await player.getProperty('prefetch-playlist'), 'no');
      await player.play();
      expect(await transition.timeout(const Duration(seconds: 5)), (
        tag: 'episode-2',
        auto: true,
      ));
      await until(() => player.state.completed);
      expect(player.awaitingQueuedPosition, isFalse);
      expect(await player.handle, handle);
      expect(player.state.playlist.index, 1);
      expect(player.opens, 1);
      expect(player.stops, stops);
      expect(errors, isEmpty, reason: errors.join('\n'));
    },
    skip: !enabled,
  );

  test(
    'manual advancement, pruning and cancellation preserve current media',
    () async {
      final player = create();
      addTearDown(player.dispose);
      await open(player);
      await player.setNextPlan(
        PlaybackPlan(url: '${directory.path}/1.mp4', decryptionKey: keys[1]),
        tag: 'episode-2',
      );
      final transition = player.onQueueTransition.first;
      expect(await player.advanceNextItem(), isTrue);
      expect(await transition.timeout(const Duration(seconds: 5)), (
        tag: 'episode-2',
        auto: false,
      ));
      await player.pause();
      await player.setNextPlan(
        PlaybackPlan(url: '${directory.path}/0.mp4', decryptionKey: keys[0]),
        tag: 'episode-3',
      );
      expect(player.state.playlist.medias, hasLength(2));
      expect(player.state.playlist.index, 0);
      await player.clearNextItem();
      expect(player.state.playlist.medias, hasLength(1));
      expect(player.state.playlist.medias.single.uri, endsWith('/1.mp4'));
      expect(player.hasQueuedNext, isFalse);
      expect(await player.advanceNextItem(), isFalse);
    },
    skip: !enabled,
  );

  test(
    'session preloads and queues with mpv one-second demuxer read ahead',
    () async {
      final store = await openStore();
      final native = create();
      await native.setProperty('cache', 'no');
      final player = Player(platformPlayer: native);
      final repository = _QueueRepository(
        PlaybackPlan(url: '${directory.path}/long.mp4', session: 'first'),
        PlaybackPlan(
          url: '${directory.path}/1.mp4',
          session: 'second',
          decryptionKey: keys[1],
          prefetchedBytes: 4096,
        ),
      );
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(drama('queue'), count: 2),
        player: player,
        index: 0,
        position: 4,
      );
      addTearDown(() async {
        session.dispose();
        await PlaybackSession.disposeForAppExit();
      });
      await until(() => native.hasQueuedNext);
      expect(
        native.state.buffer - native.state.position,
        lessThan(const Duration(seconds: 3)),
      );
      expect(repository.preloadCalls, 1);
      expect(
        repository.diagnostics.any(
          (line) => line.contains('prefetched_bytes=4096'),
        ),
        isTrue,
      );
      await until(() => session.index == 1);
      expect(native.opens, 1);
      expect(
        repository.diagnostics.any(
          (line) => line.contains('queue transition index=1 auto=true'),
        ),
        isTrue,
      );
    },
    skip: !enabled,
  );

  test('queued HTTP media uses its own headers, including commas', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final received = <String, String?>{};
    final bytes = await File('${directory.path}/plain.mp4').readAsBytes();
    server.listen((request) async {
      received[request.uri.path] = request.headers.value('X-Episode');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });
    final player = create();
    addTearDown(() async {
      await player.dispose();
      await server.close(force: true);
    });
    await player.setProperty('cache-on-disk', 'no');
    final base = 'http://127.0.0.1:${server.port}';
    await player.open(
      Media('$base/first.mp4', httpHeaders: {'X-Episode': 'first'}),
      play: false,
    );
    await until(() => player.state.duration > Duration.zero);
    final transition = player.onQueueTransition.first;
    await player.setNextItem(
      '$base/next.mp4',
      headers: {'X-Episode': 'next,episode'},
      tag: 'next',
    );
    await player.play();
    await transition.timeout(const Duration(seconds: 5));
    await until(() => player.state.completed);
    expect(received['/first.mp4'], 'first');
    expect(received['/next.mp4'], 'next,episode');
  }, skip: !enabled);
}
