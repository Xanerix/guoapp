import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'app_language.dart';
import 'native_messages.dart';
import 'models.dart';
import 'module_updates.dart';
import 'danmaku_models.dart';
import 'background_downloads.dart';
import 'local_store.dart';
import 'ranking_models.dart';
import 'cover_decoder.dart';
import 'catalog_updates.dart';
import 'download_collections.dart';
import 'resource_settings.dart';
import 'diary_service.dart';
import 'app_update.dart';
import 'source_account.dart';
import 'slider_captcha_solver.dart';
import 'source_modules.dart';

typedef _NativeRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _DartRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _NativeFree = Void Function(Pointer<Utf8>);
typedef _DartFree = void Function(Pointer<Utf8>);
typedef _NativeSymbols = ({
  DynamicLibrary library,
  _DartRequest request,
  _DartFree free,
});

final _hex32Pattern = RegExp(r'^[0-9a-f]{32}$');

_NativeSymbols? _nativeSymbols;

DynamicLibrary _openNativeLibrary() {
  if (Platform.isAndroid) {
    return DynamicLibrary.open('libduanju_core.so');
  }
  if (Platform.isLinux) {
    final bundled = path.join(
      path.dirname(Platform.resolvedExecutable),
      'lib',
      'libduanju_core.so',
    );
    return DynamicLibrary.open(
      File(bundled).existsSync() ? bundled : 'libduanju_core.so',
    );
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open(
      path.join(path.dirname(Platform.resolvedExecutable), 'duanju_core.dll'),
    );
  }
  if (Platform.isIOS || Platform.isMacOS) {
    return DynamicLibrary.process();
  }
  throw UnsupportedError(tr('当前支持 Android、iOS、Windows、macOS 和 Linux'));
}

_NativeSymbols _resolveNativeSymbols() {
  final cached = _nativeSymbols;
  if (cached != null) return cached;
  final library = _openNativeLibrary();
  final request = library.lookupFunction<_NativeRequest, _DartRequest>(
    'DuanjuRequest',
  );
  final free = library.lookupFunction<_NativeFree, _DartFree>(
    'DuanjuFree',
    isLeaf: true,
  );
  return _nativeSymbols = (library: library, request: request, free: free);
}

String _nativeRequest(String body) {
  final symbols = _resolveNativeSymbols();
  final input = body.toNativeUtf8();
  Pointer<Utf8> output = nullptr;
  try {
    output = symbols.request(input);
    if (output == nullptr) {
      throw StateError(tr('本地核心没有返回结果'));
    }
    return output.toDartString();
  } finally {
    malloc.free(input);
    if (output != nullptr) {
      symbols.free(output);
    }
  }
}

Map<String, dynamic> _stringMap(Object? value) => value is Map<String, dynamic>
    ? value
    : Map<String, dynamic>.from(value as Map);

abstract final class _NativeWorkers {
  static const _maxIdle = 8;
  static final _idle = <SendPort>[];
  static final _pending = <int, (Completer<Map<String, dynamic>>, SendPort)>{};
  static ReceivePort? _inbox;
  static var _nextId = 0;

  static SendPort _ensureInbox() {
    final existing = _inbox;
    if (existing != null) return existing.sendPort;
    final port = _inbox = ReceivePort();
    port.listen((message) {
      final (id, result, error, stack) =
          message as (int, Map<String, dynamic>?, Object?, StackTrace?);
      final entry = _pending.remove(id);
      if (entry == null) return;
      final (completer, worker) = entry;
      if (_idle.length < _maxIdle) {
        _idle.add(worker);
      } else {
        worker.send(null);
      }
      if (error != null) {
        completer.completeError(error, stack);
      } else {
        completer.complete(result!);
      }
    });
    return port.sendPort;
  }

  static Future<Map<String, dynamic>> request(String body) async {
    final inbox = _ensureInbox();
    final worker = _idle.isNotEmpty ? _idle.removeLast() : await _spawn();
    final id = ++_nextId;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = (completer, worker);
    worker.send((id, body, inbox));
    return completer.future;
  }

  static Future<SendPort> _spawn() async {
    final ready = ReceivePort();
    await Isolate.spawn(_serve, ready.sendPort);
    return await ready.first as SendPort;
  }

  static void _serve(SendPort ready) {
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    requests.listen((message) {
      if (message == null) return requests.close();
      final (id, body, reply) = message as (int, String, SendPort);
      try {
        reply.send((
          id,
          jsonDecode(_nativeRequest(body)) as Map<String, dynamic>,
          null,
          null,
        ));
      } catch (error, stack) {
        try {
          reply.send((id, null, error, stack));
        } catch (_) {
          reply.send((id, null, RemoteError('$error', '$stack'), stack));
        }
      }
    });
  }
}

class AppFailure implements Exception {
  AppFailure(this.rawMessage, {this.code = '', this.retryAt}) : _native = false;

  AppFailure.fromNative(Map<String, dynamic> response)
    : _native = true,
      rawMessage = response['error'] as String? ?? tr('读取失败，请重试'),
      code = response['code'] as String? ?? '',
      retryAt = switch (response['retryAt']) {
        String value => DateTime.tryParse(value),
        _ => null,
      };

  final DateTime? retryAt;
  final String rawMessage;
  final bool _native;
  final String code;
  String get message =>
      _native ? localizeNativeMessage(rawMessage) : rawMessage;
  @override
  String toString() => message;
}

String rawFailureMessage(Object failure) =>
    failure is AppFailure ? failure.rawMessage : failure.toString();

class CoverAsset {
  const CoverAsset.file(this.path) : bytes = null;
  const CoverAsset.memory(this.bytes) : path = null;
  final String? path;
  final Uint8List? bytes;
}

abstract class AppRepository {
  Future<void> syncIncognito(String mode, {bool clear = false}) async {}
  Future<void> resetNetwork() async {}
  Future<void> recordVideoDiagnostic(
    String message, {
    String source = '',
  }) async {
    DiaryService.add('[Video] $message', source: source);
  }

  Future<ResourceSettings> resourceSettings() async => const ResourceSettings();
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async => throw AppFailure(tr('当前环境不支持资源设置'));
  final catalogUpdates = CatalogUpdates();
  final _downloadListeners = <VoidCallback>[];
  void addDownloadListener(VoidCallback listener) =>
      _downloadListeners.add(listener);
  void removeDownloadListener(VoidCallback listener) =>
      _downloadListeners.remove(listener);
  void notifyDownloadsChanged() {
    for (final listener in List.of(_downloadListeners)) {
      listener();
    }
  }

