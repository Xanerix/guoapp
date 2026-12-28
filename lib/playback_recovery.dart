import 'models.dart';

enum PlaybackRecoveryAction { alternative, refresh, stop }

class PlaybackRecovery {
  static const maxAttempts = 3;
  int _attempts = 0;
  bool _refreshed = false;

  void reset() {
    _attempts = 0;
    _refreshed = false;
  }

  PlaybackRecoveryAction next(PlaybackPlan plan, {bool preferRefresh = false}) {
    if (_attempts >= maxAttempts) {
      return PlaybackRecoveryAction.stop;
    }
    final reserveRefresh =
        !_refreshed && (preferRefresh || _attempts == maxAttempts - 1);
    if (plan.hasAlternative && !reserveRefresh) {
      _attempts++;
      return PlaybackRecoveryAction.alternative;
    }
    if (!_refreshed) {
      _attempts++;
      _refreshed = true;
      return PlaybackRecoveryAction.refresh;
    }
    return PlaybackRecoveryAction.stop;
  }
}

class QueueStartup {
  QueueStartup(this._lastGrowth);

  DateTime _lastGrowth;
  Duration _buffer = Duration.zero;

  bool timedOut({
    required DateTime now,
    required Duration buffer,
    required bool playing,
    required bool buffering,
  }) {
    if (buffer > _buffer) {
      _buffer = buffer;
      _lastGrowth = now;
    }
    final idle = now.difference(_lastGrowth);
    return buffering
        ? idle >= const Duration(seconds: 8)
        : !playing && idle >= const Duration(seconds: 5);
  }
}

class PlaybackHealth {
  static const stallTimeout = Duration(seconds: 20);
  Duration? _position;
  DateTime? _lastProgress;

  void reset() {
    _position = null;
    _lastProgress = null;
  }

  bool stalled({
    required Duration position,
    required bool playing,
    required bool foreground,
    required DateTime now,
  }) {
    if (!playing || !foreground || position != _position) {
      _position = position;
      _lastProgress = now;
      return false;
    }
    _lastProgress ??= now;
    return now.difference(_lastProgress!) >= stallTimeout;
  }
}
