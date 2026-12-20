import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../page_animation.dart';
import '../app_scope.dart';
import '../shell/page_transition.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';

Future<T?> showDesktopDialog<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    barrierDismissible: barrierDismissible,
    barrierLabel: barrierDismissible
        ? MaterialLocalizations.of(context).modalBarrierDismissLabel
        : null,
    barrierColor: Colors.black.withValues(alpha: dark ? .48 : .26),
    transitionDuration: const Duration(milliseconds: 210),
    pageBuilder: (context, _, _) => builder(context),
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return AnimatedBuilder(
        animation: curved,
        child: child,
        builder: (context, child) {
          final t = curved.value;
          return FadeTransition(
            opacity: curved,
            child: Transform.translate(
              offset: Offset(0, 8 * (1 - t)),
              child: Transform.scale(scale: 0.965 + 0.035 * t, child: child),
            ),
          );
        },
      );
    },
  );
}

enum DesktopDialogButtonTone { primary, secondary, danger }

class DesktopDialogButton extends StatelessWidget {
  const DesktopDialogButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.tone = DesktopDialogButtonTone.secondary,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final DesktopDialogButtonTone tone;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final (bg, fg) = switch (tone) {
      DesktopDialogButtonTone.primary => (colors.primary, colors.onPrimary),
      DesktopDialogButtonTone.danger => (colors.error, colors.onError),
      DesktopDialogButtonTone.secondary => (
        (dark ? Colors.white : Colors.black).withValues(
          alpha: dark ? .08 : .06,
        ),
        colors.onSurface,
      ),
    };
    return FilledButton(
      autofocus: autofocus,
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        minimumSize: const Size(76, 34),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: smoothShape(9),
        backgroundColor: bg,
        foregroundColor: fg,
        overlayColor: fg,
        splashFactory: NoSplash.splashFactory,
      ),
      child: Text(label),
    );
  }
}

class DesktopSettingsDialogFrame extends StatelessWidget {
  const DesktopSettingsDialogFrame({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.leadingAction,
    this.maxWidth = 440,
    this.canClose = true,
  });

  final String title;
  final Widget content;
  final List<Widget> actions;
  final Widget? leadingAction;
  final double maxWidth;
  final bool canClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return Dialog(
      backgroundColor: desktopSettingsRightSurface(colors),
      elevation: 20,
      shadowColor: Colors.black.withValues(alpha: dark ? .60 : .20),
      surfaceTintColor: Colors.transparent,
      shape: smoothShape(
        16,
        side: BorderSide(
          color: (dark ? Colors.white : Colors.black).withValues(
            alpha: dark ? .10 : .08,
          ),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (canClose)
                    Tooltip(
                      message: tr('关闭'),
                      child: DesktopToolbarButton(
                        onPressed: () => Navigator.maybePop(context),
                        horizontalPadding: 0,
                        color: colors.onSurfaceVariant,
                        child: const Icon(Icons.close_rounded, size: 18),
                      ),
                    ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 2, 20, 18),
                child: content,
              ),
            ),
            if (actions.isNotEmpty || leadingAction != null) ...[
              Divider(
                height: 1,
                thickness: 1,
                color: desktopSettingsDividerColor(colors),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 20, 14),
                child: Row(
                  spacing: 8,
                  children: [?leadingAction, const Spacer(), ...actions],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class DesktopKeyCap extends StatelessWidget {
  const DesktopKeyCap({super.key, required this.label, this.active = false});

  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: ShapeDecoration(
        color: active
            ? colors.primary.withValues(alpha: dark ? .18 : .12)
            : (dark ? Colors.white : Colors.black).withValues(
                alpha: dark ? .06 : .04,
              ),
        shape: smoothShape(
          7,
          side: BorderSide(
            color: active
                ? colors.primary.withValues(alpha: .45)
                : desktopSettingsBorderColor(colors),
          ),
        ),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: active ? colors.primary : colors.onSurface,
        ),
      ),
    );
  }
}

Color desktopSettingsLeftSurface(ColorScheme colors) {
  if (colors.brightness != Brightness.dark) return const Color(0xFFF3F4F7);
  if (colors.surface == Colors.black) return const Color(0xFF161618);
  return Color.lerp(colors.surface, colors.surfaceContainer, .55)!;
}

Color desktopSettingsRightSurface(ColorScheme colors) {
  if (colors.brightness != Brightness.dark) return const Color(0xFFF9FAFC);
  if (colors.surface == Colors.black) return const Color(0xFF101012);
  return Color.lerp(colors.surface, colors.surfaceContainer, .35)!;
}

Color desktopSettingsCardColor(ColorScheme colors) {
  if (colors.brightness != Brightness.dark) return Colors.white;
  if (colors.surface == Colors.black) return const Color(0xFF18181B);
  return Color.lerp(colors.surface, colors.surfaceContainer, .72)!;
}

Color desktopSettingsBorderColor(ColorScheme colors) =>
    colors.brightness == Brightness.dark
    ? Colors.white.withValues(alpha: .075)
    : Colors.black.withValues(alpha: .075);

Color desktopSettingsDividerColor(ColorScheme colors) =>
    colors.brightness == Brightness.dark
    ? Colors.white.withValues(alpha: .06)
    : Colors.black.withValues(alpha: .06);

class SettingsGroupHeader extends StatelessWidget {
  const SettingsGroupHeader(this.title, {super.key, this.first = false});

