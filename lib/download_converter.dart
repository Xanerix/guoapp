import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;

import 'core_bridge.dart';
import 'diary_service.dart';
import 'download_export.dart';
import 'download_overview.dart';
import 'media_pipeline.dart';
import 'models.dart';

class _Conversion {
  _Conversion(this.executor);

  final MediaExecutor executor;
  double progress = 0;
  bool cancelled = false;
  bool finishing = false;

  void cancel() {
    if (cancelled || finishing) return;
    cancelled = true;
    unawaited(executor.cancel());
  }
}

class DownloadConverter extends ChangeNotifier {
  DownloadConverter(
    this.repository,
    this.downloads, {
    MediaExecutor Function()? createExecutor,
  }) : _createExecutor = createExecutor ?? FFmpegExecutor.new,
       _limit = downloads.store.conversionConcurrency {
    downloads.addListener(_sync);
    downloads.store.addListener(_updateLimit);
    if (Platform.isIOS) {
      _lifecycle = AppLifecycleListener(onPause: _suspend, onResume: _resume);
    }
    _sync();
  }

  final AppRepository repository;
  final DownloadOverview downloads;
  final MediaExecutor Function() _createExecutor;
  final _running = <String, _Conversion>{};
  int _limit;
  AppLifecycleListener? _lifecycle;
  final _skipped = <String>{};
  final _danmakuQueue = <({DownloadJob job, int durationMs})>[];
  bool _cachingDanmaku = false;
  bool _suspended = false, _disposed = false;

  double? progressOf(String id) => _running[id]?.progress;

  void _updateLimit() {
    final limit = downloads.store.conversionConcurrency;
    if (_limit == limit) return;
    _limit = limit;
    _sync();
  }

  static List<String> arguments(DownloadConversion work) => [
    if (work.key.isNotEmpty) ...['-decryption_key', work.key],
    if (path.extension(work.input).toLowerCase() == '.m3u8') ...[
      '-allowed_extensions',
      'ALL',
      '-extension_picky',
      '0',
    ],
    '-i',
    work.input,
    '-map',
    '0:v:0?',
    '-map',
    '0:a:0?',
    '-c',
    'copy',
    '-movflags',
    '+faststart',
    work.output,
  ];

  void _sync() {
    if (_disposed) return;
    final pending = downloads.pending;
    final converting = {
      for (final job in pending)
        if (job.converting) job.id,
    };
    _skipped.retainAll(converting);
    for (final entry in _running.entries) {
      if (!converting.contains(entry.key)) entry.value.cancel();
    }
    if (_suspended || _running.length >= _limit) return;
    var started = false;
    for (final job in pending) {
      if (_running.length >= _limit) break;
      if (!job.converting ||
          _running.containsKey(job.id) ||
          _skipped.contains(job.id)) {
        continue;
      }
      final task = _Conversion(_createExecutor());
      _running[job.id] = task;
      started = true;
      unawaited(_convert(job, task));
    }
    if (started) notifyListeners();
  }

  Future<void> _convert(DownloadJob job, _Conversion task) async {
    final id = job.id;
    var result = 'failed';
    var durationMs = 0;
    var claimed = false;
    var saved = false;
    try {
      final work = await repository.beginConversion(id);
      claimed = true;
      if (task.cancelled) return;
      final duration = await _duration(task.executor, work.input);
      if (task.cancelled) return;
      await task.executor.run(
        arguments(work),
        duration: duration,
        progress: (value) {
          if (_disposed ||
              task.cancelled ||
              task.finishing ||
              _running[id] != task) {
            return;
          }
          task.progress = value;
          notifyListeners();
        },
      );
      if (task.cancelled) return;
      final outputProbe = await task.executor.probe(work.output);
      if (task.cancelled) return;
      verifyMediaDuration(outputProbe, duration);
      final resolvedDuration = outputProbe.duration > 0
          ? outputProbe.duration
          : duration;
      if (resolvedDuration.isFinite && resolvedDuration > 0) {
        durationMs = (resolvedDuration * 1000).round();
      }
      result = 'done';
    } catch (error) {
      if (!claimed) {
        _skipped.add(id);
      } else if (!task.cancelled) {
        DiaryService.add(
          '[下载] 第 ${job.episode.number} 集转换失败：${error.runtimeType}',
          source: job.drama.source,
        );
      }
    } finally {
      task.finishing = true;
      if (claimed) {
        if (task.cancelled) result = 'cancel';
        try {
          await repository.finishConversion(id, result, durationMs: durationMs);
          saved = result == 'done';
        } catch (error) {
          DiaryService.add(
            '[下载] 第 ${job.episode.number} 集保存处理结果失败：${error.runtimeType}',
            source: job.drama.source,
          );
        }
        if (!task.cancelled) _skipped.add(id);
      }
      if (!_disposed) await downloads.refresh();
      _running.remove(id);
      if (!_disposed) {
        notifyListeners();
        _sync();
      }
    }
    if (saved &&
        !_disposed &&
        downloads.jobs.any((job) => job.id == id && job.completed)) {
      final autoDeletes =
          Platform.isAndroid &&
          downloads.store.autoExport &&
          downloads.store.deleteAfterAutoExport;
      if (!autoDeletes &&
          downloads.store.downloadPreferences.downloadDanmaku &&
          SourceSite.byId(job.drama.source).danmaku) {
        _enqueueDanmakuCache(job, durationMs);
      }
      await _export(job);
    }
  }

  void _enqueueDanmakuCache(DownloadJob job, int durationMs) {
    if (_disposed || _danmakuQueue.any((entry) => entry.job.id == job.id)) {
      return;
    }
    _danmakuQueue.add((job: job, durationMs: durationMs));
    if (!_cachingDanmaku) unawaited(_drainDanmakuQueue());
  }

  Future<void> _drainDanmakuQueue() async {
    _cachingDanmaku = true;
    var updated = false;
    try {
      while (!_disposed && _danmakuQueue.isNotEmpty) {
        final entry = _danmakuQueue.removeAt(0);
        try {
          await repository.cacheDownloadDanmaku(
            entry.job.id,
            durationMs: entry.durationMs,
          );
          updated = true;
        } catch (error) {
          DiaryService.add(
            '[下载] 第 ${entry.job.episode.number} 集弹幕缓存失败：${error.runtimeType}',
            source: entry.job.drama.source,
          );
        }
      }
    } finally {
      _cachingDanmaku = false;
    }
    if (updated && !_disposed) await downloads.refresh();
  }

  Future<void> _export(DownloadJob job) async {
    if (!Platform.isAndroid || !downloads.store.autoExport || _disposed) return;
    try {
      await exportDownload(
        repository,
        job,
        delete: downloads.store.deleteAfterAutoExport,
      );
    } catch (error) {
      DiaryService.add(
        '[下载] 第 ${job.episode.number} 集导出失败：${error.runtimeType}',
        source: job.drama.source,
      );
    }
    if (!_disposed) await downloads.refresh();
  }

  Future<double> _duration(MediaExecutor executor, String input) async {
    try {
      return (await executor.probe(input)).duration;
    } catch (_) {
      return 0;
    }
  }

  void _suspend() {
    _suspended = true;
    for (final task in _running.values) {
      task.cancel();
    }
  }

  void _resume() {
    _suspended = false;
    _sync();
  }

  @override
  void dispose() {
    _disposed = true;
    _danmakuQueue.clear();
    downloads.removeListener(_sync);
    downloads.store.removeListener(_updateLimit);
    _lifecycle?.dispose();
    _suspend();
    super.dispose();
  }
}
