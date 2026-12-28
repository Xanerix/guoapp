import 'dart:convert';
import 'dart:io';

final _url = RegExp(
  r'''\b[a-z][a-z0-9+.-]*://[^\s<>"']+''',
  caseSensitive: false,
);
final _session = RegExp(r'\bsession(?:id)?=[^\s]+', caseSensitive: false);
final _metricPath = RegExp(r'\bpath=/\S+(?= [a-z_]+=[0-9])');
final _secret = RegExp(
  r'''(?:\b(?:authorization|proxy-authorization|set-cookie|cookie|[\w-]*token|password|passwd|secret|[\w-]*key|session(?:[_-]?id)?|signature|query|keyword|search|title|headers|username|credentials?|drama[_-]?(?:title|id)|search[_-]?(?:query|text|term))|搜索词|搜索内容|搜索|密码|标题|剧名)["']?\s*[:=：]\s*[^\r\n]*|\b(?:bearer|basic)\s+\S+''',
  caseSensitive: false,
);
final _path = RegExp(
  r'''(?:[a-zA-Z]:[\\/]|\\\\|(?:^|[\s'"(=:：])(?:\.{0,2}|~)/)[^'"\r\n]*''',
);
final _event = RegExp(r'^[a-zA-Z][a-zA-Z0-9_.-]{0,79}$');
final _host = RegExp(r'^[a-zA-Z0-9.:-]{1,253}$');
final _tag = RegExp(r'^\[([a-zA-Z]+|下载|存储)\]\s*');
final _failure = RegExp(
  r'失败|异常|报错|无法播放|超时|failed|exception|\berror\b',
  caseSensitive: false,
);

String sanitizeDiagnostic(String value) {
  final bounded = value.length > 8192 ? value.substring(0, 8192) : value;
  final text = bounded
      .replaceAll(_url, '[地址]')
      .replaceAll(_session, '[会话]')
      .replaceAll(_metricPath, '[路径]')
      .replaceAll(_secret, '[已隐藏]')
      .replaceAll(_path, '[路径]')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ')
      .trim();
  if (text.length <= 2048) return text;
  return '${String.fromCharCodes(text.runes.take(2047))}…';
}

class DiaryRecord {
  const DiaryRecord({
    required this.time,
    required this.event,
    required this.level,
    required this.message,
    this.id = '',
    this.run = '',
    this.source = '',
  });

  final DateTime time;
  final String event, level, message, id, run, source;

  String get module => event.split('.').first;
  String get text =>
      '${time.toLocal().toIso8601String().substring(0, 23).replaceFirst('T', ' ')} [$level] [$event] $message';

  factory DiaryRecord.local(
    String message, {
    required String run,
    required String id,
    String? event,
    String? level,
    String? source,
    DateTime? time,
  }) {
    final match = _tag.firstMatch(message);
    final module = switch (match?[1]) {
      '下载' => 'download',
      '存储' => 'storage',
      final String tag => tag.toLowerCase(),
      _ => 'app',
    };
    return DiaryRecord(
      time: time ?? DateTime.now(),
      run: run,
      id: id,
      event: event ?? '$module.log',
      level: level ?? (_failure.hasMatch(message) ? 'error' : 'info'),
      message: sanitizeDiagnostic(message.substring(match?.end ?? 0)),
      source: source ?? '',
    );
  }

  Map<String, Object> toJson() => {
    'time': time.toUtc().toIso8601String(),
    'run': run,
    'id': id,
    'event': event,
    'level': level,
    'message': message,
    if (source.isNotEmpty) 'source': source,
  };

  static DiaryRecord? parse(String line, String current, String? previous) {
    try {
      final row = jsonDecode(line) as Map<String, dynamic>;
      final time = DateTime.parse(row['time'] as String);
      final event = row['event'] as String;
      if (!_event.hasMatch(event)) return null;
      final host = row['host'];
      final status = row['httpStatus'];
      final message = [
        if (host is String && _host.hasMatch(host)) host,
        if (status is int) 'HTTP $status',
        if (row['responseType'] is String) row['responseType'],
        if (row['message'] is String) row['message'],
      ].join(' ');
      var run = row['run'] as String? ?? '';
      if (run.isEmpty || run.startsWith('bg')) {
        final stamp = time.microsecondsSinceEpoch;
        if (stamp >= int.parse(current)) {
          run = current;
        } else if (previous != null && stamp >= int.parse(previous)) {
          run = previous;
        }
      }
      return DiaryRecord(
        time: time,
        event: event,
        run: run,
        id: row['id'] as String? ?? '',
        message: sanitizeDiagnostic(message),
        level: switch (row['level']) {
          'error' => 'error',
          'warning' || 'warn' => 'warning',
          _ => 'info',
        },
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

class DiaryPage {
  const DiaryPage(this.items, this.fileIndex, this.end);
  final List<DiaryRecord> items;
  final int fileIndex;
  final int? end;

  static Future<DiaryPage> read(
    String path,
    String current,
    String? previous,
    int fileIndex,
    int? end,
  ) async {
    final records = <DiaryRecord>[];
    while (fileIndex < 2) {
      RandomAccessFile? file;
      try {
        file = await File(fileIndex == 0 ? path : '$path.1').open();
        final length = await file.length();
        final stop = (end ?? length).clamp(0, length);
        final start = (stop - 128 * 1024).clamp(0, stop);
        await file.setPosition(start);
        final bytes = await file.read(stop - start);
        final first = start == 0 ? 0 : bytes.indexOf(10) + 1;
        final lines = utf8
            .decode(bytes.sublist(first), allowMalformed: true)
            .split('\n');
        for (final line in lines) {
          if (line.isEmpty || line.length > 32768) continue;
          final record = DiaryRecord.parse(line, current, previous);
          if (record != null) records.add(record);
        }
        if (start > 0) {
          return DiaryPage(
            records,
            fileIndex,
            first == bytes.length ? start : start + first,
          );
        }
      } on PathNotFoundException {
        fileIndex++;
        end = null;
        continue;
      } finally {
        await file?.close();
      }
      fileIndex++;
      end = null;
    }
    return DiaryPage(records, 2, null);
  }
}