  final String title;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(2, first ? 2 : 10, 36, 2),
      child: Row(
        spacing: 8,
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: ShapeDecoration(
              color: colors.primary,
              shape: smoothShape(2),
            ),
          ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

bool settingsSplit(BuildContext context) =>
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone => false,
      FormFactor.television => true,
      FormFactor.pad || FormFactor.window => AppScope.roomyOf(context),
    };

Future<void> saveSetting(
  BuildContext context,
  Future<void> Function() change,
) => change().catchError((Object failure) {
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$failure')));
  }
});

Future<T?> showOptionDialog<T>(
  BuildContext context, {
  required String title,
  required Map<T, String> options,
  required T? selected,
}) {
  if (AppScope.formFactorOf(context) == FormFactor.window) {
    return showDesktopDialog<T>(
      context,
      builder: (context) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final dark = colors.brightness == Brightness.dark;
        return DesktopSettingsDialogFrame(
          title: title,
          maxWidth: 360,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 2,
            children: [
              for (final option in options.entries)
                TileFocus(
                  builder: (focusNode) => Material(
                    color: option.key == selected
                        ? (dark ? Colors.white : Colors.black).withValues(
                            alpha: dark ? .09 : .06,
                          )
                        : Colors.transparent,
                    shape: smoothShape(9),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      focusNode: focusNode,
                      autofocus: option.key == selected,
                      splashFactory: NoSplash.splashFactory,
                      overlayColor: AppTheme.overlay(colors.onSurface),
                      onTap: () => Navigator.pop(context, option.key),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                option.value,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontSize: 14,
                                  fontWeight: option.key == selected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: option.key == selected
                                      ? colors.primary
                                      : colors.onSurface,
                                ),
                              ),
                            ),
                            if (option.key == selected)
                              Icon(
                                Icons.check_rounded,
                                size: 17,
                                color: colors.primary,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
  return showDialog<T>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(title),
      children: [
        for (final option in options.entries)
          TileFocus(
            builder: (focusNode) => ListTile(
              focusNode: focusNode,
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              autofocus: option.key == selected,
              selected: option.key == selected,
              title: Text(option.value),
              trailing: option.key == selected
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(context, option.key),
            ),
          ),
      ],
    ),
  );
}

class DesktopStaggerScope extends StatefulWidget {
  const DesktopStaggerScope({super.key, required this.child});

  final Widget child;

  static Animation<double>? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_DesktopStaggerInherited>()
      ?.animation;

  @override
  State<DesktopStaggerScope> createState() => _DesktopStaggerScopeState();
}

class _DesktopStaggerScopeState extends State<DesktopStaggerScope>
    with SingleTickerProviderStateMixin {
  static const totalMs = 640;
  static const itemMs = 250;
  static const stepMs = 34;
  static const maxSlot = 11;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: totalMs),
  );
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (PageAnimationScope.of(context) == PageAnimation.none) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _DesktopStaggerInherited(animation: _controller, child: widget.child);
}

class _DesktopStaggerInherited extends InheritedWidget {
  const _DesktopStaggerInherited({
    required this.animation,
    required super.child,
  });

  final Animation<double> animation;

  @override
  bool updateShouldNotify(_DesktopStaggerInherited oldWidget) =>
      oldWidget.animation != animation;
}

class DesktopStaggerOffset extends InheritedWidget {
  const DesktopStaggerOffset({
    super.key,
    required this.offset,
    required super.child,
  });

