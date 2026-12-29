import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';
import 'app_language.dart';
import 'window_on_top.dart';

typedef MiniWindowFrame = ({double left, double top, double extent});

typedef IOSPictureInPicturePlayback = ({
  Player player,
  int generation,
  bool acceptingFrames,
  bool opened,
  bool failed,
  bool playing,
  bool autoEnter,
  bool continues,
  Duration position,
  Duration duration,
  double rate,
});

Size get desktopMinimumSize => defaultTargetPlatform == TargetPlatform.windows
    ? const Size(720, 480)
    : const Size(960, 640);

Future<void> setDesktopMinimumSize(Size size, {double? portraitAspect}) {
  if (defaultTargetPlatform == TargetPlatform.windows) {
    return AppDevice.channel.invokeMethod<void>('setMinimumSize', {
      'width': size.width,
      'height': size.height,
      'portraitAspect': ?portraitAspect,
    });
  }
  return windowManager.setMinimumSize(size);
}

const _miniExtent = 480.0;
const _miniTrayHintKey = 'miniTrayHintShown';

double _clampRatio(double aspectRatio) =>
    aspectRatio.isFinite && aspectRatio > 0
    ? aspectRatio.clamp(1 / 2.39, 2.39)
    : 16 / 9;

Map<String, int> _ratio(double aspectRatio) {
  final ratio = _clampRatio(aspectRatio);
  return ratio >= 1
      ? {'width': (1000 * ratio).round(), 'height': 1000}
      : {'width': 1000, 'height': (1000 / ratio).round()};
}

Size _miniSize(double ratio, double extent) =>
    ratio >= 1 ? Size(extent, extent / ratio) : Size(extent * ratio, extent);

class PictureInPicture extends ChangeNotifier {
  PictureInPicture._() {
    if (!_system) return;
    if (_ios) {
      _iosChannel.setMethodCallHandler(_handle);
    } else {
      AppDevice.installHandler(_handle);
    }
    AppLifecycleListener(onStateChange: _lifecycleChanged);
    unawaited(_status());
  }

  static final instance = PictureInPicture._();
  static const _iosChannel = MethodChannel('duanju/ios_pip');

  bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;
  bool get _system => _ios || defaultTargetPlatform == TargetPlatform.android;
  MethodChannel get _channel => _ios ? _iosChannel : AppDevice.channel;

  void Function(String action)? onAction;
  Future<Duration?> Function(int generation, Duration offset)? onSeek;
  void Function(String message)? onDiagnostic;
  bool _supported = false;
  bool _iosPossible = false;
  bool _active = false;
  bool _pending = false;
  bool _leaving = false;
  bool _window = false;
  bool _windowPassthrough = false;
  double? _windowRatio;
  Timer? _timer;
  Map<String, Object>? _sent;
  IOSPictureInPicturePlayback? _iosSent;
  DateTime? _iosSentAt;
  int _iosUpdate = 0;
  ({Rect bounds, bool maximized, bool fullScreen})? _macRestore;

  bool get available => switch (defaultTargetPlatform) {
    TargetPlatform.android => _supported,
    TargetPlatform.iOS => _supported && (_iosPossible || _active),
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux => true,
    _ => false,
  };

  bool get shown => _active || _pending || _window;
  bool get leaving => _leaving;
  bool get window => _window;
  bool get windowPassthrough => _windowPassthrough;

  bool get active => _active || _ios && _pending;
  bool get systemWindowActive => _active;

