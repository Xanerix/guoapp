import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'diary_service.dart';
import 'local_store.dart';
import 'webdav_client.dart';
import 'webdav_sync_data.dart';

const _configKey = 'webdav.config';
const _lastSyncKey = 'webdav.lastSyncAt';
const _cacheKey = 'webdav.validator';

class WebDavSyncResult {
  const WebDavSyncResult({
    this.downloaded = false,
    this.uploaded = false,
    this.skipped = false,
  });

  final bool downloaded;
  final bool uploaded;
  final bool skipped;

  String get message {
    if (downloaded && uploaded) return tr('同步完成，已双向合并云端与本机记录');
    if (downloaded) return tr('同步完成，已拉取云端更新');
    if (uploaded) return tr('同步完成，已上传本机更新');
    return tr('同步完成，本机与云端已是最新');
  }
}

class WebDavSyncController extends ChangeNotifier {
  WebDavSyncController(
    this.store, {
    WebDavClient Function(WebDavConfig config)? clientFactory,
    DateTime Function()? clock,
    this.startDelay = const Duration(seconds: 2),
    this.debounceDelay = const Duration(seconds: 8),
    this.progressDelay = const Duration(minutes: 5),
    this.resumeCooldown = const Duration(seconds: 60),
  }) : _clientFactory =
           clientFactory ??
           ((config) => WebDavClient(config, preferences: store.preferences)),
       _clock = clock ?? DateTime.now,
       _knownEpoch = store.profileEpoch {
    _loadConfig();
    _controllers.add(this);
    store.addListener(_onStoreChanged);
    store.addSyncListener(_onSyncDataChanged);
    if (_canAutoSync) _schedule(startDelay);
  }

  static final _controllers = <WebDavSyncController>{};

  static Future<void> prepareForExit({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final active = <Future<void>>[];
    for (final controller in _controllers) {
      controller._closing = true;
      controller._cancelTimers();
      if (controller._active case final task?) active.add(task);
    }
    if (active.isNotEmpty) {
      try {
        await Future.wait(active).timeout(timeout);
      } on TimeoutException {
        DiaryService.add('[WebDAV] 退出等待超时');
      }
    }
  }

  static void cancelExit() {
    for (final controller in _controllers) {
      controller._closing = false;
      controller.onResumed();
    }
  }

  final LocalStore store;
  final WebDavClient Function(WebDavConfig config) _clientFactory;
  final DateTime Function() _clock;
  final Duration startDelay;
  final Duration debounceDelay;
  final Duration progressDelay;
  final Duration resumeCooldown;

  WebDavConfig _config = const WebDavConfig();
  DateTime? _lastSyncAt;
  String? _lastError;
  bool _syncing = false;
  bool _dirty = false;
  bool _disposed = false;
  bool _closing = false;
  bool _damaged = false;
  WebDavClient? _client;

  WebDavClient _clientFor(WebDavConfig config) {
    if (_client?.config != config) _client = _clientFactory(config);
    return _client!;
  }

  int _knownEpoch;
  int _localMutationSeq = 0;
  ({String etag, SyncSnapshot snapshot})? _baseline;
  Timer? _timer;
  Timer? _progressTimer;
  bool _flushPending = false;
  Future<void>? _active;

  WebDavConfig get config => _config;
  DateTime? get lastSyncAt => _lastSyncAt;
  String? get lastError => _lastError;
  bool get syncing => _syncing;
  bool get configured => _config.configured;
  bool get _canAutoSync =>
      !_disposed &&
      !_closing &&
      !_damaged &&
      !store.locked &&
      _config.configured &&
      _config.autoSync;

  void _loadConfig() {
    final raw = store.preferences.getString(_configKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _config = WebDavConfig.fromJson(Map<String, dynamic>.from(decoded));
        }
      } catch (_) {
        _config = const WebDavConfig();
      }
    }
    final lastMs = store.preferences.getInt(_lastSyncKey);
    if (lastMs != null && lastMs > 0) {
      _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(lastMs);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _onStoreChanged() {
    if (_disposed) return;
    if (store.profileEpoch == _knownEpoch) return;
    _knownEpoch = store.profileEpoch;
    _damaged = false;
    _lastError = null;
    _baseline = null;
    _dirty = false;
    _cancelTimers();
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  void _cancelTimers() {
    _timer?.cancel();
    _timer = null;
    _progressTimer?.cancel();
    _progressTimer = null;
    _flushPending = false;
  }

  void _onSyncDataChanged(SyncChange change) {
    if (_disposed) return;
    _localMutationSeq++;
    _dirty = true;
    if (!_canAutoSync) return;
    if (change == SyncChange.edit) {
      _schedule(debounceDelay);
    } else if (change == SyncChange.progress) {
      _progressTimer ??= Timer(progressDelay, () {
        _progressTimer = null;
        if (_dirty && _canAutoSync) unawaited(_autoSync());
      });
    }
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () {
      _timer = null;
      if (_canAutoSync) unawaited(_autoSync());
    });
  }

  void onResumed() {
    if (!_canAutoSync || _progressTimer != null) return;
    final last = _lastSyncAt;
    if (_dirty || last == null || _clock().difference(last) >= resumeCooldown) {
      unawaited(_autoSync());
    }
  }

  Future<void> onPaused() async {
    if (!_canAutoSync) return;
    final epoch = store.profileEpoch;
    await Future.microtask(store.waitForPendingWrites);
    if (!_canAutoSync || !_dirty || epoch != store.profileEpoch) return;
    _cancelTimers();
    await _autoSync();
  }

  Future<void> testConnection(WebDavConfig candidate) async {
    candidate.validate();
    await _clientFactory(candidate).testConnection();
  }

  Future<void> saveConfig(WebDavConfig next) async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    next.validate();
    final cleaned = next.copyWith(
      url: next.url.trim(),
      directory: next.directory.trim(),
    );
    await store.preferences.setString(_configKey, jsonEncode(cleaned.toJson()));
    _config = cleaned;
    _client = null;
    _damaged = false;
    _baseline = null;
    _lastError = null;
    _cancelTimers();
    await store.preferences.remove(_cacheKey);
    _notify();
  }

