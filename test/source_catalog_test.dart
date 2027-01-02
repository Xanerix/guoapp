import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _TopicRepository extends FakeRepository {
  @override
  CatalogPage pageFor(String source, String category, String query, int page) =>
      CatalogPage(
        [drama('p$page', source: source, category: '都市')],
        hasMore: true,
        page: page,
      );
}

class _EarlyFailureRepository extends FakeRepository {
  final cachedCompleter = Completer<CatalogPage>();

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) =>
      cachedCompleter.future;

  @override
  Future<List<RankingBoard>> rankingBoards() =>
      Future<List<RankingBoard>>.error(StateError('boards failed'));

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) => Future<List<CatalogCategory>>.error(StateError('remote failed'));
}

void main() {
  test(
    'two-level catalog keeps sibling names separate and reserves root ids',
    () async {
      final movie = CatalogCategory.fromJson({
        'id': 'movie',
        'name': '电影',
        'children': [
          {
            'id': 'modern',
            'name': ' 都市 ',
            'children': [
              {'id': 'third', 'name': '三级'},
            ],
          },
          {'id': 'show', 'name': '冲突'},
          {'id': '', 'name': '全部'},
          {'id': 'empty', 'name': ' '},
        ],
      });
      final repository = FakeRepository()
        ..categoryList = [
          movie,
          const CatalogCategory(
            'show',
            '剧集',
            children: [
              CatalogCategory('modern', '重复'),
              CatalogCategory('show_modern', '都市'),
            ],
          ),
        ]
        ..cachedPages['hongguo|'] = CatalogPage([
          drama('1', category: '都市'),
          drama('2', category: '成长'),
        ]);
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      await catalog.loadCategories();
      expect(catalog.categories.map((item) => item.id), [
        '',
        'movie',
        'show',
        'local:成长',
      ]);
      expect(catalog.categories[1].children.single.name, '都市');
      expect(catalog.categories[1].children.single.children, isEmpty);
      expect(catalog.categories[2].children.single.id, 'show_modern');
      expect(
        CatalogCategory.fromJson({'id': 'plain', 'name': '单级'}).children,
        isEmpty,
      );
    },
  );

  test('categories normalize remote names and add cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('comic', 'AI成人漫剧'),
        CatalogCategory('comic_again', 'AI漫剧'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
        drama('3', category: 'AI 漫剧'),
        drama('4', source: 'huangdou', category: '甜宠'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['', 'short_play', 'comic', 'local:成长', 'local:都市'],
    );
    expect(catalog.categories[2].name, 'AI 漫剧');
  });

  test('server topics replace the cached topics', () async {
    final repository = FakeRepository()
      ..categoryList = const [
        CatalogCategory.all,
        CatalogCategory('short_play', '真人剧'),
        CatalogCategory('tag:cate_96', '甜宠'),
        CatalogCategory('tag:cate_1', '都市'),
      ]
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    expect(
      [for (final category in catalog.categories) category.id],
      ['', 'short_play', 'tag:cate_96', 'tag:cate_1'],
    );
  });

  test('a cached topic lists every remembered drama in it', () async {
    final repository = _TopicRepository()
      ..cachedPages['hongguo|'] = CatalogPage([
        drama('1', category: '都市'),
        drama('2', category: '成长'),
      ]);
    final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
    await catalog.loadCategories();
    final topic = catalog.categories.last;
    expect(topic.local, isTrue);

    final page = await catalog.fetch(topic);
    expect(repository.catalogRequests, ['hongguo|||1']);
    expect(
      [for (final item in page.items) item.id],
      ['hongguo:1', 'hongguo:p1'],
    );
    expect(page.hasMore, isTrue);
  });

  test('search pages only where the source searches by page', () async {
    final repository = _TopicRepository();
    final huangdou = await SourceCatalog(
      repository,
      const SourceSite('huangdou', '黄豆', '精选短剧'),
    ).search('剧名');
    final hongguo = await SourceCatalog(
      repository,
      SourceSite.byId('hongguo'),
    ).search('剧名', page: 2);
    expect(huangdou.hasMore, isFalse);
    expect(hongguo.hasMore, isTrue);
    expect(repository.catalogRequests, ['huangdou||剧名|1', 'hongguo||剧名|2']);
  });

  test(
    'early concurrent failures do not become unhandled zone errors',
    () async {
      final unhandled = <Object>[];
      final repository = _EarlyFailureRepository();
      final catalog = SourceCatalog(repository, SourceSite.byId('hongguo'));
      Object? caught;

      await runZonedGuarded(() async {
        final loading = catalog.loadCategories();
        await Future<void>.delayed(Duration.zero);
        repository.cachedCompleter.complete(CatalogPage(const []));
        try {
          await loading;
        } catch (error) {
          caught = error;
        }
      }, (error, _) => unhandled.add(error));

      expect(unhandled, isEmpty);
      expect(caught, isA<StateError>());
    },
  );

  test(
    'search forwards selected search category and parses source metadata',
    () async {
      final site = SourceSite.fromJson({
        'id': 'hongguo',
        'name': '红果',
        'description': '短剧',
        'available': true,
        'search': true,
        'searchCategories': [
          {'id': 'short_play', 'name': '短剧'},
          {'id': 'listen', 'name': '听书'},
          {'id': 'novel', 'name': '小说'},
          {'id': '', 'name': '忽略'},
        ],
      });
      expect(
        [for (final item in site.searchCategories) '${item.id}:${item.name}'],
        ['short_play:短剧', 'listen:听书', 'novel:小说'],
      );
      final repository = _TopicRepository();
      await SourceCatalog(
        repository,
        site,
      ).search('斗破', page: 2, category: 'novel');
      expect(repository.catalogRequests, ['hongguo|novel|斗破|2']);
    },
  );
}
