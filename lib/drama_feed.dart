import 'package:flutter/foundation.dart';

import 'models.dart';
import 'native_messages.dart';

typedef PageLoader = Future<CatalogPage> Function(int page, bool force);

class DramaFeed extends ChangeNotifier {
  DramaFeed({required this.load, this.cached, this.cumulative = false});
  final PageLoader load;
  final Future<CatalogPage> Function()? cached;
  final bool cumulative;

  List<Drama> _items = const [];
  Map<String, int>? _positions;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String _error = '';
  int _next = 1;
  int _generation = 0;
  bool _disposed = false;

  List<Drama> get items => _items;
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;
  String get error => localizeNativeMessage(_error);
  bool get canLoadMore =>
      !_disposed && _hasMore && !_loading && !_loadingMore && _error.isEmpty;

  Map<String, int> get _index {
    if (_positions case final cached?) return cached;
    final index = <String, int>{};
    for (var i = 0; i < _items.length; i++) {
      final id = _items[i].id;
      index[id] = index.containsKey(id) ? -1 : i;
    }
    return _positions = index;
  }

  Future<void> reload({bool force = false}) async {
    if (_disposed) return;
    final generation = ++_generation;
    _loading = true;
    _loadingMore = false;
    _error = '';
    _notify();
    if (!force && cached != null) {
      try {
        final page = await cached!();
        if (generation != _generation) return;
        if (page.items.isNotEmpty) {
          _accept(page, more: false, requested: page.page);
          if (page.fresh && page.warning.isEmpty) {
            _loading = false;
            _notify();
            return;
          }
          _notify();
        }
      } catch (_) {}
    }
    if (generation == _generation) {
      await _fetch(generation, page: 1, force: force, more: false);
    }
  }

  Future<void> loadMore() async {
    if (_disposed || _loading || _loadingMore || !_hasMore) return;
    final generation = ++_generation;
    _loadingMore = true;
    _error = '';
    _notify();
    await _fetch(generation, page: _next, force: false, more: true);
  }

  void update(Drama drama) {
    if (_disposed || _items.isEmpty) return;
    final position = _index[drama.id];
    if (position == null) return;
    List<Drama>? updated;
    void replace(int i) {
      final previous = _items[i];
      if (identical(previous, drama)) return;
      final merged = previous.merge(drama);
      if (!sameDrama(previous, merged)) {
        (updated ??= _items.toList(growable: false))[i] = merged;
      }
    }

    if (position >= 0) {
      replace(position);
    } else {
      for (var i = 0; i < _items.length; i++) {
        if (_items[i].id == drama.id) replace(i);
      }
    }
    if (updated == null) return;
    _items = updated!;
    _notify();
  }

  Future<void> _fetch(
    int generation, {
    required int page,
    required bool force,
    required bool more,
  }) async {
    try {
      final result = await load(page, force);
      if (generation != _generation) return;
      _accept(result, more: more, requested: page);
    } catch (error) {
      if (generation != _generation) return;
      _error = error.toString();
    }
    _loading = _loadingMore = false;
    _notify();
  }

  void _accept(CatalogPage page, {required bool more, required int requested}) {
    if (cumulative || page.cumulative || !more || requested == 1) {
      _items = page.items;
      _positions = null;
    } else {
      final index = _index;
      final added = <Drama>[];
      for (final item in page.items) {
        if (index.containsKey(item.id)) continue;
        index[item.id] = _items.length + added.length;
        added.add(item);
      }
      if (added.isNotEmpty) _items = _items + added;
    }
    final failed = page.warning.isNotEmpty;
    _next = failed ? requested : page.page + 1;
    _hasMore = page.hasMore || failed;
    _error = page.warning;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
