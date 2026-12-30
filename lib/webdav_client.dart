import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

import 'app_language.dart';
import 'diary_service.dart';
import 'webdav_sync_data.dart';

class WebDavException implements Exception {
  const WebDavException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class _SyncBuffer implements Sink<List<int>> {
  final _bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (_bytes.length + chunk.length > webDavMaxSyncBytes) {
      throw WebDavException(tr('云端同步文件过大'));
    }
    _bytes.add(chunk);
  }

  @override
  void close() {}

  static List<int> decompress(List<int> bytes) {
    final output = _SyncBuffer();
    gzip.decoder.startChunkedConversion(output)
      ..add(bytes)
      ..close();
    if (bytes.length < 18) throw const FormatException();
    final size = Uint8List.fromList(bytes.sublist(bytes.length - 4));
    if (ByteData.sublistView(size).getUint32(0, Endian.little) !=
        output._bytes.length) {
      throw const FormatException();
    }
    return output._bytes.takeBytes();
  }
}

class WebDavDamagedFile extends WebDavException {
  WebDavDamagedFile({bool empty = false})
    : super(
        empty
            ? tr('云端同步文件为空。请在记录完整的设备上选择「覆盖同步 → 用本机覆盖云端」。')
            : tr('云端同步文件损坏。请在记录完整的设备上选择「覆盖同步 → 用本机覆盖云端」。'),
      );
}

class WebDavDownload {
  const WebDavDownload({
    this.content,
    this.etag,
    this.notFound = false,
    this.notModified = false,
  });

  final String? content;
  final String? etag;
  final bool notFound;
  final bool notModified;

  SyncSnapshot decodeSnapshot() {
    try {
      return SyncSnapshot.decode(content!);
    } on FormatException catch (error) {
      if (error.source == null) throw WebDavException(error.message);
      throw WebDavDamagedFile();
    } on TypeError {
      throw WebDavDamagedFile();
    }
  }
}

class WebDavClient {
  WebDavClient(
    this.config, {
    this.preferences,
    Duration? timeout,
    HttpClient Function()? httpClientFactory,
  }) : _timeout = timeout ?? const Duration(seconds: 20),
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final WebDavConfig config;
  final SharedPreferences? preferences;
  final Duration _timeout;
  bool _moveUnsupported = false;
  bool? _conditionalMove;
  bool _checkedPending = false;
  late final _pendingKey =
      'webdav.staging.${jsonEncode([config.targetDirectoryUri().toString(), config.username])}';
  final HttpClient Function() _httpClientFactory;

  bool get _hasCredentials =>
      config.username.isNotEmpty || config.password.isNotEmpty;

  String get _basicHeader =>
      'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}';

  Future<void> testConnection() async {
    config.validate();
    await _withClient((client) async {
      final base = config.baseUri();
      final probe = await _send(
        client,
        'PROPFIND',
        base,
        headers: const {'Depth': '0'},
      );
      if (probe.status == HttpStatus.methodNotAllowed ||
          probe.status == HttpStatus.notImplemented) {
        final fallback = await _send(client, 'OPTIONS', base);
        _expectStatus(fallback.status, const {200, 204, 207});
      } else {
        _expectStatus(probe.status, const {200, 204, 207});
      }
      await _ensureDirectory(client);
    });
  }

