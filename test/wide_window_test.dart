import 'dart:async';

import 'package:duanju_app/app_device.dart';
import 'package:duanju_app/picture_in_picture.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/ui/player/window_fullscreen.dart';
import 'package:duanju_app/wide_window.dart';
import 'package:duanju_app/window_frame.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

const _outer = Size(1296, 840);
const _client = Size(1280, 800);

class _Window extends Fake implements WindowManager {
  Size outer = _outer;
  bool maximized = false;
  bool fullscreen = false;
  bool mini = false;
  double dpr = 1;
  final writes = <(String, Size)>[];
  Future<void> Function()? resizing;
  late final wide = WideWindow(this, inMiniWindow: () => mini);

  Future<void> fit(double ratio, {Size client = _client, Size? display}) =>
      wide.sync(
        aspectRatio: ratio,
        clientSize: client,
        devicePixelRatio: dpr,
        displaySize: display,
      );

  @override
  Future<bool> isMaximized() async => maximized;
  @override
  Future<bool> isFullScreen() async => fullscreen;
  @override
  Future<Size> getSize() async => outer;
  @override
  double getDevicePixelRatio() => dpr;

  @override
  Future<void> setMinimumSize(Size size) async => writes.add(('minimum', size));

  @override
  Future<void> setSize(Size size, {bool animate = false}) async {
    writes.add(('size', size));
    await resizing?.call();
    outer = defaultTargetPlatform == TargetPlatform.windows
        ? Size(
            (size.width * dpr).truncate() / dpr,
            (size.height * dpr).truncate() / dpr,
          )
        : size;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('only explicit ratio overrides replace the video aspect', () {
    const aspects = {
      VideoFit.auto: 2.39,
      VideoFit.stretch: 2.39,
      VideoFit.crop: 2.39,
      VideoFit.fitWidth: 2.39,
      VideoFit.fitHeight: 2.39,
      VideoFit.original: 2.39,
      VideoFit.ratio4x3: 4 / 3,
      VideoFit.ratio16x9: 16 / 9,
    };
    expect(aspects.keys, unorderedEquals(VideoFit.values));
    for (final entry in aspects.entries) {
      expect(wideTargetAspect(2.39, entry.key), entry.value);
    }
  });

  test('portrait fit preserves the client height and explicit orientation', () {
    expect(wideTargetAspect(9 / 16, VideoFit.ratio4x3), 3 / 4);
    expect(wideTargetAspect(3 / 4, VideoFit.ratio16x9), 9 / 16);
    Size? fit(double ratio, {Size? display}) => computePortraitWindowSize(
      outerSize: _outer,
      clientSize: _client,
      aspectRatio: ratio,
      displaySize: display,
    );
    expect(fit(9 / 16), const Size(466, 840));
    expect(fit(3 / 4), const Size(616, 840));
    expect(fit(9 / 16, display: const Size(1366, 768)), const Size(398.5, 720));
    expect(fit(9 / 21, display: const Size(1280, 720)), const Size(380, 672));
    for (final ratio in [0.0, 1.0, 16 / 9, double.nan, double.infinity]) {
      expect(fit(ratio), isNull);
    }
  });

  group('computeWideWindowSize', () {
    Size? fit(
      double aspect, {
      Size outer = _outer,
      Size client = _client,
      Size? display,
    }) => computeWideWindowSize(
      outerSize: outer,
      clientSize: client,
      aspectRatio: aspect,
      displaySize: display,
    );

    test(
      'keeps width and fits the client, excluding borders and title bar',
      () {
        for (final aspect in [16 / 9, 2.39]) {
          final target = fit(aspect)!;
          expect(target.width, _outer.width);
          expect(
            (target.width - 16) / (target.height - 40),
            closeTo(aspect, 1e-10),
          );
        }
        expect(fit(16 / 9, outer: _client), const Size(1280, 720));
      },
    );

    test(
      'square video stays in the landscape layout, even on a short screen',
      () {
        for (final display in [null, const Size(1920, 900)]) {
          final target = fit(1, display: display)!;
          expect(target.width - 16 - (target.height - 40), 1);
        }
      },
    );

    test(
      'reduces both dimensions to fit within the available display height',
      () {
        final target = fit(4 / 3, display: const Size(1440, 800))!;
        expect(target.height, 752);
        expect(target.width, lessThan(_outer.width));
        expect(
          (target.width - 16) / (target.height - 40),
          closeTo(4 / 3, 1e-10),
        );
        expect(fit(4 / 3, display: Size.zero), fit(4 / 3));
      },
    );

    test('skips differences below one logical pixel but not one pixel', () {
      expect(fit(16 / 9, client: const Size(1280, 720.75)), isNull);
      expect(fit(16 / 9, client: const Size(1280, 721)), const Size(1296, 839));
    });

    test('rejects portrait, non-finite ratios and invalid dimensions', () {
      for (final aspect in [9 / 16, 0.0, double.nan, double.infinity]) {
        expect(fit(aspect), isNull);
      }
      for (final size in [
        Size.zero,
        const Size(-1, 500),
        const Size(double.infinity, 500),
      ]) {
        expect(fit(2, client: size), isNull);
        expect(fit(2, outer: size), isNull);
      }
    });
  });

  group('WideWindow', () {
    test(
      'refits changing episodes without replacing the original size',
      () async {
        final w = _Window();
        await w.fit(16 / 9);
        expect(w.wide.active, isTrue);
        await w.fit(4 / 3, client: const Size(1280, 720));
        await w.fit(4 / 3, client: const Size(1280, 960));
        expect(w.wide.active, isTrue);
        await w.wide.restore();
        await w.wide.restore();
        expect(w.writes, [
          ('size', const Size(1296, 760)),
          ('size', const Size(1296, 1000)),
          ('size', _outer),
        ]);
        expect(w.wide.active, isFalse);
      },
    );

    test(
      'already fitting, maximized, fullscreen and mini windows stay untouched',
      () async {
        final w = _Window();
        await w.fit(16 / 9, client: const Size(1280, 720));
        w.maximized = true;
        await w.fit(2);
        w.maximized = false;
        w.fullscreen = true;
        await w.fit(2);
        w.fullscreen = false;
        w.mini = true;
        await w.fit(2);
        w.mini = false;
        await w.wide.restore();
        expect(w.wide.active, isFalse);
        expect(w.writes, isEmpty);
      },
    );

    for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
      test(
        '$platform relaxes the minimum before resizing and resets it after restore',
        () async {
          debugDefaultTargetPlatformOverride = platform;
          final w = _Window();
          await w.fit(2.39);
          await w.wide.restore();
          expect(w.writes, [
            ('minimum', const Size(960, 576)),
            ('size', const Size(1296, 576)),
            ('size', _outer),
            ('minimum', desktopMinimumSize),
          ]);
          w.writes.clear();
          await w.fit(4 / 3, display: const Size(1366, 720));
          expect(w.writes, [
            ('minimum', const Size(859, 640)),
            ('size', const Size(859, 672)),
          ]);
          await w.wide.restore();
        },
      );
    }

    test(
      'fullscreen and mini pause refitting without consuming the restore size',
      () async {
        final w = _Window();
        await w.fit(16 / 9);
        w.fullscreen = true;
        await w.fit(2);
        w.fullscreen = false;
        w.mini = true;
        await w.fit(2);
        expect(w.writes, hasLength(1));
        expect(w.wide.active, isTrue);
        w.mini = false;
        await w.fit(2, client: const Size(1280, 720));
        await w.wide.restore();
        expect(w.writes, [
          ('size', const Size(1296, 760)),
          ('size', const Size(1296, 680)),
          ('size', _outer),
        ]);
      },
    );

    for (final mode in ['maximized', 'fullscreen', 'mini']) {
      test(
        'leaving wide while $mode skips resize and preserves mini minimum',
        () async {
          final w = _Window();
          await w.fit(2.39);
          w.writes.clear();
          w.maximized = mode == 'maximized';
          w.fullscreen = mode == 'fullscreen';
          w.mini = mode == 'mini';
          await w.fit(16 / 9);
          expect(w.wide.active, isTrue);
          await w.wide.restore();
          expect(
            w.writes,
            mode == 'mini' ? isEmpty : [('minimum', desktopMinimumSize)],
          );
          expect(w.wide.active, isFalse);
        },
      );
    }

    test(
      'Windows aligns entry and restoration for native pixel truncation',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        const original = Size(1000, 800.8);
        final w = _Window()
          ..outer = original
          ..dpr = 1.25;
        await w.fit(16 / 9, client: const Size(984, 760.8));
        expect(w.outer * w.dpr, const Size(1250, 742));
        expect(w.writes.last.$2.height * w.dpr, closeTo(742.25, 1e-9));
        await w.wide.restore();
        expect(w.outer, original);
        expect(w.writes[2].$2.height * w.dpr, closeTo(1001.25, 1e-9));
        expect(w.writes.map((call) => call.$1), [
          'minimum',
          'size',
          'size',
          'minimum',
        ]);
        expect(w.writes.first.$2.width, desktopMinimumSize.width);
        expect(w.writes.last, ('minimum', desktopMinimumSize));
      },
    );

    test(
      'a queued fullscreen exit finishes before restoring the window',
      () async {
        final w = _Window();
        await w.fit(16 / 9);
        w.fullscreen = true;
        const channel = MethodChannel('window_manager');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final requested = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'isFullScreen') return w.fullscreen;
          if (call.method == 'setFullScreen') requested.complete();
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final exit = w.wide.transition(
          () => setWindowFullScreen(false, waitForTransition: true),
        );
        final restore = w.wide.restore();
        await requested.future;
        await Future<void>.delayed(Duration.zero);
        expect(w.wide.active, isTrue);
        w.fullscreen = false;
        for (final listener in windowManager.listeners) {
          listener.onWindowLeaveFullScreen();
        }
        await Future.wait([exit, restore]);
        expect(w.outer, _outer);
        expect(w.wide.active, isFalse);
      },
    );

