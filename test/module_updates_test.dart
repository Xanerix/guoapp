import 'dart:async';

import 'package:duanju_app/module_updates.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const installed = SourceModule(id: 'example', name: '示例', version: '1.0.0');
ModuleIndexEntry entry(
  String version, {
  String id = 'example',
  bool bundled = false,
}) => ModuleIndexEntry(id: id, name: '示例', version: version, bundled: bundled);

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

  test('the highest version is chosen and the online copy wins a tie', () {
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
        'example': '1.0.1',
      }),
      isEmpty,
    );
    expect(
      availableModuleUpdates([installed], [entry('1.0.2')], {
        'example': '1.0.1',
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
    expect(ModuleUpdatePreferences(preferences).ignored, {'example': '1.0.1'});
    expect(preferences.getString('existing'), 'preserved');
    await ModuleUpdatePreferences(preferences).ignore([
      ModuleUpdate(
        const SourceModule(id: 'second', name: '第二个'),
        entry('2.0.0', id: 'second'),
      ),
    ]);
    expect(ModuleUpdatePreferences(preferences).ignored, {
      'example': '1.0.1',
      'second': '2.0.0',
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