  Future<WebDavDownload> download(
    String fileName, {
    String? ifNoneMatch,
  }) async {
    config.validate();
    return _withClient((client) async {
      final uri = config.fileUri(fileName);
      Future<({int status, String? etag, List<int>? body})> get(String? tag) =>
          _send(
            client,
            'GET',
            uri,
            headers: {
              HttpHeaders.acceptEncodingHeader: 'identity',
              HttpHeaders.ifNoneMatchHeader: ?tag,
            },
            readLimit: webDavMaxSyncBytes,
          );
      var validator = _validEtag(ifNoneMatch);
      var response = await get(validator);
      if (validator != null &&
          response.status == HttpStatus.preconditionFailed) {
        validator = null;
        response = await get(null);
      }
      if (validator != null && response.status == HttpStatus.notModified) {
        return WebDavDownload(
          notModified: true,
          etag: response.etag ?? validator,
        );
      }
      if (response.status == HttpStatus.notFound ||
          response.status == HttpStatus.gone) {
        return const WebDavDownload(notFound: true);
      }
      _expectStatus(response.status, const {200});
      final bytes = response.body;
      if (bytes == null) {
        throw WebDavException(tr('云端同步文件过大'));
      }
      try {
        final compressed =
            bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;
        final data = compressed ? _SyncBuffer.decompress(bytes) : bytes;
        final content = utf8.decode(data);
        if (content.trim().isEmpty) throw WebDavDamagedFile(empty: true);
        return WebDavDownload(content: content, etag: response.etag);
      } on FormatException {
        throw WebDavDamagedFile();
      }
    });
  }

  static final _quotedTag = RegExp(r'^(?:W/)?"[\x21\x23-\x7e\x80-\xff]*"$');
  static final _bareTag = RegExp(r'^[a-zA-Z0-9._:+/=-]+$');

  static String? _validEtag(String? value) {
    if (value == null) return null;
    return _quotedTag.hasMatch(value) || _bareTag.hasMatch(value)
        ? value
        : null;
  }

  static String? writeEtag(String? value) =>
      value == null || value.startsWith('W/') ? null : _validEtag(value);

