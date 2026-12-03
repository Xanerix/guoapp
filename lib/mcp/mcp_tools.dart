import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../app_build.dart';
import '../core_bridge.dart';
import '../diary_service.dart';
import '../local_store.dart';
import '../models.dart';
import '../source_modules.dart';
import 'zip_store.dart';

class McpToolFailure implements Exception {
  const McpToolFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class McpTool {
  const McpTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.run,
  });

  final String name;
  final String description;
  final Map<String, Object?> schema;
  final Future<Object?> Function(Map<String, Object?> arguments) run;

  Map<String, Object?> get descriptor => {
    'name': name,
    'description': description,
    'inputSchema': schema,
  };
}

Map<String, Object?> _object(Map<String, Object?> properties) => {
  'type': 'object',
  'properties': properties,
  'additionalProperties': false,
};

String _text(Map<String, Object?> arguments, String key) =>
    switch (arguments[key]) {
      final String value => value.trim(),
      _ => '',
    };

String mergeManifestHosts(String manifest, Iterable<String> hosts) {
  if (manifest.trim().isEmpty || hosts.isEmpty) return manifest;
  try {
    final data = jsonDecode(manifest);
    if (data is! Map) return manifest;
    final merged = <String>[];
    void add(Object? value) {
      if (value is! String) return;
      final host = value.trim().toLowerCase();
      if (host.isNotEmpty && !merged.contains(host)) merged.add(host);
    }

    final existing = data['hosts'];
    if (existing is List) {
      existing.forEach(add);
    }
    hosts.forEach(add);
    data['hosts'] = merged;
    return const JsonEncoder.withIndent('  ').convert(data);
  } catch (_) {
    return manifest;
  }
}

Map<String, String> _stringMap(Object? value) {
  final map = <String, String>{};
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key is String && entry.value is String) {
        map[entry.key as String] = entry.value as String;
      }
    }
  }
  return map;
}

int _count(
  Map<String, Object?> arguments,
  String key, {
  required int fallback,
  int min = 1,
  int max = 500,
}) {
  final value = arguments[key];
  final parsed = value is num ? value.toInt() : int.tryParse('$value');
  return (parsed ?? fallback).clamp(min, max);
}

bool _flag(
  Map<String, Object?> arguments,
  String key, {
  bool fallback = true,
}) => arguments[key] is bool ? arguments[key]! as bool : fallback;

final _moduleID = RegExp(r'^[a-z0-9][a-z0-9_-]{0,31}$');

class McpTools {
  McpTools({
    required this.repository,
    required this.store,
    required this.version,
    required this.addresses,
  });

  final AppRepository repository;
  final LocalStore store;
  final String version;
  final List<String> Function() addresses;
  final DateTime startedAt = DateTime.now();

