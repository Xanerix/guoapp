import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'drama_feed.dart';
import 'local_store.dart';
import 'models.dart';
import 'ranking_models.dart';
import 'source_catalog.dart';

const recommendTab = CatalogCategory('app:recommend', '推荐');

CatalogCategory rankingTab(RankingBoard board) =>
    CatalogCategory('app:rank:${board.id}', board.name);

class _ExploreSignal extends ChangeNotifier {
  void emit() => notifyListeners();
}

class ExploreFeed extends ChangeNotifier {
  ExploreFeed(this.repository, this.store) {
    store.addListener(_storeChanged);
    repository.catalogUpdates.addListener(_metadataChanged);
    _open();
    _storeSignature = _captureStoreSignature();
  }
  final AppRepository repository;
  final LocalStore store;
  final _structure = _ExploreSignal();
  SourceCatalog? _catalog;
  CatalogCategory _tab = CatalogCategory.all;
  DramaFeed? _feed;
  final _feeds = <String, DramaFeed>{};
  final _childIds = <String, String>{};
  final _rankings = <String, Map<String, int>>{};
  Object? _storeSignature;
  List<CatalogCategory>? _tabsCache;
  int _tabsRevision = -1;
  String? _resumeSource;
  String? _resumeTab;
  int _resumeRevision = -1;
  WatchEntry? _resumeEntry;
  List<Drama>? _featuredSource;
  List<Drama> _featuredTail = const [];
  bool _disposed = false;

  Listenable get structure => _structure;
  SourceSite? get source => _catalog?.source;
  DramaFeed? get feed => _feed;
  CatalogCategory get tab => _tab;
  CatalogCategory get selection => selectionFor(_tab);
  CatalogCategory selectionFor(CatalogCategory parent) {
    final child = _childIds[parent.id];
    return child == null ? parent : parent.child(child) ?? parent;
  }

  bool get recommending => _tab.id == recommendTab.id;

  Object _captureStoreSignature() {
    final currentSource = store.source;
    final banner = store.exploreBanner;
    WatchEntry? resume;
    if (banner && currentSource.isNotEmpty) {
      for (final entry in store.history) {
        if (entry.drama.source == currentSource) {
          resume = entry;
          break;
        }
      }
    }
    return (
      currentSource,
      banner,
      store.libraryRevision,
      resume?.drama.id,
      resume?.episode,
      resume?.finished,
      resume?.drama.episodes,
      resume?.drama.title,
      resume?.drama.cover,
      SourceSite.values,
    );
  }

  List<CatalogCategory> get tabs {
    final catalog = _catalog;
    if (catalog == null) return const [];
    final cached = _tabsCache;
    if (cached != null && _tabsRevision == catalog.revision) return cached;
    final [all, ...genres] = catalog.categories;
    _tabsRevision = catalog.revision;
    return _tabsCache = [
      if (catalog.recommends) recommendTab,
      all,
      for (final board in catalog.boards) rankingTab(board),
      ...genres,
    ];
  }

  int? rankOf(Drama drama) => rankIn(selection, drama);
  WatchEntry? get resume => resumeIn(_tab);
  Drama? get featured => featuredIn(_tab);
  List<Drama> get items => itemsIn(selection);

  DramaFeed feedOf(CatalogCategory tab) => _feeds[tab.id] ?? _create(tab);

  int? rankIn(CatalogCategory tab, Drama drama) => _rankings[tab.id]?[drama.id];

  WatchEntry? resumeIn(CatalogCategory tab) {
    if (!store.exploreBanner) return null;
    final source = this.source;
    if (source == null || tab.id != tabs.first.id) return null;
    final revision = store.libraryRevision;
    if (_resumeSource == source.id &&
        _resumeTab == tab.id &&
        _resumeRevision == revision) {
      return _resumeEntry;
    }
    _resumeSource = source.id;
    _resumeTab = tab.id;
    _resumeRevision = revision;
    return _resumeEntry = store.history
        .where((entry) => entry.drama.source == source.id)
        .firstOrNull;
  }

  Drama? featuredIn(CatalogCategory tab) =>
      store.exploreBanner && tab.id == recommendTab.id && resumeIn(tab) == null
      ? _feeds[tab.id]?.items.firstOrNull
      : null;

  List<Drama> itemsIn(CatalogCategory tab) {
    final items = _feeds[tab.id]?.items ?? const <Drama>[];
    if (featuredIn(tab) == null) return items;
    if (!identical(_featuredSource, items)) {
      _featuredSource = items;
      _featuredTail = items.sublist(1);
    }
    return _featuredTail;
  }

  void select(String id) {
    if (id == _tab.id) return;
    final tab = tabs.where((tab) => tab.id == id).firstOrNull;
    if (tab != null) _select(tab);
  }

  void selectChild(String id) {
    if (selection.id == id) return;
    if (id == _tab.id) {
      _childIds.remove(_tab.id);
    } else if (_tab.child(id) != null) {
      _childIds[_tab.id] = id;
    } else {
      return;
    }
    _select(_tab);
  }

  Future<void> refresh() async {
    final catalog = _catalog;
    if (catalog == null) return;
    if (catalog.categories.length == 1) {
      unawaited(_loadCategories(catalog, force: true));
    }
    await _feed?.reload(force: true);
  }

