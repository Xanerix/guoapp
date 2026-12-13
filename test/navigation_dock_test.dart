import 'dart:ui' as ui;

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app.dart';
import 'package:duanju_app/ui/terms_page.dart';
import 'package:duanju_app/ui/shell/dock_glass.dart';
import 'package:duanju_app/ui/shell/navigation_dock.dart';
import 'package:duanju_app/ui/theme/app_theme.dart';
import 'package:duanju_app/ui/widgets/notice_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

void main() {
  final dock = find.byKey(const ValueKey('navigation-dock'));
  Rect lensRect(WidgetTester tester) =>
      tester.widget<DockGlass>(dock).lens.shift(tester.getTopLeft(dock));
  final selections = <int>[];

  Future<void> pump(
    WidgetTester tester, {
    int count = 3,
    bool reduced = false,
    bool highContrast = false,
    Widget? background,
  }) async {
    selections.clear();
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    int index = 0;
    final page = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          extendBody: true,
          body: DockBackground(
            key: page,
            child:
                background ??
                const ColoredBox(color: Colors.blue, child: SizedBox.expand()),
          ),
          bottomNavigationBar: MediaQuery(
            data: MediaQueryData(
              disableAnimations: reduced,
              highContrast: highContrast,
            ),
            child: StatefulBuilder(
              builder: (context, setState) => NavigationDock(
                backgroundKey: page,
                destinations: [
                  for (int i = 0; i < count; i++)
                    NavigationDestination(
                      icon: const Icon(Icons.movie),
                      label: 'Tab $i',
                    ),
                ],
                selectedIndex: index,
                onSelected: (next) {
                  selections.add(next);
                  setState(() => index = next);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'glass lighting loads and high contrast disables the shared filter',
    (tester) async {
      await tester.runAsync(() async {
        final program = await ui.FragmentProgram.fromAsset(
          'shaders/dock_glass.frag',
        );
        program.fragmentShader().dispose();
      });
      BackdropFilter filterOf(Finder pane) => tester.widget(
        find.descendant(of: pane, matching: find.byType(BackdropFilter)),
      );
      await pump(tester);
      expect(filterOf(dock).enabled, isFalse);
      final hold = await tester.startGesture(
        tester.getCenter(find.text('Tab 0')),
      );
      await tester.pumpAndSettle();
      expect(filterOf(dock).enabled, isTrue);
      await hold.cancel();
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsOneWidget);
      await pump(tester, highContrast: true);
      final highContrast = await tester.startGesture(
        tester.getCenter(find.text('Tab 0')),
      );
      await tester.pumpAndSettle();
      expect(filterOf(dock).enabled, isFalse);
      await highContrast.cancel();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tab 1'));
      await tester.pumpAndSettle();
      expect(selections, [1]);
    },
  );

  testWidgets('the lens stays inside both ends and reuses one blurred sample', (
    tester,
  ) async {
    await pump(
      tester,
      count: 4,
      background: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < 78; i++)
            SizedBox(
              width: 5,
              child: ColoredBox(color: i.isEven ? Colors.white : Colors.black),
            ),
        ],
      ),
    );
    final bar = tester.getRect(dock);
    final last = tester.getCenter(find.text('Tab 3'));
    final press = await tester.startGesture(last);
    await tester.pumpAndSettle();
    final held = tester.widget<DockGlass>(dock);
    expect(held.backdrop, isNotNull);
    expect(held.backdrop!.width, (bar.width + 2 * DockGlass.bleed).ceil());
    expect(held.backdrop!.height, (bar.height + 2 * DockGlass.bleed).ceil());
    final sample = held.backdrop!;
    final pixels = await tester.runAsync(() => sample.toByteData());
    for (int x = 20; x < sample.width - 20; x++) {
      final red = pixels!.getUint8(
        4 * (sample.width * (sample.height ~/ 2) + x),
      );
      expect(red, inInclusiveRange(100, 155));
    }
    expect(lensRect(tester).right, lessThan(bar.right));
    expect(lensRect(tester).center.dx, closeTo(last.dx, .1));
    await press.moveTo(tester.getCenter(find.text('Tab 0')));
    await tester.pumpAndSettle();
    expect(lensRect(tester).left, greaterThan(bar.left));
    expect(tester.widget<DockGlass>(dock).backdrop, same(held.backdrop));
    expect(find.byType(BackdropFilter), findsOneWidget);
    await press.cancel();
    await tester.pumpAndSettle();
    expect(tester.widget<DockGlass>(dock).backdrop, isNull);
    expect(held.backdrop!.debugDisposed, isTrue);
    expect(selections, isEmpty);
  });

  testWidgets('a held lens rises, tracks a drag and commits only on release', (
    tester,
  ) async {
    await pump(tester);
    final resting = lensRect(tester);
    final bar = tester.getRect(dock);
    expect(bar.width, 338);
    expect(bar.bottom, 790);
    final gesture = await tester.startGesture(resting.center);
    await tester.pumpAndSettle();
    expect(lensRect(tester).top, inExclusiveRange(bar.top, resting.top));
    await gesture.moveTo(bar.center);
    await tester.pumpAndSettle();
    expect(lensRect(tester).center.dx, closeTo(bar.center.dx, .1));
    expect(selections, isEmpty);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selections, [1]);
    expect(lensRect(tester).size.width, closeTo(resting.width, .001));
    expect(lensRect(tester).size.height, resting.height);
  });

  testWidgets('a quick tap starts settling immediately on release', (
    tester,
  ) async {
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Tab 1')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final pressed = lensRect(tester).height;
    expect(pressed, greaterThan(56));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(lensRect(tester).height, lessThan(pressed));
    await tester.pumpAndSettle();
    expect(lensRect(tester).height, 56);
    expect(selections, [1]);
  });

  testWidgets('cancel restores the selection and the next tap still works', (
    tester,
  ) async {
    await pump(tester, count: 4);
    final resting = lensRect(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Tab 3')),
    );
    await tester.pumpAndSettle();
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(selections, isEmpty);
    expect(lensRect(tester), resting);
    await tester.tap(find.text('Tab 2'));
    await tester.pumpAndSettle();
    expect(selections, [2]);
  });

  testWidgets('reduced motion keeps the resting height on hold', (
    tester,
  ) async {
    await pump(tester, count: 2, reduced: true);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Tab 1')),
    );
    await tester.pumpAndSettle();
    expect(lensRect(tester).size.height, 56);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selections, [1]);
  });

  testWidgets('dock shadow fades from the edge and notices stay above it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final page = GlobalKey();
    final messenger = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: messenger,
        theme: AppTheme.build(
          Colors.indigo,
          Brightness.light,
          television: false,
        ),
        home: RepaintBoundary(
          key: page,
          child: Scaffold(
            extendBody: true,
            body: const SizedBox.expand(),
            bottomNavigationBar: NavigationDock(
              destinations: const [
                NavigationDestination(icon: Icon(Icons.explore), label: '发现'),
                NavigationDestination(icon: Icon(Icons.person), label: '我的'),
              ],
              selectedIndex: 0,
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    );
    final bar = tester.getRect(dock);
    messenger.currentState!.showSnackBar(
      noticeBar('鬼片 已卸载', kind: NoticeKind.success),
    );
    await tester.pumpAndSettle();
    final icon = find.byIcon(Icons.check_circle_rounded);
    final bubble = tester.getRect(
      find.ancestor(of: icon, matching: find.byType(Container)).first,
    );
    expect(bubble.center.dx, closeTo(bar.center.dx, .5));
    expect(bubble.width, lessThan(bar.width));
    expect(bubble.bottom, lessThan(bar.top));
    expect(tester.getRect(dock), bar);

    final boundary =
        page.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final pixels = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!;
    });
    int red(int offset) => pixels!.getUint8(
      4 * ((bar.bottom.toInt() + offset) * 390 + bar.center.dx.toInt()),
    );
    expect(red(1), lessThan(red(6)));
    expect(red(6), lessThanOrEqualTo(red(9)));
    messenger.currentState!.removeCurrentSnackBar();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'portrait Windows shows a dock and returns to a sidebar on resize',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      tester.view.physicalSize = const Size(720, 1280);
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
      expect(dock, findsOneWidget);
      expect(find.byKey(const ValueKey('manage-sources')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('nav-mine')));
      await tester.pumpAndSettle();
      expect(find.text('最近观看'), findsOneWidget);
      tester.view.physicalSize = const Size(1100, 740);
      await tester.pumpAndSettle();
      expect(dock, findsNothing);
      expect(find.byKey(const ValueKey('side-bar')), findsOneWidget);
      expect(find.text('最近观看'), findsOneWidget);
      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpAndSettle();
      expect(dock, findsOneWidget);
      expect(
        tester.getBottomLeft(find.text('设置')).dy,
        lessThan(tester.getTopLeft(dock).dy),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    },
  );
}
