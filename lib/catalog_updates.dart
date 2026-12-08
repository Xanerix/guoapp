import 'package:flutter/foundation.dart';

import 'models.dart';

class CatalogUpdates extends ChangeNotifier {
  final _items = <String, Drama>{};
  final _coverRetries = <String, int>{};
  final _dramaListeners = <String, List<VoidCallback>>{};
  Drama? latest;

  Drama current(Drama drama) =>
      _items[drama.id] == null ? drama : drama.merge(_items[drama.id]!);

  int coverRevision(String id) => _coverRetries[id] ?? 0;

  void addDramaListener(String id, VoidCallback listener) {
    (_dramaListeners[id] ??= []).add(listener);
  }

  void removeDramaListener(String id, VoidCallback listener) {
    final list = _dramaListeners[id];
    if (list == null) return;
    list.remove(listener);
    if (list.isEmpty) _dramaListeners.remove(id);
  }

  void publish(Drama drama, {bool retryCover = false}) {
    final previous = _items[drama.id];
    latest = previous?.merge(drama) ?? drama;
    _items[drama.id] = latest!;
    if (retryCover) _coverRetries[drama.id] = coverRevision(drama.id) + 1;
    notifyListeners();
    if (_dramaListeners[drama.id] case final listeners?) {
      for (final listener in List.of(listeners)) {
        listener();
      }
    }
  }
}
