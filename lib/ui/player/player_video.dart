import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../android_exo_player.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import 'audio_artwork.dart';
import 'playback_handle.dart';

class PlayerVideo extends StatelessWidget {
  const PlayerVideo({
    super.key,
    required this.handle,
    required this.player,
    this.fit = VideoFit.auto,
  });
  final PlaybackHandle handle;
  final Player player;
  final VideoFit fit;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: player.stream.tracks,
    initialData: player.state.tracks,
    builder: (context, snapshot) {
      final session = handle.session;
      return session.audio || audioOnly(snapshot.requireData)
          ? AudioArtwork(drama: session.detail.drama)
          : _video(context);
    },
  );

  Widget _video(BuildContext context) {
    final platform = player.platform;
    final controller = handle.video(player);
    final Widget video;
    if (platform is AndroidExoPlayer) {
      video = _ExoVideo(
        session: handle.session,
        player: player,
        platform: platform,
      );
    } else if (controller != null) {
      video = Video(
        controller: controller,
        controls: NoVideoControls,
        fill: Colors.black,
        fit: BoxFit.fill,
        pauseUponEnteringBackgroundMode: false,
      );
    } else {
      return const ColoredBox(color: Colors.black);
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return ColoredBox(
      color: Colors.black,
      child: StreamBuilder(
        stream: player.stream.videoParams,
        initialData: player.state.videoParams,
        builder: (context, snapshot) => LayoutBuilder(
          builder: (context, constraints) {
            final box = constraints.biggest;
            final source = videoDisplaySize(snapshot.requireData);
            final size = source == null || !box.isFinite || box.isEmpty
                ? box
                : fit.size(box, source, ratio);
            final fits =
                size.width <= box.width + 0.5 &&
                size.height <= box.height + 0.5;
            final sized = fits
                ? Center(
                    child: SizedBox(
                      width: size.width,
                      height: size.height,
                      child: video,
                    ),
                  )
                : ClipRect(
                    child: OverflowBox(
                      minWidth: size.width,
                      maxWidth: size.width,
                      minHeight: size.height,
                      maxHeight: size.height,
                      child: video,
                    ),
                  );
            final output = size * ratio;
            if (!Platform.isWindows ||
                controller == null ||
                !output.isFinite ||
                output.isEmpty) {
              return sized;
            }
            return _OutputSize(
              controller: controller,
              box: output,
              child: sized,
            );
          },
        ),
      ),
    );
  }
}

class _ExoVideo extends StatefulWidget {
  const _ExoVideo({
    required this.session,
    required this.player,
    required this.platform,
  });

  final PlaybackSession session;
  final Player player;
  final AndroidExoPlayer platform;

  @override
  State<_ExoVideo> createState() => _ExoVideoState();
}

class _ExoVideoState extends State<_ExoVideo> {
  final _wakelock = Wakelock();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  bool? _wakelockActive;
  late Listenable _surfaceListenable = _buildSurfaceListenable();

  Listenable _buildSurfaceListenable() => Listenable.merge([
    widget.platform.surfaceViewId,
    widget.platform.textureId,
    widget.platform.videoCrop,
  ]);

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(_ExoVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.platform != widget.platform) {
      _surfaceListenable = _buildSurfaceListenable();
    }
    if (oldWidget.player != widget.player ||
        oldWidget.session != widget.session) {
      _unbind(oldWidget.session);
      _bind();
    }
  }

  @override
  void dispose() {
    _unbind(widget.session);
    if (_wakelockActive != false) {
      _wakelockActive = false;
      _wakelock.disable();
    }
    super.dispose();
  }

  void _bind() {
    widget.session.addListener(_syncWakelock);
    final stream = widget.player.stream;
    _subscriptions.addAll([
      stream.playing.listen((_) => _syncWakelock()),
      stream.buffering.listen((_) => _syncWakelock()),
      stream.completed.listen((_) => _syncWakelock()),
    ]);
    _syncWakelock();
  }

  void _unbind(PlaybackSession session) {
    session.removeListener(_syncWakelock);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  void _syncWakelock() {
    final state = widget.player.state;
    final session = widget.session;
    final active =
        state.playing ||
        (widget.player == session.player &&
            !session.paused &&
            session.error == null &&
            state.buffering &&
            !state.completed);
    if (active == _wakelockActive) return;
    _wakelockActive = active;
    if (active) {
      _wakelock.enable();
    } else {
      _wakelock.disable();
    }
  }

  @override
  Widget build(BuildContext context) {
    final platform = widget.platform;
    return ListenableBuilder(
      listenable: _surfaceListenable,
      builder: (context, _) {
        final surfaceViewId = platform.surfaceViewId.value;
        if (surfaceViewId != null) {
          return _ExoSurfaceView(
            key: ValueKey(surfaceViewId),
            playerId: surfaceViewId,
          );
        }
        final textureId = platform.textureId.value;
        if (textureId == null) return const ColoredBox(color: Colors.black);
        final rotation = widget.player.state.videoParams.rotate ?? 0;
        final crop = platform.videoCrop.value;
        final texture = Texture(
          textureId: textureId,
          filterQuality: FilterQuality.low,
        );
        Widget content = texture;
        if (crop.left > 0 ||
            crop.top > 0 ||
            crop.right < 1 ||
            crop.bottom < 1) {
          final widthFactor = (crop.right - crop.left).clamp(0.01, 1.0);
          final heightFactor = (crop.bottom - crop.top).clamp(0.01, 1.0);
          content = ClipRect(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth / widthFactor;
                final height = constraints.maxHeight / heightFactor;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: -crop.left * width,
                      top: -crop.top * height,
                      width: width,
                      height: height,
                      child: texture,
                    ),
                  ],
                );
              },
            ),
          );
        }
        if (rotation % 360 == 0) return content;
        return RotatedBox(quarterTurns: (rotation ~/ 90) % 4, child: content);
      },
    );
  }
}

