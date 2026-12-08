import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'follow_list.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';

class FollowRefreshResult {
  const FollowRefreshResult({
    required this.checked,
    required this.updated,
    required this.failed,
    this.cancelled = false,
  });

  final int checked;
  final int updated;
  final int failed;
  final bool cancelled;
}

typedef _FollowTask = ({
  Drama drama,
  bool detail,
  bool seasons,
  List<Drama> seasonSiblings,
});

typedef _UpdateSnapshot = ({int newEpisodes, Set<String> unreadSeasons});

class FollowUpdater extends ChangeNotifier {
  FollowUpdater(
    this.repository,
    this.store, {
    this.startDelay = const Duration(seconds: 8),
    this.interval = const Duration(minutes: 30),
    this.recheck = const Duration(hours: 6),
    this.seasonRecheck = const Duration(hours: 24),
    this.seedDelay = const Duration(seconds: 4),
    this.limit = 20,
    DateTime Function()? clock,
  }) : _epoch = store.profileEpoch,
       _clock = clock ?? DateTime.now;

  static const _maxBackoffShift = 3;
  static const _maxSeasonFailureShift = 2;
  static const _checkFlushBatch = 5;
  static const _never = 0;

  final AppRepository repository;
  final LocalStore store;
  final Duration startDelay;
  final Duration interval;
  final Duration recheck;
  final Duration seasonRecheck;
  final Duration seedDelay;
  final int limit;
  final DateTime Function() _clock;
  final int _epoch;
  Timer? _timer;
  Timer? _pendingTrigger;
  Set<String> _seenFavoriteIds = const {};
  bool _listening = false;
  Future<void>? _backgroundTask;
  Future<FollowRefreshResult>? _manualTask;
  bool _cancelBackground = false;
  bool _manualRunning = false;
  bool _cancelManual = false;
  int _manualCompleted = 0;
  int _manualTotal = 0;
  bool _disposed = false;

  bool get supportsRefresh => repository.supportsSourceManagement;
  bool get manualRefreshing => _manualRunning;
  int get manualCompleted => _manualCompleted;
  int get manualTotal => _manualTotal;

  bool get _valid =>
      !_disposed && !store.locked && _epoch == store.profileEpoch;

  void start() {
    if (_timer != null || !repository.supportsSourceManagement || !_valid) {
      return;
    }
    _seenFavoriteIds = {for (final drama in store.favorites) drama.id};
    store.addListener(_onStoreChanged);
    _listening = true;
    _timer = Timer(startDelay, () {
      _timer = Timer.periodic(interval, (_) => _tick());
      _tick();
    });
  }

  void trigger({Duration delay = Duration.zero}) {
    if (!repository.supportsSourceManagement || !_valid || _manualRunning) {
      return;
    }
    if (delay <= Duration.zero) {
      _pendingTrigger?.cancel();
      _pendingTrigger = null;
      _tick();
      return;
    }
    if (_pendingTrigger?.isActive == true) return;
    _pendingTrigger = Timer(delay, () {
      _pendingTrigger = null;
      _tick();
    });
  }

  void cancelRefresh() {
    if (!_manualRunning || _cancelManual) return;
    _cancelManual = true;
    _notify();
  }

  void _onStoreChanged() {
    if (!_valid) return;
    final current = store.favorites;
    final ids = {for (final drama in current) drama.id};
    final addedUnseeded = current.any((drama) {
      if (_seenFavoriteIds.contains(drama.id) ||
          store.isIncognito(drama.source) ||
          !SourceSite.byId(drama.source).seasons) {
        return false;
      }
      final state = store.following(drama.id);
      return state == null || !state.seasonsSeeded;
    });
    _seenFavoriteIds = ids;
    if (addedUnseeded) trigger(delay: seedDelay);
  }

  void _tick() {
    if (_manualRunning || !_valid) return;
    unawaited(run().catchError((Object _) {}));
  }

  bool _needsDetail(Drama drama, FollowCheck? check, DateTime now) {
    if (const {'finished', 'completed'}.contains(drama.releaseStatus)) {
      return false;
    }
    if (check == null || check.checkedAt.millisecondsSinceEpoch == _never) {
      return true;
    }
    return !now.isBefore(
      check.checkedAt.add(
        recheck * (1 << min(check.failures, _maxBackoffShift)),
      ),
    );
  }

