import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/resume_strip.dart';
import 'package:duanju_app/ui/terms_page.dart';
import 'package:duanju_app/ui/widgets/drama_tile.dart';
import 'package:duanju_app/ui/widgets/label_fit.dart';
import 'package:duanju_app/window_frame.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

final _pngBytes = Uint8List.fromList(const <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0xF0,
  0x1F,
  0x00,
  0x05,
  0x00,
  0x01,
  0xFF,
  0x89,
  0x99,
  0x3D,
  0x1D,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

class _ResizeTestRepository extends FakeRepository {
  @override
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      true;

  @override
  CoverAsset? cachedCover(Drama drama) => CoverAsset.memory(_pngBytes);

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) async =>
      CoverAsset.memory(_pngBytes);
}

void main() {
  testWidgets(
    'WindowBreakpoints only notifies dependents when their breakpoint crosses',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var formBuilds = 0;
      var roomyBuilds = 0;
      var wideSearchBuilds = 0;
      FormFactor? latestForm;
      bool? latestRoomy;
      bool? latestWideSearch;

      await tester.pumpWidget(
        AppScope(
          repository: _ResizeTestRepository(),
          child: MaterialApp(
            builder: (context, child) => WindowBreakpoints(child: child!),
            home: Column(
              children: [
                Builder(
                  builder: (context) {
                    formBuilds++;
                    latestForm = AppScope.formFactorOf(context);
                    return const SizedBox.shrink();
                  },
                ),
                Builder(
                  builder: (context) {
                    roomyBuilds++;
                    latestRoomy = AppScope.roomyOf(context);
                    return const SizedBox.shrink();
                  },
                ),
                Builder(
                  builder: (context) {
                    wideSearchBuilds++;
                    latestWideSearch = AppScope.wideSearchOf(context);
                    return const SizedBox.shrink();
                  },
                ),
              ],
            ),
          ),
        ),
      );
      expect((formBuilds, roomyBuilds, wideSearchBuilds), (1, 1, 1));
      expect(
        (latestForm, latestRoomy, latestWideSearch),
        (FormFactor.window, true, true),
      );

      for (final width in [1150.0, 1080.0, 960.0, 901.0]) {
        tester.view.physicalSize = Size(width, 760);
        await tester.pump();
      }
      expect((formBuilds, roomyBuilds, wideSearchBuilds), (1, 1, 1));

      tester.view.physicalSize = const Size(880, 760);
      await tester.pump();
      expect((formBuilds, roomyBuilds, wideSearchBuilds), (1, 1, 2));
      expect(latestWideSearch, isFalse);

      tester.view.physicalSize = const Size(760, 760);
      await tester.pump();
      expect((formBuilds, roomyBuilds, wideSearchBuilds), (1, 2, 2));
      expect(latestRoomy, isFalse);

      tester.view.physicalSize = const Size(520, 760);
      await tester.pump();
      expect((formBuilds, roomyBuilds, wideSearchBuilds), (2, 2, 2));
      expect(latestForm, FormFactor.phone);
    },
  );

  testWidgets(
    'resizing window keeps offstage tabs, grid tiles, and resume strip from rebuilding',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repository = _ResizeTestRepository()
        ..recommended = [
          for (var i = 0; i < 30; i++)
            drama('r$i', title: '测试短剧标题第$i部', category: '都市'),
        ];
      final store = await openStore();
      await store.setAcceptedTerms(termsVersion);
      await store.setHistoryTab(true);
      for (var i = 0; i < 20; i++) {
        final d = drama('f$i', title: '追剧短剧$i', category: '甜宠');
        await store.toggleFavorite(d);
        await store.saveWatch(watching(d, episode: 5), quiet: true);
      }

      await tester.pumpWidget(DuanjuApp(repository: repository, store: store));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      for (final name in ['follow', 'history', 'categories', 'explore']) {
        await tester.tap(find.byKey(ValueKey('nav-$name')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      await tester.pump();
      expect(find.byType(DramaTile), findsWidgets);
      expect(find.byType(DesktopResumeStrip), findsOneWidget);
      expect(find.byType(ProgressPoster, skipOffstage: false), findsWidgets);

      final firstTile = tester.element(find.byType(DramaTile).first);
      final mountedTiles = find
          .byType(DramaTile, skipOffstage: false)
          .evaluate()
          .toSet();
      var tileRebuilds = 0;
      var resumeBuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is ProgressPoster ||
            element.widget is DramaTile && !mountedTiles.add(element)) {
          tileRebuilds++;
        } else if (element.widget is DesktopResumeStrip) {
          resumeBuilds++;
        }
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previous);

      for (var width = 1272.0; width >= 1120.0; width -= 8.0) {
        tester.view.physicalSize = Size(width, 760);
        await tester.pump();
      }
      debugOnRebuildDirtyWidget = previous;

      expect(tester.element(find.byType(DramaTile).first), same(firstTile));
      expect(tileRebuilds, 0);
      expect(resumeBuilds, 0);

      // Switching back to a previously frozen tab immediately lays out to the new width.
      await tester.tap(find.byKey(const ValueKey('nav-follow')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getSize(find.byType(Scaffold).last).width, lessThan(1120));

      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets(
    'labelFits accurately evaluates varying widths with cached width',
    (tester) async {
      late bool narrow;
      late bool wide;
      await tester.pumpWidget(
        AppScope(
          repository: _ResizeTestRepository(),
          child: MaterialApp(
            home: Builder(
              builder: (context) {
                const text = '看到第 12 集 / 共 80 集';
                narrow = labelFits(context, text, 40);
                wide = labelFits(context, text, 300);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(narrow, isFalse);
      expect(wide, isTrue);
    },
  );

  testWidgets(
    'WindowFrameKeeper debounces bursts of move/resize and flushes on close',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      var frameQueries = 0;
      var currentLeft = 100;
      messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
        if (call.method == 'windowFrame') {
          frameQueries++;
          return <String, num>{
            'left': currentLeft,
            'top': 80,
            'width': 1280,
            'height': 800,
          };
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(AppDevice.channel, null),
      );

      final keeper = WindowFrameKeeper(preferences, false);
      addTearDown(keeper.dispose);

      // Simulate macOS dragging firing onWindowMoved every frame.
      for (var i = 0; i < 30; i++) {
        currentLeft = 100 + i * 4;
        keeper.onWindowMoved();
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(frameQueries, 0);

      // Once dragging settles past the debounce window, a single save runs.
      await tester.pump(const Duration(milliseconds: 250));
      expect(frameQueries, 1);
      expect(preferences.getString('mainWindow'), '216,80,1280,800');

      // Pending debounced move is flushed immediately on window close.
      currentLeft = 320;
      keeper.onWindowMoved();
      keeper.onWindowClose();
      await tester.pump();
      expect(frameQueries, 2);
      expect(preferences.getString('mainWindow'), '320,80,1280,800');

      // After flushing on close, the cancelled debounce timer does not fire again.
      await tester.pump(const Duration(milliseconds: 250));
      expect(frameQueries, 2);
    },
  );
}
