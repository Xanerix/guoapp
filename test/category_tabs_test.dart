import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/widgets/category_tabs.dart';
import 'package:duanju_app/ui/widgets/choice_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _labels = ['全部', 'TV番剧', '剧场动画', '特摄剧场', '国漫'];

Widget _tabs({PageController? pager, bool reduced = false}) {
  var selected = 0;
  return AppScope(
    repository: FakeRepository(),
    formFactor: pager == null ? FormFactor.window : FormFactor.phone,
    child: MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Scaffold(
          body: StatefulBuilder(
            builder: (context, update) => Column(
              children: [
                CategoryTabs<int>(
                  startInset: pager == null ? 32 : 16,
                  options: [
                    for (final (i, label) in _labels.indexed)
                      ChoiceOption(i, label),
                  ],
                  selected: selected,
                  pager: pager,
                  onSelected: (i) => update(() => selected = i),
                  onShowAll: (_) {},
                ),
                if (pager != null)
                  Expanded(
                    child: PageView.builder(
                      controller: pager,
                      itemCount: _labels.length,
                      itemBuilder: (_, _) => const SizedBox.expand(),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

void _expectUnderline(WidgetTester tester, int index, {double progress = 0}) {
  final row = find
      .ancestor(
        of: find.text(_labels.first),
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.foregroundPainter != null,
        ),
      )
      .first;
  final painter = tester.widget<CustomPaint>(row).foregroundPainter!;
  final size = tester.getSize(row);
  final origin = tester.getTopLeft(row);
  Rect expected(int i) {
    final text = tester.getRect(find.text(_labels[i])).shift(-origin);
    return Rect.fromCenter(
      center: Offset(text.center.dx, size.height - 5.5),
      width: (text.width * .6).clamp(22.0, 40.0),
      height: 3,
    );
  }

  final rect = progress == 0
      ? expected(index)
      : Rect.lerp(expected(index), expected(index + 1), progress)!;
  expect(
    (Canvas canvas) => painter.paint(canvas, size),
    paints..rrect(
      rrect: RRect.fromRectAndRadius(rect, const Radius.circular(1.5)),
      color: Theme.of(tester.element(row)).colorScheme.primary,
    ),
  );
}

void main() {
  testWidgets('desktop click slides the underline without moving labels', (
    tester,
  ) async {
    await tester.pumpWidget(_tabs());
    final first = tester.getTopLeft(find.text(_labels.first));
    expect(first.dx, 32);
    _expectUnderline(tester, 0);
    await tester.tap(find.text(_labels[1]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 125));
    _expectUnderline(tester, 0, progress: Curves.easeInOutCubic.transform(.5));
    await tester.pumpAndSettle();
    _expectUnderline(tester, 1);
    expect(tester.getTopLeft(find.text(_labels.first)), first);
  });

  testWidgets(
    'phone underline tracks a partial swipe and bridges distant taps',
    (tester) async {
      final pager = PageController();
      addTearDown(pager.dispose);
      await tester.pumpWidget(_tabs(pager: pager));
      expect(tester.getTopLeft(find.text(_labels.first)).dx, 16);
      pager.jumpTo(pager.position.viewportDimension * .4);
      await tester.pump();
      _expectUnderline(tester, 0, progress: .4);
      pager.jumpToPage(0);
      await tester.pumpAndSettle();
      await tester.tap(find.text(_labels.last));
      await tester.pump();
      pager.jumpToPage(3);
      await tester.pump(const Duration(milliseconds: 80));
      _expectUnderline(
        tester,
        0,
        progress: 4 * Curves.easeInOutCubic.transform(.25),
      );
      pager.jumpToPage(4);
      await tester.pumpAndSettle();
      _expectUnderline(tester, 4);
    },
  );

  testWidgets('reduced motion reveals the last category on a narrow viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(290, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_tabs(reduced: true));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.grid_view_rounded), findsOneWidget);
    tester
        .widget<CategoryTabs<int>>(find.byType(CategoryTabs<int>))
        .onSelected(4);
    await tester.pump();
    await tester.pump();
    _expectUnderline(tester, 4);
    expect(
      tester.getTopRight(find.text(_labels.last)).dx,
      lessThan(tester.getTopLeft(find.byIcon(Icons.grid_view_rounded)).dx),
    );
  });
}
