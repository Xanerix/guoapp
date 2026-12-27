import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' as ui;

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/ui/player/audio_player_page.dart';
import 'package:duanju_app/ui/player/landscape_player_page.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/player_surface.dart';
import 'package:duanju_app/ui/player/portrait_player_page.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'fixture.dart';

final _root = GlobalKey();
final _hint = ValueNotifier('');
const dragScenes = [
  'portraitDrag',
  'landscapeDrag',
  'surfaceDrag',
  'audioDrag',
];

Widget playbackDragStage(
  BuildContext context,
  PlaybackHandle handle,
  LocalStore store,
) {
  final name = handle.session.detail.drama.title;
  final Widget page = switch (name) {
    'portraitDrag' => PortraitPlayerPage(store: store, handle: handle),
    'landscapeDrag' => LandscapePlayerPage(
      store: store,
      handle: handle,
      followSensor: false,
    ),
    'audioDrag' => AudioPlayerPage(store: store, handle: handle),
    'surfaceDrag' => PlayerSurface(
      handle: handle,
      hint: _hint,
      touch: true,
      fullscreen: true,
      wide: true,
      onFullscreen: () {},
      onSurface: () {},
      onSay: (_) {},
    ),
    _ => throw StateError(name),
  };
  final wide = name == 'landscapeDrag' || name == 'surfaceDrag';
  final media = MediaQuery.of(context);
  return KeyedSubtree(
    key: _root,
    child: wide && media.orientation == Orientation.portrait
        ? RotatedBox(
            quarterTurns: 1,
            child: MediaQuery(
              data: media.copyWith(
                size: media.size.flipped,
                padding: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
              ),
              child: page,
            ),
          )
        : page,
  );
}

Element _progressSlider() {
  Element? found;
  void visit(Element e) {
    if (found != null) return;
    final widget = e.widget;
    if (widget is Slider && widget.max > 20000 && widget.onChanged != null) {
      final box = e.findRenderObject();
      if (box is RenderBox &&
          box.attached &&
          box.hasSize &&
          box.size.width > 80) {
        found = e;
        return;
      }
    }
    e.visitChildren(visit);
  }

  visit(_root.currentContext! as Element);
  return found ?? (throw StateError('No active playback slider'));
}

Future<void> measureDrag(String name, PlaybackHandle handle) async {
  final binding = WidgetsBinding.instance;
  final frames = <ui.FrameTiming>[];
  final times = <int>[];
  final record = frames.addAll;
  binding.addTimingsCallback(record);
  final pointer = 500 + dragScenes.indexOf(name);
  const warmup = 20;
  const count = 120;
  await Future<void>.delayed(const Duration(milliseconds: 550));
  final element = _progressSlider();
  final box = element.findRenderObject()! as RenderBox;
  final viewId = View.of(element).viewId;
  Offset at(double x) =>
      box.localToGlobal(Offset(box.size.width * x, box.size.height / 2));
  var prev = at(.12);
  Duration now() => Duration(microseconds: Timeline.now);
  final finish = Completer<void>();
  var step = 0;
  void drag(Duration timestamp) {
    try {
      if (step >= warmup) times.add(Timeline.now);
      final target = at(.12 + .66 * (step + 1) / (warmup + count));
      GestureBinding.instance.handlePointerEvent(
        PointerMoveEvent(
          viewId: viewId,
          timeStamp: now(),
          pointer: pointer,
          position: target,
          delta: target - prev,
        ),
      );
      prev = target;
      step++;
      if (step < warmup + count) {
        binding.scheduleFrameCallback(drag);
      } else {
        binding.addPostFrameCallback((_) => finish.complete());
      }
    } catch (error, stack) {
      finish.completeError(error, stack);
    }
  }

  try {
    stamp('dragStart $name');
    GestureBinding.instance.handlePointerEvent(
      PointerDownEvent(
        viewId: viewId,
        timeStamp: now(),
        pointer: pointer,
        position: prev,
      ),
    );
    binding.scheduleFrameCallback(drag);
    await finish.future.timeout(const Duration(seconds: 10));
    final slider = _progressSlider().widget as Slider;
    final target = slider.value;
    stamp('dragEnd $name $target ${slider.max}');
    GestureBinding.instance.handlePointerEvent(
      PointerUpEvent(
        viewId: viewId,
        timeStamp: now(),
        pointer: pointer,
        position: prev,
      ),
    );
    if (target / slider.max < .68 || target / slider.max > .89) {
      throw StateError('Drag did not move $name: $target / ${slider.max}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final matches = <ui.FrameTiming>[];
    var index = 0;
    for (final time in times) {
      while (index < frames.length &&
          frames[index].timestampInMicroseconds(ui.FramePhase.buildFinish) <
              time) {
        index++;
      }
      if (index >= frames.length ||
          frames[index].timestampInMicroseconds(ui.FramePhase.buildStart) >
              time) {
        throw StateError(
          'Missing drag frame $index of ${frames.length} in $name',
        );
      }
      matches.add(frames[index++]);
    }
    final position = handle.session.player.state.position.inMilliseconds;
    if (position < target - 800 ||
        position > target + 3500 ||
        handle.session.player.state.buffering) {
      throw StateError('Position mismatch $name: $position / $target');
    }
    stamp('dragPosition $name $position');
    stamp('drawWindow $name ${times.first} ${times.last}');
    stamp(
      'buildUs $name ${matches.map((f) => f.buildDuration.inMicroseconds).join(" ")}',
    );
    stamp(
      'rasterUs $name ${matches.map((f) => f.rasterDuration.inMicroseconds).join(" ")}',
    );
    stamp(
      'frameUs $name ${matches.map((f) => f.totalSpan.inMicroseconds).join(" ")}',
    );
    stamp('dragSpanUs $name ${times.last - times.first}');
  } finally {
    binding.removeTimingsCallback(record);
  }
}