  final int offset;

  static int of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DesktopStaggerOffset>()
          ?.offset ??
      0;

  @override
  bool updateShouldNotify(DesktopStaggerOffset oldWidget) =>
      oldWidget.offset != offset;
}

class DesktopStaggerItem extends StatelessWidget {
  const DesktopStaggerItem({
    super.key,
    required this.slot,
    required this.child,
    this.offsetY = 14,
  });

  final int slot;
  final Widget child;
  final double offsetY;

  @override
  Widget build(BuildContext context) {
    final animation = DesktopStaggerScope.maybeOf(context);
    if (animation == null || animation.isCompleted) return child;
    final clampedSlot = slot.clamp(0, _DesktopStaggerScopeState.maxSlot);
    final start =
        (clampedSlot * _DesktopStaggerScopeState.stepMs) /
        _DesktopStaggerScopeState.totalMs;
    final end =
        ((clampedSlot * _DesktopStaggerScopeState.stepMs +
                    _DesktopStaggerScopeState.itemMs) /
                _DesktopStaggerScopeState.totalMs)
            .clamp(0.0, 1.0);
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final raw = end <= start
            ? 1.0
            : ((animation.value - start) / (end - start)).clamp(0.0, 1.0);
        final t = Curves.easeOutCubic.transform(raw);
        if (t >= 1) return child!;
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, offsetY * (1 - t)),
            child: child,
          ),
        );
      },
    );
  }
}

class DesktopStaggeredColumn extends StatelessWidget {
  const DesktopStaggeredColumn({
    super.key,
    required this.children,
    this.spacing = 10,
  });

  final List<Widget> children;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final base = DesktopStaggerOffset.of(context);
    var slot = base;
    final wrapped = <Widget>[];
    for (final child in children) {
      if (child is SettingsCard) {
        wrapped.add(DesktopStaggerOffset(offset: slot, child: child));
        slot += math.max(1, child.children.length);
      } else if (child is SettingsGroupHeader) {
        wrapped.add(DesktopStaggerItem(slot: slot, offsetY: 10, child: child));
        slot += 1;
      } else if (child is Align || child is Padding || child is Text) {
        wrapped.add(DesktopStaggerItem(slot: slot, offsetY: 12, child: child));
        slot += 1;
      } else {
        wrapped.add(DesktopStaggerOffset(offset: slot, child: child));
        slot += 2;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: spacing,
      children: wrapped,
    );
  }
}

class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final colors = Theme.of(context).colorScheme;
    if (desktop && DesktopStaggerScope.maybeOf(context) != null) {
      final base = DesktopStaggerOffset.of(context);
      return DesktopStaggerItem(
        slot: base,
        offsetY: 12,
        child: GroupCard(
          children: [
            for (final (index, child) in children.indexed)
              DesktopStaggerItem(
                slot: base + index,
                offsetY: index == 0 ? 0 : 10,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (index > 0)
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: desktopSettingsDividerColor(colors),
                      ),
                    child,
                  ],
                ),
              ),
          ],
        ),
      );
    }
    return GroupCard(
      children: [
        for (final (index, child) in children.indexed) ...[
          if (index > 0)
            desktop
                ? Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: desktopSettingsDividerColor(colors),
                  )
                : const Divider(indent: 16, endIndent: 16),
          child,
        ],
      ],
    );
  }
}

