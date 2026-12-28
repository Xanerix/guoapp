import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'diary_record.dart';

export 'diary_record.dart' show DiaryRecord;

class DiaryService {
  static final revision = ValueNotifier<int>(0);
  static final currentRun = DateTime.now().microsecondsSinceEpoch.toString();
  static String? previousRun;
  static String? exitSummary;
  static String? nativeLogPath;
  static const maxEntries = 500;
  static final _live = <DiaryRecord>[];
  static final _pending = <DiaryRecord>[];
  static final _history = <DiaryRecord>[];
  static Future<void> Function(List<Map<String, Object>>)? _write;
  static Future<void> Function()? _erase;
  static bool Function(String)? _hidden;
  static bool _background = false;
  static int _sequence = 0, _generation = 0, _readTicket = 0;
  static int _dropped = 0, _repeated = 0;
  static int _file = 0;
  static int? _end;
  static Timer? _timer;
  static Future<void>? _writing;
  static bool _clearing = false;
  static bool get hasMore => nativeLogPath != null && _file < 2;
  static String sanitize(String text) => sanitizeDiagnostic(text);

  static List<DiaryRecord> get records {
    final ids = _live.map((e) => e.id).toSet();
    return [..._live, ..._history.where((e) => e.id.isEmpty || ids.add(e.id))]
      ..sort((a, b) => a.time.compareTo(b.time));
  }

  static List<String> get entries => records.map((e) => e.text).toList();
  static String get fullText => entries.join('\n');