  void _open() {
    final id = store.source;
    if (id == _catalog?.source.id) return;
    unawaited(repository.cancelCatalog());
    unawaited(repository.cancelRecommendations());
    _dropFeeds();
    _tabsCache = null;
    _tabsRevision = -1;
    _resumeSource = null;
    _resumeTab = null;
    _resumeRevision = -1;
    _resumeEntry = null;
    if (id.isEmpty) {
      _catalog = null;
      return;
    }
    final catalog = _catalog = SourceCatalog(repository, SourceSite.byId(id));
    _select(catalog.recommends ? recommendTab : CatalogCategory.all);
    unawaited(_loadCategories(catalog));
  }

  Future<void> _loadCategories(
    SourceCatalog catalog, {
    bool force = false,
  }) async {
    try {
      await catalog.loadCategories(force: force);
    } catch (_) {}
    if (_disposed || catalog != _catalog) return;
    _tabsCache = null;
    final current = tabs.where((item) => item.id == _tab.id).firstOrNull;
    if (current == null || selectionFor(current).id != selection.id) {
      _select(current ?? tabs.first);
      return;
    }
    _tab = current;
    _prefetch();
    _notify(structural: true);
  }

  void _select(CatalogCategory tab) {
    _tab = tab;
    final feed = _feed = feedOf(selection);
    if (feed.items.isEmpty && !feed.loading) unawaited(feed.reload());
    _prefetch();
    _notify(structural: true);
  }

  DramaFeed _create(CatalogCategory tab) {
    final catalog = _catalog!;
    final board = catalog.boards
        .where((board) => rankingTab(board).id == tab.id)
        .firstOrNull;
    final ranks = _rankings[tab.id] = <String, int>{};
    final lane = 'explore-${_feeds.length}';
    final feed = _feeds[tab.id] = tab.id == recommendTab.id
        ? DramaFeed(
            cumulative: true,
            load: (page, force) =>
                _saved(catalog.recommendations(more: page > 1, force: force)),
          )
        : board != null
        ? DramaFeed(
            load: (page, force) =>
                _saved(_ranking(catalog, board, ranks, page, force)),
          )
        : DramaFeed(
            cached: () => catalog.cached(tab),
            load: (page, force) => _saved(
              catalog.fetch(tab, page: page, lane: lane, force: force),
            ),
          );
    unawaited(feed.reload());
    feed.addListener(() => _feedChanged(feed));
    return feed;
  }

  void _feedChanged(DramaFeed changed) {
    if (identical(changed, _feed)) _prefetch();
    _notify();
  }

  void _prefetch() {
    final feed = _feed;
    if (feed == null ||
        feed.loading ||
        feed.loadingMore ||
        feed.items.isEmpty ||
        feed.error.isNotEmpty) {
      return;
    }
    final tabs = this.tabs;
    final index = tabs.indexWhere((tab) => tab.id == _tab.id);
    if (index < 0) return;
    for (final neighbor in [index - 1, index + 1]) {
      if (neighbor < 0 || neighbor >= tabs.length) continue;
      final tab = selectionFor(tabs[neighbor]);
      if (_feeds.containsKey(tab.id)) continue;
      _create(tab);
    }
  }

  Future<CatalogPage> _ranking(
    SourceCatalog catalog,
    RankingBoard board,
    Map<String, int> ranks,
    int page,
    bool force,
  ) async {
    final result = await catalog.ranking(board, page: page, force: force);
    for (final item in result.items) {
      ranks[item.drama.id] = item.rank;
    }
    return CatalogPage(
      [for (final item in result.items) item.drama],
      hasMore: result.hasMore,
      warning: result.warning,
      page: result.page,
    );
  }

  Future<CatalogPage> _saved(Future<CatalogPage> request) async {
    final page = await request;
    unawaited(store.refreshDramas(page.items).catchError((Object _) {}));
    return page;
  }

  void _storeChanged() {
    final beforeSource = _catalog?.source.id;
    _open();
    final nextSignature = _captureStoreSignature();
    if (_catalog?.source.id != beforeSource ||
        nextSignature != _storeSignature) {
      _storeSignature = nextSignature;
      _notify(structural: true);
    }
  }

  void _metadataChanged() {
    final drama = repository.catalogUpdates.latest;
    if (drama == null || drama.source != source?.id) return;
    _catalog?.remember([drama]);
    for (final feed in _feeds.values) {
      feed.update(drama);
    }
    unawaited(store.refreshDrama(drama).catchError((Object _) {}));
  }

  void _dropFeeds() {
    _featuredSource = null;
    _featuredTail = const [];
    for (final feed in _feeds.values) {
      feed.dispose();
    }
    _feeds.clear();
    _childIds.clear();
    _rankings.clear();
    _feed = null;
  }

  void _notify({bool structural = false}) {
    if (_disposed) return;
    notifyListeners();
    if (structural) _structure.emit();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_storeChanged);
    repository.catalogUpdates.removeListener(_metadataChanged);
    _dropFeeds();
    _structure.dispose();
    unawaited(repository.cancelCatalog());
    unawaited(repository.cancelRecommendations());
    super.dispose();
  }
}
