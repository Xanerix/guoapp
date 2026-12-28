import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/diagnostic_bundle.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:duanju_app/runtime_diagnostics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = int.parse(DiaryService.currentRun);
  final previous = (now - 30000000).toString();
  final exitTime = now ~/ 1000 - 1000;
  late Directory dir;
  late File report;
  late File dump;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('diagnostic-test');
    DiaryService.nativeLogPath = '${dir.path}/app.log';
    DiaryService.previousRun = previous;
    report = File('${dir.path}/native-$previous.json');
    dump = File('${dir.path}/crash-$previous.dmp');
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(AppDevice.channel, null);
    AppDevice.onDiagnosticEvent = null;
    await DiaryService.clear();
    DiaryService.nativeLogPath = null;
    await dir.delete(recursive: true);
  });

  test(
    'native summary is consumed once and merged into matching system exit',
    () async {
      await report.writeAsString(
        jsonEncode({
          'run': previous,
          'time': exitTime,
          'kind': 'android.exception',
          'detail': 'Exception at Player token=private',
        }),
      );
      final native = await RuntimeDiagnostics.readReport(dir.path, previous);
      expect(await RuntimeDiagnostics.readReport(dir.path, previous), isNull);
      await DiaryService.checkExit(
        () async => {
          'time': exitTime,
          'reason': 4,
          'pid': 312,
          'detail': 'thread=17',
        },
        native: native,
        previousPid: 312,
      );
      expect(DiaryService.records.single.event, 'app.exit');
      expect(DiaryService.exitSummary, contains('Player'));
      expect(DiaryService.exitSummary, contains('thread=17'));
      expect(DiaryService.exitSummary, isNot(contains('private')));
    },
  );

  test('invalid reports and other processes never imply crashes', () async {
    for (final text in [
      '{',
      'a' * 18000,
      jsonEncode({
        'run': 'unrelated',
        'time': exitTime,
        'kind': 'apple.exception',
        'detail': 'bad',
      }),
    ]) {
      await report.writeAsString(text);
      expect(await RuntimeDiagnostics.readReport(dir.path, previous), isNull);
      expect(await report.exists(), isFalse);
    }
    await DiaryService.checkExit(
      () async => {'time': exitTime, 'reason': 5, 'pid': 11},
      previousPid: 10,
    );
    expect(DiaryService.exitSummary, isEmpty);
    expect(DiaryService.records, isEmpty);
    await DiaryService.checkExit(() async => null, normal: true);
    expect(DiaryService.exitSummary, 'Normal close');
  });

  test('a systemd signal is associated with the previous run', () async {
    await DiaryService.checkExit(
      () async => {
        'time': exitTime,
        'kind': 'linux.signal',
        'detail': 'signal=11 pid=950',
      },
    );
    expect(DiaryService.records.single.level, 'error');
    expect(DiaryService.records.single.message, contains('signal=11'));
  });

  test('clearing while the OS is responding discards the late exit', () async {
    final callback = Completer<Map<String, dynamic>?>();
    final pending = DiaryService.checkExit(() => callback.future);
    await DiaryService.clear();
    callback.complete({'time': exitTime, 'reason': 6});
    await pending;
    expect(DiaryService.exitSummary, isNull);
    expect(DiaryService.records, isEmpty);
  });

  test(
    'pressure callbacks and device controls share the same channel',
    () async {
      final runtime = RuntimeDiagnostics();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final calls = <String>[];
      AppDevice.installHandler((call) async {
        calls.add(call.method);
        return true;
      });
      runtime.initialize(prefs, const AppDevice());
      messenger.setMockMethodCallHandler(
        AppDevice.channel,
        (call) async => call.method == 'configureDiagnostics' ? true : null,
      );
      runtime.setPrivacy(allowed: true, admin: false);
      runtime.lifecycle(AppLifecycleState.paused);
      Future<void> send(String name, Object? data) async {
        await messenger.handlePlatformMessage(
          AppDevice.channel.name,
          AppDevice.channel.codec.encodeMethodCall(MethodCall(name, data)),
          (_) {},
        );
      }

      await send('pictureInPictureChanged', {'active': true});
      await send('diagnosticEvent', {
        'kind': 'apple.memory',
        'time': exitTime,
        'detail': 'warning=application',
      });
      await send('diagnosticEvent', {
        'kind': 'arbitrary',
        'detail': 'not allowed',
      });
      runtime.setPrivacy(allowed: false, admin: false);
      await send('diagnosticEvent', {
        'kind': 'apple.crash',
        'detail': 'not allowed',
      });
      expect(calls, ['pictureInPictureChanged']);
      expect(DiaryService.fullText, contains('warning=application'));
      expect(DiaryService.fullText, isNot(contains('not allowed')));
    },
  );

  test('standalone native summary does not require Android API', () async {
    await DiaryService.checkExit(
      () async => null,
      native: {
        'time': exitTime,
        'run': previous,
        'kind': 'windows.exception',
        'detail': 'module=player.dll offset=0x55',
      },
    );
    expect(DiaryService.records.single.run, previous);
    expect(DiaryService.records.single.level, 'error');
    expect(DiaryService.exitSummary, contains('offset=0x55'));
  });

  test(
    'ZIP contains only selected records, dump requires matching explicit request',
    () async {
      await dump.writeAsBytes([...ascii.encode('MDMP'), ...List.filled(60, 0)]);
      await DiaryService.checkExit(() async => {'time': exitTime, 'reason': 5});
      DiaryService.add('[Play] ready token=private');
      DiaryService.add('rssKB=300', event: 'runtime.resources');
      DiaryService.add('HTTP 503', event: 'network.failure');
      DiaryService.add('excluded', event: 'core.log');
      final entries = DiaryService.records
          .where((e) => e.module != 'core')
          .toList();
      Future<Archive> bundle({
        bool include = false,
        bool filter = false,
      }) async {
        final bytes = await DiagnosticBundle.build(
          filter ? entries.where((e) => e.module == 'play').toList() : entries,
          current: DiaryService.currentRun,
          previous: previous,
          environment: {'platform': 'test'},
          dumpLogPath: include ? DiaryService.nativeLogPath : null,
        );
        return ZipDecoder().decodeBytes(bytes, verify: true);
      }

      final standard = await bundle();
      expect(
        standard.files.map((f) => f.name),
        unorderedEquals([
          'environment.json',
          'playback.log',
          'current-run.log',
          'previous-run.log',
          'memory.log',
          'network.log',
          'crash/report.json',
        ]),
      );
      for (final file in standard.files) {
        expect(utf8.decode(file.content), isNot(matches('private|excluded')));
      }
      expect(
        (await bundle(include: true)).findFile('crash/previous.dmp'),
        isNotNull,
      );
      await expectLater(bundle(include: true, filter: true), throwsStateError);
      await dump.writeAsBytes(List.filled(40, 0));
      await expectLater(bundle(include: true), throwsFormatException);
    },
  );

  test(
    'privacy change rejects late environment responses and stops sampling',
    () async {
      final runtime = RuntimeDiagnostics();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final requested = Completer<void>();
      final delayed = Completer<Map<String, Object>>();
      final methods = <String>[];
      messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
        methods.add(call.method);
        switch (call.method) {
          case 'configureDiagnostics':
            return true;
          case 'getDiagnosticEnvironment':
            requested.complete();
            return delayed.future;
          default:
            throw MissingPluginException();
        }
      });
      runtime.initialize(prefs, const AppDevice(version: 'test'));
      runtime.setPrivacy(allowed: true, admin: false);
      await requested.future;
      runtime.setPrivacy(allowed: false, admin: false);
      delayed.complete({'model': 'private'});
      await pumpEventQueue();
      await runtime.sample();
      expect(runtime.environment, isEmpty);
      expect(prefs.containsKey('diagnostics.lastRun'), isFalse);
      expect(methods, [
        'configureDiagnostics',
        'getDiagnosticEnvironment',
        'configureDiagnostics',
      ]);
      expect(DiaryService.fullText, isNot(contains('private')));
      expect(runtime.canDump, isFalse);
    },
  );

  test(
    'only known fields are recorded, clear and normal close update the marker',
    () async {
      final runtime = RuntimeDiagnostics();
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final captured = <MethodCall>[];
      messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
        captured.add(call);
        switch (call.method) {
          case 'configureDiagnostics':
            return true;
          case 'getDiagnosticEnvironment':
            return {
              'osVersion': 'test',
              'model': 'sample',
              'serial': 'private',
            };
          case 'getDiagnosticResources':
            return {'threads': 8, 'rssKB': 120, 'credentials': 'private'};
          default:
            return null;
        }
      });
      runtime.initialize(prefs, const AppDevice(version: 'test'));
      runtime.setPrivacy(allowed: true, admin: false);
      await pumpEventQueue();
      await runtime.sample(speed: 123);
      expect(DiaryService.fullText, contains('networkBps=123'));
      expect(DiaryService.fullText, contains('threads=8'));
      expect(DiaryService.fullText, isNot(contains('private')));
      await runtime.close();
      expect(prefs.getString('diagnostics.lastRun'), endsWith(':closed'));
      await runtime.clear();
      expect(captured.last.arguments['clear'], true);
      expect(captured.last.arguments['allowDump'], false);
      expect(
        prefs.getString('diagnostics.lastRun'),
        '${DiaryService.currentRun}:$pid',
      );
    },
  );
}