  static void installErrorHandlers() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      report('flutter.error', details.exception, details.stack);
      previous?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance;
    final handler = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      report('dart.error', error, stack);
      return handler?.call(error, stack) ?? false;
    };
  }

  static bool _reporting = false;
  static void report(String event, Object error, StackTrace? stack) {
    if (_reporting) return;
    _reporting = true;
    try {
      final frames = stack?.toString().split('\n').take(10).join(' ') ?? '';
      add('${error.runtimeType} $frames', event: event, level: 'error');
    } finally {
      _reporting = false;
    }
  }

  static void attach({
    required Future<void> Function(List<Map<String, Object>>) write,
    required Future<void> Function() erase,
    required bool Function(String) hidden,
    bool background = false,
  }) {
    _write = write;
    _erase = erase;
    _hidden = hidden;
    _background = background;
    privacyChanged();
    unawaited(flush());
  }

  static void privacyChanged({bool discard = false}) {
    _repeated = _dropped = 0;
    _pending.removeWhere((e) => discard || _hidden?.call(e.source) == true);
  }

  static void add(
    String message, {
    String? source,
    String? level,
    String? event,
  }) {
    if (_hidden?.call(source ?? '') == true) return;
    final record = _record(message, source: source, level: level, event: event);
    if (_write != null && _live.isNotEmpty) {
      final last = _live.last;
      if (last.event == record.event &&
          last.message == record.message &&
          last.source == record.source &&
          last.level == record.level &&
          record.time.difference(last.time).inMilliseconds < 1000) {
        _repeated++;
        _schedule();
        return;
      }
    }
    _append(record);
  }

  static DiaryRecord _record(
    String message, {
    String? source,
    String? level,
    String? event,
    DateTime? time,
    String? run,
  }) {
    final batch = _background ? 'bg$currentRun' : currentRun;
    return DiaryRecord.local(
      message,
      run: run ?? batch,
      id: '$batch-${++_sequence}',
      event: event,
      level: level,
      source: source,
      time: time,
    );
  }

  static void _append(DiaryRecord record) {
    _live.add(record);
    if (_live.length > maxEntries) _live.removeAt(0);
    if (kDebugMode) debugPrint('[Diary] ${record.text}');
    if (_write != null ||
        record.event == 'app.start' ||
        record.event == 'app.bootstrap' ||
        record.event == 'dart.error' ||
        record.event == 'flutter.error') {
      if (_pending.length >= 128) {
        final firstInfo = _pending.indexWhere(
          (e) => e.level == 'info' && e.event != 'app.start',
        );
        _pending.removeAt(firstInfo < 0 ? 0 : firstInfo);
        _dropped++;
      }
      _pending.add(record);
      if (_write != null) {
        if (record.level == 'error' || _pending.length >= 32) {
          unawaited(flush());
        } else {
          _schedule();
        }
      }
    }
    revision.value++;
  }

  static void _schedule() {
    _timer ??= Timer(const Duration(milliseconds: 500), flush);
  }

  static Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    if (_write == null || _clearing) return Future.value();
    return _writing ??= Future.microtask(_drain).whenComplete(() {
      _writing = null;
      if (_pending.isNotEmpty && !_clearing) _schedule();
    });
  }

  static Future<void> _drain() async {
    if ((_dropped > 0 || _repeated > 0) && _hidden?.call('') != true) {
      final summary = _record(
        'repeated=$_repeated dropped=$_dropped',
        event: 'app.coalesced',
        level: _dropped > 0 ? 'warning' : 'info',
      );
      _dropped = _repeated = 0;
      _live.add(summary);
      if (_live.length > maxEntries) _live.removeAt(0);
      _pending.add(summary);
      revision.value++;
    }
    while (!_clearing && _pending.isNotEmpty) {
      final batch = _pending
          .take(32)
          .where((e) => _hidden?.call(e.source) != true)
          .map((e) => e.toJson())
          .toList();
      _pending.removeRange(0, _pending.length.clamp(0, 32));
      if (batch.isEmpty) continue;
      try {
        await _write!(batch);
      } catch (_) {
        if (!_clearing) _dropped += batch.length;
        break;
      }
    }
  }

  static Future<void> prepareForExit() =>
      flush().timeout(const Duration(milliseconds: 500), onTimeout: () {});

  static Future<void> clear() async {
    if (_clearing) return;
    _clearing = true;
    _generation++;
    _readTicket++;
    _timer?.cancel();
    _timer = null;
    _pending.clear();
    _repeated = _dropped = 0;
    _live.clear();
    _history.clear();
    previousRun = exitSummary = null;
    _file = 2;
    _end = null;
    try {
      await _writing;
      await _erase?.call();
    } finally {
      _clearing = false;
      revision.value++;
      if (_pending.isNotEmpty) _schedule();
    }
  }

  static void releaseHistory() {
    _readTicket++;
    _file = 0;
    _end = null;
    _history.clear();
  }

  static Future<void> refreshNativeLogs() => _read(reset: true);
  static Future<void> loadOlder() => _read(reset: false);

  static Future<void> _read({required bool reset}) async {
    final path = nativeLogPath;
    if (path == null || _clearing || !reset && !hasMore) return;
    final ticket = ++_readTicket;
    final file = reset ? 0 : _file;
    final end = reset ? null : _end;
    final current = currentRun;
    final previous = previousRun;
    final page = await Isolate.run(
      () => DiaryPage.read(path, current, previous, file, end),
    );
    if (ticket != _readTicket) return;
    if (reset) _history.clear();
    _history.addAll(page.items);
    _file = page.fileIndex;
    _end = page.end;
    revision.value++;
  }

  static Future<void> checkExit(
    Future<Map<String, dynamic>?> Function() query, {
    Map<String, dynamic>? native,
    bool normal = false,
    int previousPid = 0,
  }) async {
    final previous = previousRun;
    if (previous == null || _hidden?.call('') == true) return;
    final generation = _generation;
    exitSummary ??= '';
    final result = await query();
    if (_generation != generation ||
        previous != previousRun ||
        _hidden?.call('') == true ||
        _live.any((e) => e.run == previous && e.event == 'app.exit')) {
      return;
    }
    bool matches(Map<String, dynamic>? row) {
      final stamp = row?['time'];
      return stamp is int &&
          stamp >= int.parse(previous) ~/ 1000 &&
          stamp < int.parse(currentRun) ~/ 1000 &&
          (previousPid <= 0 ||
              row?['pid'] == null ||
              row?['pid'] == previousPid);
    }

    final system = matches(result) ? result : null;
    final report = matches(native) && native?['run'] == previous
        ? native
        : null;
    final data = system ?? report;
    if (data == null) {
      exitSummary = normal ? 'Normal close' : '';
      revision.value++;
      return;
    }
    final stamp = data['time'] as int;
    final fatal = report != null || system?['kind'] == 'linux.signal';
    final reason = switch (data['reason']) {
      1 => 'Self exit',
      2 => 'Signal',
      3 => 'Low memory',
      4 => 'Java crash',
      5 => 'Native crash',
      6 => 'ANR',
      7 => 'Initialization failure',
      8 => 'Permission change',
      9 => 'Resource limit',
      10 => 'User requested stop',
      11 => 'User stopped',
      12 => 'Dependency died',
      14 => 'App freeze',
      15 => 'Package state change',
      16 => 'Package updated',
      _ => fatal ? 'Native exception' : 'Other',
    };
    final details = [
      reason,
      for (final field in ['reason', 'pid', 'status'])
        if (data[field] is int) '$field=${data[field]}',
      for (final field in ['pss', 'rss'])
        if (data[field] is int && data[field] > 0) '$field=${data[field]}KB',
      for (final row in [system, report])
        if (row?['detail'] is String) row!['detail'] as String,
    ];
    final record = _record(
      details.join(' '),
      run: previous,
      event: 'app.exit',
      level: fatal
          ? 'error'
          : switch (data['reason']) {
              4 || 5 || 6 => 'error',
              2 || 3 || 14 => 'warning',
              _ => 'info',
            },
      time: DateTime.fromMillisecondsSinceEpoch(stamp),
    );
    exitSummary = record.text;
    _append(record);
  }
}
