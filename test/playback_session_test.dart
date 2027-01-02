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
import 'package:duanju_app/playback_recovery.dart';
import 'package:duanju_app/playback_seek_preview.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _ProgressFiles extends MemoryFiles {
  final historyWrites = <bool>[];

  @override
  Future<void> write(String name, Object? value, {bool flush = true}) async {
    if (name.endsWith('/history.json')) historyWrites.add(flush);
    await super.write(name, value, flush: flush);
  }
}

class _PlaybackRepository extends FakeRepository {
  _PlaybackRepository({this.planBuilder});

  final PlaybackPlan Function(int episode, int session, int route)? planBuilder;
  final resolved = <({int episode, int quality})>[];
  final released = <String>[];
  final preloaded = <int>[];
  final queueManagedPreloads = <int>[];
  var fallbacks = 0;
  var resolveFailure = '';
  AppFailure? preloadFailure;
  Completer<PlaybackPlan?>? pendingPreload;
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
    bool queueManaged = false,
  }) async {
    preloaded.add(episode.number);
    if (queueManaged) queueManagedPreloads.add(episode.number);
    if (preloadFailure case final failure?) throw failure;
    if (pendingPreload case final pending?) return pending.future;
    return _plan(episode: episode.number);
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

final _show = drama('show', title: '测试剧');

class _DelayedAdvance extends FakeSeamlessPlatform {
  final pending = Completer<bool>();

  @override
  Future<bool> advanceNextItem({bool play = true}) => pending.future;
}

class _DelayedSeek extends FakePlayer {
  final pending = Completer<void>();

  @override
  Future<void> seek(Duration duration) => pending.future;
}

class _SilentStandby extends FakePlayer {
  @override
  Future<void> play() async {}
}

class _DelayedOpen extends FakePlayer {
  final entered = Completer<void>();
  final proceed = Completer<void>();

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    entered.complete();
    await proceed.future;
    await super.open(playable, play: play);
  }
}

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

  void emitBuffering(bool buffering) {
    state = state.copyWith(buffering: buffering);
    _buffering.add(buffering);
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

Future<(PlaybackSession, _DelayedAdvance)> _queueShortEpisode([
  _PlaybackRepository? repository,
]) async {
  final platform = _DelayedAdvance();
  final player = _BufferPlayer()..platform = platform;
  final session = PlaybackSession(
    repository: repository ?? _PlaybackRepository(),
    store: await openStore(),
    detail: dramaDetail(_show, count: 3),
    player: player,
    index: 0,
  );
  addTearDown(session.dispose);
  await pumpEventQueue();
  player.progress(_seconds(1.5), duration: _seconds(3));
  player.emitBuffer(_seconds(3));
  await pumpEventQueue();
  expect(platform.queued, hasLength(1));
  return (session, platform);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'simultaneous progress saves share one write without losing a seek',
    () async {
      final files = _ProgressFiles();
      final store = await openStore({}, null, files);
      final (session, player) = await _open(_PlaybackRepository(), store);
      player.progress(_seconds(20), duration: _seconds(100));
      await Future.wait([
        session.saveProgress(),
        session.saveProgress(),
        session.saveProgress(quiet: true),
      ]);
      expect(files.historyWrites, [true]);
      expect(store.watched(_show.id)?.position, 20);
      player.progress(_seconds(30), duration: _seconds(100));
      final earlier = session.saveProgress();
      player.progress(_seconds(20), duration: _seconds(100));
      await Future.wait([earlier, session.saveProgress()]);
      expect(files.historyWrites, [true, true, true]);
      expect(store.watched(_show.id)?.position, 20);
      player.progress(_seconds(35), duration: _seconds(100));
      await Future.wait([
        session.saveProgress(quiet: true),
        session.saveProgress(),
      ]);
      expect(files.historyWrites, [true, true, true, false, true]);
    },
  );

  test(
    'clearing an idle preloader is silent and cancels pending work once',
    () {
      final repository = _PlaybackRepository();
      final preloader = PlaybackPreloader(repository);
      addTearDown(preloader.dispose);
      final episode = dramaDetail(_show, count: 2).episodes.last;
      var changes = 0;
      preloader.addListener(() => changes++);
      for (var i = 0; i < 100; i++) {
        preloader.pause();
        preloader.clear();
      }
      expect(changes, 0);
      preloader.prepare(_show, episode);
      preloader.prepare(_show, episode);
      expect(changes, 1);
      preloader.clear();
      preloader.clear();
      expect(changes, 2);
      expect(repository.preloaded, isEmpty);
    },
  );

  test('preloader releases a session with no playable URL', () async {
    final repository = _PlaybackRepository(
      planBuilder: (_, _, _) =>
          const PlaybackPlan(url: '', session: 'unusable'),
    );
    final preloader = PlaybackPreloader(repository);
    addTearDown(preloader.dispose);
    preloader.prepare(_show, dramaDetail(_show, count: 2).episodes.last);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await pumpEventQueue();
    expect(preloader.ready, isFalse);
    expect(preloader.error, isNotEmpty);
    expect(repository.released, ['unusable']);
  });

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

  for (final autoplay in [false, true]) {
    test('honors ${autoplay ? "pause" : "start"} during open', () async {
      final player = _DelayedOpen();
      final session = PlaybackSession(
        repository: _PlaybackRepository(),
        store: await openStore(),
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
        autoplay: autoplay,
      );
      addTearDown(session.dispose);
      await player.entered.future;
      if (autoplay) {
        session.setPlaying(false);
      } else {
        session.start(0);
      }
      player.proceed.complete();
      await pumpEventQueue();
      expect(session.ready, isTrue);
      expect(player.state.playing, !autoplay);
      expect(player.opened, hasLength(1));
    });
  }

  test('dragging issues just one seek and waits for its position', () async {
    final (session, player) = await _open(
      _PlaybackRepository(),
      await openStore(),
    );
    player.progress(_seconds(1), duration: _seconds(100));
    var settled = 0;
    final preview = PlaybackSeekPreview(
      () => session,
      onSettled: () => settled++,
    );
    addTearDown(preview.dispose);
    preview.begin(1000);
    for (var i = 0; i < 120; i++) {
      preview.update(1000 + i * 100.0);
    }
    expect(preview.dragging, isTrue);
    expect(preview.value, 12900);
    expect(player.seeks, isEmpty);
    preview.finish(13000);
    expect(player.seeks, [_seconds(13)]);
    expect(preview.dragging, isFalse);
    player.progress(_seconds(7));
    expect(preview.position, _seconds(13));
    player.progress(_seconds(13.2));
    expect(preview.value, isNull);
    expect(settled, 1);
  });

  test('an old failed seek cannot erase a newer drag', () async {
    final player = _DelayedSeek();
    final session = PlaybackSession(
      repository: _PlaybackRepository(),
      store: await openStore(),
      detail: dramaDetail(_show, count: 2),
      player: player,
      index: 0,
    );
    addTearDown(session.dispose);
    await pumpEventQueue();
    player.progress(_seconds(1), duration: _seconds(60));
    final preview = PlaybackSeekPreview(() => session);
    addTearDown(preview.dispose);
    preview.begin(2000);
    preview.finish(18000);
    preview.begin(20000);
    player.pending.completeError(StateError('old seek'));
    await pumpEventQueue();
    player.progress(_seconds(18));
    expect(preview.dragging, isTrue);
    expect(preview.value, 20000);
  });

  test('a failed seek restores the playhead immediately', () async {
    final player = _DelayedSeek();
    final session = PlaybackSession(
      repository: _PlaybackRepository(),
      store: await openStore(),
      detail: dramaDetail(_show, count: 2),
      player: player,
      index: 0,
    );
    addTearDown(session.dispose);
    await pumpEventQueue();
    player.progress(_seconds(1), duration: _seconds(60));
    var settled = 0;
    final preview = PlaybackSeekPreview(
      () => session,
      onSettled: () => settled++,
    );
    addTearDown(preview.dispose);
    preview.begin(1000);
    preview.finish(15000);
    player.pending.completeError(StateError('seek failed: private payload'));
    await pumpEventQueue();
    final failure = DiaryService.records.lastWhere(
      (e) => e.event == 'play.seek_failed',
    );
    expect(failure.message, isNot(contains('private payload')));
    expect(preview.value, isNull);
    player.progress(_seconds(15));
    expect(settled, 1);
  });

  test('a lost duration cancels the drag and ignores a late release', () async {
    final (session, player) = await _open(
      _PlaybackRepository(),
      await openStore(),
    );
    final preview = PlaybackSeekPreview(() => session);
    addTearDown(preview.dispose);
    player.progress(_seconds(2), duration: _seconds(45));
    preview.begin(2000);
    preview.update(18000);
    player.progress(Duration.zero, duration: Duration.zero);
    preview.finish(18000);
    expect(preview.value, isNull);
    player.progress(_seconds(3), duration: _seconds(45));
    preview.finish(18000);
    expect(player.seeks, isEmpty);
  });

  test('changing episodes discards the old seek target', () async {
    final (session, player) = await _open(
      _PlaybackRepository(),
      await openStore(),
    );
    final preview = PlaybackSeekPreview(() => session);
    session.addListener(preview.syncSource);
    addTearDown(() {
      session.removeListener(preview.syncSource);
      preview.dispose();
    });
    player.progress(_seconds(3), duration: _seconds(60));
    preview.begin(15000);
    await session.play(1);
    player.progress(_seconds(1), duration: _seconds(30));
    preview.update(16000);
    preview.finish(18000);
    expect(preview.value, isNull);
    expect(player.seeks, isEmpty);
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

  test('recovery reserves one refresh even with ten routes', () {
    final recovery = PlaybackRecovery();
    const plan = PlaybackPlan(url: 'test', session: 's', routeCount: 10);
    expect(
      [for (var i = 0; i < 4; i++) recovery.next(plan)],
      [
        PlaybackRecoveryAction.alternative,
        PlaybackRecoveryAction.alternative,
        PlaybackRecoveryAction.refresh,
        PlaybackRecoveryAction.stop,
      ],
    );
    recovery.reset();
    expect(
      recovery.next(const PlaybackPlan(url: 'test')),
      PlaybackRecoveryAction.refresh,
    );
    expect(recovery.next(plan), PlaybackRecoveryAction.alternative);
    expect(recovery.next(plan), PlaybackRecoveryAction.alternative);
    expect(recovery.next(plan), PlaybackRecoveryAction.stop);
  });

  test(
    'a standby 403 leaves the main player alone and resolves on advance',
    () async {
      final repository = _PlaybackRepository();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        await openStore(),
        standby: standby,
      );
      await _settle(player);
      standby.fail('HTTP 403');
      standby.fail('late error');
      expect(session.standbyIndex, -1);
      expect(session.player, same(player));
      expect(player.state.playing, isTrue);
      expect(session.ready, isTrue);
      await _settle(player);
      expect(repository.preloaded, [2]);
      player.finish();
      await pumpEventQueue();
      expect(session.index, 1);
      expect(session.player, same(player));
      expect(repository.resolved.map((r) => r.episode), [1, 2]);
      expect(
        repository.released.where((id) => id == 'session-2'),
        hasLength(1),
      );
      expect(repository.fallbacks, 0);
    },
  );

  test('an error while opening cannot revive a discarded standby', () async {
    final repository = _PlaybackRepository();
    final standby = _DelayedOpen();
    final (session, player) = await _open(
      repository,
      await openStore(),
      standby: standby,
    );
    await _settle(player);
    expect(standby.entered.isCompleted, isTrue);
    standby.fail('HTTP 403');
    standby.proceed.complete();
    await pumpEventQueue();
    expect(session.standbyIndex, -1);
    expect(repository.released, ['session-2']);
    await session.play(2);
    standby.fail('late error');
    expect(session.player, same(player));
    expect(session.index, 2);
    expect(session.ready, isTrue);
  });

  test(
    'a standby nearing credential expiry is resolved again at swap',
    () async {
      final repository = _PlaybackRepository(
        planBuilder: (episode, id, route) => PlaybackPlan(
          url: 'https://media.test/$id.m3u8',
          session: 'session-$id',
          expiresAt: DateTime.now().add(_seconds(6)).millisecondsSinceEpoch,
        ),
      );
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        await openStore(),
        standby: standby,
      );
      await _settle(player);
      expect(session.standby, same(standby));
      await Future<void>.delayed(_seconds(1.1));
      await session.next();
      expect(session.player, same(player));
      expect(repository.resolved.last.episode, 2);
      expect(repository.released, contains('session-2'));
    },
  );

  test(
    'errors after promotion recover the active episode exactly once',
    () async {
      final repository = _PlaybackRepository();
      final standby = FakePlayer();
      final (session, player) = await _open(
        repository,
        await openStore(),
        standby: standby,
      );
      await _settle(player);
      await session.next();
      player.fail('late error on previous player');
      standby.fail('HTTP 403 on active player');
      await Future<void>.delayed(_seconds(1.1));
      expect(session.index, 1);
      expect(session.player, same(standby));
      expect(repository.fallbacks, 1);
      expect(
        repository.released.where((id) => id == 'session-2'),
        hasLength(1),
      );
      expect(session.ready, isTrue);
    },
  );

  test('a completed standby is rejected before swapping', () async {
    final repository = _PlaybackRepository();
    final standby = FakePlayer();
    final (session, player) = await _open(
      repository,
      await openStore(),
      standby: standby,
    );
    await _settle(player);
    standby.state = standby.state.copyWith(completed: true);
    await session.next();
    expect(session.player, same(player));
    expect(repository.resolved.last.episode, 2);
    expect(repository.released, contains('session-2'));
  });

  test(
    'only a silent online swap without progress triggers startup recovery',
    () async {
      final cases =
          <String, (_PlaybackRepository, PlaybackSession, _SilentStandby)>{};
      for (final mode in [
        'idle',
        'paused',
        'buffering',
        'progress',
        'seek',
        'changed',
        'hidden',
      ]) {
        final repository = _PlaybackRepository();
        final standby = _SilentStandby();
        final (session, player) = await _open(
          repository,
          await openStore(),
          standby: standby,
        );
        cases[mode] = (repository, session, standby);
        player.state = player.state.copyWith(buffer: _seconds(80));
        player.progress(_seconds(60), duration: _seconds(100));
      }
      await Future<void>.delayed(const Duration(milliseconds: 750));
      for (final entry in cases.entries) {
        final (_, session, standby) = entry.value;
        await session.next();
        expect(session.player, same(standby));
        switch (entry.key) {
          case 'paused':
            session.pause();
          case 'buffering':
            standby.buffer(true);
          case 'progress':
            standby.progress(_seconds(1));
          case 'seek':
            await session.seekTo(_seconds(9));
          case 'changed':
            await session.next();
          case 'hidden':
            session.setForeground(false);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 6250));
      for (final entry in cases.entries) {
        final (repository, session, _) = entry.value;
        expect(repository.fallbacks, 0, reason: entry.key);
        expect(repository.resolved.map((r) => r.episode), switch (entry.key) {
          'idle' => [1, 2],
          'changed' => [1, 3],
          _ => [1],
        }, reason: entry.key);
        expect(session.ready, isTrue, reason: entry.key);
      }
    },
  );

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

  for (final backend in ['queue', 'standby', 'single']) {
    testWidgets(
      '$backend preloads after 15s of active playback per short episode',
      (tester) async {
        final repository = _PlaybackRepository();
        final player = FakePlayer();
        if (backend == 'queue') player.platform = FakeSeamlessPlatform();
        final session = PlaybackSession(
          repository: repository,
          store: await openStore(),
          detail: dramaDetail(_show, count: 3),
          player: player,
          standby: backend == 'standby' ? FakePlayer() : null,
          index: 0,
          position: 60,
          preloadClock: tester.binding.clock.stopwatch(),
        );
        try {
          await tester.pump();
          player.state = player.state.copyWith(buffer: _seconds(150));
          player.progress(_seconds(60), duration: _seconds(300));
          await tester.pump(_seconds(7));
          session.pause();
          await tester.pump(_seconds(10));
          session.setPlaying(true);
          player.buffer(true);
          await tester.pump(_seconds(10));
          player.buffer(false);
          await session.seekTo(_seconds(100));
          player.progress(_seconds(100));
          await tester.pump(_seconds(7));
          player.progress(_seconds(107));
          await tester.pump(_seconds(1));
          expect(repository.preloaded, isEmpty);
          player.progress(_seconds(108));
          await tester.pump(_seconds(1));
          expect(repository.preloaded, [2]);
          await session.next();
          final next = session.player as FakePlayer;
          next.state = next.state.copyWith(buffer: _seconds(90));
          next.progress(_seconds(1), duration: _seconds(120));
          await tester.pump(_seconds(1));
          expect(repository.preloaded, [2]);
          await tester.pump(_seconds(14));
          next.progress(_seconds(16));
          await tester.pump(_seconds(1));
          expect(repository.preloaded, [2, 3]);
        } finally {
          session.dispose();
          await tester.pump();
        }
      },
    );
  }

  testWidgets('long episodes wait for the last 45s even past halfway', (
    tester,
  ) async {
    final repository = _PlaybackRepository();
    final player = FakePlayer();
    final session = PlaybackSession(
      repository: repository,
      store: await openStore(),
      detail: dramaDetail(_show, count: 2),
      player: player,
      index: 0,
      preloadClock: tester.binding.clock.stopwatch(),
    );
    try {
      await tester.pump();
      player.state = player.state.copyWith(buffer: _seconds(300.001));
      player.progress(_seconds(150), duration: _seconds(300.001));
      await tester.pump(_seconds(16));
      player.progress(_seconds(255));
      await tester.pump(_seconds(1));
      expect(repository.preloaded, isEmpty);
      player.progress(_seconds(255.001));
      await tester.pump(_seconds(1));
      expect(repository.preloaded, [2]);
    } finally {
      session.dispose();
      await tester.pump();
    }
  });

  test(
    'standby waits for playback to resume before preopening near the end',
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
      expect(repository.preloaded, isEmpty);
      session.setPlaying(true);
      await Future<void>.delayed(const Duration(milliseconds: 700));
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

  testWidgets('playback diagnostics sample active playback every 30 seconds', (
    tester,
  ) async {
    final store = await openStore();
    final player = FakePlayer()..platform = FakeSeamlessPlatform();
    final before = DiaryService.records.length;
    final session = PlaybackSession(
      repository: _PlaybackRepository(),
      store: store,
      detail: dramaDetail(_show, count: 1),
      player: player,
      index: 0,
      autoplay: false,
    );
    try {
      await tester.pump();
      records() => DiaryService.records.skip(before);
      expect(records().where((e) => e.event == 'play.start'), isEmpty);
      session.start(0);
      player.state = player.state.copyWith(buffer: _seconds(35));
      for (var i = 1; i <= 250; i++) {
        player.progress(_seconds(i / 10), duration: _seconds(90));
      }
      await tester.pump(_seconds(29));
      expect(records().where((e) => e.event == 'play.start'), hasLength(1));
      expect(records().where((e) => e.event == 'play.progress'), isEmpty);
      await tester.pump(_seconds(1));
      final sample = records().singleWhere((e) => e.event == 'play.progress');
      expect(sample.source, _show.source);
      expect(sample.message, contains('position_ms=25000'));
      expect(sample.message, contains('ahead_ms=10000'));
      expect(
        records().map((e) => e.message).join(),
        isNot(matches('测试剧|media.test|session-1')),
      );
      session.pause();
      await tester.pump(_seconds(30));
      expect(records().where((e) => e.event == 'play.progress'), hasLength(1));
      await store.setIncognitoBrowse('all');
      final count = records().length;
      session.setPlaying(true);
      await tester.pump(_seconds(30));
      expect(records(), hasLength(count));
    } finally {
      session.dispose();
      await tester.pump();
    }
  });

  test('only buffering that lasts counts as stalled', () async {
    final repository = _PlaybackRepository();
    final store = await openStore();
    final (session, player) = await _open(repository, store);

    final before = DiaryService.records.length;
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
    expect(DiaryService.records.skip(before).map((e) => e.event), [
      'play.buffering',
      'play.buffered',
    ]);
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
      expect(repository.queueManagedPreloads, isEmpty);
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
    'a stalled episode cancels the next preload until it recovers',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = _BufferPlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
      );
      addTearDown(session.dispose);
      await pumpEventQueue();
      player.progress(_seconds(1), duration: _seconds(6));
      player.emitBuffer(_seconds(5));
      player.emitBuffer(_seconds(1.2));
      player.emitBuffering(true);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(repository.preloaded, isEmpty);
      player.emitBuffer(_seconds(6));
      await pumpEventQueue();
      expect(platform.queued, isEmpty);
      player.emitBuffering(false);
      await pumpEventQueue();
      expect(repository.preloaded, [2]);
      expect(platform.queued, hasLength(1));
    },
  );

  group('ExoPlayer next episode', () {
    late _PlaybackRepository repository;
    late FakeSeamlessPlatform platform;
    late _BufferPlayer player;
    late PlaybackSession session;

    Future<void> start({bool pending = false, bool expiring = false}) async {
      repository = _PlaybackRepository(
        planBuilder: expiring
            ? (episode, id, route) => PlaybackPlan(
                url: 'https://media.test/$id.mp4',
                session: 'session-$id',
                expiresAt: id == 2
                    ? DateTime.now().millisecondsSinceEpoch + 5300
                    : 0,
              )
            : null,
      );
      if (pending) repository.pendingPreload = Completer<PlaybackPlan?>();
      platform = FakeSeamlessPlatform();
      player = _BufferPlayer()..platform = platform;
      session = PlaybackSession(
        repository: repository,
        store: await openStore(),
        detail: dramaDetail(_show, count: 3),
        player: player,
        nativeFallback: () => FakePlayer(),
        index: 0,
      );
      addTearDown(() {
        if (_closed.add(session)) session.dispose();
      });
      await pumpEventQueue();
      player.progress(_seconds(1.5), duration: _seconds(3));
      player.emitBuffer(_seconds(3));
      await pumpEventQueue();
      expect(repository.preloaded, [2]);
      player.state = player.state.copyWith(
        position: Duration.zero,
        duration: Duration.zero,
        buffer: Duration.zero,
        playing: false,
      );
    }

    const warm = PlaybackPlan(
      url: 'https://media.test/warm.mp4',
      session: 'warm',
    );

    test('takes an in-flight preload without a second resolve', () async {
      await start(pending: true);
      final switching = session.next();
      await pumpEventQueue();
      player.buffer(false);
      repository.pendingPreload!.complete(warm);
      await switching;
      expect(player.opened.last.uri, warm.url);
      expect(repository.resolved, hasLength(1));
      expect(repository.released, isNot(contains('warm')));
      expect(platform.queued, isEmpty);
    });

    test('a failed handoff resolves the next episode normally', () async {
      await start(pending: true);
      final switching = session.next();
      await pumpEventQueue();
      repository.pendingPreload!.completeError(AppFailure('preload failed'));
      await switching;
      expect(repository.resolved.map((r) => r.episode), [1, 2]);
      expect(session.ready, isTrue);
      expect(platform.queued, isEmpty);
    });

    test('disposal releases the incoming plan without reopening', () async {
      await start(pending: true);
      final switching = session.next();
      await pumpEventQueue();
      _close(session);
      repository.pendingPreload!.complete(warm);
      await switching;
      await pumpEventQueue();
      expect(repository.released.where((id) => id == 'warm'), hasLength(1));
      expect(repository.resolved, hasLength(1));
      expect(player.opened, hasLength(1));
    });

    test('times out then releases a late preload once', () async {
      await start(pending: true);
      await session.next().timeout(_seconds(2));
      repository.pendingPreload!.complete(warm);
      await pumpEventQueue();
      expect(repository.resolved.map((r) => r.episode), [1, 2]);
      expect(repository.released.where((id) => id == 'warm'), hasLength(1));
      expect(platform.queued, isEmpty);
    });

    test('a later selection supersedes a handoff', () async {
      await start(pending: true);
      final switching = session.next();
      await pumpEventQueue();
      await session.play(2);
      repository.pendingPreload!.complete(warm);
      await switching;
      await pumpEventQueue();
      expect(session.index, 2);
      expect(repository.resolved.map((r) => r.episode), [1, 3]);
      expect(repository.released.where((id) => id == 'warm'), hasLength(1));
    });

    for (final auto in [false, true]) {
      test('refreshes expired queue before advance auto=$auto', () async {
        await start(expiring: true);
        final tag = platform.queued.single.tag;
        await Future<void>.delayed(_seconds(.4));
        if (auto) {
          platform.emitTransition(tag);
        } else {
          await session.next();
        }
        platform.emitTransition(tag);
        await pumpEventQueue();
        expect(session.index, 1);
        expect(platform.advanceCalls, 0);
        expect(repository.resolved.map((r) => r.episode), [1, 2]);
        expect(
          repository.released.where((id) => id == 'session-2'),
          hasLength(1),
        );
      });
    }

    test(
      'a silent transition refreshes once before decoder fallback',
      () async {
        await start();
        platform.emitTransition(platform.queued.single.tag);
        await Future<void>.delayed(_seconds(6.3));
        expect(session.player, same(player));
        expect(repository.resolved.map((r) => r.episode), [1, 2]);
        expect(repository.fallbacks, 0);
      },
    );

    test(
      'growth defers a buffering timeout and pause cancels monitoring',
      () async {
        final now = DateTime.utc(2026);
        final guard = QueueStartup(now);
        bool stalled(int seconds, int buffered) => guard.timedOut(
          now: now.add(_seconds(seconds)),
          buffer: _seconds(buffered),
          playing: false,
          buffering: true,
        );
        expect(stalled(7, 0), isFalse);
        expect(stalled(8, 1), isFalse);
        expect(stalled(15, 1), isFalse);
        expect(stalled(16, 1), isTrue);
        await start();
        platform.emitTransition(platform.queued.single.tag);
        session.setPlaying(false);
        expect(session.paused, isTrue);
        expect(session.healthTimerActive, isFalse);
      },
    );
  });

  test(
    'a fully buffered short episode queues without a three second lead',
    () async {
      final repository = _PlaybackRepository();
      final store = await openStore();
      final platform = FakeSeamlessPlatform();
      final player = _BufferPlayer()..platform = platform;
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
      );
      addTearDown(session.dispose);
      await pumpEventQueue();
      player.progress(_seconds(1.5), duration: _seconds(3));
      player.emitBuffer(_seconds(1.8));
      await pumpEventQueue();
      expect(repository.preloaded, isEmpty);
      player.emitBuffer(_seconds(3));
      await pumpEventQueue();
      expect(repository.preloaded, [2]);
      expect(repository.queueManagedPreloads, [2]);
      expect(platform.queued, hasLength(1));
      player.state = player.state.copyWith(
        position: Duration.zero,
        duration: Duration.zero,
        buffer: Duration.zero,
      );
      platform.emitTransition(platform.queued.single.tag);
      await pumpEventQueue();
      await store.waitForPendingWrites();
      expect(session.index, 1);
      expect(store.watched(_show.id)?.episode, 1);
      expect(store.watched(_show.id)?.position, 3);
      expect(store.watched(_show.id)?.duration, 3);
    },
  );

  test(
    'late next callback cannot override a newer episode selection',
    () async {
      final repository = _PlaybackRepository();
      final (session, platform) = await _queueShortEpisode(repository);
      final next = session.next();
      await session.play(2);
      platform.pending.complete(false);
      await next;
      await pumpEventQueue();
      expect(session.index, 2);
      expect(repository.resolved.map((entry) => entry.episode), [1, 3]);
      expect(
        repository.released.where((id) => id == 'session-2'),
        hasLength(1),
      );
    },
  );

  test('early queue transition honors next from a paused episode', () async {
    final (session, platform) = await _queueShortEpisode();
    session.setPlaying(false);
    expect(session.paused, isTrue);
    final switching = session.next();
    platform.emitTransition(platform.queued.single.tag, auto: false);
    platform.pending.complete(true);
    await switching;
    expect(session.index, 1);
    expect(session.paused, isFalse);
  });

  test('pausing during a manual queue advance stays paused', () async {
    final (session, platform) = await _queueShortEpisode();
    final switching = session.next();
    session.setPlaying(false);
    platform.pending.complete(true);
    await switching;
    expect(session.index, 1);
    expect(session.paused, isTrue);
  });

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
      expect(store.watched(_show.id)?.episode, 1);
      expect(store.watched(_show.id)?.position, 60);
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
        session: 'private-session',
        decryptionKey: 'secret-key',
        headers: {'X-Auth': 'secret-header'},
      ),
    );
    final player = FakePlayer()
      ..openError = StateError(
        'loadlist failed http://127.0.0.1:63054/private?token=hidden '
        '测试剧 private-session secret-key secret-header\nAuthorization: Bearer private-token',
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
    expect(log, isNot(matches('测试剧|private|hidden|secret|127.0.0.1')));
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

  test('health timer runs only during active foreground playback', () async {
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
  });

  test('buffer updates trigger preload without re-syncing danmaku', () async {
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
  });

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
    test(
      'new episode skips intro and emits notice without overriding resume position',
      () async {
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
      },
    );

    test(
      'start(index, position: 0) reuses preopened session without reopening',
      () async {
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
      },
    );

    test(
      'retryFromStart plays from zero without applying intro skip',
      () async {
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
      },
    );

    test(
      'short episode falls back to zero on duration and completion without early_completion',
      () async {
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
      },
    );

    test(
      'reaches outro trigger and advances next episode with notice',
      () async {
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
      },
    );

    test(
      'seeking into outro does not force advance until returning to main content',
      () async {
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
      },
    );

    test(
      'setting outro at current tail position does not immediately cut current episode',
      () async {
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
      },
    );

    test(
      'does not force skip outro on last episode, autoAdvance off, or sleepAtEpisodeEnd',
      () async {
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

        final (sleepEp, sleepPlayer) = await _open(
          _PlaybackRepository(),
          store,
        );
        sleepEp.setSleepTimer(episodeEnd: true);
        sleepPlayer.progress(_seconds(100), duration: _seconds(300));
        sleepPlayer.progress(_seconds(245), duration: _seconds(300));
        await pumpEventQueue();
        expect(sleepEp.index, 0);

        await store.setPlaybackPreferences(
          const PlaybackPreferences(autoAdvance: false),
        );
        final (noAuto, noAutoPlayer) = await _open(
          _PlaybackRepository(),
          store,
        );
        noAutoPlayer.progress(_seconds(100), duration: _seconds(300));
        noAutoPlayer.progress(_seconds(245), duration: _seconds(300));
        await pumpEventQueue();
        expect(noAuto.index, 0);
      },
    );

    test(
      'changing intro drops standby and queued next episode and requeues with new start',
      () async {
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
      },
    );

    test('prefetches data when an unbuffered outro will be skipped', () async {
      final store = await openStore();
      await store.setDramaSkip(
        _show.id,
        const DramaSkipRange(outroSeconds: 60),
      );
      final repository = _PlaybackRepository();
      final player = _BufferPlayer()..platform = FakeSeamlessPlatform();
      final session = PlaybackSession(
        repository: repository,
        store: store,
        detail: dramaDetail(_show, count: 2),
        player: player,
        index: 0,
      );
      addTearDown(session.dispose);
      await pumpEventQueue();
      player.progress(_seconds(112), duration: _seconds(180));
      player.emitBuffer(_seconds(121));
      await pumpEventQueue();
      expect(repository.preloaded, [2]);
      expect(repository.queueManagedPreloads, isEmpty);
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

    test(
      'auto queue transition applies queued intro offset and notice',
      () async {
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
      },
    );

    test(
      'stale session cannot write skip range to a switched profile',
      () async {
        final store = await openStore(viewerPreferences);
        final (session, _) = await _open(_PlaybackRepository(), store);

        await store.switchProfile('viewer');
        await pumpEventQueue();

        await expectLater(session.setIntroSeconds(60), throwsStateError);
        expect(store.dramaSkip(_show.id), DramaSkipRange.none);
      },
    );

    test(
      'queue transition waits for new episode duration before short-episode guard',
      () async {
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
      },
    );
  });
}
