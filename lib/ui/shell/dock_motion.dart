import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

class DockMotion extends ChangeNotifier {
  DockMotion(TickerProvider vsync, int index, {this._liquid = true})
    : position = index.toDouble(),
      _target = index.toDouble() {
    _ticker = vsync.createTicker(_tick);
  }

  late final Ticker _ticker;
  Duration _last = Duration.zero;
  bool _liquid;
  double _target;
  bool _held = false;
  double position;
  double _velocity = 0;
  double lift = 0;
  double stretch = 0;
  double _liftSpeed = 0;
  double _stretchSpeed = 0;

  void setLiquid(bool value) {
    if (_liquid == value) return;
    _liquid = value;
    if (!_liquid &&
        (lift != 0 || stretch != 0 || _liftSpeed != 0 || _stretchSpeed != 0)) {
      lift = stretch = _liftSpeed = _stretchSpeed = 0;
      if ((position - _target).abs() < .0005 && _velocity.abs() < .01) {
        _ticker.stop();
        position = _target;
        _velocity = 0;
      }
      notifyListeners();
    }
  }

  void jump(int index) {
    _ticker.stop();
    _held = false;
    _target = position = index.toDouble();
    _velocity = lift = stretch = _liftSpeed = _stretchSpeed = 0;
  }

  void drag(double target) {
    if (_liquid && !_held) _liftSpeed = 16;
    _held = true;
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
    if (_liquid) {
      for (var left = math.min(dt, .05); left > 0;) {
        final step = math.min(left, 1 / 240);
        left -= step;
        final pull = (_target - position) * 3600;
        _velocity += (pull - _velocity * 110) * step;
        position += _velocity * step;
        final tension = math.min(.21, _velocity.abs() * .024);
        _stretchSpeed +=
            ((tension - stretch) * 620 - _stretchSpeed * 25) * step;
        stretch += _stretchSpeed * step;
        final rise = (1 - lift) * 680;
        _liftSpeed += (rise - _liftSpeed * 39) * step;
        lift += _liftSpeed * step;
      }
      if ((position - _target).abs() < .0005 &&
          (lift - 1).abs() < .001 &&
          stretch.abs() < .001 &&
          _velocity.abs() + _liftSpeed.abs() + _stretchSpeed.abs() < .025) {
        _ticker.stop();
        position = _target;
        lift = 1;
        _velocity = stretch = _liftSpeed = _stretchSpeed = 0;
      }
    } else {
      for (var left = math.min(dt, .05); left > 0;) {
        final step = math.min(left, 1 / 240);
        left -= step;
        final pull = (_target - position) * 2500;
        _velocity += (pull - _velocity * 100) * step;
        position += _velocity * step;
      }
      lift = stretch = _liftSpeed = _stretchSpeed = 0;
      if ((position - _target).abs() < .0005 && _velocity.abs() < .01) {
        _ticker.stop();
        position = _target;
        _velocity = 0;
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}
