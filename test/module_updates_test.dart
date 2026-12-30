import 'dart:async';

import 'package:duanju_app/module_updates.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const origin = 'https://example.org/index.json';
const installed = SourceModule(
  id: 'example',
  name: '示例',
  version: '1.0.0',
  indexUrl: origin,
);
ModuleIndexEntry entry(
  String version, {
  String id = 'example',
  bool bundled = false,
  String indexUrl = origin,
}) => ModuleIndexEntry(
  id: id,
  name: '示例',
  version: version,
  bundled: bundled,
  indexUrl: bundled ? '' : indexUrl,
);

void main() {
  test(
    'startup and manual checks share a request and resume waits six hours',
    () async {
      var now = DateTime(2026);
      var calls = 0;
      final scheduler = BundledUpdateScheduler(() async {
        calls++;
        return const [BundledUpdate('example', 'current')];
      }, now: () => now);
      addTearDown(scheduler.dispose);
      scheduler.onResumed();
      expect(calls, 0);
      scheduler.start();
      final first = scheduler.check();
      expect(scheduler.check(), same(first));
      await first;
      now = now.add(const Duration(hours: 5));
      scheduler.onResumed();
      expect(calls, 1);
      now = now.add(const Duration(hours: 1));
      scheduler.onResumed();
      await pumpEventQueue();
      expect(calls, 2);
    },
  );

  test(
    'temporary errors retry at most three times; verification never retries',
    () async {
      for (final status in [
        'check_failed',
        'download_failed',
        'verification_failed',
        'removed',
        'unconfigured',
        'invalid',
      ]) {
        var calls = 0;
        final scheduler = BundledUpdateScheduler(() async {
          calls++;
          return [BundledUpdate('example', status)];
        }, retryDelays: List.filled(3, Duration.zero));
        scheduler.start();
        await pumpEventQueue();
        scheduler.onResumed();
        await pumpEventQueue();
        expect(
          calls,
          ['check_failed', 'download_failed'].contains(status) ? 4 : 1,
          reason: status,
        );
        scheduler.dispose();
      }
    },
  );

  test(
    'reinstall during a check rechecks the newly installed module once',
    () async {
      final pending = Completer<List<BundledUpdate>>();
      var calls = 0;
      var refreshes = 0;
      final scheduler = BundledUpdateScheduler(() async {
        if (++calls == 1) return pending.future;
        return const [BundledUpdate('example', 'updated', '1.0.13')];
      })..addListener(() => refreshes++);
      addTearDown(scheduler.dispose);
      final result = scheduler.check();
      scheduler.afterInstall();
      scheduler.afterInstall();
      pending.complete(const [BundledUpdate('example', 'removed')]);
      expect((await result).single.version, '1.0.13');
      expect(calls, 2);
      expect(refreshes, 1);
    },
  );

  test('manual report distinguishes partial failure from no updates', () {
    final partial = moduleUpdateReport(
      cloud: const [BundledUpdate('example', 'updated', '1.0.13')],
      installed: const [installed],
      index: const ModuleStore([], warning: 'offline'),
    );
    expect(partial.failed, isTrue);
    expect(partial.message, contains('示例 已更新至 1.0.13'));
    expect(partial.message, contains('在线仓库检查失败'));
    final available = moduleUpdateReport(
      cloud: const [],
      installed: const [installed],
      index: ModuleStore([entry('1.0.1')]),
    );
    expect(available.failed, isFalse);
    expect(available.message, contains('1 个已安装站源可以更新'));
    final failed = moduleUpdateReport(
      cloud: const [BundledUpdate('example', 'verification_failed')],
      installed: const [installed],
      index: const ModuleStore([]),
    );
    expect(failed.failed, isTrue);
    expect(failed.message, contains('校验失败'));
  });

  test('only installed healthy modules with newer versions are offered', () {
    expect(availableModuleUpdates([installed], [entry('1.0.0')], {}), isEmpty);
    expect(availableModuleUpdates([installed], [entry('0.9.9')], {}), isEmpty);
    expect(
      availableModuleUpdates([installed], [entry('1.0.1', id: 'other')], {}),
      isEmpty,
    );
    expect(
      availableModuleUpdates(
        [
          const SourceModule(
            id: 'example',
            name: '示例',
            version: '1.0.0',
            error: '损坏',
          ),
        ],
        [entry('1.0.1')],
        {},
      ),
      isEmpty,
    );
    expect(
      availableModuleUpdates(
        [installed],
        [entry('1.0.1')],
        {},
      ).single.latest.version,
      '1.0.1',
    );
  });

  test('only the bound repository can offer updates or suppress reminders', () {
    final other = entry('9.0.0', indexUrl: 'https://other.test/index.json');
    final current = entry('1.0.1');
    final updates = availableModuleUpdates([installed], [other, current], {
      other.reminderKey: current.version,
    });
    expect(updates.single.latest, same(current));
    expect(availableModuleUpdates([installed], [other], {}), isEmpty);
    const old = SourceModule(id: 'example', name: 'Legacy');
    expect(availableModuleUpdates([old], [current], {}), isEmpty);
    const builtin = SourceModule(id: 'example', name: 'Bundled', bundled: true);
    expect(availableModuleUpdates([builtin], [other], {}), isEmpty);
  });

  test(
    'empty and disabled subscriptions stay offline, one error is isolated',
    () async {
      final calls = <String>[];
      Future<ModuleStore> fetch(String url) async {
        calls.add(url);
        if (url != origin) throw StateError('offline');
        return ModuleStore([entry('1.1.0')]);
      }

      expect((await loadModuleIndexes([], fetch)).entries, isEmpty);
      final result = await loadModuleIndexes(const [
        ModuleSubscription(
          name: 'Off',
          url: 'https://off.test/index.json',
          enabled: false,
        ),
        ModuleSubscription(name: 'A', url: origin),
        ModuleSubscription(name: 'B', url: 'https://b.test/index.json'),
      ], fetch);
      expect(calls, [origin, 'https://b.test/index.json']);
      expect(result.entries.single.indexUrl, origin);
      expect(result.warning, 'B');
    },
  );

  test('the highest version is chosen within the same repository', () {
    final online = entry('1.1.0');
    final updates = availableModuleUpdates(
      [installed],
      [entry('1.1.0', bundled: true), entry('1.0.1'), online],
      {},
    );
    expect(updates.single.latest, same(online));
  });

  test('ignoring one version does not suppress a later version', () {
    expect(
      availableModuleUpdates([installed], [entry('1.0.1')], {
        '$origin|example': '1.0.1',
      }),
      isEmpty,
    );
    expect(
      availableModuleUpdates([installed], [entry('1.0.2')], {
        '$origin|example': '1.0.1',
      }).single.latest.version,
      '1.0.2',
    );
  });

  test('ignored versions persist independently of other preferences', () async {
    SharedPreferences.setMockInitialValues({'existing': 'preserved'});
    final preferences = await SharedPreferences.getInstance();
    await ModuleUpdatePreferences(
      preferences,
    ).ignore([ModuleUpdate(installed, entry('1.0.1'))]);
    expect(ModuleUpdatePreferences(preferences).ignored, {
      '$origin|example': '1.0.1',
    });
    expect(preferences.getString('existing'), 'preserved');
    await ModuleUpdatePreferences(preferences).ignore([
      ModuleUpdate(
        const SourceModule(id: 'second', name: '第二个'),
        entry('2.0.0', id: 'second'),
      ),
    ]);
    expect(ModuleUpdatePreferences(preferences).ignored, {
      '$origin|example': '1.0.1',
      '$origin|second': '2.0.0',
    });
  });

  test('missing or malformed reminder data is treated as empty', () async {
    for (final value in [null, 3, '{broken', '[]']) {
      SharedPreferences.setMockInitialValues({
        ModuleUpdatePreferences.storageKey: ?value,
      });
      expect(
        ModuleUpdatePreferences(await SharedPreferences.getInstance()).ignored,
        isEmpty,
      );
    }
  });
}