  bool _needsSeasons(Drama drama, FollowCheck? check, DateTime now) {
    if (!SourceSite.byId(drama.source).seasons) return false;
    final checkedAt = check?.seasonsCheckedAt;
    if (checkedAt == null) return true;
    final failures = check!.seasonFailures;
    if (failures > 0) {
      return !now.isBefore(
        checkedAt.add(
          recheck * (1 << min(failures - 1, _maxSeasonFailureShift)),
        ),
      );
    }
    final state = store.following(drama.id);
    if (state != null && (!state.seasonsCataloged || !state.seasonsSeeded)) {
      return true;
    }
    return !now.isBefore(checkedAt.add(seasonRecheck));
  }

  Map<String, String> _seriesRoots(List<Drama> follows) {
    final parent = <String, String>{for (final drama in follows) drama.id: drama.id};
    String find(String id) {
      final p = parent[id] ?? id;
      if (p == id) return id;
      final root = find(p);
      parent[id] = root;
      return root;
    }

    void union(String a, String b) {
      final ra = find(a);
      final rb = find(b);
      if (ra != rb) parent[rb] = ra;
    }

    for (final drama in follows) {
      final catalog = store.following(drama.id)?.seriesCatalog ?? const [];
      if (catalog.length < 2) continue;
      final sameSource = [
        for (final entry in catalog)
          if (entry.id.startsWith('${drama.source}:')) entry,
      ];
      if (sameSource.length < 2 ||
          !sameSource.any((entry) => entry.id == drama.id)) {
        continue;
      }
      for (final entry in sameSource) {
        parent.putIfAbsent(entry.id, () => entry.id);
        union(drama.id, entry.id);
      }
    }
    return {for (final drama in follows) drama.id: find(drama.id)};
  }

  List<_FollowTask> _plan(
    Map<String, FollowCheck> checks, {
    required bool force,
    String? source,
  }) {
    final now = _clock();
    final never = DateTime.fromMillisecondsSinceEpoch(_never);
    final follows = store.favorites;
    final roots = _seriesRoots(follows);

    DateTime oldest(Drama drama, bool detail, bool seasons) {
      final check = checks[drama.id];
      final detailAt = detail ? (check?.checkedAt ?? never) : null;
      final seasonAt = seasons ? (check?.seasonsCheckedAt ?? never) : null;
      if (detailAt == null) return seasonAt ?? never;
      if (seasonAt == null) return detailAt;
      return detailAt.isBefore(seasonAt) ? detailAt : seasonAt;
    }

    final candidates = <({
      Drama drama,
      bool detail,
      bool seasons,
      int priority,
      DateTime at,
    })>[];
    for (final drama in follows) {
      if (store.isIncognito(drama.source)) continue;
      if (source != null && source.isNotEmpty && drama.source != source) {
        continue;
      }
      final check = checks[drama.id];
      final detail = force
          ? !const {'finished', 'completed'}.contains(drama.releaseStatus)
          : _needsDetail(drama, check, now);
      final seasons = force
          ? SourceSite.byId(drama.source).seasons
          : _needsSeasons(drama, check, now);
      if (!detail && !seasons) continue;
      final state = store.following(drama.id);
      final unseeded = seasons && (state == null || !state.seasonsSeeded);
      candidates.add((
        drama: drama,
        detail: detail,
        seasons: seasons,
        priority: unseeded ? 0 : 1,
        at: oldest(drama, detail, seasons),
      ));
    }

    if (!force) {
      candidates.sort((a, b) {
        final byPriority = a.priority.compareTo(b.priority);
        return byPriority != 0 ? byPriority : a.at.compareTo(b.at);
      });
    }

    final tasks = <_FollowTask>[];
    final seasonOwner = <String, List<Drama>>{};
    for (final item in candidates) {
      var needSeasons = item.seasons;
      List<Drama> siblings = const [];
      if (needSeasons) {
        final root = roots[item.drama.id] ?? item.drama.id;
        final existing = seasonOwner[root];
        if (existing != null) {
          existing.add(item.drama);
          needSeasons = false;
        } else {
          siblings = <Drama>[];
          seasonOwner[root] = siblings;
        }
      }
      if (!item.detail && !needSeasons) continue;
      tasks.add((
        drama: item.drama,
        detail: item.detail,
        seasons: needSeasons,
        seasonSiblings: siblings,
      ));
    }
    return force ? tasks : tasks.take(limit).toList();
  }

