import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

Widget _wrapFollowPage(LocalStore store, FakeRepository repository) {
  final focus = FocusNode();
  addTearDown(focus.dispose);
  return AppScope(
    repository: repository,
    formFactor: FormFactor.phone,
    child: MaterialApp(
      home: FollowPage(
        store: store,
        entryFocus: focus,
        onExitUp: () {},
      ),
    ),
  );
}

void main() {
  setUpAll(installSourceFixture);

  testWidgets('groups multi-season series into one cover with 2-line corner badge', (
    tester,
  ) async {
    final store = await openStore();
    final repository = FakeRepository();
    final s1 = drama('s1', title: '九州志 第一季', episodes: 60);
    final s2 = drama('s2', title: '九州志 第二季', episodes: 50);
    final s3 = Drama(
      id: 'hongguo:s3',
      source: 'hongguo',
      title: '九州志 第三季',
      episodes: 0,
      onlineDate: '2099-01-01',
    );
    final solo = drama('solo', title: '普通单剧', episodes: 30);

    await store.toggleFavorite(s1);
    await store.toggleFavorite(solo);
    await store.toggleFavorite(s2);
    await store.observeFollowSeasons(
      s1.id,
      [
        DramaSeason(number: 1, drama: s1),
        DramaSeason(number: 2, drama: s2),
        DramaSeason(number: 3, drama: s3),
      ],
      baseline: true,
    );

    await tester.pumpWidget(_wrapFollowPage(store, repository));
    await tester.pumpAndSettle();

    // 同系列合并为 1 张封面（共 2 个卡片：系列 + 普通单剧），未观看时显示第1季与「未观看 / 共3季」
    expect(find.byKey(ValueKey('series:${s1.id}')), findsOneWidget);
    expect(find.byKey(ValueKey(solo.id)), findsOneWidget);
    expect(find.byKey(const ValueKey('poster-corner-badge')), findsOneWidget);
    expect(find.text('九州志 第一季'), findsOneWidget);
    expect(find.text('九州志 第二季'), findsNothing);
    expect(find.text('未观看'), findsOneWidget);
    expect(find.text('共3季'), findsOneWidget);

    // 观看第2季后，封面与右下角角标自动切换为「在看第2季 / 共3季」
    await store.saveWatch(
      WatchEntry(
        drama: s2,
        episode: 8,
        position: 20,
        duration: 100,
        updatedAt: DateTime(2026, 11, 20),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('九州志 第二季'), findsOneWidget);
    expect(find.text('在看第2季'), findsOneWidget);
    expect(find.text('共3季'), findsOneWidget);
  });

  testWidgets('batch unfollowing a grouped series removes all followed seasons', (
    tester,
  ) async {
    final store = await openStore();
    final repository = FakeRepository();
    final s1 = drama('s1', title: '长安录 第一季', episodes: 60);
    final s2 = drama('s2', title: '长安录 第二季', episodes: 50);

    await store.toggleFavorite(s1);
    await store.toggleFavorite(s2);
    await store.observeFollowSeasons(
      s1.id,
      [
        DramaSeason(number: 1, drama: s1),
        DramaSeason(number: 2, drama: s2),
      ],
      baseline: true,
    );

    await tester.pumpWidget(_wrapFollowPage(store, repository));
    await tester.pumpAndSettle();

    // 进入编辑模式 -> 选中系列卡片 -> 点击取消追剧
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('长安录 第一季'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消追剧'));
    await tester.pumpAndSettle();

    expect(find.text('取消追剧该系列（共 2 季）？'), findsOneWidget);
    expect(find.text('将取消所选系列中全部已追季，观看记录会保留。'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('取消追剧'),
      ),
    );
    await tester.pumpAndSettle();

    expect(store.favorites, isEmpty);
    expect(find.text('还没有追剧'), findsOneWidget);
  });

  testWidgets('opening a grouped series clears unread updates across all followed seasons', (
    tester,
  ) async {
    final store = await openStore();
    final repository = FakeRepository();
    final s1 = drama('s1', title: '山海经 第一季', episodes: 60);
    final s2 = drama('s2', title: '山海经 第二季', episodes: 50);
    repository.details[s1.id] = DramaDetail(s1, const []);
    repository.details[s2.id] = DramaDetail(s2, const []);
    repository.seasonLists[s1.id] = [
      DramaSeason(number: 1, drama: s1),
      DramaSeason(number: 2, drama: s2),
    ];

    await store.toggleFavorite(s1);
    await store.toggleFavorite(s2);
    await store.observeFollowSeasons(
      s1.id,
      repository.seasonLists[s1.id]!,
      baseline: true,
    );
    await store.refreshDramas([
      drama('s1', title: '山海经 第一季', episodes: 63),
      drama('s2', title: '山海经 第二季', episodes: 52),
    ]);

    await tester.pumpWidget(_wrapFollowPage(store, repository));
    await tester.pumpAndSettle();

    expect(find.textContaining('有更新'), findsOneWidget);
    expect(find.text('5 集更新'), findsOneWidget);

    await tester.tap(find.text('山海经 第一季'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(store.following(s1.id)?.hasUpdates, isFalse);
    expect(store.following(s2.id)?.hasUpdates, isFalse);
  });
}
