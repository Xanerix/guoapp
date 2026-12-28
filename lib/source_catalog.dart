import 'app_language.dart';
import 'catalog_sort.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'ranking_models.dart';

final _spacePattern = RegExp(r'\s+');

bool matchesDramaTag(Drama drama, String tag) {
  final key = normalizedTagText(tag);
  if (key.isEmpty) return false;
  return _matchesTagKey(drama, key);
}

bool _matchesTagKey(
  Drama drama,
  String key, [
  String Function(String) normalize = normalizedTagText,
]) {
  var hasTags = false;
  for (final tag in drama.tags) {
    final value = normalize(tag);
    if (value == key) return true;
    if (value.isNotEmpty) hasTags = true;
  }
  return !hasTags && normalize(drama.category) == key;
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
  List<CatalogCategory>? _categories;
  Future<CatalogPage>? _baseRead;
  List<RankingBoard> _boards = const [];
  final _library = <String, Drama>{};
  final _tagCategories = <String, CatalogCategory?>{};
  bool tagSearchLimited = false;
  int _revision = 0;

  static const recommendGenre = 'find_drama';
  static const topicPrefix = 'tag:';

  int get revision => _revision;
  bool get recommends => source.recommends;

  List<RankingBoard> get boards => _boards;

  List<CatalogCategory> get categories {
    final cached = _categories;
    if (cached != null) return cached;
    final names = <String>{};
    final remote = <CatalogCategory>[];
    final parentIds = <String>{};
    final ids = {for (final category in _remote) category.id};
    final childNames = <String>{};
    for (final category in _remote) {
      if (category.id.isEmpty || !parentIds.add(category.id)) continue;
      final name = categoryName(category.name);
      if (!names.add(name) && category.children.isEmpty) continue;
      final children = <CatalogCategory>[];
      for (final child in category.children) {
        if (child.id.isEmpty ||
            child.name.trim().isEmpty ||
            !ids.add(child.id)) {
          continue;
        }
        final label = categoryName(child.name);
        childNames.add(label);
        children.add(CatalogCategory(child.id, label));
      }
      remote.add(CatalogCategory(category.id, name, children: children));
    }
    names.addAll(childNames);
    final topics = remote.any(
      (category) => category.id.startsWith(topicPrefix),
    );
    final local = topics
        ? const <String>[]
        : ({
            for (final drama in _library.values) drama.category,
          }.map(categoryName).where(names.add).toList()..sort());
    return _categories = List.unmodifiable([
      CatalogCategory.all,
      ...remote,
      for (final name in local)
        CatalogCategory('local:$name', name, local: true),
    ]);
  }

  Future<CatalogPage> _readBase() => _baseRead ??= _loadBase();

  Future<CatalogPage> _loadBase() async {
    try {
      final page = await Future.sync(() => repository.cached(source.id));
      remember(page.items);
      return page;
    } finally {
      _baseRead = null;
    }
  }

  Future<void> loadCategories({bool force = false}) async {
    final cached = _readBase().then<void>((_) {}, onError: (Object _) {});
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
    await cached;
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
    _categories = null;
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
      if (identical(previous, drama)) continue;
      final merged = previous?.merge(drama) ?? drama;
      _library[drama.id] = merged;
      if (previous == null || previous.category != merged.category) {
        changed = true;
      }
    }
    if (changed) {
      _categories = null;
      _revision++;
    }
  }

  Future<CatalogPage> cached(CatalogCategory category) async {
    final request = _request(category);
    if (request.isEmpty) return _within(category, await _readBase());
    final page = await repository.cached(source.id, category: request);
    remember(page.items);
    return page;
  }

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
    remember(result.items);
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

  Future<CatalogPage> searchTag(
    String tag, {
    Drama? seed,
    int page = 1,
    bool Function()? isCurrent,
  }) async {
    final query = tag.trim();
    final key = normalizedTagText(query);
    bool stale() => isCurrent?.call() == false;
    if (key.isEmpty || stale()) return CatalogPage(const [], page: page);
    if (page == 1 || !_tagCategories.containsKey(key)) {
      CatalogCategory? topic;
      try {
        final options = await repository.categories(source.id);
        topic = options
            .where(
              (option) =>
                  !option.local &&
                  option.id.startsWith(topicPrefix) &&
                  normalizedTagText(option.name) == key,
            )
            .firstOrNull;
      } catch (_) {}
      if (stale()) return CatalogPage(const [], page: page);
      _tagCategories[key] = topic;
    }
    final topic = _tagCategories[key];
    tagSearchLimited = topic == null;
    List<Drama> matching() {
      final labels = <String, String>{};
      String normalize(String tag) => labels[tag] ??= normalizedTagText(tag);
      final detail =
          seed != null &&
              seed.source == source.id &&
              _matchesTagKey(seed, key, normalize)
          ? seed
          : null;
      return [
        ?detail,
        for (final drama in _library.values)
          if (drama.id != detail?.id && _matchesTagKey(drama, key, normalize))
            drama,
      ];
    }

    try {
      if (topic != null) return await fetch(topic, page: page);
      if (page == 1) await _rememberCached();
      if (stale()) return CatalogPage(const [], page: page);
      final result = await search(query, page: page);
      if (stale()) return CatalogPage(const [], page: page);
      remember(result.items);
      return CatalogPage(
        matching(),
        cumulative: true,
        hasMore: result.hasMore,
        warning: result.warning,
        page: result.page,
        fresh: result.fresh,
      );
    } catch (_) {
      if (stale() || topic != null && page > 1) rethrow;
      if (topic != null) await _rememberCached();
      final items = matching();
      if (items.isEmpty) rethrow;
      return CatalogPage(
        items,
        cumulative: true,
        warning: tr('标签检索暂不可用，已显示本地同标签剧集'),
        page: page,
      );
    }
  }

  Future<void> _rememberCached() async {
    try {
      remember((await repository.cachedForTagSearch(source.id)).items);
    } catch (_) {}
  }

  String _request(CatalogCategory category) =>
      category.local ? '' : category.id;

  CatalogPage _within(CatalogCategory category, CatalogPage page) {
    if (!category.local) return page;
    final labels = <String, String>{};
    String name(String value) => labels[value] ??= categoryName(value);
    return CatalogPage(
      [
        for (final drama in _library.values)
          if (name(drama.category) == category.name) drama,
      ],
      hasMore: page.hasMore,
      warning: page.warning,
      page: page.page,
      fresh: page.fresh,
    );
  }
}