  Map<String, _UpdateSnapshot> _snapshotUpdates(String? source) {
    final favoriteIds = {for (final drama in store.favorites) drama.id};
    final snapshots = <String, _UpdateSnapshot>{};
    for (final drama in store.favorites) {
      if (store.isIncognito(drama.source)) continue;
      if (source != null && source.isNotEmpty && drama.source != source) {
        continue;
      }
      final state = store.following(drama.id);
      snapshots[drama.id] = (
        newEpisodes: state?.newEpisodes ?? 0,
        unreadSeasons: {
          for (final notice in state?.unreadSeasons ?? const <SeriesSeasonNotice>[])
            if (!favoriteIds.contains(notice.id) &&
                store.watched(notice.id) == null)
              notice.id,
        },
      );
    }
    return snapshots;
  }

  int _countNewUpdates(Map<String, _UpdateSnapshot> before, String? source) {
    final after = _snapshotUpdates(source);
    final follows = [
      for (final drama in store.favorites)
        if (!store.isIncognito(drama.source) &&
            (source == null || source.isEmpty || drama.source == source))
          drama,
    ];
    final entries = groupFollowedDramas(
      follows,
      stateOf: store.following,
      watchOf: store.watched,
    );
    var updated = 0;
    for (final entry in entries) {
      final hasNew = entry.followedDramas.any((drama) {
        final prev = before[drama.id];
        final curr = after[drama.id];
        if (curr == null) return false;
        if (prev == null) {
          return curr.newEpisodes > 0 || curr.unreadSeasons.isNotEmpty;
        }
        return curr.newEpisodes > prev.newEpisodes ||
            curr.unreadSeasons.any((id) => !prev.unreadSeasons.contains(id));
      });
      if (hasNew) updated++;
    }
    return updated;
  }

  Future<({int checked, int failed, bool cancelled})> _execute(
    List<_FollowTask> initialTasks,
    Map<String, FollowCheck> checks, {
    required bool force,
    required bool Function() isCancelled,
  }) async {
    final queue = List<_FollowTask>.of(initialTasks);
    final coveredSeasons = <String, List<DramaSeason>>{};
    final never = DateTime.fromMillisecondsSinceEpoch(_never);
    var checked = 0;
    var failed = 0;
    var dirtyChecks = false;
    var sinceCheckSave = 0;
    var index = 0;
    try {
      while (index < queue.length) {
        if (!_valid || isCancelled()) break;
        final task = queue[index++];
        final drama = task.drama;
        var check = checks[drama.id] ?? FollowCheck(never);
        var taskFailed = false;
        if (task.detail) {
          try {
            final updated = await repository.followCheck(drama, force: force);
            check = check.withDetail(_clock());
            if (_valid) await store.refreshDramas([updated]);
          } catch (_) {
            check = check.withDetail(_clock(), failures: check.failures + 1);
            taskFailed = true;
          }
        }
        if (!_valid || isCancelled()) {
          if (task.detail) {
            checks[drama.id] = check;
            dirtyChecks = true;
          }
          break;
        }
        if (task.seasons) {
          final cached = coveredSeasons[drama.id];
          if (cached != null) {
            check = check.withSeasons(_clock());
            if (_valid) {
              await store.observeFollowSeasonsBatch({drama.id: cached});
            }
          } else {
            try {
              final fetched = await repository.followSeasons(
                drama,
                force: force,
              );
              final now = _clock();
              check = check.withSeasons(now);
              final fetchedIds = <String>{};
              final batch = <String, List<DramaSeason>>{drama.id: fetched};
              for (final item in fetched) {
                final id = item.drama.id;
                if (id.isEmpty) continue;
                fetchedIds.add(id);
                coveredSeasons[id] = fetched;
                if (id != drama.id && store.isFavorite(id)) {
                  batch[id] = fetched;
                  checks[id] = (checks[id] ?? FollowCheck(never)).withSeasons(
                    now,
                  );
                }
              }
              if (_valid) await store.observeFollowSeasonsBatch(batch);
              for (final sibling in task.seasonSiblings) {
                if (!fetchedIds.contains(sibling.id)) {
                  queue.add((
                    drama: sibling,
                    detail: false,
                    seasons: true,
                    seasonSiblings: const [],
                  ));
                  if (force) _manualTotal++;
                }
              }
            } catch (_) {
              check = check.withSeasons(
                _clock(),
                failures: check.seasonFailures + 1,
              );
              taskFailed = true;
            }
          }
        }
        checks[drama.id] = check;
        dirtyChecks = true;
        sinceCheckSave++;
        checked++;
        if (taskFailed) failed++;
        if (force) {
          _manualCompleted = checked;
          _notify();
        }
        if (sinceCheckSave >= _checkFlushBatch && _valid) {
          await store.saveFollowChecks(checks, epoch: _epoch);
          dirtyChecks = false;
          sinceCheckSave = 0;
        }
      }
    } finally {
      if (dirtyChecks && _valid) {
        await store.saveFollowChecks(checks, epoch: _epoch);
      }
    }
    return (
      checked: checked,
      failed: failed,
      cancelled: isCancelled() || !_valid,
    );
  }