  Future<void> _status() async {
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'pictureInPictureStatus',
      );
      _supported = status?['supported'] == true;
      _iosPossible = status?['possible'] == true;
    } catch (_) {
      _supported = false;
    }
    notifyListeners();
  }

  Future<Object?> _handle(MethodCall call) async {
    final arguments = call.arguments;
    switch (call.method) {
      case 'pictureInPictureDiagnostic':
        if (arguments is String) onDiagnostic?.call(arguments);
      case 'pictureInPictureChanged':
        _setActive(arguments is Map && arguments['active'] == true);
      case 'pictureInPicturePending':
        if (_ios) {
          _setPending();
        } else {
          _pending = true;
          notifyListeners();
        }
      case 'pictureInPicturePossible':
        final possible = arguments == true;
        if (_iosPossible == possible) return null;
        _iosPossible = possible;
        notifyListeners();
      case 'pictureInPictureAction':
        if (arguments case {'action': final String action}) {
          onAction?.call(action);
        }
      case 'pictureInPictureSeek':
        if (arguments case {
          'generation': final int generation,
          'offset': final int offset,
        } when _ios) {
          final position = await onSeek?.call(
            generation,
            Duration(microseconds: offset),
          );
          return position?.inMicroseconds;
        }
    }
    return null;
  }

  void handleDesktopCall(MethodCall call) {
    switch (call.method) {
      case 'miniPassthroughChanged':
        final enabled = call.arguments == true;
        if (_windowPassthrough == enabled) return;
        _windowPassthrough = enabled;
        notifyListeners();
      case 'miniWindowExitRequested':
        if (_window) onAction?.call('exitMini');
    }
  }

  void _setPending() {
    _pending = true;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), () {
      if (!_pending) return;
      _pending = false;
      notifyListeners();
    });
    notifyListeners();
  }

  void _setActive(bool active) {
    _timer?.cancel();
    _leaving = _active && !active;
    _active = active;
    _pending = false;
    if (_leaving) {
      _timer = Timer(const Duration(milliseconds: 700), () {
        _leaving = false;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  void _lifecycleChanged(AppLifecycleState state) {
    if (_ios || !_pending || state == AppLifecycleState.inactive) return;
    _pending = false;
    notifyListeners();
  }

  void update({
    required double aspectRatio,
    required bool playing,
    required bool hasPrevious,
    required bool hasNext,
    required bool autoEnter,
  }) {
    if (!_system || _ios || !_supported) return;
    final next = <String, Object>{
      ..._ratio(aspectRatio),
      'playing': playing,
      'hasPrevious': hasPrevious,
      'hasNext': hasNext,
      'autoEnter': autoEnter,
    };
    if (mapEquals(next, _sent)) return;
    _sent = next;
    unawaited(
      AppDevice.channel
          .invokeMethod<void>('updatePictureInPicture', next)
          .catchError((Object _) {}),
    );
  }

  bool _shouldCoalesceIOSUpdate(
    IOSPictureInPicturePlayback previous,
    IOSPictureInPicturePlayback next,
    DateTime now,
  ) {
    if (previous == next) return true;
    if (!identical(previous.player, next.player) ||
        previous.generation != next.generation ||
        previous.acceptingFrames != next.acceptingFrames ||
        previous.opened != next.opened ||
        previous.failed != next.failed ||
        previous.playing != next.playing ||
        previous.autoEnter != next.autoEnter ||
        previous.continues != next.continues ||
        previous.duration != next.duration ||
        previous.rate != next.rate ||
        next.rate <= 0) {
      return false;
    }
    final sentAt = _iosSentAt;
    if (sentAt == null) return false;
    final elapsed = now.difference(sentAt);
    if (elapsed >= const Duration(seconds: 1)) return false;
    if (next.position < previous.position) return false;
    final expectedMicros =
        previous.position.inMicroseconds +
        (elapsed.inMicroseconds * next.rate).round();
    return (next.position.inMicroseconds - expectedMicros).abs() < 200000;
  }

  void updateIOS(IOSPictureInPicturePlayback? playback) {
    if (!_ios || !_supported) return;
    if (playback == null) {
      clear();
      return;
    }
    final now = DateTime.now();
    if (_iosSent case final previous?
        when _shouldCoalesceIOSUpdate(previous, playback, now)) {
      return;
    }
    _iosSent = playback;
    _iosSentAt = now;
    unawaited(_sendIOSPlayback(playback, ++_iosUpdate));
  }

  Future<void> _sendIOSPlayback(
    IOSPictureInPicturePlayback playback,
    int revision,
  ) async {
    try {
      final handle = await playback.player.handle;
      if (_iosUpdate != revision) return;
      await _iosChannel.invokeMethod<void>('updatePictureInPicture', {
        'handle': handle,
        'generation': playback.generation,
        'acceptingFrames': playback.acceptingFrames,
        'opened': playback.opened,
        'failed': playback.failed,
        'playing': playback.playing,
        'autoEnter': playback.autoEnter,
        'continues': playback.continues,
        'position': playback.position.inMicroseconds,
        'duration': playback.duration.inMicroseconds,
        'rate': playback.rate,
      });
    } catch (_) {}
  }

  void clear() {
    if (_ios) {
      if (_iosSent == null) return;
      _iosSent = null;
      _iosSentAt = null;
      _iosUpdate++;
    } else {
      if (_sent == null) return;
      _sent = null;
    }
    unawaited(
      _channel
          .invokeMethod<void>('updatePictureInPicture')
          .catchError((Object _) {}),
    );
  }

  Future<void> enter(double aspectRatio, {MiniWindowFrame? frame}) async {
    if (_ios && _active) {
      await _iosChannel
          .invokeMethod<void>('stopPictureInPicture')
          .catchError((Object _) {});
      return;
    }
    if (shown || !available) return;
    if (_system) {
      return _enterSystem(aspectRatio);
    }
    final ratio = _clampRatio(aspectRatio);
    _window = true;
    _windowPassthrough = false;
    _windowRatio = ratio;
    notifyListeners();
    await WidgetsBinding.instance.endOfFrame;
    try {
      if (defaultTargetPlatform == TargetPlatform.windows) {
        final preferences = await SharedPreferences.getInstance();
        final showHint = preferences.getBool(_miniTrayHintKey) != true;
        await AppDevice.channel.invokeMethod<void>('setMiniWindow', {
          'enabled': true,
          'aspect': ratio,
          'alwaysOnTop': miniWindowOnTop.value,
          'passthroughLabel': tr('鼠标穿透'),
          'exitLabel': tr('退出小窗'),
          if (showHint) ...{
            'trayHintTitle': tr('小窗播放'),
            'trayHintBody': tr('可在右下角任务栏托盘图标中开关鼠标穿透或退出小窗'),
          },
          if (frame != null) ...{
            'left': frame.left.round(),
            'top': frame.top.round(),
            'extent': frame.extent.round(),
          },
        });
        if (showHint) {
          await preferences.setBool(_miniTrayHintKey, true);
        }
      } else {
        await _enterMac(ratio, frame);
      }
    } catch (_) {
      _window = false;
      _windowPassthrough = false;
      notifyListeners();
    }
  }

  Future<void> _enterSystem(double aspectRatio) async {
    if (_ios) {
      _setPending();
    } else {
      _timer?.cancel();
      _pending = true;
      notifyListeners();
    }
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'enterPictureInPicture',
        _ratio(aspectRatio),
      );
      if (status?['active'] == true || status?['requested'] == true) {
        if (!_ios && _pending) _setPending();
        return;
      }
    } catch (_) {}
    _pending = false;
    notifyListeners();
  }

  Future<void> _enterMac(double ratio, MiniWindowFrame? frame) async {
    final fullScreen = await windowManager.isFullScreen();
    if (fullScreen) {
      await windowManager.setFullScreen(false);
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    final maximized = await windowManager.isMaximized();
    _macRestore = (
      bounds: await windowManager.getBounds(),
      maximized: maximized,
      fullScreen: fullScreen,
    );
    if (maximized) await windowManager.unmaximize();
    await windowManager.setTitleBarStyle(
      TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    await windowManager.setMinimumSize(const Size(120, 120));
    await windowManager.setAlwaysOnTop(true);
    await windowManager.setAspectRatio(ratio);
    final size = _miniSize(ratio, frame?.extent ?? _miniExtent);
    if (frame != null) {
      await windowManager.setBounds(
        Rect.fromLTWH(frame.left, frame.top, size.width, size.height),
      );
    } else {
      await windowManager.setSize(size);
      await windowManager.setAlignment(Alignment.bottomRight);
    }
  }

  void resize(double aspectRatio) {
    final ratio = _clampRatio(aspectRatio);
    if (!_window || ratio == _windowRatio) return;
    _windowRatio = ratio;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      unawaited(
        AppDevice.channel
            .invokeMethod<void>('setMiniWindow', {
              'enabled': true,
              'aspect': ratio,
            })
            .catchError((Object _) {}),
      );
      return;
    }
    unawaited(() async {
      try {
        final size = await windowManager.getSize();
        await windowManager.setAspectRatio(ratio);
        await windowManager.setSize(
          _miniSize(ratio, math.max(size.width, size.height)),
        );
      } catch (_) {}
    }());
  }

  Future<MiniWindowFrame?> exit() async {
    if (!_window) return null;
    MiniWindowFrame? frame;
    try {
      if (defaultTargetPlatform == TargetPlatform.windows) {
        final values = await AppDevice.channel.invokeMapMethod<String, dynamic>(
          'setMiniWindow',
          {'enabled': false},
        );
        if (values case {
          'left': final int left,
          'top': final int top,
          'extent': final int extent,
        }) {
          frame = (
            left: left.toDouble(),
            top: top.toDouble(),
            extent: extent.toDouble(),
          );
        }
      } else {
        frame = await _exitMac();
      }
    } catch (_) {}
    await applyWindowOnTop();
    await WidgetsBinding.instance.endOfFrame;
    _window = false;
    _windowPassthrough = false;
    _windowRatio = null;
    notifyListeners();
    return frame;
  }

  Future<MiniWindowFrame> _exitMac() async {
    final bounds = await windowManager.getBounds();
    await windowManager.setAlwaysOnTop(false);
    await windowManager.setAspectRatio(0);
    await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    await windowManager.setMinimumSize(desktopMinimumSize);
    if (_macRestore case final restore?) {
      await windowManager.setBounds(restore.bounds);
      if (restore.maximized) await windowManager.maximize();
      if (restore.fullScreen) await windowManager.setFullScreen(true);
    }
    _macRestore = null;
    return (
      left: bounds.left,
      top: bounds.top,
      extent: math.max(bounds.width, bounds.height),
    );
  }
}
