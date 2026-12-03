import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/mcp/mcp_server.dart';
import 'package:duanju_app/mcp/mcp_tools.dart';
import 'package:flutter_test/flutter_test.dart';

McpTool _tool(
  String name, {
  Map<String, Object?> schema = const {
    'type': 'object',
    'properties': <String, Object?>{},
  },
  Future<Object?> Function(Map<String, Object?> arguments)? run,
}) => McpTool(
  name: name,
  description: '$name 描述',
  schema: schema,
  run: run ?? (arguments) async => {'ok': name},
);

McpEndpoint _endpoint() => McpEndpoint(
  version: '9.9.9',
  tools: [
    _tool('app_info'),
    _tool(
      'module_save',
      run: (arguments) async => throw const McpToolFailure('模块包无效'),
    ),
  ],
);

void main() {
  test('initialize 回显协议版本并声明能力', () async {
    final response = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {'protocolVersion': '2024-11-05'},
    });
    final result = (response as Map)['result'] as Map;
    expect(result['protocolVersion'], '2024-11-05');
    expect(
      (result['capabilities'] as Map).keys,
      containsAll(['tools', 'resources', 'prompts']),
    );
    expect((result['serverInfo'] as Map)['name'], 'guoapp');
  });

  test('prompts/list 返回站源开发与修复提示词', () async {
    final response = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 21,
      'method': 'prompts/list',
    });
    final prompts = ((response as Map)['result'] as Map)['prompts'] as List;
    expect(
      prompts.map((prompt) => (prompt as Map)['name']),
      containsAll(['develop_source', 'repair_source', 'manage_modules']),
    );
  });

  test('prompts/get 生成带站点地址的开发流程', () async {
    final response = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 22,
      'method': 'prompts/get',
      'params': {
        'name': 'develop_source',
        'arguments': {'url': 'https://example.com'},
      },
    });
    final messages = ((response as Map)['result'] as Map)['messages'] as List;
    final content = (messages.first as Map)['content'] as Map;
    expect(content['text'], contains('https://example.com'));
    expect(content['text'], contains('module_probe'));
  });

  test('tools/list 返回工具描述与入参 schema', () async {
    final response = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    });
    final tools = ((response as Map)['result'] as Map)['tools'] as List;
    expect(tools.length, 2);
    expect((tools.first as Map)['name'], 'app_info');
    expect((tools.first as Map)['inputSchema'], isA<Map>());
  });

  test('tools/call 成功返回 JSON 文本', () async {
    final response = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {'name': 'app_info', 'arguments': <String, Object?>{}},
    });
    final result = (response as Map)['result'] as Map;
    expect(result['isError'], isFalse);
    final content = (result['content'] as List).first as Map;
    expect(jsonDecode(content['text'] as String), {'ok': 'app_info'});
  });

  test('工具报错转为 isError 而不是 JSON-RPC 错误', () async {
    final response = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {'name': 'module_save', 'arguments': <String, Object?>{}},
    });
    final result = (response as Map)['result'] as Map;
    expect(result['isError'], isTrue);
    expect(((result['content'] as List).first as Map)['text'], '模块包无效');
    expect(response.containsKey('error'), isFalse);
  });

  test('未知工具与未知方法', () async {
    final unknownTool = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 5,
      'method': 'tools/call',
      'params': {'name': 'nope'},
    });
    expect(((unknownTool as Map)['error'] as Map)['code'], -32602);
    final unknownMethod = await _endpoint().handle({
      'jsonrpc': '2.0',
      'id': 6,
      'method': 'nope',
    });
    expect(((unknownMethod as Map)['error'] as Map)['code'], -32601);
  });

  test('通知不返回响应', () async {
    expect(
      await _endpoint().handle({
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }),
      isNull,
    );
  });

  test('resources 列表与读取', () async {
    final endpoint = _endpoint();
    final listed = await endpoint.handle({
      'jsonrpc': '2.0',
      'id': 7,
      'method': 'resources/list',
    });
    final resources = ((listed as Map)['result'] as Map)['resources'] as List;
    expect((resources.first as Map)['uri'], 'guoapp://api/mcp');

    final read = await endpoint.handle({
      'jsonrpc': '2.0',
      'id': 8,
      'method': 'resources/read',
      'params': {'uri': 'guoapp://schema/module'},
    });
    final contents = ((read as Map)['result'] as Map)['contents'] as List;
    expect((contents.first as Map)['text'], contains('manifest.json'));
  });

  test('批量请求返回数组', () async {
    final response = await _endpoint().handle([
      {'jsonrpc': '2.0', 'id': 'a', 'method': 'ping'},
      {'jsonrpc': '2.0', 'id': 'b', 'method': 'tools/list'},
    ]);
    expect(response, isA<List>());
    expect((response as List).length, 2);
  });

  test('HTTP 层鉴权与方法限制', () async {
    final server = await McpServer.start(
      port: 0,
      token: 'secret-token',
      endpoint: _endpoint(),
      addresses: const ['127.0.0.1'],
      bindAddress: InternetAddress.loopbackIPv4,
    );
    addTearDown(server.close);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    Future<HttpClientResponse> post(
      String body, {
      String? token,
      String? queryToken,
      String? path,
    }) async {
      final query = queryToken == null
          ? ''
          : '?token=${Uri.encodeQueryComponent(queryToken)}';
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:${server.port}${path ?? '/mcp'}$query'),
      );
      if (token != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      request.write(body);
      return request.close();
    }

    final unauthorized = await post('{}');
    expect(unauthorized.statusCode, HttpStatus.unauthorized);

    final queryOnly = await post(
      jsonEncode({'jsonrpc': '2.0', 'id': 0, 'method': 'ping'}),
      queryToken: 'secret-token',
    );
    expect(queryOnly.statusCode, HttpStatus.unauthorized);

    final response = await post(
      jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'ping'}),
      token: 'secret-token',
    );
    expect(response.statusCode, HttpStatus.ok);
    final body = jsonDecode(await response.transform(utf8.decoder).join());
    expect(body['result'], isEmpty);

    final getRequest = await client.getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/mcp'),
    );
    getRequest.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer secret-token',
    );
    final getResponse = await getRequest.close();
    expect(getResponse.statusCode, HttpStatus.methodNotAllowed);

    final notification = await post(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
      token: 'secret-token',
    );
    expect(notification.statusCode, HttpStatus.accepted);
  });
}