  Future<void> run() {
    if (_backgroundTask != null) return _backgroundTask!;
    if (_manualRunning || !_valid) return Future.value();
    _cancelBackground = false;
    final task = _runBackground();
    _backgroundTask = task;
    return task.whenComplete(() {
      if (identical(_backgroundTask, task)) _backgroundTask = null;
    });
  }

  Future<void> _runBackground() async {
    final checks = store.followChecks;
    final tasks = _plan(checks, force: false);
    if (tasks.isEmpty) return;
    await _execute(
      tasks,
      checks,
      force: false,
      isCancelled: () => _cancelBackground,
    );
  }

  Future<FollowRefreshResult> refresh({String? source}) {
    if (_manualTask != null) return _manualTask!;
    if (!_valid) {
      return Future.value(
        const FollowRefreshResult(checked: 0, updated: 0, failed: 0),
      );
    }
    final task = _runManual(source: source);
    _manualTask = task;
    return task.whenComplete(() {
      if (identical(_manualTask, task)) _manualTask = null;
    });
  }

  Future<FollowRefreshResult> _runManual({String? source}) async {
    _manualRunning = true;
    _cancelManual = false;
    _manualCompleted = 0;
    _manualTotal = 0;
    _notify();
    try {
      final background = _backgroundTask;
      if (background != null) {
        _cancelBackground = true;
        await background.catchError((Object _) {});
      }
      if (!_valid || _cancelManual) {
        return const FollowRefreshResult(
          checked: 0,
          updated: 0,
          failed: 0,
          cancelled: true,
        );
      }
      final checks = store.followChecks;
      final tasks = _plan(checks, force: true, source: source);
      if (tasks.isEmpty) {
        return const FollowRefreshResult(checked: 0, updated: 0, failed: 0);
      }
      _manualTotal = tasks.length;
      _notify();
      final before = _snapshotUpdates(source);
      final summary = await _execute(
        tasks,
        checks,
        force: true,
        isCancelled: () => _cancelManual,
      );
      final updated = _valid ? _countNewUpdates(before, source) : 0;
      return FollowRefreshResult(
        checked: summary.checked,
        updated: updated,
        failed: summary.failed,
        cancelled: summary.cancelled,
      );
    } finally {
      _manualRunning = false;
      _cancelManual = false;
      _manualCompleted = 0;
      _manualTotal = 0;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelBackground = true;
    _cancelManual = true;
    _timer?.cancel();
    _pendingTrigger?.cancel();
    if (_listening) {
      store.removeListener(_onStoreChanged);
      _listening = false;
    }
    super.dispose();
  }
}
