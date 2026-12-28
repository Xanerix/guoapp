import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as path;

import 'diary_service.dart';

class DiagnosticBundle {
  static const _dumpLimit = 16 * 1024 * 1024;

  static Future<File?> previousDump(String? run, String? logPath) async {
    if (logPath == null ||
        run == null ||
        !RegExp(r'^[0-9]{1,20}$').hasMatch(run)) {
      return null;
    }
    final file = File(path.join(path.dirname(logPath), 'crash-$run.dmp'));
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final length = await file.length();
      if (length < 32 || length > _dumpLimit) return null;
    } on FileSystemException {
      return null;
    }
    return file;
  }

  static Future<Uint8List> build(
    List<DiaryRecord> entries, {
    required String current,
    required String? previous,
    required Map<String, Object> environment,
    String? dumpLogPath,
  }) => Isolate.run(() async {
    final archive = Archive();
    final groups = <String, StringBuffer>{};
    final crashes = <Map<String, Object>>[];
    void append(String name, String text) =>
        (groups[name] ??= StringBuffer()).writeln(text);
    for (final record in entries) {
      final name = record.run == current
          ? 'current-run'
          : record.run == previous
          ? 'previous-run'
          : 'older';
      final line = record.text;
      append(name, line);
      switch (record.module) {
        case 'play' || 'video' || 'pip':
          append('playback', line);
        case 'network' || 'stream' || 'webdav' || 'dns' || 'cdn':
          append('network', line);
        case 'runtime' || 'memory':
          append('memory', line);
      }
      if (const {
        'app.exit',
        'flutter.error',
        'dart.error',
        'core.panic',
        'apple.hang',
        'apple.crash',
        'runtime.delay',
      }.contains(record.event)) {
        crashes.add({
          'time': record.time.toUtc().toIso8601String(),
          'event': record.event,
          'level': record.level,
          'message': record.message,
        });
      }
    }
    archive.addFile(
      ArchiveFile.string(
        'environment.json',
        jsonEncode({'exportDevice': environment, 'entryCount': entries.length}),
      ),
    );
    for (final group in groups.entries) {
      archive.addFile(
        ArchiveFile.string('${group.key}.log', group.value.toString()),
      );
    }
    if (crashes.isNotEmpty) {
      archive.addFile(
        ArchiveFile.string('crash/report.json', jsonEncode(crashes)),
      );
    }
    if (dumpLogPath != null) {
      final file = await previousDump(previous, dumpLogPath);
      if (file == null ||
          !entries.any(
            (e) =>
                e.run == previous &&
                e.event == 'app.exit' &&
                e.level == 'error',
          )) {
        throw StateError('No matching dump');
      }
      final bytes = await file.readAsBytes();
      if (bytes.length > _dumpLimit ||
          bytes.length < 32 ||
          ascii.decode(bytes.sublist(0, 4)) != 'MDMP') {
        throw const FormatException('Invalid dump');
      }
      archive.addFile(ArchiveFile.bytes('crash/previous.dmp', bytes));
    }
    return ZipEncoder().encodeBytes(archive);
  });
}
