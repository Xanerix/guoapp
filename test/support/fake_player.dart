import 'dart:async';

import 'package:duanju_app/android_exo_player.dart';
import 'package:media_kit/media_kit.dart';

class FakeSeamlessPlatform extends PlatformPlayer
    implements SeamlessQueuePlayer {
  FakeSeamlessPlatform() : super(configuration: const PlayerConfiguration());

  final queued =
      <
        ({String url, Map<String, String> headers, String tag, Duration start})
      >[];
  var clearCalls = 0;
  var advanceCalls = 0;
  var speedBytesPerSecond = 0;
  Object? enqueueError;
  final _transitions = StreamController<({String tag, bool auto})>.broadcast(
    sync: true,
  );

  @override
  Stream<({String tag, bool auto})> get onQueueTransition =>
      _transitions.stream;

  void emitTransition(String tag, {bool auto = true}) {
    _transitions.add((tag: tag, auto: auto));
  }

  @override
  Future<void> setNextItem(
    String url, {
    Map<String, String> headers = const {},
    required String tag,
    Duration start = Duration.zero,
  }) async {
    if (enqueueError case final error?) throw error;
    queued.add((url: url, headers: headers, tag: tag, start: start));
  }

  @override
  Future<void> clearNextItem() async {
    clearCalls++;
    queued.clear();
  }

  @override
  Future<bool> advanceNextItem({bool play = true}) async {
    advanceCalls++;
    return queued.isNotEmpty;
  }

  @override
  Future<int?> networkSpeedBytesPerSecond() async => speedBytesPerSecond;

  @override
  Future<Map<String, Object?>?> videoDiagnostics() async => const {
    'backend': 'exoplayer',
    'software': false,
    'lowMemory': true,
    'videoCodec': 'video/avc',
    'audioCodec': 'audio/mp4a-latm',
    'fps': 30.0,
    'width': 1080,
    'height': 1920,
    'renderedFrames': 60,
    'droppedFrames': 0,
  };
}

class FakePlayer implements Player {
  @override
  PlayerState state = const PlayerState();
  final opened = <Media>[];
  final rates = <double>[];
  final seeks = <Duration>[];
  var stops = 0;
  var disposed = false;
  Object? openError;
  final _playing = StreamController<bool>.broadcast(sync: true);
  final _completed = StreamController<bool>.broadcast(sync: true);
  final _position = StreamController<Duration>.broadcast(sync: true);
  final _duration = StreamController<Duration>.broadcast(sync: true);
  final _videoParams = StreamController<VideoParams>.broadcast(sync: true);
  final _tracks = StreamController<Tracks>.broadcast(sync: true);
  final _error = StreamController<String>.broadcast(sync: true);
  final _buffering = StreamController<bool>.broadcast(sync: true);

  @override
  PlatformPlayer? platform;

  @override
  late final PlayerStream stream = PlayerStream(
    const Stream.empty(),
    _playing.stream,
    _completed.stream,
    _position.stream,
    _duration.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _buffering.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _videoParams.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _tracks.stream,
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    const Stream.empty(),
    _error.stream,
  );

  void progress(Duration position, {Duration? duration}) {
    state = state.copyWith(
      position: position,
      duration: duration ?? state.duration,
    );
    if (duration != null) _duration.add(duration);
    _position.add(position);
  }

  void finish() {
    state = state.copyWith(
      position: state.duration,
      completed: true,
      playing: false,
    );
    _completed.add(true);
  }

  void fail(String message) => _error.add(message);

  void buffer(bool buffering) {
    state = state.copyWith(buffering: buffering);
    _buffering.add(buffering);
  }

  void resize(int width, int height) =>
      _videoParams.add(VideoParams(w: width, h: height));

  void setTracks({bool hasVideo = false, bool hasAudio = false}) {
    final tracks = Tracks(
      video: [
        VideoTrack.auto(),
        VideoTrack.no(),
        if (hasVideo) const VideoTrack('0', null, null),
      ],
      audio: [
        AudioTrack.auto(),
        AudioTrack.no(),
        if (hasAudio) const AudioTrack('0', null, null),
      ],
      subtitle: [SubtitleTrack.auto(), SubtitleTrack.no()],
    );
    state = state.copyWith(tracks: tracks);
    _tracks.add(tracks);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (openError != null) throw openError!;
    opened.add(playable as Media);
    state = state.copyWith(
      playing: play,
      completed: false,
      position: playable.start ?? Duration.zero,
    );
    _playing.add(play);
  }

  @override
  Future<void> stop() async {
    stops++;
    state = state.copyWith(playing: false, position: Duration.zero);
  }

  @override
  Future<void> play() async {
    state = state.copyWith(playing: true);
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    state = state.copyWith(playing: false);
    _playing.add(false);
  }

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> seek(Duration duration) async {
    seeks.add(duration);
    state = state.copyWith(position: duration);
  }

  @override
  Future<void> setRate(double rate) async {
    rates.add(rate);
    state = state.copyWith(rate: rate);
  }

  @override
  Future<void> setVolume(double volume) async {
    state = state.copyWith(volume: volume);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
