import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_device.dart';
import 'app_language.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'media_controls.dart';
import 'mini_edge_snap.dart';
import 'picture_in_picture.dart';

const _preferenceKey = 'bossKey';
const _enabledPreferenceKey = 'bossKeyEnabled';
const _resumePreferenceKey = 'bossKeyResume';
final _keyPattern = RegExp(r'^([A-Z0-9]|F([1-9]|1[0-2]))$');

@immutable
class BossKey {
  const BossKey({
    required this.key,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
    this.meta = false,
  });

  final String key;
  final bool ctrl;
  final bool alt;
  final bool shift;
  final bool meta;

  static BossKey? parse(String? text) {
    if (text == null) return null;
    final parts = text.split('+');
    final value = BossKey(
      key: parts.last,
      ctrl: parts.contains('ctrl'),
      alt: parts.contains('alt'),
      shift: parts.contains('shift'),
      meta: parts.contains('meta'),
    );
    return value._valid ? value : null;
  }

  static BossKey? fromEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return null;
    final keyboard = HardwareKeyboard.instance;
    final value = BossKey(
      key: event.logicalKey.keyLabel.toUpperCase(),
      ctrl: keyboard.isControlPressed,
      alt: keyboard.isAltPressed,
      shift: keyboard.isShiftPressed,
      meta: keyboard.isMetaPressed,
    );
    return value._valid ? value : null;
  }

  bool get _valid => _keyPattern.hasMatch(key);

  String get encoded => [
    if (ctrl) 'ctrl',
    if (alt) 'alt',
    if (shift) 'shift',
    if (meta) 'meta',
    key,
  ].join('+');

  String get label => Platform.isMacOS
      ? [if (ctrl) '⌃', if (alt) '⌥', if (shift) '⇧', if (meta) '⌘', key].join()
      : [
          if (ctrl) 'Ctrl',
          if (alt) 'Alt',
          if (shift) 'Shift',
          if (meta) 'Win',
          key,
        ].join('+');

  Map<String, Object> get _arguments => {
    'key': key,
    'ctrl': ctrl,
    'alt': alt,
    'shift': shift,
    'meta': meta,
  };
}

final bossKey = ValueNotifier<BossKey?>(null);
final bossKeyEnabled = ValueNotifier<bool>(false);
final bossKeyResume = ValueNotifier<bool>(false);
VoidCallback? _resumePlayback;

Future<bool> _register(BossKey? value) async {
  try {
    return await AppDevice.channel.invokeMethod<bool>(
          'setBossKey',
          value?._arguments,
        ) ??
        false;
  } catch (_) {
    return false;
  }
}

Future<void> _handle(MethodCall call) async {
  if (call.method == 'bossKeyHidden') {
    final media = MediaControls.instance;
    _resumePlayback = bossKeyResume.value && bossKeyEnabled.value
        ? media.captureResume()
        : null;
    media.pause();
    return;
  }
  if (call.method == 'bossKeyRestored') {
    final resume = _resumePlayback;
    _resumePlayback = null;
    if (bossKeyResume.value && bossKeyEnabled.value) resume?.call();
    return;
  }
  if (call.method == 'disableAnimationsChanged') {
    AppDevice.updateWindowsAnimations(call.arguments as bool);
    return;
  }
  handleMiniEdgeCall(call);
  PictureInPicture.instance.handleDesktopCall(call);
}

Future<void> restoreBossKey() async {
  AppDevice.installHandler((call) async {
    await _handle(call);
    return null;
  });
  final preferences = await SharedPreferences.getInstance();
  final value = BossKey.parse(preferences.getString(_preferenceKey));
  final enabled = preferences.getBool(_enabledPreferenceKey) ?? value != null;
  _resumePlayback = null;
  bossKey.value = value;
  bossKeyEnabled.value = value != null && enabled;
  bossKeyResume.value = preferences.getBool(_resumePreferenceKey) ?? false;
  if (bossKeyEnabled.value && value != null && !await _register(value)) {
    DiaryService.add('[App] 老板键 ${value.label} 注册失败，可能已被其他程序占用');
  }
}

Future<void> suspendBossKey() => _register(null);

Future<void> resumeBossKey() =>
    _register(bossKeyEnabled.value ? bossKey.value : null);

Future<void> setBossKey(BossKey? value) async {
  final shouldRegister =
      value != null && (bossKeyEnabled.value || bossKey.value == null);
  if (shouldRegister && !await _register(value)) {
    await resumeBossKey();
    throw AppFailure(tr('{0} 已被其他程序占用', [value.label]));
  }
  if (!shouldRegister) await _register(null);
  final preferences = await SharedPreferences.getInstance();
  if (value == null) {
    await preferences.remove(_preferenceKey);
    await preferences.setBool(_enabledPreferenceKey, false);
    bossKey.value = null;
    bossKeyEnabled.value = false;
  } else {
    await preferences.setString(_preferenceKey, value.encoded);
    await preferences.setBool(_enabledPreferenceKey, shouldRegister);
    bossKey.value = value;
    bossKeyEnabled.value = shouldRegister;
  }
}

Future<void> setBossKeyResume(bool enabled) async {
  final preferences = await SharedPreferences.getInstance();
  await preferences.setBool(_resumePreferenceKey, enabled);
  bossKeyResume.value = enabled;
  if (!enabled) _resumePlayback = null;
}

Future<void> setBossKeyEnabled(bool enabled) async {
  final value = bossKey.value;
  if (enabled) {
    if (value == null) return;
    if (!await _register(value)) {
      throw AppFailure(tr('{0} 已被其他程序占用', [value.label]));
    }
  } else {
    await _register(null);
  }
  final preferences = await SharedPreferences.getInstance();
  await preferences.setBool(_enabledPreferenceKey, enabled);
  bossKeyEnabled.value = enabled;
}
