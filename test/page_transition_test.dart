import 'package:duanju_app/models.dart';
import 'package:duanju_app/page_animation.dart';
import 'package:duanju_app/ui/app.dart';
import 'package:duanju_app/ui/shell/page_transition.dart';
import 'package:duanju_app/ui/terms_page.dart';
import 'package:duanju_app/ui/widgets/drama_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

void main() {
  test(
    'slide is the default for new installs and unknown preferences',
    () async {
      expect((await openStore()).pageAnimation, PageAnimation.fadeSlide);
      final store = await openStore({'pageAnimation': 'unknown'});
      expect(store.pageAnimation, PageAnimation.fadeSlide);
      await store.setPageAnimation(PageAnimation.nonlinear);
      expect(store.preferences.getString('pageAnimation'), 'nonlinear');
      expect(store.pageAnimation, PageAnimation.nonlinear);
    },
  );

  testWidgets('interrupted slides reverse from their current positions', (
    tester,
  ) async {
    Future<void> show(
      int index, [
      PageAnimation mode = PageAnimation.nonlinear,
    ]) => tester.pumpWidget(
      MaterialApp(
        home: AnimatedPageStack(
          index: index,
          animation: mode,
          children: [
            for (int i = 0; i < 3; i++) SizedBox.expand(key: ValueKey(i)),
          ],
        ),
      ),
    );
    double left(int index) => tester.getTopLeft(find.byKey(ValueKey(index))).dx;
    await show(0);
    await show(2);
    await tester.pump(const Duration(milliseconds: 120));
    final x = left(0);
    expect(x, inExclusiveRange(-800, 0));
    expect(left(2) - x, closeTo(800, .01));
    expect(find.byKey(const ValueKey(1)), findsNothing);
    await show(0);
    expect(left(0), closeTo(x, .01));
    await tester.pump(const Duration(milliseconds: 100));
    expect(left(0), greaterThan(x));
    await show(1, PageAnimation.none);
    expect(left(1), 0);
    expect(find.byKey(const ValueKey(0)), findsNothing);
    await show(2, PageAnimation.fadeSlide);
    expect(left(2), 24);
    await tester.pumpAndSettle();
    expect(left(2), 0);
    await show(1, PageAnimation.fade);
    expect(left(1), 0);
    final fade = find.descendant(
      of: find.byType(AnimatedPageStack),
      matching: find.byType(Opacity),
    );
    expect(tester.widget<Opacity>(fade).opacity, 0);
    await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(fade).opacity, 1);
  });

  testWidgets(
    'rail icons stay fixed while labels fade and the content slides in either direction',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      tester.view.physicalSize = const Size(1400, 925);
      tester.view.devicePixelRatio = 1.25;
      addTearDown(tester.view.reset);
      SourceSite.install([]);
      addTearDown(installSourceFixture);
      final store = await openStore();
      await store.setAcceptedTerms(termsVersion);
      await tester.pumpWidget(
        DuanjuApp(repository: FakeRepository(), store: store),
      );
      await tester.pumpAndSettle();

      final toggle = find.byKey(const ValueKey('nav-rail-toggle'));
      final bar = find.byKey(const ValueKey('side-bar'));
      final body = find.byKey(const ValueKey('wide-content'));
      final tabs = [
        for (final name in ['explore', 'follow', 'history', 'mine'])
          find.byKey(ValueKey('nav-$name')),
      ];
      final icons = [
        for (final tab in [toggle, ...tabs])
          find.descendant(of: tab, matching: find.byType(Icon)).first,
      ];
      final centers = icons.map(tester.getCenter).toList();
      final tile = tester.element(tabs.first);
      final label = find.descendant(of: tabs.first, matching: find.text('发现'));
      final heading = find.descendant(of: body, matching: find.text('发现'));
      final page = tester.element(heading);
      double left() => tester.getTopLeft(body).dx;
      void checkFrame() {
        for (final (i, icon) in icons.indexed) {
          expect(tester.getCenter(icon), centers[i]);
          expect(centers[i].dx, 40);
        }
        expect(tester.element(tabs.first), same(tile));
        expect(tester.element(heading), same(page));
        expect(tester.getTopLeft(heading).dx, closeTo(left() + 32, .01));
        expect(tester.getTopRight(bar).dx, closeTo(left(), .01));
        expect(tester.getTopRight(body).dx, closeTo(1120, .01));
      }

      Future<void> toggleRail() async {
        final before = left();
        await tester.tap(toggle);
        await tester.pump();
        expect(left(), closeTo(before, .01));
      }

      Future<void> slide({required bool opening, int frames = 15}) async {
        for (int i = 0; i < frames; i++) {
          final before = left();
          await tester.pump(const Duration(milliseconds: 20));
          checkFrame();
          expect(
            left(),
            opening ? greaterThanOrEqualTo(before) : lessThanOrEqualTo(before),
          );
        }
      }

      expect(left(), 232);
      await toggleRail();
      await slide(opening: false, frames: 8);
      expect(left(), inExclusiveRange(80, 232));
      final fade = find.descendant(
        of: tabs.first,
        matching: find.byType(Opacity),
      );
      expect(tester.widget<Opacity>(fade).opacity, inExclusiveRange(0, 1));
      await toggleRail();
      await slide(opening: true);
      expect(left(), 232);
      await toggleRail();
      await slide(opening: false);
      expect(label, findsNothing);
      expect(left(), 80);
      await toggleRail();
      await slide(opening: true);
      expect(label, findsOneWidget);
      expect(left(), 232);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'rail slides use only endpoint layouts across single and split grid widths',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      tester.view.physicalSize = const Size(992, 730);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      installSourceFixture();
      final store = await openStore();
      await store.setAcceptedTerms(termsVersion);
      for (int i = 0; i < 8; i++) {
        await store.saveWatch(watching(drama('grid-$i')));
      }
      await tester.pumpWidget(
        DuanjuApp(repository: FakeRepository(), store: store),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-mine')));
      await tester.pumpAndSettle();

      final toggle = find.byKey(const ValueKey('nav-rail-toggle'));
      final page = find.byKey(const ValueKey('wide-layout'));
      final viewport = find.byKey(const ValueKey('wide-content'));
      final frame = find.byKey(const ValueKey('rail-previous-frame'));
      final recent = find.text('最近观看');
      final original = tester.element(page);
      final singleTop = tester.getTopLeft(recent).dy;
      expect(tester.getSize(page).width, 760);
      expect(find.byType(ProgressPoster), findsWidgets);

      for (final target in [912.0, 760.0]) {
        await tester.tap(toggle);
        await tester.pump();
        final previous = tester.widget<RawImage>(frame).image!;
        final top = tester.getTopLeft(recent).dy;
        expect(top, target == 912 ? lessThan(singleTop) : equals(singleTop));
        for (int i = 0; i < 14; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          expect(tester.getSize(page).width, target);
          expect(tester.getSize(viewport).width, inExclusiveRange(760, 912));
          expect(tester.getTopLeft(recent).dy, top);
          expect(tester.element(page), same(original));
          expect(tester.widget<RawImage>(frame).image, same(previous));
        }
        await tester.pumpAndSettle();
        expect(tester.getSize(viewport).width, target);
        expect(frame, findsNothing);
        expect(previous.debugDisposed, isTrue);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'rail stretches, retains a nested page and respects disabled motion',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      tester.view.physicalSize = const Size(1120, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SourceSite.install([]);
      addTearDown(installSourceFixture);
      final store = await openStore();
      await store.setAcceptedTerms(termsVersion);
      await tester.pumpWidget(
        DuanjuApp(repository: FakeRepository(), store: store),
      );
      await tester.pumpAndSettle();
      final indicator = find.byKey(const ValueKey('nav-rail-indicator'));
      final rail = find.byKey(const ValueKey('side-bar'));
      final mine = find.byKey(const ValueKey('nav-mine'));
      final home = find.byKey(const ValueKey('nav-explore'));
      expect(tester.getSize(rail).width, 232);
      expect(tester.getSize(indicator).height, 20);
      await tester.tap(mine);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(tester.getSize(indicator).height, greaterThan(60));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置').first);
      await tester.pumpAndSettle();
      final appearance = find.byKey(const ValueKey('settings-appearance'));
      final original = tester.element(appearance);
      await tester.tap(home);
      await tester.pumpAndSettle();
      await tester.tap(mine);
      await tester.pumpAndSettle();
      expect(tester.element(appearance), same(original));
      await store.setPageAnimation(PageAnimation.none);
      await tester.pumpAndSettle();
      await tester.tap(home);
      await tester.pump();
      expect(
        tester.getCenter(indicator).dy,
        closeTo(tester.getCenter(home).dy, .01),
      );
      expect(appearance, findsNothing);
      await tester.tap(find.byKey(const ValueKey('nav-rail-toggle')));
      await tester.pump();
      expect(tester.getSize(rail).width, 80);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    },
  );
}
