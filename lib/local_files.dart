import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as path;

import 'app_language.dart';

final _jsonBytes = json.fuse(utf8);

abstract interface class LocalDocument {
  Object toJson();
  FutureOr<List<int>> encode();
}

typedef LocalDecoder = Object? Function(Object? value);

Object? _decodeFile(List<int> bytes, LocalDecoder? decode) {
  final json = _jsonBytes.decode(bytes);
  return decode == null ? json : decode(json);
}

Future<Object?> _decodeLargeFile(List<int> bytes, LocalDecoder? decode) =>
    Isolate.run(() => _decodeFile(bytes, decode));

class LocalFiles {
  LocalFiles(this.root);

  static const marker = 'users.json';

  final Directory root;
  final _damaged = <String>{};

  Directory get _staging => Directory('${root.path}.new');
  Directory get _retired => Directory('${root.path}.old');

  File _file(Directory directory, String name) =>
      File(path.join(directory.path, name));

  Future<bool> _complete(Directory directory) async {
    final primary = _file(directory, marker);
    if (await primary.exists()) return true;
    return File('${primary.path}.bak').exists();
  }

  Future<bool> exists() async {
    final checks = await Future.wait<bool>([
      _complete(root),
      _staging.exists(),
      _retired.exists(),
    ]);
    final ready = checks[0];
    final hasStaging = checks[1];
    final hasRetired = checks[2];
    if (ready) {
      if (hasStaging) await _staging.delete(recursive: true);
      if (hasRetired) await _retired.delete(recursive: true);
      return true;
    }
    if (hasStaging && await _complete(_staging)) {
      if (await root.exists()) await root.delete(recursive: true);
      await _staging.rename(root.path);
    } else if (hasRetired && await _complete(_retired)) {
      if (await root.exists()) await root.delete(recursive: true);
      await _retired.rename(root.path);
    }
    for (final leftover in [_staging, _retired]) {
      if (await leftover.exists()) await leftover.delete(recursive: true);
    }
    return _complete(root);
  }

  Future<Object?> read(String name, {LocalDecoder? decode}) async {
    final file = _file(root, name);
    final backup = File('${file.path}.bak');
    var found = false;
    for (final candidate in [file, backup]) {
      if (!await candidate.exists()) continue;
      found = true;
      final bytes = await load(candidate);
      try {
        final value = bytes.length < 96 * 1024
            ? _decodeFile(bytes, decode)
            : await _decodeLargeFile(bytes, decode);
        if (candidate == file) _damaged.remove(file.path);
        return value;
      } on FormatException {
        if (candidate == file) _damaged.add(file.path);
        continue;
      }
    }
    if (found) throw FormatException(tr('{0} 内容无法解析', [name]));
    return null;
  }

  Future<void> quarantine(String name) async {
    final file = _file(root, name);
    for (final candidate in [file, File('${file.path}.bak')]) {
      if (await candidate.exists()) {
        await candidate.rename('${candidate.path}.corrupt');
      }
    }
    _damaged.remove(file.path);
  }

  Future<List<int>> load(File file) => file.readAsBytes();

  Future<void> persist(File file, List<int> content, {bool flush = true}) =>
      file.writeAsBytes(content, flush: flush);

  Future<void> _write(
    Directory directory,
    String name,
    Object? value, {
    bool flush = true,
  }) async {
    final file = _file(directory, name);
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    final bytes = value is LocalDocument
        ? await value.encode()
        : _jsonBytes.encode(value);
    await persist(temp, bytes, flush: flush);
    if (await file.exists()) {
      final suffix = _damaged.contains(file.path) ? 'corrupt' : 'bak';
      await file.rename('${file.path}.$suffix');
    }
    await temp.rename(file.path);
    _damaged.remove(file.path);
  }

  Future<void> write(String name, Object? value, {bool flush = true}) =>
      _write(root, name, value, flush: flush);

  Future<void> replaceAll(Map<String, Object?> files) async {
    if (await _staging.exists()) await _staging.delete(recursive: true);
    for (final entry in files.entries) {
      if (entry.key != marker) await _write(_staging, entry.key, entry.value);
    }
    await _write(_staging, marker, files[marker]);
    if (await _retired.exists()) await _retired.delete(recursive: true);
    if (await root.exists()) await root.rename(_retired.path);
    await _staging.rename(root.path);
    _damaged.clear();
    await _retired.delete(recursive: true).catchError((Object _) => _retired);
  }

  Future<void> remove(String directory) async {
    final target = Directory(path.join(root.path, directory));
    if (await target.exists()) await target.delete(recursive: true);
    _damaged.removeWhere((name) => path.isWithin(target.path, name));
  }

  Future<Map<String, String>> dump() async {
    final files = <String, String>{};
    if (!await root.exists()) return files;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File) continue;
      final name = path.relative(entity.path, from: root.path);
      files[name.replaceAll(r'\', '/')] = await entity
          .readAsString()
          .catchError((Object _) => '');
    }
    return files;
  }
}