    test(
      'rapid enter/leave are serialized and active survives the final native write',
      () async {
        final w = _Window();
        final entered = Completer<void>(), restored = Completer<void>();
        final enterGate = Completer<void>(), restoreGate = Completer<void>();
        w.resizing = () {
          if (!entered.isCompleted) {
            entered.complete();
            return enterGate.future;
          }
          restored.complete();
          return restoreGate.future;
        };
        final enter = w.fit(16 / 9);
        final leave = w.wide.restore();
        await entered.future;
        expect(w.wide.active, isTrue);
        expect(w.writes, hasLength(1));
        enterGate.complete();
        await restored.future;
        expect(w.wide.active, isTrue);
        expect(w.writes.last, ('size', _outer));
        restoreGate.complete();
        await Future.wait([enter, leave]);
        expect(w.wide.active, isFalse);
        expect(w.outer, _outer);
      },
    );
  });

  test(
    'WindowFrameKeeper never saves wide dimensions, even on close',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      const saved = '20,30,1296,840,0';
      SharedPreferences.setMockInitialValues({'mainWindow': saved});
      final prefs = await SharedPreferences.getInstance();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('window_manager');
      final closed = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'isMaximized':
          case 'isFullScreen':
            return false;
          case 'getBounds':
            return {
              'x': 20.0,
              'y': 30.0,
              'width': _outer.width,
              'height': _outer.height,
            };
          case 'close':
            closed.complete();
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var reads = 0;
      messenger.setMockMethodCallHandler(AppDevice.channel, (call) async {
        if (call.method != 'windowFrame') return null;
        reads++;
        return {'left': 20, 'top': 30, 'width': 1296, 'height': 760};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(AppDevice.channel, null),
      );
      final wide = WideWindow.instance;
      addTearDown(wide.restore);
      await wide.sync(
        aspectRatio: 16 / 9,
        clientSize: _client,
        devicePixelRatio: 1,
      );
      expect(wide.active, isTrue);
      final keeper = WindowFrameKeeper(prefs, true);
      addTearDown(keeper.dispose);
      keeper.onWindowResized();
      keeper.onWindowMaximize();
      keeper.onWindowClose();
      await closed.future;
      expect(prefs.getString('mainWindow'), saved);
      expect(reads, 0);
    },
  );
}
