import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/lan_webdav_server.dart';
import 'package:duanju_app/webdav_sync_data.dart';
import 'package:flutter_test/flutter_test.dart';

Future<({int status, String body})> _send(
  HttpClient client,
  String method,
  Uri uri, {
  String? contentType,
  List<int>? bytes,
}) async {
  final request = await client.openUrl(method, uri);
  if (contentType != null) {
    request.headers.set(HttpHeaders.contentTypeHeader, contentType);
  }
  if (bytes != null) {
    request.add(bytes);
  }
  final response = await request.close();
  final body = await utf8.decodeStream(response);
  return (status: response.statusCode, body: body);
}

void main() {
  test(
    'serves WebDAV form without leaking old password and validates config',
    () async {
      final server = await LanWebDavServer.start(
        initial: const WebDavConfig(
          url: 'https://dav.example.com/dav/',
          directory: 'guoapp',
          username: 'alice',
          password: 'existing-secret-password',
          autoSync: true,
        ),
        resolveAddresses: () async => ['127.0.0.1'],
        bindAddress: InternetAddress.loopbackIPv4,
      );
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await server.close();
      });

      final base = Uri.parse(server.urls.single);
      final wrong = await _send(client, 'GET', base.replace(path: '/wrong/'));
      expect(wrong.status, HttpStatus.notFound);

      final page = await _send(client, 'GET', base);
      expect(page.status, HttpStatus.ok);
      expect(page.body, contains('局域网配置 WebDAV'));
      expect(page.body, contains('https://dav.example.com/dav/'));
      expect(page.body, isNot(contains('existing-secret-password')));

      final bad = await _send(
        client,
        'POST',
        base.resolve('config'),
        contentType: 'application/json; charset=utf-8',
        bytes: utf8.encode(jsonEncode({'url': 'ftp://bad.example.com'})),
      );
      expect(bad.status, HttpStatus.badRequest);

      final ok = await _send(
        client,
        'POST',
        base.resolve('config'),
        contentType: 'application/json; charset=utf-8',
        bytes: utf8.encode(
          jsonEncode({
            'url': 'https://dav.jianguoyun.com/dav/',
            'directory': 'xiaoguo',
            'username': 'bob',
            'password': '',
            'keepPassword': true,
          }),
        ),
      );
      expect(ok.status, HttpStatus.ok);
      final received = await server.received;
      expect(received.url, 'https://dav.jianguoyun.com/dav/');
      expect(received.directory, 'xiaoguo');
      expect(received.username, 'bob');
      expect(received.password, 'existing-secret-password');
    },
  );
}
