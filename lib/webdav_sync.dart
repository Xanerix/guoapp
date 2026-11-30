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
    this.resumeCooldown = const Duration(seconds: 60),
  }) : _clientFactory = clientFactory ?? WebDavClient.new,
       _clock = clock ?? DateTime.now,
       _knownEpoch = store.profileEpoch {
    _loadConfig();
    store.addListener(_onStoreChanged);
    store.addSyncListener(_onSyncDataChanged);
    if (_canAutoSync) _schedule(startDelay);
  }

  final LocalStore store;
  final WebDavClient Function(WebDavConfig config) _clientFactory;
  final DateTime Function() _clock;
  final Duration startDelay;
  final Duration debounceDelay;
  final Duration resumeCooldown;

  WebDavConfig _config = const WebDavConfig();
  DateTime? _lastSyncAt;
  String? _lastError;
  bool _syncing = false;
  bool _dirty = false;
  bool _disposed = false;
  int _knownEpoch;
  int _localMutationSeq = 0;
  String? _etag;
  String? _etagProfile;
  Timer? _timer;
  Future<void>? _active;

  WebDavConfig get config => _config;
  DateTime? get lastSyncAt => _lastSyncAt;
  String? get lastError => _lastError;
  bool get syncing => _syncing;
  bool get configured => _config.configured;
  bool get _canAutoSync =>
      !_disposed && !store.locked && _config.configured && _config.autoSync;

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
    _etag = null;
    _etagProfile = null;
    _dirty = false;
    _timer?.cancel();
    _timer = null;
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  void _onSyncDataChanged(bool immediate) {
    if (_disposed) return;
    _localMutationSeq++;
    _dirty = true;
    if (immediate && _canAutoSync) {
      _schedule(debounceDelay);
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
    if (!_canAutoSync) return;
    final last = _lastSyncAt;
    if (_dirty || last == null || _clock().difference(last) >= resumeCooldown) {
      unawaited(_autoSync());
    }
  }

  void onPaused() {
    if (!_canAutoSync || !_dirty) return;
    _timer?.cancel();
    _timer = null;
    unawaited(_autoSync());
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
    _etag = null;
    _etagProfile = null;
    _lastError = null;
    _timer?.cancel();
    _timer = null;
    _notify();
  }

  Future<void> setAutoSync(bool enabled) async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    final next = _config.copyWith(autoSync: enabled);
    await store.preferences.setString(_configKey, jsonEncode(next.toJson()));
    _config = next;
    _timer?.cancel();
    _timer = null;
    if (_canAutoSync) _schedule(startDelay);
    _notify();
  }

  Future<void> clearConfig() async {
    if (store.locked || !store.profile.admin) {
      throw StateError(tr('仅管理员可以修改 WebDAV 设置'));
    }
    _timer?.cancel();
    _timer = null;
    await store.preferences.remove(_configKey);
    await store.preferences.remove(_lastSyncKey);
    _config = const WebDavConfig();
    _lastSyncAt = null;
    _lastError = null;
    _etag = null;
    _etagProfile = null;
    _dirty = false;
    _notify();
  }

  Future<WebDavSyncResult> syncNow() => _runExclusive(() => _sync(manual: true));

  Future<void> pushOverwrite() => _runExclusive(() async {
    _requireReady();
    final config = _config;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final startSeq = _localMutationSeq;
    final snapshot = await store.exportSyncSnapshot();
    final etag = await _clientFactory(config).upload(fileName, snapshot.encode());
    _etag = etag;
    _etagProfile = profileId;
    if (_localMutationSeq == startSeq) _dirty = false;
    await _recordSuccess();
    DiaryService.add('[WebDAV] 已用本机记录覆盖云端（$fileName）');
  });

  Future<void> pullOverwrite() => _runExclusive(() async {
    _requireReady();
    final config = _config;
    final epoch = store.profileEpoch;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final downloaded = await _clientFactory(config).download(fileName);
    if (downloaded.notFound || downloaded.content == null) {
      throw WebDavException(tr('云端暂无当前用户的同步记录'));
    }
    final remote = SyncSnapshot.decode(downloaded.content!);
    final applied = await store.applySyncSnapshot(remote, epoch: epoch);
    if (!applied) throw StateError(tr('当前用户已变更，请重试'));
    _etag = downloaded.etag;
    _etagProfile = profileId;
    _dirty = false;
    await _recordSuccess();
    DiaryService.add('[WebDAV] 已用云端记录覆盖本机（$fileName）');
  });

  Future<void> _autoSync() async {
    if (_syncing || !_canAutoSync) return;
    try {
      await _runExclusive(() => _sync(manual: false));
    } catch (_) {}
  }

  void _requireReady() {
    if (store.locked) throw StateError(tr('当前用户已锁定，无法同步'));
    if (!_config.configured) throw StateError(tr('请先配置 WebDAV 服务器'));
  }

  Future<T> _runExclusive<T>(Future<T> Function() action) async {
    while (_active != null) {
      await _active;
      if (_disposed) throw StateError(tr('同步服务已关闭'));
    }
    final completer = Completer<void>();
    _active = completer.future;
    _syncing = true;
    _notify();
    try {
      final result = await action();
      _lastError = null;
      return result;
    } catch (failure) {
      _lastError = '$failure';
      DiaryService.add('[WebDAV] 同步失败：$failure');
      rethrow;
    } finally {
      _syncing = false;
      _active = null;
      completer.complete();
      _notify();
      if (_dirty && _canAutoSync && _timer == null && _lastError == null) {
        _schedule(debounceDelay);
      }
    }
  }

  Future<WebDavSyncResult> _sync({required bool manual}) async {
    _requireReady();
    final config = _config;
    final epoch = store.profileEpoch;
    final profileId = store.profile.id;
    final fileName = _fileName(profileId);
    final client = _clientFactory(config);
    final startSeq = _localMutationSeq;

    final canConditional =
        !manual && !_dirty && _etag != null && _etagProfile == profileId;
    final remoteResult = await client.download(
      fileName,
      ifNoneMatch: canConditional ? _etag : null,
    );
    if (remoteResult.notModified) {
      _etag = remoteResult.etag ?? _etag;
      _etagProfile = profileId;
      await _recordSuccess();
      return const WebDavSyncResult(skipped: true);
    }

    final local = await store.exportSyncSnapshot();
    if (store.locked || store.profileEpoch != epoch) {
      return const WebDavSyncResult(skipped: true);
    }
    final remote = remoteResult.notFound
        ? SyncSnapshot.empty()
        : SyncSnapshot.decode(remoteResult.content!);
    final merged = mergeSyncSnapshots(local, remote, now: _clock());

    var downloaded = false;
    var uploaded = false;
    if (merged.localChanged) {
      final applied = await store.applySyncSnapshot(merged.merged, epoch: epoch);
      if (!applied) return const WebDavSyncResult(skipped: true);
      downloaded = true;
    }
    if (remoteResult.notFound || merged.remoteChanged) {
      final newEtag = await client.upload(fileName, merged.merged.encode());
      _etag = newEtag;
      _etagProfile = profileId;
      uploaded = true;
    } else {
      _etag = remoteResult.etag;
      _etagProfile = profileId;
    }

    if (_localMutationSeq == startSeq) _dirty = false;
    await _recordSuccess();
    if (downloaded || uploaded) {
      DiaryService.add(
        '[WebDAV] 同步完成（$fileName，拉取：$downloaded，上传：$uploaded）',
      );
    }
    return WebDavSyncResult(downloaded: downloaded, uploaded: uploaded);
  }

  Future<void> _recordSuccess() async {
    final now = _clock();
    _lastSyncAt = now;
    _lastError = null;
    await store.preferences.setInt(_lastSyncKey, now.millisecondsSinceEpoch);
  }

  static String _fileName(String profileId) => 'sync-$profileId.json';

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    store.removeListener(_onStoreChanged);
    store.removeSyncListener(_onSyncDataChanged);
    super.dispose();
  }
}
