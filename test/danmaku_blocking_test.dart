import 'package:duanju_app/danmaku_controller.dart';
import 'package:duanju_app/danmaku_models.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

const _plan = PlaybackPlan(
  url: 'https://media.test/demo.mp4',
  session: 'demo',
  danmakuId: 'demo',
);

class _Repository extends FakeRepository {
  int loads = 0;
  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => _plan;

  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async {
    loads++;
    return DanmakuPage(
      episodeId: 'demo',
      startMs: startMs,
      nextMs: (startMs + danmakuWindowMs).clamp(0, durationMs),
      items: [DanmakuItem(id: '$startMs', text: '这是剧透弹幕', timeMs: startMs)],
    );
  }
}

Future<void> _update(DanmakuController controller, [int position = 0]) async {
  controller.update(
    position: Duration(milliseconds: position),
    duration: const Duration(minutes: 3),
    speed: 1,
    playing: true,
    buffering: false,
    foreground: true,
    available: true,
  );
  for (var i = 0; i < 8; i++) {
    await Future<void>.value();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'large word lists honor overlapping prefixes, edits and normalization',
    () async {
      final repository = _Repository();
      final controller = DanmakuController(repository)..setPlan(_plan);
      addTearDown(controller.dispose);
      await _update(controller);
      final other = [for (var i = 0; i < 16; i++) '🎞️评论$i'];
      for (final matches in [
        ['这是不是', '这 是 剧透', '这是'],
        ['剧', '剧透', '剧透弹幕'],
        ['这是剧集', '剧透！弹幕'],
      ]) {
        controller.setBlockedWords([...other, ...matches]);
        expect(controller.blockedCount, 1);
        expect(controller.itemCount, 0);
        controller.setBlockedWords([...other, '这段', '弹幕！剧透', '。']);
        expect(controller.blockedCount, 0);
        expect(controller.itemCount, 1);
      }
      expect(repository.loads, 1);
    },
  );

  test(
    'more than sixty words survive storage and the last rule filters',
    () async {
      final words = [for (var i = 0; i < 499; i++) 'word$i', '剧透'];
      final restored = PlaybackPreferences.fromJson(
        PlaybackPreferences(danmakuWords: words).toJson(),
      );
      expect(restored.danmakuWords, words);
      final store = await openStore();
      await store.setPlaybackPreferences(restored);
      expect(store.playbackPreferences.danmakuWords, words);
      final repository = _Repository();
      final controller = DanmakuController(repository)
        ..setPlan(_plan)
        ..setBlockedWords(store.playbackPreferences.danmakuWords);
      addTearDown(controller.dispose);
      await _update(controller);
      expect(controller.items, isEmpty);
      expect(controller.blockedCount, 1);
    },
  );

  test('legacy words remain enabled and disabled state survives JSON', () {
    final legacy = PlaybackPreferences.fromJson(const {
      'danmakuWords': ['剧透'],
    });
    expect(legacy.danmakuBlockEnabled, isTrue);
    final disabled = legacy.copyWith(danmakuBlockEnabled: false);
    final restored = PlaybackPreferences.fromJson(disabled.toJson());
    expect(restored.danmakuBlockEnabled, isFalse);
    expect(restored.danmakuWords, ['剧透']);
    expect(restored.copyWith(danmakuScale: 1.2).danmakuBlockEnabled, isFalse);
  });

  test(
    'switch restores cached items and retains rules without a fetch',
    () async {
      final repository = _Repository();
      final controller = DanmakuController(repository)..setPlan(_plan);
      addTearDown(controller.dispose);
      await _update(controller);
      controller.setBlockedWords(['剧透']);
      expect(controller.items, isEmpty);
      expect(controller.blockedCount, 1);
      controller.setBlockEnabled(false);
      expect(controller.items, hasLength(1));
      expect(controller.blockedCount, 0);
      expect(controller.blockedWords, ['剧透']);
      final revision = controller.dataRevision;
      controller.setBlockEnabled(false);
      expect(controller.dataRevision, revision);
      controller.setBlockEnabled(true);
      expect(controller.items, isEmpty);
      expect(controller.blockedCount, 1);
      expect(repository.loads, 1);
    },
  );

  test('disabled blocking keeps new pages and edited words', () async {
    final repository = _Repository();
    final controller = DanmakuController(repository)
      ..setPlan(_plan)
      ..setBlockEnabled(false)
      ..setBlockedWords(['剧透']);
    addTearDown(controller.dispose);
    await _update(controller);
    expect(controller.items, hasLength(1));
    await _update(controller, 30000);
    expect(controller.items, isNotEmpty);
    expect(controller.blockedCount, 0);
    final revision = controller.dataRevision;
    controller.setBlockedWords(['弹幕']);
    expect(controller.dataRevision, revision);
    controller.setBlockEnabled(true);
    expect(controller.items, isEmpty);
    expect(controller.blockedCount, greaterThan(0));
    expect(repository.loads, 2);
  });

  test(
    'global and player switches synchronize while retaining rules',
    () async {
      final store = await openStore();
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(
          danmakuWords: ['剧透'],
          danmakuBlockEnabled: false,
        ),
      );
      final session = PlaybackSession(
        repository: _Repository(),
        store: store,
        detail: dramaDetail(drama('demo'), count: 1),
        player: FakePlayer(),
        index: 0,
      );
      addTearDown(session.dispose);
      await pumpEventQueue();
      expect(session.danmaku.blockEnabled, isFalse);
      expect(session.danmaku.blockedWords, ['剧透']);
      await session.setDanmakuBlockEnabled(true);
      expect(store.playbackPreferences.danmakuBlockEnabled, isTrue);
      expect(session.danmaku.blockEnabled, isTrue);
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(danmakuBlockEnabled: false),
      );
      expect(session.danmaku.blockEnabled, isFalse);
      expect(session.danmaku.blockedWords, ['剧透']);
    },
  );
}
