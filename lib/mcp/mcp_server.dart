import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../lan_module_server.dart';
import 'mcp_tools.dart';

class McpRpcError implements Exception {
  const McpRpcError(this.code, this.message);

  final int code;
  final String message;
}

class McpEndpoint {
  McpEndpoint({required this.tools, required this.version});

  final List<McpTool> tools;
  final String version;

  static const protocolVersion = '2025-06-18';

  static const schemaModule = '''# 站源模块包格式

模块是一个 zip，根目录包含两个文件：

- manifest.json
- main.js

manifest.json 必填字段：

- id：小写字母、数字、下划线或连字符，最长 32，且要等于安装目录名
- name：显示名称
- version：三段式版本号，例如 1.0.1
- runtime：固定 "js"
- api：固定 1
- adult：布尔
- hosts：允许访问的域名列表，支持 *.example.com 通配
- capabilities：search / account / suggestions / recommendations / danmaku / devices / rankings / seasons / cover / metadata / catalogState / mediaAuth

常用可选字段：description、group、groupName、entryName、aliases、hostSuffixes、baseUrl、rankings、mediaAuthPaths。

main.js 是一个 CommonJS 函数体，可使用 module.exports 导出 categories / catalog / detail / search / resolveMedia 等函数，host 对象提供 fetch、fetchText、log、loadState、saveState 等能力。

调试流程：

1. module_get 读取当前源码
2. module_validate 校验新包（返回 token，不安装）
3. module_save 安装（或用 token 安装已校验的包）
4. module_search 真实搜索一次
5. network_log_list 查看 module.request / module_load 事件

约束：zip 不超过 8 MB，main.js 不超过 4 MB。''';

  Future<Object?> handle(Object? payload) async {
    if (payload is List) {
      final responses = <Object?>[];
      for (final item in payload) {
        final response = await handle(item);
        if (response != null) responses.add(response);
      }
      return responses.isEmpty ? null : responses;
    }
    if (payload is! Map) {
      return _error(null, -32600, '无效的 JSON-RPC 请求');
    }
    final message = Map<String, Object?>.from(payload);
    final hasId = message.containsKey('id');
    final id = message['id'];
    final method = message['method'];
    if (method is! String || method.isEmpty) {
      return hasId ? _error(id, -32600, '缺少 method') : null;
    }
    final params = message['params'] is Map
        ? Map<String, Object?>.from(message['params'] as Map)
        : const <String, Object?>{};
    try {
      final result = await _dispatch(method, params);
      if (!hasId || result == null) return null;
      return {'jsonrpc': '2.0', 'id': id, 'result': result};
    } on McpRpcError catch (failure) {
      return hasId ? _error(id, failure.code, failure.message) : null;
    } catch (failure) {
      return hasId ? _error(id, -32603, '$failure') : null;
    }
  }

  Future<Object?> _dispatch(String method, Map<String, Object?> params) async =>
      switch (method) {
        'initialize' => _initialize(params),
        'ping' => const <String, Object?>{},
        'tools/list' => {
          'tools': [for (final tool in tools) tool.descriptor],
        },
        'tools/call' => _callTool(params),
        'resources/list' => {
          'resources': [
            {
              'uri': 'guoapp://api/mcp',
              'name': 'MCP 接口摘要',
              'description': '当前 MCP 工具与资源列表',
              'mimeType': 'text/markdown',
            },
            {
              'uri': 'guoapp://schema/module',
              'name': '站源模块格式',
              'description': '模块包结构、manifest 字段与调试流程',
              'mimeType': 'text/markdown',
            },
          ],
        },
        'resources/templates/list' => const {'resourceTemplates': <Object?>[]},
        'resources/read' => _readResource(params),
        'prompts/list' => const {'prompts': <Object?>[]},
        _ => throw McpRpcError(-32601, '未知方法 $method'),
      };

  Map<String, Object?> _initialize(Map<String, Object?> params) {
    final requested = params['protocolVersion'];
    return {
      'protocolVersion': requested is String && requested.isNotEmpty
          ? requested
          : protocolVersion,
      'capabilities': {
        'tools': <String, Object?>{},
        'resources': <String, Object?>{},
      },
      'serverInfo': {'name': 'guoapp', 'version': version},
      'instructions': 'guoapp 站源模块调试通道：读取日志、查看与安装模块、跑一次真实搜索。',
    };
  }

