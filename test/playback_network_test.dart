import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _NetworkRepository extends FakeRepository
    implements PlaybackScopeRepository {
  bool blocked = false;
  bool unavailable = false;
  bool deny = false;
  final cache = <int>{};
  final calls = <({int episode, String scope, bool offline})>[];
  final closed = <String>[];
  final released = <String>[];
  Completer<PlaybackPlan>? pending;

  @override
  Future<PlaybackPlan> resolveScoped(
    Drama drama,
    Episode episode, {
    required String playbackScope,
    int quality = 0,
    bool online = false,
    bool offline = false,
  }) async {
    calls.add((
      episode: episode.number,
      scope: playbackScope,
      offline: offline,
    ));
    if (deny) throw AppFailure('login', code: 'source_login');
    if (pending != null) return pending!.future;
    if ((unavailable || offline) && !cache.contains(episode.number)) {
      throw AppFailure('offline', code: 'network_unavailable');
    }
    return PlaybackPlan(
      url: 'http://localhost/media/${episode.number}',
      session: 'stream-${calls.length}',
      offline: unavailable || offline,
    );
  }

  @override
  Future<PlaybackPlan?> preloadScoped(
    Drama drama,
    Episode episode, {
    required String playbackScope,
    int quality = 0,
    bool online = false,
    bool offline = false,
    bool queueManaged = false,
  }) async => null;

  @override
  Future<bool> playbackNetworkBlocked(String session) async => blocked;

  @override
  Future<void> releasePlaybackScope(String playbackScope) async =>
      closed.add(playbackScope);

  @override
  Future<void> release(String session) async => released.add(session);
}

void main() {
  late _NetworkRepository repo;
  late FakePlayer player;
  late PlaybackSession session;
  late int fallbacks;
  late bool connected;

  Future<void> open(WidgetTester tester, {double position = 0}) async {
    connected = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('duanju/network_changes'),
      (_) async => connected,
    );
    fallbacks = 0;
    player = FakePlayer()..platform = FakeSeamlessPlatform();
    repo = _NetworkRepository();
    session = PlaybackSession(
      repository: repo,
      store: await openStore(),
      detail: dramaDetail(drama('network'), count: 3),
      player: player,
      nativeFallback: () {
        fallbacks++;
        return FakePlayer();
      },
      position: position,
      index: 0,
    );
    await tester.pump();
    expect(session.ready, isTrue);
  }

  Future<void> close(WidgetTester tester) async {
    session.dispose();
    await tester.pump();
  }

  const miss = '网络不可用，请联网后重试。';

  testWidgets('offline selection reports a normal error until manual retry', (
    tester,
  ) async {
    await open(tester);
    try {
      connected = false;
      await session.next();
      expect(repo.calls.last.offline, isTrue);
      expect(session.error, miss);
      expect(session.loading, isFalse);
      expect(session.healthTimerActive, isFalse);
      connected = true;
      await tester.pump(const Duration(seconds: 60));
      expect(repo.calls, hasLength(2));
      expect(session.error, miss);
      await session.retry();
      expect(session.ready, isTrue);
      expect(repo.calls, hasLength(3));
      expect(session.index, 1);
    } finally {
      await close(tester);
    }
  });

  testWidgets(
    'offline cache hit plays until the gap, retry resumes after reconnection',
    (tester) async {
      await open(tester);
      try {
        await session.next();
        repo.cache.add(1);
        repo.unavailable = true;
        await session.previous();
        expect(repo.calls.map((c) => c.episode), [1, 2, 1]);
        expect(repo.calls.map((c) => c.scope).toSet(), hasLength(1));
        expect(repo.calls.first.scope, isNotEmpty);
        expect(session.ready, isTrue);
        expect(session.local, isFalse);
        player.progress(
          const Duration(seconds: 18),
          duration: const Duration(seconds: 90),
        );
        repo.blocked = true;
        player.fail('read interrupted');
        await tester.pump(const Duration(seconds: 1));
        expect(session.error, miss);
        expect(session.currentPosition, 18);
        expect(fallbacks, 0);
        repo.unavailable = repo.blocked = false;
        await tester.pump(const Duration(seconds: 60));
        expect(repo.calls, hasLength(3));
        await session.retry();
        expect(player.opened.last.start, const Duration(seconds: 18));
        expect(session.ready, isTrue);
      } finally {
        await close(tester);
      }
      expect(repo.closed, [repo.calls.first.scope]);
    },
  );

  testWidgets('first read tries available cache only once before failing', (
    tester,
  ) async {
    await open(tester, position: 30);
    try {
      repo.cache.add(1);
      repo.blocked = true;
      player.fail('upstream');
      await tester.pump(const Duration(seconds: 1));
      expect(repo.calls.last.offline, isTrue);
      expect(player.opened.last.start, const Duration(seconds: 30));
      player.fail('gap');
      await tester.pump(const Duration(seconds: 1));
      expect(session.error, miss);
      expect(repo.calls, hasLength(2));
      expect(fallbacks, 0);
    } finally {
      await close(tester);
    }
  });

  testWidgets('leaving a failed episode discards a late manual retry', (
    tester,
  ) async {
    await open(tester);
    try {
      repo.unavailable = true;
      await session.next();
      expect(session.error, miss);
      final pending = repo.pending = Completer<PlaybackPlan>();
      final retry = session.retry();
      await tester.pump();
      expect(session.loading, isTrue);
      repo.pending = null;
      repo.cache.add(1);
      await session.previous();
      pending.complete(const PlaybackPlan(url: 'late', session: 'late'));
      await retry;
      expect(repo.released, contains('late'));
      expect(session.index, 0);
      expect(session.ready, isTrue);
      expect(player.opened.last.uri, endsWith('/1'));
    } finally {
      await close(tester);
    }
  });

  testWidgets(
    'truncation reports an error without advancing or saving a false completion',
    (tester) async {
      await open(tester);
      try {
        repo.blocked = true;
        player.progress(
          const Duration(seconds: 25),
          duration: const Duration(seconds: 90),
        );
        player.finish();
        await tester.pump();
        expect(session.error, miss);
        expect(session.index, 0);
        expect(session.currentPosition, 25);
        expect(session.store.watched(session.detail.drama.id)?.position, 25);
        repo.blocked = false;
        await session.retry();
        expect(player.opened.last.start, const Duration(seconds: 25));
      } finally {
        await close(tester);
      }
    },
  );

  testWidgets('login and decoder errors keep their normal recovery paths', (
    tester,
  ) async {
    await open(tester);
    try {
      player.fail('decoder');
      await tester.pump(const Duration(seconds: 1));
      expect(fallbacks, 1);
      repo.deny = true;
      await session.next();
      expect(session.loginRequired, isTrue);
      expect(session.error, isNotNull);
      await tester.pump(const Duration(seconds: 5));
      expect(repo.calls, hasLength(2));
    } finally {
      await close(tester);
    }
  });
}
