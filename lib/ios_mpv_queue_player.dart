import 'dart:async';
import 'dart:convert';

import 'package:media_kit/media_kit.dart';

import 'android_exo_player.dart';
import 'models.dart';

/// Keeps the video output attached while mpv advances its own playlist.
class IOSMpvQueuePlayer extends NativePlayer implements SeamlessQueuePlayer {
  IOSMpvQueuePlayer({required super.configuration}) {
    _playlist = stream.playlist.listen(_onPlaylist);
    _position = stream.position.listen((_) {
      _awaitingQueuedPosition = false;
    });
  }

  late final StreamSubscription<Playlist> _playlist;
  late final StreamSubscription<Duration> _position;
  final _transitions = StreamController<({String tag, bool auto})>.broadcast(
    sync: true,
  );
  String? _nextTag;
  String? _manualTag;
  bool _awaitingQueuedPosition = false;
  String? _mpvVersion;

  String? get runtimeVersion => _mpvVersion;

  static List<String> loadfileCommand(
    String url,
    String options,
    String version,
  ) {
    final match = RegExp(r'\b(?:mpv\s+)?v?(\d+)\.(\d+)').firstMatch(version);
    if (match == null) throw StateError('Unknown mpv version: $version');
    final major = int.parse(match[1]!);
    final minor = int.parse(match[2]!);
    // mpv 0.38 added an insertion index before per-file options. The iOS
    // framework ships 0.36; passing -1 there makes the entire command fail.
    return [
      'loadfile',
      url,
      'append',
      if (major > 0 || minor >= 38) '-1',
      options,
    ];
  }

  bool get hasQueuedNext => _nextTag != null;
  bool get awaitingQueuedPosition => _awaitingQueuedPosition;

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) {
    _awaitingQueuedPosition = false;
    return super.open(playable, play: play, synchronized: synchronized);
  }

  @override
  Stream<({String tag, bool auto})> get onQueueTransition =>
      _transitions.stream;

  void _onPlaylist(Playlist playlist) {
    if (playlist.index < 0 || playlist.index >= playlist.medias.length) return;
    final tag = playlist.medias[playlist.index].extras?['tag'];
    if (_nextTag == null || tag != _nextTag) return;
    final automatic = tag != _manualTag;
    _nextTag = null;
    _manualTag = null;
    // Playlist identity can arrive before the new item's time-pos/duration.
    // Do not publish old episode timing as the new PiP timeline's first frame.
    _awaitingQueuedPosition = true;
    _transitions.add((tag: tag as String, auto: automatic));
  }

  Future<void> setNextPlan(PlaybackPlan plan, {required String tag}) =>
      _enqueue(
        plan.url,
        headers: plan.headers,
        tag: tag,
        key: plan.decryptionKey,
      );

  @override
  Future<void> setNextItem(
    String url, {
    Map<String, String> headers = const {},
    required String tag,
  }) => _enqueue(url, headers: headers, tag: tag);

  // mpv's length-prefixed quoting keeps commas and Unicode header values intact.
  static String _quote(String value) => '%${utf8.encode(value).length}%$value';

  Future<void> _enqueue(
    String url, {
    required Map<String, String> headers,
    required String tag,
    String key = '',
  }) => NativePlayer.lock.synchronized(() async {
    await waitForPlayerInitialization;
    await waitForVideoControllerInitializationIfAttached;
    await _clearNext();
    // Retain only the current entry; older core sessions have been released.
    while (state.playlist.index > 0) {
      await remove(0, synchronized: false);
    }
    // Core preload has already prefetched media bytes. mpv's additional
    // prefetch runs before per-file keys/headers are installed; enable it only
    // when neither entry needs those options.
    final currentLavf = await getProperty('demuxer-lavf-o');
    final currentHeaders = await getProperty('http-header-fields');
    final canPrefetch =
        key.isEmpty &&
        headers.isEmpty &&
        !currentLavf.contains('decryption_key') &&
        currentHeaders.isEmpty;
    await setProperty('prefetch-playlist', canPrefetch ? 'yes' : 'no');
    final media = Media(url, httpHeaders: headers, extras: {'tag': tag});
    final lavf = [
      'seg_max_retry=3',
      'strict=experimental',
      'allowed_extensions=ALL',
      'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
      if (key.isNotEmpty) 'decryption_key=$key',
    ].join(',');
    final fields = headers.entries
        .map((entry) => _quote('${entry.key}: ${entry.value}'))
        .join(',');
    final options = [
      'demuxer-lavf-o=${_quote(lavf)}',
      'http-header-fields=${_quote(fields)}',
      // A previous episode's resume offset must not apply to this file.
      'start=0',
    ].join(',');
    _mpvVersion ??= await getProperty('mpv-version');
    final arguments = loadfileCommand(media.uri, options, _mpvVersion!);
    // NativePlayer.add does not accept per-entry demuxer options. Mirror its
    // public playlist bookkeeping so its media hooks and streams stay in sync.
    final previous = current;
    current = [...current, media];
    _nextTag = tag;
    try {
      await command(arguments);
      if (int.tryParse(await getProperty('playlist-count')) != current.length) {
        throw StateError('mpv did not append the next episode');
      }
      state = state.copyWith(
        playlist: state.playlist.copyWith(medias: current),
      );
      playlistController.add(state.playlist);
    } catch (_) {
      current = previous;
      _nextTag = null;
      rethrow;
    }
  });

  Future<void> _clearNext() async {
    _nextTag = null;
    _manualTag = null;
    while (current.length > state.playlist.index + 1) {
      await remove(current.length - 1, synchronized: false);
    }
  }

  @override
  Future<void> clearNextItem() => NativePlayer.lock.synchronized(_clearNext);

  @override
  Future<bool> advanceNextItem({bool play = true}) async {
    if (!hasQueuedNext) return false;
    _manualTag = _nextTag;
    try {
      await jump(state.playlist.index + 1);
      if (!play) await pause();
      return true;
    } catch (_) {
      _manualTag = null;
      rethrow;
    }
  }

  @override
  Future<int?> networkSpeedBytesPerSecond() async =>
      double.tryParse(await getProperty('cache-speed'))?.round();

  @override
  Future<Map<String, Object?>?> videoDiagnostics() async => null;

  @override
  Future<void> dispose({bool synchronized = true}) async {
    await _playlist.cancel();
    await _position.cancel();
    await _transitions.close();
    await super.dispose(synchronized: synchronized);
  }
}
