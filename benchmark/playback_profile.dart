import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:duanju_app/android_exo_player.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/player_video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback/detail_fixture.dart';
import 'playback/drag_fixture.dart';
import 'playback/fixture.dart';
import 'playback/proxy_fixture.dart';

class _Media extends NativeRepository {
  _Media(this.port);
  final int port;
  String profile = '';
  int serial = 0;

  Future<PlaybackPlan> _plan(Episode episode, String kind) async {
    final index = episode.number;
    final url = 'http://127.0.0.1:$port/$profile/${episode.id}';
    final tag = ++serial;
    stamp('$kind $index $tag');
    final delayMs = profile == 'late' && index == 3 ? 1500 : 160;
    await Future<void>.delayed(Duration(milliseconds: delayMs));
    return PlaybackPlan(
      url: url,
      headers: profile == 'plain' && index == 2
          ? const {}
          : {'X-Fixture': 'ep$index'},
      session: 'fixture-$tag',
    );
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => _plan(episode, 'resolve');

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool queueManaged = false,
  }) => _plan(episode, 'preload');

  @override
  Future<void> cancelPlayback() async {}
  @override
  Future<void> cancelPreload() async {}
  @override
  Future<void> cancelDanmaku() async {}
  @override
  Future<void> release(String session) async {}
  @override
  Future<void> recordVideoDiagnostic(
    String message, {
    String source = '',
  }) async {}
}

class _Runner {
  _Runner(this.repository, this.store, this.label, this.video);
  final _Media repository;
  final LocalStore store;
  final ValueNotifier<String> label;
  final ValueNotifier<PlaybackHandle?> video;

