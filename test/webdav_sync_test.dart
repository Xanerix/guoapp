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
  final Map<String, ({String content, String etag})> files = {};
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
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        request.response.statusCode = collections.contains(normalized)
            ? 207
            : HttpStatus.notFound;
        await request.response.close();
      case 'MKCOL':
        final normalized = reqPath.endsWith('/') ? reqPath : '$reqPath/';
        if (collections.contains(normalized)) {
          request.response.statusCode = HttpStatus.methodNotAllowed;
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
        final entry = files[reqPath];
        if (entry == null) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        if (request.headers.value(HttpHeaders.ifNoneMatchHeader) == entry.etag) {
          request.response
            ..statusCode = HttpStatus.notModified
            ..headers.set(HttpHeaders.etagHeader, entry.etag);
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..headers.set(HttpHeaders.etagHeader, entry.etag)
          ..write(entry.content);
        await request.response.close();
      case 'PUT':
        putRequests++;
        final slash = reqPath.lastIndexOf('/');
        final parent = slash <= 0 ? '/' : '${reqPath.substring(0, slash)}/';
        if (!collections.contains(parent)) {
          request.response.statusCode = HttpStatus.conflict;
          await request.response.close();
          return;
        }
        final content = await utf8.decoder.bind(request).join();
        final etag = '"v${++_rev}"';
        files[reqPath] = (content: content, etag: etag);
        request.response
          ..statusCode = HttpStatus.created
          ..headers.set(HttpHeaders.etagHeader, etag);
        await request.response.close();
      default:
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
    }
  }
}

Future<LocalStore> _newStore() => openStore(const {}, null, temporaryFiles());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('WebDavClient tests connection, creates nested folder, uploads and handles 304', () async {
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
  });

  test('two devices bidirectionally merge follows, unfollows, states and watch history', () async {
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
  });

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

    await store.saveWatch(watching(drama('1'), episode: 2), quiet: true);
    expect(server.putRequests, 0);

    controller.onPaused();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(server.files.containsKey('/dav/guoapp/sync-default.json'), isTrue);
    final uploaded = SyncSnapshot.decode(
      server.files['/dav/guoapp/sync-default.json']!.content,
    );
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
      expect(result.etag, '"cdn-v1"');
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
