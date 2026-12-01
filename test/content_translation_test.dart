import 'dart:async';

import 'package:duanju_app/content_translation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'sync does not activate when model is missing and triggers callback',
    () async {
      var missing = 0;
      final service = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => false,
      );

      service.sync(true, onMissingModel: () => missing++);
      await Future<void>.delayed(Duration.zero);

      expect(service.active.value, isFalse);
      expect(missing, 1);
    },
  );

  test(
    'sync activates when model is ready and closes translator on disable',
    () async {
      var closed = 0;
      final service = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => true,
        closeTranslator: () async => closed++,
      );

      service.sync(true);
      await Future<void>.delayed(Duration.zero);
      expect(service.active.value, isTrue);

      service.sync(false);
      expect(service.active.value, isFalse);
      expect(closed, 1);
    },
  );

  test('waits for in-flight translations before closing translator', () async {
    final completer = Completer<String>();
    var closed = 0;
    final service = ContentTranslation(
      supportedOverride: true,
      announceDelay: Duration.zero,
      checkModel: () async => true,
      translateText: (_) => completer.future,
      closeTranslator: () async => closed++,
    );

    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    final pending = service.translate('正在翻译');
    service.sync(false);
    await Future<void>.delayed(Duration.zero);
    expect(closed, 0);

    completer.complete('Translating');
    expect(await pending, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(closed, 1);
  });

  test('caches empty, unchanged, and failed results until disabled', () async {
    var calls = 0;
    final service = ContentTranslation(
      supportedOverride: true,
      announceDelay: Duration.zero,
      checkModel: () async => true,
      translateText: (source) async {
        calls++;
        return switch (source) {
          '空结果' => '',
          '原样' => '原样',
          '异常' => throw StateError('boom'),
          _ => 'Translated $source',
        };
      },
    );

    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    expect(await service.translate('空结果'), isNull);
    expect(await service.translate('原样'), isNull);
    expect(await service.translate('异常'), isNull);
    expect(calls, 3);

    expect(service.lookup('空结果'), isNull);
    expect(service.lookup('原样'), isNull);
    expect(service.lookup('异常'), isNull);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 3);

    service.sync(false);
    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    expect(await service.translate('异常'), isNull);
    expect(calls, 4);
  });

  test('evicts least recently used cache entries', () async {
    var calls = 0;
    final service = ContentTranslation(
      supportedOverride: true,
      cacheLimit: 2,
      announceDelay: Duration.zero,
      checkModel: () async => true,
      translateText: (source) async {
        calls++;
        return 'EN:$source';
      },
    );

    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    expect(await service.translate('一'), 'EN:一');
    expect(await service.translate('二'), 'EN:二');
    expect(service.lookup('一'), 'EN:一');
    expect(await service.translate('三'), 'EN:三');

    expect(service.cached('一'), 'EN:一');
    expect(service.cached('三'), 'EN:三');
    expect(service.cached('二'), isNull);
    expect(calls, 3);
  });

  test(
    'prepare shares ongoing download and clears state when finished',
    () async {
      final completer = Completer<bool>();
      var downloads = 0;
      final service = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => false,
        downloadModel: () {
          downloads++;
          return completer.future;
        },
      );

      final first = service.prepare();
      final second = service.prepare();
      expect(identical(first, second), isTrue);
      expect(service.ongoingDownload, same(first));
      expect(service.downloadStarted.value, isNotNull);

      completer.complete(true);
      expect(await first, isTrue);
      expect(downloads, 1);
      expect(service.ongoingDownload, isNull);
      expect(service.downloadStarted.value, isNull);
    },
  );
}
