import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/diary_service.dart';
import 'package:duanju_app/download_converter.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/download_preferences.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ConvertingRepository extends FakeRepository {
  final begun = <String>[];
  final finished = <String>[];
  final finishedDurations = <String, int>{};
  final cachedDanmaku = <(String, int)>[];
  final failingBegins = <String>{};
  bool failDanmakuCache = false;

  @override
  Future<DownloadConversion> beginConversion(String id) async {
    begun.add(id);
    if (failingBegins.contains(id)) throw AppFailure('下载文件不完整');
    return (
      input: id.endsWith(':1') ? '/work/$id/media.mp4' : '/work/$id/index.m3u8',
      key: id.endsWith(':1') ? 'abcd' : '',
      output: '/work/$id/.convert.mp4',
    );
  }

  @override
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {
    finished.add('$id|$result');
    finishedDurations[id] = durationMs;
    if (result != 'done') return;
    jobs = [
      for (final job in jobs!)
        job.id == id
            ? downloadJob(job.drama, job.episode.number, created: job.created)
            : job,
    ];
  }

  @override
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async {
    cachedDanmaku.add((id, durationMs));
    if (failDanmakuCache) throw AppFailure('限流');
    return 12;
  }
}

class _Executor implements MediaExecutor {
  final runs = <List<String>>[];
  final progress = <void Function(double)?>[];
  Completer<void>? running;
  int cancels = 0;
  List<Map<String, String>> streams = [
    {'codec_type': 'video', 'codec_name': 'h264'},
  ];

  @override
  Future<MediaProbe> probe(String file) async => MediaProbe({
    'format': {'duration': '12'},
    'streams': streams,
  });

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) {
    runs.add(arguments);
    this.progress.add(progress);
    return (running = Completer<void>()).future;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    final current = running;
    if (current != null && !current.isCompleted) {
      current.completeError(AppFailure('已取消本地媒体处理'));
    }
  }

  void finish([Object? error]) {
    final current = running!;
    error == null ? current.complete() : current.completeError(error);
  }
}