  Future<void> setAutoSync(bool enabled) async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    final next = _config.copyWith(autoSync: enabled);
    await store.preferences.setString(_configKey, jsonEncode(next.toJson()));
    _config = next;
    _cancelTimers();
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  Future<void> clearConfig() async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    _cancelTimers();
    _config = const WebDavConfig();
    _client = null;
    _damaged = false;
    _baseline = null;
    await store.preferences.remove(_configKey);
    await store.preferences.remove(_lastSyncKey);
    await store.preferences.remove(_cacheKey);
    _lastSyncAt = null;
    _lastError = null;
    _dirty = false;
    _notify();
  }

  Future<WebDavSyncResult> syncNow() => _runExclusive(_sync);

  bool _current(WebDavConfig config, int epoch) =>
      !_disposed &&
      !store.locked &&
      epoch == store.profileEpoch &&
      config == _config;

  String get _target => jsonEncode([
    _config.fileUri(_fileName(store.profile.id)).toString(),
    _config.username,
  ]);

  ({String etag, String fingerprint})? _validator() {
    final raw = store.preferences.getString(_cacheKey);
    if (raw == null) return null;
    try {
      if (jsonDecode(raw) case {
        'target': String target,
        'etag': String etag,
        'fingerprint': String fingerprint,
      } when target == _target) {
        return (etag: etag, fingerprint: fingerprint);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<void> _rememberRemote(String? etag, SyncSnapshot remote) async {
    if (etag == null || etag.isEmpty) {
      _baseline = null;
      await store.preferences.remove(_cacheKey);
      return;
    }
    _baseline = (etag: etag, snapshot: remote);
    final value = jsonEncode({
      'target': _target,
      'etag': etag,
      'fingerprint': remote.fingerprint,
    });
    if (store.preferences.getString(_cacheKey) != value) {
      await store.preferences.setString(_cacheKey, value);
    }
  }

  Future<void> pushOverwrite() => _runExclusive(() async {
    _requireReady();
    final config = _config;
    final epoch = store.profileEpoch;
    final fileName = _fileName(store.profile.id);
    final startSeq = _localMutationSeq;
    final snapshot = await store.exportSyncSnapshot();
    if (!_current(config, epoch)) throw StateError(tr('当前用户已变更，请重试'));
    final etag = await _clientFor(config).upload(fileName, snapshot.encode());
    if (!_current(config, epoch)) throw StateError(tr('当前用户已变更，请重试'));
    await _recordSuccess(startSeq, etag, snapshot);
    DiaryService.add('[WebDAV] 已用本机记录覆盖云端');
  });

  Future<void> pullOverwrite() => _runExclusive(() async {
    _requireReady();
    final config = _config;
    final epoch = store.profileEpoch;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final downloaded = await _clientFor(config).download(fileName);
    if (downloaded.notFound || downloaded.content == null) {
      throw WebDavException(tr('云端暂无当前用户的同步记录'));
    }
    final remote = downloaded.decodeSnapshot();
    final startSeq = _localMutationSeq;
    final applied = await store.applySyncSnapshot(
      remote,
      epoch: epoch,
      stillCurrent: () => _current(config, epoch),
    );
    if (!applied || !_current(config, epoch)) {
      throw StateError(tr('当前用户已变更，请重试'));
    }
    await _recordSuccess(startSeq, downloaded.etag, remote);
    DiaryService.add('[WebDAV] 已用云端记录覆盖本机');
  });

  Future<void> _autoSync() async {
    if (!_canAutoSync) return;
    if (_syncing) {
      _flushPending = true;
      return;
    }
    try {
      await _runExclusive(_sync);
    } catch (_) {}
  }

  void _requireReady() {
    if (store.locked) throw StateError(tr('当前用户已锁定，无法同步'));
    if (!_config.configured) throw StateError(tr('请先配置 WebDAV 服务器'));
  }

  Future<T> _runExclusive<T>(Future<T> Function() action) async {
    while (!_closing && _active != null) {
      await _active;
    }
    if (_disposed || _closing) throw StateError(tr('同步服务已关闭'));
    final config = _config;
    final epoch = store.profileEpoch;
    final completer = Completer<void>();
    _active = completer.future;
    _syncing = true;
    _notify();
    try {
      final result = await action();
      _lastError = null;
      return result;
    } catch (failure) {
      if (!_current(config, epoch)) rethrow;
      if (failure is WebDavDamagedFile) {
        _damaged = true;
        _cancelTimers();
        _baseline = null;
        await store.preferences.remove(_cacheKey);
      }
      _lastError = '$failure';
      final status = failure is WebDavException ? failure.statusCode : null;
      DiaryService.add(
        '[WebDAV] 同步失败：${failure.runtimeType}${status == null ? '' : ' HTTP $status'}',
        event: 'webdav.failure',
        level: 'error',
      );
      rethrow;
    } finally {
      _syncing = false;
      _active = null;
      completer.complete();
      _notify();
      final flush = _flushPending;
      _flushPending = false;
      if (_canAutoSync && _lastError == null) {
        if (flush) {
          unawaited(_autoSync());
        } else if (_dirty && _timer == null && _progressTimer == null) {
          _schedule(debounceDelay);
        }
      }
    }
  }

  Future<WebDavSyncResult> _sync() async {
    _requireReady();
    final config = _config;
    final epoch = store.profileEpoch;
    final fileName = _fileName(store.profile.id);
    final client = _clientFor(config);
    const skipped = WebDavSyncResult(skipped: true);

    String? rejectedEtag;
    var checkProperties = false;
    for (var attempt = 0; ; attempt++) {
      var local = await store.exportSyncSnapshot();
      if (!_current(config, epoch)) return skipped;
      var seq = _localMutationSeq;
      final validator = attempt == 0 ? _validator() : null;
      SyncSnapshot? baseline;
      if (validator != null) {
        if (_baseline?.etag == validator.etag) {
          baseline = _baseline!.snapshot;
        } else if (local.fingerprint == validator.fingerprint) {
          baseline = local;
        }
      }
      final propertyTag = checkProperties
          ? await client.propertyEtag(fileName)
          : null;
      if (!_current(config, epoch)) return skipped;
      final result = await client.download(
        fileName,
        ifNoneMatch: baseline == null ? null : validator?.etag,
      );
      if (!_current(config, epoch)) return skipped;
      if (_localMutationSeq != seq) {
        local = await store.exportSyncSnapshot();
        if (!_current(config, epoch)) return skipped;
        seq = _localMutationSeq;
      }
      if (result.notModified && baseline == null) {
        throw WebDavException(tr('云端同步文件格式无效'));
      }
      var etag = result.etag;
      if (result.notModified && local.fingerprint == validator!.fingerprint) {
        await _recordSuccess(seq, etag, local);
        return skipped;
      }
      final remote = result.notModified
          ? baseline!
          : result.notFound
          ? SyncSnapshot.empty()
          : result.decodeSnapshot();
      final merged = mergeSyncSnapshots(local, remote, now: _clock());
      final uploaded = result.notFound || merged.remoteChanged;
      if (uploaded) {
        final readTag = WebDavClient.writeEtag(etag);
        final match = result.notFound ? null : propertyTag ?? readTag;
        if (!result.notFound && match == null) {
          if (attempt != 0) {
            throw WebDavException(tr('无法确认 WebDAV 文件版本，已停止上传以避免覆盖云端记录'));
          }
          DiaryService.add('[WebDAV] GET 无可用版本，尝试 PROPFIND');
          checkProperties = true;
          continue;
        }
        try {
          etag = await client.upload(
            fileName,
            merged.merged.encode(),
            ifMatch: match,
            createOnly: result.notFound,
            preferPut:
                match != null && (match == rejectedEtag || match != readTag),
          );
        } on WebDavException catch (error) {
          final createConflict = result.notFound && error.statusCode == 409;
          if ((!createConflict && error.statusCode != 412) ||
              !_current(config, epoch)) {
            rethrow;
          }
          rejectedEtag = match;
          checkProperties = match != null;
          _dirty = true;
          _baseline = null;
          await store.preferences.remove(_cacheKey);
          if (attempt != 0) rethrow;
          continue;
        }
        if (!_current(config, epoch)) return skipped;
      }
      var downloaded = false;
      if (merged.localChanged) {
        downloaded = await store.applySyncSnapshot(
          merged.merged,
          epoch: epoch,
          stillCurrent: () =>
              _current(config, epoch) && seq == _localMutationSeq,
        );
        if (!_current(config, epoch)) return skipped;
      }
      await _recordSuccess(seq, etag, uploaded ? merged.merged : remote);
      if (downloaded || uploaded) {
        DiaryService.add('[WebDAV] 同步完成（拉取：$downloaded，上传：$uploaded）');
      }
      return WebDavSyncResult(downloaded: downloaded, uploaded: uploaded);
    }
  }

  Future<void> _recordSuccess(
    int seq,
    String? etag,
    SyncSnapshot remote,
  ) async {
    if (seq == _localMutationSeq) {
      _dirty = false;
      _cancelTimers();
    }
    final cache = _rememberRemote(etag, remote);
    final now = _clock();
    _lastSyncAt = now;
    _damaged = false;
    _lastError = null;
    await Future.wait([
      cache,
      store.preferences.setInt(_lastSyncKey, now.millisecondsSinceEpoch),
    ]);
  }

  static String _fileName(String profileId) => 'sync-$profileId.json';

  @override
  void dispose() {
    _controllers.remove(this);
    _disposed = true;
    _cancelTimers();
    store.removeListener(_onStoreChanged);
    store.removeSyncListener(_onSyncDataChanged);
    super.dispose();
  }
}
