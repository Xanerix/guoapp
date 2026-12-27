import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_loader.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _Repository extends FakeRepository {
  final requests = <Completer<PlaybackPlan>>[];
  final released = <String>[];
  int cancellations = 0;
  Completer<void>? cancelBarrier;

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) {
    final pending = Completer<PlaybackPlan>();
    requests.add(pending);
    return pending.future;
  }

  @override
  Future<void> cancelPlayback() async {
    cancellations++;
    await cancelBarrier?.future;
  }

  @override
  Future<void> release(String session) async => released.add(session);
}

PlaybackPlan _plan(String id) =>
    PlaybackPlan(url: 'https://media.test/$id.mp4', session: id);

void main() {
  final show = drama('load');
  final episodes = dramaDetail(show, count: 3).episodes;

  test(
    'idle open, prepared switches and close require no cancellation',
    () async {
      final repository = _Repository();
      final loader = PlaybackLoader(repository);
      final opening = loader.load(show, episodes[0]);
      repository.requests.single.complete(_plan('first'));
      expect((await opening)?.session, 'first');
      expect((await loader.use(_plan('warm')))?.session, 'warm');
      await loader.close();
      expect(repository.cancellations, 0);
      expect(repository.released, isEmpty);
    },
  );

  test('closing an older page leaves the new playback request alone', () async {
    final repository = _Repository();
    final old = PlaybackLoader(repository);
    final current = PlaybackLoader(repository);
    final a = old.load(show, episodes[0]);
    final b = current.load(show, episodes[1]);
    await pumpEventQueue();
    await old.close();
    expect(repository.cancellations, 1);
    repository.requests.last.complete(_plan('current'));
    expect((await b)?.session, 'current');
    repository.requests.first.complete(_plan('stale'));
    expect(await a, isNull);
    expect(repository.released, ['stale']);
    await current.close();
    expect(repository.cancellations, 1);
  });

  test(
    'close cancels only its active request and drops late results',
    () async {
      final repository = _Repository();
      final loader = PlaybackLoader(repository);
      final a = loader.load(show, episodes[0]);
      await loader.close();
      await loader.close();
      repository.requests.single.complete(_plan('stale'));
      expect(await a, isNull);
      expect(await loader.use(_plan('warm')), isNull);
      expect(repository.cancellations, 1);
      expect(repository.released, ['stale', 'warm']);
    },
  );

  test(
    'superseded prepared plans are released once even during cancellation',
    () async {
      final repository = _Repository()..cancelBarrier = Completer<void>();
      final loader = PlaybackLoader(repository);
      final a = loader.load(show, episodes[0]);
      final b = loader.use(_plan('warm'));
      final c = loader.load(show, episodes[2]);
      repository.cancelBarrier!.complete();
      await pumpEventQueue();
      repository.requests.first.complete(_plan('stale'));
      repository.requests.last.complete(_plan('new'));
      expect(await a, isNull);
      expect(await b, isNull);
      expect((await c)?.session, 'new');
      expect(repository.released, unorderedEquals(['warm', 'stale']));
      await loader.close();
    },
  );

  test('failure frees playback ownership for an immediate retry', () async {
    final repository = _Repository();
    final loader = PlaybackLoader(repository);
    final opening = loader.load(show, episodes[0]);
    repository.requests.single.completeError(StateError('no connection'));
    await expectLater(opening, throwsStateError);
    final retry = loader.load(show, episodes[0]);
    repository.requests.last.complete(_plan('retried'));
    expect((await retry)?.session, 'retried');
    expect(repository.cancellations, 0);
    await loader.close();
  });

  test('independent repositories can resolve in parallel', () async {
    final first = _Repository();
    final second = _Repository();
    final a = PlaybackLoader(first);
    final b = PlaybackLoader(second);
    final resultA = a.load(show, episodes[0]);
    final resultB = b.load(show, episodes[1]);
    second.requests.single.complete(_plan('second'));
    first.requests.single.complete(_plan('first'));
    expect((await resultA)?.session, 'first');
    expect((await resultB)?.session, 'second');
    expect([first.cancellations, second.cancellations], [0, 0]);
    await Future.wait([a.close(), b.close()]);
  });
}
