import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'app_build.dart';
import 'app_language.dart';
import 'lan_module_server.dart';
import 'webdav_sync_data.dart';

const _maxBodyBytes = 16 * 1024;

class LanWebDavServer {
  LanWebDavServer._(
    this._server,
    this.token,
    this.addresses,
    this._initial,
  ) {
    _server.listen(_handle, onError: (_, _) {});
  }

  final HttpServer _server;
  final String token;
  final List<String> addresses;
  final WebDavConfig _initial;
  final _received = Completer<WebDavConfig>();
  var _closed = false;

  int get port => _server.port;

  Future<WebDavConfig> get received => _received.future;

  List<String> get urls => [
    for (final host in addresses) 'http://$host:$port/$token/',
  ];

  static Future<LanWebDavServer> start({
    WebDavConfig initial = const WebDavConfig(),
    Future<List<String>> Function()? resolveAddresses,
    InternetAddress? bindAddress,
  }) async {
    final addresses = await (resolveAddresses ?? localLanAddresses)();
    final server = await HttpServer.bind(
      bindAddress ?? InternetAddress.anyIPv4,
      0,
    );
    final token = _randomToken();
    return LanWebDavServer._(server, token, addresses, initial);
  }

  static String _randomToken() {
    final random = Random.secure();
    return List.generate(
      12,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final segments = request.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .toList();
      if (segments.isEmpty || segments.first != token) {
        await _respond(request, HttpStatus.notFound, tr('页面不存在'));
        return;
      }
      final route = segments.length == 1 ? '' : segments.sublist(1).join('/');
      if (request.method == 'GET' && route.isEmpty) {
        await _respond(
          request,
          HttpStatus.ok,
          _pageHtml(token, _initial),
          contentType: ContentType.html,
        );
        return;
      }
      if (request.method == 'POST' && route == 'config') {
        await _handleConfig(request);
        return;
      }
      await _respond(request, HttpStatus.methodNotAllowed, tr('不支持的请求'));
    } catch (_) {
      try {
        await _respond(request, HttpStatus.internalServerError, tr('处理失败，请重试'));
      } catch (_) {}
    }
  }

  Future<void> _handleConfig(HttpRequest request) async {
    if (_received.isCompleted) {
      await _respond(request, HttpStatus.conflict, tr('已收到配置，请在目标设备确认'));
      return;
    }
    final bytes = await _readLimited(request, _maxBodyBytes);
    if (bytes == null) {
      await _respond(request, HttpStatus.requestEntityTooLarge, tr('提交内容过大'));
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      await _respond(request, HttpStatus.badRequest, tr('提交格式无效'));
      return;
    }
    if (decoded is! Map) {
      await _respond(request, HttpStatus.badRequest, tr('提交格式无效'));
      return;
    }
    final url = decoded['url'] is String ? (decoded['url'] as String).trim() : '';
    final directory = decoded['directory'] is String
        ? (decoded['directory'] as String).trim()
        : appSlug;
    final username = decoded['username'] is String
        ? (decoded['username'] as String).trim()
        : '';
    final rawPassword = decoded['password'] is String
        ? decoded['password'] as String
        : '';
    final keepPassword = decoded['keepPassword'] == true;
    final password = keepPassword && rawPassword.isEmpty
        ? _initial.password
        : rawPassword;
    final config = WebDavConfig(
      url: url,
      directory: directory,
      username: username,
      password: password,
      autoSync: _initial.autoSync,
    );
    try {
      config.validate();
    } on FormatException catch (error) {
      await _respond(request, HttpStatus.badRequest, error.message);
      return;
    }
    if (!_received.isCompleted) {
      _received.complete(config);
    }
    await _respond(request, HttpStatus.ok, tr('已发送到设备，请在设备屏幕上确认保存'));
  }

  Future<List<int>?> _readLimited(HttpRequest request, int limit) async {
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (buffer.length + chunk.length > limit) return null;
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }

