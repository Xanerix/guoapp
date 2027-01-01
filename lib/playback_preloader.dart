import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'resource_settings.dart';

typedef _PreloadKey = (String, int, int, bool);

class PlaybackPreloader extends ChangeNotifier {
  PlaybackPreloader(
    this.repository, {
    DateTime Function()? now,
    this.isIncognito,
    this.playbackScope = '',
  }) : _now = now ?? DateTime.now;

  final AppRepository repository;
  final String playbackScope;
  final DateTime Function() _now;
  final bool Function(String source)? isIncognito;
  PlaybackPlan? _ready;
  _PreloadKey? _identity;
  Timer? _delay;
  Completer<void>? _handoff;
  bool get handingOff => _handoff != null;
  DateTime _expires = DateTime(2000), _retryAt = DateTime(2000);
  int _generation = 0;
  bool _closed = false, loading = false;
  bool _requestStarted = false;
  String error = '';
  void _record(String source, String message) {
    if (isIncognito?.call(source) == true) return;
    unawaited(
      repository
          .recordVideoDiagnostic(message, source: source)
          .catchError((Object _) {}),
    );
  }

  void _release(PlaybackPlan plan) =>
      unawaited(repository.release(plan.session).catchError((Object _) {}));

  static DateTime deadlineFor(PlaybackPlan plan, DateTime limit) {
    if (plan.expiresAt <= 0) return limit;
    final expiry = DateTime.fromMillisecondsSinceEpoch(
      plan.expiresAt,
    ).subtract(const Duration(seconds: 5));
    return expiry.isBefore(limit) ? expiry : limit;
  }

  bool get ready => _ready != null && _now().isBefore(_expires);

  String get status {
    if (_ready != null && _now().isBefore(_expires)) {
      final bytes = _ready!.prefetchedBytes;
      return _ready!.local
          ? tr('下一集已下载')
          : bytes > 0
          ? tr('下一集已准备 · 预取 {0} KB', [(bytes / 1024).ceil()])
          : tr('下一集播放地址已准备');
    }
    if (loading || _delay != null) return tr('正在准备下一集');
    return error.isNotEmpty ? tr('下一集预加载暂不可用，切集时会重新获取') : tr('播放中提前解析并缓冲下一集');
  }

  _PreloadKey _key(Drama drama, Episode episode, int quality, bool online) =>
      (drama.id, episode.number, quality, online);

  void prepare(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool queueManaged = false,
    Duration delay = const Duration(milliseconds: 600),
  }) {
    if (_closed) return;
    final identity = _key(drama, episode, quality, online);
    if (_identity != identity) {
      clear();
      _identity = identity;
    }
    if (_ready != null && !_now().isBefore(_expires)) {
      final expired = _ready!;
      _ready = null;
      _release(expired);
    }
    if (_ready != null ||
        loading ||
        _delay != null ||
        _now().isBefore(_retryAt)) {
      return;
    }
    final ticket = _generation;
    _delay = Timer(delay, () async {
      _delay = null;
      loading = true;
      _record(drama.source, 'preload start episode=${episode.number}');
      notifyListeners();
      if (_closed || ticket != _generation) return;
      try {
        final repo = repository;
        final PlaybackPlan? plan;
        if (playbackScope.isNotEmpty && repo is PlaybackScopeRepository) {
          final offline = await SystemProxyMonitor.hasDefaultNetwork() == false;
          if (_closed || ticket != _generation) return;
          _requestStarted = true;
          plan = await repo.preloadScoped(
            drama,
            episode,
            playbackScope: playbackScope,
            quality: quality,
            online: online,
            offline: offline,
            queueManaged: queueManaged,
          );
        } else {
          _requestStarted = true;
          plan = await repo.preload(
            drama,
            episode,
            quality: quality,
            online: online,
            queueManaged: queueManaged,
          );
        }
        if (_closed || ticket != _generation) {
          if (plan != null) await repository.release(plan.session);
          return;
        }
        if (plan == null || plan.url.isEmpty) {
          if (plan != null && plan.session.isNotEmpty) _release(plan);
          throw AppFailure(tr('未取得预加载结果'));
        }
        final expires = deadlineFor(
          plan,
          _now().add(const Duration(minutes: 2)),
        );
        if (!expires.isAfter(_now())) {
          _release(plan);
          throw AppFailure(tr('下一集播放凭证即将过期'));
        }
        _ready = plan;
        _expires = expires;
        error = '';
        _record(
          drama.source,
          'preload ready episode=${episode.number} prefetched_bytes=${plan.prefetchedBytes} local=${plan.local}',
        );
      } catch (failure) {
        if (_closed || ticket != _generation) return;
        error = failure.toString();
        _record(
          drama.source,
          'preload failed episode=${episode.number} error=${failure.runtimeType}',
        );
        final retryAt = failure is AppFailure ? failure.retryAt : null;
        final now = _now();
        _retryAt = retryAt != null && retryAt.isAfter(now)
            ? retryAt
            : now.add(const Duration(seconds: 30));
      } finally {
        if (!_closed && ticket == _generation) {
          _requestStarted = false;
          loading = false;
          if (_handoff case final handoff?) {
            handoff.complete();
          } else {
            notifyListeners();
          }
        }
      }
    });
    notifyListeners();
  }

  Future<void>? beginHandoff(
    Drama drama,
    Episode episode, {
    required int quality,
    required bool online,
  }) {
    if (!loading ||
        handingOff ||
        _identity != _key(drama, episode, quality, online)) {
      return null;
    }
    final handoff = _handoff = Completer<void>();
    return handoff.future.timeout(
      const Duration(milliseconds: 500),
      onTimeout: () {
        if (identical(_handoff, handoff)) clear();
      },
    );
  }

  PlaybackPlan? take(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) {
    final result =
        _identity == _key(drama, episode, quality, online) &&
            _now().isBefore(_expires)
        ? _ready
        : null;
    if (result != null) _ready = null;
    clear();
    return result;
  }

  void pause() {
    if (loading || _delay != null) {
      _cancelPending();
      if (!_closed) notifyListeners();
    }
  }

  void _cancelPending() {
    _generation++;
    final handoff = _handoff;
    _handoff = null;
    if (handoff != null && !handoff.isCompleted) handoff.complete();
    _delay?.cancel();
    _delay = null;
    if (_requestStarted) {
      _requestStarted = false;
      unawaited(repository.cancelPreload().catchError((Object _) {}));
    }
    loading = false;
  }

  void clear() {
    if (_identity == null) return;
    _cancelPending();
    final old = _ready;
    _ready = null;
    _identity = null;
    _retryAt = DateTime(2000);
    error = '';
    if (old != null) _release(old);
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    clear();
    super.dispose();
  }
}
