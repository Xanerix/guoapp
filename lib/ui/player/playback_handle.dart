import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;

import '../../android_exo_player.dart';
import '../../app_device.dart';
import '../../core_bridge.dart';
import '../../ios_mpv_queue_player.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';

bool _mediaKitInitialized = false;

String? _bundledLinuxLibmpv() {
  final libDir = path.join(path.dirname(Platform.resolvedExecutable), 'lib');
  for (final name in const ['libmpv.so', 'libmpv.so.2', 'libmpv.so.1']) {
    final candidate = path.join(libDir, name);
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

void ensureMediaKitInitialized() {
  if (_mediaKitInitialized) return;
  _mediaKitInitialized = true;
  MediaKit.ensureInitialized(
    libmpv: Platform.isLinux ? _bundledLinuxLibmpv() : null,
  );
}

Player _mpvPlayer() {
  ensureMediaKitInitialized();
  final configuration = PlayerConfiguration(
    bufferSize: 32 * 1024 * 1024,
    logLevel: Platform.isIOS && !kReleaseMode
        ? MPVLogLevel.v
        : MPVLogLevel.error,
  );
  return Player(
    configuration: configuration,
    platformPlayer: Platform.isIOS
        ? IOSMpvQueuePlayer(configuration: configuration)
        : null,
  );
}

Player _exoPlayer({
  required bool software,
  required bool lowMemory,
  required bool surfaceTexture,
}) {
  final configuration = const PlayerConfiguration();
  return Player(
    configuration: configuration,
    platformPlayer: AndroidExoPlayer(
      configuration: configuration,
      software: software,
      lowMemory: lowMemory,
      surfaceTexture: surfaceTexture,
    ),
  );
}

class PlaybackHandle {
  static bool _usesExoPlayer(PlaybackPreferences preferences) =>
      Platform.isAndroid &&
      preferences.androidEngine == AndroidPlayerEngine.exoplayer;

  static void warmUp(PlaybackPreferences preferences) {
    if (_usesExoPlayer(preferences)) unawaited(AndroidExoPlayer.warmUp());
  }

  PlaybackHandle({
    required AppRepository repository,
    required LocalStore store,
    required DramaDetail detail,
    required int index,
    double position = 0,
    bool autoplay = true,
    bool preopen = true,
    bool television = false,
  }) {
    final preferences = store.playbackPreferences;
    final decoder = preferences.televisionDecoder;
    final Player main;
    final Player? standby;
    final useExoPlayer = _usesExoPlayer(preferences);
    final output = Platform.isAndroid ? store.androidVideoOutput : null;
    final surfaceTexture =
        output?.useSurfaceTexture(
          devicePrefersTexture: AppDevice.prefersSurfaceTexture,
        ) ??
        false;
    Player createMpv() => _mpv(decoder, surfaceTexture: surfaceTexture);
    if (useExoPlayer) {
      main = _exoPlayer(
        software: decoder == TelevisionDecoder.software,
        lowMemory: television,
        surfaceTexture: surfaceTexture,
      );
      standby = null;
    } else {
      main = createMpv();
      standby = preopen && !Platform.isIOS ? createMpv() : null;
    }
    session = PlaybackSession(
      repository: repository,
      store: store,
      detail: detail,
      player: main,
      standby: standby,
      hasVideoTexture: (player) => _videos[player]?.id.value != null,
      androidVideoOutput: output,
      mpvSurface: (player) {
        final video = _videos[player];
        if (video?.id.value == null) return null;
        final config = video?.notifier.value?.configuration;
        if (config == null) return null;
        return config.androidUseSurfaceTexture
            ? 'SurfaceTexture'
            : 'SurfaceProducer';
      },
      nativeFallback: useExoPlayer ? createMpv : null,
      index: index,
      position: position,
      autoplay: autoplay,
    );
  }

  PlaybackHandle.forSession(this.session);

  late final PlaybackSession session;
  final _videos = <Player, VideoController>{};

  VideoController? video(Player player) => _videos[player];

  Player _mpv(TelevisionDecoder decoder, {required bool surfaceTexture}) {
    final player = _mpvPlayer();
    final configuration =
        Platform.isAndroid &&
            AndroidPlayerEngine.mpv.supportsVideoOutput(decoder)
        ? VideoControllerConfiguration(
            vo: 'mediacodec_embed',
            hwdec: 'mediacodec',
            androidUseSurfaceTexture: surfaceTexture,
          )
        : VideoControllerConfiguration(
            enableHardwareAcceleration:
                !Platform.isIOS ||
                decoder == TelevisionDecoder.optimized ||
                decoder == TelevisionDecoder.hardwareDirect,
          );
    _videos[player] = VideoController(player, configuration: configuration);
    return player;
  }

  void dispose() => session.dispose();
}
