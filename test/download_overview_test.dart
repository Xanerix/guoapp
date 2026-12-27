import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

DownloadOverview _watch(FakeRepository repository, LocalStore store) {
  final overview = DownloadOverview(
    repository,
    store,
    interval: const Duration(hours: 1),
  );
  addTearDown(overview.dispose);
  return overview;
}

void main() {
  final first = drama('a', title: '剧甲');
  final second = drama('b', title: '剧乙');

  test(
    'groups refresh on metadata changes and retain unchanged results',
    () async {
      DownloadJob row({
        bool archived = false,
        int duration = 0,
        String title = '第1集',
      }) => DownloadJob(
        id: 'a',
        drama: first,
        episode: Episode({'title': title}, 1),
        state: 'completed',
        archived: archived,
        durationMs: duration,
      );
      final repository = FakeRepository()..jobs = [row()];
      final overview = _watch(repository, await openStore());
      await overview.refresh();
      final groups = overview.groups;
      repository.jobs = [row()];
      await overview.refresh();
      expect(overview.groups, same(groups));
      repository.jobs = [row(archived: true)];
      await overview.refresh();
      expect(overview.groups.single.episodes.single.archived, isTrue);
      repository.jobs = [row(archived: true, duration: 2000)];
      await overview.refresh();
      expect(overview.groups.single.episodes.single.durationMs, 2000);
      repository.jobs = [row(archived: true, duration: 2000, title: '序章')];
      await overview.refresh();
      expect(overview.groups.single.episodes.single.episode.title, '序章');
      expect(overview.counts, (pending: 0, downloaded: 1));
    },
  );

  test('current prioritizes downloading and excludes conversion', () async {
    final data = FakeRepository()
      ..jobs = [
        downloadJob(first, 1, state: 'converting'),
        downloadJob(first, 2, state: 'queued'),
        downloadJob(first, 3, state: 'downloading'),
        downloadJob(second, 1, state: 'removing'),
      ];
    final overview = _watch(data, await openStore());
    await overview.refresh();
    expect(overview.active, 3);
    expect(overview.current?.episode.number, 3);
    expect(overview.pending, hasLength(3));
    data.jobs = [data.jobs!.first];
    await overview.refresh();
    expect(overview.current, isNull);
    expect(overview.active, 1);
    expect(overview.polling, isTrue);
  });

  test('summarizes running and finished jobs', () async {
    final repository = FakeRepository()
      ..jobs = [
        downloadJob(first, 1, bytes: 300 << 20),
        downloadJob(first, 2, state: 'queued', progress: 0),
        downloadJob(second, 5, state: 'downloading', progress: .45),
      ];
    final overview = _watch(repository, await openStore());
    await pumpEventQueue();

    expect(overview.active, 2);
    expect(overview.current?.drama.id, second.id);
    expect(overview.current?.episode.number, 5);
    expect(overview.completed, 1);
    expect(overview.completedBytes, 300 << 20);
  });

  test('notifies only when the jobs change', () async {
    final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
    final overview = _watch(repository, await openStore());
    var changes = 0;
    overview.addListener(() => changes++);
    await pumpEventQueue();
    await overview.refresh();
    expect(changes, 1);

    repository.jobs = [downloadJob(first, 1, state: 'queued', progress: 0)];
    await overview.refresh();
    expect(changes, 2);
    expect(overview.active, 1);

    repository.jobs = [
      downloadJob(
        first,
        1,
        state: 'queued',
        progress: 0,
        revision: 1,
        danmakuCached: true,
        danmakuCount: 15,
      ),
    ];
    await overview.refresh();
    expect(changes, 3);
    expect(overview.jobs.single.danmakuCached, isTrue);
    expect(overview.jobs.single.danmakuCount, 15);
  });

  test('users without download permission are never polled', () async {
    final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
    final overview = _watch(repository, await openStore(viewerPreferences));
    await pumpEventQueue();

    expect(repository.downloadRequests, 0);
    expect(overview.completed, 0);
    expect(overview.polling, isFalse);
  });

  test(
    'stops polling when idle and resumes automatically on active changes',
    () async {
      final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
      final store = await openStore();
      final overview = DownloadOverview(
        repository,
        store,
        interval: const Duration(milliseconds: 25),
      );
      addTearDown(overview.dispose);
      await pumpEventQueue();

      expect(repository.downloadRequests, 1);
      expect(overview.polling, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, 1);

      repository.jobs = [
        downloadJob(first, 1),
        downloadJob(second, 2, state: 'downloading', progress: .2),
      ];
      repository.notifyDownloadsChanged();
      await pumpEventQueue();

      expect(overview.active, 1);
      expect(overview.polling, isTrue);
      final beforeTick = repository.downloadRequests;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, greaterThan(beforeTick));

      repository.jobs = [
        downloadJob(first, 1),
        downloadJob(second, 2, state: 'paused', progress: .5),
      ];
      repository.notifyDownloadsChanged();
      await pumpEventQueue();

      expect(overview.active, 0);
      expect(overview.polling, isFalse);
      final afterPause = repository.downloadRequests;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, afterPause);
    },
  );

  test(
    'watches foreground subscribers, pauses in background when idle, and refreshes on resume',
    () async {
      final repository = FakeRepository()..jobs = const [];
      final overview = DownloadOverview(
        repository,
        await openStore(),
        interval: const Duration(milliseconds: 25),
      );
      addTearDown(overview.dispose);
      await pumpEventQueue();

      expect(overview.polling, isFalse);
      final initialRequests = repository.downloadRequests;

      overview.watch();
      await pumpEventQueue();
      expect(overview.polling, isTrue);
      expect(repository.downloadRequests, greaterThan(initialRequests));

      overview.setForeground(false);
      expect(overview.polling, isFalse);
      final pausedRequests = repository.downloadRequests;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(repository.downloadRequests, pausedRequests);

      repository.jobs = [downloadJob(first, 1)];
      overview.setForeground(true);
      await pumpEventQueue();
      expect(overview.polling, isTrue);
      expect(overview.completed, 1);

      overview.unwatch();
      expect(overview.polling, isFalse);

      repository.jobs = [downloadJob(first, 1, state: 'downloading')];
      repository.notifyDownloadsChanged();
      await pumpEventQueue();
      expect(overview.polling, isTrue);

      overview.setForeground(false);
      expect(overview.polling, isTrue);
    },
  );

  test('unrelated store changes do not trigger download refreshes', () async {
    final repository = FakeRepository()..jobs = [downloadJob(first, 1)];
    final store = await openStore();
    final overview = _watch(repository, store);
    await pumpEventQueue();

    expect(repository.downloadRequests, 1);
    await store.setThemeMode('dark');
    await store.saveWatch(watching(first, position: 15), quiet: true);
    await pumpEventQueue();

    expect(repository.downloadRequests, 1);
    expect(overview.polling, isFalse);
  });
}