void main() {
  final show = drama('a', title: '剧甲');

  Future<(DownloadOverview, DownloadConverter)> start(
    _ConvertingRepository repository,
    _Executor executor, {
    int limit = 1,
    List<_Executor> additional = const [],
  }) async {
    final store = await openStore();
    await store.setConversionConcurrency(limit);
    final overview = DownloadOverview(
      repository,
      store,
      interval: const Duration(hours: 1),
    );
    addTearDown(overview.dispose);
    final executors = [executor, ...additional].iterator;
    final converter = DownloadConverter(
      repository,
      overview,
      createExecutor: () =>
          executors.moveNext() ? executors.current : _Executor(),
    );
    addTearDown(converter.dispose);
    await pumpEventQueue();
    return (overview, converter);
  }

  test('converts finished downloads one at a time in queue order', () async {
    final repository = _ConvertingRepository()
      ..jobs = [
        downloadJob(show, 2, state: 'converting', created: 1),
        downloadJob(show, 1, state: 'converting', created: 1),
        downloadJob(show, 3, state: 'downloading', progress: .4, created: 2),
      ];
    final executor = _Executor();
    final second = _Executor();
    final (_, converter) = await start(
      repository,
      executor,
      additional: [second],
    );

    expect(repository.begun, ['hongguo:a:1']);
    expect(executor.runs.single, [
      '-decryption_key',
      'abcd',
      '-i',
      '/work/hongguo:a:1/media.mp4',
      '-map',
      '0:v:0?',
      '-map',
      '0:a:0?',
      '-c',
      'copy',
      '-movflags',
      '+faststart',
      '/work/hongguo:a:1/.convert.mp4',
    ]);
    executor.progress.single!(.5);
    expect(converter.progressOf('hongguo:a:1'), .5);
    expect(converter.progressOf('hongguo:a:2'), isNull);

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|done']);
    expect(repository.begun, ['hongguo:a:1', 'hongguo:a:2']);
    expect(second.runs.single.take(5), [
      '-allowed_extensions',
      'ALL',
      '-extension_picky',
      '0',
      '-i',
    ]);
  });

  test('limits parallel work and fills a free slot in order', () async {
    final repository = _ConvertingRepository()
      ..jobs = [
        for (final i in [3, 1, 2]) downloadJob(show, i, state: 'converting'),
      ];
    final first = _Executor(), second = _Executor(), third = _Executor();
    final (overview, converter) = await start(
      repository,
      first,
      limit: 2,
      additional: [second, third],
    );
    await overview.refresh();
    expect(repository.begun, ['hongguo:a:1', 'hongguo:a:2']);
    first.progress.single!(.3);
    second.progress.single!(.7);
    expect(converter.progressOf('hongguo:a:1'), .3);
    expect(converter.progressOf('hongguo:a:2'), .7);
    expect(converter.progressOf('hongguo:a:3'), isNull);
    second.finish();
    await pumpEventQueue();
    expect(repository.begun, ['hongguo:a:1', 'hongguo:a:2', 'hongguo:a:3']);
    second.progress.single!(1);
    expect(converter.progressOf('hongguo:a:2'), isNull);
    expect(converter.progressOf('hongguo:a:3'), 0);
    expect(first.cancels, 0);
    first.finish();
    third.finish();
    await pumpEventQueue();
    expect(repository.finished, hasLength(3));
    expect(repository.begun, hasLength(3));
    expect(repository.cachedDanmaku, hasLength(3));
  });

  test(
    'raising and lowering the limit does not interrupt running work',
    () async {
      final repository = _ConvertingRepository()
        ..jobs = [
          for (var i = 1; i <= 3; i++)
            downloadJob(show, i, state: 'converting'),
        ];
      final first = _Executor(), second = _Executor(), third = _Executor();
      final (overview, _) = await start(
        repository,
        first,
        additional: [second, third],
      );
      expect(repository.begun, hasLength(1));
      await overview.store.setConversionConcurrency(2);
      await pumpEventQueue();
      expect(repository.begun, hasLength(2));
      await overview.store.setConversionConcurrency(1);
      first.finish(AppFailure('failed'));
      await pumpEventQueue();
      expect(repository.begun, hasLength(2));
      expect(second.cancels, 0);
      second.finish();
      await pumpEventQueue();
      expect(repository.begun.last, 'hongguo:a:3');
      expect(repository.finished, ['hongguo:a:1|failed', 'hongguo:a:2|done']);
    },
  );

  test('removing a running task only cancels its own executor', () async {
    final repository = _ConvertingRepository()
      ..jobs = [
        for (var i = 1; i <= 3; i++) downloadJob(show, i, state: 'converting'),
      ];
    final first = _Executor(), second = _Executor(), third = _Executor();
    final (overview, _) = await start(
      repository,
      first,
      limit: 2,
      additional: [second, third],
    );
    repository.jobs = repository.jobs!.skip(1).toList();
    await overview.refresh();
    await pumpEventQueue();
    expect(first.cancels, 1);
    expect(second.cancels, 0);
    expect(repository.finished, ['hongguo:a:1|cancel']);
    expect(third.runs, hasLength(1));
    second.finish();
    await pumpEventQueue();
    expect(repository.finished.last, 'hongguo:a:2|done');
  });

  test('audio-only chapters convert without a video track', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting', created: 1)];
    final executor = _Executor()
      ..streams = [
        {'codec_type': 'audio', 'codec_name': 'opus'},
      ];
    await start(repository, executor);

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|done']);
  });

  test('output without any media track fails', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting', created: 1)];
    final executor = _Executor()..streams = [];
    await start(repository, executor);

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|failed']);
  });

  test('a failed conversion is reported and logged', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final executor = _Executor();
    await start(repository, executor);

    executor.finish(AppFailure('本地媒体处理失败（1），原分集已保留。'));
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|failed']);
    expect(
      DiaryService.entries.last,
      allOf(contains('第 1 集转换失败'), isNot(contains('剧甲'))),
    );
  });

  test('removing the episode cancels its conversion', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final executor = _Executor();
    final (overview, _) = await start(repository, executor);

    repository.jobs = [];
    await overview.refresh();
    await pumpEventQueue();
    expect(executor.cancels, 1);
    expect(repository.finished, ['hongguo:a:1|cancel']);
  });

  test('an episode that cannot start is not retried in a loop', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 2, state: 'converting')]
      ..failingBegins.add('hongguo:a:2');
    final executor = _Executor();
    final (overview, _) = await start(repository, executor);
    await overview.refresh();
    await pumpEventQueue();

    expect(repository.begun, ['hongguo:a:2']);
    expect(repository.finished, isEmpty);
    expect(executor.runs, isEmpty);
  });

  test(
    'caches danmaku after conversion when enabled and ignores failures',
    () async {
      final repository = _ConvertingRepository()
        ..jobs = [downloadJob(show, 1, state: 'converting')]
        ..failDanmakuCache = true;
      final executor = _Executor();
      await start(repository, executor);

      executor.finish();
      await pumpEventQueue();
      expect(repository.finished, ['hongguo:a:1|done']);
      expect(repository.finishedDurations['hongguo:a:1'], 12000);
      expect(repository.cachedDanmaku, [('hongguo:a:1', 12000)]);
      expect(
        DiaryService.entries.last,
        allOf(contains('第 1 集弹幕缓存失败'), isNot(contains('剧甲'))),
      );
    },
  );

  test('skips danmaku cache when preference is disabled', () async {
    final repository = _ConvertingRepository()
      ..jobs = [downloadJob(show, 1, state: 'converting')];
    final executor = _Executor();
    final (overview, _) = await start(repository, executor);
    await overview.store.setDownloadPreferences(
      const DownloadPreferences(downloadDanmaku: false),
    );

    executor.finish();
    await pumpEventQueue();
    expect(repository.finished, ['hongguo:a:1|done']);
    expect(repository.cachedDanmaku, isEmpty);
  });
}