  late final List<McpTool> all = [
    McpTool(
      name: 'app_info',
      description: '应用与设备概况：版本、平台、局域网地址、当前用户、站源与模块数量。',
      schema: _object(const {}),
      run: _appInfo,
    ),
    McpTool(
      name: 'log_list',
      description:
          '读取日志尾部。kind=diary 为应用日记，kind=native 为引擎原始诊断日志，kind=all 两者拼接。',
      schema: _object({
        'kind': {
          'type': 'string',
          'enum': ['diary', 'native', 'all'],
          'default': 'diary',
        },
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 2000},
      }),
      run: _logList,
    ),
    McpTool(
      name: 'log_clear',
      description: '清空日志。kind=diary 清空应用日记与引擎日志文件，kind=all 全部。',
      schema: _object({
        'kind': {
          'type': 'string',
          'enum': ['diary', 'all'],
          'default': 'diary',
        },
      }),
      run: _logClear,
    ),
    McpTool(
      name: 'network_log_list',
      description:
          '列出引擎记录的网络与模块事件，包括 module.request（站源请求）、module_load（模块加载失败）、module（模块日志）、network.browser_request、stream.*。可按模块 id 过滤。',
      schema: _object({
        'source': {'type': 'string'},
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 500},
      }),
      run: _networkLogList,
    ),
    McpTool(
      name: 'module_list',
      description: '列出已安装的站源模块：id、名称、版本、能力、域名、加载错误。',
      schema: _object(const {}),
      run: _moduleList,
    ),
    McpTool(
      name: 'module_get',
      description: '读取已安装模块的 manifest.json 与 main.js 源码，便于本地修改后重新安装。',
      schema: _object({
        'id': {'type': 'string', 'description': '模块 id，例如 huangguoai'},
        'include_script': {'type': 'boolean', 'default': true},
      }),
      run: _moduleGet,
    ),
    McpTool(
      name: 'module_validate',
      description:
          '校验模块包但不安装：可传 url，或 zip_base64，或 manifest + script 由服务端打包；hosts_used 会合并进 manifest.hosts。返回解析出的清单信息与一次性 token。',
      schema: _moduleSourceSchema(),
      run: _moduleValidate,
    ),
    McpTool(
      name: 'module_save',
      description:
          '安装或更新模块：可传 url、zip_base64、manifest + script，或复用 module_validate 返回的 token；hosts_used 会合并进 manifest.hosts。默认安装后立即启用站源。',
      schema: _moduleSourceSchema(install: true),
      run: _moduleSave,
    ),
    McpTool(
      name: 'module_remove',
      description: '卸载指定模块。',
      schema: _object({
        'id': {'type': 'string'},
      }),
      run: _moduleRemove,
    ),
    McpTool(
      name: 'module_set_enabled',
      description: '启用或停用模块对应的站源开关（仅管理员）。',
      schema: _object({
        'id': {'type': 'string'},
        'enabled': {'type': 'boolean'},
      }),
      run: _moduleSetEnabled,
    ),
    McpTool(
      name: 'module_search',
      description: '用指定站源做一次真实搜索，端到端验证模块是否可用；返回剧集摘要、是否有下一页以及站源给出的警告或错误。',
      schema: _object({
        'source': {'type': 'string'},
        'keyword': {'type': 'string'},
        'page': {'type': 'integer', 'minimum': 1, 'maximum': 50},
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 50},
      }),
      run: _moduleSearch,
    ),
    McpTool(
      name: 'module_logs',
      description: '按站源过滤引擎的模块事件（请求、插件日志、封面失败），用于排查。',
      schema: _object({
        'source': {'type': 'string'},
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 500},
      }),
      run: _moduleLogs,
    ),
    McpTool(
      name: 'site_fetch',
      description: '用应用同一套网络栈抓取任意地址，返回状态码、最终地址、响应头与正文，用于探查站点页面和接口。',
      schema: _object({
        'url': {'type': 'string'},
        'method': {'type': 'string', 'default': 'GET'},
        'headers': {
          'type': 'object',
          'additionalProperties': {'type': 'string'},
        },
        'body': {'type': 'string'},
        'max_bytes': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 33554432,
          'description': '默认 4MB',
        },
        'timeout_ms': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 60000,
          'description': '默认 15 秒',
        },
        'follow_redirects': {'type': 'boolean', 'default': true},
        'direct': {'type': 'boolean', 'default': false},
      }),
      run: _siteFetch,
    ),
    McpTool(
      name: 'site_inspect',
      description: '抓取页面并汇总标题、meta、链接、图片、脚本与 m3u8/mp4 线索，用于快速判断站点结构和选择器。',
      schema: _object({
        'url': {'type': 'string'},
        'max_bytes': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 33554432,
          'description': '默认 4MB',
        },
        'timeout_ms': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 60000,
          'description': '默认 15 秒',
        },
      }),
      run: _siteInspect,
    ),
    McpTool(
      name: 'module_scaffold',
      description:
          '按站点地址生成 manifest.json 与 main.js 骨架，改完后可直接交给 module_validate / module_probe。',
      schema: _object({
        'url': {'type': 'string'},
        'id': {'type': 'string'},
        'name': {'type': 'string'},
        'adult': {'type': 'boolean', 'default': true},
      }),
      run: _moduleScaffold,
    ),
    McpTool(
      name: 'module_probe',
      description:
          '对已安装模块或草稿执行 categories、catalog、search、detail、cover、playback、verify，返回结果和本次请求追踪；草稿只临时加载，不安装，未声明域名会放行并返回 hostsUsed / suggestedManifest。',
      schema: _object({
        'source': {'type': 'string'},
        'manifest': {'type': 'string', 'description': '草稿 manifest.json'},
        'script': {'type': 'string', 'description': '草稿 main.js'},
        'action': {
          'type': 'string',
          'enum': [
            'categories',
            'catalog',
            'search',
            'detail',
            'cover',
            'playback',
            'verify',
          ],
        },
        'page': {'type': 'integer', 'minimum': 1, 'maximum': 100},
        'category': {'type': 'string'},
        'query': {'type': 'string'},
        'item': {'type': 'string'},
        'episode': {'type': 'string'},
      }),
      run: _moduleProbe,
    ),
    McpTool(
      name: 'module_reload',
      description: '从磁盘重新加载指定模块或全部模块，改完 main.js 后立即生效。',
      schema: _object({
        'id': {'type': 'string', 'description': '留空重载全部'},
      }),
      run: _moduleReload,
    ),
    McpTool(
      name: 'module_export',
      description: '把已安装模块导出为 zip 的 base64 内容，便于备份或迁移。',
      schema: _object({
        'id': {'type': 'string'},
      }),
      run: _moduleExport,
    ),
    McpTool(
      name: 'source_list',
      description: '列出所有站源：id、名称、分组、限制级、是否可用、站源开关、当前用户是否有权限。',
      schema: _object(const {}),
      run: _sourceList,
    ),
  ].map(_trusted).toList();

  McpTool _trusted(McpTool tool) => McpTool(
    name: tool.name,
    description: tool.description,
    schema: tool.schema,
    run: (arguments) => store.runTrusted(
      () => repository.runTrusted(() => tool.run(arguments)),
    ),
  );

  McpTool? byName(String name) {
    for (final tool in all) {
      if (tool.name == name) return tool;
    }
    return null;
  }

  Map<String, Object?> _moduleSourceSchema({bool install = false}) => _object({
    'url': {'type': 'string', 'description': '模块 zip 的下载地址'},
    'zip_base64': {'type': 'string', 'description': '模块 zip 的 base64 内容'},
    'manifest': {
      'type': 'string',
      'description': 'manifest.json 内容，与 script 同时提供时由服务端打包',
    },
    'script': {'type': 'string', 'description': 'main.js 内容'},
    'indexed': {'type': 'string', 'description': '模块商店索引里的模块 id'},
    'hosts_used': {
      'type': 'array',
      'items': {'type': 'string'},
      'description': '草稿探测实际用到的域名，会合并进 manifest.hosts',
    },
    if (install)
      'token': {'type': 'string', 'description': 'module_validate 返回的 token'},
    if (install) 'enabled': {'type': 'boolean', 'default': true},
  });

  Future<Object?> _appInfo(Map<String, Object?> arguments) async {
    final profile = store.profile;
    return {
      'app': {'name': appName, 'slug': appSlug, 'version': version},
      'runtime': {
        'platform': Platform.operatingSystem,
        'os_version': Platform.operatingSystemVersion,
        'locale': Platform.localeName,
        'addresses': addresses(),
        'uptime_seconds': DateTime.now().difference(startedAt).inSeconds,
      },
      'profile': {
        'id': profile.id,
        'name': profile.name,
        'admin': profile.admin,
        'protected': profile.protected,
        'locked': store.locked,
        'profiles': store.profiles.length,
      },
      'sources': {
        'available': SourceSite.values.length,
        'enabled': SourceSite.values
            .where((site) => store.sourceEnabled(site.id))
            .length,
      },
      'modules': await _moduleCount(),
    };
  }

  Future<Object?> _moduleCount() async {
    try {
      return (await repository.modules()).length;
    } catch (failure) {
      return {'error': '$failure'};
    }
  }

  Future<Object?> _logList(Map<String, Object?> arguments) async {
    final kind = _text(arguments, 'kind');
    final limit = _count(arguments, 'limit', fallback: 200, max: 2000);
    final lines = switch (kind) {
      'native' => await _nativeLines(),
      'all' => [...DiaryService.entries, ...await _nativeLines()],
      _ => DiaryService.entries,
    };
    final kept = lines.where((line) => line.trim().isNotEmpty).toList();
    final tail = kept.length > limit ? kept.sublist(kept.length - limit) : kept;
    return {
      'kind': kind.isEmpty ? 'diary' : kind,
      'total': kept.length,
      'lines': tail,
    };
  }

  Future<Object?> _logClear(Map<String, Object?> arguments) async {
    final kind = _text(arguments, 'kind');
    await DiaryService.clear();
    return {'cleared': kind.isEmpty ? 'diary' : kind};
  }

  Future<Object?> _networkLogList(Map<String, Object?> arguments) async {
    final source = _text(arguments, 'source').toLowerCase();
    final limit = _count(arguments, 'limit', fallback: 100, max: 500);
    final events = <Map<String, Object?>>[];
    for (final line in await _nativeLines()) {
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        continue;
      }
      if (decoded is! Map) continue;
      final event = '${decoded['event'] ?? ''}';
      if (!event.startsWith('module') &&
          event != 'network.browser_request' &&
          !event.startsWith('stream.')) {
        continue;
      }
      final eventSource = '${decoded['source'] ?? ''}';
      if (source.isNotEmpty && eventSource.toLowerCase() != source) continue;
      events.add({
        'time': decoded['time'],
        'level': decoded['level'],
        'event': event,
        'source': eventSource,
        'host': decoded['host'],
        'http_status': decoded['httpStatus'],
        'message': decoded['message'],
      });
    }
    final tail = events.length > limit
        ? events.sublist(events.length - limit)
        : events;
    return {'total': events.length, 'events': tail.reversed.toList()};
  }

  Future<List<String>> _nativeLines() async {
    final file = DiaryService.nativeLogPath;
    if (file == null) return const [];
    RandomAccessFile? handle;
    try {
      handle = await File(file).open();
      final size = await handle.length();
      const cap = 256 * 1024;
      final start = size > cap ? size - cap : 0;
      await handle.setPosition(start);
      final text = utf8.decode(
        await handle.read(size - start),
        allowMalformed: true,
      );
      return text.split('\n');
    } on FileSystemException {
      return const [];
    } finally {
      await handle?.close();
    }
  }

  Future<List<SourceModule>> _modules() async {
    try {
      return await repository.modules();
    } catch (failure) {
      throw McpToolFailure('$failure');
    }
  }

  Future<Object?> _moduleList(Map<String, Object?> arguments) async => {
    'items': [
      for (final module in await _modules())
        {
          'id': module.id,
          'name': module.name,
          'version': module.version,
          'description': module.description,
          'hosts': module.hosts,
          'capabilities': module.capabilities,
          'adult': module.adult,
          'installed': module.installed,
          'previous': module.previous,
          'error': module.error,
        },
    ],
  };

  Future<Object?> _moduleGet(Map<String, Object?> arguments) async {
    final id = _text(arguments, 'id');
    if (!_moduleID.hasMatch(id)) throw const McpToolFailure('模块 id 无效');
    final directory = Directory(
      path.join(await _supportDirectory(), 'modules', id),
    );
    final manifest = File(path.join(directory.path, 'manifest.json'));
    if (!await manifest.exists()) {
      throw McpToolFailure('模块 $id 未安装或缺少 manifest.json');
    }
    final script = File(path.join(directory.path, 'main.js'));
    final includeScript = _flag(arguments, 'include_script');
    return {
      'id': id,
      'manifest': await manifest.readAsString(),
      if (includeScript)
        'script': await script.exists() ? await script.readAsString() : '',
    };
  }

  Future<Object?> _moduleValidate(Map<String, Object?> arguments) =>
      _prepare(arguments);

  Future<Object?> _moduleSave(Map<String, Object?> arguments) async {
    final token = _text(arguments, 'token');
    final prepared = token.isEmpty
        ? await _prepare(arguments)
        : {'token': token};
    final id = await repository
        .installModule('${prepared['token']}')
        .catchError((Object failure) => throw McpToolFailure('$failure'));
    final enable = _flag(arguments, 'enabled');
    final enabled = enable
        ? await store
              .setSourceEnabled(id, true)
              .then((_) => true)
              .catchError((Object _) => false)
        : store.sourceEnabled(id);
    return {'id': id, 'enabled': enabled, 'prepared': prepared};
  }

  Future<Map<String, Object?>> _prepare(Map<String, Object?> arguments) async {
    final url = _text(arguments, 'url');
    final zipBase64 = _text(arguments, 'zip_base64');
    final manifest = _text(arguments, 'manifest');
    final script = _text(arguments, 'script');
    final indexed = _text(arguments, 'indexed');
    final hostsUsed = [
      for (final host in (arguments['hosts_used'] as List? ?? const []))
        if (host is String) host,
    ];
    if (hostsUsed.isNotEmpty && (url.isNotEmpty || zipBase64.isNotEmpty)) {
      throw const McpToolFailure('hosts_used 只支持与 manifest + script 一起使用');
    }
    final mergedManifest = mergeManifestHosts(manifest, hostsUsed);
    if (url.isEmpty &&
        zipBase64.isEmpty &&
        manifest.isEmpty &&
        indexed.isEmpty) {
      throw const McpToolFailure(
        '需要 url、zip_base64、manifest + script 或 indexed',
      );
    }
    String file = '';
    File? temporary;
    try {
      if (url.isEmpty && indexed.isEmpty) {
        final bytes = zipBase64.isNotEmpty
            ? _decodeZip(zipBase64)
            : zipStore({
                'manifest.json': utf8.encode(mergedManifest),
                'main.js': utf8.encode(script),
              });
        if (bytes.length > 8 * 1024 * 1024) {
          throw const McpToolFailure('模块包超过 8 MB');
        }
        final directory = await getTemporaryDirectory();
        temporary = File(
          path.join(
            directory.path,
            'mcp-module-${DateTime.now().microsecondsSinceEpoch}.zip',
          ),
        );
        await temporary.writeAsBytes(bytes, flush: true);
        file = temporary.path;
      }
      final SourceModule prepared;
      try {
        prepared = await repository.prepareModule(
          file: file,
          url: url,
          indexed: indexed,
        );
      } catch (failure) {
        throw McpToolFailure('$failure');
      }
      return {
        'id': prepared.id,
        'name': prepared.name,
        'version': prepared.version,
        'description': prepared.description,
        'hosts': prepared.hosts,
        'capabilities': prepared.capabilities,
        'adult': prepared.adult,
        'installed': prepared.installed,
        'previous': prepared.previous,
        'token': prepared.token,
      };
    } finally {
      if (temporary != null) {
        try {
          await temporary.delete();
        } on FileSystemException {
          // 临时文件清理失败不影响安装。
        }
      }
    }
  }

  List<int> _decodeZip(String value) {
    try {
      return base64Decode(value.trim());
    } on FormatException {
      throw const McpToolFailure('zip_base64 不是有效的 base64');
    }
  }

  Future<Object?> _moduleRemove(Map<String, Object?> arguments) async {
    final id = _text(arguments, 'id');
    if (!_moduleID.hasMatch(id)) throw const McpToolFailure('模块 id 无效');
    try {
      await repository.uninstallModule(id);
    } catch (failure) {
      throw McpToolFailure('$failure');
    }
    return {'id': id, 'removed': true};
  }

  Future<Object?> _moduleSetEnabled(Map<String, Object?> arguments) async {
    final id = _text(arguments, 'id');
    if (!validSourceId(id)) throw const McpToolFailure('站源 id 无效');
    final enabled = arguments['enabled'] is bool
        ? arguments['enabled']! as bool
        : true;
    try {
      await store.setSourceEnabled(id, enabled);
    } catch (failure) {
      throw McpToolFailure('$failure');
    }
    return {'id': id, 'enabled': enabled};
  }

  Future<Object?> _moduleSearch(Map<String, Object?> arguments) async {
    final source = _text(arguments, 'source');
    final keyword = _text(arguments, 'keyword');
    if (!validSourceId(source)) throw const McpToolFailure('站源 id 无效');
    if (keyword.isEmpty) throw const McpToolFailure('需要 keyword');
    final page = _count(arguments, 'page', fallback: 1, max: 50);
    final limit = _count(arguments, 'limit', fallback: 20, max: 50);
    try {
      final result = await repository.catalog(
        source,
        query: keyword,
        page: page,
      );
      return {
        'source': source,
        'keyword': keyword,
        'page': result.page,
        'has_more': result.hasMore,
        'warning': result.warning,
        'count': result.items.length,
        'items': [
          for (final drama in result.items.take(limit))
            {
              'id': drama.id,
              'title': drama.title,
              'category': drama.category,
              'episodes': drama.episodes,
            },
        ],
      };
    } on AppFailure catch (failure) {
      throw McpToolFailure(failure.message);
    } catch (failure) {
      throw McpToolFailure('$failure');
    }
  }

  Future<Object?> _siteFetch(Map<String, Object?> arguments) async {
    final url = _text(arguments, 'url');
    if (url.isEmpty) throw const McpToolFailure('需要 url');
    try {
      return await repository.siteFetch(
        url: url,
        method: _text(arguments, 'method').isEmpty
            ? 'GET'
            : _text(arguments, 'method'),
        headers: _stringMap(arguments['headers']),
        body: _text(arguments, 'body'),
        maxBytes: _count(
          arguments,
          'max_bytes',
          fallback: 0,
          min: 0,
          max: 32 << 20,
        ),
        timeoutMs: _count(
          arguments,
          'timeout_ms',
          fallback: 0,
          min: 0,
          max: 60000,
        ),
        followRedirects: arguments['follow_redirects'] != false,
        direct: arguments['direct'] == true,
      );
    } on AppFailure catch (failure) {
      throw McpToolFailure(failure.message);
    } catch (failure) {
      throw McpToolFailure('$failure');
    }
  }

  Future<Object?> _siteInspect(Map<String, Object?> arguments) async {
    final url = _text(arguments, 'url');
    if (url.isEmpty) throw const McpToolFailure('需要 url');
    try {
      return await repository.siteInspect(
        url: url,
        maxBytes: _count(
          arguments,
          'max_bytes',
          fallback: 0,
          min: 0,
          max: 32 << 20,
        ),
        timeoutMs: _count(
          arguments,
          'timeout_ms',
          fallback: 0,
          min: 0,
          max: 60000,
        ),
      );
    } on AppFailure catch (failure) {
      throw McpToolFailure(failure.message);
    } catch (failure) {
      throw McpToolFailure('$failure');
    }
  }

  Future<Object?> _moduleScaffold(Map<String, Object?> arguments) async {
    final url = _text(arguments, 'url');
    if (url.isEmpty) throw const McpToolFailure('需要 url');
    final parsed = Uri.tryParse(url);
    final host = parsed?.host ?? '';
    final id = _text(arguments, 'id').isNotEmpty
        ? _text(arguments, 'id')
        : _scaffoldID(host);
    final name = _text(arguments, 'name').isNotEmpty
        ? _text(arguments, 'name')
        : (host.isEmpty ? id : host);
    final adult = arguments['adult'] != false;
    final origin = parsed != null && host.isNotEmpty
        ? '${parsed.scheme}://$host${parsed.hasPort ? ':${parsed.port}' : ''}'
        : url;
    final manifest = const JsonEncoder.withIndent('  ').convert({
      'id': id,
      'name': name,
      'version': '0.1.0',
      'description': '$name 站源模块骨架',
      'runtime': 'js',
      'api': 1,
      'adult': adult,
      'hosts': [if (host.isNotEmpty) host, if (host.isNotEmpty) '*.$host'],
      'capabilities': ['search'],
      'allowEmptyCatalog': true,
    });
    return {
      'id': id,
      'name': name,
      'manifest': manifest,
      'script': _scaffoldScript(origin, name),
    };
  }

  String _scaffoldID(String host) {
    final slug = host
        .toLowerCase()
        .replaceAll(RegExp(r'^www\.'), '')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (slug.isEmpty) return 'site';
    return slug.length <= 32 ? slug : slug.substring(0, 32);
  }

  String _scaffoldScript(String origin, String name) {
    final site = origin.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final title = name.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    return """
const SITE = '$site';
const LIST_URL = SITE + '/';
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
const CATEGORIES = [{ id: 'all', name: '全部' }];

function all(node, predicate, out) {
  out = out || [];
  if (!node) return out;
  if (predicate(node)) out.push(node);
  for (const child of node.children || []) all(child, predicate, out);
  return out;
}

function attr(node, key) {
  return node && node.attrs && node.attrs[key] ? node.attrs[key] : '';
}

function text(node) {
  if (!node) return '';
  if (node.text) return node.text;
  let value = '';
  for (const child of node.children || []) value += text(child);
  return value;
}

function clean(value) {
  return String(value || '').replace(/\\s+/g, ' ').trim();
}

function get(url) {
  const response = host.fetch({
    method: 'GET',
    url,
    headers: { 'User-Agent': UA, Referer: SITE + '/' },
  });
  if (response.status >= 400) throw new Error('请求失败：HTTP ' + response.status);
  return response.body;
}

function listUrl(page, category) {
  return LIST_URL;
}

function parseList(url) {
  const doc = host.parseHtml(get(url));
  const nodes = all(doc, (node) => node.tag === 'a' && String(attr(node, 'class')).indexOf('video-item') >= 0);
  const items = [];
  for (const node of nodes) {
    const href = host.resolveUrl(SITE + '/', attr(node, 'href'));
    const title = clean(attr(node, 'title') || text(node));
    if (!href || !title) continue;
    items.push({
      id: host.dramaId(href),
      sourceId: href,
      source: host.source,
      title,
      name: title,
      cover: '',
      episodes: 0,
    });
  }
  return items;
}

module.exports = {
  validCategory(category) {
    return category === '' || CATEGORIES.some((entry) => entry.id === category);
  },
  categories() {
    return CATEGORIES;
  },
  catalogPage(page, category) {
    const items = parseList(listUrl(page, category));
    return { items, hasMore: items.length > 0 };
  },
  search(page, query) {
    if (!query) return { items: [], hasMore: false };
    const items = parseList(LIST_URL + '?q=' + encodeURIComponent(query));
    return { items, hasMore: false };
  },
  detail(sourceId) {
    const doc = host.parseHtml(get(sourceId));
    const titleNode = all(doc, (node) => node.tag === 'h1')[0];
    const title = clean(text(titleNode)) || '$title';
    return {
      drama: {
        id: host.dramaId(sourceId),
        source: host.source,
        sourceId,
        title,
        name: title,
      },
      chapters: [{
        id: host.chapterId(sourceId, '1'),
        source: host.source,
        title: '播放',
        currentEpisode: 1,
        videoUrl: sourceId,
      }],
    };
  },
  resolveMedia(task) {
    const page = task.chapter && task.chapter.videoUrl;
    if (!page) throw new Error('没有播放页地址');
    const match = get(page).match(/https?:\\/\\/[^"'\\s]+\\.m3u8[^"'\\s]*/);
    if (!match) throw new Error('页面里没有找到 m3u8 地址');
    return { url: match[0] };
  },
};
""";
  }

  Future<Object?> _moduleProbe(Map<String, Object?> arguments) async {
    final source = _text(arguments, 'source');
    final manifest = _text(arguments, 'manifest');
    final script = _text(arguments, 'script');
    final action = _text(arguments, 'action');
    if (source.isEmpty && manifest.isEmpty && script.isEmpty) {
      throw const McpToolFailure('需要 source，或 manifest + script');
    }
    if (action.isEmpty) throw const McpToolFailure('需要 action');
    final started = DateTime.now().toUtc().subtract(const Duration(seconds: 1));
    Map<String, dynamic> result = const {};
    String? error;
    try {
      result = await repository.moduleProbe(
        source: source,
        manifest: manifest,
        script: script,
        command: action,
        page: _count(arguments, 'page', fallback: 1, max: 100),
        category: _text(arguments, 'category'),
        query: _text(arguments, 'query'),
        item: _text(arguments, 'item'),
        episode: _text(arguments, 'episode'),
      );
    } on AppFailure catch (failure) {
      error = failure.message;
    } catch (failure) {
      error = '$failure';
    }
    final hostsUsed = [
      for (final host in (result['hostsUsed'] as List? ?? const []))
        if (host is String) host,
    ];
    final suggested = manifest.isEmpty
        ? ''
        : mergeManifestHosts(manifest, hostsUsed);
    return {
      'source': source,
      'draft': source.isEmpty,
      'action': action,
      'result': result,
      'hostsUsed': hostsUsed,
      'suggestedManifest': suggested.isEmpty ? null : suggested,
      'error': ?error,
      'trace': await _moduleEvents(source: source, since: started),
    };
  }

  Future<Object?> _moduleReload(Map<String, Object?> arguments) async {
    final id = _text(arguments, 'id');
    if (id.isNotEmpty && !_moduleID.hasMatch(id)) {
      throw const McpToolFailure('模块 id 无效');
    }
    try {
      await repository.reloadModules(id);
    } on AppFailure catch (failure) {
      throw McpToolFailure(failure.message);
    }
    return {
      'reloaded': id.isEmpty ? 'all' : id,
      'modules': (await _modules()).length,
    };
  }

  Future<Object?> _moduleExport(Map<String, Object?> arguments) async {
    final id = _text(arguments, 'id');
    if (!_moduleID.hasMatch(id)) throw const McpToolFailure('模块 id 无效');
    final directory = Directory(
      path.join(await _supportDirectory(), 'modules', id),
    );
    final manifest = File(path.join(directory.path, 'manifest.json'));
    final script = File(path.join(directory.path, 'main.js'));
    if (!await manifest.exists() || !await script.exists()) {
      throw McpToolFailure('模块 $id 未安装');
    }
    final bytes = zipStore({
      'manifest.json': await manifest.readAsBytes(),
      'main.js': await script.readAsBytes(),
    });
    return {'id': id, 'zip_base64': base64Encode(bytes), 'bytes': bytes.length};
  }

  Future<Object?> _sourceList(Map<String, Object?> arguments) async => {
    'items': [
      for (final site in SourceSite.allValues)
        {
          'id': site.id,
          'name': site.name,
          'group': site.group,
          'adult': site.adult,
          'available': site.available,
          'enabled': store.sourceEnabled(site.id),
          'allowed': store.profile.allows(site.id),
        },
    ],
  };

  Future<Object?> _moduleLogs(Map<String, Object?> arguments) async {
    final source = _text(arguments, 'source');
    if (source.isEmpty) throw const McpToolFailure('需要 source');
    final limit = _count(arguments, 'limit', fallback: 100, max: 500);
    final events = await _moduleEvents(source: source, since: null);
    final tail = events.length > limit
        ? events.sublist(events.length - limit)
        : events;
    return {'source': source, 'events': tail};
  }

  Future<List<Map<String, Object?>>> _moduleEvents({
    required String source,
    required DateTime? since,
  }) async {
    final events = <Map<String, Object?>>[];
    for (final line in await _nativeLines()) {
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        continue;
      }
      if (decoded is! Map) continue;
      if (source.isNotEmpty && '${decoded['source'] ?? ''}' != source) continue;
      final event = '${decoded['event'] ?? ''}';
      if (!event.startsWith('module') && event != 'cover_failed') continue;
      if (since != null) {
        final time = DateTime.tryParse('${decoded['time'] ?? ''}');
        if (time != null && time.isBefore(since)) continue;
      }
      events.add({
        'time': decoded['time'],
        'level': decoded['level'],
        'event': event,
        'status': decoded['httpStatus'],
        'durationMs': decoded['durationMs'],
        'bytes': decoded['bytes'],
        'query': decoded['query'],
        'message': decoded['message'],
      });
    }
    return events;
  }

  Future<String> _supportDirectory() async =>
      (await getApplicationSupportDirectory()).path;
}