  Future<Map<String, Object?>> _callTool(Map<String, Object?> params) async {
    final name = params['name'];
    if (name is! String || name.isEmpty) {
      throw const McpRpcError(-32602, '缺少工具名称');
    }
    McpTool? tool;
    for (final candidate in tools) {
      if (candidate.name == name) {
        tool = candidate;
        break;
      }
    }
    if (tool == null) throw McpRpcError(-32602, '未知工具 $name');
    final arguments = params['arguments'] is Map
        ? Map<String, Object?>.from(params['arguments'] as Map)
        : const <String, Object?>{};
    try {
      final result = await tool.run(arguments);
      return {
        'content': [
          {'type': 'text', 'text': _encode(result)},
        ],
        'isError': false,
      };
    } on McpToolFailure catch (failure) {
      return {
        'content': [
          {'type': 'text', 'text': failure.message},
        ],
        'isError': true,
      };
    } catch (failure) {
      return {
        'content': [
          {'type': 'text', 'text': '$failure'},
        ],
        'isError': true,
      };
    }
  }

  Map<String, Object?> _readResource(Map<String, Object?> params) {
    final uri = params['uri'];
    final text = switch (uri) {
      'guoapp://api/mcp' => _summary(),
      'guoapp://schema/module' => schemaModule,
      _ => '',
    };
    if (text.isEmpty) throw McpRpcError(-32602, '未知资源 $uri');
    return {
      'contents': [
        {'uri': uri, 'mimeType': 'text/markdown', 'text': text},
      ],
    };
  }

  String _summary() => [
    '# guoapp MCP',
    '',
    '服务版本：$version，协议：$protocolVersion。',
    '',
    '## 工具',
    '',
    for (final tool in tools) '- `${tool.name}`：${tool.description}',
    '',
    '## 资源',
    '',
    '- `guoapp://api/mcp`：本摘要',
    '- `guoapp://schema/module`：模块包格式与调试流程',
  ].join('\n');

  String _encode(Object? value) {
    try {
      return const JsonEncoder.withIndent('  ').convert(value);
    } catch (_) {
      return '$value';
    }
  }

  Map<String, Object?> _error(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };
}

class McpServer {
  McpServer._(this._server, this.endpoint, this.addresses, this.token) {
    _server.listen(_handle, onError: (_, _) {});
  }

  final HttpServer _server;
  final McpEndpoint endpoint;
  final List<String> addresses;
  final String token;
  var _closed = false;

  int get port => _server.port;

  List<String> get urls => [
    for (final host in addresses) 'http://$host:$port/mcp',
  ];

  static Future<McpServer> start({
    required int port,
    required String token,
    required McpEndpoint endpoint,
    List<String>? addresses,
    InternetAddress? bindAddress,
  }) async {
    final server = await HttpServer.bind(
      bindAddress ?? InternetAddress.anyIPv4,
      port,
    );
    final hosts = addresses ?? await localLanAddresses();
    return McpServer._(server, endpoint, hosts, token);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final route = request.uri.path;
    if (route != '/mcp' && route != '/') {
      await _respond(request, HttpStatus.notFound, 'not found');
      return;
    }
    if (!_authorized(request)) {
      await _respond(request, HttpStatus.unauthorized, 'unauthorized');
      return;
    }
    if (request.method != 'POST') {
      request.response.headers.set(HttpHeaders.allowHeader, 'POST');
      await _respond(request, HttpStatus.methodNotAllowed, 'only POST /mcp');
      return;
    }
    final body = await _readBody(request, 2 * 1024 * 1024);
    if (body == null) {
      await _respond(
        request,
        HttpStatus.requestEntityTooLarge,
        'body too large',
      );
      return;
    }
    final Object? payload;
    try {
      payload = jsonDecode(body);
    } on FormatException {
      await _respond(
        request,
        HttpStatus.ok,
        jsonEncode({
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32700, 'message': 'JSON 解析失败'},
        }),
      );
      return;
    }
    final response = await endpoint.handle(payload);
    if (response == null) {
      request.response.statusCode = HttpStatus.accepted;
      await request.response.close();
      return;
    }
    await _respond(request, HttpStatus.ok, jsonEncode(response));
  }

  bool _authorized(HttpRequest request) {
    final header = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (header.toLowerCase().startsWith('bearer ')) {
      return _sameSecret(header.substring(7).trim());
    }
    final token = request.uri.queryParameters['token'];
    if (token != null && token.isNotEmpty) return _sameSecret(token);
    return _sameSecret(request.headers.value('x-mcp-token') ?? '');
  }

  bool _sameSecret(String candidate) {
    if (candidate.isEmpty || candidate.length != token.length) return false;
    var difference = 0;
    for (var index = 0; index < token.length; index++) {
      difference |= candidate.codeUnitAt(index) ^ token.codeUnitAt(index);
    }
    return difference == 0;
  }

  Future<String?> _readBody(HttpRequest request, int limit) async {
    final declared = request.contentLength;
    if (declared > limit) return null;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (bytes.length + chunk.length > limit) return null;
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  Future<void> _respond(HttpRequest request, int status, String body) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(body);
    await request.response.close();
  }
}
