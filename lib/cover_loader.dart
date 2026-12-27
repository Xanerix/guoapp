import 'dart:async';

import 'core_bridge.dart';
import 'models.dart';

class CoverRequest {
  CoverRequest._(this._start);
  final Future<CoverAsset> Function() _start;
  final _result = Completer<CoverAsset>();
  Timer? _delay;
  bool _cancelled = false;

  Future<CoverAsset> get asset => _result.future;

  void cancel() {
    if (_cancelled || _result.isCompleted) return;
    _cancelled = true;
    _delay?.cancel();
    CoverLoader._waiting.remove(this);
  }

  void _run() {
    CoverLoader._running++;
    Future<CoverAsset>.sync(
      _start,
    ).then(_result.complete, onError: _result.completeError).whenComplete(() {
      CoverLoader._running--;
      CoverLoader._drain();
    });
  }
}

abstract final class CoverLoader {
  static const _limit = 6;
  static const _delay = Duration(milliseconds: 150);
  static final _waiting = <CoverRequest>[];
  static var _running = 0;
  static var _recent = 0;
  static Timer? _recentTimer;

  static Future<CoverAsset>? cached(AppRepository repository, Drama drama) =>
      repository.coverCached(drama) ? repository.cover(drama) : null;

  static CoverRequest request(AppRepository repository, Drama drama) {
    final request = CoverRequest._(() => repository.cover(drama));
    final idle = _recent == 0;
    _recent++;
    (_recentTimer ??= Timer(const Duration(milliseconds: 200), () {
      _recent = 0;
      _recentTimer = null;
    }));
    if (idle) {
      _waiting.add(request);
      _drain();
    } else {
      request._delay = Timer(_delay, () {
        if (request._cancelled) return;
        _waiting.add(request);
        _drain();
      });
    }
    return request;
  }

  static void _drain() {
    while (_running < _limit && _waiting.isNotEmpty) {
      final next = _waiting.removeLast();
      if (next._cancelled) continue;
      next._run();
    }
  }
}