class _ExoSurfaceView extends StatelessWidget {
  const _ExoSurfaceView({super.key, required this.playerId});

  static const _viewType = 'duanju/exo_surface_view';

  final int playerId;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeFocus(
        child: PlatformViewLink(
          viewType: _viewType,
          surfaceFactory: (context, controller) => AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          ),
          onCreatePlatformView: (params) {
            final controller = PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: _viewType,
              layoutDirection:
                  Directionality.maybeOf(context) ?? TextDirection.ltr,
              creationParams: <String, Object>{'playerId': playerId},
              creationParamsCodec: const StandardMessageCodec(),
              onFocus: () => params.onFocusChanged(true),
            );
            controller.addOnPlatformViewCreatedListener(
              params.onPlatformViewCreated,
            );
            unawaited(controller.create());
            return controller;
          },
        ),
      ),
    );
  }
}

class _OutputSize extends StatefulWidget {
  const _OutputSize({
    required this.controller,
    required this.box,
    required this.child,
  });
  final VideoController controller;
  final Size box;
  final Widget child;

  @override
  State<_OutputSize> createState() => _OutputSizeState();
}

class _OutputSizeState extends State<_OutputSize> {
  @override
  void initState() {
    super.initState();
    _VideoOutput.request(widget.controller, this, widget.box);
  }

  @override
  void didUpdateWidget(_OutputSize oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _VideoOutput.release(oldWidget.controller, this);
    }
    if (oldWidget.controller != widget.controller ||
        oldWidget.box != widget.box) {
      _VideoOutput.request(widget.controller, this, widget.box);
    }
  }

  @override
  void dispose() {
    _VideoOutput.release(widget.controller, this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _VideoOutput {
  _VideoOutput(this.controller) {
    _subscription = controller.player.stream.videoParams.listen(
      (_) => _schedule(),
    );
  }

  static final _outputs = <VideoController, _VideoOutput>{};

  static void request(VideoController controller, Object owner, Size box) {
    final output = _outputs[controller] ??= _VideoOutput(controller);
    output._boxes[owner] = box;
    output._schedule();
  }

  static void release(VideoController controller, Object owner) {
    final output = _outputs[controller];
    if (output == null) return;
    output._boxes.remove(owner);
    if (output._boxes.isNotEmpty) return;
    output._timer?.cancel();
    unawaited(output._subscription.cancel());
    _outputs.remove(controller);
  }

  final VideoController controller;
  final _boxes = <Object, Size>{};
  late final StreamSubscription<VideoParams> _subscription;
  Timer? _timer;

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 300), _apply);
  }

  void _apply() {
    final params = controller.player.state.videoParams;
    final width = params.dw ?? params.w ?? 0;
    final height = params.dh ?? params.h ?? 0;
    if (width <= 0 || height <= 0 || _boxes.isEmpty) return;
    final scale = math.min(
      1.0,
      _boxes.values
          .map((box) => math.max(box.width / width, box.height / height))
          .reduce(math.max),
    );
    unawaited(
      controller
          .setSize(
            width: math.max(1, (width * scale).round()),
            height: math.max(1, (height * scale).round()),
          )
          .catchError((Object _) {}),
    );
  }
}
