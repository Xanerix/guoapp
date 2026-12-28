import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';
import 'runtime_diagnostics.dart';
import 'picture_in_picture.dart';
import 'webdav_sync.dart';
import 'wide_window.dart';

const _key = 'mainWindow';
const _saveDebounce = Duration(milliseconds: 200);

Future<void> rememberWindowFrame({bool rememberMaximized = false}) async {
  final preferences = await SharedPreferences.getInstance();
  final values = preferences
      .getString(_key)
      ?.split(',')
      .map(int.tryParse)
      .toList();
  if (values != null &&
      (values.length == 4 || (rememberMaximized && values.length == 5)) &&
      !values.contains(null)) {
    try {
      await AppDevice.channel.invokeMethod<void>('setWindowFrame', {
        'left': values[0],
        'top': values[1],
        'width': values[2],
        'height': values[3],
        if (rememberMaximized)
          'maximized': values.length == 5 && values[4] == 1,
      });
    } catch (_) {}
  }
  windowManager.addListener(WindowFrameKeeper(preferences, rememberMaximized));
  if (rememberMaximized) await windowManager.setPreventClose(true);
}

@visibleForTesting
class WindowFrameKeeper with WindowListener {
  WindowFrameKeeper(
    this.preferences,
    this.rememberMaximized, {
    this.debounce = _saveDebounce,
  });

  final SharedPreferences preferences;
  final bool rememberMaximized;
  final Duration debounce;
  Future<void> _pending = Future.value();
  Timer? _saveTimer;
  String? _lastSaved;
  bool _closing = false;

  void _scheduleSave() {
    if (_closing) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(debounce, () {
      _saveTimer = null;
      unawaited(_queueSave());
    });
  }

  Future<void> _queueSave() {
    _saveTimer?.cancel();
    _saveTimer = null;
    return _pending = _pending.then((_) => _save());
  }

  Future<void> _save() async {
    if (WideWindow.instance.active) return;
    if (!rememberMaximized && PictureInPicture.instance.window) return;
    try {
      final frame = await AppDevice.channel.invokeMapMethod<String, num>(
        'windowFrame',
      );
      if (frame case {
        'left': final left,
        'top': final top,
        'width': final width,
        'height': final height,
      }) {
        final encoded = [
          left,
          top,
          width,
          height,
          if (rememberMaximized) frame['maximized'] ?? 0,
        ].map((value) => value.round()).join(',');
        if (encoded == _lastSaved) return;
        await preferences.setString(_key, encoded);
        _lastSaved = encoded;
      }
    } catch (_) {}
  }

  @visibleForTesting
  void dispose() {
    _saveTimer?.cancel();
    _saveTimer = null;
  }

  @override
  void onWindowMoved() => _scheduleSave();

  @override
  void onWindowResized() => _scheduleSave();

  @override
  void onWindowUnmaximize() => unawaited(_queueSave());

  @override
  void onWindowMaximize() {
    if (rememberMaximized) unawaited(_queueSave());
  }

  @override
  void onWindowMinimize() {
    if (rememberMaximized) unawaited(_queueSave());
  }

  @override
  void onWindowClose() async {
    if (!rememberMaximized) {
      if (_saveTimer?.isActive ?? false) {
        unawaited(_queueSave());
      }
      return;
    }
    if (_closing) return;
    _closing = true;
    try {
      await Future.wait([WebDavSyncController.prepareForExit(), _queueSave()]);
      await RuntimeDiagnostics.instance.close();
      await windowManager.setPreventClose(false);
      windowManager.removeListener(this);
      await windowManager.close();
    } catch (_) {
      WebDavSyncController.cancelExit();
      _closing = false;
    }
  }
}