  Future<void> cancelPreload() async {}
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool queueManaged = false,
  }) async => null;
  Future<List<CastDevice>> castDevices() async =>
      throw AppFailure(tr('当前环境不支持投屏'));
  Future<void> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
  }) async => throw AppFailure(tr('当前环境不支持投屏'));
  Future<CastStatus> castStatus() async => throw AppFailure(tr('当前环境不支持投屏'));
  Future<void> castControl(String command, {double position = 0}) async {}
  Future<void> cancelDanmaku() async {}
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async => throw AppFailure(tr('当前环境不支持弹幕'));
  Future<void> cancelCatalog() async {}
  Future<void> cancelSuggestions() async {}
  Future<void> cancelRecommendations() async {}
  Future<Drama?> supplementMetadata(Drama drama) async => null;
  Future<List<DramaSeason>> seasons(Drama drama) async => const [];
  Future<Drama> followCheck(Drama drama, {bool force = false}) async =>
      (await detail(drama)).drama;
  Future<List<DramaSeason>> followSeasons(
    Drama drama, {
    bool force = false,
  }) async => seasons(drama);
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async => throw AppFailure(tr('当前环境不支持推荐'));
  Future<List<RankingBoard>> rankingBoards() async => const [];
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async => throw AppFailure(tr('当前环境不支持榜单'));
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => [CatalogCategory.all];
  bool get supportsSourceManagement => false;
  Future<List<SourceModule>> modules() async => const [];
  Future<ModuleStore> moduleIndex({String indexUrl = ''}) async =>
      throw AppFailure(tr('当前环境不支持模块仓库'));
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    String indexUrl = '',
    String revision = '',
    bool bundled = false,
  }) async => throw AppFailure(tr('当前环境不支持安装模块'));
  Future<String> installModule(
    String token, {
    bool allowSourceChange = false,
  }) async => throw AppFailure(tr('当前环境不支持安装模块'));
  Future<void> uninstallModule(String id) async =>
      throw AppFailure(tr('当前环境不支持卸载模块'));
  late final bundledUpdates = BundledUpdateScheduler(updateBundledModules);
  Future<List<BundledUpdate>> updateBundledModules() async => const [];
  Map<String, int> missingSourceDownloads() => const {};
  Future<List<String>> suggestions(String source, String query) async =>
      const [];
  Future<Map<String, dynamic>> storage() async => {};
  Future<String> downloadDirectory() async =>
      (await storage())['directory'] as String? ?? '';
  Future<({String path, String reason})> moveDownloads(
    String directory,
  ) async => throw AppFailure(tr('当前环境不支持迁移'));
  Future<int> workLease(String id, String command) async => 0;
  Future<int> cacheBytes() async => 0;
  Future<void> clearCache() async => throw AppFailure(tr('当前环境不支持清理缓存'));
  Future<List<String>> deleteAllData() async =>
      throw AppFailure(tr('当前环境不支持删除数据'));
  bool get supportsDownloads => false;
  Future<List<DownloadJob>> downloads() async => [];
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async => throw AppFailure(tr('当前环境不支持下载'));
  Future<void> controlDownloads(String command, {String id = ''}) async {}
  Future<DownloadConversion> beginConversion(String id) async =>
      throw AppFailure(tr('当前环境不支持处理下载'));
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {}
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async =>
      throw AppFailure(tr('当前环境不支持缓存弹幕'));
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    final completed = <String>[], failures = <String, String>{};
    for (final id in ids.toSet()) {
      try {
        await controlDownloads(command, id: id);
        completed.add(id);
      } catch (error) {
        failures[id] = error.toString();
      }
    }
    return DownloadBatchResult(completed: completed, failures: failures);
  }

  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) => enqueueDownloads(detail, episodes, quality: quality);
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      null;
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => resolve(drama, episode, quality: quality);
  Future<AppUpdate?> checkUpdate(String version) async => null;
  Future<String> resolveUpdateDownload(String url) async => url;
  Future<void> reportUsage(String version) async {}
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      true;
  Future<SourceAccount> sourceAccount(String source) async =>
      const SourceAccount();
  Future<SliderCaptcha> sourceAccountCaptcha(String source) async =>
      throw AppFailure(tr('当前版本不支持登录此站源'));
  Future<SourceAccount> sourceAccountLogin(
    String source,
    Map<String, Object?> payload,
  ) async => throw AppFailure(tr('当前版本不支持登录此站源'));
  Future<SourceAccount> sourceAccountLogout(String source) async =>
      const SourceAccount();
  Future<String> installId() async => '';
  Future<SourceAccount> ensureGuestSourceAccount(String source) async =>
      sourceAccount(source);
  Future<void> initialize();
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  });
  Future<CatalogPage> cached(String source, {String category = ''});
  Future<CatalogPage> cachedForTagSearch(String source) => cached(source);
  Future<CoverAsset> cover(Drama drama, {bool force = false});
  bool coverCached(Drama drama) => false;
  String? knownCover(Drama drama) => null;
  CoverAsset? cachedCover(Drama drama) => null;
  void forgetCover(Drama drama) {}
  Future<DramaDetail> detail(Drama drama);
  Future<PlaybackPlan> resolve(Drama drama, Episode episode, {int quality = 0});
  Future<PlaybackPlan> fallback(PlaybackPlan current);
  Future<void> cancelPlayback();
  Future<void> release(String session);
}

abstract interface class PlaybackScopeRepository implements AppRepository {
  Future<PlaybackPlan> resolveScoped(
    Drama drama,
    Episode episode, {
    required String playbackScope,
    int quality = 0,
    bool online = false,
    bool offline = false,
  });
  Future<PlaybackPlan?> preloadScoped(
    Drama drama,
    Episode episode, {
    required String playbackScope,
    int quality = 0,
    bool online = false,
    bool offline = false,
    bool queueManaged = false,
  });
  Future<void> releasePlaybackScope(String playbackScope);
  Future<bool> playbackNetworkBlocked(String session);
}

