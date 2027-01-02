import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/webdav_client.dart';
import 'package:duanju_app/webdav_sync.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _FakeWebDavServer {
  _FakeWebDavServer._(this._server, this.username, this.password) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final String username;
  final String password;
  final Set<String> collections = {'/dav/'};
  final Map<String, ({List<int> bytes, String etag})> files = {};
  static const path = '/dav/guoapp/sync-default.json';
  WebDavConfig get config => WebDavConfig(
    url: baseUrl,
    directory: 'guoapp',
    username: username,
    password: password,
    autoSync: false,
  );
  SyncSnapshot get snapshot {
    final data = files[path]!.bytes;
    return SyncSnapshot.decode(
      utf8.decode(data.first == 0x1f ? gzip.decode(data) : data),
    );
  }

  int downloadedBytes = 0;
  int notModified = 0;
  int conflicts = 0;
  bool sendEtag = true;
  bool bareEtag = false;
  bool ignoreCreateCondition = false;
  bool rejectConditionalGet = false;
  String? getEtagOverride;
  bool serveProperties = false;
  int propertyRequests = 0;
  bool rejectWrites = false;
  bool ignoreMoveCondition = false;
  int existingDirectoryStatus = HttpStatus.methodNotAllowed;
  int? probeError;
  int? moveError;
  int? stageError;
  int? finalPutError;
  bool interruptUpload = false;
  bool rejectCleanup = false;
  int finalPuts = 0;
  int finalMoves = 0;
  int moveRequests = 0;
  final stagedPaths = <String>[];
  Future<void> Function()? beforeMove;
  Future<void> Function()? beforeGet;
  Future<void> Function()? beforePut;
  String? lastMatch;
  int _rev = 0;
  int getRequests = 0;
  int putRequests = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}/dav/';

  static Future<_FakeWebDavServer> start({
    String username = 'alice',
    String password = 'secret',
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _FakeWebDavServer._(server, username, password);
  }

  Future<void> close() => _server.close(force: true);

  bool _authorized(HttpRequest request) {
    final expected =
        'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    return request.headers.value(HttpHeaders.authorizationHeader) == expected;
  }

  Future<void> _handle(HttpRequest request) async {
    if (!_authorized(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..headers.set(HttpHeaders.wwwAuthenticateHeader, 'Basic realm="dav"');
      await request.response.close();
      return;
    }
    final reqPath = request.uri.path;
    switch (request.method) {
      case 'PROPFIND':
        if (reqPath == path) {
          propertyRequests++;
          expect(request.headers.value('Depth'), '0');
          await request.drain<void>();
          if (serveProperties && files.containsKey(path)) {
            request.response
              ..statusCode = 207
              ..write('''<D:multistatus xmlns:D="DAV:"><D:response>
<D:href>$path</D:href>
<D:propstat><D:prop><D:getetag>"wrong"</D:getetag></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat>
<D:propstat><D:prop><D:getetag>${files[path]!.etag}</D:getetag></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
</D:response></D:multistatus>''');
          } else {
            request.response.statusCode = 405;
          }
          await request.response.close();
          return;
        }
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        request.response.statusCode = collections.contains(normalized)
            ? 207
            : HttpStatus.notFound;
        await request.response.close();
      case 'MKCOL':
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        if (collections.contains(normalized)) {
          request.response.statusCode = existingDirectoryStatus;
          await request.response.close();
          return;
        }
        final trimmed = normalized.substring(0, normalized.length - 1);
        final slash = trimmed.lastIndexOf('/');
        final parent = slash <= 0 ? '/' : '${trimmed.substring(0, slash)}/';
        if (!collections.contains(parent)) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        collections.add(normalized);
        request.response.statusCode = HttpStatus.created;
        await request.response.close();
      case 'GET':
        getRequests++;
        final onGet = beforeGet;
        beforeGet = null;
        await onGet?.call();
        final entry = files[reqPath];
        if (entry == null) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        if (rejectConditionalGet &&
            request.headers.value(HttpHeaders.ifNoneMatchHeader) != null) {
          request.response.statusCode = 412;
          await request.response.close();
          return;
        }
        final readTag = getEtagOverride ?? entry.etag;
        if (sendEtag) {
          request.response.headers.set(HttpHeaders.etagHeader, readTag);
        }
        if (request.headers.value(HttpHeaders.ifNoneMatchHeader) == readTag) {
          notModified++;
          request.response.statusCode = HttpStatus.notModified;
          await request.response.close();
          return;
        }
        downloadedBytes += entry.bytes.length;
        request.response
          ..statusCode = HttpStatus.ok
          ..add(entry.bytes);
        await request.response.close();
      case 'DELETE':
        expect(reqPath, endsWith('.tmp'));
        request.response.statusCode = rejectCleanup
            ? 403
            : files.remove(reqPath) == null
            ? 404
            : 204;
        await request.response.close();
      case 'MOVE':
        moveRequests++;
        final destination = request.headers.value('Destination')!;
        final target = Uri.parse(destination).path;
        final condition = request.headers.value('If');
        final overwrite = request.headers.value('Overwrite');
        expect(reqPath, endsWith('.tmp'));
        expect(destination, startsWith(baseUrl));
        expect(request.headers.value('If-Match'), isNull);
        final probe = target.endsWith('.tmp');
        if (!probe) {
          final hook = beforeMove;
          beforeMove = null;
          await hook?.call();
          lastMatch = condition == null ? null : files[target]?.etag;
        }
        final matches =
            condition == null ||
            ignoreMoveCondition ||
            (files.containsKey(target) &&
                condition == '<$destination> ([${files[target]!.etag}])');
        final error = probe ? probeError : moveError;
        if (error != null) {
          request.response.statusCode = error;
        } else if (!files.containsKey(reqPath)) {
          request.response.statusCode = 404;
        } else if (!matches ||
            (overwrite == 'F' && files.containsKey(target))) {
          if (!probe) conflicts++;
          request.response.statusCode = 412;
        } else {
          if (!probe) finalMoves++;
          final entry = files.remove(reqPath)!;
          files[target] = entry;
          if (sendEtag) request.response.headers.set('ETag', entry.etag);
          request.response.statusCode = 201;
        }
        await request.response.close();
      case 'PUT':
        putRequests++;
        if (reqPath.endsWith('.tmp')) {
          stagedPaths.add(reqPath);
          if (interruptUpload) {
            files[reqPath] = (bytes: const [], etag: '"partial"');
            final socket = await request.response.detachSocket(
              writeHeaders: false,
            );
            socket.destroy();
            return;
          }
        } else {
          finalPuts++;
        }
        final slash = reqPath.lastIndexOf('/');
        final parent = slash <= 0 ? '/' : '${reqPath.substring(0, slash)}/';
        if (!collections.contains(parent)) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        final bytes = await request.fold<List<int>>(
          [],
          (data, chunk) => data..addAll(chunk),
        );
        final hook = beforePut;
        beforePut = null;
        await hook?.call();
        lastMatch = request.headers.value(HttpHeaders.ifMatchHeader);
        final create =
            request.headers.value(HttpHeaders.ifNoneMatchHeader) == '*';
        if (rejectWrites ||
            (create && !ignoreCreateCondition && files.containsKey(reqPath)) ||
            (lastMatch != null && lastMatch != files[reqPath]?.etag)) {
          conflicts++;
          request.response.statusCode = HttpStatus.preconditionFailed;
          await request.response.close();
          return;
        }
        if (reqPath.endsWith('.tmp') && stageError != null) {
          files[reqPath] = (bytes: const [], etag: '"partial"');
          request.response.statusCode = stageError!;
          await request.response.close();
          return;
        }
        if (!reqPath.endsWith('.tmp') && finalPutError != null) {
          request.response.statusCode = finalPutError!;
          await request.response.close();
          return;
        }
        final version = 'v${++_rev}';
        final etag = bareEtag ? version : '"$version"';
        files[reqPath] = (bytes: bytes, etag: etag);
        request.response.statusCode = HttpStatus.created;
        if (sendEtag) {
          request.response.headers.set(HttpHeaders.etagHeader, etag);
        }
        await request.response.close();
      default:
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
    }
  }
}

Future<LocalStore> _newStore() => openStore(const {}, null, temporaryFiles());

Future<_FakeWebDavServer> _server() async {
  final server = await _FakeWebDavServer.start();
  addTearDown(server.close);
  server.collections.add('/dav/guoapp/');
  return server;
}

Future<WebDavSyncController> _device(
  _FakeWebDavServer server, {
  bool autoSync = false,
}) async {
  final controller = WebDavSyncController(
    await openStore(),
    debounceDelay: const Duration(milliseconds: 10),
    progressDelay: const Duration(milliseconds: 500),
  );
  addTearDown(controller.dispose);
  await controller.saveConfig(server.config.copyWith(autoSync: autoSync));
  return controller;
}

Future<void> _nextSync(WebDavSyncController controller) {
  final done = Completer<void>();
  void listener() {
    if (!controller.syncing) {
      controller.removeListener(listener);
      done.complete();
    }
  }

  controller.addListener(listener);
  return done.future.timeout(const Duration(seconds: 4));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test(
    'disconnect keeps the original and retries only our cleanup on restart',
    () async {
      final server = await _server();
      final store = await openStore();
      final first = WebDavSyncController(store);
      await first.saveConfig(server.config);
      await store.rememberSearch('旧');
      await first.syncNow();
      const foreign = '/dav/guoapp/guoapp-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.tmp';
      server.files[foreign] = (bytes: [1], etag: '"foreign"');
      server.interruptUpload = true;
      server.rejectCleanup = true;
      await store.rememberSearch('新');
      await expectLater(first.syncNow(), throwsA(isA<WebDavException>()));
      first.dispose();
      expect(server.snapshot.recentSearches, ['旧']);
      expect(server.files, hasLength(3));
      server.interruptUpload = false;
      server.rejectCleanup = false;
      final second = WebDavSyncController(store);
      addTearDown(second.dispose);
      await second.syncNow();
      expect(
        server.files.keys,
        unorderedEquals([_FakeWebDavServer.path, foreign]),
      );
      expect(server.snapshot.recentSearches, ['新', '旧']);
    },
  );

  test('exit waits for pending MOVE and blocks queued and new syncs', () async {
    final server = await _server();
    final device = await _device(server, autoSync: true);
    final entered = Completer<void>();
    final release = Completer<void>();
    server.beforeMove = () {
      entered.complete();
      return release.future;
    };
    final sync = device.syncNow();
    await entered.future.timeout(const Duration(seconds: 2));
    final queued = expectLater(device.syncNow(), throwsStateError);
    await device.store.rememberSearch('等待同步');
    await device.onPaused();
    var closed = false;
    final exit = WebDavSyncController.prepareForExit().then(
      (_) => closed = true,
    );
    await expectLater(device.syncNow(), throwsStateError);
    expect(closed, isFalse);
    release.complete();
    await sync;
    await queued;
    await exit;
    expect(server.finalMoves, 1);
    expect(server.getRequests, 1);
    expect(device.syncing, isFalse);
  });

  test('exit timeout is bounded and cancelled exit restores sync', () async {
    final server = await _server();
    final device = await _device(server);
    final release = Completer<void>();
    server.beforeGet = () => release.future;
    final sync = device.syncNow();
    await WebDavSyncController.prepareForExit(
      timeout: const Duration(milliseconds: 20),
    ).timeout(const Duration(seconds: 1));
    expect(device.syncing, isTrue);
    release.complete();
    await sync;
    WebDavSyncController.cancelExit();
    expect((await device.syncNow()).skipped, isTrue);
  });

  test('damaged file pauses automatic uploads until manual repair', () async {
    final server = await _server();
    final device = await _device(server, autoSync: true);
    server.files[_FakeWebDavServer.path] = (bytes: const [], etag: '"bad"');
    await expectLater(device.syncNow(), throwsA(isA<WebDavDamagedFile>()));
    await device.store.rememberSearch('本机');
    await device.onPaused();
    expect(server.getRequests, 1);
    await device.pushOverwrite();
    await device.store.rememberSearch('恢复');
    await device.onPaused();
    expect(server.snapshot.recentSearches, ['恢复', '本机']);
  });

  test('interrupted staging and failed MOVE keep the last good file', () async {
    final server = await _server();
    final device = await _device(server);
    await device.store.rememberSearch('完整');
    await device.syncNow();
    await device.store.rememberSearch('新记录');
    server.stageError = 500;
    await expectLater(device.syncNow(), throwsA(isA<WebDavException>()));
    expect(server.snapshot.recentSearches, ['完整']);
    expect(server.files.keys, [_FakeWebDavServer.path]);
    server.stageError = null;
    server.moveError = 503;
    await expectLater(device.pushOverwrite(), throwsA(isA<WebDavException>()));
    expect(server.snapshot.recentSearches, ['完整']);
    expect(server.files.keys, [_FakeWebDavServer.path]);
    expect(server.finalPuts, 0);
  });

  test('an update between staging and MOVE is merged on retry', () async {
    final server = await _server();
    final a = await _device(server);
    final b = await _device(server);
    await a.syncNow();
    await a.store.rememberSearch('甲');
    await b.store.rememberSearch('乙');
    server.beforeMove = () async {
      await b.syncNow();
    };
    await a.syncNow();
    expect(server.conflicts, 1);
    expect(server.snapshot.recentSearches, unorderedEquals(['甲', '乙']));
    expect(server.files.keys, [_FakeWebDavServer.path]);
    expect(server.stagedPaths.toSet(), hasLength(4));
    expect(server.finalPuts, 0);
  });

  for (final mode in ['unsupported', 'ignores If']) {
    test('MOVE $mode uses conditional PUT and cleans staging', () async {
      final server = await _server();
      final device = await _device(server);
      if (mode == 'unsupported') {
        server.moveError = 405;
      } else {
        server.ignoreMoveCondition = true;
      }
      await device.syncNow();
      final initial = server.files[_FakeWebDavServer.path]!.etag;
      await device.store.rememberSearch('更新');
      await device.syncNow();
      expect(server.lastMatch, initial);
      expect(server.moveRequests, greaterThan(0));
      expect(server.finalPuts, greaterThan(0));
      expect(server.files.keys, [_FakeWebDavServer.path]);
      expect(server.snapshot.recentSearches, ['更新']);
    });
  }

  for (final stage in ['temporary PUT', 'probe MOVE', 'final MOVE']) {
    test('$stage 409 preserves If-Match during automatic sync', () async {
      final server = await _server();
      final device = await _device(server, autoSync: true);
      await device.syncNow();
      final initial = server.files[_FakeWebDavServer.path]!.etag;
      switch (stage) {
        case 'temporary PUT':
          server.stageError = 409;
        case 'probe MOVE':
          server.probeError = 409;
        case 'final MOVE':
          server.moveError = 409;
      }
      await device.store.rememberSearch('更新');
      await device.onPaused();
      expect(device.lastError, isNull);
      expect(server.lastMatch, initial);
      expect(server.finalPuts, 1);
      expect(server.files.keys, [_FakeWebDavServer.path]);
      expect(server.snapshot.recentSearches, ['更新']);
    });
  }

  test(
    'bare ETags use the original If-Match and merge stale updates',
    () async {
      final server = await _server();
      server.bareEtag = true;
      final a = await _device(server);
      final b = await _device(server);
      await a.syncNow();
      server.moveError = 409;
      await a.store.toggleFavorite(drama('a'));
      await b.store.toggleFavorite(drama('b'));
      server.beforePut = () async {
        await b.syncNow();
      };
      await a.syncNow();
      expect(server.conflicts, 1);
      expect(server.lastMatch, 'v2');
      expect(server.moveRequests, 1);
      expect(server.snapshot.favorites, hasLength(2));
      expect(a.store.favorites, hasLength(2));
    },
  );

  test('manual overwrite can use PUT after MOVE 409', () async {
    final server = await _server();
    final device = await _device(server);
    await device.syncNow();
    server.moveError = 409;
    await device.store.rememberSearch('覆盖');
    await device.pushOverwrite();
    expect(server.finalPuts, 1);
    expect(server.lastMatch, isNull);
    expect(server.files.keys, [_FakeWebDavServer.path]);
    expect(server.snapshot.recentSearches, ['覆盖']);
  });

  test(
    'rejected conditional MOVE retries unchanged version with If-Match',
    () async {
      final server = await _server();
      final device = await _device(server);
      await device.syncNow();
      final initial = server.files[_FakeWebDavServer.path]!.etag;
      server.moveError = 412;
      await device.store.rememberSearch('更新');
      await device.syncNow();
      expect(server.getRequests, 3);
      expect(server.lastMatch, initial);
      expect(server.finalPuts, 1);
      expect(server.snapshot.recentSearches, ['更新']);
      expect(server.files.keys, [_FakeWebDavServer.path]);
    },
  );

  test('different GET and DAV versions recover with a fresh merge', () async {
    final server = await _server();
    final device = await _device(server);
    await device.syncNow();
    final initial = server.files[_FakeWebDavServer.path]!.etag;
    server.getEtagOverride = '"upstream"';
    server.serveProperties = true;
    server.moveError = 405;
    await device.store.rememberSearch('更新');
    await device.syncNow();
    expect(server.conflicts, 1);
    expect(server.propertyRequests, 1);
    expect(server.getRequests, 3);
    expect(server.lastMatch, initial);
    expect(server.snapshot.recentSearches, ['更新']);
  });

  test('conditional GET 412 retries the read without a validator', () async {
    final server = await _server();
    final device = await _device(server);
    await device.syncNow();
    server.rejectConditionalGet = true;
    await device.store.rememberSearch('更新');
    await device.syncNow();
    expect(server.getRequests, 3);
    expect(server.propertyRequests, 0);
    expect(server.snapshot.recentSearches, ['更新']);
  });

  test('a change after PROPFIND cannot be overwritten by the retry', () async {
    final server = await _server();
    final a = await _device(server);
    final b = await _device(server);
    await a.syncNow();
    server.serveProperties = true;
    await a.store.toggleFavorite(drama('a'));
    await b.store.toggleFavorite(drama('b'));
    server.beforeMove = () async {
      server.moveError = 412;
      server.beforeGet = () async {
        expect(server.propertyRequests, 1);
        server.moveError = null;
        await b.syncNow();
      };
    };
    await expectLater(
      a.syncNow(),
      throwsA(
        isA<WebDavException>().having((e) => e.statusCode, 'status', 412),
      ),
    );
    expect(server.snapshot.favorites.single.id, drama('b').id);
    expect(server.files.keys, [_FakeWebDavServer.path]);
    await a.syncNow();
    expect(server.snapshot.favorites, hasLength(2));
  });

  test('MOVE 409 preserves concurrent creates and updates', () async {
    final server = await _server();
    server.ignoreCreateCondition = true;
    final a = await _device(server);
    final b = await _device(server);
    for (var round = 1; round <= 2; round++) {
      await a.store.toggleFavorite(drama('a$round'));
      await b.store.toggleFavorite(drama('b$round'));
      server.beforeMove = () async {
        await b.syncNow();
        server.moveError = 409;
      };
      await a.syncNow();
      server.moveError = null;
      expect(server.conflicts, round - 1);
      if (round == 1) expect(server.finalPuts, 1);
      expect(server.snapshot.favorites, hasLength(round * 2));
      expect(server.files.keys, [_FakeWebDavServer.path]);
    }
  });

  test('unusable validators never force an automatic replacement', () async {
    final server = await _server();
    server.sendEtag = false;
    final device = await _device(server);
    await device.store.rememberSearch('原始');
    await device.syncNow();
    await device.store.rememberSearch('更新');
    for (final invalid in [null, '*', 'W/"v1"', '"a", "b"', 'a,b']) {
      server.sendEtag = invalid != null;
      server.getEtagOverride = invalid;
      await expectLater(device.syncNow(), throwsA(isA<WebDavException>()));
    }
    expect(server.finalMoves, 1);
    expect(server.finalPuts, 0);
    expect(server.snapshot.recentSearches, ['原始']);
    expect(server.files.keys, [_FakeWebDavServer.path]);
  });

  test('persistent final PUT 409 stops after one retry', () async {
    final server = await _server();
    final device = await _device(server);
    await device.store.rememberSearch('原始');
    await device.syncNow();
    final lastSync = device.lastSyncAt;
    await device.store.rememberSearch('更新');
    server.moveError = 409;
    server.finalPutError = 409;
    await expectLater(
      device.syncNow(),
      throwsA(
        isA<WebDavException>().having((e) => e.statusCode, 'status', 409),
      ),
    );
    expect(server.finalPuts, 2);
    expect(device.lastSyncAt, lastSync);
    expect(server.snapshot.recentSearches, ['原始']);
    expect(server.files.keys, [_FakeWebDavServer.path]);
  });

  test('MKCOL 409 requires an accessible existing directory', () async {
    final server = await _server();
    server.existingDirectoryStatus = 409;
    final client = WebDavClient(
      server.config.copyWith(directory: 'guoapp/sub'),
    );
    await client.testConnection();
    expect(server.collections, contains('/dav/guoapp/sub/'));
    server.collections.clear();
    await expectLater(
      client.upload('sync-default.json', '{}', createOnly: true),
      throwsA(
        isA<WebDavException>().having((e) => e.statusCode, 'status', 409),
      ),
    );
    expect(server.finalPuts, 0);
    expect(server.files, isEmpty);
  });

  test('empty or damaged cloud data requires explicit recovery', () async {
    final server = await _server();
    final device = await _device(server);
    await device.store.rememberSearch('完整');
    for (final bytes in [
      <int>[],
      utf8.encode('{'),
      [0x1f, 0x8b, 0],
    ]) {
      server.files[_FakeWebDavServer.path] = (bytes: bytes, etag: '"bad"');
      await expectLater(device.syncNow(), throwsA(isA<WebDavException>()));
      expect(device.lastError, contains(bytes.isEmpty ? '为空' : '损坏'));
      await expectLater(
        device.pullOverwrite(),
        throwsA(isA<WebDavException>()),
      );
      expect(device.store.recentSearches, ['完整']);
      expect(server.putRequests, 0);
    }
    await device.pushOverwrite();
    expect(server.snapshot.recentSearches, ['完整']);
    expect(device.lastError, isNull);
  });

  test('reads legacy JSON and compresses only on the next change', () async {
    final server = await _server();
    final device = await _device(server);
    final history = [
      for (var i = 0; i < 300; i++)
        watching(
          Drama(
            id: 'hongguo:$i',
            source: 'hongguo',
            title: '短剧 $i',
            episodes: 50,
            cover: 'https://example.org/covers/$i.webp',
            description: List.generate(
              70,
              (j) => String.fromCharCode(0x4e00 + (i * 71 + j * j) % 6000),
            ).join(),
          ),
        ),
    ];
    final old = SyncSnapshot(
      history: history,
      favorites: const [],
      followStates: const {},
      meta: const SyncMeta(),
    );
    server.files[_FakeWebDavServer.path] = (
      bytes: utf8.encode(old.encode()),
      etag: '"legacy"',
    );
    await device.syncNow();
    expect(server.putRequests, 0);
    expect(device.store.watched('hongguo:299'), isNotNull);
    await device.store.rememberSearch('悬疑');
    await device.syncNow();
    final bytes = server.files[_FakeWebDavServer.path]!.bytes;
    expect(bytes.take(2), [0x1f, 0x8b]);
    final raw = gzip.decode(bytes);
    expect(bytes.length, lessThan(raw.length ~/ 2));
    final other = await _device(server);
    await other.pullOverwrite();
    expect(
      (await other.store.exportSyncSnapshot()).fingerprint,
      server.snapshot.fingerprint,
    );
    expect(other.store.recentSearches, ['悬疑']);
  });

  test(
    'invalid or oversized compressed files are never written back',
    () async {
      final server = await _server();
      final device = await _device(server);
      await device.store.rememberSearch('本地');
      final valid = gzip.encode(utf8.encode(SyncSnapshot.empty().encode()));
      for (final bytes in [
        [0x1f, 0x8b, 0, 0, 0, 0],
        valid.sublist(0, valid.length - 4),
        gzip.encode(List.filled(webDavMaxSyncBytes + 1, 32)),
      ]) {
        server.files[_FakeWebDavServer.path] = (
          bytes: bytes,
          etag: '"invalid"',
        );
        await expectLater(device.syncNow(), throwsA(isA<WebDavException>()));
        expect(device.store.recentSearches, ['本地']);
        expect(server.putRequests, 0);
      }
    },
  );

  test(
    'restart reuses validators only with a matching local snapshot',
    () async {
      final server = await _server();
      final store = await openStore();
      final first = WebDavSyncController(store);
      await first.saveConfig(server.config);
      await store.rememberSearch('甲');
      await first.syncNow();
      first.dispose();
      final second = WebDavSyncController(store);
      expect((await second.syncNow()).skipped, isTrue);
      await store.rememberSearch('乙');
      expect((await second.syncNow()).uploaded, isTrue);
      expect(server.notModified, 2);
      expect(server.downloadedBytes, 0);
      expect(server.lastMatch, '"v1"');
      second.dispose();
      await store.rememberSearch('丙');
      final third = WebDavSyncController(store);
      addTearDown(third.dispose);
      expect((await third.syncNow()).uploaded, isTrue);
      expect(server.downloadedBytes, greaterThan(0));
      expect(server.snapshot.recentSearches, unorderedEquals(['甲', '乙', '丙']));
    },
  );

  test('local changes during conditional GET are included on 304', () async {
    final server = await _server();
    final device = await _device(server);
    await device.syncNow();
    server.beforeGet = () => device.store.rememberSearch('临时修改');
    final result = await device.syncNow();
    expect(result.uploaded, isTrue);
    expect(server.notModified, 1);
    expect(server.snapshot.recentSearches, ['临时修改']);
  });

  test(
    'another profile cannot inherit a pending progress sync or baseline',
    () async {
      final server = await _server();
      final store = await openStore();
      await store.saveProfile(
        id: 'default',
        name: '管理员',
        sources: const [],
        download: true,
        pin: '123456',
      );
      await store.saveProfile(
        name: '访客',
        sources: const ['hongguo'],
        download: false,
      );
      final viewer = store.profiles.firstWhere((p) => !p.admin);
      final device = WebDavSyncController(
        store,
        startDelay: const Duration(hours: 1),
      );
      addTearDown(device.dispose);
      await device.saveConfig(server.config.copyWith(autoSync: true));
      await store.rememberSearch('管理员');
      await device.syncNow();
      await store.saveWatch(watching(drama('1')));
      await store.switchProfile(viewer.id);
      await device.onPaused();
      expect(server.putRequests, 1);
      await device.syncNow();
      expect(server.files.keys, contains('/dav/guoapp/sync-${viewer.id}.json'));
      expect(store.recentSearches, isEmpty);
      expect(store.watched('hongguo:1'), isNull);
    },
  );

  test('concurrent create and update re-read and merge after 412', () async {
    final server = await _server();
    final a = await _device(server);
    final b = await _device(server);
    for (var round = 1; round <= 2; round++) {
      await a.store.toggleFavorite(drama('a$round'));
      await b.store.toggleFavorite(drama('b$round'));
      server.beforePut = () async {
        await b.syncNow();
      };
      await a.syncNow();
      expect(server.conflicts, round);
      expect(server.snapshot.favorites, hasLength(2 * round));
      expect(a.store.favorites, hasLength(2 * round));
    }
    await b.syncNow();
    expect(b.store.favorites, hasLength(4));
  });

  test(
    'persistent conflicts stop after one retry without overwriting',
    () async {
      final server = await _server();
      final device = await _device(server);
      server.rejectWrites = true;
      await expectLater(
        device.syncNow(),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 412),
        ),
      );
      expect(server.conflicts, 2);
      expect(server.files, isEmpty);
      expect(device.lastSyncAt, isNull);
    },
  );

  test(
    'local edits during a merged PUT survive and sync on the next pass',
    () async {
      final server = await _server();
      final a = await _device(server);
      final b = await _device(server);
      await b.store.toggleFavorite(drama('remote'));
      await b.syncNow();
      await a.store.toggleFavorite(drama('local'));
      server.beforePut = () => a.store.rememberSearch('新增');
      await a.syncNow();
      expect(a.store.recentSearches, ['新增']);
      await a.syncNow();
      expect(a.store.favorites, hasLength(2));
      expect(server.snapshot.recentSearches, ['新增']);
    },
  );

  test(
    'missing GET ETag uses DAV properties before re-reading the file',
    () async {
      final server = await _server();
      server.sendEtag = false;
      server.serveProperties = true;
      final device = await _device(server);
      await device.syncNow();
      final initial = server.files[_FakeWebDavServer.path]!.etag;
      await device.store.rememberSearch('新剧');
      await device.syncNow();
      expect(server.propertyRequests, 1);
      expect(server.getRequests, 3);
      expect(server.lastMatch, initial);
      expect(server.snapshot.recentSearches, ['新剧']);
    },
  );

  test(
    'progress batches across episodes but edits and pause flush early',
    () async {
      final server = await _server();
      final device = await _device(server, autoSync: true);
      final item = drama('1');
      final first = _nextSync(device);
      for (var i = 1; i <= 5; i++) {
        await device.store.saveWatch(
          watching(item, episode: i),
          quiet: i.isEven,
        );
        device.onResumed();
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(server.getRequests, 0);
      await first;
      expect(server.putRequests, 1);
      expect(server.snapshot.history.single.episode, 5);
      final edit = _nextSync(device);
      await device.store.saveWatch(watching(item, episode: 6));
      await device.store.toggleFavorite(item);
      await edit.timeout(const Duration(milliseconds: 400));
      expect(server.snapshot.favorites.single.id, item.id);
      expect(server.snapshot.history.single.episode, 6);
      final pause = _nextSync(device);
      await device.store.saveWatch(watching(item, episode: 7), quiet: true);
      device.onPaused();
      await pause;
      expect(server.snapshot.history.single.episode, 7);
      expect(server.putRequests, 3);
    },
  );

  test(
    'WebDavClient tests connection, creates nested folder, uploads and handles 304',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp/sub',
        username: 'alice',
        password: 'secret',
      );
      final client = WebDavClient(config);

      await client.testConnection();
      expect(server.collections, contains('/dav/guoapp/'));
      expect(server.collections, contains('/dav/guoapp/sub/'));

      final missing = await client.download('sync-default.json');
      expect(missing.notFound, isTrue);

      final etag = await client.upload('sync-default.json', '{"hello":1}');
      expect(etag, isNotNull);

      final downloaded = await client.download('sync-default.json');
      expect(downloaded.content, '{"hello":1}');
      expect(downloaded.etag, etag);

      final cached = await client.download(
        'sync-default.json',
        ifNoneMatch: etag,
      );
      expect(cached.notModified, isTrue);

      final wrongPass = WebDavClient(config.copyWith(password: 'wrong'));
      await expectLater(
        wrongPass.testConnection(),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 401),
        ),
      );
    },
  );

  test(
    'two devices bidirectionally merge follows, unfollows, states and watch history',
    () async {
      final server = await _FakeWebDavServer.start();
      addTearDown(server.close);

      final storeA = await _newStore();
      final storeB = await _newStore();

      final config = WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: false,
      );
      final syncA = WebDavSyncController(storeA);
      final syncB = WebDavSyncController(storeB);
      addTearDown(() {
        syncA.dispose();
        syncB.dispose();
      });

      await syncA.saveConfig(config);
      await syncB.saveConfig(config);

      final drama1 = drama('1', title: '第一部', episodes: 50);
      final drama2 = drama('2', title: '第二部', episodes: 40);
      final drama3 = drama('3', title: '第三部', episodes: 60);

      await storeA.toggleFavorite(drama1);
      await storeA.toggleFavorite(drama2);
      await storeA.saveWatch(
        WatchEntry(
          drama: drama1,
          episode: 3,
          position: 25,
          duration: 100,
          updatedAt: DateTime.utc(2026, 11, 30, 10, 0),
        ),
      );

      final firstUpload = await syncA.syncNow();
      expect(firstUpload.uploaded, isTrue);
      expect(firstUpload.downloaded, isFalse);

      final bPull = await syncB.syncNow();
      expect(bPull.downloaded, isTrue);
      expect(storeB.favorites.map((d) => d.id).toSet(), {drama1.id, drama2.id});
      expect(storeB.watched(drama1.id)?.episode, 3);

      await storeB.toggleFavorite(drama2);
      await storeB.toggleFavorite(drama3);
      await storeB.refreshDrama(drama('1', title: '第一部', episodes: 58));
      await storeB.markUpdatesRead(drama1.id);
      await storeB.saveWatch(
        WatchEntry(
          drama: drama1,
          episode: 6,
          position: 40,
          duration: 100,
          updatedAt: DateTime.utc(2026, 11, 30, 11, 0),
        ),
      );

      await syncB.syncNow();

      final aMerge = await syncA.syncNow();
      expect(aMerge.downloaded, isTrue);
      expect(storeA.favorites.map((d) => d.id).toSet(), {drama1.id, drama3.id});
      expect(storeA.isFavorite(drama2.id), isFalse);
      expect(storeA.watched(drama1.id)?.episode, 6);
      expect(storeA.following(drama1.id)?.knownEpisodes, 58);
      expect(storeA.following(drama1.id)?.readEpisodes, 58);

      final backupJson = await storeA.exportBackup();
      expect(backupJson, isNot(contains('secret')));
      expect(backupJson, isNot(contains(server.baseUrl)));
    },
  );

  test('pushOverwrite and pullOverwrite replace target directly', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);

    final storeA = await _newStore();
    final storeB = await _newStore();
    final syncA = WebDavSyncController(storeA);
    final syncB = WebDavSyncController(storeB);
    addTearDown(() {
      syncA.dispose();
      syncB.dispose();
    });

    final config = WebDavConfig(
      url: server.baseUrl,
      directory: 'guoapp',
      username: 'alice',
      password: 'secret',
      autoSync: false,
    );
    await syncA.saveConfig(config);
    await syncB.saveConfig(config);

    final d1 = drama('1', title: '甲');
    final d2 = drama('2', title: '乙');
    await storeA.toggleFavorite(d1);
    await storeA.rememberSearch('甜宠');
    await storeA.rememberSearch('悬疑');
    await syncA.pushOverwrite();

    await storeB.toggleFavorite(d2);
    await storeB.rememberSearch('古装');
    await syncB.pullOverwrite();
    expect(storeB.favorites.map((d) => d.id).toList(), [d1.id]);
    expect(storeB.recentSearches, ['悬疑', '甜宠']);

    await storeB.forgetSearch('甜宠');
    await storeB.rememberSearch('重生');
    await syncB.syncNow();

    final mergedA = await syncA.syncNow();
    expect(mergedA.downloaded, isTrue);
    expect(storeA.recentSearches, ['重生', '悬疑']);

    await storeA.clearRecentSearches();
    await syncA.syncNow();
    await syncB.syncNow();
    expect(storeB.recentSearches, isEmpty);
  });

  test('auto sync debounces edits and flushes dirty state on pause', () async {
    final server = await _FakeWebDavServer.start();
    addTearDown(server.close);

    final store = await _newStore();
    final controller = WebDavSyncController(
      store,
      startDelay: const Duration(hours: 1),
      debounceDelay: const Duration(hours: 1),
    );
    addTearDown(() {
      controller.dispose();
    });

    await controller.saveConfig(
      WebDavConfig(
        url: server.baseUrl,
        directory: 'guoapp',
        username: 'alice',
        password: 'secret',
        autoSync: true,
      ),
    );

    final flush = controller.onPaused();
    await store.saveWatch(watching(drama('1'), episode: 2), quiet: true);
    await flush;
    expect(server.files.containsKey('/dav/guoapp/sync-default.json'), isTrue);
    final uploaded = server.snapshot;
    expect(uploaded.history.single.episode, 2);
  });

  test(
    'WebDavClient follows cross-origin GET 302 without leaking credentials and sends identity encoding',
    () async {
      String? cdnAuth;
      String? cdnIfNoneMatch;
      String? cdnAcceptEncoding;
      var cdnPutHits = 0;

      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => cdn.close(force: true));
      cdn.listen((request) async {
        if (request.method == 'PUT') {
          cdnPutHits++;
          request.response.statusCode = HttpStatus.created;
          await request.response.close();
          return;
        }
        if (request.uri.path == '/hop') {
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, '/final');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/unauth') {
          cdnAuth = request.headers.value(HttpHeaders.authorizationHeader);
          request.response
            ..statusCode = HttpStatus.unauthorized
            ..headers.set(
              HttpHeaders.wwwAuthenticateHeader,
              'Digest realm="cdn", nonce="123"',
            );
          await request.response.close();
          return;
        }
        cdnAuth = request.headers.value(HttpHeaders.authorizationHeader);
        cdnIfNoneMatch = request.headers.value(HttpHeaders.ifNoneMatchHeader);
        cdnAcceptEncoding = request.headers.value(
          HttpHeaders.acceptEncodingHeader,
        );
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set(HttpHeaders.etagHeader, '"cdn-v1"')
          ..write('{"from":"cdn"}');
        await request.response.close();
      });

      String? davAcceptEncoding;
      final dav = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => dav.close(force: true));
      dav.listen((request) async {
        final expected = 'Basic ${base64Encode(utf8.encode('alice:secret'))}';
        if (request.headers.value(HttpHeaders.authorizationHeader) !=
            expected) {
          request.response.statusCode = HttpStatus.unauthorized;
          await request.response.close();
          return;
        }
        if (request.method == 'GET') {
          davAcceptEncoding = request.headers.value(
            HttpHeaders.acceptEncodingHeader,
          );
          final target = request.uri.path.endsWith('/unauth.json')
              ? 'http://127.0.0.1:${cdn.port}/unauth'
              : 'http://127.0.0.1:${cdn.port}/hop';
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, target);
          await request.response.close();
          return;
        }
        if (request.method == 'PUT') {
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:${cdn.port}/upload',
            );
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
      });

      final client = WebDavClient(
        WebDavConfig(
          url: 'http://127.0.0.1:${dav.port}/dav/',
          directory: 'guoapp',
          username: 'alice',
          password: 'secret',
        ),
      );

      final result = await client.download(
        'sync-default.json',
        ifNoneMatch: '"stale-etag"',
      );
      expect(result.content, '{"from":"cdn"}');
      expect(result.etag, isNull);
      expect(davAcceptEncoding, 'identity');
      expect(cdnAcceptEncoding, 'identity');
      expect(cdnAuth, isNull);
      expect(cdnIfNoneMatch, isNull);

      await expectLater(
        client.download('unauth.json'),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 401),
        ),
      );
      expect(cdnAuth, isNull);

      await expectLater(
        client.upload('sync-default.json', '{"local":1}'),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'status', 302),
        ),
      );
      expect(cdnPutHits, 0);
    },
  );
}
