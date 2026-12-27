import 'dart:math';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/danmaku_controller.dart';
import 'package:duanju_app/danmaku_models.dart';
import 'package:duanju_app/download_collections.dart';
import 'package:duanju_app/download_overview.dart';
import 'package:duanju_app/drama_feed.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/support/fakes.dart';
import '../test/support/source_fixture.dart';

class _Data extends FakeRepository {
  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async => DanmakuPage(
    episodeId: plan.danmakuId,
    startMs: startMs,
    nextMs: startMs + danmakuWindowMs,
    items: [
      for (var i = 0; i < 90; i++)
        DanmakuItem(
          id: '$startMs:$i',
          text: i % 10 == 0 ? '注意剧透！' : '第 $startMs 秒的评论 $i',
          timeMs: startMs + i * 300,
        ),
    ],
  );
}

Future<void> _measure(
  String label,
  Future<int> Function() action,
  int expected,
) async {
  final times = <int>[];
  for (var i = 0; i < 36; i++) {
    final clock = Stopwatch()..start();
    final result = await action();
    clock.stop();
    expect(result, expected);
    if (i >= 5) times.add(clock.elapsedMicroseconds);
  }
  times.sort();
  printOnFailure('$label $times');
  // ignore: avoid_print
  print('$label median_us=${times[15]} p95_us=${times[29]}');
}

void main() {
  installSourceFixture();
  test('feed pagination and metadata updates', () async {
    final items = [
      for (var i = 0; i < 5000; i++)
        Drama(id: 'demo:$i', source: 'demo', title: '故事 $i'),
    ];
    final pages = [
      for (var i = 0; i < items.length; i += 40)
        CatalogPage(
          items.sublist(max(0, i - 5), i + 40),
          page: i ~/ 40 + 1,
          hasMore: i + 40 < items.length,
        ),
    ];
    final feed = DramaFeed(load: (page, _) async => pages[page - 1]);
    addTearDown(feed.dispose);
    await _measure('feed_load_125_pages', () async {
      await feed.reload();
      while (feed.canLoadMore) {
        await feed.loadMore();
      }
      return feed.items.length;
    }, 5000);
    expect(feed.items, items);
    var revision = 0;
    await _measure('feed_100_updates', () async {
      revision++;
      for (var i = 0; i < 100; i++) {
        feed.update(
          Drama(id: 'demo:${i * 50}', source: 'demo', title: '新标题 $revision'),
        );
      }
      return feed.items.where((item) => item.title == '新标题 $revision').length;
    }, 100);
  });
  test('offline application workloads', () async {
    final data = _Data();
    final catalog = SourceCatalog(data, SourceSite.byId('hongguo'));
    final library = [
      for (var i = 0; i < 5000; i++)
        Drama(
          id: 'hongguo:$i',
          source: 'hongguo',
          title: '本地剧集 $i',
          category: '分类${i % 20}',
          tags: ['都市', '标签${i % 10}', '短剧'],
        ),
    ];
    catalog.remember(library);
    await _measure(
      'categories_5000',
      () async => catalog.categories.length,
      21,
    );
    await _measure('tag_page_5000', () async {
      final result = await catalog.searchTag('标签８', page: 2);
      return result.items.length;
    }, 500);
    final jobs = [
      for (var i = 0; i < 100; i++)
        for (var ep = 1; ep <= 50; ep++)
          downloadJob(library[i], ep, created: i * 50 + ep, bytes: 20 << 20),
    ]..shuffle(Random(42));
    data.jobs = jobs;
    final overview = DownloadOverview(data, await openStore());
    addTearDown(overview.dispose);
    await overview.refresh();
    await _measure('downloads_group_5000', () async {
      final items = downloadedDramas(jobs);
      return items.length + items.first.episodes.first.episode.number;
    }, 101);
    var progress = 0;
    await _measure('downloads_progress_5000', () async {
      data.jobs = [
        ...jobs,
        downloadJob(
          library[100],
          1,
          state: 'downloading',
          progress: ++progress / 100,
        ),
      ];
      await overview.refresh();
      return overview.completed + overview.active;
    }, 5001);
    final rows = [
      for (final job in jobs)
        {
          'id': job.id,
          'chapter': {'currentEpisode': job.episode.number},
          'drama': job.drama.toJson(),
          'state': job.state,
          'created': job.created,
          'bytes': job.bytes,
          'progress': job.progress,
        },
    ];
    final native = NativeRepository(
      nativeRequest: (_) async => {
        'ok': true,
        'data': {'jobs': rows, 'fingerprint': 'demo'},
      },
    );
    await _measure('downloads_decode_5000', () async {
      final decoded = await native.downloads();
      return decoded.length;
    }, 5000);
    final seasons = [
      for (var i = 1; i <= 100; i++)
        DramaSeason(number: i, drama: drama('series-$i')),
    ];
    await _measure('follow_seasons_100', () async {
      return const FollowState()
          .observeSeasons(
            anchorId: seasons.first.drama.id,
            seasons: seasons,
            favoriteIds: const {},
            watchedIds: const {},
          )
          .seriesSeasons
          .length;
    }, 99);
    final comments = DanmakuController(data)
      ..setPlan(
        const PlaybackPlan(url: 'local', session: 'bench', danmakuId: 'bench'),
      )
      ..setBlockedWords([for (var i = 0; i < 499; i++) '屏蔽词$i', '剧透']);
    addTearDown(comments.dispose);
    var start = 0;
    Future<int> load() async {
      comments.update(
        position: Duration(milliseconds: start),
        duration: const Duration(hours: 1),
        speed: 1,
        playing: true,
        buffering: false,
        foreground: true,
        available: true,
      );
      start += danmakuWindowMs;
      while (comments.loading) {
        await Future<void>.value();
      }
      return comments.itemCount * 1000 + comments.blockedCount;
    }

    for (var i = 0; i < 5; i++) {
      await load();
    }
    await _measure('danmaku_page_500_rules', load, 486054);
  });
}
