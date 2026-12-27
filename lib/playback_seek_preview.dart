import 'dart:async';

import 'package:flutter/foundation.dart';

import 'playback_session.dart';

class PlaybackSeekPreview extends ChangeNotifier {
  PlaybackSeekPreview(this._session, {this.onSettled});

  final PlaybackSession Function() _session;
  final VoidCallback? onSettled;
  double? _value;
  (Object, String, int)? _source;
  Timer? _timeout;
  StreamSubscription<Duration>? _position;

  double? get value => _value;
  bool get dragging => _value != null && _timeout == null;
  Duration? get position =>
      _value == null ? null : Duration(milliseconds: _value!.round());

  (Object, String, int) _identity(PlaybackSession session) =>
      (session.player, session.detail.drama.id, session.index);

  void syncSource() {
    if (_source == null) return;
    final session = _session();
    if (!session.ready || _identity(session) != _source) _reset();
  }

  void begin(double milliseconds) {
    _cancel();
    _source = _identity(_session());
    _value = milliseconds;
    notifyListeners();
  }

  void update(double milliseconds) {
    if (!dragging || _value == milliseconds) return;
    _value = milliseconds;
    notifyListeners();
  }

  void finish(double milliseconds) {
    syncSource();
    if (!dragging) return;
    final session = _session();
    if (session.player.state.duration <= Duration.zero) {
      _reset();
      return;
    }
    final target = Duration(milliseconds: milliseconds.round());
    _value = milliseconds;
    final timeout = _timeout = Timer(const Duration(seconds: 2), _reset);
    _position = session.player.stream.position.listen((current) {
      if (identical(timeout, _timeout) &&
          (current - target).inMilliseconds.abs() < 1000) {
        _reset();
      }
    });
    notifyListeners();
    unawaited(
      session.seekTo(target).then((ok) {
        if (!ok && identical(timeout, _timeout)) _reset();
      }),
    );
  }

  void _cancel() {
    _timeout?.cancel();
    _timeout = null;
    unawaited(_position?.cancel());
    _position = null;
  }

  void _reset() {
    _cancel();
    _source = null;
    _value = null;
    notifyListeners();
    onSettled?.call();
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }
}