  Future<String?> propertyEtag(String fileName) async {
    final uri = config.fileUri(fileName);
    final response = await _withClient(
      (client) => _send(
        client,
        'PROPFIND',
        uri,
        headers: const {
          'Depth': '0',
          'Content-Type': 'application/xml; charset=utf-8',
        },
        body: utf8.encode(
          '<propfind xmlns="DAV:"><prop><getetag/></prop></propfind>',
        ),
        readLimit: 64 * 1024,
        followRedirects: false,
      ),
    );
    if (response.status == HttpStatus.tooManyRequests) {
      _expectStatus(response.status, const {207});
    }
    final body = response.body;
    if (response.status != 207 || body == null) return null;
    try {
      final root = XmlDocument.parse(utf8.decode(body)).rootElement;
      final resource = root
          .findElements('response', namespaceUri: 'DAV:')
          .singleOrNull;
      final href = resource
          ?.getElement('href', namespaceUri: 'DAV:')
          ?.innerText
          .trim();
      if (resource == null ||
          href == null ||
          href.isEmpty ||
          uri.resolve(href) != uri) {
        return null;
      }
      for (final item in resource.findElements(
        'propstat',
        namespaceUri: 'DAV:',
      )) {
        final status = item
            .getElement('status', namespaceUri: 'DAV:')
            ?.innerText
            .trim();
        if (status == null ||
            !RegExp(r'^HTTP/\S+\s+200(?:\s|$)').hasMatch(status)) {
          continue;
        }
        final prop = item.getElement('prop', namespaceUri: 'DAV:');
        final tag = prop
            ?.getElement('getetag', namespaceUri: 'DAV:')
            ?.innerText
            .trim();
        if (tag != null) return writeEtag(tag);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<String?> upload(
    String fileName,
    String content, {
    String? ifMatch,
    bool createOnly = false,
    bool preferPut = false,
  }) async {
    config.validate();
    final raw = utf8.encode(content);
    if (raw.length > webDavMaxSyncBytes) {
      throw WebDavException(tr('同步数据超过 8 MiB 上限，请先整理记录'));
    }
    final compressed = gzip.encode(raw);
    final useGzip = compressed.length < raw.length;
    final bytes = useGzip ? compressed : raw;
    final uri = config.fileUri(fileName);
    final contentType = useGzip
        ? 'application/gzip'
        : 'application/json; charset=utf-8';
    final bare = ifMatch != null && _bareTag.hasMatch(ifMatch);
    final mode = createOnly
        ? 'create'
        : ifMatch == null
        ? 'overwrite'
        : bare
        ? 'bare'
        : 'quoted';
    return _withClient((client) async {
      if (!_checkedPending) {
        _checkedPending = true;
        final pending =
            preferences?.getStringList(_pendingKey) ?? const <String>[];
        for (final name in pending.take(4)) {
          if (RegExp(r'^guoapp-[0-9a-f]{32}\.tmp$').hasMatch(name)) {
            await _removeTemp(client, name);
          }
        }
      }
      Future<String?> direct() async {
        DiaryService.add(
          '[WebDAV] direct PUT mode=$mode',
          event: 'webdav.write',
        );
        for (var attempt = 0; ; attempt++) {
          final response = await _send(
            client,
            'PUT',
            uri,
            headers: {
              HttpHeaders.contentTypeHeader: contentType,
              HttpHeaders.ifMatchHeader: ?ifMatch,
              if (createOnly) HttpHeaders.ifNoneMatchHeader: '*',
            },
            body: bytes,
          );
          if (attempt == 0 && const {404, 409}.contains(response.status)) {
            await _ensureDirectory(client);
            continue;
          }
          _expectStatus(response.status, const {200, 201, 204});
          return response.etag;
        }
      }

      if (_moveUnsupported ||
          bare ||
          (ifMatch != null && (preferPut || _conditionalMove == false))) {
        return direct();
      }
      for (var attempt = 0; ; attempt++) {
        final name = _tempName();
        final source = config.fileUri(name);
        await _trackTemp(name, true);
        var cleanup = true;
        try {
          final staged = await _send(
            client,
            'PUT',
            source,
            operation: 'temporary PUT',
            headers: {
              HttpHeaders.contentTypeHeader: contentType,
              HttpHeaders.ifNoneMatchHeader: '*',
            },
            body: bytes,
            followRedirects: false,
          );
          if (attempt == 0 && const {404, 409}.contains(staged.status)) {
            await _ensureDirectory(client);
            continue;
          }
          if (staged.status == 412) {
            cleanup = false;
            await _trackTemp(name, false);
          }
          if (staged.status == 409 && ifMatch != null) break;
          _expectStatus(staged.status, const {200, 201, 204});
          if (ifMatch != null) {
            _conditionalMove ??= await _probeCondition(client, source);
            if (_conditionalMove == false) break;
          }
          final result = await _move(client, source, uri, ifMatch, createOnly);
          if (result.status == 405 || result.status == 501) {
            _moveUnsupported = true;
            break;
          }
          if (result.status == 409 && !createOnly) break;
          _expectStatus(result.status, const {201, 204});
          cleanup = false;
          await _trackTemp(name, false);
          return result.etag;
        } finally {
          if (cleanup) await _removeTemp(client, name);
        }
      }
      return direct();
    });
  }

  String _tempName() {
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return 'guoapp-$id.tmp';
  }

  Future<void> _trackTemp(String name, bool add) async {
    final prefs = preferences;
    if (prefs == null) return;
    final pending = prefs.getStringList(_pendingKey) ?? <String>[];
    if (add) {
      pending.add(name);
    } else {
      pending.remove(name);
    }
    if (pending.isEmpty) {
      await prefs.remove(_pendingKey);
    } else {
      await prefs.setStringList(_pendingKey, pending);
    }
  }

  Future<void> _removeTemp(HttpClient client, String name) async {
    try {
      final result = await _send(
        client,
        'DELETE',
        config.fileUri(name),
        followRedirects: false,
      );
      if (const {200, 204, 404, 410}.contains(result.status)) {
        await _trackTemp(name, false);
      }
    } catch (_) {}
  }

  Future<({int status, String? etag, List<int>? body})> _move(
    HttpClient client,
    Uri source,
    Uri destination,
    String? etag,
    bool createOnly, {
    bool probe = false,
  }) => _send(
    client,
    'MOVE',
    source,
    operation: probe ? 'probe MOVE' : 'final MOVE',
    followRedirects: false,
    headers: {
      'Destination': destination.toString(),
      'Overwrite': createOnly ? 'F' : 'T',
      if (etag != null) 'If': '<$destination> ([$etag])',
    },
  );

  Future<bool> _probeCondition(HttpClient client, Uri source) async {
    final probe = _tempName();
    await _trackTemp(probe, true);
    final response = await _move(
      client,
      source,
      config.fileUri(probe),
      '"missing"',
      true,
      probe: true,
    );
    if (response.status == 201 || response.status == 204) {
      await _removeTemp(client, probe);
      return false;
    }
    await _trackTemp(probe, false);
    if (response.status == 405 || response.status == 501) {
      _moveUnsupported = true;
    }
    _expectStatus(response.status, const {400, 405, 409, 412, 501});
    return response.status == 412;
  }

  Future<void> _ensureDirectory(HttpClient client) async {
    for (final dirUri in config.directoryUris()) {
      final res = await _send(client, 'MKCOL', dirUri);
      if (const {200, 201, 204, 301, 302, 405}.contains(res.status)) {
        continue;
      }
      if (res.status == HttpStatus.conflict) {
        final check = await _send(
          client,
          'PROPFIND',
          dirUri,
          headers: const {'Depth': '0'},
        );
        if (const {200, 207}.contains(check.status)) continue;
      }
      _expectStatus(res.status, const {201});
    }
  }

  Future<T> _withClient<T>(Future<T> Function(HttpClient client) action) async {
    final client = _httpClientFactory();
    client.connectionTimeout = _timeout;
    try {
      return await action(client).timeout(_timeout);
    } on WebDavException {
      rethrow;
    } on TimeoutException {
      throw WebDavException(tr('连接 WebDAV 超时，请检查网络与服务器地址'));
    } on HandshakeException {
      throw WebDavException(tr('WebDAV TLS/HTTPS 证书校验失败'));
    } on SocketException catch (error) {
      throw WebDavException(tr('无法连接 WebDAV 服务器：{0}', [error.message]));
    } on HttpException catch (error) {
      throw WebDavException(tr('WebDAV 网络请求失败：{0}', [error.message]));
    } on FormatException catch (error) {
      throw WebDavException(error.message);
    } finally {
      client.close(force: true);
    }
  }

  Future<({int status, String? etag, List<int>? body})> _send(
    HttpClient client,
    String method,
    Uri uri, {
    String? operation,
    Map<String, String> headers = const {},
    List<int>? body,
    int? readLimit,
    bool followRedirects = true,
    bool useDigestFallback = false,
    bool sendCredentials = true,
    int redirects = 0,
  }) async {
    final request = await client.openUrl(method, uri);
    request.followRedirects = false;
    for (final entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }
    if (sendCredentials && !useDigestFallback && _hasCredentials) {
      request.headers.set(HttpHeaders.authorizationHeader, _basicHeader);
    }
    if (body != null) {
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close();
    if (response.statusCode == HttpStatus.conflict ||
        (response.statusCode == HttpStatus.preconditionFailed &&
            operation != 'probe MOVE')) {
      DiaryService.add(
        '[WebDAV] ${operation ?? method} HTTP ${response.statusCode}',
        event: 'webdav.conflict',
      );
    }
    final isRead = method == 'GET' || method == 'HEAD';
    final redirectable = response.statusCode == HttpStatus.seeOther
        ? isRead
        : const {301, 302, 307, 308}.contains(response.statusCode);
    if (followRedirects && redirects < 5 && redirectable) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location != null && location.isNotEmpty) {
        final next = uri.resolve(location);
        final validTarget =
            (next.scheme == 'http' || next.scheme == 'https') &&
            next.host.isNotEmpty;
        final sameHost = next.host.toLowerCase() == uri.host.toLowerCase();
        final samePort =
            next.port == uri.port ||
            (uri.scheme == 'http' &&
                next.scheme == 'https' &&
                uri.port == 80 &&
                next.port == 443);
        final sameAuthority = sameHost && samePort;
        final safeScheme =
            next.scheme == uri.scheme ||
            (uri.scheme == 'http' && next.scheme == 'https');
        if (validTarget && safeScheme && (sameAuthority || isRead)) {
          final nextSendCredentials = sendCredentials && sameAuthority;
          if (!nextSendCredentials) {
            client.authenticate = null;
          }
          final nextHeaders = nextSendCredentials
              ? headers
              : {
                  for (final entry in headers.entries)
                    if (entry.key.toLowerCase() !=
                            HttpHeaders.authorizationHeader &&
                        entry.key.toLowerCase() !=
                            HttpHeaders.ifNoneMatchHeader)
                      entry.key: entry.value,
                };
          await response.drain<void>();
          return _send(
            client,
            method,
            next,
            operation: operation,
            headers: nextHeaders,
            body: body,
            readLimit: readLimit,
            useDigestFallback: nextSendCredentials && useDigestFallback,
            sendCredentials: nextSendCredentials,
            redirects: redirects + 1,
          );
        }
      }
    }
    final wwwAuth = response.headers.value(HttpHeaders.wwwAuthenticateHeader);
    if (sendCredentials &&
        !useDigestFallback &&
        _hasCredentials &&
        response.statusCode == HttpStatus.unauthorized &&
        wwwAuth != null &&
        wwwAuth.toLowerCase().contains('digest')) {
      await response.drain<void>();
      final attempted = <String>{};
      client.authenticate = (authUri, scheme, realm) async {
        if (authUri.host.toLowerCase() != uri.host.toLowerCase() ||
            authUri.port != uri.port) {
          return false;
        }
        final key = '${authUri.origin}|$scheme|$realm';
        if (!attempted.add(key)) return false;
        if (scheme.toLowerCase() == 'digest') {
          client.addCredentials(
            authUri,
            realm ?? '',
            HttpClientDigestCredentials(config.username, config.password),
          );
          return true;
        }
        client.addCredentials(
          authUri,
          realm ?? '',
          HttpClientBasicCredentials(config.username, config.password),
        );
        return true;
      };
      return _send(
        client,
        method,
        uri,
        operation: operation,
        headers: headers,
        body: body,
        readLimit: readLimit,
        followRedirects: followRedirects,
        useDigestFallback: true,
        sendCredentials: true,
        redirects: redirects,
      );
    }
    if (readLimit == null) {
      await response.drain<void>();
      return (
        status: response.statusCode,
        etag: sendCredentials
            ? response.headers.value(HttpHeaders.etagHeader)
            : null,
        body: const <int>[],
      );
    }
    final bytes = await _readLimited(response, readLimit);
    return (
      status: response.statusCode,
      etag: sendCredentials
          ? response.headers.value(HttpHeaders.etagHeader)
          : null,
      body: bytes,
    );
  }

  Future<List<int>?> _readLimited(
    HttpClientResponse response,
    int limit,
  ) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (buffer.length + chunk.length > limit) return null;
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }

  void _expectStatus(int status, Set<int> allowed) {
    if (allowed.contains(status)) return;
    switch (status) {
      case HttpStatus.unauthorized:
        throw WebDavException(
          tr('WebDAV 账号或密码错误'),
          statusCode: HttpStatus.unauthorized,
        );
      case HttpStatus.forbidden:
        throw WebDavException(
          tr('WebDAV 没有访问或写入权限'),
          statusCode: HttpStatus.forbidden,
        );
      case HttpStatus.notFound:
        throw WebDavException(
          tr('WebDAV 路径不存在，请检查服务器地址'),
          statusCode: HttpStatus.notFound,
        );
      case HttpStatus.tooManyRequests:
        throw WebDavException(
          tr('WebDAV 请求过于频繁，请稍后再试'),
          statusCode: HttpStatus.tooManyRequests,
        );
      case HttpStatus.insufficientStorage:
        throw WebDavException(
          tr('WebDAV 云端存储空间不足'),
          statusCode: HttpStatus.insufficientStorage,
        );
      default:
        throw WebDavException(
          tr('WebDAV 请求失败（HTTP {0}）', [status]),
          statusCode: status,
        );
    }
  }
}
