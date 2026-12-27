import 'dart:async';

import 'package:duanju_app/drama_feed.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  final a = drama('a'), b = drama('b'), c = drama('c');

  DramaFeed feedOf(DramaFeed feed) {
    addTearDown(feed.dispose);
    return feed;
  }

  test('stale cache shows first, then the first page replaces it', () async {
    final first = Completer<CatalogPage>();
    final feed = feedOf(
      DramaFeed(
        cached: () async => CatalogPage([a], page: 7, hasMore: true),
        load: (page, force) => first.future,
      ),
    );
    final reload = feed.reload();
    await pumpEventQueue();
    expect(feed.items, [a]);
    expect(feed.loading, isTrue);

    first.complete(CatalogPage([b], hasMore: true));
    await reload;
    expect(feed.items, [b]);
    expect(feed.loading, isFalse);
  });

  test('fresh cache skips the network and continues its page', () async {
    final pages = <int>[];
    final feed = feedOf(
      DramaFeed(
        cached: () async =>
            CatalogPage([a], page: 7, hasMore: true, fresh: true),
        load: (page, force) async {
          pages.add(page);
          return CatalogPage([b], page: page);
        },
      ),
    );
    await feed.reload();
    expect(pages, isEmpty);
    await feed.loadMore();
    expect(pages, [8]);
    expect(feed.items, [a, b]);
    expect(feed.hasMore, isFalse);
  });

  test('forced reloads skip the cache', () async {
    final forced = <bool>[];
    final feed = feedOf(
      DramaFeed(
        cached: () async => CatalogPage([a], fresh: true),
        load: (page, force) async {
          forced.add(force);
          return CatalogPage([b]);
        },
      ),
    );
    await feed.reload(force: true);
    expect(forced, [true]);
    expect(feed.items, [b]);
  });

  test('pages merge without repeats and a warning retries its page', () async {
    final pages = <int>[];
    final feed = feedOf(
      DramaFeed(
        load: (page, force) async {
          pages.add(page);
          return page == 1
              ? CatalogPage([a, b], hasMore: true)
              : CatalogPage([b, c], page: 2, warning: '部分失败');
        },
      ),
    );
    await feed.reload();
    await feed.loadMore();
    expect(feed.items, [a, b, c]);
    expect(feed.error, '部分失败');
    expect(feed.hasMore, isTrue);
    expect(feed.canLoadMore, isFalse);

    await feed.loadMore();
    expect(pages, [1, 2, 2]);
  });

  test('cumulative feeds replace their items with each answer', () async {
    final feed = feedOf(
      DramaFeed(
        cumulative: true,
        load: (page, force) async =>
            CatalogPage(page == 1 ? [a] : [a, b], hasMore: page == 1),
      ),
    );
    await feed.reload();
    await feed.loadMore();
    expect(feed.items, [a, b]);
  });

  test('updates leave unchanged pages and previous snapshots intact', () async {
    final feed = feedOf(
      DramaFeed(
        load: (page, _) async => CatalogPage(
          page == 1
              ? [a, b]
              : page == 2
              ? [b, c, c]
              : [a, b, c],
          page: page,
          hasMore: true,
        ),
      ),
    );
    await feed.reload();
    final first = feed.items;
    await feed.loadMore();
    expect(first, [a, b]);
    final second = feed.items;
    expect(second, [a, b, c]);
    await feed.loadMore();
    expect(feed.items, same(second));
    var events = 0;
    feed.addListener(() => events++);
    feed.update(drama('unknown'));
    feed.update(drama('c'));
    expect(events, 0);
    expect(feed.items, same(second));
    feed.update(drama('c', title: '更新'));
    expect(events, 1);
    expect(feed.items.last.title, '更新');
    expect(second.last.title, 'c');
    expect(feed.items.first, same(a));
  });

  test('indexes reset on a cumulative page or forced refresh', () async {
    final feed = feedOf(
      DramaFeed(
        load: (page, force) async => CatalogPage(
          force
              ? [b]
              : page == 1
              ? [a, a]
              : [c, a],
          page: page,
          cumulative: page > 1,
          hasMore: true,
        ),
      ),
    );
    await feed.reload();
    feed.update(drama('a', title: '多条'));
    expect(feed.items.map((item) => item.title), ['多条', '多条']);
    await feed.loadMore();
    feed.update(drama('c', title: '首条'));
    expect(feed.items.first.title, '首条');
    await feed.reload(force: true);
    feed.update(drama('c', title: '过期'));
    expect(feed.items, [b]);
  });

  test('a stale cache failure never starts an obsolete request', () async {
    final cache = Completer<CatalogPage>();
    var requests = 0;
    final feed = DramaFeed(
      cached: () => cache.future,
      load: (_, _) async {
        requests++;
        return CatalogPage([a], hasMore: true);
      },
    );
    final pending = feed.reload();
    await feed.reload(force: true);
    cache.completeError(StateError('过期'));
    await pending;
    expect(requests, 1);
    feed.dispose();
    expect(feed.canLoadMore, isFalse);
    await feed.loadMore();
    await feed.reload(force: true);
    expect(requests, 1);
  });

  test('an older answer never overwrites a newer reload', () async {
    final answers = <Completer<CatalogPage>>[];
    final feed = feedOf(
      DramaFeed(
        load: (page, force) {
          answers.add(Completer());
          return answers.last.future;
        },
      ),
    );
    final older = feed.reload();
    final newer = feed.reload();
    answers[1].complete(CatalogPage([b]));
    await newer;
    answers[0].complete(CatalogPage([a]));
    await older;
    expect(feed.items, [b]);
  });

  test('a failure is shown until the next reload succeeds', () async {
    var fail = true;
    final feed = feedOf(
      DramaFeed(
        load: (page, force) async =>
            fail ? throw StateError('网络错误') : CatalogPage([a]),
      ),
    );
    await feed.reload();
    expect(feed.items, isEmpty);
    expect(feed.error, contains('网络错误'));

    fail = false;
    await feed.reload(force: true);
    expect(feed.error, isEmpty);
    expect(feed.items, [a]);
  });
}
