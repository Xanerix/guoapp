import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_device.dart';
import 'app_update.dart';
import 'diary_service.dart';

class RuntimeDiagnostics {
  static const _marker = 'diagnostics.lastRun';
  static const _environmentFields = {
    'model',
    'cpu',
    'osVersion',
    'gpu',
    'renderer',
    'displayServer',
    'totalMemoryKB',
  };
  static const _resourceFields = {
    'rssKB',
    'availableMemoryKB',
    'threads',
    'handles',
    'gpuMemoryKB',
  };
  static final instance = RuntimeDiagnostics();
  final _clock = Stopwatch();
  Timer? _heartbeat;
  int _epoch = 0;
  int _previousPid = 0;
  int _lastTick = 0;
  bool _enabled = false, _sampling = false, _pinging = false;
  bool _previousNormal = false, _checked = false;
  bool _dumpEnabled = false;
  bool get dumpEnabled => _dumpEnabled;
  bool get enabled => _enabled;
  bool get canDump => Platform.isWindows && _enabled && _admin;
  bool _admin = false;
  late SharedPreferences _prefs;
  late String _directory;
  late String _version;
  late Map<String, String> Function() _playback;
  Map<String, Object> environment = const {};

  void initialize(
    SharedPreferences preferences,
    AppDevice device, {
    Map<String, String> Function()? playback,
  }) {
    _playback = playback ?? () => const {};
    _prefs = preferences;
    _directory = File(DiaryService.nativeLogPath!).parent.path;
    _version = formatDisplayVersion(device.version);
    final marker = preferences.get(_marker);
    if (marker is String) {
      final parts = marker.split(':');
      final start = int.tryParse(parts.first);
      if (start != null &&
          start > 0 &&
          start < int.parse(DiaryService.currentRun)) {
        DiaryService.previousRun = start.toString();
        if (parts.length >= 2) _previousPid = int.tryParse(parts[1]) ?? 0;
        _previousNormal = parts.length == 3 && parts.last == 'closed';
      }
    }
    AppDevice.onDiagnosticEvent = _event;
    AppDevice.installHandler();
  }

  Map<String, Object> get _arguments => {
    'directory': _directory,
    'run': DiaryService.currentRun,
    'enabled': _enabled,
    'allowDump': canDump && _dumpEnabled,
    'previousRun': DiaryService.previousRun ?? '',
    'previousPid': _previousPid,
  };

  Future<bool> _configure({bool clear = false}) async {
    try {
      return await AppDevice.channel
              .invokeMethod<bool>('configureDiagnostics', {
                ..._arguments,
                'clear': clear,
              })
              .timeout(const Duration(seconds: 3)) ==
          true;
    } catch (_) {
      return false;
    }
  }

  void setPrivacy({required bool allowed, required bool admin}) {
    final epoch = ++_epoch;
    _admin = admin;
    _enabled = allowed;
    _dumpEnabled = false;
    _stopWatch();
    if (!allowed) {
      environment = const {};
      _prefs.remove(_marker).ignore();
      unawaited(_configure());
      return;
    }
    _prefs.setString(_marker, '${DiaryService.currentRun}:$pid').ignore();
    lifecycle(WidgetsBinding.instance.lifecycleState);
    _start(epoch).ignore();
  }

  Future<void> _start(int epoch) async {
    await _configure();
    if (epoch != _epoch) return;
    if (!_checked) {
      _checked = true;
      _restoreExit(epoch).ignore();
    }
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    final platform = await _map('getDiagnosticEnvironment');
    var version = _version;
    try {
      version = formatDisplayVersion(
        await currentAppVersion().timeout(const Duration(seconds: 2)),
      );
    } catch (_) {
      version = _version;
    }
    if (epoch != _epoch) return;
    environment = {
      'version': version,
      ..._playback(),
      'platform': Platform.operatingSystem,
      'abi': Abi.current().toString(),
      'processors': Platform.numberOfProcessors,
      if (view != null) ...{
        'display':
            '${view.display.size.width.round()}x${view.display.size.height.round()}',
        'scale': double.parse(view.devicePixelRatio.toStringAsFixed(3)),
      },
      ...fields(platform, _environmentFields),
    };
    DiaryService.add(jsonEncode(environment), event: 'app.environment');
    await sample();
  }

  static Map<String, Object> fields(
    Map<String, dynamic>? data,
    Set<String> keys,
  ) {
    final result = <String, Object>{};
    for (final key in keys) {
      final value = data?[key];
      if (value is int && value >= 0) result[key] = value;
      if (value is String && value.length <= 160 && value.isNotEmpty) {
        result[key] = DiaryService.sanitize(value);
      }
    }
    return result;
  }

  Future<Map<String, dynamic>?> _map(String method, [Object? args]) async {
    try {
      return await AppDevice.channel
          .invokeMapMethod<String, dynamic>(method, args)
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      return null;
    }
  }

