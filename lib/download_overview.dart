import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'local_store.dart';
import 'models.dart';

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
  List<DownloadJob> _jobs = const [];
  String _lastSignature = '';

  bool get available => store.canDownload && repository.supportsDownloads;
  bool get polling => _timer?.isActive ?? false;
  List<DownloadJob> get jobs => _jobs;
  int get active => _jobs.where((job) => job.active || job.converting).length;
  int get completed => _jobs.where((job) => job.completed).length;
  int get completedBytes => _jobs
      .where((job) => job.completed)
      .fold(0, (total, job) => total + job.bytes);
  DownloadJob? get current =>
      _jobs.where((job) => job.state == 'downloading').firstOrNull ??
      _jobs.where((job) => job.active).firstOrNull;

  bool get _hasActiveWork =>
      active > 0 || _jobs.any((job) => job.state == 'removing');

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

  static String _signature(List<DownloadJob> jobs) => [
    for (final job in jobs)
      '${job.id}|${job.state}|${job.progress}|${job.bytes}|${job.total}|'
          '${job.actualQuality}|${job.error}|${job.drama.title}|'
          '${job.revision}|${job.danmakuCached}|${job.danmakuCount}',
  ].join('\n');

  void _replace(List<DownloadJob> jobs) {
    if (identical(jobs, _jobs)) return;
    final nextSignature = _signature(jobs);
    if (nextSignature == _lastSignature) return;
    _lastSignature = nextSignature;
    _jobs = jobs;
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
