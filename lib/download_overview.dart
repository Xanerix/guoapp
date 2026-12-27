import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'download_collections.dart';
import 'local_store.dart';
import 'models.dart';

class _DownloadSnapshot {
  _DownloadSnapshot(this.jobs) {
    DownloadJob? firstActive;
    for (final job in jobs) {
      if (job.completed) {
        completed++;
        completedBytes += job.bytes;
      } else if (job.active || job.converting) {
        active++;
        if (job.active) firstActive ??= job;
        if (job.state == 'downloading') current ??= job;
      } else if (job.state == 'removing') {
        removing = true;
      }
    }
    current ??= firstActive;
  }

  final List<DownloadJob> jobs;
  int active = 0;
  int completed = 0;
  int completedBytes = 0;
  bool removing = false;
  DownloadJob? current;
  late final counts = downloadCounts(jobs);
  late final pending = List<DownloadJob>.unmodifiable(pendingDownloads(jobs));
  late final groups = List<DownloadedDrama>.unmodifiable(
    downloadedDramas(jobs),
  );

  bool matches(List<DownloadJob> other) {
    if (identical(jobs, other)) return true;
    if (jobs.length != other.length) return false;
    for (var i = 0; i < jobs.length; i++) {
      if (!jobs[i].sameSnapshot(other[i])) return false;
    }
    return true;
  }
}

class DownloadOverview extends ChangeNotifier {
  DownloadOverview(this.repository, this.store, {this.interval = _interval}) {
    store.addListener(_sync);
    repository.addDownloadListener(_onDownloadsChanged);
    _sync();
  }

  static const _interval = Duration(seconds: 2);
  final AppRepository repository;
  final LocalStore store;
  final Duration interval;
  Timer? _timer;
  int? _epoch;
  String? _sourcesKey;
  int _request = 0;
  Future<void>? _inFlight;
  bool _refreshQueued = false;
  bool _foreground = true;
  int _watchers = 0;
  bool _disposed = false;
  var _snapshot = _DownloadSnapshot(const []);

  bool get available => store.canDownload && repository.supportsDownloads;
  bool get polling => _timer?.isActive ?? false;
  List<DownloadJob> get jobs => _snapshot.jobs;
  int get active => _snapshot.active;
  int get completed => _snapshot.completed;
  int get completedBytes => _snapshot.completedBytes;
  DownloadJob? get current => _snapshot.current;
  List<DownloadJob> get pending => _snapshot.pending;
  List<DownloadedDrama> get groups => _snapshot.groups;
  ({int pending, int downloaded}) get counts => _snapshot.counts;

  bool get _hasActiveWork => active > 0 || _snapshot.removing;

  bool get _shouldPoll =>
      !_disposed &&
      available &&
      (_hasActiveWork || (_foreground && _watchers > 0));

  void setForeground(bool foreground) {
    if (_disposed || _foreground == foreground) return;
    _foreground = foreground;
    _updateTimer();
    if (foreground && available) {
      unawaited(refresh());
    }
  }

  void watch() {
    if (_disposed) return;
    _watchers++;
    _updateTimer();
    if (_foreground && available) {
      unawaited(refresh());
    }
  }

  void unwatch() {
    if (_watchers > 0) _watchers--;
    _updateTimer();
  }

  void _onDownloadsChanged() {
    if (!_disposed && available) unawaited(refresh());
  }

  void _updateTimer() {
    if (_shouldPoll) {
      _timer ??= Timer.periodic(interval, (_) {
        if (_inFlight == null) unawaited(refresh());
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _sync() {
    if (!available) {
      _stop();
      return;
    }
    final sourcesKey = [for (final site in store.sources) site.id].join(',');
    if (_epoch != store.profileEpoch) {
      _epoch = store.profileEpoch;
      _sourcesKey = sourcesKey;
      _request++;
      _inFlight = null;
      _refreshQueued = false;
      _replace(const []);
      _updateTimer();
      unawaited(refresh());
      return;
    }
    if (_sourcesKey != sourcesKey) {
      _sourcesKey = sourcesKey;
      unawaited(refresh());
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _epoch = null;
    _sourcesKey = null;
    _request++;
    _inFlight = null;
    _refreshQueued = false;
    _replace(const []);
  }

  void _replace(List<DownloadJob> jobs) {
    if (_snapshot.matches(jobs)) return;
    _snapshot = _DownloadSnapshot(jobs);
    if (!_disposed) notifyListeners();
  }

  Future<void> refresh() async {
    if (_disposed || !available) return;
    if (_inFlight != null) {
      _refreshQueued = true;
      await _inFlight;
      final followUp = _inFlight;
      if (followUp != null) await followUp;
      return;
    }
    final completer = Completer<void>();
    _inFlight = completer.future;
    try {
      do {
        _refreshQueued = false;
        final request = _request;
        try {
          final jobs = await repository.downloads();
          if (!_disposed && request == _request) _replace(jobs);
        } catch (_) {}
        if (!_disposed && request == _request) _updateTimer();
      } while (!_disposed &&
          available &&
          _refreshQueued &&
          identical(_inFlight, completer.future));
    } finally {
      if (identical(_inFlight, completer.future)) _inFlight = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    store.removeListener(_sync);
    repository.removeDownloadListener(_onDownloadsChanged);
    super.dispose();
  }
}