  Future<void> _restoreExit(int epoch) async {
    final previous = DiaryService.previousRun;
    if (previous == null) return;
    if (Platform.isLinux &&
        _previousPid > 0 &&
        await Directory('/proc/$_previousPid').exists()) {
      return;
    }
    final native = await readReport(_directory, previous);
    if (epoch != _epoch) return;
    final system = Platform.isAndroid || Platform.isLinux
        ? await _map('getLastProcessExit', _arguments)
        : null;
    if (epoch != _epoch) return;
    await DiaryService.checkExit(
      () async => system,
      native: native,
      normal: _previousNormal,
      previousPid: _previousPid,
    );
  }

  static Future<Map<String, dynamic>?> readReport(
    String directory,
    String run,
  ) async {
    if (!RegExp(r'^[0-9]{1,20}$').hasMatch(run)) return null;
    final file = File(path.join(directory, 'native-$run.json'));
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      try {
        if (await file.length() > 16384) return null;
        final row = jsonDecode(await file.readAsString());
        if (row is Map<String, dynamic> &&
            row['run'] == run &&
            row['detail'] is String &&
            const {
              'android.exception',
              'windows.exception',
              'apple.exception',
              'linux.signal',
            }.contains(row['kind'])) {
          return row;
        }
      } finally {
        await file.delete();
      }
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
    return null;
  }

  void _event(Object? raw) {
    if (!_enabled || raw is! Map) return;
    final kind = raw['kind'];
    final detail = raw['detail'];
    if (kind is! String ||
        detail is! String ||
        !const {
          'apple.crash',
          'apple.hang',
          'apple.memory',
          'android.memory',
        }.contains(kind)) {
      return;
    }
    final time = raw['time'];
    DiaryService.add(
      '${time is int ? 'reported_ms=$time ' : ''}$detail',
      event: kind,
      level: kind == 'apple.crash' ? 'error' : 'warning',
    );
  }

  Future<void> sample({int? speed, int? droppedFrames}) async {
    if (!_enabled || _sampling) return;
    final epoch = _epoch;
    _sampling = true;
    try {
      final stats = fields(
        await _map('getDiagnosticResources'),
        _resourceFields,
      );
      if (epoch != _epoch) return;
      stats.putIfAbsent('rssKB', () => ProcessInfo.currentRss ~/ 1024);
      if (speed != null && speed >= 0) stats['networkBps'] = speed;
      if (droppedFrames != null && droppedFrames >= 0) {
        stats['droppedFrames'] = droppedFrames;
      }
      DiaryService.add(
        stats.entries.map((e) => '${e.key}=${e.value}').join(' '),
        event: 'runtime.resources',
      );
    } finally {
      _sampling = false;
    }
  }

  void lifecycle(AppLifecycleState? state) {
    _stopWatch();
    if (!_enabled || state != AppLifecycleState.resumed) return;
    _clock.start();
    _lastTick = 0;
    _heartbeat = Timer.periodic(const Duration(seconds: 2), _tick);
  }

  void _stopWatch() {
    _heartbeat?.cancel();
    _heartbeat = null;
    _clock
      ..stop()
      ..reset();
  }

  Future<void> _tick(Timer timer) async {
    final now = _clock.elapsedMilliseconds;
    final lag = now - _lastTick - 2000;
    _lastTick = now;
    if (lag >= 5000) {
      DiaryService.add(
        'event_loop_delay_ms=$lag',
        event: 'runtime.delay',
        level: 'warning',
      );
    }
    if (_pinging) return;
    _pinging = true;
    try {
      final pong = await AppDevice.channel
          .invokeMethod<bool>('diagnosticPing')
          .timeout(const Duration(seconds: 6), onTimeout: () => false);
      if (_heartbeat != timer) return;
      final delay = _clock.elapsedMilliseconds - now;
      if (pong == false || delay >= 5000) {
        DiaryService.add(
          'platform_delay_ms=$delay',
          event: 'runtime.delay',
          level: 'warning',
        );
      }
    } on MissingPluginException {
      timer.cancel();
    } on PlatformException {
      return;
    } finally {
      _pinging = false;
    }
  }

  Future<void> setDumpEnabled(bool value) async {
    if (!canDump) throw StateError('Diagnostics unavailable');
    _dumpEnabled = value;
    if (!await _configure()) {
      _dumpEnabled = false;
      unawaited(_configure());
      throw StateError('Dump configuration failed');
    }
  }

  Future<void> clear() async {
    _epoch++;
    _dumpEnabled = false;
    _previousPid = 0;
    _previousNormal = false;
    _checked = true;
    final cleared = await _configure(clear: true);
    final reset = _enabled
        ? await _prefs.setString(_marker, '${DiaryService.currentRun}:$pid')
        : await _prefs.remove(_marker);
    if (!cleared || !reset) {
      throw const FileSystemException('Diagnostic cleanup failed');
    }
  }

  Future<void> close() async {
    _stopWatch();
    if (_enabled && _prefs.get(_marker) == '${DiaryService.currentRun}:$pid') {
      DiaryService.add('normal close', event: 'app.closed');
      await _prefs
          .setString(_marker, '${DiaryService.currentRun}:$pid:closed')
          .timeout(const Duration(milliseconds: 400), onTimeout: () => false)
          .catchError((_) => false);
    }
    await DiaryService.prepareForExit();
  }
}
