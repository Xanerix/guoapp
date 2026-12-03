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

开发流程：

1. site_fetch / site_inspect 探查站点页面与接口
2. module_scaffold 生成骨架，改好 manifest + main.js
3. module_probe 传 manifest + script 草稿探测 categories / catalog / detail / playback（action=verify 一次跑完）
4. 看 module_probe 的 trace 或 network_log_list 定位请求与解析问题
5. module_save 安装，module_search 复验，module_reload 热重载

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
        'prompts/list' => _prompts(),
        'prompts/get' => _prompt(params),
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
        'prompts': <String, Object?>{},
      },
      'serverInfo': {'name': 'guoapp', 'version': version},
      'instructions': 'guoapp 站源开发与修复通道：可以从站点 URL 探查页面、生成并草稿探测模块、读取日志、管理已安装模块。',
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

  Map<String, Object?> _prompts() => {
    'prompts': [
      {
        'name': 'develop_source',
        'description': '只给站点地址，从探查页面到安装验证，开发一个新站源模块',
        'arguments': [
          {'name': 'url', 'description': '站点地址', 'required': true},
          {'name': 'name', 'description': '模块名称', 'required': false},
        ],
      },
      {
        'name': 'repair_source',
        'description': '诊断并修复已安装的失效站源模块',
        'arguments': [
          {'name': 'source', 'description': '模块 id', 'required': true},
        ],
      },
      {
        'name': 'manage_modules',
        'description': '查看、导出、安装、启停或卸载已安装模块',
        'arguments': <Object?>[],
      },
    ],
  };

  Map<String, Object?> _prompt(Map<String, Object?> params) {
    final name = params['name'];
    final arguments = params['arguments'] is Map
        ? Map<String, Object?>.from(params['arguments'] as Map)
        : const <String, Object?>{};
    final url = '${arguments['url'] ?? ''}'.trim();
    final source = '${arguments['source'] ?? ''}'.trim();
    final title = '${arguments['name'] ?? ''}'.trim();
    final text = switch (name) {
      'develop_source' when url.isNotEmpty => _developPrompt(url, title),
      'repair_source' when source.isNotEmpty => _repairPrompt(source),
      'manage_modules' => _managePrompt,
      _ => '',
    };
    if (text.isEmpty) {
      throw McpRpcError(-32602, '提示词参数不完整');
    }
    return {
      'description': 'guoapp 站源模块工作流',
      'messages': [
        {
          'role': 'user',
          'content': {'type': 'text', 'text': text},
        },
      ],
    };
  }

  String _developPrompt(String url, String name) =>
      '''
请用 guoapp 的 MCP 工具为下面的站点开发一个可用的站源模块，直到能播放。

站点：$url
模块名称：${name.isEmpty ? '按站点命名' : name}

要求：
1. 先用 site_fetch 和 site_inspect 查看首页、分类页、列表页、详情页和播放页，记录请求地址、分页规则、列表/详情选择器和取流位置。
2. 用 module_scaffold 生成 manifest.json 与 main.js，只能请求 hosts 里声明的域名，缺少的域名要补进 hosts。
3. 用 module_probe 传 manifest + script 做草稿探测，依次验证 categories、catalog、detail、playback；也可以 action=verify 一次跑完。
4. 失败时读取 module_probe 返回的 trace 或调用 network_log_list，定位状态码、重定向、空响应和解析问题，然后修改脚本重试。
5. 全部通过后再用 module_save 安装，并用 module_search 复验，最后用 module_list 确认没有加载错误。
6. 每一步给出简短结论，不要跳过播放验证。
7. 详情必须尽量带封面、简介、分类、标签和分集数，列表项尽量带封面和分类；这些信息用户在第一眼就要看到。
8. 错误信息要包含步骤、URL、HTTP 状态、响应字节数、关键元素计数和页面片段；用 host.fetch({ anyStatus: true }) 区分 403/404 和解析为空，空列表用 warning 返回而不是静默。''';

  String _repairPrompt(String source) =>
      '''
请诊断并修复这个已安装的站源模块：$source

1. module_list 查看版本与加载错误，module_get 拉回 manifest.json 与 main.js。
2. module_probe 用 action=verify 复现问题，必要时分别跑 categories、catalog、detail、playback。
3. 结合 trace 与 network_log_list 判断是域名、请求头、选择器、分页还是取流问题。
4. 修改后用 module_validate 校验，再 module_save 覆盖安装并递增版本号，然后 module_reload。
5. 用 module_search 与 module_probe(verify) 复验，确认后给出修复摘要。''';

  static const _managePrompt = '''
请帮我管理已安装的站源模块。

可用工具：module_list、module_get、module_export、module_save、module_set_enabled、module_remove、module_reload、module_search。
先列出当前模块与加载错误，再按我的要求操作；安装或卸载前说明将影响哪些模块 id。''';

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
