import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'local_store.dart';
import 'models.dart';
import 'native_messages.dart';

class DownloadBatchResult {
  const DownloadBatchResult({
    this.completed = const [],
    this.failures = const {},
  });
  final List<String> completed;
  final Map<String, String> failures;
  factory DownloadBatchResult.fromJson(Map<String, dynamic> data) =>
      DownloadBatchResult(
        completed: (data['completed'] as List? ?? [])
            .whereType<String>()
            .toList(),
        failures: (data['failures'] as Map? ?? {}).map(
          (key, value) => MapEntry('$key', localizeNativeMessage('$value')),
        ),
      );
}

const downloadBatchSize = 500;

class DownloadFill {
  const DownloadFill(
    this.detail,
    this.episodes, {
    required this.missing,
    required this.skippedVip,
  });
  final DramaDetail detail;
  final List<Episode> episodes;
  final int missing;
  final int skippedVip;
}

class DownloadedDrama {
  DownloadedDrama(this.drama, this.episodes, this.pending);
  final Drama drama;
  final List<DownloadJob> episodes;
  final int pending;
  int get bytes => episodes.fold(0, (total, job) => total + job.bytes);
}

bool _listed(DownloadJob job) => job.state != 'removing';

({int pending, int downloaded}) downloadCounts(Iterable<DownloadJob> jobs) {
  var pending = 0;
  final downloaded = <String>{};
  for (final job in jobs) {
    if (job.completed) {
      downloaded.add(job.drama.id);
    } else if (_listed(job)) {
      pending++;
    }
  }
  return (pending: pending, downloaded: downloaded.length);
}

List<DownloadJob> pendingDownloads(Iterable<DownloadJob> jobs) =>
    [
      for (final job in jobs)
        if (!job.completed && _listed(job)) job,
    ]..sort((a, b) {
      final order = a.created.compareTo(b.created);
      return order != 0 ? order : a.episode.number.compareTo(b.episode.number);
    });

List<DownloadedDrama> downloadedDramas(Iterable<DownloadJob> jobs) {
  final completed = <String, List<DownloadJob>>{};
  final pending = <String, int>{};
  for (final job in jobs) {
    final id = job.drama.id;
    if (job.completed) {
      (completed[id] ??= []).add(job);
    } else if (_listed(job)) {
      pending[id] = (pending[id] ?? 0) + 1;
    }
  }
  final groups = [
    for (final rows in completed.values)
      (
        rows: rows,
        latest: rows.reduce((a, b) => b.created > a.created ? b : a),
      ),
  ]..sort((a, b) => b.latest.created.compareTo(a.latest.created));
  return [
    for (final (:latest, :rows) in groups)
      DownloadedDrama(
        latest.drama,
        rows..sort((a, b) => a.episode.number.compareTo(b.episode.number)),
        pending[latest.drama.id] ?? 0,
      ),
  ];
}

List<SourceSite> downloadSources(Iterable<DownloadJob> jobs) {
  final ids = {for (final job in jobs) job.drama.source};
  return [
    for (final site in SourceSite.values)
      if (ids.contains(site.id)) site,
  ];
}

({Set<int> downloaded, Set<int> downloading}) downloadMarks(
  Iterable<DownloadJob> jobs,
  String drama,
) => (
  downloaded: {
    for (final job in jobs)
      if (job.drama.id == drama && job.completed) job.episode.number,
  },
  downloading: {
    for (final job in jobs)
      if (job.drama.id == drama && !job.completed && _listed(job))
        job.episode.number,
  },
);

Future<int> enqueueEpisodes(
  AppRepository repository,
  LocalStore store,
  DramaDetail detail,
  List<Episode> episodes,
) async {
  final quality = store.downloadPreferences.quality;
  var added = 0;
  for (var offset = 0; offset < episodes.length; offset += downloadBatchSize) {
    added += await repository.enqueueDownloads(
      detail,
      episodes.sublist(
        offset,
        min(offset + downloadBatchSize, episodes.length),
      ),
      quality: quality,
    );
  }
  return added;
}

