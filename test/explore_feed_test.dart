import 'package:duanju_app/explore_feed.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _CategoryRepository extends FakeRepository {
  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        [drama('$category-$page', source: source, title: '$category:$page')],
        hasMore: page < 3,
        page: page,
      );
}

class _TrackingRepository extends FakeRepository {
  int recommendationCancels = 0;

  @override
  Future<void> cancelRecommendations() async {
    recommendationCancels++;
  }
}

Future<ExploreFeed> _open(
  FakeRepository repository, [
  Future<void> Function(LocalStore store)? prepare,
]) async {
  final store = await openStore();
  await prepare?.call(store);
  final explore = ExploreFeed(repository, store);
  addTearDown(explore.dispose);
  await pumpEventQueue();
  return explore;
}

List<String> _titles(ExploreFeed explore) => [
  for (final item in explore.items) item.title,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'children keep independent feeds, parent selection and page cursors',
    () async {
      final repository = _CategoryRepository()
        ..categoryList = const [
          CatalogCategory(
            'film',
            '电影',
            children: [
              CatalogCategory('film_action', '动作'),
              CatalogCategory('film_comedy', '喜剧'),
            ],
          ),
          CatalogCategory(
            'series',
            '剧集',
            children: [CatalogCategory('series_action', '动作')],
          ),
          CatalogCategory('sport', '体育'),
        ];
      final explore = await _open(repository);
      expect(explore.tabs.map((t) => t.id), isNot(contains('film_action')));
      explore.select('film');
      final parent = explore.feed;
      explore.selectChild('film_action');
      await pumpEventQueue();
      expect(explore.tab.id, 'film');
      expect(explore.selection.id, 'film_action');
      final first = explore.feed!;
      await first.loadMore();
      expect(_titles(explore), ['film_action:1', 'film_action:2']);
      explore.selectChild('series_action');
      expect(explore.feed, same(first));
      explore.select('series');
      explore.selectChild('series_action');
      await pumpEventQueue();
      expect(_titles(explore), ['series_action:1']);
      explore.select('sport');
      expect(explore.selection.id, 'sport');
      explore.select('film');
      expect(explore.feed, same(first));
      await explore.feed!.loadMore();
      expect(_titles(explore).last, 'film_action:3');
      expect(
        repository.catalogRequests
            .where((r) => r.contains('|film_action|'))
            .length,
        3,
      );
      explore.selectChild('film');
      expect(explore.feed, same(parent));
      expect(_titles(explore), ['film:1']);
      explore.selectChild('film_comedy');
      await explore.refresh();
      expect(repository.catalogRequests, contains('hongguo|film_comedy||1!'));
      if (allSourcesEnabled) {
        await explore.store.setSource('hanxiaoquan');
        await pumpEventQueue();
        explore.select('film');
        expect(explore.selection.id, 'film');
        expect(explore.feed, isNot(same(parent)));
      }
    },
  );

  test('hongguo opens on picks with the first one featured', () async {
    final explore = await _open(FakeRepository());
    expect(explore.source?.id, 'hongguo');
    expect(
      [for (final tab in explore.tabs) tab.id],
      [recommendTab.id, '', 'short_play', 'local:未分类'],
    );
    expect(explore.recommending, isTrue);
    expect(explore.featured?.title, '推荐剧一');
    expect(_titles(explore), ['推荐剧二', '推荐剧三']);
    final tail = explore.items;
    expect(explore.items, same(tail));
    explore.feed!.update(drama('new', title: '无关更新'));
    expect(explore.items, same(tail));
    explore.feed!.update(drama('r2', title: '新标题'));
    expect(explore.items.first.title, '新标题');
    expect(tail.first.title, '推荐剧二');
  });

  test('recent watching takes the lead on the first tab only', () async {
    final explore = await _open(
      FakeRepository(),
      (store) => store.saveWatch(watching(drama('w'), episode: 4)),
    );
    expect(explore.resume?.episode, 4);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.resume, isNull);
    expect(_titles(explore), ['分类short_play']);
  });

  test('disabling explore banner hides resume and featured cards', () async {
    final explore = await _open(FakeRepository(), (store) async {
      await store.setExploreBanner(false);
      await store.saveWatch(watching(drama('w'), episode: 4));
    });
    expect(explore.resume, isNull);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);

    await explore.store.setExploreBanner(true);
    expect(explore.resume?.episode, 4);

    await explore.store.clearHistory();
    expect(explore.featured?.title, '推荐剧一');
    expect(_titles(explore), ['推荐剧二', '推荐剧三']);

    await explore.store.setExploreBanner(false);
    expect(explore.featured, isNull);
    expect(_titles(explore), ['推荐剧一', '推荐剧二', '推荐剧三']);
  });

  test(
    'a visited tab comes back with its list, without asking again',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      final picks = explore.feed;
      final requests = repository.recommendRequests.length;

      explore.select('short_play');
      await pumpEventQueue();
      expect(_titles(explore), ['分类short_play']);

      explore.select(recommendTab.id);
      expect(explore.feed, same(picks));
      expect(_titles(explore), ['推荐剧二', '推荐剧三']);
      await pumpEventQueue();
      expect(repository.recommendRequests.length, requests);
    },
  );

  test(
    'only changing source cancels retained recommendations during navigation',
    () async {
      final repository = _TrackingRepository();
      final explore = await _open(repository);
      final before = repository.recommendationCancels;
      explore.select('');
      await pumpEventQueue();
      expect(repository.recommendationCancels, before);
      await explore.store.setSourceEnabled('hongguo', false);
      await pumpEventQueue();
      expect(repository.recommendationCancels, greaterThan(before));
    },
  );

  test('refresh forces the current tab only', () async {
    final repository = FakeRepository();
    final explore = await _open(repository);
    await explore.refresh();
    expect(repository.recommendRequests.last, (more: false, force: true));

    explore.select('short_play');
    await pumpEventQueue();
    await explore.refresh();
    expect(
      repository.catalogRequests.where((request) => request.endsWith('!')),
      ['hongguo|short_play||1!'],
    );
  });

  test(
    'neighbors of a loaded tab are fetched ahead on their own lane',
    () async {
      final repository = FakeRepository();
      final explore = await _open(repository);
      expect(repository.catalogRequests, ['hongguo|||1']);

      explore.select('');
      expect(explore.feed!.loading, isFalse);
      expect(_titles(explore), ['分类']);
      await pumpEventQueue();
      expect(repository.catalogRequests, [
        'hongguo|||1',
        'hongguo|short_play||1',
      ]);
      expect(repository.catalogLanes.toSet(), hasLength(2));
      await explore.refresh();
      expect(repository.catalogLanes.last, repository.catalogLanes.first);
    },
  );

  test('ranking boards of this source follow all, with their ranks', () async {
    final repository = FakeRepository()
      ..boardList = const [
        RankingBoard(id: 'hongguo-hot', source: 'hongguo', name: '总热播榜'),
        RankingBoard(id: 'huangdou-all', source: 'huangdou', name: '总榜'),
      ];
    final explore = await _open(repository);
    final tabs = explore.tabs;
    expect(
      [for (final tab in tabs) tab.name],
      ['推荐', '全部', '总热播榜', '真人剧', '未分类'],
    );
    expect(explore.resume, isNull);

    explore.select(tabs[2].id);
    await pumpEventQueue();
    expect(explore.featured, isNull);
    expect(_titles(explore), ['hongguo-hot第1名', 'hongguo-hot第2名']);
    await explore.feed!.loadMore();
    expect(
      [for (final item in explore.items) explore.rankOf(item)],
      [1, 2, 3, 4],
    );
    await explore.refresh();
    expect(repository.rankingRequests, [
      'hongguo-hot|1',
      'hongguo-hot|2',
      'hongguo-hot|1!',
    ]);

    explore.select('short_play');
    await pumpEventQueue();
    expect(explore.rankOf(explore.items.single), isNull);
  });

  test('turning the source off moves on, then back when it returns', () async {
    late LocalStore store;
    final explore = await _open(FakeRepository(), (value) async {
      store = value;
    });
    await store.setSourceEnabled('hongguo', false);
    await pumpEventQueue();
    expect(explore.source?.id, allSourcesEnabled ? 'hanxiaoquan' : null);
    expect(explore.feed == null, !allSourcesEnabled);

    await store.setSourceEnabled('hongguo', true);
    await pumpEventQueue();
    expect(explore.source?.id, 'hongguo');
    expect(explore.featured?.title, '推荐剧一');
  });

  test('loaded and updated dramas refresh saved records', () async {
    final repository = FakeRepository();
    late LocalStore store;
    final explore = await _open(repository, (value) async {
      store = value;
      await store.toggleFavorite(drama('r1', title: '旧名'));
    });
    expect(store.favorites.single.title, '推荐剧一');

    repository.catalogUpdates.publish(drama('r2', title: '新名'));
    await pumpEventQueue();
    expect(_titles(explore), ['新名', '推荐剧三']);
  });

  test(
    'switching sources does not reuse cached resume from another source',
    () async {
      if (!allSourcesEnabled) return;
      late LocalStore store;
      final explore = await _open(FakeRepository(), (value) async {
        store = value;
        await store.setSource('hanxiaoquan');
        await store.saveWatch(
          watching(drama('h1', source: 'hanxiaoquan'), episode: 3),
        );
      });
      expect(explore.source?.id, 'hanxiaoquan');
      expect(explore.resume?.drama.source, 'hanxiaoquan');

      await store.setSource('guipian');
      await pumpEventQueue();
      expect(explore.source?.id, 'guipian');
      expect(explore.resume, isNull);
    },
  );
}
