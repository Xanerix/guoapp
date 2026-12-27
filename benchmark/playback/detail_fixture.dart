import 'dart:async';

import 'package:duanju_app/android_exo_player.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/player/playback_page.dart';
import 'package:duanju_app/ui/widgets/motion/playback_route.dart';
import 'package:flutter/material.dart';

import 'fixture.dart';
import 'proxy_fixture.dart';

class _DetailRepository extends NativeRepository {
  _DetailRepository(int port)
    : super(nativeRequest: (body) => requestFixture(body, port));

  @override
  Future<DramaDetail> detail(Drama drama) async {
    stamp('detailStart');
    await Future<void>.delayed(const Duration(milliseconds: 220));
    stamp('detailLoaded');
    return DramaDetail(drama, [
      Episode({'id': 'a.mp4'}, 1),
    ]);
  }

  @override
  Future<List<DramaSeason>> seasons(Drama drama) async => const [];

  @override
  Future<Drama?> supplementMetadata(Drama drama) async => null;

  @override
  Future<void> recordVideoDiagnostic(
    String message, {
    String source = '',
  }) async {}
}

class DetailFixture extends NavigatorObserver {
  DetailFixture(int port, this.direct) : repository = _DetailRepository(port);
  final NativeRepository repository;
  final bool direct;
  final _opened = Completer<void>();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PlaybackPageRoute) return;
    stamp('viewerPush');
    final animation = route.animation!;
    void reached(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      animation.removeStatusListener(reached);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        stamp('viewerOpened');
        _opened.complete();
      });
    }

    animation.addStatusListener(reached);
    reached(animation.status);
  }

  PlaybackPage _viewer() {
    PlaybackPage? found;
    void visit(Element e) {
      if (found != null) return;
      final item = e.widget;
      if (item is PlaybackPage) {
        found = item;
      } else {
        e.visitChildren(visit);
      }
    }

    visit(navigator!.context as Element);
    return found ?? (throw StateError('Playback page not mounted'));
  }

  Future<void> run(LocalStore store) async {
    final scenario = direct ? 'directEntry' : 'autoplayEntry';
    final drama = Drama(
      id: 'fixture:$scenario',
      source: 'fixture',
      title: '本地播放测试',
      episodes: 1,
    );
    final nav = navigator!;
    stamp('begin $scenario');
    unawaited(openDramaDetail(nav.context, store, drama, autoplay: !direct));
    await _opened.future.timeout(const Duration(seconds: 12));
    final session = _viewer().handle.session;
    final platform = session.player.platform as AndroidExoPlayer;
    final wait = Stopwatch()..start();
    while (!session.ready ||
        !session.player.state.playing ||
        session.player.state.buffering ||
        !session.aspectKnown) {
      if (session.error != null || wait.elapsed.inSeconds >= 12) {
        throw StateError('Playback never started in $scenario');
      }
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    stamp('started $scenario');
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    final stats = await platform.videoDiagnostics();
    if (session.player.platform != platform ||
        session.paused ||
        session.index != 0 ||
        session.player.state.position.inMilliseconds < 450 ||
        !session.player.state.playing ||
        session.player.state.buffering ||
        session.aspectRatio != 1080 / 1920) {
      throw StateError('Invalid playback state in $scenario');
    }
    stamp(
      'entryProgress $scenario ${session.player.state.position.inMilliseconds}',
    );
    stamp(
      'summary $scenario ${session.index} ${stats?["renderedFrames"]} ${stats?["droppedFrames"]} ${stats?["fps"]} ${stats?["width"]} ${stats?["height"]}',
    );
    nav.popUntil((route) => route.isFirst);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    await store.waitForPendingWrites();
    stamp('end $scenario');
  }
}
