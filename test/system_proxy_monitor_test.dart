import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/resource_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const device = MethodChannel('duanju/device');
  const network = MethodChannel('duanju/network_changes');
  const codec = StandardMethodCodec();

  Future<void> notify({String channel = 'duanju/network_changes'}) =>
      messenger.handlePlatformMessage(
        channel,
        codec.encodeMethodCall(const MethodCall('changed')),
        null,
      );

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    SystemProxyMonitor.stop();
    messenger.setMockMethodCallHandler(device, null);
    messenger.setMockMethodCallHandler(network, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('Android reports the current default network on demand', () async {
    final calls = <String>[];
    var available = false;
    messenger.setMockMethodCallHandler(network, (call) async {
      calls.add(call.method);
      return available;
    });
    expect(await SystemProxyMonitor.hasDefaultNetwork(), isFalse);
    available = true;
    expect(await SystemProxyMonitor.hasDefaultNetwork(), isTrue);
    expect(calls, ['hasDefaultNetwork', 'hasDefaultNetwork']);
  });

  test('missing or failed default network queries return null', () async {
    expect(await SystemProxyMonitor.hasDefaultNetwork(), isNull);
    var calls = 0;
    messenger.setMockMethodCallHandler(network, (_) async {
      calls++;
      throw PlatformException(code: 'unavailable');
    });
    expect(await SystemProxyMonitor.hasDefaultNetwork(), isNull);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(await SystemProxyMonitor.hasDefaultNetwork(), isNull);
    expect(calls, 1);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    test('$platform startup waits for the first proxy update', () async {
      debugDefaultTargetPlatformOverride = platform;
      final update = Completer<bool>();
      final calls = <String>[];
      messenger.setMockMethodCallHandler(device, (call) async {
        calls.add(call.method);
        return {'pac': true};
      });
      final started = SystemProxyMonitor.start((proxy) async {
        calls.add('update:${proxy['pac']}');
        return update.future;
      }, resetNetwork: (reason) async => calls.add(reason));
      unawaited(started.then((_) => calls.add('ready')));
      await pumpEventQueue();
      expect(calls, ['systemProxy', 'update:true']);
      update.complete(false);
      await started;
      expect(calls, ['systemProxy', 'update:true', 'ready']);
    });
  }

  test(
    'startup is bounded and a late read superseded by a change is ignored',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final first = Completer<Map<String, dynamic>>();
      var reads = 0;
      messenger.setMockMethodCallHandler(
        device,
        (_) async => ++reads == 1 ? first.future : {'seq': reads},
      );
      final reset = Completer<String>();
      final updates = <int>[];
      await SystemProxyMonitor.start(
        (proxy) async {
          updates.add(proxy['seq'] as int);
          return false;
        },
        resetNetwork: (reason) async => reset.complete(reason),
      ).timeout(const Duration(seconds: 2));
      expect(reads, 1);
      await notify();
      first.complete({'seq': 1});
      expect(
        await reset.future.timeout(const Duration(seconds: 2)),
        'network_changed',
      );
      expect(updates, [2]);
    },
  );

  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    test(
      '$platform coalesces network changes without reading a proxy',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        final calls = <String>[];
        messenger.setMockMethodCallHandler(device, (call) async {
          calls.add(call.method);
          return {};
        });
        await SystemProxyMonitor.start((_) async {
          calls.add('update');
          return false;
        }, resetNetwork: (reason) async => calls.add(reason));
        await notify();
        await notify();
        expect(calls, isEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(calls, ['network_changed']);
      },
    );
  }

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  ]) {
    test('$platform treats an unfocused window as visible', () async {
      debugDefaultTargetPlatformOverride = platform;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(device, (call) async {
        calls.add(call.method);
        return {};
      });
      await SystemProxyMonitor.start(
        (_) async => false,
        resetNetwork: (reason) async => calls.add(reason),
      );
      final proxyRead = [if (platform == TargetPlatform.macOS) 'systemProxy'];
      expect(calls, proxyRead);
      calls.clear();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, proxyRead);
      calls.clear();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await notify();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, [...proxyRead, 'network_changed']);
      calls.clear();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, [...proxyRead, 'resumed']);
    });
  }

  test(
    'Android channels share a refresh and only explicit changed skips reset',
    () async {
      final calls = <Map<String, dynamic>>[];
      final results = <Object>[
        false,
        {'changed': true},
        {'changed': false},
        true,
      ];
      messenger.setMockMethodCallHandler(device, (_) async => {'pac': true});
      final repository = NativeRepository(
        nativeRequest: (body) async {
          final request = jsonDecode(body) as Map<String, dynamic>;
          calls.add(request);
          return {
            'ok': true,
            if (request['action'] == 'updateSystemProxy')
              'data': results.removeAt(0),
          };
        },
      );
      await repository.initialize(
        supportDirectory: Directory.current,
        cacheDirectory: Directory.current,
      );
      expect(calls.map((call) => call['action']), [
        'initialize',
        'updateSystemProxy',
      ]);
      calls.clear();
      await notify(channel: 'duanju/system_proxy');
      await notify();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, [
        {
          'action': 'updateSystemProxy',
          'systemProxy': {'pac': true},
        },
      ]);
      for (final channel in ['duanju/network_changes', 'duanju/system_proxy']) {
        calls.clear();
        await notify(channel: channel);
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(calls, [
          {
            'action': 'updateSystemProxy',
            'systemProxy': {'pac': true},
          },
          {'action': 'resetNetwork', 'reason': 'network_changed'},
        ]);
      }
    },
  );

  test('a change during update or reset is handled by a fresh pass', () async {
    var reads = 0;
    final calls = <String>[];
    final updating = Completer<bool>();
    final resetting = Completer<void>();
    SystemProxyMonitor.startForTesting(
      (proxy) async {
        calls.add('update:${proxy['seq']}');
        if (proxy['seq'] == 2) return updating.future;
        return false;
      },
      readProxy: () async => {'seq': ++reads},
      resetNetwork: (reason) async {
        calls.add(reason);
        await resetting.future;
      },
    );
    await pumpEventQueue();
    await notify();
    await pumpEventQueue();
    await notify();
    await pumpEventQueue();
    expect(calls, ['update:1', 'update:2']);
    updating.complete(true);
    await pumpEventQueue();
    expect(calls, ['update:1', 'update:2', 'update:3', 'network_changed']);
    await notify();
    await pumpEventQueue();
    expect(reads, 3);
    resetting.complete();
    await pumpEventQueue();
    expect(calls.skip(4), ['update:4', 'network_changed']);
  });

  test(
    'background defers changes, discards late reads and does not retry',
    () async {
      final pending = Completer<Map<String, dynamic>>();
      var reads = 0;
      final calls = <String>[];
      final monitor = SystemProxyMonitor.startForTesting(
        (proxy) async => calls.add('update:${proxy['seq']}'),
        readProxy: () async => ++reads == 1 ? pending.future : {'seq': reads},
        resetNetwork: (reason) async => calls.add(reason),
      );
      await notify();
      monitor.didChangeAppLifecycleState(AppLifecycleState.paused);
      await notify();
      await monitor.refresh();
      pending.complete({'seq': 1});
      await pumpEventQueue();
      expect(reads, 1);
      expect(calls, isEmpty);
      monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(calls, ['update:2', 'network_changed']);
      monitor.didChangeAppLifecycleState(AppLifecycleState.hidden);
      monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
      monitor.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(calls.skip(2), ['update:3', 'resumed']);
    },
  );

  test(
    'failed proxy read or update does not suppress a network reset',
    () async {
      var reads = 0;
      final calls = <String>[];
      SystemProxyMonitor.startForTesting(
        (proxy) async {
          calls.add('update');
          throw StateError('update');
        },
        readProxy: () async {
          if (++reads == 1) return null;
          if (reads == 2) throw StateError('read');
          return {};
        },
        resetNetwork: (reason) async => calls.add(reason),
      );
      await pumpEventQueue();
      await notify();
      await pumpEventQueue();
      await notify();
      await pumpEventQueue();
      expect(calls, ['network_changed', 'update', 'network_changed']);
    },
  );
}
