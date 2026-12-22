import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

import 'picture_in_picture.dart';
import 'playback_preferences.dart';

double wideTargetAspect(double videoAspect, VideoFit fit) => switch (fit) {
  VideoFit.ratio4x3 => 4 / 3,
  VideoFit.ratio16x9 => 16 / 9,
  _ => videoAspect,
};

Size? computeWideWindowSize({
  required Size outerSize,
  required Size clientSize,
  required double aspectRatio,
  Size? displaySize,
  double minWidth = 600,
  double minHeight = 240,
}) {
  if (!aspectRatio.isFinite ||
      aspectRatio < 1 ||
      !outerSize.isFinite ||
      outerSize.isEmpty ||
      !clientSize.isFinite ||
      clientSize.isEmpty) {
    return null;
  }
  final chromeW = math.max(0.0, outerSize.width - clientSize.width);
  final chromeH = math.max(0.0, outerSize.height - clientSize.height);
  double landscapeHeight(double width, double height) =>
      height >= width ? math.max(minHeight, width - 1) : height;

  var width = clientSize.width;
  var height = landscapeHeight(width, width / aspectRatio);
  if (displaySize != null && displaySize.isFinite && !displaySize.isEmpty) {
    final maxOuterH = math.max(minHeight + chromeH, displaySize.height - 48);
    if (height + chromeH > maxOuterH) {
      height = math.max(minHeight, maxOuterH - chromeH);
      width = math.max(minWidth, height * aspectRatio);
      height = landscapeHeight(width, height);
    }
  }
  final target = Size(
    math.max(minWidth, width + chromeW),
    math.max(minHeight, height + chromeH),
  );
  if ((target.width - outerSize.width).abs() < 1 &&
      (target.height - outerSize.height).abs() < 1) {
    return null;
  }
  return target;
}

class WideWindow {
  WideWindow(
    this._window, {
    required this._inMiniWindow,
    Future<void> Function(Size size)? setMinimumSize,
  }) : _setMinimumSize = setMinimumSize ?? _window.setMinimumSize;

  static final instance = WideWindow(
    windowManager,
    inMiniWindow: () => PictureInPicture.instance.window,
    setMinimumSize: setDesktopMinimumSize,
  );

  final WindowManager _window;
  final bool Function() _inMiniWindow;
  final Future<void> Function(Size size) _setMinimumSize;
  Future<void> _pending = Future.value();
  Size? _restoreSize;
  bool _relaxedMinimumSize = false;

  bool get active => _restoreSize != null;
  Future<void> get settled => _pending;
  bool get _windows => defaultTargetPlatform == TargetPlatform.windows;
  Future<bool> get _suspended async =>
      _inMiniWindow() ||
      await _window.isMaximized() ||
      await _window.isFullScreen();

  Future<void> transition(Future<void> Function() change) =>
      _pending = _pending.then((_) => change()).catchError((Object error) {
        debugPrint('WideWindow: $error');
      });

  Size _windowsSize(Size size, double dpr) {
    double align(double value) => ((value * dpr).round() + 0.25) / dpr;
    return Size(align(size.width), align(size.height));
  }

  Future<void> sync({
    required double aspectRatio,
    required Size clientSize,
    required double devicePixelRatio,
    Size? displaySize,
  }) => transition(() async {
    if (await _suspended) return;
    final outerSize = await _window.getSize();
    final target = computeWideWindowSize(
      outerSize: outerSize,
      clientSize: clientSize,
      aspectRatio: aspectRatio,
      displaySize: displaySize,
    );
    if (target == null) return;
    _restoreSize ??= outerSize;
    final size = _windows
        ? _windowsSize(target, devicePixelRatio)
        : Size(target.width.roundToDouble(), target.height.roundToDouble());
    if (size.width < desktopMinimumSize.width ||
        size.height < desktopMinimumSize.height) {
      await _setMinimumSize(
        Size(
          math.min(desktopMinimumSize.width, size.width),
          math.min(desktopMinimumSize.height, size.height),
        ),
      );
      _relaxedMinimumSize = true;
    }
    await _window.setSize(size);
  });

  Future<void> restore() => transition(() async {
    final size = _restoreSize;
    if (size == null) return;
    final mini = _inMiniWindow();
    if (!mini &&
        !await _window.isMaximized() &&
        !await _window.isFullScreen()) {
      await _window.setSize(
        _windows ? _windowsSize(size, _window.getDevicePixelRatio()) : size,
      );
    }
    if (_relaxedMinimumSize) {
      if (!mini) await _setMinimumSize(desktopMinimumSize);
      _relaxedMinimumSize = false;
    }
    _restoreSize = null;
  });
}
