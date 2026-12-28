import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

import 'picture_in_picture.dart';
import 'playback_preferences.dart';

double wideTargetAspect(double videoAspect, VideoFit fit) => switch (fit) {
  VideoFit.ratio4x3 => videoAspect < 1 ? 3 / 4 : 4 / 3,
  VideoFit.ratio16x9 => videoAspect < 1 ? 9 / 16 : 16 / 9,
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

const _portraitMinimum = Size(380, 480);

Size? computePortraitWindowSize({
  required Size outerSize,
  required Size clientSize,
  required double aspectRatio,
  Size? displaySize,
}) {
  if (!aspectRatio.isFinite ||
      aspectRatio <= 0 ||
      aspectRatio >= 1 ||
      !outerSize.isFinite ||
      outerSize.isEmpty ||
      !clientSize.isFinite ||
      clientSize.isEmpty) {
    return null;
  }
  final border = math.max(0.0, outerSize.width - clientSize.width);
  final title = math.max(0.0, outerSize.height - clientSize.height);
  var height = math.max(
    clientSize.height,
    (_portraitMinimum.width - border) / aspectRatio,
  );
  if (displaySize != null && displaySize.isFinite && !displaySize.isEmpty) {
    height = math.min(height, displaySize.height - 48 - title);
  }
  height = math.max(height, _portraitMinimum.height - title);
  return Size(
    math.max(_portraitMinimum.width, height * aspectRatio + border),
    height + title,
  );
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
  Size? _beforePortraitFit;
  bool _portrait = false;
  bool _relaxedMinimumSize = false;

  bool get portrait => _portrait;
  bool get active => _restoreSize != null || portrait;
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

  Future<void> portraitMode({
    required double? aspectRatio,
    required Size clientSize,
    required double devicePixelRatio,
    required Size displaySize,
  }) => transition(() async {
    if (!_windows || _inMiniWindow()) return;
    _portrait = true;
    _relaxedMinimumSize = true;
    await setDesktopMinimumSize(_portraitMinimum, portraitAspect: aspectRatio);
    if (await _suspended) return;
    final outer = await _window.getSize();
    _restoreSize ??= outer;
    if (aspectRatio == null) {
      if (_beforePortraitFit case final original?) {
        await _window.setSize(_windowsSize(original, devicePixelRatio));
        _beforePortraitFit = null;
      }
      return;
    }
    final target = computePortraitWindowSize(
      outerSize: outer,
      clientSize: clientSize,
      aspectRatio: aspectRatio,
      displaySize: displaySize,
    );
    if (target == null) return;
    _beforePortraitFit ??= outer;
    if ((outer.width - target.width).abs() >= 1 ||
        (outer.height - target.height).abs() >= 1) {
      await _window.setSize(_windowsSize(target, devicePixelRatio));
    }
  });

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
    if (!active) return;
    final mini = _inMiniWindow();
    if (size != null &&
        !mini &&
        !await _window.isMaximized() &&
        !await _window.isFullScreen() &&
        (!portrait || await _window.getSize() != size)) {
      await _window.setSize(
        _windows ? _windowsSize(size, _window.getDevicePixelRatio()) : size,
      );
    }
    if (_relaxedMinimumSize) {
      if (!mini) await _setMinimumSize(desktopMinimumSize);
      _relaxedMinimumSize = false;
    }
    _beforePortraitFit = null;
    _portrait = false;
    _restoreSize = null;
  });
}
