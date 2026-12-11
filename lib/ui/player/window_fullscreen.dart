import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_device.dart';

class _FullscreenTransition with WindowListener {
  _FullscreenTransition(this.entering);
  final bool entering;
  final done = Completer<void>();

  @override
  void onWindowEnterFullScreen() {
    if (entering && !done.isCompleted) done.complete();
  }

  @override
  void onWindowLeaveFullScreen() {
    if (!entering && !done.isCompleted) done.complete();
  }
}

Future<void> setWindowFullScreen(
  bool value, {
  bool waitForTransition = false,
}) async {
  try {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await AppDevice.channel.invokeMethod<void>('setFullScreen', {
        'enabled': value,
      });
    } else if (waitForTransition) {
      if (await windowManager.isFullScreen() == value) return;
      final transition = _FullscreenTransition(value);
      windowManager.addListener(transition);
      try {
        await windowManager.setFullScreen(value);
        await transition.done.future.timeout(const Duration(seconds: 3));
      } finally {
        windowManager.removeListener(transition);
      }
    } else {
      await windowManager.setFullScreen(value);
    }
  } catch (_) {}
}
