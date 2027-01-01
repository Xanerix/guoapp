import 'app_language.dart';
import 'core_bridge.dart';
import 'models.dart';

class PlaybackLoader {
  PlaybackLoader(this.repository, {this.playbackScope = ''});

  static final _active = Expando<Object>();
  final AppRepository repository;
  final String playbackScope;
  Object? _request;
  bool _closed = false;

  Future<PlaybackPlan?> load(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool localOnly = false,
    bool online = false,
    bool offline = false,
  }) => _load(() async {
    if (localOnly && !online) {
      final plan = await repository.localPlayback(drama, episode);
      if (plan == null || !plan.local) {
        throw AppFailure(tr('本地视频不可用，请重新下载或选择在线播放。'), code: 'local_media');
      }
      return plan;
    }
    final repo = repository;
    if (playbackScope.isNotEmpty && repo is PlaybackScopeRepository) {
      return repo.resolveScoped(
        drama,
        episode,
        playbackScope: playbackScope,
        quality: quality,
        online: online,
        offline: offline,
      );
    }
    return online
        ? repo.resolveOnline(drama, episode, quality: quality)
        : repo.resolve(drama, episode, quality: quality);
  });

  Future<PlaybackPlan?> fallback(PlaybackPlan current) =>
      _load(() => repository.fallback(current));

  Future<PlaybackPlan?> use(PlaybackPlan prepared) async {
    var claimed = false;
    try {
      return await _load(() async {
        claimed = true;
        return prepared;
      });
    } finally {
      if (!claimed) await repository.release(prepared.session);
    }
  }

  Future<PlaybackPlan?> _load(Future<PlaybackPlan> Function() resolve) async {
    if (_closed) {
      return null;
    }
    final replacing = _active[repository] != null;
    final request = Object();
    _active[repository] = _request = request;
    bool current() => identical(_active[repository], request);
    try {
      if (replacing) {
        await repository.cancelPlayback();
        if (!current()) return null;
      }
      final plan = await resolve();
      if (!current()) {
        await repository.release(plan.session);
        return null;
      }
      return plan;
    } catch (_) {
      if (!current()) return null;
      rethrow;
    } finally {
      if (current()) _active[repository] = null;
      if (identical(_request, request)) _request = null;
    }
  }

  Future<void> close() async {
    _closed = true;
    if (_request == null || !identical(_active[repository], _request)) return;
    _active[repository] = _request = null;
    await repository.cancelPlayback();
  }
}
