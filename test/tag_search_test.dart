import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/drama_feed.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Drama _show(
  String id, {
  String source = 'hongguo',
  String title = '',
  List<String> tags = const [],
  String category = '',
}) => Drama(
  id: '$source:$id',
  source: source,
  title: title.isEmpty ? id : title,
  tags: tags,
  category: category,
  episodes: 1,
);

class _TagRepository extends FakeRepository {
  int categoryCalls = 0;
  bool categoryFailure = false;
  Completer<void>? categoryGate;
  Completer<void>? cacheGate;

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) async {
    await cacheGate?.future;
    return super.cached(source, category: category);
  }

  CatalogPage result = CatalogPage(const []);

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    categoryCalls++;
    await categoryGate?.future;
    if (categoryFailure) throw StateError('categories unavailable');
    return categoryList;
  }

  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        result.items,
        hasMore: result.hasMore,
        warning: result.warning,
        page: page,
        fresh: result.fresh,
      );
}

void main() {
  test(
    'tag matching is exact and uses tags instead of titles or descriptions',
    () {
      expect(matchesDramaTag(_show('a', tags: [' 玄幻 ']), '玄幻'), isTrue);
      expect(matchesDramaTag(_show('b', tags: ['玄幻仙侠']), '玄幻'), isFalse);
      expect(
        matchesDramaTag(_show('c', title: '玄幻精选', tags: ['都市']), '玄幻'),
        isFalse,
      );
      expect(matchesDramaTag(_show('d', tags: ['ＡＩ 剧']), 'ai剧'), isTrue);
      expect(matchesDramaTag(_show('e', category: '玄幻'), '玄幻'), isTrue);
      expect(
        matchesDramaTag(_show('f', tags: ['都市'], category: '玄幻'), '玄幻'),
        isFalse,
      );
      expect(matchesDramaTag(_show('g', tags: ['']), ' '), isFalse);
    },
  );

  test(
    'known tag uses its category and catalog pagination without a keyword',
    () async {
      final repository = _TagRepository()
        ..categoryList = const [
          CatalogCategory('short_play', '玄幻'),
          CatalogCategory('tag:cate_1', '玄幻'),
        ]
        ..result = CatalogPage([
          _show('one', tags: ['玄幻']),
        ], hasMore: true);
      final catalog = SourceCatalog(
        repository,
        const SourceSite('hongguo', '红果', ''),
      );
      final first = await catalog.searchTag('玄幻');
      final second = await catalog.searchTag('玄幻', page: 2);
      expect(repository.catalogRequests, [
        'hongguo|tag:cate_1||1',
        'hongguo|tag:cate_1||2',
      ]);
      expect(repository.categoryCalls, 1);
      expect(first.hasMore, isTrue);
      expect(second.page, 2);
      expect(catalog.tagSearchLimited, isFalse);
    },
  );

  test(
    'unknown tag merges cache and search while excluding prefix and title matches',
    () async {
      final repository = _TagRepository()
        ..cachedPages['hongguo|'] = CatalogPage([
          _show('cached', tags: ['玄幻']),
          _show('prefix', tags: ['玄幻仙侠']),
          _show('foreign', source: 'other', tags: ['玄幻']),
        ])
        ..result = CatalogPage([
          _show('remote', tags: ['玄幻']),
          _show('title', title: '玄幻故事', tags: ['都市']),
        ], hasMore: true);
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      final result = await catalog.searchTag('玄幻');
      expect(result.items.map((item) => item.id), [
        'hongguo:cached',
        'hongguo:remote',
      ]);
      expect(repository.catalogRequests, ['hongguo||玄幻|1']);
      expect(result.hasMore, isTrue);
      expect(catalog.tagSearchLimited, isTrue);
    },
  );

  test('only tag fallback requests all cached categories', () async {
    final reads = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      nativeRequest: (body) async {
        final request = jsonDecode(body) as Map<String, dynamic>;
        if (request['action'] == 'cached') reads.add(request);
        return {
          'ok': true,
          'data': {
            'items': [
              if (request['allCategories'] == true)
                _show('comic', tags: ['逆袭']).toJson(),
            ],
          },
        };
      },
    );
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.cached(CatalogCategory.all);
    final result = await catalog.searchTag('逆袭');
    expect(result.items.single.id, 'hongguo:comic');
    expect(reads.map((r) => r['allCategories']), [null, true]);
    expect(reads.last['source'], 'hongguo');
  });

  test('failed category lookup still finds exact local tags', () async {
    final repository = _TagRepository()..categoryFailure = true;
    repository.cachedPages['hongguo|'] = CatalogPage([
      _show('cached', tags: ['玄幻']),
    ]);
    final result = await SourceCatalog(
      repository,
      SourceSite.byId('hongguo'),
    ).searchTag('玄幻');
    expect(result.items.single.id, 'hongguo:cached');
  });

  test(
    'search failure retains matching seed and supplies a retry warning',
    () async {
      final repository = _TagRepository()..failure = 'offline';
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      final result = await catalog.searchTag(
        '玄幻',
        seed: _show('seed', tags: ['玄幻']),
      );
      expect(result.items.single.id, 'hongguo:seed');
      expect(result.warning, isNotEmpty);
    },
  );

  test(
    'search failure without matching local content remains an error',
    () async {
      final repository = _TagRepository()..failure = 'offline';
      await expectLater(
        SourceCatalog(repository, SourceSite.byId('hongguo')).searchTag('玄幻'),
        throwsA(isA<Exception>()),
      );
    },
  );

  test('empty tag values allow category matching', () {
    final drama = _show('a', tags: ['', '  ', '---'], category: '玄幻');
    expect(matchesDramaTag(drama, '玄幻'), isTrue);
  });

  test('tag keys keep punctuation when matching records and topics', () async {
    expect(matchesDramaTag(_show('a', tags: ['12']), '1-2'), isFalse);
    expect(matchesDramaTag(_show('b', category: '１ －２'), '1-2'), isTrue);
    expect(matchesDramaTag(_show('c', tags: ['Ａ／Ｂ']), 'a/b'), isTrue);
    expect(matchesDramaTag(_show('d', tags: ['a/b']), 'ab'), isFalse);
    final repository = _TagRepository()
      ..categoryList = const [
        CatalogCategory('tag:plain', '12'),
        CatalogCategory('tag:hyphen', '１－２'),
      ];
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.searchTag('1-2');
    expect(repository.catalogRequests.single, 'hongguo|tag:hyphen||1');
  });

  test('detail tags survive abbreviated cache and search records', () async {
    final seed = _show('one', tags: ['玄幻', '逆袭']);
    final abbreviated = _show('one', tags: ['玄幻']);
    final repository = _TagRepository()
      ..cachedPages['hongguo|'] = CatalogPage([abbreviated])
      ..result = CatalogPage([abbreviated], hasMore: true);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    for (final page in [1, 2]) {
      final result = await catalog.searchTag('逆袭', page: page, seed: seed);
      expect(result.items.single.tags, seed.tags);
    }
  });

  test('a channel with the same name is not a tag', () async {
    final repository = _TagRepository()
      ..categoryList = const [CatalogCategory('novel', '小说')]
      ..result = CatalogPage([
        _show('other', tags: ['都市']),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    expect((await catalog.searchTag('小说')).items, isEmpty);
    expect(repository.catalogRequests, ['hongguo||小说|1']);
  });

  test(
    'fallback pagination keeps its mode and drops outdated matches',
    () async {
      final repository = _TagRepository()
        ..categoryFailure = true
        ..categoryList = const [CatalogCategory('tag:cate_1', '玄幻')]
        ..result = CatalogPage([
          _show('one', tags: ['玄幻']),
        ], hasMore: true);
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      final feed = DramaFeed(
        load: (page, _) => catalog.searchTag('玄幻', page: page),
      );
      addTearDown(feed.dispose);
      await feed.reload();
      expect(feed.items.single.id, 'hongguo:one');
      repository
        ..categoryFailure = false
        ..result = CatalogPage([
          _show('one', tags: ['都市']),
          _show('two', tags: ['玄幻']),
        ]);
      await feed.loadMore();
      expect(repository.catalogRequests, ['hongguo||玄幻|1', 'hongguo||玄幻|2']);
      expect(feed.items.single.id, 'hongguo:two');
      await feed.reload();
      expect(repository.catalogRequests.last, 'hongguo|tag:cate_1||1');
    },
  );

  test('failed topic uses local matches until a successful retry', () async {
    final repository = _TagRepository()
      ..categoryList = const [CatalogCategory('tag:cate_1', '玄幻')]
      ..cachedPages['hongguo|'] = CatalogPage([
        _show('cached', tags: ['玄幻']),
        _show('other'),
      ])
      ..failure = 'offline';
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    final feed = DramaFeed(
      load: (page, _) => catalog.searchTag('玄幻', page: page),
    );
    addTearDown(feed.dispose);
    await feed.reload();
    expect(feed.error, isNotEmpty);
    expect(feed.items.single.id, 'hongguo:cached');
    repository
      ..failure = ''
      ..result = CatalogPage([_show('one')], hasMore: true);
    await feed.loadMore();
    expect(feed.items.single.id, 'hongguo:one');
    repository.result = CatalogPage([_show('two')]);
    await feed.loadMore();
    expect(feed.items.map((show) => show.id), ['hongguo:one', 'hongguo:two']);
  });

  for (final stage in ['categories', 'cache']) {
    test('obsolete tag search stops after waiting for $stage', () async {
      final gate = Completer<void>();
      final repository = _TagRepository();
      if (stage == 'categories') {
        repository.categoryGate = gate;
      } else {
        repository.cacheGate = gate;
      }
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      var current = true;
      final old = catalog.searchTag('玄幻', isCurrent: () => current);
      await pumpEventQueue();
      current = false;
      await catalog.search('都市');
      gate.complete();
      await old;
      expect(repository.catalogRequests, ['hongguo||都市|1']);
    });
  }

  test('blank tags make no requests', () async {
    final repository = _TagRepository();
    final result = await SourceCatalog(
      repository,
      SourceSite.byId('hongguo'),
    ).searchTag('   ');
    expect(result.items, isEmpty);
    expect(repository.catalogRequests, isEmpty);
    expect(repository.categoryCalls, 0);
  });
}