class SwitchTile extends StatelessWidget {
  const SwitchTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final enabled = onChanged != null;
      return TileFocus(
        builder: (focusNode) => InkWell(
          focusNode: focusNode,
          onTap: enabled ? () => onChanged!(!value) : null,
          splashFactory: NoSplash.splashFactory,
          overlayColor: AppTheme.overlay(colors.onSurface),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              child: Row(
                spacing: 16,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            color: enabled ? null : colors.onSurfaceVariant,
                          ),
                        ),
                        if (subtitle case final subtitle?)
                          Text(
                            subtitle,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 12.5,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Semantics(
                    label: title,
                    child: Transform.scale(
                      scale: .84,
                      alignment: AlignmentDirectional.centerEnd,
                      child: CupertinoSwitch(
                        value: value,
                        activeTrackColor: colors.primary,
                        onChanged: onChanged,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return TileFocus(
      builder: (focusNode) => ListTileTheme.merge(
        minTileHeight: 72,
        child: SwitchListTile(
          focusNode: focusNode,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle!),
          value: value,
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class ValueTile<T> extends StatefulWidget {
  const ValueTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? subtitle;
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T>? onChanged;

  @override
  State<ValueTile<T>> createState() => _ValueTileState<T>();
}

class _ValueTileState<T> extends State<ValueTile<T>> {
  final _anchor = GlobalKey();
  bool _open = false;

  Future<void> _choose(BuildContext context) async {
    if (_open) return;
    final selection = AppScope.formFactorOf(context) == FormFactor.window
        ? await _chooseDropdown(context)
        : await showOptionDialog<T>(
            context,
            title: widget.title,
            options: widget.options,
            selected: widget.value,
          );
    if (selection != null && selection != widget.value) {
      widget.onChanged?.call(selection);
    }
  }

  Future<T?> _chooseDropdown(BuildContext context) async {
    final box = _anchor.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context, rootOverlay: true).context.findRenderObject()
            as RenderBox?;
    if (box == null || overlay == null) {
      return showOptionDialog<T>(
        context,
        title: widget.title,
        options: widget.options,
        selected: widget.value,
      );
    }
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final anchorRect = topLeft & box.size;
    setState(() => _open = true);
    try {
      return await Navigator.of(context, rootNavigator: true).push<T>(
        _DesktopDropdownRoute<T>(
          anchorRect: anchorRect,
          options: widget.options,
          selected: widget.value,
        ),
      );
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final dark = colors.brightness == Brightness.dark;
      final label = widget.options[widget.value];
      final borderColor = _open
          ? (dark ? Colors.white : Colors.black).withValues(
              alpha: dark ? .42 : .30,
            )
          : desktopSettingsBorderColor(colors);
      return SettingsTile(
        title: widget.title,
        subtitle: widget.subtitle,
        enabled: enabled,
        onTap: enabled ? () => _choose(context) : null,
        trailing: AnimatedContainer(
          key: _anchor,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(minWidth: 184, maxWidth: 220),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: ShapeDecoration(
            color: dark
                ? Colors.white.withValues(alpha: _open ? .06 : .035)
                : Colors.black.withValues(alpha: _open ? .04 : .025),
            shape: smoothShape(
              9,
              side: BorderSide(color: borderColor, width: _open ? 1.15 : 1),
            ),
            shadows: _open
                ? [
                    BoxShadow(
                      color: (dark ? Colors.white : colors.primary).withValues(
                        alpha: dark ? .10 : .14,
                      ),
                      blurRadius: 0,
                      spreadRadius: 2,
                    ),
                  ]
                : const [],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            spacing: 8,
            children: [
              Flexible(
                child: Text(
                  label ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 13,
                    color: enabled ? colors.onSurface : colors.onSurfaceVariant,
                  ),
                ),
              ),
              AnimatedRotation(
                turns: _open ? .5 : 0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return SettingsTile(
      title: widget.title,
      subtitle: widget.subtitle,
      value: widget.options[widget.value],
      enabled: enabled,
      onTap: enabled ? () => _choose(context) : null,
    );
  }
}

class _DesktopDropdownRoute<T> extends PopupRoute<T> {
  _DesktopDropdownRoute({
    required this.anchorRect,
    required this.options,
    required this.selected,
  });

  final Rect anchorRect;
  final Map<T, String> options;
  final T? selected;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 180);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 130);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const gap = 5.0;
          const padding = 5.0;
          const itemHeight = 36.0;
          const maxHeight = 280.0;
          final width = anchorRect.width;
          final desiredHeight = math.min(
            maxHeight,
            options.length * itemHeight + padding * 2,
          );
          final spaceBelow =
              constraints.maxHeight - anchorRect.bottom - gap - 12;
          final spaceAbove = anchorRect.top - gap - 12;
          final openDown =
              spaceBelow >= desiredHeight || spaceBelow >= spaceAbove;
          final left = anchorRect.left
              .clamp(12.0, math.max(12.0, constraints.maxWidth - width - 12.0))
              .toDouble();
          final availableHeight = math.max(
            itemHeight + padding * 2,
            math.min(desiredHeight, openDown ? spaceBelow : spaceAbove),
          );

          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );

          final menu = _DesktopDropdownPanel<T>(
            width: width,
            maxHeight: availableHeight,
            options: options,
            selected: selected,
          );

          return Stack(
            children: [
              Positioned(
                left: left,
                top: openDown ? anchorRect.bottom + gap : null,
                bottom: openDown
                    ? null
                    : constraints.maxHeight - anchorRect.top + gap,
                child: AnimatedBuilder(
                  animation: curved,
                  child: menu,
                  builder: (context, child) {
                    final t = curved.value;
                    final dy = (openDown ? -6.0 : 6.0) * (1 - t);
                    return Opacity(
                      opacity: t.clamp(0.0, 1.0),
                      child: Transform.translate(
                        offset: Offset(0, dy),
                        child: Transform.scale(
                          scaleY: 0.94 + 0.06 * t,
                          alignment: openDown
                              ? Alignment.topCenter
                              : Alignment.bottomCenter,
                          child: child,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _DesktopDropdownPanel<T> extends StatelessWidget {
  const _DesktopDropdownPanel({
    required this.width,
    required this.maxHeight,
    required this.options,
    required this.selected,
  });

  final double width;
  final double maxHeight;
  final Map<T, String> options;
  final T? selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final shape = smoothShape(
      10,
      side: BorderSide(
        color: (dark ? Colors.white : Colors.black).withValues(
          alpha: dark ? .12 : .09,
        ),
      ),
    );
    final fill = dark ? const Color(0xD92B2C31) : const Color(0xEBFFFFFF);

    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: smoothShape(10),
        shadows: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? .45 : .14),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipPath(
        clipper: ShapeBorderClipper(shape: shape),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            width: width,
            constraints: BoxConstraints(maxHeight: maxHeight),
            decoration: ShapeDecoration(color: fill, shape: shape),
            child: Material(
              type: MaterialType.transparency,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final option in options.entries)
                      _DesktopDropdownItem<T>(
                        label: option.value,
                        selected: option.key == selected,
                        onTap: () => Navigator.pop(context, option.key),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopDropdownItem<T> extends StatelessWidget {
  const _DesktopDropdownItem({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final itemShape = smoothShape(7);
    final selectedFill = (dark ? Colors.white : Colors.black).withValues(
      alpha: dark ? .10 : .06,
    );

    return Material(
      color: selected ? selectedFill : Colors.transparent,
      shape: itemShape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        customBorder: itemShape,
        splashFactory: NoSplash.splashFactory,
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return (dark ? Colors.white : Colors.black).withValues(
              alpha: dark ? .12 : .08,
            );
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return (dark ? Colors.white : Colors.black).withValues(
              alpha: dark ? .07 : .045,
            );
          }
          return Colors.transparent;
        }),
        child: SizedBox(
          height: 36,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                      color: colors.onSurface,
                    ),
                  ),
                ),
                if (selected)
                  Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: colors.onSurface.withValues(alpha: .85),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsGroupItem extends StatelessWidget {
  const SettingsGroupItem({
    super.key,
    required this.label,
    this.icon,
    required this.selected,
    required this.focusNode,
    required this.autofocus,
    required this.onTap,
    required this.onFocus,
  });
  final String label;
  final IconData? icon;
  final bool selected;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    if (!television) {
      final colors = theme.colorScheme;
      return Semantics(
        selected: selected,
        child: FocusRing(
          radius: 12,
          child: Material(
            color: selected
                ? colors.accentOn(colors.surface)
                : Colors.transparent,
            shape: smoothShape(AppRadius.item),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              focusNode: focusNode,
              autofocus: autofocus,
              onTap: onTap,
              onFocusChange: (focused) {
                if (focused) onFocus?.call();
              },
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    const SizedBox(width: 14),
                    Icon(
                      icon,
                      size: 20,
                      color: selected
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: selected ? colors.primary : colors.onSurface,
                          fontWeight: selected
                              ? FontWeight.bold
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final item = FocusPill(
      focusNode: focusNode,
      selected: selected,
      textStyle: theme.textTheme.titleSmall?.copyWith(
        fontSize: 15,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: theme.colorScheme.onSurface,
      ),
      child: InkWell(
        focusNode: focusNode,
        autofocus: autofocus,
        focusColor: television ? Colors.transparent : null,
        onTap: onTap,
        onFocusChange: (focused) {
          if (focused) onFocus?.call();
        },
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          alignment: Alignment.centerLeft,
          child: Text(label),
        ),
      ),
    );
    return Semantics(selected: selected, child: item);
  }
}
