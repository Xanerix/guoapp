import 'dart:convert';

import 'package:duanju_app/diary_service.dart';
import 'package:duanju_app/follow_updater.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _TrackingRepository extends FakeRepository {
  final videoDiagnostics = <String>[];
  final checkedFollows = <String>[];

  @override
  Future<void> recordVideoDiagnostic(
    String message, {
    String source = '',
  }) async {
    videoDiagnostics.add('$source:$message');
  }

  @override
  Future<Drama> followCheck(Drama drama, {bool force = false}) async {
    checkedFollows.add(drama.id);
    return Drama(
      id: drama.id,
      source: drama.source,
      title: drama.title,
      episodes: drama.episodes + 1,
    );
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => PlaybackPlan(
    url: 'https://media.test/${drama.id}/${episode.number}.m3u8',
    session: 'session-${drama.id}',
  );
}

void main() {
  setUp(() {
    SourceSite.install(const [
      SourceSite('hongguo', '红果', '', seasons: true),
      SourceSite('normal2', '普通二', ''),
      SourceSite('adult1', '限制一', '', adult: true, seasons: true),
      SourceSite('adult2', '限制二', '', adult: true),
    ]);
  });

  tearDown(() async {
    await DiaryService.clear();
    installSourceFixture();
  });

  test(
    'adult incognito blocks adult persistence and restores source',
    () async {
      final files = MemoryFiles();
      final store = await openStore(const {}, null, files);
      var syncCalls = 0;
      store.addSyncListener((_) => syncCalls++);

      final oldAdult = drama(
        'a0',
        source: 'adult1',
        title: '已有记录',
        episodes: 10,
      );
      await store.saveWatch(watching(oldAdult, episode: 2, position: 30));
      await store.rememberSearch('旧搜索', source: 'adult1');
      await store.toggleFavorite(oldAdult);
      await store.setSource('normal2');
      syncCalls = 0;

      await store.setIncognitoBrowse('adult');
      expect(store.incognitoBrowse, 'adult');
      expect(store.isIncognito('adult1'), isTrue);
      expect(store.isIncognito('normal2'), isFalse);

      expect(store.watched(oldAdult.id)?.episode, 2);
      expect(store.recentSearches, ['旧搜索']);

      final newAdult = drama(
        'a1',
        source: 'adult1',
        title: '新限制级',
        episodes: 12,
      );
      await store.saveWatch(watching(newAdult, episode: 1, position: 15));
      await store.saveWatch(watching(oldAdult, episode: 5, position: 45));
      await store.rememberSearch('秘密关键词', source: 'adult1');
      await store.refreshDrama(
        Drama(id: oldAdult.id, source: 'adult1', title: '改名后', episodes: 20),
      );
      await store.observeFollowSeasons(oldAdult.id, [
        DramaSeason(number: 1, drama: oldAdult),
        DramaSeason(number: 2, drama: newAdult),
      ]);

      expect(store.watched(newAdult.id), isNull);
      expect(store.watched(oldAdult.id)?.episode, 2);
      expect(store.favorites.first.title, '已有记录');
      expect(store.recentSearches, ['旧搜索']);
      expect(syncCalls, 0);

      final normalDrama = drama('n1', source: 'normal2', title: '正常剧');
      await store.saveWatch(watching(normalDrama, episode: 3, position: 20));
      await store.rememberSearch('普通搜索', source: 'normal2');
      expect(store.watched(normalDrama.id)?.episode, 3);
      expect(store.recentSearches.first, '普通搜索');

      await store.setSource('adult1');
      expect(store.source, 'adult1');
      final rawSettings =
          jsonDecode(files.contents['users/default/settings.json']!)
              as Map<String, dynamic>;
      expect(rawSettings['source'], 'normal2');

      final reopened = await openStore(const {}, null, files);
      expect(reopened.incognitoBrowse, 'adult');
      expect(reopened.source, 'normal2');

      await store.setIncognitoBrowse('off');
      expect(store.source, 'normal2');
    },
  );

  test(
    'enabling adult incognito while on adult source falls back safely',
    () async {
      final files = MemoryFiles();
      final store = await openStore(const {}, null, files);
      await store.setSource('normal2');
      await store.setSource('adult1');
      expect(store.source, 'adult1');

      await store.setIncognitoBrowse('adult');
      expect(store.source, 'adult1');
      final rawSettings =
          jsonDecode(files.contents['users/default/settings.json']!)
              as Map<String, dynamic>;
      expect(rawSettings['source'], 'normal2');

      final reopened = await openStore(const {}, null, files);
      expect(reopened.source, 'normal2');

      await store.setIncognitoBrowse('off');
      expect(store.source, 'normal2');
    },
  );

  test(
    'all incognito blocks all writes and returns to previous source',
    () async {
      final files = MemoryFiles();
      final store = await openStore(const {}, null, files);
      await store.setSource('normal2');

      await store.setIncognitoBrowse('all');
      await store.setSource('hongguo');
      expect(store.source, 'hongguo');
      await store.saveWatch(watching(drama('n2', source: 'hongguo')));
      await store.rememberSearch('全部无痕搜索', source: 'hongguo');
      await store.rememberSearch('无站源搜索');

      expect(store.history, isEmpty);
      expect(store.recentSearches, isEmpty);
      final rawSettings =
          jsonDecode(files.contents['users/default/settings.json']!)
              as Map<String, dynamic>;
      expect(rawSettings['source'], 'normal2');

      final reopened = await openStore(const {}, null, files);
      expect(reopened.source, 'normal2');

      await store.setIncognitoBrowse('adult');
      expect(store.source, 'normal2');

      await store.setSource('adult1');
      expect(store.source, 'adult1');
      await store.setIncognitoBrowse('off');
      expect(store.source, 'normal2');
    },
  );

  test('incognito setting is per-user and preserved across backup', () async {
    final files = MemoryFiles();
    final store = await openStore(const {}, null, files);
    await store.saveProfile(
      id: 'default',
      name: '管理员',
      sources: const [],
      download: true,
      pin: '123456',
    );
    await store.saveProfile(
      name: '小号',
      sources: const ['hongguo', 'adult1'],
      download: false,
    );
    await store.setIncognitoBrowse('adult');
    final other = store.profiles.firstWhere((p) => !p.admin);
    await store.switchProfile(other.id);
    expect(store.incognitoBrowse, 'off');
    await store.setIncognitoBrowse('all');
    await store.switchProfile('default', pin: '123456');
    expect(store.incognitoBrowse, 'adult');

    final backup = await store.exportBackup();
    final decoded = jsonDecode(backup) as Map<String, dynamic>;
    final libraries = decoded['libraries'] as Map<String, dynamic>;
    expect((libraries['default'] as Map)['incognitoBrowse'], 'adult');
    expect((libraries[other.id] as Map)['incognitoBrowse'], 'all');

    final restoredFiles = MemoryFiles();
    final restored = await openStore(const {}, null, restoredFiles);
    await restored.importBackup(backup);
    expect(restored.locked, isTrue);
    expect(restored.incognitoBrowse, 'off');
    await restored.switchProfile('default', pin: '123456');
    expect(restored.incognitoBrowse, 'adult');
    await restored.switchProfile(other.id);
    expect(restored.incognitoBrowse, 'all');

    (libraries['default'] as Map)['incognitoBrowse'] = 'invalid';
    expect(
      () => restored.validateBackup(jsonEncode(decoded)),
      throwsFormatException,
    );
  });

  test('follow updater skips incognito sources', () async {
    final files = MemoryFiles();
    final store = await openStore(const {}, null, files);
    final adultDrama = drama('a1', source: 'adult1', episodes: 5);
    final normalDrama = drama('n1', source: 'hongguo', episodes: 5);
    await store.toggleFavorite(adultDrama);
    await store.toggleFavorite(normalDrama);
    await store.setIncognitoBrowse('adult');

    final repository = _TrackingRepository();
    final updater = FollowUpdater(repository, store);
    await updater.run();

    expect(repository.checkedFollows, [normalDrama.id]);
    expect(store.followChecks.containsKey(adultDrama.id), isFalse);
    expect(store.followChecks.containsKey(normalDrama.id), isTrue);
  });

  test('playback session suppresses history and diary in incognito', () async {
    await DiaryService.clear();
    final files = MemoryFiles();
    final store = await openStore(const {}, null, files);
    await store.setIncognitoBrowse('adult');

    final repository = _TrackingRepository();
    final adultDrama = drama('a9', source: 'adult1', episodes: 3);
    final detail = DramaDetail(adultDrama, [
      Episode({'id': 'ep1', 'number': 1}, 1),
    ]);
    final player = FakePlayer();
    final session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      index: 0,
      player: player,
    );
    addTearDown(session.dispose);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    player.progress(
      const Duration(seconds: 15),
      duration: const Duration(seconds: 120),
    );
    player.fail('simulated error');
    await session.saveProgress();

    expect(session.incognito, isTrue);
    expect(store.history, isEmpty);
    expect(DiaryService.entries, isEmpty);
    expect(repository.videoDiagnostics, isEmpty);
  });
}
