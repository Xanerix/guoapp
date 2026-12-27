import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;

import 'follow_state.dart';
import 'local_files.dart';
import 'models.dart';

final _encoder = JsonUtf8Encoder(null, null, 1024);
final _comma = utf8.encode(',');
typedef _Row = ({Uint8List bytes, List<String> tags});
typedef _Changes = ({List<_Row> rows, Uint8List states});

Uint8List _bytes(Object value) {
  final bytes = _encoder.convert(value);
  return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
}

Uint8List _join(List<Uint8List> chunks) =>
    TransferableTypedData.fromList(chunks).materialize().asUint8List();

class LibraryRowCache<T extends Object> {
  Map<T, _Row> _rows = Map.identity();

  void clear() => _rows.clear();
}

Future<_Changes> _encodeChunk(
  List<Drama> changed,
  Map<String, FollowState> states,
) => Isolate.run(
  () => (
    rows: [
      for (final drama in changed)
        (bytes: _bytes(drama.toJson()), tags: drama.tags),
    ],
    states: _bytes(states),
  ),
);

Future<_Changes> _encodeChanges(
  List<Drama> changed,
  Map<String, FollowState> states,
) async {
  if (changed.length < 1024) return _encodeChunk(changed, states);
  final split = changed.length * 3 ~/ 5;
  final (first, last) = await (
    _encodeChunk(changed.sublist(0, split), const {}),
    _encodeChunk(changed.sublist(split), states),
  ).wait;
  return (rows: first.rows..addAll(last.rows), states: last.states);
}

Future<List<int>> _encodeFavorites(
  Map<String, Drama> favorites,
  Map<String, FollowState> states,
) => Isolate.run(
  () => _bytes({
    'favorites': favorites.values.toList(growable: false),
    'followStates': states,
  }),
);

class FavoritesDocument implements LocalDocument {
  FavoritesDocument(this.favorites, this.states, {this.cache});

  final Map<String, Drama> favorites;
  final Map<String, FollowState> states;
  final LibraryRowCache<Drama>? cache;

  static final _start = utf8.encode('{"favorites":[');
  static final _middle = utf8.encode('],"followStates":');
  static final _end = utf8.encode('}');

  @override
  Map<String, Object> toJson() => {
    'favorites': favorites.values.toList(growable: false),
    'followStates': states,
  };

  @override
  FutureOr<List<int>> encode() {
    final previous = cache;
    if (favorites.length < 128) {
      previous?.clear();
      return _bytes(toJson());
    }
    if (previous == null || favorites.length > 4096) {
      previous?.clear();
      return _encodeFavorites(favorites, states);
    }
    return _incremental(previous);
  }

  Future<List<int>> _incremental(LibraryRowCache<Drama> previous) async {
    final next = Map<Drama, _Row>.identity();
    final changed = <Drama>[];
    final slots = <int>[];
    final chunks = <Uint8List>[_start];
    for (final drama in favorites.values) {
      if (chunks.length > 1) chunks.add(_comma);
      final row = previous._rows[drama];
      if (row != null && listEquals(row.tags, drama.tags)) {
        next[drama] = row;
        chunks.add(row.bytes);
      } else {
        changed.add(drama);
        slots.add(chunks.length);
        chunks.add(_comma);
      }
    }
    final encoded = await _encodeChanges(changed, states);
    for (var i = 0; i < changed.length; i++) {
      next[changed[i]] = encoded.rows[i];
      chunks[slots[i]] = encoded.rows[i].bytes;
    }
    chunks
      ..add(_middle)
      ..add(encoded.states)
      ..add(_end);
    final output = _join(chunks);
    if (output.length <= 4 << 20) {
      previous._rows = next;
    } else {
      previous.clear();
    }
    return output;
  }
}

class HistoryDocument implements LocalDocument {
  HistoryDocument(this.entries, {this.cache});
  final List<WatchEntry> entries;
  final LibraryRowCache<WatchEntry>? cache;

  static final _start = utf8.encode('[');
  static final _end = utf8.encode(']');

  static _Row _row(WatchEntry entry) =>
      (bytes: _bytes(entry.toJson()), tags: List<String>.of(entry.drama.tags));

  static LibraryRowCache<WatchEntry> prepare(Iterable<WatchEntry> entries) {
    final cache = LibraryRowCache<WatchEntry>();
    if (entries.length < 128 || entries.length > 300) return cache;
    var total = 0;
    for (final entry in entries) {
      if (!entry.position.isFinite || !entry.duration.isFinite) continue;
      final row = _row(entry);
      total += row.bytes.buffer.lengthInBytes;
      if (total > 4 << 20) break;
      cache._rows[entry] = row;
    }
    return cache;
  }

  @override
  List<WatchEntry> toJson() => entries;

  @override
  List<int> encode() {
    final next = Map<WatchEntry, _Row>.identity();
    final chunks = <Uint8List>[_start];
    for (final entry in entries) {
      final tags = entry.drama.tags;
      var row = cache?._rows[entry];
      if (row == null || !listEquals(row.tags, tags)) {
        row = _row(entry);
      }
      next[entry] = row;
      if (chunks.length > 1) chunks.add(_comma);
      chunks.add(row.bytes);
    }
    final output = _join(chunks..add(_end));
    if (output.length <= 4 << 20) {
      cache?._rows = next;
    } else {
      cache?.clear();
    }
    return output;
  }
}
