import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_loader.dart';
import 'package:duanju_app/playback_preloader.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final show = drama('load');
  final episodes = dramaDetail(show, count: 3).episodes;

  test(
    'offline playback, manual retry and online selection resolve once each',
    () async {
      final calls = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        nativeRequest: (body) async {
          final request = jsonDecode(body) as Map<String, dynamic>;
          calls.add(request);
          return {
            'ok': true,
            'data': {
              'url': 'stream',
              if (request['offline'] == true) 'offline': true,
            },
          };
        },
      );
      final loader = PlaybackLoader(repository, playbackScope: 'screen');
      final cached = await loader.load(
        show,
        episodes.first,
        quality: 720,
        offline: true,
      );
      expect(cached!.offline, isTrue);
      expect(cached.local, isFalse);
      final retry = await loader.load(show, episodes.first);
      expect(retry!.offline, isFalse);
      await loader.load(show, episodes.last, online: true);
      expect(calls.map((call) => call['action']), [
        'resolve',
        'resolve',
        'resolve',
      ]);
      expect(
        calls.map((call) => call['playbackScope']),
        everyElement('screen'),
      );
      expect(calls.first['quality'], 720);
      expect(calls.map((call) => call['offline']), [true, false, false]);
      expect(calls.map((call) => call['force'] == true), [false, false, true]);
      expect(calls.last['sequence'], greaterThan(calls.first['sequence']));
      await loader.close();
    },
  );

  test('scoped local-only loads still require a download', () async {
    final actions = <String>[];
    final repository = NativeRepository(
      nativeRequest: (body) async {
        actions.add(jsonDecode(body)['action'] as String);
        return {
          'ok': true,
          'data': {'url': 'clip', 'local': true},
        };
      },
    );
    final loader = PlaybackLoader(repository, playbackScope: 'screen');
    final plan = await loader.load(
      show,
      episodes.first,
      localOnly: true,
      offline: true,
    );
    expect(plan!.local, isTrue);
    expect(plan.offline, isFalse);
    expect(actions, ['localPlayback']);
    await loader.close();
  });

  test('scoped failures keep the native code without a legacy retry', () async {
    var calls = 0;
    final repository = NativeRepository(
      nativeRequest: (_) async {
        calls++;
        return {'ok': false, 'error': 'gap', 'code': 'network_unavailable'};
      },
    );
    final loader = PlaybackLoader(repository, playbackScope: 'screen');
    await expectLater(
      loader.load(show, episodes.first, offline: true),
      throwsA(
        isA<AppFailure>().having((e) => e.code, 'code', 'network_unavailable'),
      ),
    );
    expect(calls, 1);
    await loader.close();
  });

  test(
    'scoped queue preloads check connectivity and release cancelled results',
    () async {
      const network = MethodChannel('duanju/network_changes');
      final messenger = binding.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(network, null);
      });
      final checking = Completer<bool>();
      var checks = 0;
      messenger.setMockMethodCallHandler(network, (_) async {
        if (++checks == 1) return false;
        return checking.future;
      });
      final calls = <Map<String, dynamic>>[];
      final pending = Completer<Map<String, dynamic>>();
      final repository = NativeRepository(
        nativeRequest: (body) async {
          final request = jsonDecode(body) as Map<String, dynamic>;
          if (request['action'] != 'recordVideoDiagnostic') calls.add(request);
          if (request['action'] == 'preload') return pending.future;
          return {'ok': true};
        },
      );
      final preloader = PlaybackPreloader(repository, playbackScope: 'screen');
      addTearDown(preloader.dispose);
      preloader.prepare(
        show,
        episodes.last,
        quality: 1080,
        queueManaged: true,
        delay: Duration.zero,
      );
      await pumpEventQueue();
      final request = calls.single;
      expect(request['playbackScope'], 'screen');
      expect(request['offline'], isTrue);
      expect(request['queueManaged'], isTrue);
      expect(request['quality'], 1080);
      final other = PlaybackPreloader(repository, playbackScope: 'other');
      other.prepare(show, episodes.first, delay: Duration.zero);
      await pumpEventQueue();
      expect(checks, 2);
      other.dispose();
      checking.complete(false);
      await pumpEventQueue();
      expect(calls, hasLength(1));
      preloader.clear();
      pending.complete({
        'ok': true,
        'data': {'url': 'clip', 'session': 'stale'},
      });
      await pumpEventQueue();
      expect(calls.map((call) => call['action']), [
        'preload',
        'cancelRead',
        'release',
      ]);
      expect(calls[1]['session'], request['session']);
      expect(calls[1]['sequence'], request['sequence']);
      expect(calls.last['session'], 'stale');
      expect(preloader.ready, isFalse);
    },
  );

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
    final old = PlaybackLoader(repository, playbackScope: 'old');
    final current = PlaybackLoader(repository, playbackScope: 'current');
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
