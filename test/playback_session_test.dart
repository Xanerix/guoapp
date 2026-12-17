import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:duanju_app/drama_skip_range.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_preloader.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _PlaybackRepository extends FakeRepository {
  _PlaybackRepository({this.planBuilder});

  final PlaybackPlan Function(int episode, int session, int route)? planBuilder;
  final resolved = <({int episode, int quality})>[];
  final released = <String>[];
  final preloaded = <int>[];
  var fallbacks = 0;
  var resolveFailure = '';
  AppFailure? preloadFailure;
  var _sessions = 0;

  PlaybackPlan _plan({int episode = 0, int route = 0}) {
    _sessions++;
    if (planBuilder case final build?) {
      return build(episode, _sessions, route);
    }
    return PlaybackPlan(
      url: 'https://media.test/$_sessions.m3u8',
      decryptedUrl: 'https://media.test/$_sessions.m3u8?decrypt=1',
      session: 'session-$_sessions',
      routeIndex: route,
      routeCount: 2,
      quality: 1080,
      qualities: const [1080, 720],
    );
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    resolved.add((episode: episode.number, quality: quality));
    if (resolveFailure.isNotEmpty) throw AppFailure(resolveFailure);
    return _plan(episode: episode.number);
  }

  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async {
    fallbacks++;
    return _plan(route: current.routeIndex + 1);
  }

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async {
    preloaded.add(episode.number);
    if (preloadFailure case final failure?) throw failure;
    return _plan(episode: episode.number);
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

final _show = drama('show', title: '测试剧');

class _SlowDisposalPlayer extends FakePlayer {
  final readyToDispose = Completer<void>();

  @override
  Future<void> dispose() async {
    await readyToDispose.future;
    await super.dispose();
  }
}

class _BufferPlayer extends FakePlayer {
  final _buffer = StreamController<Duration>.broadcast(sync: true);
  final _playing = StreamController<bool>.broadcast(sync: true);
  final _completed = StreamController<bool>.broadcast(sync: true);
  final _position = StreamController<Duration>.broadcast(sync: true);
  final _duration = StreamController<Duration>.broadcast(sync: true);
  final _error = StreamController<String>.broadcast(sync: true);
  final _buffering = StreamController<bool>.broadcast(sync: true);

  late final PlayerStream _stream = PlayerStream(
    const Stream.empty(),
    _playing.stream,
    _completed.stream,
    _position.stream,
    _duration.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _buffering.stream,
    const Stream.empty(),
    _buffer.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _error.stream,
  );

  @override
  PlayerStream get stream => _stream;

  void emitBuffer(Duration buffer) {
    state = state.copyWith(buffer: buffer);
    _buffer.add(buffer);
  }

  @override
  void progress(Duration position, {Duration? duration}) {
    state = state.copyWith(
      position: position,
      duration: duration ?? state.duration,
    );
    if (duration != null) _duration.add(duration);
    _position.add(position);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    await super.open(playable, play: play);
    _playing.add(play);
  }
}

Future<(PlaybackSession, FakePlayer)> _open(
  _PlaybackRepository repository,
  LocalStore store, {
  int index = 0,
  double position = 0,
  FakePlayer? standby,
  bool autoplay = true,
}) async {
  final player = FakePlayer();
  final session = PlaybackSession(
    repository: repository,
    store: store,
    detail: dramaDetail(_show, count: 3),
    player: player,
    standby: standby,
    index: index,
    position: position,
    autoplay: autoplay,
  );
  addTearDown(() {
    if (_closed.add(session)) session.dispose();
  });
  await pumpEventQueue();
  return (session, player);
}

final _closed = <PlaybackSession>{};

void _close(PlaybackSession session) {
  _closed.add(session);
  session.dispose();
}

Duration _seconds(num value) => Duration(milliseconds: (value * 1000).round());

Future<void> _settle(FakePlayer player) async {
  player.state = player.state.copyWith(buffer: _seconds(80));
  player.progress(_seconds(60), duration: _seconds(100));
  await Future<void>.delayed(const Duration(milliseconds: 700));
  await pumpEventQueue();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('blocked words saved elsewhere reach the playing session', () async {
    final store = await openStore();
    final (session, _) = await _open(_PlaybackRepository(), store);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(danmakuWords: const ['剧透']),
    );
    expect(session.danmaku.blockedWords, ['剧透']);
  });

  test('opens the episode at the resume position and saves progress', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 30,
    );

    expect(session.ready, isTrue);
    expect(session.episode.number, 2);
    expect(repository.resolved.single, (episode: 2, quality: 0));
    expect(player.opened.single.uri, 'https://media.test/1.m3u8');
    expect(player.opened.single.start, _seconds(30));
    expect(player.rates, [1.0]);
    expect(session.qualityLabel, '自动（1080P）');

    player.progress(_seconds(40), duration: _seconds(100));
    await session.saveProgress();
    final watch = store.watched(_show.id)!;
    expect(watch.episode, 2);
    expect(watch.position, 40);
    expect(watch.duration, 100);
  });

  test('a finished episode moves on to the next one', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, isNull);
    expect(repository.released, contains('session-1'));
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('the last episode stops at its end instead of looping', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store, index: 2);

    player.progress(_seconds(99.5), duration: _seconds(100));
    player.finish();
    await pumpEventQueue();

    expect(session.index, 2);
    expect(player.opened, hasLength(1));
    expect(store.watched(_show.id)!.episode, 3);
  });

  test('a player error switches to the other route at the same spot', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(20), duration: _seconds(100));
    player.fail('connection reset by https://media.test/1.m3u8?token=x');
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    await pumpEventQueue();

    expect(repository.fallbacks, 1);
    expect(repository.resolved, hasLength(1));
    expect(player.opened, hasLength(2));
    expect(player.opened.last.start, _seconds(20));
    expect(session.ready, isTrue);
    expect(repository.released, contains('session-1'));
  });

  test('a quality change is saved and reloads where it was', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(15), duration: _seconds(100));
    await session.setQuality(720);

    expect(store.playbackPreferences.quality, 720);
    expect(repository.resolved.last, (episode: 1, quality: 720));
    expect(player.opened.last.start, _seconds(15));
    expect(session.qualityLabel, '720P');
  });

  test('speed changes are saved and applied unless boosting', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    await session.setSpeed(1.5);
    expect(store.playbackPreferences.speed, 1.5);
    expect(player.rates.last, 1.5);

    session.beginBoost();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.boosting, isTrue);
    expect(player.rates.last, 2);
    expect(session.endBoost(), isTrue);
    await pumpEventQueue();
    expect(player.rates.last, 1.5);
    expect(session.endBoost(), isFalse);
  });

  test('a volume change while paused flushes audio before resuming', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(12), duration: _seconds(100));
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.state.playing, isFalse);

    expect(session.toggleMute(), 0);
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, [_seconds(12)]);
    expect(player.state.playing, isTrue);

    session.togglePlayback();
    session.togglePlayback();
    await pumpEventQueue();
    expect(player.seeks, hasLength(1));
  });

  test('a failed resolve shows the reason and retry loads again', () async {
    final repository = _PlaybackRepository()..resolveFailure = '站源暂时不可用';
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    expect(session.ready, isFalse);
    expect(session.error, '站源暂时不可用');
    expect(player.opened, isEmpty);

    repository.resolveFailure = '';
    await session.retry();
    expect(session.error, isNull);
    expect(session.ready, isTrue);
    expect(player.opened, hasLength(1));
  });

  test('restarting after a failure opens the same episode from zero', () async {
    final repository = _PlaybackRepository()..resolveFailure = '播放地址暂不可用';
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      index: 1,
      position: 35,
    );
    expect(session.currentPosition, 35);
    expect(session.error, isNotNull);

    repository.resolveFailure = '';
    await session.retryFromStart();
    expect(repository.resolved.last.episode, 2);
    expect(player.opened.single.start, isNull);
    expect(session.currentPosition, 0);
  });

  test('switching users pauses and stops recording progress', () async {
    final repository = _PlaybackRepository();
    final store = await openStore(viewerPreferences);
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(30), duration: _seconds(100));
    await store.switchProfile('viewer');
    await pumpEventQueue();

    expect(player.state.playing, isFalse);
    await session.saveProgress();
    expect(store.watched(_show.id), isNull);
    expect(() => session.setSpeed(2), throwsStateError);
  });

  test('closing saves progress and releases the session and player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.progress(_seconds(50), duration: _seconds(100));
    _close(session);
    await pumpEventQueue();

    expect(store.watched(_show.id)!.position, 50);
    expect(repository.released, contains('session-1'));
    expect(player.disposed, isTrue);
  });

  test(
    'macOS and Linux exit waits for a closing session and disposes an open session',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final standby = _SlowDisposalPlayer();
      final (closingSession, _) = await _open(
        repository,
        store,
        standby: standby,
      );
      final (_, openPlayer) = await _open(repository, store);

      _close(closingSession);
      var readyToExit = false;
      final exit = PlaybackSession.disposeForAppExit().then((_) {
        readyToExit = true;
      });
      try {
        await pumpEventQueue();
        expect(openPlayer.disposed, isTrue);
        expect(readyToExit, isFalse);
      } finally {
        standby.readyToDispose.complete();
        await exit;
      }
      expect(standby.disposed, isTrue);
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );

  test('video size sets the aspect ratio', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.resize(1920, 1080);
    expect(session.aspectRatio, closeTo(16 / 9, .001));
    expect(
      videoDisplaySize(const VideoParams(w: 1920, h: 1080, rotate: 90)),
      const Size(1080, 1920),
    );
  });

  test('a paused preopen records nothing until it starts', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(
      repository,
      store,
      position: 30,
      autoplay: false,
    );

    expect(player.opened.single.start, _seconds(30));
    expect(player.state.playing, isFalse);
    player.progress(_seconds(31), duration: _seconds(100));
    await session.saveProgress();
    expect(store.watched(_show.id), isNull);

    session.start(0, position: 30);
    await pumpEventQueue();
    expect(player.state.playing, isTrue);
    expect(player.opened, hasLength(1));
    await session.saveProgress();
    expect(store.watched(_show.id)!.position, 31);
  });

  test(
    'starting a different episode than the preopened one loads it',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(
        repository,
        store,
        position: 30,
        autoplay: false,
      );

      session.start(2);
      await pumpEventQueue();

      expect(session.index, 2);
      expect(repository.resolved.last.episode, 3);
      expect(player.opened.last.start, isNull);
      expect(player.state.playing, isTrue);
    },
  );

  testWidgets('next episode preload respects the native retry deadline', (
    tester,
  ) async {
    final repository = _PlaybackRepository();
    var now = DateTime.utc(2026, 12, 1);
    final retryAt = now.add(const Duration(minutes: 2));
    repository.preloadFailure = AppFailure('站源限流', retryAt: retryAt);
    final preloader = PlaybackPreloader(repository, now: () => now);
    addTearDown(preloader.dispose);
    final episode = dramaDetail(_show, count: 2).episodes.last;

    Future<void> prepare() async {
      preloader.prepare(_show, episode);
      await tester.pump(const Duration(seconds: 1));
    }

    await prepare();
    now = retryAt.subtract(const Duration(seconds: 1));
    await prepare();
    expect(repository.preloaded, [2]);

    repository.preloadFailure = null;
    now = retryAt;
    await prepare();
    expect(repository.preloaded, [2, 2]);
    expect(preloader.ready, isTrue);
  });

  test('the next episode waits paused in the standby player', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);

    await _settle(player);

    expect(repository.preloaded, [2]);
    expect(session.standbyIndex, 1);
    expect(identical(session.standby, standby), isTrue);
    expect(standby.opened.single.uri, 'https://media.test/2.m3u8');
    expect(standby.state.playing, isFalse);

    player.finish();
    await pumpEventQueue();

    expect(session.index, 1);
    expect(identical(session.player, standby), isTrue);
    expect(standby.state.playing, isTrue);
    expect(standby.opened, hasLength(1));
    expect(repository.resolved, hasLength(1));
    expect(player.stops, greaterThan(0));
    expect(repository.released, contains('session-1'));
    expect(session.standbyIndex, -1);
  });

  test('jumping elsewhere drops the waiting next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    await session.play(2);

    expect(identical(session.player, player), isTrue);
    expect(session.standbyIndex, -1);
    expect(standby.stops, greaterThan(0));
    expect(repository.released, contains('session-2'));
    expect(repository.resolved.last.episode, 3);
  });

  test('a locked boost survives pausing and switching episodes', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.setBoostLocked(true);
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.togglePlayback();
    await pumpEventQueue();
    expect(session.boosting, isTrue);

    await session.play(1);
    expect(player.rates.last, 2);
    expect(session.boostLocked, isTrue);

    session.setBoostLocked(false);
    await pumpEventQueue();
    expect(player.rates.last, 1);
    expect(session.boosting, isFalse);
  });

  test('holding boosts at once and letting go restores the speed', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 2);

    session.endBoost();
    await pumpEventQueue();
    expect(player.rates.last, 1);

    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(boostSpeed: 3),
    );
    session.holdBoost();
    await pumpEventQueue();
    expect(player.rates.last, 3);
  });

  test(
    'the next episode opens near the end and keeps loading while paused',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        standby: standby,
      );

      session.togglePlayback();
      player.state = player.state.copyWith(buffer: _seconds(24));
      player.progress(_seconds(20), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);
      expect(session.standbyIndex, -1);

      player.state = player.state.copyWith(buffer: _seconds(64));
      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(player.state.playing, isFalse);
      expect(session.standbyIndex, 1);
    },
  );

  test('a paused preopen does not open the next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(
      repository,
      store,
      standby: standby,
      autoplay: false,
    );

    await _settle(player);

    expect(repository.preloaded, isEmpty);
    expect(session.standbyIndex, -1);
  });

  test('switching to the waiting episode swaps players at once', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final standby = FakePlayer();
    final (session, player) = await _open(repository, store, standby: standby);
    await _settle(player);

    final switching = session.play(1);

    expect(identical(session.player, standby), isTrue);
    expect(session.ready, isTrue);
    expect(session.paused, isFalse);
    await switching;
    expect(standby.state.playing, isTrue);
    expect(store.watched(_show.id)!.episode, 1);
  });

  test('only buffering that lasts counts as stalled', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    player.buffer(false);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(session.stalled, isFalse);

    player.buffer(true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(session.stalled, isTrue);
    player.buffer(false);
    expect(session.stalled, isFalse);
  });

  test(
    'paused changes notify listeners on toggle, end, and background',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store, index: 2);
      final states = <bool>[];
      session.addListener(() => states.add(session.paused));

      session.togglePlayback();
      expect(session.paused, isTrue);
      expect(states, [true]);

      session.togglePlayback();
      expect(session.paused, isFalse);
      expect(states, [true, false]);

      player.progress(_seconds(100), duration: _seconds(100));
      player.finish();
      expect(session.paused, isTrue);
      expect(states, [true, false, true]);

      session.start(2);
      expect(session.paused, isFalse);
      expect(states, [true, false, true, false]);

      session.setForeground(false);
      expect(session.paused, isTrue);
      expect(states, [true, false, true, false, true]);
    },
  );

  test(
    'seamless queue player uses decrypted url and auto-transitions without reopen',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(player.opened.single.uri, 'https://media.test/1.m3u8?decrypt=1');

      await _settle(player);
      expect(platform.queued, hasLength(1));
      expect(platform.queued.single.url, 'https://media.test/2.m3u8?decrypt=1');
      final tag = platform.queued.single.tag;

      platform.emitTransition(tag, auto: true);
      await pumpEventQueue();

      expect(session.index, 1);
      expect(session.ready, isTrue);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('session-1'));
      expect(store.watched(_show.id)!.episode, 1);
    },
  );

  test(
    'seamless queue player falls back to the native player on failure',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final fallback = FakePlayer();
      var created = 0;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        nativeFallback: () {
          created++;
          return fallback;
        },
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      player.fail('decoder init failed');
      await pumpEventQueue();

      expect(created, 1);
      expect(session.player, same(fallback));
      expect(player.disposed, isTrue);
      expect(fallback.opened, hasLength(1));
      expect(fallback.opened.single.uri, 'https://media.test/1.m3u8');
      expect(fallback.state.volume, store.playerVolume.clamp(1.0, 100.0));

      fallback.fail('another error');
      await pumpEventQueue();
      expect(created, 1);
    },
  );

  test(
    'failed queue append backs off and a new episode resets the backoff',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform()
        ..enqueueError = StateError('append failed');
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() {
        session.dispose();
      });
      await pumpEventQueue();
      await _settle(player);
      expect(repository.preloaded, hasLength(1));
      player.progress(_seconds(61), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(repository.preloaded, hasLength(1));
      expect(repository.released, contains('session-2'));
      await session.play(1);
      await _settle(player);
      expect(repository.preloaded, hasLength(2));
    },
  );

  test(
    'seamless queue player advances queued next episode on manual next',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      expect(platform.queued, hasLength(1));
      await session.next();
      await pumpEventQueue();

      expect(platform.advanceCalls, 1);
      expect(session.index, 1);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('session-1'));
    },
  );

  test(
    'sleep at episode end clears queued next episode on seamless player',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      expect(platform.queued, hasLength(1));
      session.setSleepTimer(episodeEnd: true);
      await pumpEventQueue();

      expect(platform.clearCalls, greaterThanOrEqualTo(1));
      expect(platform.queued, isEmpty);
      expect(repository.released, contains('session-2'));
    },
  );

  test(
    'toggling background playback saves preference and keeps playing in background',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final player = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();
      await _settle(player);

      var notifications = 0;
      session.addListener(() => notifications++);

      expect(session.backgroundPlayback, isFalse);
      await session.setBackgroundPlayback(true);
      expect(session.backgroundPlayback, isTrue);
      expect(store.playbackPreferences.backgroundPlayback, isTrue);
      expect(notifications, greaterThan(0));

      session.setForeground(false);
      expect(session.paused, isFalse);
      expect(player.state.playing, isTrue);

      session.setForeground(true);
      await session.setBackgroundPlayback(false);
      expect(session.backgroundPlayback, isFalse);
      expect(store.playbackPreferences.backgroundPlayback, isFalse);

      session.setForeground(false);
      expect(session.paused, isTrue);
      expect(player.state.playing, isFalse);
    },
  );

  test(
    'audio detection clears when a video track, video params, episode switch, or engine fallback arrives',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.setTracks(hasVideo: true, hasAudio: true);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.resize(1080, 1920);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      await session.play(1);
      expect(session.audio, isFalse);

      player.setTracks(hasAudio: true);
      expect(session.audio, isTrue);

      player.fail('UNSUPPORTED_VIDEO_TRACK: video/hevc');
      await pumpEventQueue();
      expect(session.player, same(fallback));
      expect(session.audio, isFalse);
    },
  );

  test('open failure records the stage and stack without secrets', () async {
    final store = await openStore();
    final repository = _PlaybackRepository(
      planBuilder: (_, _, _) => const PlaybackPlan(
        url: 'http://127.0.0.1:63054/private?token=hidden',
        decryptionKey: 'secret-key',
        headers: {'X-Auth': 'secret-header'},
      ),
    );
    final player = FakePlayer()
      ..openError = StateError(
        'loadlist failed http://127.0.0.1:63054/private?token=hidden '
        'secret-key secret-header\nAuthorization: Bearer private-token',
      );
    final before = DiaryService.entries.length;
    final session = PlaybackSession(
      repository: repository,
      store: store,
      detail: dramaDetail(_show),
      player: player,
      index: 0,
    );
    addTearDown(session.dispose);
    await pumpEventQueue();
    if (Platform.isWindows) {
      for (var i = 0; i < 100; i++) {
        if (DiaryService.entries.last.contains('Windows 临时目录')) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(DiaryService.entries.last, contains('Windows 临时目录读写正常'));
    }
    final log = DiaryService.entries.skip(before).join('\n');
    expect(log, contains('stage=player.open target=loopback port=63054'));
    expect(log, contains('StateError: Bad state: loadlist failed'));
    expect(log, contains('FakePlayer.open'));
    expect(log, isNot(matches('private|hidden|secret|127.0.0.1')));
  });

  test('open failure omits file paths and respects incognito mode', () async {
    final store = await openStore();
    final (session, player) = await _open(_PlaybackRepository(), store);
    player.openError = const FileSystemException(
      'Cannot create file',
      r'C:\Users\private-user\Temp\playlist',
      OSError('Access denied', 5),
    );
    await session.play(0);
    final log = DiaryService.entries.last;
    expect(log, contains('FileSystemException: Cannot create file'));
    expect(log, contains('Access denied'));
    expect(log, isNot(contains('private-user')));
    await store.setIncognitoBrowse('all');
    final before = DiaryService.fullText;
    await session.play(0);
    expect(DiaryService.fullText, before);
  });

  test(
    'open exception on seamless queue player falls back and clears loading',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()
        ..platform = platform
        ..openError = StateError('ExoPlayer unavailable');
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(session.loading, isFalse);
      expect(session.ready, isTrue);
      expect(session.error, isNull);
      expect(fallback.opened, hasLength(1));
      expect(fallback.opened.single.uri, 'https://media.test/1.m3u8');
      expect(player.disposed, isTrue);
    },
  );

  test(
    'fallback opens the current episode even when autoplay is disabled',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()
        ..platform = platform
        ..openError = StateError('ExoPlayer unavailable');
      final fallback = FakePlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        nativeFallback: () => fallback,
        index: 0,
        autoplay: false,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      expect(session.player, same(fallback));
      expect(session.ready, isTrue);
      expect(fallback.opened, hasLength(1));
      expect(fallback.state.playing, isFalse);
    },
  );

  test(
    'unexpected position drop to near zero preserves resume position, saved progress, and relative seeks',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(120), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 120);
      expect(store.watched(_show.id)!.position, 120);

      player.progress(_seconds(0.5), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 120);
      expect(store.watched(_show.id)!.position, 120);

      final target = session.seekBy(10);
      await pumpEventQueue();
      expect(target, _seconds(130));
      expect(player.seeks.last, _seconds(130));

      player.progress(_seconds(130), duration: _seconds(600));
      expect(await session.seekTo(_seconds(5)), isTrue);
      player.progress(_seconds(5), duration: _seconds(600));
      await session.saveProgress();
      expect(session.currentPosition, 5);
      expect(store.watched(_show.id)!.position, 5);
    },
  );

  test(
    'local episodes reuse seamless queue transitions without buffer ahead or loading flicker',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: '/downloads/ep$episode.mp4',
          decryptedUrl: episode == 2
              ? 'http://127.0.0.1:8080/local-cenc-$episode'
              : '',
          session: 'local-$session',
          local: true,
          quality: 1080,
        ),
      );
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() async {
        session.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      var sawLoading = false;
      session.addListener(() {
        if (session.loading) sawLoading = true;
      });

      expect(session.local, isTrue);
      expect(player.opened.single.uri, '/downloads/ep1.mp4');

      player.buffer(true);
      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);

      player.buffer(false);
      player.progress(_seconds(98), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);
      expect(platform.queued, hasLength(1));
      expect(platform.queued.single.url, 'http://127.0.0.1:8080/local-cenc-2');
      final firstTag = platform.queued.single.tag;

      platform.emitTransition(firstTag, auto: true);
      await pumpEventQueue();

      expect(session.index, 1);
      expect(session.local, isTrue);
      expect(session.ready, isTrue);
      expect(sawLoading, isFalse);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('local-1'));

      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2, 3]);
      expect(platform.queued.last.url, '/downloads/ep3.mp4');

      await session.next();
      await pumpEventQueue();

      expect(platform.advanceCalls, 1);
      expect(session.index, 2);
      expect(session.ready, isTrue);
      expect(sawLoading, isFalse);
      expect(player.opened, hasLength(1));
      expect(repository.released, contains('local-2'));
    },
  );

  test(
    'local episodes preopen on standby player without buffer ahead and swap cleanly',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: '/downloads/ep$episode.mp4',
          session: 'local-$session',
          local: true,
          quality: 1080,
        ),
      );
      final store = await openStore();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        standby: standby,
      );

      var sawLoading = false;
      session.addListener(() {
        if (session.loading) sawLoading = true;
      });

      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);
      expect(session.standbyIndex, 1);
      expect(standby.opened.single.uri, '/downloads/ep2.mp4');

      player.finish();
      await pumpEventQueue();

      expect(session.index, 1);
      expect(identical(session.player, standby), isTrue);
      expect(standby.state.playing, isTrue);
      expect(sawLoading, isFalse);
      expect(repository.resolved, hasLength(1));
      expect(repository.released, contains('local-1'));
    },
  );

  test(
    'local episode on single player preloads next episode without buffer ahead',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: '/downloads/ep$episode.mp4',
          session: 'local-$session',
          local: true,
          quality: 1080,
        ),
      );
      final store = await openStore();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(60), duration: _seconds(100));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);

      await session.next();
      expect(session.index, 1);
      expect(repository.resolved, hasLength(1));
      expect(player.opened.last.uri, '/downloads/ep2.mp4');
    },
  );

  test(
    'health timer runs only during active foreground playback',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final (session, player) = await _open(repository, store, index: 2);

      expect(session.healthTimerActive, isTrue);

      session.togglePlayback();
      expect(session.healthTimerActive, isFalse);

      session.togglePlayback();
      expect(session.healthTimerActive, isTrue);

      session.setForeground(false);
      expect(session.healthTimerActive, isFalse);

      session.setForeground(true);
      expect(session.healthTimerActive, isFalse);

      session.start(2);
      expect(session.healthTimerActive, isTrue);

      player.progress(_seconds(100), duration: _seconds(100));
      player.finish();
      expect(session.healthTimerActive, isFalse);

      repository.resolveFailure = '播放失败';
      await session.retryFromStart();
      expect(session.healthTimerActive, isFalse);

      _close(session);
      await pumpEventQueue();
      expect(session.healthTimerActive, isFalse);
    },
  );

  test(
    'buffer updates trigger preload without re-syncing danmaku',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, session, _) => PlaybackPlan(
          url: 'https://media.test/$session.m3u8',
          session: 'session-$session',
          danmakuId: 'dm-$episode',
        ),
      );
      final store = await openStore();
      final player = _BufferPlayer();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() {
        if (_closed.add(session)) session.dispose();
      });
      await pumpEventQueue();

      player.progress(_seconds(60), duration: _seconds(100));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);

      var danmakuNotifications = 0;
      session.danmaku.addListener(() => danmakuNotifications++);

      player.emitBuffer(_seconds(75));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();

      expect(repository.preloaded, [2]);
      expect(danmakuNotifications, 0);
    },
  );

  test(
    'autoAdvance disabled stops on completion and skips queueing next episode',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(autoAdvance: false),
      );

      final (session, player) = await _open(repository, store);
      player.progress(_seconds(100), duration: _seconds(100));
      player.finish();
      await pumpEventQueue();

      expect(session.index, 0);
      expect(player.state.playing, isFalse);
      expect(repository.resolved, hasLength(1));

      final queueRepository = _PlaybackRepository();
      final platform = FakeSeamlessPlatform();
      final queuePlayer = FakePlayer()..platform = platform;
      final queueSession = PlaybackSession(
        repository: queueRepository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: queuePlayer,
        index: 0,
      );
      addTearDown(() async {
        queueSession.dispose();
        await pumpEventQueue();
      });
      await pumpEventQueue();

      await _settle(queuePlayer);

      expect(queueRepository.preloaded, isEmpty);
      expect(platform.queued, isEmpty);
    },
  );

  test('preload disabled skips preloading next episode', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    await store.setPlaybackPreferences(
      const PlaybackPreferences(preload: false),
    );
    final (session, player) = await _open(repository, store);

    await _settle(player);

    expect(repository.preloaded, isEmpty);
    expect(session.ready, isTrue);
  });

  test(
    'updating speed or videoFit in PlaybackSession preserves autoAdvance and preload',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      await store.setPlaybackPreferences(
        const PlaybackPreferences(autoAdvance: false, preload: false),
      );
      final (session, _) = await _open(repository, store);

      await session.setSpeed(1.5);
      await session.setVideoFit(VideoFit.crop);

      expect(store.playbackPreferences.speed, 1.5);
      expect(store.playbackPreferences.videoFit, VideoFit.crop);
      expect(store.playbackPreferences.autoAdvance, isFalse);
      expect(store.playbackPreferences.preload, isFalse);
    },
  );

  group('skip intro and outro', () {
    test('new episode skips intro and emits notice without overriding resume position', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 90),
      );
      final repository = _PlaybackRepository();
      final (session, player) = await _open(repository, store);

      expect(player.opened.single.start, _seconds(90));
      expect(session.skipNotice.value?.message, '已跳过片头');

      final resumedRepository = _PlaybackRepository();
      final (resumed, resumedPlayer) = await _open(
        resumedRepository,
        store,
        position: 240,
      );
      expect(resumedPlayer.opened.single.start, _seconds(240));
      expect(resumed.skipNotice.value, isNull);
    });

    test('start(index, position: 0) reuses preopened session without reopening', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 60),
      );
      final repository = _PlaybackRepository();
      final (session, player) = await _open(
        repository,
        store,
        autoplay: false,
      );
      expect(player.opened, hasLength(1));
      expect(player.opened.single.start, _seconds(60));
      expect(session.skipNotice.value, isNull);

      session.start(0, position: 0);
      await pumpEventQueue();

      expect(player.opened, hasLength(1));
      expect(player.state.playing, isTrue);
      expect(session.takePendingSkipNotice(), '已跳过片头');
      expect(session.takePendingSkipNotice(), isNull);
    });

    test('retryFromStart plays from zero without applying intro skip', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 75),
      );
      final repository = _PlaybackRepository();
      final (session, player) = await _open(repository, store);
      expect(player.opened.last.start, _seconds(75));

      await session.retryFromStart();
      expect(player.opened.last.start, isNull);
    });

    test('short episode falls back to zero on duration and completion without early_completion', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 90),
      );
      final repository = _PlaybackRepository();
      final (session, player) = await _open(repository, store);
      expect(player.opened.single.start, _seconds(90));

      player.progress(_seconds(90), duration: _seconds(95));
      await pumpEventQueue();
      expect(player.seeks, [Duration.zero]);
      expect(repository.fallbacks, 0);

      final repository2 = _PlaybackRepository();
      final (session2, player2) = await _open(repository2, store);
      player2.state = player2.state.copyWith(
        duration: _seconds(92),
        position: _seconds(90),
      );
      player2.finish();
      await pumpEventQueue();

      expect(session2.index, 0);
      expect(player2.opened, hasLength(2));
      expect(player2.opened.last.start, isNull);
      expect(repository2.fallbacks, 0);
    });

    test('reaches outro trigger and advances next episode with notice', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 30, outroSeconds: 60),
      );
      final repository = _PlaybackRepository();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(100), duration: _seconds(300));
      await pumpEventQueue();
      expect(session.index, 0);

      player.progress(_seconds(240), duration: _seconds(300));
      await pumpEventQueue();

      expect(session.index, 1);
      expect(session.skipNotice.value?.message, '已跳过片尾并跳过片头');
      expect(player.opened.last.start, _seconds(30));
    });

    test('seeking into outro does not force advance until returning to main content', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(outroSeconds: 60),
      );
      final repository = _PlaybackRepository();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(100), duration: _seconds(300));
      await session.seekTo(_seconds(250));
      player.progress(_seconds(201), duration: _seconds(300));
      player.progress(_seconds(255), duration: _seconds(300));
      await pumpEventQueue();
      expect(session.index, 0);

      await session.seekTo(_seconds(200));
      player.progress(_seconds(200), duration: _seconds(300));
      player.progress(_seconds(240), duration: _seconds(300));
      await pumpEventQueue();
      expect(session.index, 1);
      expect(session.skipNotice.value?.message, '已跳过片尾');
    });

    test('setting outro at current tail position does not immediately cut current episode', () async {
      final store = await openStore();
      final repository = _PlaybackRepository();
      final (session, player) = await _open(repository, store);

      player.progress(_seconds(250), duration: _seconds(300));
      final captured = session.captureOutroSeconds();
      expect(captured, 50);
      await session.setOutroSeconds(captured!);

      player.progress(_seconds(252), duration: _seconds(300));
      await pumpEventQueue();
      expect(session.index, 0);
    });

    test('does not force skip outro on last episode, autoAdvance off, or sleepAtEpisodeEnd', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(outroSeconds: 60),
      );

      final (lastEp, lastPlayer) = await _open(
        _PlaybackRepository(),
        store,
        index: 2,
      );
      lastPlayer.progress(_seconds(100), duration: _seconds(300));
      lastPlayer.progress(_seconds(245), duration: _seconds(300));
      await pumpEventQueue();
      expect(lastEp.index, 2);

      final (sleepEp, sleepPlayer) = await _open(_PlaybackRepository(), store);
      sleepEp.setSleepTimer(episodeEnd: true);
      sleepPlayer.progress(_seconds(100), duration: _seconds(300));
      sleepPlayer.progress(_seconds(245), duration: _seconds(300));
      await pumpEventQueue();
      expect(sleepEp.index, 0);

      await store.setPlaybackPreferences(
        const PlaybackPreferences(autoAdvance: false),
      );
      final (noAuto, noAutoPlayer) = await _open(_PlaybackRepository(), store);
      noAutoPlayer.progress(_seconds(100), duration: _seconds(300));
      noAutoPlayer.progress(_seconds(245), duration: _seconds(300));
      await pumpEventQueue();
      expect(noAuto.index, 0);
    });

    test('changing intro drops standby and queued next episode and requeues with new start', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 30),
      );

      final standby = FakePlayer();
      final standbyRepo = _PlaybackRepository();
      final (standbySession, standbyMain) = await _open(
        standbyRepo,
        store,
        standby: standby,
      );
      await _settle(standbyMain);
      expect(standbySession.standbyIndex, 1);
      expect(standby.opened.last.start, _seconds(30));

      await standbySession.setIntroSeconds(60);
      expect(standbySession.standbyIndex, -1);
      expect(standby.stops, greaterThanOrEqualTo(1));

      final queueRepo = _PlaybackRepository();
      final platform = FakeSeamlessPlatform();
      final queuePlayer = FakePlayer()..platform = platform;
      final queueSession = PlaybackSession(
        repository: queueRepo,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: queuePlayer,
        index: 0,
      );
      addTearDown(() {
        if (_closed.add(queueSession)) queueSession.dispose();
      });
      await pumpEventQueue();
      await _settle(queuePlayer);
      expect(platform.queued, hasLength(1));
      expect(platform.queued.single.start, _seconds(60));

      await queueSession.setIntroSeconds(45);
      expect(platform.clearCalls, greaterThanOrEqualTo(1));
      expect(platform.queued, isEmpty);
    });

    test('preloads within 45s window before effective outro trigger', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(outroSeconds: 120),
      );
      final repository = _PlaybackRepository();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        store,
        standby: standby,
      );

      player.state = player.state.copyWith(buffer: _seconds(260));
      player.progress(_seconds(130), duration: _seconds(300));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);

      player.progress(_seconds(140), duration: _seconds(300));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(repository.preloaded, [2]);
      expect(session.standbyIndex, 1);
    });

    test('auto queue transition applies queued intro offset and notice', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 45),
      );
      final repository = _PlaybackRepository();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() {
        if (_closed.add(session)) session.dispose();
      });
      await pumpEventQueue();
      await _settle(player);
      expect(platform.queued, hasLength(1));
      final tag = platform.queued.single.tag;
      expect(platform.queued.single.start, _seconds(45));

      player.state = player.state.copyWith(position: Duration.zero);
      platform.emitTransition(tag, auto: true);
      await pumpEventQueue();

      expect(session.index, 1);
      expect(session.currentPosition, 45);
      expect(session.skipNotice.value?.message, '已跳过片头');
    });

    test('stale session cannot write skip range to a switched profile', () async {
      final store = await openStore(viewerPreferences);
      final (session, _) = await _open(_PlaybackRepository(), store);

      await store.switchProfile('viewer');
      await pumpEventQueue();

      await expectLater(session.setIntroSeconds(60), throwsStateError);
      expect(store.dramaSkip(_show.id), DramaSkipRange.none);
    });

    test('queue transition waits for new episode duration before short-episode guard', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(introSeconds: 90),
      );
      final repository = _PlaybackRepository();
      final platform = FakeSeamlessPlatform();
      final player = FakePlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 3),
        player: player,
        index: 0,
      );
      addTearDown(() {
        if (_closed.add(session)) session.dispose();
      });
      await pumpEventQueue();

      player.state = player.state.copyWith(
        duration: _seconds(92),
        buffer: _seconds(92),
      );
      player.progress(_seconds(90), duration: _seconds(92));
      await pumpEventQueue();
      expect(player.seeks, [Duration.zero]);
      player.seeks.clear();

      player.progress(_seconds(70), duration: _seconds(92));
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await pumpEventQueue();
      expect(platform.queued, hasLength(1));
      final tag = platform.queued.single.tag;

      platform.emitTransition(tag, auto: true);
      await pumpEventQueue();
      expect(session.index, 1);
      expect(player.seeks, isEmpty);

      player.progress(_seconds(90), duration: _seconds(300));
      await pumpEventQueue();
      expect(player.seeks, isEmpty);
    });
  });
}
