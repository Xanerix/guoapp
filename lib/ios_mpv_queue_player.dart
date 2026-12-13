import 'dart:async';
import 'dart:convert';

import 'package:media_kit/media_kit.dart';

import 'android_exo_player.dart';
import 'models.dart';

class IOSMpvQueuePlayer extends NativePlayer implements SeamlessQueuePlayer {
  IOSMpvQueuePlayer({required super.configuration}) {
    _playlist = stream.playlist.listen(_onPlaylist);
    _position = stream.position.listen((_) {
      if (_manualTag == null) _awaitingQueuedPosition = false;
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
    return [
      'loadfile',
      url,
      'append',
      if (major > 0 || minor >= 38) '-1',
      options,
    ];
  }

  static String loadfileOptions({
    required Map<String, String> headers,
    String key = '',
    bool local = false,
    Duration start = Duration.zero,
  }) {
    final lavf = [
      'seg_max_retry=3',
      'strict=experimental',
      'allowed_extensions=ALL',
      local
          ? 'protocol_whitelist=[file,crypto,data]'
          : 'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
      if (key.isNotEmpty) 'decryption_key=$key',
    ].join(',');
    final fields = headers.entries
        .map((entry) => _quote('${entry.key}: ${entry.value}'))
        .join(',');
    final startSeconds = start > Duration.zero ? start.inSeconds : 0;
    return [
      'demuxer-lavf-o=${_quote(lavf)}',
      'http-header-fields=${_quote(fields)}',
      'start=$startSeconds',
    ].join(',');
  }

  bool get hasQueuedNext => _nextTag != null;
  bool get awaitingQueuedPosition => _awaitingQueuedPosition;

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) {
    _nextTag = null;
    _manualTag = null;
    _awaitingQueuedPosition = false;
    return super.open(playable, play: play, synchronized: synchronized);
  }

  @override
  Future<void> stop({
    bool open = false,
    bool notify = true,
    bool synchronized = true,
  }) {
    if (!open) {
      _nextTag = null;
      _manualTag = null;
      _awaitingQueuedPosition = false;
    }
    return super.stop(open: open, notify: notify, synchronized: synchronized);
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
    _awaitingQueuedPosition = true;
    _transitions.add((tag: tag as String, auto: automatic));
  }

  Future<void> setNextPlan(
    PlaybackPlan plan, {
    required String tag,
    Duration start = Duration.zero,
  }) => _enqueue(
    plan.url,
    headers: plan.headers,
    tag: tag,
    key: plan.decryptionKey,
    local: plan.local,
    start: start,
  );

  @override
  Future<void> setNextItem(
    String url, {
    Map<String, String> headers = const {},
    required String tag,
    Duration start = Duration.zero,
  }) => _enqueue(url, headers: headers, tag: tag, start: start);

  static String _quote(String value) => '%${utf8.encode(value).length}%$value';

  Future<void> _enqueue(
    String url, {
    required Map<String, String> headers,
    required String tag,
    String key = '',
    bool local = false,
    Duration start = Duration.zero,
  }) => NativePlayer.lock.synchronized(() async {
    await waitForPlayerInitialization;
    await waitForVideoControllerInitializationIfAttached;
    await _clearNext();
    while (state.playlist.index > 0) {
      await remove(0, synchronized: false);
    }
    final currentLavf = await getProperty('demuxer-lavf-o');
    final currentHeaders = await getProperty('http-header-fields');
    final canPrefetch =
        key.isEmpty &&
        headers.isEmpty &&
        !currentLavf.contains('decryption_key') &&
        currentHeaders.isEmpty;
    await setProperty('prefetch-playlist', canPrefetch ? 'yes' : 'no');
    final media = Media(url, httpHeaders: headers, extras: {'tag': tag});
    final options = loadfileOptions(
      headers: headers,
      key: key,
      local: local,
      start: start,
    );
    _mpvVersion ??= await getProperty('mpv-version');
    final arguments = loadfileCommand(media.uri, options, _mpvVersion!);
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
    _awaitingQueuedPosition = true;
    try {
      await jump(state.playlist.index + 1);
      if (!play) await pause();
      return true;
    } catch (_) {
      _manualTag = null;
      _awaitingQueuedPosition = false;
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