Future<DownloadBatchResult> controlDownloadJobs(
  AppRepository repository,
  String command,
  List<String> ids,
) async {
  final completed = <String>[];
  final failures = <String, String>{};
  for (var offset = 0; offset < ids.length; offset += downloadBatchSize) {
    final chunk = ids.sublist(
      offset,
      min(offset + downloadBatchSize, ids.length),
    );
    try {
      final result = await repository.controlDownloadBatch(command, chunk);
      completed.addAll(result.completed);
      failures.addAll(result.failures);
    } catch (error) {
      failures.addAll({for (final id in chunk) id: error.toString()});
    }
  }
  return DownloadBatchResult(completed: completed, failures: failures);
}

class DownloadCollectionUpdater extends ChangeNotifier {
  DownloadCollectionUpdater(this.repository, this.store)
    : _epoch = store.profileEpoch;
  final AppRepository repository;
  final LocalStore store;
  final int _epoch;
  bool _disposed = false;
  bool _stop = false;
  bool busy = false;
  String status = '';
  String? error;
  int added = 0;

  bool get valid =>
      !_disposed && store.canDownload && store.profileEpoch == _epoch;
  void _check(String source) {
    if (!valid || _stop || !store.allowsSource(source)) {
      throw AppFailure(tr('更新已停止；已加入的任务保留'));
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void cancel() {
    _stop = true;
  }

  Future<DownloadFill> inspect(Drama drama, Iterable<DownloadJob> jobs) async {
    void allowed() {
      if (!valid || !store.allowsSource(drama.source)) {
        throw AppFailure(tr('当前用户无法下载此剧'));
      }
    }

    allowed();
    final fresh = await repository.detail(drama);
    allowed();
    if (fresh.drama.id != drama.id || fresh.drama.source != drama.source) {
      throw AppFailure(tr('剧集信息不匹配，请重试'));
    }
    final detail = DramaDetail(drama.merge(fresh.drama), fresh.episodes);
    if (detail.episodes.isEmpty) throw AppFailure(tr('暂未取得分集，请更新资料后重试'));
    repository.catalogUpdates.publish(detail.drama);
    await store.refreshDrama(detail.drama);
    allowed();
    final includeVip = store.downloadPreferences.includeVip;
    final known = {
      for (final job in jobs)
        if (job.drama.id == drama.id && _listed(job) && job.state != 'failed')
          job.episode.number,
    };
    final all = {
      for (final episode in detail.episodes) episode.number: episode,
    }.values;
    final missing = [
      for (final episode in all)
        if (!known.contains(episode.number)) episode,
    ];
    return DownloadFill(
      detail,
      [
        for (final episode in all)
          if (includeVip || !episode.vip) episode,
      ],
      missing: missing.where((episode) => includeVip || !episode.vip).length,
      skippedVip: includeVip
          ? 0
          : missing.where((episode) => episode.vip).length,
    );
  }

  Future<void> fill(DownloadFill plan) async {
    final drama = plan.detail.drama;
    final detail = plan.detail;
    final episodes = plan.episodes;
    if (busy || !valid) return;
    busy = true;
    _stop = false;
    error = null;
    added = 0;
    _notify();
    try {
      final preferences = store.downloadPreferences;
      for (var offset = 0; offset < episodes.length; offset += 500) {
        _check(drama.source);
        status = tr('正在补齐 {0} · {1}/{2} 集', [
          drama.title,
          min(offset + 500, episodes.length),
          episodes.length,
        ]);
        _notify();
        added += await repository.updateDownloadCollection(
          detail,
          episodes.sublist(offset, min(offset + 500, episodes.length)),
          quality: preferences.quality,
        );
      }
      _check(drama.source);
      status = added == 0 ? tr('没有需要补齐的集') : tr('已加入下载 {0} 集', [added]);
    } catch (value) {
      error = value.toString();
    } finally {
      busy = false;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stop = true;
    super.dispose();
  }
}
