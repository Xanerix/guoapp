import 'dart:async';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/player/landscape_player_page.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/player_video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';

class _Repository extends FakeRepository {
  Completer<PlaybackPlan>? opening;

  @override
  bool get supportsDownloads => true;

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => opening == null ? plan : opening!.future;

  static const plan = PlaybackPlan(url: 'https://media.test/video.mp4');
}

class _Handle implements PlaybackHandle {
  _Handle(this.session);

  @override
  final PlaybackSession session;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #video ? null : super.noSuchMethod(invocation);
}

final _disposed = <PlaybackSession>{};

Future<void> _unmount(WidgetTester tester, PlaybackSession session) async {
  await tester.pumpWidget(const SizedBox.shrink());
  if (_disposed.add(session)) session.dispose();
  await tester.pump();
}

Future<({PlaybackSession session, FakePlayer player, LocalStore store})> _mount(
  WidgetTester tester, {
  _Repository? repository,
  bool autoHide = true,
  bool landscape = false,
  bool hideSystemBars = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = landscape
      ? const Size(880, 400)
      : const Size(400, 880);
  addTearDown(tester.view.reset);
  final store = (await tester.runAsync(() => openStore()))!;
  await tester.runAsync(
    () => store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(
        autoHideControls: autoHide,
        hideSystemBars: hideSystemBars,
        danmaku: false,
      ),
    ),
  );
  final source = repository ?? _Repository();
  final player = FakePlayer();
  final session = PlaybackSession(
    repository: source,
    store: store,
    detail: dramaDetail(drama('show'), count: 3),
    player: player,
    index: 0,
  );
  await tester.pumpWidget(
    AppScope(
      repository: source,
      formFactor: FormFactor.phone,
      child: MaterialApp(
        home: LandscapePlayerPage(
          store: store,
          handle: _Handle(session),
          followSensor: false,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  player.progress(
    const Duration(seconds: 1),
    duration: const Duration(minutes: 5),
  );
  await tester.pump();
  addTearDown(() async {
    await _unmount(tester, session);
  });
  return (session: session, player: player, store: store);
}

void main() {
  testWidgets('portrait idle hides episode details and expands the video', (
    tester,
  ) async {
    final playback = await _mount(tester);
    expect(playback.session.ready, isTrue);
    expect(find.text('简介'), findsOneWidget);
    expect(tester.getSize(find.byType(PlayerVideo)).height, 225);

    await tester.pump(const Duration(seconds: 4));
    expect(find.text('简介'), findsNothing);
    expect(tester.getSize(find.byType(PlayerVideo)).height, 880);
    expect(tester.takeException(), isNull);
    await _unmount(tester, playback.session);
  });

  testWidgets('slow opening starts a new idle period when playback is ready', (
    tester,
  ) async {
    final repository = _Repository()..opening = Completer<PlaybackPlan>();
    final playback = await _mount(tester, repository: repository);
    await tester.pump(const Duration(seconds: 4));
    expect(playback.session.loading, isTrue);
    expect(find.text('简介'), findsOneWidget);

    repository.opening!.complete(_Repository.plan);
    await tester.pump();
    await tester.pump();
    expect(playback.session.ready, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('简介'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('简介'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester, playback.session);
  });

  testWidgets('tapping an idle video restores controls and the episode tab', (
    tester,
  ) async {
    final playback = await _mount(tester);
    final videoElement = tester.element(find.byType(PlayerVideo));
    await tester.tap(find.text('简介'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('简介'), findsNothing);

    await tester.tapAt(const Offset(200, 440));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('简介'), findsOneWidget);
    expect(tester.getSize(find.byType(PlayerVideo)).height, 225);
    expect(tester.element(find.byType(PlayerVideo)), same(videoElement));
    expect(playback.session.paused, isFalse);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('简介'), findsNothing);
    await _unmount(tester, playback.session);
  });

  testWidgets('pause restores details and resume starts a new idle period', (
    tester,
  ) async {
    final playback = await _mount(tester);
    await tester.pump(const Duration(seconds: 4));
    playback.session.togglePlayback();
    await tester.pump();
    expect(playback.session.paused, isTrue);
    expect(find.text('简介'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('简介'), findsOneWidget);

    playback.session.togglePlayback();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('简介'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('简介'), findsNothing);
    await _unmount(tester, playback.session);
  });

  testWidgets('disabling auto hide keeps portrait details available', (
    tester,
  ) async {
    final playback = await _mount(tester, autoHide: false);
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('简介'), findsOneWidget);
    expect(tester.getSize(find.byType(PlayerVideo)).height, 225);
    await _unmount(tester, playback.session);
  });

  testWidgets('download selection stays visible beyond the idle timeout', (
    tester,
  ) async {
    final playback = await _mount(tester);
    await tester.tap(find.byTooltip('下载选集'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('简介'), findsOneWidget);
    expect(find.text('已选 0 集'), findsOneWidget);
    await _unmount(tester, playback.session);
  });

  testWidgets(
    'settings sheet keeps details visible and restarts idle on close',
    (tester) async {
      final playback = await _mount(tester);
      await tester.tap(find.byTooltip('播放设置'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 4));
      expect(tester.getSize(find.byType(PlayerVideo)).height, 225);
      final context = tester.element(find.byType(LandscapePlayerPage));
      Navigator.of(context).pop();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('简介'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('简介'), findsNothing);
      await _unmount(tester, playback.session);
    },
  );

  testWidgets(
    'rotation restores portrait details and preserves landscape hiding',
    (tester) async {
      final playback = await _mount(tester);
      await tester.pump(const Duration(seconds: 4));
      tester.view.physicalSize = const Size(880, 400);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.getSize(find.byType(PlayerVideo)), const Size(880, 400));
      expect(find.byTooltip('播放设置').hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byTooltip('播放设置').hitTestable(), findsNothing);
      tester.view.physicalSize = const Size(400, 880);
      await tester.pump();
      expect(find.text('简介'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmount(tester, playback.session);
    },
  );

  testWidgets('system bars follow portrait idle when enabled', (tester) async {
    final modes = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          modes.add(call.arguments as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final playback = await _mount(tester, hideSystemBars: true);
    expect(modes.last, 'SystemUiMode.edgeToEdge');
    await tester.pump(const Duration(seconds: 4));
    expect(modes.last, 'SystemUiMode.immersiveSticky');
    await tester.tapAt(const Offset(200, 440));
    await tester.pump(const Duration(milliseconds: 400));
    expect(modes.last, 'SystemUiMode.edgeToEdge');
    await _unmount(tester, playback.session);
  });
}
