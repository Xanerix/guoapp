import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core_bridge.dart';
import '../local_store.dart';
import 'mcp_server.dart';
import 'mcp_tools.dart';

class McpSettings extends ChangeNotifier {
  McpSettings._();

  static final instance = McpSettings._();

  static const defaultPort = 8739;
  static const _enabledKey = 'mcp.enabled';
  static const _portKey = 'mcp.port';
  static const _tokenKey = 'mcp.token';

  final _random = Random.secure();
  var _loaded = false;
  var _enabled = false;
  var _port = defaultPort;
  var _token = '';
  String? _error;
  McpServer? _server;
  List<McpTool> _tools = const [];
  String _version = '';

  bool get enabled => _enabled;
  int get port => _port;
  String get token => _token;
  String? get error => _error;
  bool get running => _server != null;
  List<String> get urls => _server?.urls ?? const [];

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final preferences = await SharedPreferences.getInstance();
    _enabled = preferences.getBool(_enabledKey) ?? false;
    _port = (preferences.getInt(_portKey) ?? defaultPort).clamp(1024, 65535);
    _token = preferences.getString(_tokenKey) ?? '';
    if (_token.isEmpty) {
      _token = _newToken();
      await preferences.setString(_tokenKey, _token);
    }
  }

  Future<void> attach({
    required AppRepository repository,
    required LocalStore store,
    required String version,
  }) async {
    await load();
    _version = version;
    _tools = McpTools(
      repository: repository,
      store: store,
      version: version,
      addresses: () => _server?.addresses ?? const [],
    ).all;
    if (_enabled) await restart();
  }

  Future<void> setEnabled(bool value) async {
    await load();
    if (_enabled == value) return;
    _enabled = value;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_enabledKey, value);
    if (value) {
      await restart();
    } else {
      await _stop();
      _error = null;
      notifyListeners();
    }
  }

  Future<void> setPort(int value) async {
    await load();
    final port = value.clamp(1024, 65535);
    if (port == _port) return;
    _port = port;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_portKey, port);
    if (_enabled) {
      await restart();
    } else {
      notifyListeners();
    }
  }

  Future<void> resetToken() async {
    await load();
    _token = _newToken();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_tokenKey, _token);
    if (_enabled) {
      await restart();
    } else {
      notifyListeners();
    }
  }

  Future<void> restart() async {
    await _stop();
    if (_tools.isEmpty) {
      _error = '服务尚未就绪，请重新打开应用';
      notifyListeners();
      return;
    }
    try {
      _server = await McpServer.start(
        port: _port,
        token: _token,
        endpoint: McpEndpoint(tools: _tools, version: _version),
      );
      _error = null;
    } on SocketException catch (failure) {
      _error = '无法监听端口 $_port：${failure.osError?.message ?? failure.message}';
    } catch (failure) {
      _error = '$failure';
    }
    notifyListeners();
  }

  Future<void> _stop() async {
    await _server?.close();
    _server = null;
  }

  String _newToken() => List.generate(
    24,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}
