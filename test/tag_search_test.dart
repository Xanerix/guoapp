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
  CatalogPage result = CatalogPage(const []);

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    categoryCalls++;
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
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'))
        ..remember([
          _show('seed', tags: ['玄幻']),
        ]);
      final result = await catalog.searchTag('玄幻');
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
