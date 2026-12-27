import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';
import 'native_messages.dart';

const phoneEpisodeGroupSize = 30;
const wideEpisodeGroupSize = 50;

class DramaDetails extends ChangeNotifier {
  DramaDetails(this.repository, this.store, Drama drama)
    : _drama = repository.catalogUpdates.current(drama),
      _epoch = store.profileEpoch {
    store.addListener(_onStoreChanged);
    load();
  }
  final AppRepository repository;
  final LocalStore store;
  final int _epoch;
  Drama _drama;
  List<Episode> _episodes = const [];
  List<DramaSeason> _seasons = const [];
  String _warning = '';
  String? _error;
  String _errorCode = '';
  bool _loading = false;
  bool _seasonsLoaded = false;
  int _group = 0;
  int _groupSize = phoneEpisodeGroupSize;
  int _generation = 0;
  bool _disposed = false;

  Drama get drama => _drama;
  List<Episode> get episodes => _episodes;
  List<DramaSeason> get seasons => _seasons;
  String get warning => localizeNativeMessage(_warning);
  String? get error => _error;
  String get errorCode => _errorCode;
  bool get loading => _loading;
  bool get allowed =>
      store.profileEpoch == _epoch && store.allowsSource(_drama.source);
  WatchEntry? get watch => allowed ? store.watched(_drama.id) : null;
  int get resumeIndex => resumeEpisodeIndex(_episodes, watch);
  int? get currentIndex {
    final number = watch?.episode;
    final index = _episodes.indexWhere((episode) => episode.number == number);
    return index < 0 ? null : index;
  }

  int get groupSize => _groupSize;
  int get groupCount => (_episodes.length / _groupSize).ceil();
  int get group => _group;
  List<Episode> get groupEpisodes => episodesIn(_group);

  List<Episode> episodesIn(int group) =>
      _episodes.skip(group * _groupSize).take(_groupSize).toList();

  String groupLabel(int group) {
    final start = group * _groupSize;
    final end = (start + _groupSize).clamp(0, _episodes.length) - 1;
    return '${_episodes[start].number}-${_episodes[end].number}';
  }

  void setGroupSize(int size) {
    assert(size > 0);
    if (size == _groupSize) return;
    final resume = resumeIndex;
    final anchor = resume ~/ _groupSize == _group
        ? resume
        : _group * _groupSize;
    _groupSize = size;
    _group = anchor ~/ size;
    _notify();
  }

  void selectGroup(int group) {
    if (group == _group || group < 0 || group >= groupCount) return;
    _group = group;
    _notify();
  }

  Future<void> load() async {
    if (!allowed) return;
    final generation = ++_generation;
    _loading = true;
    _error = null;
    _errorCode = '';
    _notify();
    if (!_seasons.any((season) => season.drama.id == _drama.id)) {
      _seasonsLoaded = false;
      unawaited(_loadSeasons(generation));
    }
    try {
      final detail = await repository.detail(_drama);
      if (!_current(generation)) return;
      _drama = repository.catalogUpdates.current(_drama).merge(detail.drama);
      _episodes = detail.episodes;
      _warning = detail.warning;
      _group = groupCount == 0 ? 0 : resumeIndex ~/ _groupSize;
      _loading = false;
      _notify();
      repository.catalogUpdates.publish(_drama, retryCover: true);
      unawaited(store.refreshDrama(_drama).catchError((Object _) {}));
      unawaited(_supplement(generation));
    } catch (error) {
      if (!_current(generation)) return;
      _error = error is AppFailure ? error.message : error.toString();
      _errorCode = error is AppFailure ? error.code : '';
      _loading = false;
      _notify();
      repository.catalogUpdates.publish(_drama, retryCover: true);
    }
  }

  Future<void> _loadSeasons(int generation) async {
    try {
      final seasons = await repository.seasons(_drama);
      if (!_current(generation)) return;
      _seasons = seasons;
      _seasonsLoaded = true;
      _notify();
      _seedFollowSeasons();
    } catch (_) {}
  }

  void _seedFollowSeasons() {
    if (!_seasonsLoaded || !allowed) return;
    if (_seasons.isEmpty) {
      if (!SourceSite.byId(_drama.source).seasons ||
          !store.isFavorite(_drama.id)) {
        return;
      }
      final state = store.following(_drama.id);
      if (state == null ||
          (state.seasonsSeeded &&
              state.seasonsCataloged &&
              state.seriesCatalog.isEmpty)) {
        return;
      }
      unawaited(
        store
            .observeFollowSeasons(_drama.id, const [], baseline: true)
            .catchError((Object _) {}),
      );
      return;
    }
    final catalog = catalogFromDramaSeasons(_seasons);
    final targets = <String, List<DramaSeason>>{};
    for (final season in _seasons) {
      final id = season.drama.id;
      if (!store.isFavorite(id)) continue;
      final state = store.following(id);
      if (state == null) continue;
      if (!state.seasonsSeeded ||
          !state.seasonsCataloged ||
          !sameSeriesCatalog(state.seriesCatalog, catalog)) {
        targets[id] = _seasons;
      }
    }
    if (targets.isEmpty) return;
    unawaited(
      store
          .observeFollowSeasonsBatch(targets, baseline: true)
          .catchError((Object _) {}),
    );
  }

  void _onStoreChanged() {
    _seedFollowSeasons();
    _notify();
  }

  Future<void> selectSeason(DramaSeason season) async {
    if (!allowed || season.drama.id == _drama.id) return;
    _drama = repository.catalogUpdates.current(season.drama);
    _episodes = const [];
    _warning = '';
    _group = 0;
    _notify();
    await load();
  }

  Future<void> _supplement(int generation) async {
    try {
      final fresh = await repository.supplementMetadata(_drama);
      if (fresh == null || !_current(generation)) return;
      _drama = _drama.merge(fresh);
      _notify();
      repository.catalogUpdates.publish(_drama);
      await store.refreshDrama(_drama);
    } catch (_) {}
  }

  bool _current(int generation) =>
      !_disposed && generation == _generation && allowed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_onStoreChanged);
    super.dispose();
  }
}
