import 'dart:io';

import 'package:flutter/widgets.dart';

class FrameRefresh extends StatelessWidget {
  const FrameRefresh({super.key, required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return child;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (enabled)
          const Positioned(
            right: 0,
            bottom: 0,
            width: 2,
            height: 2,
            child: IgnorePointer(child: _RefreshIndicator()),
          ),
      ],
    );
  }
}

class _RefreshIndicator extends StatefulWidget {
  const _RefreshIndicator();

  @override
  State<_RefreshIndicator> createState() => _RefreshIndicatorState();
}

class _RefreshIndicatorState extends State<_RefreshIndicator>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _opacity = AnimationController(vsync: this);

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _sync(binding.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _sync(state);

  void _sync(AppLifecycleState? state) {
    if (state == AppLifecycleState.resumed) {
      _opacity.repeat(max: .02, period: const Duration(milliseconds: 80));
    } else {
      _opacity.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _opacity,
    child: const ColoredBox(color: Color(0xFF000000)),
  );
}
