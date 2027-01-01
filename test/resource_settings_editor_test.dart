import 'dart:async';
import 'dart:ui';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/resource_settings.dart';
import 'package:duanju_app/resource_settings_editor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _FailingRepository extends FakeRepository {
  @override
  Future<ResourceSettings> saveResourceSettings(ResourceSettings settings) =>
      Future.error(AppFailure('保存失败'));
}

void main() {
  test('admins load and save, the saved copy replaces the local one', () async {
    final repository = FakeRepository()
      ..resource = const ResourceSettings(catalogConcurrency: 4);
    final editor = ResourceSettingsEditor(repository, await openStore());
    addTearDown(editor.dispose);

    await editor.load();
    expect(editor.settings?.catalogConcurrency, 4);

    await editor.save(editor.settings!.copyWith(downloadConcurrency: 5));
    expect(repository.savedResources.single.downloadConcurrency, 5);
    expect(editor.settings?.downloadConcurrency, 5);
    expect(editor.saving, isFalse);
  });

  test('other users never load the settings', () async {
    final editor = ResourceSettingsEditor(
      FakeRepository(),
      await openStore(viewerPreferences),
    );
    addTearDown(editor.dispose);

    await editor.load();
    expect(editor.allowed, isFalse);
    expect(editor.settings, isNull);
  });

  test('a failed save keeps the old settings and reports the error', () async {
    final editor = ResourceSettingsEditor(
      _FailingRepository(),
      await openStore(),
    );
    addTearDown(editor.dispose);
    await editor.load();

    await expectLater(
      editor.save(editor.settings!.copyWith(downloadConcurrency: 5)),
      throwsA(isA<AppFailure>()),
    );
    expect(editor.settings?.downloadConcurrency, 2);
    expect(editor.saving, isFalse);
  });

  test(
    'legacy settings default to 512 MiB and all cache limits round-trip',
    () {
      final legacy = const ResourceSettings().toJson()
        ..remove('playbackCacheMiB');
      expect(const ResourceSettings().playbackCacheMiB, 512);
      expect(ResourceSettings.fromJson(legacy).playbackCacheMiB, 512);
      for (final limit in [
        0,
        1,
        256,
        512,
        750,
        1024,
        2048,
        5120,
        10240,
        12345,
      ]) {
        final json = ResourceSettings.fromJson(
          legacy,
        ).copyWith(playbackCacheMiB: limit).toJson();
        expect(json['playbackCacheMiB'], limit);
        expect(ResourceSettings.fromJson(json).playbackCacheMiB, limit);
      }
    },
  );

  test('custom cache limits convert whole units without overflowing bytes', () {
    const parse = ResourceSettings.parsePlaybackCacheMiB;
    const max = ResourceSettings.maxPlaybackCacheMiB;
    expect(parse('750', gigabytes: false), 750);
    expect(parse(' 12 ', gigabytes: true), 12288);
    expect(parse('$max', gigabytes: false), max);
    expect(parse('${max ~/ 1024}', gigabytes: true), (max ~/ 1024) * 1024);
    expect(parse('${max + 1}', gigabytes: false), isNull);
    expect(parse('${max ~/ 1024 + 1}', gigabytes: true), isNull);
    for (final text in [
      '',
      '0',
      '-1',
      '1.5',
      '0xff',
      'abc',
      '99999999999999999999',
    ]) {
      expect(parse(text, gigabytes: false), isNull, reason: text);
    }
  });

  test(
    'cache and proxy edits preserve each other and download settings',
    () async {
      const original = ResourceSettings(
        proxyMode: 'direct',
        downloadConcurrency: 4,
        downloadBySource: true,
        filterHlsAds: false,
        sourceProxies: {
          'group': SourceProxy('manual', 'http://localhost:8080'),
        },
      );
      final repository = FakeRepository()..resource = original;
      final editor = ResourceSettingsEditor(repository, await openStore());
      addTearDown(editor.dispose);
      await editor.load();
      await editor.save(editor.settings!.copyWith(playbackCacheMiB: 0));
      expect(repository.savedResources.single.toJson(), {
        ...original.toJson(),
        'playbackCacheMiB': 0,
      });
      await editor.save(editor.settings!.withSourceProxy('group', null));
      expect(repository.savedResources.last.playbackCacheMiB, 0);
    },
  );

  test('filterHlsAds defaults to true for legacy json and persists false', () {
    final legacy = ResourceSettings.fromJson({
      'proxyMode': 'auto',
      'catalogConcurrency': 3,
      'downloadConcurrency': 2,
    });
    expect(legacy.filterHlsAds, isTrue);

    final disabled = legacy.copyWith(filterHlsAds: false);
    final roundTripped = ResourceSettings.fromJson(disabled.toJson());
    expect(roundTripped.filterHlsAds, isFalse);
  });

  test('proxy changes during a read trigger one follow-up read', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final first = Completer<Map<String, dynamic>>();
    var reads = 0;
    final updates = <int>[];
    final monitor = SystemProxyMonitor.startForTesting(
      (value) async => updates.add(value['seq'] as int),
      readProxy: () async => ++reads == 1 ? first.future : {'seq': reads},
    );
    addTearDown(SystemProxyMonitor.stop);
    unawaited(monitor.refresh());
    unawaited(monitor.refresh());
    expect(reads, 1);
    first.complete({'seq': 1});
    await pumpEventQueue();
    expect(reads, 2);
    expect(updates.last, 2);
  });

  test('a stopped monitor cannot publish a late system proxy', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final pending = Completer<Map<String, dynamic>>();
    final updates = <Map<String, dynamic>>[];
    SystemProxyMonitor.startForTesting(
      (value) async => updates.add(value),
      readProxy: () => pending.future,
    );
    SystemProxyMonitor.stop();
    pending.complete({'http': 'http://old.test:8080'});
    await pumpEventQueue();
    expect(updates, isEmpty);
  });

  test(
    'system proxy monitor pauses polling in background and resumes on foreground',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      var reads = 0;
      final updates = <Map<String, dynamic>>[];
      final monitor = SystemProxyMonitor.startForTesting(
        (value) async => updates.add(value),
        interval: const Duration(milliseconds: 25),
        readProxy: () async => {'seq': ++reads},
      );
      addTearDown(SystemProxyMonitor.stop);
      await pumpEventQueue();

      expect(monitor.polling, isTrue);
      expect(reads, 1);
      expect(updates, hasLength(1));

      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        monitor.didChangeAppLifecycleState(state);
        expect(monitor.polling, isFalse);
      }
      final pausedReads = reads;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(reads, pausedReads);

      monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(monitor.polling, isTrue);
      expect(reads, pausedReads + 1);

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(reads, greaterThan(pausedReads + 1));
    },
  );
}
