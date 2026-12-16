import 'core_bridge.dart';
import 'catalog_sort.dart';
import 'app_language.dart';
import 'models.dart';
import 'ranking_models.dart';

final _spacePattern = RegExp(r'\s+');

bool matchesDramaTag(Drama drama, String tag) {
  final key = normalizedSearchText(tag);
  if (key.isEmpty) return false;
  return drama.tags.any((value) => normalizedSearchText(value) == key) ||
      drama.tags.isEmpty && normalizedSearchText(drama.category) == key;
}

String categoryName(String name) {
  final compact = name.trim().replaceAll(_spacePattern, '');
  return switch (compact) {
    'AI成人短剧' || 'AI短剧' => 'AI 短剧',
    'AI成人漫剧' || 'AI漫剧' => 'AI 漫剧',
    'AI换脸' => 'AI 换脸',
    'AI魔改' => 'AI 魔改',
    'AI剧' => 'AI 剧',
    '' => '未分类',
    _ => name.trim(),
  };
}

class SourceCatalog {
  SourceCatalog(this.repository, this.source);
  final AppRepository repository;
  final SourceSite source;
  List<CatalogCategory> _remote = const [];
  List<RankingBoard> _boards = const [];
  final _library = <String, Drama>{};
  final _tagCategories = <String, CatalogCategory>{};
  bool tagSearchLimited = false;
  int _revision = 0;

  static const recommendGenre = 'find_drama';
  static const topicPrefix = 'tag:';

  int get revision => _revision;
  bool get recommends => source.recommends;

  List<RankingBoard> get boards => _boards;

  List<CatalogCategory> get categories {
    final names = <String>{};
    final remote = [
      for (final category in _remote)
        if (category.id.isNotEmpty && names.add(categoryName(category.name)))
          CatalogCategory(category.id, categoryName(category.name)),
    ];
    final topics = remote.any(
      (category) => category.id.startsWith(topicPrefix),
    );
    final local = topics
        ? const <String>[]
        : ({
            for (final drama in _library.values) categoryName(drama.category),
          }.where(names.add).toList()..sort());
    return [
      CatalogCategory.all,
      ...remote,
      for (final name in local)
        CatalogCategory('local:$name', name, local: true),
    ];
  }

  Future<void> loadCategories({bool force = false}) async {
    final cached = repository
        .cached(source.id)
        .then<CatalogPage?>((page) => page, onError: (_) => null);
    final boards = repository.rankingBoards().then<List<RankingBoard>?>(
      (list) => list,
      onError: (_) => null,
    );
    final remote = repository
        .categories(source.id, force: force)
        .then<
          ({List<CatalogCategory>? value, Object? error, StackTrace? stack})
        >(
          (value) => (value: value, error: null, stack: null),
          onError: (Object error, StackTrace stack) =>
              (value: null, error: error, stack: stack),
        );
    final cachedPage = await cached;
    if (cachedPage != null) remember(cachedPage.items);
    final boardList = await boards;
    if (boardList != null) {
      _boards = [
        for (final board in boardList)
          if (board.source == source.id) board,
      ];
      _revision++;
    }
    final remoteResult = await remote;
    if (remoteResult.error != null) {
      Error.throwWithStackTrace(remoteResult.error!, remoteResult.stack!);
    }
    _remote = remoteResult.value!;
    _revision++;
  }

  Future<RankingPage> ranking(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) => repository.rankings(board, page: page, force: force);

  void remember(Iterable<Drama> items) {
    var changed = false;
    for (final drama in items) {
      if (drama.source != source.id) continue;
      final previous = _library[drama.id];
      final merged = previous?.merge(drama) ?? drama;
      _library[drama.id] = merged;
      if (previous == null || previous.category != merged.category) {
        changed = true;
      }
    }
    if (changed) _revision++;
  }

  Future<CatalogPage> cached(CatalogCategory category) async => _within(
    category,
    await repository.cached(source.id, category: _request(category)),
  );

  Future<CatalogPage> fetch(
    CatalogCategory category, {
    int page = 1,
    String lane = '',
    bool force = false,
  }) async {
    final result = await repository.catalog(
      source.id,
      category: _request(category),
      page: page,
      lane: lane,
      force: force,
    );
    return _within(category, result);
  }

  Future<CatalogPage> recommendations({
    bool more = false,
    bool force = false,
  }) => repository.recommendations(
    source.id,
    recommendGenre,
    more: more,
    force: force,
  );

  Future<CatalogPage> search(
    String query, {
    int page = 1,
    String category = '',
  }) async {
    final result = await repository.catalog(
      source.id,
      query: query,
      category: category,
      page: page,
    );
    return CatalogPage(
      result.items,
      hasMore: source.pagedSearch && result.hasMore,
      warning: result.warning,
      page: result.page,
      fresh: result.fresh,
    );
  }

  Future<CatalogPage> searchTag(String tag, {int page = 1}) async {
    final query = tag.trim();
    final key = normalizedSearchText(query);
    if (key.isEmpty) return CatalogPage(const [], page: page);
    var category = _tagCategories[key];
    if (category == null) {
      try {
        for (final option in await repository.categories(source.id)) {
          if (option.id.isEmpty ||
              option.local ||
              normalizedSearchText(option.name) != key) {
            continue;
          }
          if (category == null ||
              !category.id.startsWith(topicPrefix) &&
                  option.id.startsWith(topicPrefix)) {
            category = option;
          }
        }
      } catch (_) {}
      if (category != null) _tagCategories[key] = category;
    }
    tagSearchLimited = category == null;
    if (category != null) return fetch(category, page: page);

    if (page == 1) {
      try {
        remember((await repository.cached(source.id)).items);
      } catch (_) {}
    }
    List<Drama> matching() => [
      for (final drama in _library.values)
        if (matchesDramaTag(drama, query)) drama,
    ];
    try {
      final result = await search(query, page: page);
      remember(result.items);
      return CatalogPage(
        matching(),
        hasMore: result.hasMore,
        warning: result.warning,
        page: result.page,
        fresh: result.fresh,
      );
    } catch (_) {
      final items = matching();
      if (items.isEmpty) rethrow;
      return CatalogPage(items, warning: tr('标签检索暂不可用，已显示本地同标签剧集'), page: page);
    }
  }

  String _request(CatalogCategory category) =>
      category.local ? '' : category.id;

  CatalogPage _within(CatalogCategory category, CatalogPage page) {
    remember(page.items);
    if (!category.local) return page;
    return CatalogPage(
      [
        for (final drama in _library.values)
          if (categoryName(drama.category) == category.name) drama,
      ],
      hasMore: page.hasMore,
      warning: page.warning,
      page: page.page,
      fresh: page.fresh,
    );
  }
}