  Future<void> run(String scenario, String profile, List<String> names) async {
    repository.profile = profile;
    label.value = switch (scenario) {
      'mp4' => '起播、拖动和选集',
      'manual' => '手动切到下一集',
      'auto' => '连续播放',
      'short' => '短集自动连播',
      'hls' => '分段视频',
      'outage' => '模拟网络中断',
      'bursts' => '连续两次中断',
      'rapid' => '连续快速选集',
      'slow' => '低速网络波动',
      'limited' => '慢速恢复',
      'hlsCold' => '首次打开分段视频',
      'hlsWarm' => '再次打开分段视频',
      'prepared' => '详情页提前准备',
      'tapEarly' => '准备中点播放',
      'pauseEarly' => '准备中点暂停',
      'pausedNext' => '暂停后选下一集',
      'pauseNext' => '切下一集时暂停',
      'lateSwitch' => '下一集地址返回较慢',
      'lowMemory' => '低内存模式跳集',
      'seeks' => '连续前后拖动',
      'tight' => '网速接近视频码率',
      'early' => '刚开播就遇到波动',
      'double' => '连续两次短时波动',
      'speed' => '1.5 倍速网络波动',
      'proxyShort' => '本机代理短集连播',
      'proxySix' => '本机代理连续播放',
      'proxyNext' => '本机代理手动切集',
      _ => scenario,
    };
    final detail = DramaDetail(
      Drama(
        id: 'fixture:$scenario',
        source: 'fixture',
        title: scenario,
        episodes: names.length,
      ),
      [
        for (var i = 0; i < names.length; i++) Episode({'id': names[i]}, i + 1),
      ],
    );
    final source = profile == 'proxy'
        ? NativeRepository(
            nativeRequest: (body) => requestFixture(body, repository.port),
          )
        : repository;
    await Future<void>.delayed(const Duration(milliseconds: 350));
    stamp('begin $scenario');
    final handle = PlaybackHandle(
      repository: source,
      store: store,
      detail: detail,
      index: 0,
      autoplay: scenario != 'prepared' && scenario != 'tapEarly',
      television: scenario == 'lowMemory',
    );
    final session = handle.session;
    final platform = session.player.platform as AndroidExoPlayer;
    platform.addProgressConsumer();
    video.value = handle;
    final errors = session.player.stream.error.listen(
      (error) => stamp('failure $error'),
    );
    Future<void> until(bool Function() ready) async {
      final clock = Stopwatch()..start();
      while (!ready()) {
        if (session.error != null || clock.elapsed.inSeconds > 24) {
          throw StateError(
            'Failed $scenario ${session.error} at ${session.player.state.position}',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    bool playing(int i) =>
        session.index == i &&
        session.ready &&
        session.player.state.playing &&
        !session.player.state.buffering &&
        session.player.state.duration > Duration.zero;
    try {
      if (scenario == 'tapEarly' || scenario == 'pauseEarly') {
        await session.player.stream.buffering
            .firstWhere((value) => value)
            .timeout(const Duration(seconds: 8));
        stamp('duringOpen $scenario ${session.loading}');
        if (scenario == 'tapEarly') {
          session.start(0);
        } else {
          session.setPlaying(false);
        }
        await until(
          () =>
              session.ready &&
              !session.player.state.buffering &&
              session.player.state.duration > Duration.zero,
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));
        stamp('checkIntent $scenario ${session.player.state.playing}');
        session.start(0);
      } else if (scenario == 'prepared') {
        await until(
          () =>
              session.ready &&
              !session.player.state.buffering &&
              session.player.state.duration > Duration.zero,
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        stamp('tap');
        session.start(0);
      }
      await until(() => playing(0));
      stamp('started $scenario');
      if (dragScenes.contains(scenario)) await measureDrag(scenario, handle);
      switch (scenario) {
        case 'mp4':
          await Future<void>.delayed(const Duration(milliseconds: 1350));
          stamp('seek');
          await session.seekTo(const Duration(seconds: 15));
          await until(
            () =>
                playing(0) &&
                session.player.state.position.inMilliseconds >= 15300,
          );
          await Future<void>.delayed(const Duration(milliseconds: 700));
          stamp('select');
          await session.play(2);
          await until(() => playing(2));
        case 'manual' || 'proxyNext':
          await Future<void>.delayed(
            Duration(milliseconds: scenario == 'manual' ? 1800 : 3800),
          );
          stamp('next');
          await session.next();
          await until(() => playing(1));
        case 'lateSwitch' || 'lowMemory':
          await Future<void>.delayed(const Duration(milliseconds: 900));
          stamp('select');
          await session.play(2);
          await until(() => playing(2));
        case 'seeks':
          await Future<void>.delayed(const Duration(milliseconds: 1350));
          for (final second in [15, 2, 19, 3, 18, 4, 20, 5, 17, 1]) {
            stamp('jump $second');
            await session.seekTo(Duration(seconds: second));
            await until(() {
              final delta =
                  session.player.state.position.inMilliseconds - second * 1000;
              return playing(0) && delta >= 250 && delta < 2000;
            });
            await Future<void>.delayed(const Duration(milliseconds: 310));
          }
        case 'pausedNext' || 'pauseNext':
          await Future<void>.delayed(const Duration(milliseconds: 2400));
          if (scenario == 'pausedNext') {
            session.setPlaying(false);
            await until(() => !session.player.state.playing);
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
          stamp('next');
          final advance = session.next();
          if (scenario == 'pauseNext') session.setPlaying(false);
          await advance;
          await until(
            () =>
                session.ready &&
                session.index == 1 &&
                !session.player.state.buffering &&
                session.player.state.duration > Duration.zero,
          );
          await Future<void>.delayed(const Duration(milliseconds: 500));
          stamp(
            'control $scenario ${session.paused} ${session.player.state.playing}',
          );
          session.setPlaying(true);
          await until(() => playing(1));
        case 'auto' || 'short' || 'proxyShort' || 'proxySix':
          await until(() => playing(1));
          stamp('advanced');
        case 'outage':
          await until(
            () => session.player.state.position.inMilliseconds >= 8500,
          );
        case 'hls':
          await Future<void>.delayed(const Duration(milliseconds: 3900));
        case 'bursts':
          await until(
            () => session.player.state.position.inMilliseconds >= 11500,
          );
        case 'slow' || 'limited' || 'tight' || 'early' || 'double' || 'speed':
          await until(
            () => session.player.state.position.inMilliseconds >= 5200,
          );
        case 'rapid':
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          stamp('rapid');
          unawaited(session.play(1));
          await Future<void>.delayed(const Duration(milliseconds: 40));
          unawaited(session.play(2));
          await Future<void>.delayed(const Duration(milliseconds: 40));
          await session.play(0);
          await until(() => playing(0));
      }
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      if (session.player.platform != platform) {
        throw StateError('Unexpected engine fallback');
      }
      final stats = await platform.videoDiagnostics();
      if (scenario == 'lowMemory' && stats?['lowMemory'] != true) {
        throw StateError('Player did not use its low-memory configuration');
      }
      if (scenario == 'auto' ||
          scenario == 'short' ||
          scenario == 'manual' ||
          profile == 'proxy') {
        await store.waitForPendingWrites();
        final watched = store.watched(detail.drama.id);
        stamp(
          'saved $scenario ${watched?.episode} ${watched?.position} ${watched?.duration}',
        );
      }
      stamp(
        'summary $scenario ${session.index} ${stats?["renderedFrames"]} ${stats?["droppedFrames"]} ${stats?["fps"]} ${stats?["width"]} ${stats?["height"]}',
      );
    } finally {
      await errors.cancel();
      platform.removeProgressConsumer();
      video.value = null;
      await WidgetsBinding.instance.endOfFrame;
      handle.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await store.waitForPendingWrites();
      stamp('end $scenario');
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) =>
      stamp('failure ${details.exceptionAsString()}');
  SourceSite.install(const [SourceSite('fixture', '离线测试', '')]);
  final mode = ui.PlatformDispatcher.instance.defaultRouteName;
  final external = await getExternalStorageDirectory();
  if (external == null || !external.path.contains('/com.guoapp.bench/')) {
    throw StateError('Use a dedicated com.guoapp.bench installation');
  }
  final fixtures = Directory('${external.path}/video-fixture');
  await fixtures.create(recursive: true);
  final report = File('${fixtures.path}/last.log');
  if (await report.exists()) await report.delete();
  final events = ReceivePort();
  final ready = Completer<int>();
  events.listen((message) {
    if (message is int) {
      ready.complete(message);
    } else if (message is String) {
      samples.add(message);
    }
  });
  final label = ValueNotifier('等待本地测试视频');
  final video = ValueNotifier<PlaybackHandle?>(null);
  final tmp = await Directory.systemTemp.createTemp('video-probe-');
  Isolate? server;
  try {
    SharedPreferences.setMockInitialValues({});
    final store = await LocalStore.open(
      await SharedPreferences.getInstance(),
      LocalFiles(Directory('${tmp.path}/store')),
    );
    server = await Isolate.spawn(serveFixture, (
      fixtures.path,
      events.sendPort,
    ));
    final repository = _Media(await ready.future);
    final drag = mode.endsWith('drag');
    final direct = mode.endsWith('direct');
    final entry = direct || mode.endsWith('detail')
        ? DetailFixture(repository.port, direct)
        : null;
    if (direct) {
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(directPlay: true),
      );
    }
    if (drag) {
      await store.setPlaybackPreferences(
        store.playbackPreferences.copyWith(autoHideControls: false),
      );
    }
    runApp(
      AppScope(
        repository: entry?.repository ?? repository,
        formFactor: FormFactor.phone,
        child: MaterialApp(
          navigatorObservers: [?entry],
          initialRoute: '/',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            appBar: drag
                ? null
                : AppBar(
                    title: ValueListenableBuilder(
                      valueListenable: label,
                      builder: (_, text, _) => Text('小果 · $text'),
                    ),
                  ),
            body: ValueListenableBuilder(
              valueListenable: video,
              builder: (context, handle, _) => handle == null
                  ? const Center(
                      child: Icon(Icons.play_circle_outline, size: 80),
                    )
                  : drag
                  ? playbackDragStage(context, handle, store)
                  : PlayerVideo(handle: handle, player: handle.session.player),
            ),
          ),
        ),
      ),
    );
    if (!await File('${fixtures.path}/full.mp4').exists()) {
      stamp('waiting ${fixtures.path}');
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final runner = _Runner(repository, store, label, video);
    stamp('suite $mode');
    if (entry != null) {
      await entry.run(store);
    } else if (drag) {
      for (final scene in dragScenes) {
        await runner.run(scene, 'normal', ['full.mp4']);
      }
    } else if (mode.endsWith('coldproxy')) {
      await runner.run('proxyShort', 'proxy', ['short.mp4', 'b.mp4']);
    } else if (mode.endsWith('coldmp4')) {
      await runner.run('mp4', 'normal', ['full.mp4', 'b.mp4', 'c.mp4']);
    } else if (mode.endsWith('proxy')) {
      await runner.run('proxyShort', 'proxy', ['short.mp4', 'b.mp4']);
      await runner.run('proxyNext', 'proxy', ['a.mp4', 'b.mp4']);
      await runner.run('proxySix', 'proxy', ['a.mp4', 'b.mp4']);
    } else if (mode.endsWith('jitter')) {
      for (final profile in ['tight', 'early', 'double', 'speed']) {
        if (profile == 'speed') {
          await store.setPlaybackPreferences(
            store.playbackPreferences.copyWith(speed: 1.5),
          );
        }
        await runner.run(profile, profile, ['full.mp4']);
      }
    } else if (mode.endsWith('controls')) {
      await runner.run('pausedNext', 'plain', ['a.mp4', 'b.mp4']);
      await runner.run('pauseNext', 'plain', ['a.mp4', 'b.mp4']);
      await runner.run('lateSwitch', 'late', ['full.mp4', 'b.mp4', 'c.mp4']);
      await runner.run('lowMemory', 'normal', ['full.mp4', 'b.mp4', 'c.mp4']);
      await runner.run('seeks', 'normal', ['full.mp4']);
    } else if (mode.endsWith('starts')) {
      await runner.run('hlsCold', 'hls', ['story.m3u8']);
      await runner.run('prepared', 'normal', ['full.mp4']);
      await runner.run('tapEarly', 'normal', ['full.mp4']);
      await runner.run('pauseEarly', 'normal', ['full.mp4']);
      await runner.run('hlsWarm', 'hls', ['story.m3u8']);
    } else if (mode.endsWith('switch')) {
      await runner.run('mp4', 'normal', ['full.mp4', 'b.mp4', 'c.mp4']);
      await runner.run('manual', 'fast', ['a.mp4', 'b.mp4']);
      await runner.run('rapid', 'fast', ['a.mp4', 'b.mp4', 'c.mp4']);
    } else if (mode.endsWith('stress')) {
      await runner.run('rapid', 'fast', ['a.mp4', 'b.mp4', 'c.mp4']);
      await runner.run('bursts', 'bursts', ['full.mp4']);
      await runner.run('slow', 'slow', ['full.mp4']);
      await runner.run('limited', 'limited', ['full.mp4']);
    } else {
      await runner.run('mp4', 'normal', ['full.mp4', 'b.mp4', 'c.mp4']);
      await runner.run('manual', 'fast', ['a.mp4', 'b.mp4']);
      await runner.run('auto', 'auto', ['a.mp4', 'b.mp4']);
      await runner.run('short', 'auto', ['short.mp4', 'b.mp4']);
      await runner.run('hls', 'hls', ['story.m3u8', 'b.mp4']);
      await runner.run('outage', 'outage', ['full.mp4']);
    }
    store.dispose();
    label.value = '播放测试完成';
    final native = await const MethodChannel(
      'guoapp/timing-probe',
    ).invokeListMethod<String>('collect');
    if (native == null || native.isEmpty) {
      throw StateError('Missing timing probe');
    }
    samples.addAll(native);
    final staged = File('${fixtures.path}/next.log');
    await staged.writeAsString('${samples.join('\n')}\n', flush: true);
    await staged.rename(report.path);
    stamp('done');
  } catch (error, stack) {
    stamp('failure $error $stack');
    label.value = '测试异常';
  } finally {
    events.close();
    server?.kill();
    await tmp.delete(recursive: true);
  }
}
