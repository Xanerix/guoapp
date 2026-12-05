import 'package:duanju_app/follow_list.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/follow_updater.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

void main() {
  setUpAll(installSourceFixture);
  test('sources list only those with follows, in site order', () {
    final follows = [drama('a'), drama('b'), drama('c', source: 'huangdou')];
    expect(followedSources(follows).map((site) => site.id), [
      'hongguo',
      if (SourceSite.isAvailable('huangdou')) 'huangdou',
    ]);
    expect(followedSources(const []), isEmpty);
  });

  test('titles match ignoring case, width and punctuation', () {
    final item = drama('a', title: '霸道总裁 · Love');
    expect(matchesFollowTitle(item, ''), isTrue);
    expect(matchesFollowTitle(item, '总裁love'), isTrue);
    expect(matchesFollowTitle(item, 'ＬＯＶＥ'), isTrue);
    expect(matchesFollowTitle(item, '王爷'), isFalse);
  });

  test('titles match pinyin initials', () {
    final item = drama('a', title: '霸道总裁 · Love');
    expect(matchesFollowTitle(item, 'BDZC'), isTrue);
    expect(matchesFollowTitle(item, 'zclove'), isTrue);
    expect(matchesFollowTitle(item, 'wy'), isFalse);
  });

  test('the update check covers every unfinished follow', () async {
    final store = await openStore();
    final repository = FakeRepository();
    final ongoing = drama('a');
    final finished = Drama(
      id: 'hongguo:b',
      source: 'hongguo',
      title: 'b',
      episodes: 80,
      releaseStatus: 'finished',
    );
    for (final item in [ongoing, finished]) {
      await store.toggleFavorite(item);
      repository.details[item.id] = dramaDetail(
        Drama(
          id: item.id,
          source: 'hongguo',
          title: item.title,
          episodes: 90,
          releaseStatus: item.releaseStatus,
        ),
      );
    }

    final updater = FollowUpdater(repository, store);
    addTearDown(updater.dispose);
    await updater.run();
    expect(repository.detailRequests, 1);
    expect(repository.seasonRequests, 2);
    expect(store.following(ongoing.id)?.newEpisodes, 10);
    expect(store.following(finished.id)?.hasUpdates, isFalse);
  });

  test('new released season notifies finished follow after baseline', () async {
    final store = await openStore();
    final repository = FakeRepository();
    var now = DateTime(2026, 11, 1);
    final season1 = Drama(
      id: 'hongguo:s1',
      source: 'hongguo',
      title: '系列剧 第一季',
      episodes: 60,
      releaseStatus: 'finished',
    );
    final season2 = Drama(
      id: 'hongguo:s2',
      source: 'hongguo',
      title: '系列剧 第二季',
      episodes: 0,
      onlineDate: '2099-01-01',
    );
    final season2Released = Drama(
      id: 'hongguo:s2',
      source: 'hongguo',
      title: '系列剧 第二季',
      episodes: 50,
      onlineDate: '2026-11-02',
    );
    final season3Released = Drama(
      id: 'hongguo:s3',
      source: 'hongguo',
      title: '系列剧 第三季',
      episodes: 40,
      onlineDate: '2026-11-05',
    );
    await store.toggleFavorite(season1);
    repository.seasonLists[season1.id] = [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2),
    ];

    final updater = FollowUpdater(repository, store, clock: () => now);
    addTearDown(updater.dispose);

    await updater.run();
    expect(repository.detailRequests, 0);
    expect(repository.seasonRequests, 1);
    expect(store.following(season1.id)?.seasonsSeeded, isTrue);
    expect(store.following(season1.id)?.hasUpdates, isFalse);

    repository.seasonLists[season1.id] = [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2Released),
    ];
    now = now.add(const Duration(hours: 12));
    await updater.run();
    expect(repository.seasonRequests, 1);

    now = now.add(const Duration(hours: 12));
    await updater.run();
    expect(repository.seasonRequests, 2);
    expect(store.following(season1.id)?.hasUpdates, isTrue);
    expect(store.following(season1.id)?.updateBadge, '第2季已上线');

    repository.seasonLists[season1.id] = [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2Released),
      DramaSeason(number: 3, drama: season3Released),
    ];
    now = now.add(const Duration(hours: 24));
    await updater.run();
    expect(store.following(season1.id)?.updateBadge, '更新2季');

    await store.saveWatch(watching(season2Released, episode: 1));
    expect(store.following(season1.id)?.updateBadge, '第3季已上线');

    await store.toggleFavorite(season3Released);
    expect(store.following(season1.id)?.hasUpdates, isFalse);
  });

  test('already released seasons at first check stay silent as baseline', () async {
    final store = await openStore();
    final repository = FakeRepository();
    final season1 = drama('s1', title: '系列剧1');
    final season2 = drama('s2', title: '系列剧2', episodes: 60);
    await store.toggleFavorite(season1);
    repository.seasonLists[season1.id] = [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2),
    ];

    final updater = FollowUpdater(repository, store);
    addTearDown(updater.dispose);
    await updater.run();

    expect(store.following(season1.id)?.seasonsSeeded, isTrue);
    expect(store.following(season1.id)?.hasUpdates, isFalse);
    expect(store.following(season1.id)?.seriesSeasons[season2.id]?.read, isTrue);
  });

  test('markUpdatesRead clears unread season badges and persists across restart', () async {
    final store = await openStore();
    final season1 = drama('s1', title: '系列剧1');
    final season2 = drama('s2', title: '系列剧2', episodes: 60);
    await store.toggleFavorite(season1);
    await store.observeFollowSeasons(season1.id, const []);
    await store.observeFollowSeasons(season1.id, [
      DramaSeason(number: 1, drama: season1),
      DramaSeason(number: 2, drama: season2),
    ]);
    expect(store.following(season1.id)?.updateBadge, '第2季已上线');

    final restarted = await restartStore(store);
    expect(restarted.following(season1.id)?.updateBadge, '第2季已上线');
    expect(restarted.following(season1.id)?.seasonsSeeded, isTrue);

    await restarted.markUpdatesRead(season1.id);
    expect(restarted.following(season1.id)?.hasUpdates, isFalse);
    expect(
      (await restartStore(restarted)).following(season1.id)?.hasUpdates,
      isFalse,
    );
  });

  test('non-hongguo season notice and 4-element followCheck round-trip', () {
    final state = FollowState.fromJson({
      'knownEpisodes': 10,
      'readEpisodes': 8,
      'seasonsSeeded': true,
      'seriesSeasons': {
        'sorani:2': {
          'id': 'sorani:2',
          'title': '第二季',
          'season': 2,
          'unit': '季',
          'read': false,
        },
      },
    });
    expect(state.updateBadge, '2 集更新 · 第2季已上线');
    expect(FollowState.fromJson(state.toJson()).updateBadge, '2 集更新 · 第2季已上线');

    final check = FollowCheck(
      DateTime.fromMillisecondsSinceEpoch(1000),
      failures: 1,
      seasonsCheckedAt: DateTime.fromMillisecondsSinceEpoch(2000),
      seasonFailures: 2,
    );
    final decoded = FollowCheck.fromJson(check.toJson());
    expect(decoded.checkedAt.millisecondsSinceEpoch, 1000);
    expect(decoded.failures, 1);
    expect(decoded.seasonsCheckedAt?.millisecondsSinceEpoch, 2000);
    expect(decoded.seasonFailures, 2);
  });

  test('groups multi-season follows by latest follow time and picks active season', () {
    final s1 = drama('s1', title: '长安风云 第一季', episodes: 60);
    final s2 = drama('s2', title: '长安风云 第二季', episodes: 50);
    final s3 = Drama(
      id: 'hongguo:s3',
      source: 'hongguo',
      title: '长安风云 第三季',
      episodes: 0,
      onlineDate: '2099-01-01',
    );
    final other = drama('other', title: '独立短剧', episodes: 40);
    final catalog = [
      SeriesSeasonEntry(id: s1.id, season: 1, title: s1.title),
      SeriesSeasonEntry(id: s2.id, season: 2, title: s2.title),
      SeriesSeasonEntry(id: s3.id, season: 3, title: s3.title),
    ];

    final follows = [s3, other, s1];
    final states = {
      s1.id: FollowState(
        knownEpisodes: 62,
        readEpisodes: 60,
        seriesCatalog: catalog,
        seasonsSeeded: true,
        seasonsCataloged: true,
      ),
      s3.id: const FollowState(knownEpisodes: 10, readEpisodes: 8),
      other.id: FollowState.initial(other),
    };
    final watches = {
      s1.id: WatchEntry(
        drama: s1,
        episode: 60,
        position: 99,
        duration: 100,
        updatedAt: DateTime(2026, 11, 1),
      ),
      s2.id: WatchEntry(
        drama: s2,
        episode: 12,
        position: 30,
        duration: 100,
        updatedAt: DateTime(2026, 11, 5),
      ),
    };

    final grouped = groupFollowedDramas(
      follows,
      stateOf: (id) => states[id],
      watchOf: (id) => watches[id],
    );
    expect(grouped.length, 2);
    final series = grouped.first;
    expect(series.isSeries, isTrue);
    expect(series.key, 'series:${s1.id}');
    expect(series.seasonCount, 3);
    expect(series.watchingSeason, 2);
    expect(series.displayDrama.id, s2.id);
    expect(series.followedIds, {s1.id, s3.id});
    expect(series.hasUpdates, isTrue);
    expect(series.updateBadge, '4 集更新');
    expect(matchesFollowEntry(series, '第三季'), isTrue);
    expect(matchesFollowEntry(series, 'CAFY'), isTrue);

    final single = grouped[1];
    expect(single.isSeries, isFalse);
    expect(single.key, other.id);
    expect(single.watchingSeason, isNull);
    expect(single.seasonCount, 0);
  });

  test('unwatched series picks lowest followed season and single-followed series still shows badge info', () {
    final s1 = drama('s1', title: '系列一', episodes: 60);
    final s2 = drama('s2', title: '系列二', episodes: 50);
    final s3 = drama('s3', title: '系列三', episodes: 40);
    final catalog = [
      SeriesSeasonEntry(id: s1.id, season: 1, title: s1.title),
      SeriesSeasonEntry(id: s2.id, season: 2, title: s2.title),
      SeriesSeasonEntry(id: s3.id, season: 3, title: s3.title),
    ];

    final twoFollowed = groupFollowedDramas(
      [s3, s2],
      stateOf: (id) => id == s3.id
          ? FollowState(seriesCatalog: catalog, seasonsCataloged: true)
          : FollowState.initial(s2),
      watchOf: (_) => null,
    );
    expect(twoFollowed.single.displayDrama.id, s2.id);
    expect(twoFollowed.single.watchingSeason, isNull);
    expect(twoFollowed.single.seasonCount, 3);

    final oneFollowed = groupFollowedDramas(
      [s1],
      stateOf: (_) => FollowState(seriesCatalog: catalog, seasonsCataloged: true),
      watchOf: (_) => null,
    );
    expect(oneFollowed.single.isSeries, isTrue);
    expect(oneFollowed.single.seasonCount, 3);
    expect(oneFollowed.single.watchingSeason, isNull);
  });

  test('prefers fresher followed metadata when merging watched active season', () {
    final s1Followed = Drama(
      id: 'hongguo:s1',
      source: 'hongguo',
      title: '测试系列 第一季',
      cover: 'https://example.com/fresh.jpg',
      episodes: 65,
    );
    final s1StaleWatch = Drama(
      id: 'hongguo:s1',
      source: 'hongguo',
      title: '测试系列 第一季',
      cover: 'https://example.com/old.jpg',
      episodes: 60,
      description: '旧简介',
    );
    final s2 = drama('s2', title: '测试系列 第二季', episodes: 50);
    final catalog = [
      SeriesSeasonEntry(id: s1Followed.id, season: 1, title: s1Followed.title),
      SeriesSeasonEntry(id: s2.id, season: 2, title: s2.title),
    ];

    final grouped = groupFollowedDramas(
      [s1Followed],
      stateOf: (_) => FollowState(
        knownEpisodes: 65,
        readEpisodes: 60,
        seriesCatalog: catalog,
        seasonsSeeded: true,
        seasonsCataloged: true,
      ),
      watchOf: (id) => id == s1Followed.id
          ? WatchEntry(
              drama: s1StaleWatch,
              episode: 60,
              position: 99,
              duration: 100,
              updatedAt: DateTime(2026, 11, 1),
            )
          : null,
    );
    expect(grouped.single.displayDrama.episodes, 65);
    expect(grouped.single.displayDrama.cover, 'https://example.com/fresh.jpg');
    expect(grouped.single.displayDrama.description, '旧简介');
  });

  test('normalizes malformed seriesCatalog entries so JSON round-trip always succeeds', () {
    final longTitle = '剧' * 350;
    final seasons = [
      DramaSeason(number: 1, drama: drama('s1', title: longTitle)),
      DramaSeason(number: 2, drama: drama('s2', title: '第二季')),
      DramaSeason(
        number: 3,
        drama: const Drama(id: 'invalid-id', source: 'hongguo', title: '非法ID'),
      ),
    ];
    final catalog = catalogFromDramaSeasons(seasons);
    expect(catalog.length, 2);
    expect(catalog.first.title.length, 300);

    final overflow = normalizeSeriesCatalog([
      for (var i = 1; i <= 205; i++)
        SeriesSeasonEntry(
          id: 'hongguo:s$i',
          season: i > 200 ? 200 : i,
          title: '第$i季',
        ),
    ]);
    expect(overflow.length, 200);

    final state = FollowState(
      knownEpisodes: 60,
      readEpisodes: 60,
      seriesCatalog: overflow,
      seasonsSeeded: true,
      seasonsCataloged: true,
    );
    final decoded = FollowState.fromJson(state.toJson());
    expect(decoded.seriesCatalog.length, 200);
  });

  test('observeFollowSeasons baseline propagates to sibling followed seasons without unread badge', () async {
    final store = await openStore();
    final s1 = drama('s1', title: '系列 第一季', episodes: 60);
    final s2 = drama('s2', title: '系列 第二季', episodes: 50);
    final s3 = drama('s3', title: '系列 第三季', episodes: 40);
    await store.toggleFavorite(s1);
    await store.toggleFavorite(s2);
    await store.observeFollowSeasons(
      s1.id,
      [
        DramaSeason(number: 1, drama: s1),
        DramaSeason(number: 2, drama: s2),
      ],
      baseline: true,
    );

    await store.observeFollowSeasons(
      s1.id,
      [
        DramaSeason(number: 1, drama: s1),
        DramaSeason(number: 2, drama: s2),
        DramaSeason(number: 3, drama: s3),
      ],
      baseline: true,
    );

    expect(store.following(s1.id)?.hasUpdates, isFalse);
    expect(store.following(s2.id)?.hasUpdates, isFalse);
    expect(store.following(s2.id)?.seriesCatalog.length, 3);
  });

  test('FollowUpdater backfills legacy follows missing seriesCatalog and deduplicates same-series requests', () async {
    final store = await openStore();
    final repository = FakeRepository();
    var now = DateTime(2026, 11, 10, 12);
    final s1 = Drama(
      id: 'hongguo:s1',
      source: 'hongguo',
      title: '测试系列 第1季',
      episodes: 60,
      releaseStatus: 'finished',
    );
    final s2 = Drama(
      id: 'hongguo:s2',
      source: 'hongguo',
      title: '测试系列 第2季',
      episodes: 50,
      releaseStatus: 'finished',
    );
    final single = Drama(
      id: 'hongguo:solo',
      source: 'hongguo',
      title: '单季剧',
      episodes: 40,
      releaseStatus: 'finished',
    );
    await store.toggleFavorite(s1);
    await store.toggleFavorite(s2);
    await store.toggleFavorite(single);

    await store.saveFollowChecks({
      s1.id: FollowCheck(now, seasonsCheckedAt: now.subtract(const Duration(hours: 1))),
      s2.id: FollowCheck(now, seasonsCheckedAt: now.subtract(const Duration(hours: 1))),
      single.id: FollowCheck(now, seasonsCheckedAt: now.subtract(const Duration(hours: 1))),
    }, epoch: store.profileEpoch);
    repository.seasonLists[s1.id] = [
      DramaSeason(number: 1, drama: s1),
      DramaSeason(number: 2, drama: s2),
    ];
    repository.seasonLists[s2.id] = repository.seasonLists[s1.id]!;

    final updater = FollowUpdater(repository, store, clock: () => now);
    addTearDown(updater.dispose);
    await updater.run();

    expect(repository.seasonRequests, 2);
    expect(store.following(s1.id)?.seasonsCataloged, isTrue);
    expect(store.following(s1.id)?.seriesCatalog.length, 2);
    expect(store.following(s2.id)?.seasonsCataloged, isTrue);
    expect(store.following(s2.id)?.seriesCatalog.length, 2);
    expect(store.following(single.id)?.seasonsCataloged, isTrue);
    expect(store.following(single.id)?.seriesCatalog, isEmpty);

    now = now.add(const Duration(hours: 1));
    await updater.run();
    expect(repository.seasonRequests, 2);
  });

  test('markUpdatesReadBatch clears updates across all followed seasons in one call', () async {
    final store = await openStore();
    final s1 = drama('s1', episodes: 60);
    final s2 = drama('s2', episodes: 50);
    await store.toggleFavorite(s1);
    await store.toggleFavorite(s2);
    await store.refreshDramas([
      drama('s1', episodes: 65),
      drama('s2', episodes: 55),
    ]);
    expect(store.following(s1.id)?.hasUpdates, isTrue);
    expect(store.following(s2.id)?.hasUpdates, isTrue);

    await store.markUpdatesReadBatch([s1.id, s2.id]);
    expect(store.following(s1.id)?.hasUpdates, isFalse);
    expect(store.following(s2.id)?.hasUpdates, isFalse);
  });
}
