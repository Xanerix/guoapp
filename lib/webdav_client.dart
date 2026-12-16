import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'app_language.dart';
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
}

class WebDavClient {
  WebDavClient(
    this.config, {
    Duration? timeout,
    HttpClient Function()? httpClientFactory,
  }) : _timeout = timeout ?? const Duration(seconds: 20),
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final WebDavConfig config;
  final Duration _timeout;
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
      final response = await _send(
        client,
        'GET',
        uri,
        headers: {
          HttpHeaders.acceptEncodingHeader: 'identity',
          if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
            HttpHeaders.ifNoneMatchHeader: ifNoneMatch,
        },
        readLimit: webDavMaxSyncBytes,
      );
      if (response.status == HttpStatus.notModified) {
        return WebDavDownload(
          notModified: true,
          etag: response.etag ?? ifNoneMatch,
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
        return WebDavDownload(content: utf8.decode(data), etag: response.etag);
      } on FormatException {
        throw WebDavException(tr('云端同步文件编码无效'));
      }
    });
  }

  Future<String?> upload(
    String fileName,
    String content, {
    String? ifMatch,
    bool createOnly = false,
  }) async {
    config.validate();
    final raw = utf8.encode(content);
    if (raw.length > webDavMaxSyncBytes) {
      throw WebDavException(tr('同步数据超过 8 MiB 上限，请先整理记录'));
    }
    final compressed = gzip.encode(raw);
    final useGzip = compressed.length < raw.length;
    final bytes = useGzip ? compressed : raw;
    final headers = {
      HttpHeaders.contentTypeHeader: useGzip
          ? 'application/gzip'
          : 'application/json; charset=utf-8',
      HttpHeaders.ifMatchHeader: ?ifMatch,
      if (createOnly) HttpHeaders.ifNoneMatchHeader: '*',
    };
    return _withClient((client) async {
      final uri = config.fileUri(fileName);
      var response = await _send(
        client,
        'PUT',
        uri,
        headers: headers,
        body: bytes,
      );
      if (response.status == HttpStatus.notFound ||
          response.status == HttpStatus.conflict) {
        await _ensureDirectory(client);
        response = await _send(
          client,
          'PUT',
          uri,
          headers: headers,
          body: bytes,
        );
      }
      _expectStatus(response.status, const {200, 201, 204});
      return response.etag;
    });
  }

  Future<void> _ensureDirectory(HttpClient client) async {
    for (final dirUri in config.directoryUris()) {
      final res = await _send(client, 'MKCOL', dirUri);
      if (const {200, 201, 204, 301, 302, 405}.contains(res.status)) {
        continue;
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
    Map<String, String> headers = const {},
    List<int>? body,
    int? readLimit,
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
    final isRead = method == 'GET' || method == 'HEAD';
    final redirectable = response.statusCode == HttpStatus.seeOther
        ? isRead
        : const {301, 302, 307, 308}.contains(response.statusCode);
    if (redirects < 5 && redirectable) {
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
        headers: headers,
        body: body,
        readLimit: readLimit,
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