class NativeRepository extends AppRepository
    implements PlaybackScopeRepository {
  static final _coverDecoder = CoverDecoder();
  static final _coverPaths = <String, String>{};
  static final _memoryCovers = <String, Uint8List>{};
  static final _coverInflight = <String, Future<CoverAsset>>{};
  NativeRepository({this.background = false, this.nativeRequest});
  final bool background;
  @visibleForTesting
  final Future<Map<String, dynamic>> Function(String body)? nativeRequest;
  LocalStore? access;
  final _readOwner = DateTime.now().microsecondsSinceEpoch.toString();
  int _readSequence = 0;
  final _activeReads = <String, int>{};
  bool _initialized = false;

  void _adminPermission() {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可修改本机资源设置'));
    }
  }

  @override
  Future<ResourceSettings> resourceSettings() async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({'action': 'resourceSettings'}),
    );
  }

  @override
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({
        'action': 'saveResourceSettings',
        'settings': settings.toJson(),
      }),
    );
  }

  Future<Map<String, dynamic>> _read(
    String scope,
    Map<String, dynamic> input,
  ) async {
    final sequence = ++_readSequence;
    _activeReads[scope] = sequence;
    try {
      return await _call({
        ...input,
        'session': '$_readOwner:$scope',
        'sequence': sequence,
      });
    } finally {
      if (_activeReads[scope] == sequence) _activeReads.remove(scope);
    }
  }

  Future<void> _cancelReads(String prefix) async {
    final reads = _activeReads.entries
        .where((entry) => entry.key.startsWith(prefix))
        .toList();
    await Future.wait(
      reads.map((entry) async {
        try {
          await _call({
            'action': 'cancelRead',
            'session': '$_readOwner:${entry.key}',
            'sequence': entry.value,
          });
        } catch (_) {}
      }),
    );
  }

  @override
  Future<void> cancelDanmaku() => _cancelReads('danmaku');

  @override
  Future<void> cancelPreload() => _cancelReads('preload');

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
    bool queueManaged = false,
  }) => preloadScoped(
    drama,
    episode,
    playbackScope: '',
    quality: quality,
    online: online,
    queueManaged: queueManaged,
  );

  @override
  Future<PlaybackPlan?> preloadScoped(
    Drama drama,
    Episode episode, {
    required String playbackScope,
    int quality = 0,
    bool online = false,
    bool offline = false,
    bool queueManaged = false,
  }) async => PlaybackPlan.fromJson(
    await _read('preload', {
      'action': 'preload',
      'playbackScope': playbackScope,
      'offline': offline,
      if (queueManaged) 'queueManaged': true,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'force': online || access?.canDownload == false,
    }),
  );

  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async {
    if (!plan.hasDanmaku) {
      throw AppFailure(tr('本集暂不支持弹幕'));
    }
    return DanmakuPage.fromJson(
      await _read('danmaku', {
        'action': 'danmaku',
        'playbackSession': plan.session,
        'startMs': startMs,
        'durationMs': durationMs,
      }),
      episodeId: plan.danmakuId,
      startMs: startMs,
      durationMs: durationMs,
    );
  }

  @override
  Future<List<CastDevice>> castDevices() async {
    final result = await _call({'action': 'cast', 'command': 'discover'});
    return [
      for (final row in (result['items'] as List? ?? []).whereType<Map>())
        (id: row['id'] as String? ?? '', name: row['name'] as String? ?? ''),
    ];
  }

  @override
  Future<void> castPlay(
    CastDevice device,
    Drama drama,
    Episode episode, {
    int quality = 0,
    double position = 0,
  }) async {
    await _call({
      'action': 'cast',
      'command': 'play',
      'device': device.id,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'startMs': (position * 1000).round(),
    });
  }

  @override
  Future<CastStatus> castStatus() async {
    final result = await _call({'action': 'cast', 'command': 'status'});
    return (
      state: result['state'] as String? ?? 'stopped',
      position: intValue(result['positionMs']) / 1000,
      duration: intValue(result['durationMs']) / 1000,
    );
  }

  @override
  Future<void> castControl(String command, {double position = 0}) async {
    await _call({
      'action': 'cast',
      'command': command,
      'startMs': (position * 1000).round(),
    });
  }

  @override
  Future<void> cancelCatalog() => _cancelReads('catalog-');
  @override
  Future<void> cancelSuggestions() => _cancelReads('suggestions');
  @override
  Future<void> cancelRecommendations() => _cancelReads('recommendations-');

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) async {
    _authorize(source, browse: true);
    final result = await _read('recommendations-$source-$genre', {
      'action': 'recommendations',
      'source': source,
      'category': genre,
      'command': more ? 'more' : '',
      'force': force,
    });
    _ingestCoverPaths(result['coverPaths']);
    return CatalogPage.fromJson(result);
  }

  @override
  Future<Drama?> supplementMetadata(Drama drama) async {
    if (!SourceSite.byId(drama.source).metadata) return null;
    final result = await _read('metadata', {
      'action': 'metadata',
      'drama': drama.toJson(),
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<Drama> followCheck(Drama drama, {bool force = false}) async {
    _authorize(drama.source);
    final result = await _call({
      'action': 'followCheck',
      'drama': drama.toJson(),
      if (force) 'force': true,
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  Future<List<DramaSeason>> followSeasons(
    Drama drama, {
    bool force = false,
  }) async {
    _authorize(drama.source);
    final result = await _call({
      'action': 'followSeasons',
      'drama': drama.toJson(),
      if (force) 'force': true,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        DramaSeason.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  bool get supportsSourceManagement => true;

  @override
  Future<List<RankingBoard>> rankingBoards() async {
    if (access != null && !access!.locked && !access!.canBrowse) {
      return const [];
    }
    final result = await _call({'action': 'rankingBoards'});
    return [
          for (final row in result['items'] as List? ?? [])
            RankingBoard.fromJson(Map<String, dynamic>.from(row as Map)),
        ]
        .where(
          (board) =>
              SourceSite.isAvailable(board.source) &&
              (access?.allowsSource(board.source) ?? true),
        )
        .toList();
  }

  @override
  Future<RankingPage> rankings(
    RankingBoard board, {
    int page = 1,
    bool force = false,
  }) async {
    _authorize(board.source, browse: true);
    final result = await _call({
      'action': 'rankings',
      'board': board.id,
      'page': page,
      'force': force,
    });
    _ingestCoverPaths(result['coverPaths']);
    return RankingPage.fromJson(result);
  }

  void _authorize(String source, {bool download = false, bool browse = false}) {
    if (!SourceSite.isAvailable(source)) {
      throw AppFailure(tr('当前版本不包含此站源'));
    }
    if (access == null) return;
    if (access!.locked ||
        !access!.allowsSource(source) ||
        download && !access!.canDownload ||
        browse && !access!.canBrowse) {
      throw AppFailure(tr('当前用户没有此操作权限'));
    }
  }

  void _downloadPermission() {
    if (access != null && (access!.locked || !access!.canDownload)) {
      throw AppFailure(tr('当前用户仅支持在线观看'));
    }
  }

  @override
  Future<List<String>> suggestions(String source, String query) async {
    _authorize(source, browse: true);
    final result = await _read('suggestions', {
      'action': 'suggestions',
      'source': source,
      'query': query,
    });
    return (result['items'] as List? ?? []).whereType<String>().toList();
  }

  @override
  Future<String> downloadDirectory() async {
    _downloadPermission();
    return (await _call({'action': 'downloadDirectory'}))['directory']
            as String? ??
        '';
  }

  @override
  Future<Map<String, dynamic>> storage() async {
    _downloadPermission();
    return _call({'action': 'storage'});
  }

  @override
  Future<({String path, String reason})> moveDownloads(String directory) async {
    _downloadPermission();
    if (access != null && !access!.profile.admin) {
      throw AppFailure(tr('仅管理员可更改下载目录'));
    }
    await BackgroundDownloads.ensureStarted();
    await workLease('storage', 'start');
    try {
      final result = await _call({
        'action': 'moveDownloads',
        'directory': directory,
      });
      notifyDownloadsChanged();
      return (
        path: result['leftover'] as String? ?? '',
        reason: result['leftoverReason'] as String? ?? '',
      );
    } finally {
      await workLease('storage', 'end');
    }
  }

  @override
  Future<int> workLease(String id, String command) async => intValue(
    (await _call({
      'action': 'workLease',
      'jobId': id,
      'command': command,
    }))['count'],
  );

  @override
  Future<int> cacheBytes() async =>
      intValue((await _call({'action': 'cache'}))['bytes']);

  @override
  Future<void> clearCache() async {
    await _call({'action': 'clearCache'});
    _coverPaths.clear();
    _memoryCovers.clear();
  }

  @override
  Future<void> syncIncognito(String mode, {bool clear = false}) async {
    if (clear) _memoryCovers.clear();
    if (!background) DiaryService.privacyChanged(discard: clear);
    await _call({'action': 'setIncognito', 'incognito': mode, 'clear': clear});
  }

  @override
  Future<void> resetNetwork() => _resetNetwork(null);

  Future<void> _resetNetwork(String? reason) async {
    if (!_initialized) return;
    await _call({'action': 'resetNetwork', 'reason': ?reason});
  }

  @override
  Future<List<String>> deleteAllData() async {
    if (access != null && !access!.profile.admin) {
      throw AppFailure(tr('仅管理员可删除全部数据'));
    }
    await workLease('storage', 'start');
    try {
      final result = await _call({'action': 'deleteAllData'});
      notifyDownloadsChanged();
      return [
        for (final item in result['leftover'] as List? ?? const []) '$item',
      ];
    } catch (_) {
      await workLease('storage', 'end');
      rethrow;
    }
  }

  int _playbackSequence = DateTime.now().microsecondsSinceEpoch;
  (String, List<DownloadJob>) _downloadCache = ('', const []);
  List<DownloadJob> _visibleDownloads = const [];

  @override
  Future<AppUpdate?> checkUpdate(String version) async {
    final result = await _call({'action': 'checkUpdate', 'version': version});
    return result['available'] == true
        ? AppUpdate(
            version: result['version'] as String,
            url: result['url'] as String,
            downloadUrl: result['downloadUrl'] as String? ?? '',
          )
        : null;
  }

  @override
  Future<String> resolveUpdateDownload(String url) async {
    final result = await _call({'action': 'resolveUpdateDownload', 'url': url});
    return result['url'] as String;
  }

  @override
  Future<void> reportUsage(String version) async {
    await _call({'action': 'reportUsage', 'version': version});
  }

  @override
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      (await _call({
        'action': 'sourceDevices',
        'source': source,
        if (register) 'command': 'register',
      }))['ready'] ==
      true;

  void _sourceAccountPermission() {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure(tr('仅管理员可登录或退出站源账号'));
    }
  }

  @override
  Future<SourceAccount> sourceAccount(String source) async =>
      SourceAccount.fromJson(
        await _call({'action': 'sourceAccount', 'source': source}),
      );

  @override
  Future<SliderCaptcha> sourceAccountCaptcha(String source) async {
    _sourceAccountPermission();
    return SliderCaptcha.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'captcha',
      }),
    );
  }

  @override
  Future<SourceAccount> sourceAccountLogin(
    String source,
    Map<String, Object?> payload,
  ) async {
    _sourceAccountPermission();
    return SourceAccount.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'login',
        'account': payload,
      }),
    );
  }

  @override
  Future<SourceAccount> sourceAccountLogout(String source) async {
    _sourceAccountPermission();
    return SourceAccount.fromJson(
      await _call({
        'action': 'sourceAccount',
        'source': source,
        'command': 'logout',
      }),
    );
  }

  @override
  Future<String> installId() async =>
      (await _call({'action': 'installId'}))['id'] as String? ?? '';

  final _guestLogins = <String, Future<SourceAccount>>{};

  @override
  Future<SourceAccount> ensureGuestSourceAccount(String source) async {
    _sourceAccountPermission();
    final pending = _guestLogins[source];
    if (pending != null) return pending;
    late final Future<SourceAccount> future;
    future = _ensureGuestSourceAccount(source).whenComplete(() {
      if (identical(_guestLogins[source], future)) {
        _guestLogins.remove(source);
      }
    });
    _guestLogins[source] = future;
    return future;
  }

  Future<SourceAccount> _ensureGuestSourceAccount(String source) async {
    final current = await sourceAccount(source);
    if (current.loggedIn || !current.guest) return current;
    final id = (await installId()).trim();
    if (!_hex32Pattern.hasMatch(id)) {
      throw AppFailure(tr('设备号无效'));
    }
    final sliderCaptcha = current.usesSliderCaptcha;
    try {
      final registered = await _guestAccount(
        source,
        'register',
        id,
        sliderCaptcha: sliderCaptcha,
      );
      if (registered.loggedIn) return registered;
    } catch (failure) {
      if (!_guestAccountExists(failure)) rethrow;
    }
    return _guestAccount(source, 'login', id, sliderCaptcha: sliderCaptcha);
  }

  Future<SourceAccount> _guestAccount(
    String source,
    String command,
    String id, {
    required bool sliderCaptcha,
  }) async {
    if (!sliderCaptcha) {
      return SourceAccount.fromJson(
        await _call({
          'action': 'sourceAccount',
          'source': source,
          'command': command,
          'account': {'identifier': id, 'password': id},
        }),
      );
    }
    final scene = command == 'register' ? 'register' : 'login';
    for (var attempt = 0; attempt < 3; attempt++) {
      final captcha = await _guestCaptcha(source, scene);
      final track = await solveSliderCaptcha(captcha);
      try {
        return SourceAccount.fromJson(
          await _call({
            'action': 'sourceAccount',
            'source': source,
            'command': command,
            'account': {
              'identifier': id,
              'password': id,
              'captchaId': captcha.id,
              'track': track.toJson(),
            },
          }),
        );
      } catch (failure) {
        if (attempt == 2 || !_guestCaptchaFailure(failure)) rethrow;
      }
    }
    throw AppFailure(tr('安全验证失败'));
  }

  Future<SliderCaptcha> _guestCaptcha(String source, String scene) async =>
      SliderCaptcha.fromJson(
        await _call({
          'action': 'sourceAccount',
          'source': source,
          'command': 'captcha',
          'account': {'scene': scene},
        }),
      );

  bool _guestCaptchaFailure(Object failure) {
    final message = rawFailureMessage(failure);
    return message.contains('安全验证') || message.contains('验证码');
  }

  bool _guestAccountExists(Object failure) {
    final message = rawFailureMessage(failure);
    return message.contains('已存在') ||
        message.contains('已注册') ||
        message.contains('重复') ||
        message.contains('占用');
  }

  bool _inputIncognito(Map<String, dynamic> input) {
    final store = access;
    if (store == null || store.locked) return false;
    if (store.incognitoBrowse == 'all') return true;
    final direct = input['source'];
    if (direct is String && direct.isNotEmpty) return store.isIncognito(direct);
    final drama = input['drama'];
    if (drama is Map && drama['source'] is String) {
      return store.isIncognito(drama['source'] as String);
    }
    return false;
  }

  static const _unrestrictedActions = {
    'initialize',
    'release',
    'releasePlaybackScope',
    'cancelPlayback',
    'cancelRead',
    'updateSystemProxy',
    'resetNetwork',
    'recordVideoDiagnostic',
    'setIncognito',
  };
  static const _unrestrictedCastCommands = {'stop', 'active'};
  static const _unrestrictedLanCommands = {
    'stop',
    'respond',
    'cancel',
    'disconnect',
  };
  static const _browseActions = {
    'catalog',
    'cached',
    'categories',
    'recommendations',
    'cachedRecommendations',
    'suggestions',
  };
  static const _dramaActions = {
    'cover',
    'prepareCover',
    'detail',
    'seasons',
    'metadata',
    'resolve',
    'preload',
    'enqueueDownloads',
    'localPlayback',
  };
  static const _downloadActions = {
    'downloads',
    'controlDownloads',
    'controlDownloadBatch',
    'beginConversion',
    'cacheDownloadDanmaku',
    'storage',
    'downloadDirectory',
    'moveDownloads',
    'workLease',
  };
  static const _cancellableReadActions = {
    'catalog',
    'categories',
    'suggestions',
    'recommendations',
    'metadata',
    'danmaku',
    'preload',
  };
  static const _sourceTimeoutActions = {
    'catalog',
    'categories',
    'suggestions',
    'recommendations',
    'rankings',
    'rankingBoards',
    'metadata',
    'danmaku',
    'preload',
    'detail',
    'seasons',
    'followCheck',
    'followSeasons',
    'resolve',
    'fallback',
  };

  void _ingestCoverPaths(Object? raw) {
    if (raw is! Map || raw.isEmpty) return;
    for (final entry in raw.entries) {
      final key = entry.key;
      final file = entry.value;
      if (key is String && file is String && file.isNotEmpty) {
        _rememberCover(key, file);
      }
    }
  }

  void attachDiagnostics({required Future<void> Function() clearRun}) {
    Future<void> send(String action, [List<Map<String, Object>>? rows]) async {
      final result = await (nativeRequest ?? _NativeWorkers.request)(
        jsonEncode({
          'action': action,
          'diagnostics': ?rows,
          if (access != null) 'incognito': access!.incognitoBrowse,
        }),
      ).timeout(const Duration(seconds: 5));
      if (result['ok'] != true) throw AppFailure.fromNative(result);
    }

    DiaryService.attach(
      background: background,
      hidden: (source) {
        final store = access;
        if (store == null) return !background;
        if (store.locked) return true;
        if (store.incognitoBrowse == 'adult' && !SourceSite.isKnown(source)) {
          return true;
        }
        return store.isIncognito(source);
      },
      write: (rows) => send('recordDiagnostics', rows),
      erase: () async {
        await Future.wait([clearRun(), send('clearDiagnostics')]);
      },
    );
  }

  Future<Map<String, dynamic>> _call(Map<String, dynamic> input) async {
    try {
      final action = input['action'] as String;
      final unrestricted =
          _unrestrictedActions.contains(action) ||
          action == 'workLease' && input['command'] == 'end' ||
          action == 'finishConversion' ||
          action == 'cast' &&
              _unrestrictedCastCommands.contains(input['command']) ||
          action == 'lan' &&
              _unrestrictedLanCommands.contains(input['command']);
      final epoch = access?.profileEpoch;
      if (!unrestricted && access?.locked == true) {
        throw AppFailure(tr('请先解锁当前用户'));
      }
      if (_browseActions.contains(action)) {
        _authorize(input['source'] as String, browse: true);
      }
      if (_dramaActions.contains(action) ||
          action == 'cast' && input['command'] == 'play') {
        _authorize(
          (input['drama'] as Map)['source'] as String,
          download: action == 'enqueueDownloads' || action == 'localPlayback',
        );
      }
      if (!unrestricted && _downloadActions.contains(action)) {
        _downloadPermission();
      }
      if (action == 'resolve' && access != null && !access!.canDownload) {
        input['force'] = true;
      }
      if (!input.containsKey('incognito') && access != null) {
        input['incognito'] = access!.locked ? 'off' : access!.incognitoBrowse;
      }
      final body = jsonEncode(input);
      final response = await (nativeRequest ?? _NativeWorkers.request)(body)
          .timeout(
            Duration(
              seconds: action == 'moveDownloads' || action == 'deleteAllData'
                  ? 620
                  : action == 'cacheDownloadDanmaku'
                  ? 130
                  : action == 'danmaku'
                  ? 15
                  : action == 'preload'
                  ? 20
                  : 70,
            ),
          );
      if (response['ok'] != true) {
        if (action != 'recordVideoDiagnostic' && !_inputIncognito(input)) {
          DiaryService.add(
            '[Core] $action failed',
            level: 'error',
            event: 'core.failure',
            source: input['source'] as String?,
          );
        }
        throw AppFailure.fromNative(response);
      }
      final data = response['data'];
      if (!unrestricted && epoch != access?.profileEpoch) {
        if (data is Map && data['session'] is String) {
          await release(data['session'] as String);
        }
        if (action == 'workLease' && input['command'] == 'start') {
          await workLease(input['jobId'] as String, 'end');
        }
        throw AppFailure(tr('用户已切换，请重新操作'));
      }
      return data is Map ? _stringMap(data) : {};
    } on AppFailure {
      rethrow;
    } on TimeoutException {
      if (input['session'] is String &&
          input['sequence'] is int &&
          _cancellableReadActions.contains(input['action'])) {
        unawaited(
          _call({
            'action': 'cancelRead',
            'session': input['session'],
            'sequence': input['sequence'],
          }).catchError((Object _) => <String, dynamic>{}),
        );
      }
      if (!_inputIncognito(input)) {
        DiaryService.add('[Core] ${input['action']} 超时');
      }
      throw AppFailure(
        _sourceTimeoutActions.contains(input['action'])
            ? tr('站源响应超时，请重试')
            : tr('操作超时，请重试'),
      );
    } catch (error) {
      if (!_inputIncognito(input)) {
        DiaryService.add('[Core] ${input['action']} 调用异常：${error.runtimeType}');
      }
      final text = '$error';
      throw AppFailure(
        error is UnsupportedError ||
                text.contains('Failed to load dynamic library') ||
                text.contains('Failed to lookup symbol')
            ? tr('本地核心加载失败，请使用完整安装包重新安装')
            : tr('应用内部出错，请重试；反复出现时请带上日记反馈'),
      );
    }
  }

  void _installSources(Object? rows) {
    SourceSite.install([
      for (final row in rows as List? ?? const [])
        SourceSite.fromJson(Map<String, dynamic>.from(row as Map)),
    ]);
    access?.sourcesChanged();
  }

  @override
  Future<List<SourceModule>> modules() async {
    _adminPermission();
    final result = await _call({'action': 'modules'});
    return [
      for (final row in result['items'] as List? ?? const [])
        SourceModule.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<ModuleStore> moduleIndex({String indexUrl = ''}) async {
    _adminPermission();
    final result = await _call({'action': 'moduleIndex', 'indexUrl': indexUrl});
    return ModuleStore([
      for (final row in result['items'] as List? ?? const [])
        ModuleIndexEntry.fromJson(Map<String, dynamic>.from(row as Map)),
    ], warning: result['warning'] as String? ?? '');
  }

  @override
  Future<SourceModule> prepareModule({
    String file = '',
    String url = '',
    String indexed = '',
    String indexUrl = '',
    String revision = '',
    bool bundled = false,
  }) async {
    _adminPermission();
    return SourceModule.fromJson(
      await _call({
        'action': 'prepareModule',
        'file': file,
        'url': url,
        'source': indexed,
        'indexUrl': indexUrl,
        'revision': revision,
        'bundled': bundled,
      }),
    );
  }

  @override
  Future<String> installModule(
    String token, {
    bool allowSourceChange = false,
  }) async {
    _adminPermission();
    final result = await _call({
      'action': 'installModule',
      'token': token,
      'allowSourceChange': allowSourceChange,
    });
    _installSources(result['sources']);
    return result['source'] as String;
  }

  @override
  Future<void> uninstallModule(String id) async {
    _adminPermission();
    final result = await _call({'action': 'uninstallModule', 'source': id});
    _installSources(result['sources']);
  }

  @override
  Future<List<BundledUpdate>> updateBundledModules() async {
    final result = await _call({'action': 'updateBundledModules'});
    if (result['updated'] == true) _installSources(result['sources']);
    if (result['items'] case final List items) {
      return [
        for (final row in items)
          BundledUpdate(
            row['id'] as String,
            row['status'] as String,
            row['version'] as String? ?? '',
          ),
      ];
    }
    return [
      BundledUpdate(
        result['id'] as String? ?? '',
        result['updated'] == true ? 'updated' : 'unknown',
        result['version'] as String? ?? '',
      ),
    ];
  }

  @override
  Map<String, int> missingSourceDownloads() {
    final counts = <String, int>{};
    for (final job in _downloadCache.$2) {
      final source = job.drama.source;
      if (!SourceSite.isAvailable(source)) {
        counts[source] = (counts[source] ?? 0) + 1;
      }
    }
    return counts;
  }

  @override
  Future<void> recordVideoDiagnostic(
    String message, {
    String source = '',
  }) async {
    final store = access;
    if (store != null &&
        !store.locked &&
        (source.isNotEmpty
            ? store.isIncognito(source)
            : store.incognitoBrowse == 'all')) {
      return;
    }
    message = DiaryService.sanitize(message);
    try {
      await _call({
        'action': 'recordVideoDiagnostic',
        'message': message,
        if (source.isNotEmpty) 'source': source,
      });
    } catch (_) {
      DiaryService.add('[Video] $message', source: source);
      DiaryService.add('[Video] 写入诊断文件失败', source: source);
    }
  }

  @override
  Future<void> initialize({
    Directory? supportDirectory,
    Directory? cacheDirectory,
    Directory? externalDirectory,
  }) async {
    final (directory, cache, external) = await (
      supportDirectory != null
          ? Future.value(supportDirectory)
          : getApplicationSupportDirectory(),
      cacheDirectory != null
          ? Future.value(cacheDirectory)
          : getApplicationCacheDirectory(),
      externalDirectory != null || !Platform.isAndroid
          ? Future<Directory?>.value(externalDirectory)
          : getExternalStorageDirectory(),
    ).wait;
    if (!background) {
      DiaryService.nativeLogPath = path.join(directory.path, 'logs', 'app.log');
    }
    final build = await _call({
      'action': 'initialize',
      'directory': directory.path,
      'cache': cache.path,
      if (external != null) 'downloads': path.join(external.path, 'downloads'),
    });
    _initialized = true;
    _installSources(build['sources']);
    if (!background) {
      await SystemProxyMonitor.start((value) async {
        final result = await _call({
          'action': 'updateSystemProxy',
          'systemProxy': value,
        });
        return result['changed'] == true;
      }, resetNetwork: _resetNetwork);
      unawaited(BackgroundDownloads.prepare());
    }
  }

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    final result = await _read('categories-$source', {
      'action': 'categories',
      'source': source,
      'force': force,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        CatalogCategory.fromJson(_stringMap(row)),
    ];
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) async {
    final result = await _read(
      switch ((query.isEmpty, lane.isEmpty)) {
        (false, _) => 'catalog-$source-search',
        (true, true) => 'catalog-$source',
        (true, false) => 'catalog-$source-$lane',
      },
      {
        'action': 'catalog',
        'source': source,
        'page': page,
        'query': query,
        'category': category,
        'force': force,
      },
    );
    _ingestCoverPaths(result['coverPaths']);
    return CatalogPage.fromJson(result);
  }

  @override
  Future<CatalogPage> cachedForTagSearch(String source) =>
      _cached(source, allCategories: true);

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) =>
      _cached(source, category: category);

  Future<CatalogPage> _cached(
    String source, {
    String category = '',
    bool allCategories = false,
  }) async {
    final result = await _call({
      'action': 'cached',
      'source': source,
      'category': category,
      if (allCategories) 'allCategories': true,
    });
    _ingestCoverPaths(result['coverPaths']);
    return CatalogPage.fromJson(result);
  }

  bool _isCoverIncognito(Drama drama) =>
      access != null && !access!.locked && access!.isIncognito(drama.source);

  @override
  bool coverCached(Drama drama) {
    final key = '${drama.id}\u0000${drama.cover}';
    return _isCoverIncognito(drama)
        ? _memoryCovers.containsKey(key)
        : _coverPaths.containsKey(key);
  }

  @override
  String? knownCover(Drama drama) => _isCoverIncognito(drama)
      ? null
      : _coverPaths['${drama.id}\u0000${drama.cover}'];

  @override
  CoverAsset? cachedCover(Drama drama) {
    final key = '${drama.id}\u0000${drama.cover}';
    if (_isCoverIncognito(drama)) {
      return switch (_memoryCovers[key]) {
        final bytes? => CoverAsset.memory(bytes),
        null => null,
      };
    }
    return switch (_coverPaths[key]) {
      final file? => CoverAsset.file(file),
      null => null,
    };
  }

  @override
  void forgetCover(Drama drama) {
    final key = '${drama.id}\u0000${drama.cover}';
    if (_isCoverIncognito(drama)) {
      _memoryCovers.remove(key);
    } else {
      _coverPaths.remove(key);
    }
  }

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) {
    final key = '${drama.id}\u0000${drama.cover}';
    if (force) return _loadCover(drama, key, force: true);
    final pending = _coverInflight[key];
    if (pending != null) return pending;
    final future = _loadCover(drama, key);
    _coverInflight[key] = future;
    future.whenComplete(() => _coverInflight.remove(key)).ignore();
    return future;
  }

  Future<CoverAsset> _loadCover(
    Drama drama,
    String key, {
    bool force = false,
  }) async {
    final incognito = _isCoverIncognito(drama);
    if (incognito) {
      final known = force ? null : _memoryCovers[key];
      if (known != null) {
        _authorize(drama.source);
        return CoverAsset.memory(known);
      }
    } else {
      final known = force ? null : _coverPaths[key];
      if (known != null) {
        _authorize(drama.source);
        return CoverAsset.file(known);
      }
    }
    final epoch = access?.profileEpoch;
    final result = await _call({
      'action': 'cover',
      'drama': drama.toJson(),
      'force': force,
    });
    if (result['bytes'] case final String encoded when encoded.isNotEmpty) {
      return CoverAsset.memory(
        _rememberMemoryCover(key, base64Decode(encoded)),
      );
    }
    if (result['memory'] == true && result['heic'] == true) {
      final bytes = await _coverDecoder.convertToBytes(
        () => _call({'action': 'prepareCover', 'drama': drama.toJson()}),
      );
      _authorize(drama.source);
      if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
      return CoverAsset.memory(_rememberMemoryCover(key, bytes));
    }
    final file = result['path'] as String? ?? '';
    if (file.isEmpty) throw AppFailure(tr('海报暂不可用'));
    if (result['heic'] != true) {
      return CoverAsset.file(_rememberCover(key, file));
    }
    final converted = await _coverDecoder.convert(
      file,
      () => _call({'action': 'prepareCover', 'drama': drama.toJson()}),
      force: force,
    );
    _authorize(drama.source);
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    return CoverAsset.file(_rememberCover(key, converted));
  }

  String _rememberCover(String key, String path) {
    _coverPaths.remove(key);
    _coverPaths[key] = path;
    if (_coverPaths.length > 2000) _coverPaths.remove(_coverPaths.keys.first);
    return path;
  }

  Uint8List _rememberMemoryCover(String key, Uint8List bytes) {
    _memoryCovers.remove(key);
    _memoryCovers[key] = bytes;
    if (_memoryCovers.length > 200) {
      _memoryCovers.remove(_memoryCovers.keys.first);
    }
    return bytes;
  }

  @override
  Future<DramaDetail> detail(Drama drama) async => DramaDetail.fromJson(
    await _call({'action': 'detail', 'drama': drama.toJson()}),
  );

  @override
  Future<List<DramaSeason>> seasons(Drama drama) async {
    final result = await _call({'action': 'seasons', 'drama': drama.toJson()});
    return [
      for (final row in result['items'] as List? ?? const [])
        DramaSeason.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => resolveScoped(drama, episode, playbackScope: '', quality: quality);

  @override
  Future<PlaybackPlan> resolveScoped(
    Drama drama,
    Episode episode, {
    required String playbackScope,
    int quality = 0,
    bool online = false,
    bool offline = false,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'playbackScope': playbackScope,
      'offline': offline,
      if (online) 'force': true,
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      'sequence': ++_playbackSequence,
    }),
  );
  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async =>
      PlaybackPlan.fromJson(
        await _call({
          'action': 'fallback',
          'session': current.session,
          'sequence': ++_playbackSequence,
        }),
      );
  @override
  Future<void> cancelPlayback() async {
    await _call({'action': 'cancelPlayback', 'sequence': ++_playbackSequence});
  }

  @override
  bool get supportsDownloads => access?.canDownload ?? true;

  @override
  Future<List<DownloadJob>> downloads() async {
    final result = await _call({
      'action': 'downloads',
      'since': _downloadCache.$1,
    });
    if (result['jobs'] case final List jobs) {
      _downloadCache = (
        result['fingerprint'] as String? ?? '',
        jobs
            .whereType<Map>()
            .map((value) => DownloadJob.fromJson(_stringMap(value)))
            .toList(),
      );
    }
    final visible = _downloadCache.$2
        .where(
          (job) =>
              SourceSite.isAvailable(job.drama.source) &&
              (access == null || access!.allowsSource(job.drama.source)),
        )
        .toList();
    final previous = _visibleDownloads;
    if (visible.length == previous.length &&
        visible.indexed.every(
          (entry) => identical(entry.$2, previous[entry.$1]),
        )) {
      return previous;
    }
    return _visibleDownloads = List.unmodifiable(visible);
  }

  @override
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'drama': detail.drama.toJson(),
      'quality': quality,
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    notifyDownloadsChanged();
    return intValue(result['added']);
  }

  @override
  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = await _call({
      'action': 'enqueueDownloads',
      'force': true,
      'drama': detail.drama.toJson(),
      'quality': quality,
      'entries': episodes
          .map((episode) => {'chapter': episode.raw, 'index': episode.number})
          .toList(),
    });
    notifyDownloadsChanged();
    return intValue(result['added']);
  }

  @override
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids,
  ) async {
    _downloadPermission();
    final epoch = access?.profileEpoch;
    if (ids.isEmpty || ids.length > 500) {
      throw AppFailure(tr('每批请选择 1 至 500 个任务'));
    }
    final visible = (await downloads()).map((job) => job.id).toSet();
    if (ids.any((id) => !visible.contains(id))) {
      throw AppFailure(tr('部分任务已删除或当前用户无权操作，请刷新'));
    }
    if (command == 'resume') await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure(tr('用户已切换，请重新操作'));
    final result = DownloadBatchResult.fromJson(
      await _call({
        'action': 'controlDownloadBatch',
        'command': command,
        'jobIds': ids,
      }),
    );
    notifyDownloadsChanged();
    return result;
  }

  @override
  Future<void> controlDownloads(String command, {String id = ''}) async {
    _downloadPermission();
    if (command == 'resume' || command == 'resumeAll') {
      await BackgroundDownloads.ensureStarted();
    }
    if (access != null && !access!.profile.admin) {
      final visible = await downloads();
      if (command == 'pauseAll' || command == 'resumeAll') {
        var changed = false;
        try {
          for (final job in visible.where(
            (job) => command == 'pauseAll' ? job.active : job.resumable,
          )) {
            await _call({
              'action': 'controlDownloads',
              'command': command == 'pauseAll' ? 'pause' : 'resume',
              'jobId': job.id,
            });
            changed = true;
          }
        } finally {
          if (changed) notifyDownloadsChanged();
        }
        return;
      }
      if (!visible.any((job) => job.id == id)) {
        throw AppFailure(tr('当前用户没有此下载任务权限'));
      }
    }
    await _call({
      'action': 'controlDownloads',
      'command': command,
      'jobId': id,
    });
    notifyDownloadsChanged();
  }

  @override
  Future<DownloadConversion> beginConversion(String id) async {
    final result = await _call({'action': 'beginConversion', 'jobId': id});
    return (
      input: result['input'] as String? ?? '',
      key: result['key'] as String? ?? '',
      output: result['output'] as String? ?? '',
    );
  }

  @override
  Future<void> finishConversion(
    String id,
    String result, {
    int durationMs = 0,
  }) async {
    await _call({
      'action': 'finishConversion',
      'jobId': id,
      'command': result,
      if (durationMs > 0) 'durationMs': durationMs,
    });
    notifyDownloadsChanged();
  }

  @override
  Future<int> cacheDownloadDanmaku(String id, {int durationMs = 0}) async {
    final result = await _call({
      'action': 'cacheDownloadDanmaku',
      'jobId': id,
      if (durationMs > 0) 'durationMs': durationMs,
    });
    notifyDownloadsChanged();
    return intValue(result['count']);
  }

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async {
    final result = await _call({
      'action': 'localPlayback',
      'drama': drama.toJson(),
      'index': episode.number,
    });
    if ((result['url'] as String? ?? '').isEmpty) return null;
    return PlaybackPlan.fromJson(result);
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => resolveScoped(
    drama,
    episode,
    playbackScope: '',
    quality: quality,
    online: true,
  );

  @override
  Future<bool> playbackNetworkBlocked(String session) async {
    if (session.isEmpty) return false;
    final result = await _call({
      'action': 'playbackStatus',
      'session': session,
    });
    return result['networkBlocked'] == true;
  }

  @override
  Future<void> releasePlaybackScope(String playbackScope) async {
    if (playbackScope.isEmpty) return;
    try {
      await _call({
        'action': 'releasePlaybackScope',
        'playbackScope': playbackScope,
      });
    } catch (_) {}
  }

  @override
  Future<void> release(String session) async {
    if (session.isEmpty) {
      return;
    }
    try {
      await _call({'action': 'release', 'session': session});
    } catch (_) {}
  }
}
