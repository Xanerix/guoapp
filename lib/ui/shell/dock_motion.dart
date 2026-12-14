import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

class DockMotion extends ChangeNotifier {
  DockMotion(TickerProvider vsync, int index)
    : position = index.toDouble(),
      _target = index.toDouble() {
    _ticker = vsync.createTicker(_tick);
  }

  late final Ticker _ticker;
  Duration _last = Duration.zero;
  double _target;
  bool _held = false;
  double position;
  double _velocity = 0;
  double lift = 0;
  double stretch = 0;
  double _liftSpeed = 0;
  double _stretchSpeed = 0;

  void jump(int index) {
    _ticker.stop();
    _held = false;
    _target = position = index.toDouble();
    _velocity = lift = stretch = _liftSpeed = _stretchSpeed = 0;
  }

  void move(double target, {required bool held, double? releaseSpeed}) {
    if (held && !_held) _liftSpeed = 16;
    if (releaseSpeed != null) _velocity = releaseSpeed.clamp(-10.0, 10.0);
    _held = held;
    _target = target;
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final dt =
        (elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;
    if (dt <= 0) return;
    final height = _held ? 1.0 : 0.0;
    for (var left = math.min(dt, .05); left > 0;) {
      final step = math.min(left, 1 / 240);
      left -= step;
      final pull = (_target - position) * (_held ? 3600 : 560);
      _velocity += (pull - _velocity * (_held ? 110 : 38)) * step;
      position += _velocity * step;
      final tension = math.min(.21, _velocity.abs() * .024);
      _stretchSpeed += ((tension - stretch) * 620 - _stretchSpeed * 25) * step;
      stretch += _stretchSpeed * step;
      final rise = (height - lift) * (_held ? 680 : 340);
      _liftSpeed += (rise - _liftSpeed * (_held ? 39 : 30)) * step;
      lift += _liftSpeed * step;
    }
    if ((position - _target).abs() < .0005 &&
        (lift - height).abs() < .001 &&
        stretch.abs() < .001 &&
        _velocity.abs() + _liftSpeed.abs() + _stretchSpeed.abs() < .025) {
      _ticker.stop();
      position = _target;
      lift = height;
      _velocity = stretch = _liftSpeed = _stretchSpeed = 0;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}
