import 'package:duanju_app/models.dart';
import 'package:duanju_app/page_animation.dart';
import 'package:duanju_app/ui/app.dart';
import 'package:duanju_app/ui/terms_page.dart';
import 'package:duanju_app/ui/widgets/source_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/source_fixture.dart';

Future<FakeRepository> _openPhone(
  WidgetTester tester, {
  bool manyCategories = false,
  bool disableMotion = false,
}) async {
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  installSourceFixture();
  final store = await openStore();
  await store.setAcceptedTerms(termsVersion);
  await store.setExploreBanner(false);
  if (disableMotion) await store.setPageAnimation(PageAnimation.none);
  final repo = FakeRepository()
    ..recommended = List.generate(48, (i) => drama('r$i', title: 'poster-$i'));
  if (manyCategories) {
    repo.categoryList = [
      CatalogCategory.all,
      for (var i = 1; i <= 20; i++) CatalogCategory('type-$i', '类型$i'),
    ];
  }
  await tester.pumpWidget(DuanjuApp(repository: repo, store: store));
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });
  return repo;
}

void main() {
  final poster = find.text('poster-4');
  final dock = find.byKey(const ValueKey('navigation-dock'));
  final header = find.byType(SourceBar);
  testWidgets(
    'category sheet animates the dock both ways without moving the feed',
    (tester) async {
      await _openPhone(tester, manyCategories: true);
      final original = tester.getRect(dock);
      final title = tester.getTopLeft(poster);
      final open = find.byTooltip('全部分类');
      await tester.tap(open);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      final leaving = tester.getRect(dock);
      expect(leaving.center.dy, inExclusiveRange(original.center.dy, 800));
      expect(leaving.width, lessThan(original.width));
      expect(tester.getTopLeft(poster), title);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(dock).dy, greaterThanOrEqualTo(800));
      expect(tester.getTopLeft(poster), title);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 185));
      expect(
        tester.getCenter(dock).dy,
        inExclusiveRange(original.center.dy, 800),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(dock), original);
      expect(tester.getTopLeft(poster), title);

      await tester.tap(open);
      await tester.pumpAndSettle();
      await tester.tap(find.text('类型12').hitTestable());
      await tester.pumpAndSettle();
      expect(tester.getRect(dock), original);
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  testWidgets('keyboard reversal and stacked routes preserve dock continuity', (
    tester,
  ) async {
    await _openPhone(tester);
    const safe = FakeViewPadding(bottom: 24);
    tester.view.viewPadding = safe;
    tester.view.padding = safe;
    await tester.pumpAndSettle();
    final initial = tester.getCenter(dock);
    tester.view.resetPadding();
    tester.view.viewInsets = const FakeViewPadding(bottom: 270);
    await tester.pump();
    expect(tester.getCenter(dock), initial);
    await tester.pump(const Duration(milliseconds: 75));
    final partial = tester.getCenter(dock);
    expect(partial.dy, greaterThan(initial.dy));
    tester.view.resetViewInsets();
    tester.view.padding = safe;
    await tester.pump();
    expect(tester.getCenter(dock).dy, closeTo(partial.dy, .01));
    await tester.pumpAndSettle();
    expect(tester.getCenter(dock), initial);

    await tester.tap(find.byTooltip('切换站源'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(dock).dy, greaterThanOrEqualTo(776));
    final root = Navigator.of(tester.element(header), rootNavigator: true);
    root.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    root.pop();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(dock).dy, greaterThanOrEqualTo(776));
    root.pop();
    await tester.pumpAndSettle();
    expect(tester.getCenter(dock), initial);
  });

  testWidgets('disabled motion restores the dock immediately', (tester) async {
    await _openPhone(tester, disableMotion: true);
    final initial = tester.getCenter(dock);
    await tester.tap(find.byTooltip('切换站源'));
    await tester.pump();
    await tester.pump();
    expect(tester.getTopLeft(dock).dy, greaterThanOrEqualTo(800));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pump();
    await tester.pump();
    expect(tester.getCenter(dock), initial);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'phone feed tracks the finger through pauses and slow reversals',
    (tester) async {
      await _openPhone(tester);
      final position = tester
          .state<ScrollableState>(
            find.ancestor(of: poster, matching: find.byType(Scrollable)).first,
          )
          .position;
      final viewport = position.viewportDimension;
      double y(Finder finder) => tester.getTopLeft(finder).dy;
      final initialPoster = y(poster);
      final initialDock = y(dock);
      final initialHeader = y(header);
      final drag = await tester.startGesture(const Offset(180, 514));
      var offset = 0.0;
      Future<void> move(double dy) async {
        if (dy != 0) await drag.moveBy(Offset(0, dy));
        await tester.pump(Duration(milliseconds: dy == 0 ? 320 : 16));
        offset = (offset - dy).clamp(0.0, double.infinity);
        expect(position.pixels, closeTo(offset, .01));
        expect(y(poster), closeTo(initialPoster - offset, .01));
        expect(position.viewportDimension, viewport);
      }

      await move(-24);
      await move(-14);
      await move(-14);
      expect(y(header), closeTo(initialHeader - 52, .01));
      final partialDock = y(dock);
      expect(partialDock, greaterThan(initialDock));
      await move(0);
      expect(y(dock), partialDock);
      await move(-84);
      final hiddenDock = y(dock);
      final hiddenHeader = y(header);
      expect(hiddenDock, greaterThan(partialDock));
      await move(12);
      expect(y(dock), lessThan(hiddenDock));
      expect(y(header), closeTo(hiddenHeader + 12, .01));
      await move(16);
      await move(0);
      expect(y(header), closeTo(hiddenHeader + 28, .01));
      await move(56);
      await move(80);
      expect(y(header), initialHeader);
      expect(y(dock), initialDock);
      await drag.up();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'settling the bars preserves the feed and allows refresh and paging',
    (tester) async {
      final repo = await _openPhone(tester);
      final initialHeader = tester.getTopLeft(header);
      final initialDock = tester.getTopLeft(dock);
      final initialPoster = tester.getTopLeft(poster);
      const origin = Offset(180, 350);
      await tester.dragFrom(origin, const Offset(0, -44));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(poster), initialPoster.translate(0, -44));
      expect(tester.getTopLeft(header), initialHeader);
      expect(tester.getTopLeft(dock), initialDock);

      await tester.dragFrom(origin, const Offset(0, 65));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(poster), initialPoster);
      final requests = repo.recommendRequests.length;
      await tester.dragFrom(origin, const Offset(0, 235));
      await tester.pumpAndSettle();
      expect(repo.recommendRequests.length, greaterThan(requests));
      expect(repo.recommendRequests.last.force, isTrue);

      await tester.dragFrom(origin, const Offset(0, -140));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(header).dy, lessThan(initialHeader.dy));
      await tester.dragFrom(const Offset(340, 350), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(header), initialHeader);
      expect(tester.getTopLeft(dock), initialDock);
      expect(
        tester.widget<PageView>(find.byType(PageView).first).controller!.page,
        1,
      );
    },
  );
}