  Future<void> _respond(
    HttpRequest request,
    int status,
    String body, {
    ContentType? contentType,
  }) async {
    request.response
      ..statusCode = status
      ..headers.contentType = contentType ?? ContentType.text
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(body);
    await request.response.close();
  }
}

String _escapeAttr(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _pageHtml(String token, WebDavConfig initial) {
  final hasPassword = initial.password.isNotEmpty;
  final dir = initial.directory.isEmpty && !initial.configured
      ? appSlug
      : initial.directory;
  return '''<!doctype html>
<html lang="${englishActive ? 'en' : 'zh-CN'}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${tr('局域网配置 WebDAV')}</title>
<style>
*{box-sizing:border-box}
body{margin:0;padding:24px 16px;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:#f5f5f7;color:#1d1d1f}
main{max-width:460px;margin:0 auto;display:grid;gap:16px}
h1{margin:0;font-size:22px}
.card{background:#fff;border-radius:16px;padding:18px;box-shadow:0 1px 4px rgba(0,0,0,.06);display:grid;gap:12px}
label{display:grid;gap:6px;font-size:14px;font-weight:500}
input{width:100%;padding:12px;border:1px solid #d2d2d7;border-radius:10px;font-size:15px;background:#fff}
button{width:100%;padding:12px;border:0;border-radius:10px;background:#0071e3;color:#fff;font-size:15px;font-weight:600;cursor:pointer}
button:disabled{opacity:.5;cursor:default}
#msg{min-height:24px;font-size:14px;color:#0071e3}
#msg.err{color:#d70015}
.hint{margin:0;font-size:13px;color:#6e6e73}
</style>
</head>
<body>
<main>
<h1>${tr('局域网配置 WebDAV')}</h1>
<p class="hint">${tr('填写 WebDAV 服务器信息后发送到目标设备，数据仅在当前局域网内传输。')}</p>
<form id="form" class="card">
<label>${tr('服务器地址')}
<input id="url" type="url" required placeholder="https://dav.jianguoyun.com/dav/" value="${_escapeAttr(initial.url)}" autocomplete="off">
</label>
<label>${tr('远程目录')}
<input id="directory" type="text" placeholder="$appSlug" value="${_escapeAttr(dir)}" autocomplete="off">
</label>
<label>${tr('用户名')}
<input id="username" type="text" placeholder="${_escapeAttr(tr('选填，如邮箱或账号'))}" value="${_escapeAttr(initial.username)}" autocomplete="username">
</label>
<label>${tr('密码 / 应用密码')}
<input id="password" type="password" placeholder="${_escapeAttr(hasPassword ? tr('留空则保持设备原有密码') : tr('选填，如坚果云应用密码'))}" autocomplete="current-password">
</label>
<button id="submit" type="submit">${tr('发送到设备')}</button>
</form>
<div id="msg" role="status"></div>
</main>
<script>
const base = '/$token/';
const hasOldPassword = ${hasPassword ? 'true' : 'false'};
const form = document.getElementById('form');
const btn = document.getElementById('submit');
const msg = document.getElementById('msg');
function setMsg(text, err) {
  msg.textContent = text;
  msg.className = err ? 'err' : '';
}
form.onsubmit = async (e) => {
  e.preventDefault();
  const url = document.getElementById('url').value.trim();
  const directory = document.getElementById('directory').value.trim();
  const username = document.getElementById('username').value.trim();
  const password = document.getElementById('password').value;
  if (!url) return setMsg(${jsonEncode(tr('请先填写服务器地址'))}, true);
  btn.disabled = true;
  setMsg(${jsonEncode(tr('正在发送…'))}, false);
  try {
    const res = await fetch(base + 'config', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json; charset=utf-8' },
      body: JSON.stringify({ url, directory, username, password, keepPassword: hasOldPassword && password.length === 0 })
    });
    const text = await res.text();
    setMsg(text, !res.ok);
    if (!res.ok) btn.disabled = false;
  } catch (err) {
    setMsg(${jsonEncode(tr('发送失败，请确认与目标设备在同一局域网'))}, true);
    btn.disabled = false;
  }
};
</script>
</body>
</html>
''';
}
