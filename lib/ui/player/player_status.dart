import 'dart:async';

import 'package:flutter/material.dart';

import '../../playback_session.dart';

String formatNetworkSpeed(int bytesPerSecond) {
  if (bytesPerSecond >= 1024 * 1024) {
    return '${(bytesPerSecond / 1024 / 1024).toStringAsFixed(1)} MB/s';
  }
  return '${(bytesPerSecond / 1024).round()} KB/s';
}

class NetworkSpeedText extends StatefulWidget {
  const NetworkSpeedText({
    super.key,
    required this.session,
    this.style,
    this.active = true,
  });
  final PlaybackSession session;
  final TextStyle? style;
  final bool active;

  @override
  State<NetworkSpeedText> createState() => _NetworkSpeedTextState();
}

class _NetworkSpeedTextState extends State<NetworkSpeedText> {
  Timer? _timer;
  int? _speed;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(NetworkSpeedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sessionChanged = !identical(oldWidget.session, widget.session);
    if (sessionChanged) _speed = null;
    if (oldWidget.active != widget.active || sessionChanged) {
      _sync();
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _sync() {
    _stop();
    if (!widget.active) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    unawaited(_poll());
  }

  void _stop() {
    _generation++;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _poll() async {
    final generation = _generation;
    final speed = await widget.session.networkSpeed();
    if (!mounted || generation != _generation || !widget.active) return;
    if (speed != _speed) setState(() => _speed = speed);
  }

  @override
  Widget build(BuildContext context) {
    final speed = _speed;
    if (speed == null) return const SizedBox.shrink();
    return Text(formatNetworkSpeed(speed), style: widget.style);
  }
}

class ClockText extends StatefulWidget {
  const ClockText({super.key, this.style, this.active = true});
  final TextStyle? style;
  final bool active;

  @override
  State<ClockText> createState() => _ClockTextState();
}

class _ClockTextState extends State<ClockText> {
  Timer? _timer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(ClockText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _sync();
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _sync() {
    _stop();
    if (!widget.active) return;
    _now = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      final now = DateTime.now();
      if (now.minute != _now.minute || now.hour != _now.hour) {
        setState(() => _now = now);
      }
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  Widget build(BuildContext context) {
    String two(int value) => value.toString().padLeft(2, '0');
    return Text('${two(_now.hour)}:${two(_now.minute)}', style: widget.style);
  }
}
