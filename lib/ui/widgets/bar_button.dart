import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/app_theme.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

enum BarAppearance { standard, plain, accent }

class BarButton extends StatelessWidget {
  const BarButton({
    super.key,
    required this.icon,
    this.spinning,
    this.appearance = BarAppearance.standard,
    required this.tooltip,
    required this.onPressed,
  });
  final IconData icon;
  final bool? spinning;
  final BarAppearance appearance;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final standard = appearance == BarAppearance.standard;
    final accent = appearance == BarAppearance.accent;
    final size = television
        ? 20.0
        : standard
        ? 22.0
        : 23.0;
    return FocusRing(
      radius: standard ? AppRadius.control : 999,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: spinning == null
            ? Icon(icon, size: size)
            : SpinningIcon(icon: icon, spinning: spinning!, size: size),
        style: IconButton.styleFrom(
          fixedSize: television ? const Size.square(40) : null,
          minimumSize: television ? const Size.square(40) : null,
          shape: standard ? null : const CircleBorder(),
          backgroundColor: switch (appearance) {
            BarAppearance.standard =>
              television
                  ? colors.surfaceContainerHigh
                  : colors.surfaceContainer,
            BarAppearance.plain => Colors.transparent,
            BarAppearance.accent => colors.secondaryContainer,
          },
          foregroundColor: accent
              ? colors.primary
              : television || !standard
              ? colors.onSurface
              : colors.onSurfaceVariant,
        ),
      ),
    );
  }
}
