import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/diary_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late File log;
  late File rotated;
  late List<Map<String, Object>> writes;
  var private = false;

  Future<void> erase() async {
    for (final file in [log, rotated]) {
      if (await file.exists()) await file.delete();
    }
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('diary');
    log = File('${directory.path}/app.log');
    rotated = File('${log.path}.1');
    private = false;
    writes = [];
    DiaryService.nativeLogPath = log.path;
    DiaryService.attach(
      write: (rows) async {
        writes.addAll(rows);
        await log.writeAsString(
          '${rows.map(jsonEncode).join('\n')}\n',
          mode: FileMode.append,
        );
      },
      erase: erase,
      hidden: (source) => private || source == 'hidden',
    );
    await DiaryService.flush();
  });

  tearDown(() async {
    await DiaryService.clear();
    DiaryService.nativeLogPath = null;
    await directory.delete(recursive: true);
  });

  test(
    'merges legacy and live events by time and ignores malformed lines',
    () async {
      final time = DateTime(2026, 10, 22, 9, 5, 7, 300);
      await log.writeAsString(
        '${jsonEncode({'time': time.toUtc().toIso8601String(), 'level': 'warning', 'event': 'stream.upstream_status', 'host': 'cdn.test', 'httpStatus': 403, 'message': 'asset=segment session=abc path=/a.ts'})}\n{"broken"\n',
      );
      await rotated.writeAsString(
        '${jsonEncode({'time': time.subtract(const Duration(seconds: 1)).toIso8601String(), 'level': 'error', 'event': 'cover_failed', 'message': 'old'})}\n',
      );
      DiaryService.add('[Play] new');
      await DiaryService.flush();
      await DiaryService.refreshNativeLogs();
      expect(DiaryService.records.map((e) => e.event), [
        'cover_failed',
        'stream.upstream_status',
        'play.log',
      ]);
      expect(
        DiaryService.entries[1],
        contains('cdn.test HTTP 403 asset=segment'),
      );
      expect(DiaryService.fullText, isNot(contains('abc')));
      await DiaryService.clear();
      await DiaryService.refreshNativeLogs();
      expect(DiaryService.entries, isEmpty);
      expect(log.existsSync(), isFalse);
      expect(rotated.existsSync(), isFalse);
    },
  );

  test(
    'reads across UTF8 page boundaries without skipping or repeating rows',
    () async {
      final time = DateTime.now().toIso8601String();
      await log.writeAsString(
        List.generate(
          700,
          (index) => jsonEncode({
            'time': time,
            'event': 'network.test',
            'message': '$index ${'测试' * 80}',
          }),
        ).join('\n'),
      );
      await DiaryService.refreshNativeLogs();
      expect(DiaryService.hasMore, isTrue);
      while (DiaryService.hasMore) {
        await DiaryService.loadOlder();
      }
      expect(
        DiaryService.records.map((e) => e.message).toSet(),
        hasLength(700),
      );
      expect(DiaryService.records, hasLength(700));
    },
  );

  test(
    'masks credentials, paths and titles before display or writing',
    () async {
      for (final sample in [
        r'C:\Users\private\movie.mp4',
        '/data/private/movie.mp4',
        'https://private.example/video?token=private',
        'Cookie: private',
        'Authorization: Bearer private',
        'token=private',
        '{"title":"private"}',
        'keyword=private',
        'secret=private',
      ]) {
        DiaryService.add('[Core] failed $sample');
      }
      await DiaryService.flush();
      expect(writes, isNotEmpty);
      expect(jsonEncode(writes), isNot(contains('private')));
      expect(DiaryService.fullText, isNot(contains('private')));
    },
  );

  test('session redaction keeps stream timing and byte counts', () {
    final summary = DiaryService.sanitize(
      'session=abcd reused=true ttfb_ms=350 elapsed_ms=488 bytes=42',
    );
    expect(summary, isNot(contains('abcd')));
    expect(summary, contains('ttfb_ms=350 elapsed_ms=488 bytes=42'));
  });

  test('privacy rechecked for buffered messages', () async {
    DiaryService.add('secret episode', source: 'hidden');
    DiaryService.add('pending', source: 'normal');
    private = true;
    DiaryService.privacyChanged();
    DiaryService.add('suppressed');
    private = false;
    await DiaryService.flush();
    expect(writes, isEmpty);
    expect(DiaryService.entries, hasLength(1));
  });

  test(
    'bounds pending events and accounts for duplicates and overflow',
    () async {
      for (var i = 0; i < 140; i++) {
        DiaryService.add('row $i');
      }
      DiaryService.add('row 139');
      await DiaryService.flush();
      expect(writes.length, lessThanOrEqualTo(129));
      expect(writes.last['message'], contains('repeated=1'));
      expect(writes.last['message'], isNot(contains('dropped=0')));
    },
  );

  test(
    'a failed write keeps local evidence and does not recursively log',
    () async {
      var calls = 0;
      DiaryService.attach(
        write: (rows) async {
          calls++;
          throw const FileSystemException();
        },
        erase: erase,
        hidden: (_) => false,
      );
      DiaryService.add('failed', level: 'error');
      await DiaryService.flush();
      expect(calls, 1);
      expect(DiaryService.entries.single, contains('failed'));
    },
  );

  test('clear waits for in-flight writes and cancels earlier reads', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    DiaryService.attach(
      write: (rows) async {
        started.complete();
        await release.future;
        await log.writeAsString(jsonEncode(rows.single));
      },
      erase: erase,
      hidden: (_) => false,
    );
    DiaryService.add('failed');
    await started.future;
    final read = DiaryService.refreshNativeLogs();
    final clear = DiaryService.clear();
    release.complete();
    await Future.wait([clear, read]);
    expect(log.existsSync(), isFalse);
    expect(DiaryService.records, isEmpty);
  });

  test('Android history matches previous process window only once', () async {
    final current = int.parse(DiaryService.currentRun);
    final previous = (current - 60000000).toString();
    DiaryService.previousRun = previous;
    final timestamp = current ~/ 1000 - 1000;
    await DiaryService.checkExit(
      () async => {'time': timestamp - 60000, 'reason': 4},
    );
    expect(DiaryService.exitSummary, isEmpty);
    for (var i = 0; i < 2; i++) {
      await DiaryService.checkExit(
        () async => {'time': timestamp, 'pid': 42, 'reason': 5, 'pss': 100},
      );
    }
    await DiaryService.flush();
    expect(writes.single['run'], previous);
    expect(DiaryService.exitSummary, contains('Native crash'));
    await DiaryService.clear();
    await DiaryService.checkExit(() async => {'time': timestamp, 'reason': 5});
    expect(DiaryService.exitSummary, isNull);
  });
}
