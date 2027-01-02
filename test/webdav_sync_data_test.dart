import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  group('WebDavConfig', () {
    test('normalizes base url, nested directories and target file uri', () {
      const config = WebDavConfig(
        url: 'https://dav.example.com/dav',
        directory: '/guoapp/sync/',
        username: 'user',
        password: 'secret',
      );
      config.validate();
      expect(config.baseUri().toString(), 'https://dav.example.com/dav/');
      expect(config.directoryUris().map((u) => u.toString()).toList(), [
        'https://dav.example.com/dav/guoapp/',
        'https://dav.example.com/dav/guoapp/sync/',
      ]);
      expect(
        config.fileUri('sync-default.json').toString(),
        'https://dav.example.com/dav/guoapp/sync/sync-default.json',
      );
      expect(config.displayLocation, 'https://dav.example.com/dav/guoapp/sync');
    });

    test('rejects unsupported scheme and path traversal segments', () {
      expect(
        () => const WebDavConfig(url: 'ftp://example.com/dav').validate(),
        throwsFormatException,
      );
      expect(
        () => const WebDavConfig(
          url: 'https://example.com/dav',
          directory: '../secret',
        ).validate(),
        throwsFormatException,
      );
    });
  });

  group('mergeSyncSnapshots', () {
    final now = DateTime.utc(2026, 11, 30, 12, 0);
    final t1 = DateTime.utc(2026, 11, 30, 10, 0);
    final t2 = DateTime.utc(2026, 11, 30, 11, 0);
    final t3 = DateTime.utc(2026, 11, 30, 11, 30);

    test('merges watch history by latest timestamp and preserves metadata', () {
      final localDrama = drama('1', title: '剧一', episodes: 60);
      final remoteDrama = Drama(
        id: localDrama.id,
        source: localDrama.source,
        sourceId: localDrama.sourceId,
        title: '剧一',
        description: '更详细的简介',
        episodes: 80,
      );
      final local = SyncSnapshot(
        history: [
          WatchEntry(
            drama: localDrama,
            episode: 3,
            position: 40,
            duration: 120,
            updatedAt: t2,
          ),
          WatchEntry(
            drama: drama('2', title: '剧二'),
            episode: 1,
            position: 10,
            duration: 120,
            updatedAt: t1,
          ),
        ],
        favorites: const [],
        followStates: const {},
      );
      final remote = SyncSnapshot(
        history: [
          WatchEntry(
            drama: remoteDrama,
            episode: 2,
            position: 90,
            duration: 120,
            updatedAt: t1,
          ),
          WatchEntry(
            drama: drama('3', title: '剧三'),
            episode: 5,
            position: 20,
            duration: 120,
            updatedAt: t3,
          ),
        ],
        favorites: const [],
        followStates: const {},
      );

      final result = mergeSyncSnapshots(local, remote, now: now);
      expect(result.localChanged, isTrue);
      expect(result.remoteChanged, isTrue);
      expect(result.merged.history.map((e) => e.drama.id).toList(), [
        drama('3').id,
        drama('1').id,
        drama('2').id,
      ]);
      final mergedFirst = result.merged.history[1];
      expect(mergedFirst.episode, 3);
      expect(mergedFirst.position, 40);
      expect(mergedFirst.drama.description, '更详细的简介');

      final secondPass = mergeSyncSnapshots(
        result.merged,
        result.merged,
        now: now,
      );
      expect(secondPass.localChanged, isFalse);
      expect(secondPass.remoteChanged, isFalse);
    });

    test('respects history tombstones and clear timestamps', () {
      final a = drama('a');
      final b = drama('b');
      final c = drama('c');
      final local = SyncSnapshot(
        history: [
          WatchEntry(
            drama: a,
            episode: 1,
            position: 20,
            duration: 100,
            updatedAt: t1,
          ),
          WatchEntry(
            drama: b,
            episode: 2,
            position: 30,
            duration: 100,
            updatedAt: t1,
          ),
          WatchEntry(
            drama: c,
            episode: 4,
            position: 50,
            duration: 100,
            updatedAt: t3,
          ),
        ],
        favorites: const [],
        followStates: const {},
      );
      final remote = SyncSnapshot(
        history: const [],
        favorites: const [],
        followStates: const {},
        meta: SyncMeta(
          historyClearedAt: t2.millisecondsSinceEpoch,
          historyDeletedAt: {a.id: t2.millisecondsSinceEpoch},
        ),
      );

      final result = mergeSyncSnapshots(local, remote, now: now);
      expect(result.merged.history.map((e) => e.drama.id).toList(), [c.id]);
    });

    test(
      'prevents unfollowed legacy favorites from resurrecting and allows re-follow',
      () {
        final a = drama('a', title: '旧追剧');
        final b = drama('b', title: '保留追剧');
        final c = drama('c', title: '重追剧');

        final localLegacy = SyncSnapshot(
          history: const [],
          favorites: [a, b, c],
          followStates: {
            a.id: FollowState.initial(a),
            b.id: FollowState.initial(b),
            c.id: FollowState.initial(c),
          },
        );
        final remoteAfterEdits = SyncSnapshot(
          history: const [],
          favorites: [b, c],
          followStates: {
            b.id: FollowState.initial(b),
            c.id: FollowState.initial(c),
          },
          meta: SyncMeta(
            favoriteUpdatedAt: {
              b.id: t1.millisecondsSinceEpoch,
              c.id: t3.millisecondsSinceEpoch,
            },
            favoriteDeletedAt: {a.id: t2.millisecondsSinceEpoch},
          ),
        );

        final merged = mergeSyncSnapshots(
          localLegacy,
          remoteAfterEdits,
          now: now,
        );
        expect(merged.merged.favorites.map((d) => d.id).toList(), [b.id, c.id]);
        expect(
          merged.merged.meta.favoriteDeletedAt[a.id],
          t2.millisecondsSinceEpoch,
        );

        final reFollowed = SyncSnapshot(
          history: const [],
          favorites: [b, c, a],
          followStates: {
            ...merged.merged.followStates,
            a.id: FollowState.initial(a),
          },
          meta: merged.merged.meta.copyWith(
            favoriteUpdatedAt: {
              ...merged.merged.meta.favoriteUpdatedAt,
              a.id: t3.millisecondsSinceEpoch,
            },
            favoriteDeletedAt: const {},
          ),
        );
        final afterReFollow = mergeSyncSnapshots(
          reFollowed,
          merged.merged,
          now: now,
        );
        expect(afterReFollow.merged.favorites.map((d) => d.id).toList(), [
          b.id,
          a.id,
          c.id,
        ]);
        expect(afterReFollow.merged.meta.favoriteDeletedAt, isEmpty);
      },
    );

    test(
      'merges FollowState read progress and season notices monotonically',
      () {
        final anchor = drama('s1', episodes: 50);
        final season2 = drama('s2', title: '第二季');
        final season3 = drama('s3', title: '第三季');
        final local = SyncSnapshot(
          history: [
            WatchEntry(
              drama: season2,
              episode: 1,
              position: 10,
              duration: 100,
              updatedAt: t2,
            ),
          ],
          favorites: [anchor, season3],
          followStates: {
            anchor.id: FollowState(
              knownEpisodes: 60,
              readEpisodes: 55,
              seasonsSeeded: true,
              seriesSeasons: {
                season2.id: SeriesSeasonNotice(
                  id: season2.id,
                  title: '第二季',
                  season: 2,
                  unit: '季',
                  read: false,
                ),
                season3.id: SeriesSeasonNotice(
                  id: season3.id,
                  title: '第三季',
                  season: 3,
                  unit: '季',
                  read: false,
                ),
              },
            ),
            season3.id: FollowState.initial(season3),
          },
        );
        final remote = SyncSnapshot(
          history: const [],
          favorites: [anchor],
          followStates: {
            anchor.id: const FollowState(
              knownEpisodes: 70,
              readEpisodes: 65,
              seasonsSeeded: false,
            ),
          },
        );

        final result = mergeSyncSnapshots(local, remote, now: now);
        final state = result.merged.followStates[anchor.id]!;
        expect(state.knownEpisodes, 70);
        expect(state.readEpisodes, 65);
        expect(state.seasonsSeeded, isTrue);
        expect(state.seriesSeasons.containsKey(season3.id), isFalse);
        expect(state.seriesSeasons[season2.id]?.read, isTrue);
      },
    );

    test(
      'merges and round-trips FollowState seriesCatalog across sync snapshots',
      () {
        final s1 = drama('s1', title: '系列 第一季');
        final s2 = drama('s2', title: '系列 第二季');
        final s3 = drama('s3', title: '系列 第三季');
        final local = SyncSnapshot(
          history: const [],
          favorites: [s1],
          followStates: {
            s1.id: FollowState(
              knownEpisodes: 60,
              readEpisodes: 60,
              seasonsSeeded: true,
              seasonsCataloged: true,
              seriesCatalog: [
                SeriesSeasonEntry(id: s1.id, season: 1, title: s1.title),
                SeriesSeasonEntry(id: s2.id, season: 2, title: s2.title),
              ],
            ),
          },
        );
        final remote = SyncSnapshot(
          history: const [],
          favorites: [s1],
          followStates: {
            s1.id: FollowState(
              knownEpisodes: 60,
              readEpisodes: 60,
              seasonsSeeded: true,
              seasonsCataloged: true,
              seriesCatalog: [
                SeriesSeasonEntry(id: s1.id, season: 1, title: s1.title),
                SeriesSeasonEntry(id: s2.id, season: 2, title: s2.title),
                SeriesSeasonEntry(id: s3.id, season: 3, title: s3.title),
              ],
            ),
          },
        );

        final merged = mergeSyncSnapshots(local, remote, now: now).merged;
        final decoded = SyncSnapshot.decode(merged.encode());
        final state = decoded.followStates[s1.id]!;
        expect(state.seasonsCataloged, isTrue);
        expect(state.seriesCatalog.map((e) => e.id).toList(), [
          s1.id,
          s2.id,
          s3.id,
        ]);
        expect(state.seriesCatalog.map((e) => e.season).toList(), [1, 2, 3]);
      },
    );

    test('SyncSnapshot round-trips through encode and decode', () {
      final item = drama('1', episodes: 30);
      final snapshot = SyncSnapshot(
        history: [watching(item, episode: 4, position: 15)],
        favorites: [item],
        followStates: {
          item.id: const FollowState(knownEpisodes: 40, readEpisodes: 30),
        },
        recentSearches: const ['甜宠', '古装'],
        meta: SyncMeta(
          favoriteUpdatedAt: {item.id: t1.millisecondsSinceEpoch},
          historyClearedAt: 100,
          searchUpdatedAt: {
            recentSearchKey('甜宠'): t2.millisecondsSinceEpoch,
            recentSearchKey('古装'): t1.millisecondsSinceEpoch,
          },
          searchClearedAt: 50,
        ),
        updatedAt: now,
      );
      final decoded = SyncSnapshot.decode(snapshot.encode());
      expect(decoded.history.single.episode, 4);
      expect(decoded.favorites.single.id, item.id);
      expect(decoded.followStates[item.id]?.newEpisodes, 10);
      expect(decoded.recentSearches, ['甜宠', '古装']);
      expect(
        decoded.meta.favoriteUpdatedAt[item.id],
        t1.millisecondsSinceEpoch,
      );
      expect(decoded.meta.historyClearedAt, 100);
      expect(
        decoded.meta.searchUpdatedAt[recentSearchKey('甜宠')],
        t2.millisecondsSinceEpoch,
      );
      expect(decoded.meta.searchClearedAt, 50);
    });

    test(
      'merges recent searches with tombstones, clears, and 100-item cap',
      () {
        final local = SyncSnapshot(
          history: const [],
          favorites: const [],
          followStates: const {},
          recentSearches: const ['重生', '甜宠', '战神'],
          meta: SyncMeta(
            searchUpdatedAt: {
              recentSearchKey('重生'): t3.millisecondsSinceEpoch,
              recentSearchKey('甜宠'): t1.millisecondsSinceEpoch,
              recentSearchKey('战神'): t2.millisecondsSinceEpoch,
            },
            searchDeletedAt: {recentSearchKey('古装'): t2.millisecondsSinceEpoch},
          ),
        );
        final remote = SyncSnapshot(
          history: const [],
          favorites: const [],
          followStates: const {},
          recentSearches: const ['悬疑', '古装', '甜宠'],
          meta: SyncMeta(
            searchUpdatedAt: {
              recentSearchKey('悬疑'): t2.millisecondsSinceEpoch + 1000,
              recentSearchKey('古装'): t1.millisecondsSinceEpoch,
              recentSearchKey('甜宠'): t1.millisecondsSinceEpoch,
            },
            searchDeletedAt: {recentSearchKey('甜宠'): t2.millisecondsSinceEpoch},
          ),
        );

        final result = mergeSyncSnapshots(local, remote, now: now);
        expect(result.localChanged, isTrue);
        expect(result.remoteChanged, isTrue);
        expect(result.merged.recentSearches, ['重生', '悬疑', '战神']);

        final cleared = SyncSnapshot(
          history: const [],
          favorites: const [],
          followStates: const {},
          recentSearches: const ['新词'],
          meta: SyncMeta(
            searchUpdatedAt: {
              recentSearchKey('新词'): t3.millisecondsSinceEpoch + 2000,
            },
            searchClearedAt: t3.millisecondsSinceEpoch + 1000,
          ),
        );
        final afterClear = mergeSyncSnapshots(result.merged, cleared, now: now);
        expect(afterClear.merged.recentSearches, ['新词']);

        final manyLocal = SyncSnapshot(
          history: const [],
          favorites: const [],
          followStates: const {},
          recentSearches: [for (var i = 1; i <= 60; i++) '甲$i'],
          meta: SyncMeta(
            searchUpdatedAt: {
              for (var i = 1; i <= 60; i++)
                recentSearchKey('甲$i'): t1.millisecondsSinceEpoch + i * 2,
            },
          ),
        );
        final manyRemote = SyncSnapshot(
          history: const [],
          favorites: const [],
          followStates: const {},
          recentSearches: [for (var i = 1; i <= 60; i++) '乙$i'],
          meta: SyncMeta(
            searchUpdatedAt: {
              for (var i = 1; i <= 60; i++)
                recentSearchKey('乙$i'): t1.millisecondsSinceEpoch + i * 2 + 1,
            },
          ),
        );
        final capped = mergeSyncSnapshots(manyLocal, manyRemote, now: now);
        expect(capped.merged.recentSearches.length, webDavMaxRecentSearches);
        expect(capped.merged.recentSearches.first, '乙60');
        expect(
          capped.merged.meta.searchUpdatedAt.length,
          webDavMaxRecentSearches,
        );
        final second = mergeSyncSnapshots(
          capped.merged,
          capped.merged,
          now: now,
        );
        expect(second.localChanged, isFalse);
        expect(second.remoteChanged, isFalse);
      },
    );
  });
}
