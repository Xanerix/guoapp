import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/app_theme.dart';
import 'focus_ring.dart';

class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final dark = colors.brightness == Brightness.dark;
    final localTheme = desktop
        ? context.dependOnInheritedWidgetOfExactType<CardTheme>()?.data
        : null;
    final cardColor = !desktop
        ? colors.surfaceContainer
        : !dark
        ? Colors.white
        : colors.surface == Colors.black
        ? const Color(0xFF18181B)
        : Color.lerp(colors.surface, colors.surfaceContainer, .72)!;
    final side = desktop
        ? BorderSide(
            color: (dark ? Colors.white : Colors.black).withValues(alpha: .075),
          )
        : BorderSide.none;
    return Material(
      color: localTheme?.color ?? cardColor,
      shape:
          localTheme?.shape ??
          smoothShape(desktop ? AppRadius.control : AppRadius.card, side: side),
      clipBehavior: Clip.antiAlias,
      child: ListTileTheme.merge(
        titleTextStyle: Theme.of(context).textTheme.titleSmall,
        child: Column(children: children),
      ),
    );
  }
}

class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.titleColor,
    this.subtitle,
    this.icon,
    this.value,
    this.trailing,
    this.onTap,
    this.enabled = true,
  });
  final String title;
  final Color? titleColor;
  final String? subtitle;
  final IconData? icon;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return TileFocus(
        builder: (focusNode) => InkWell(
          focusNode: focusNode,
          onTap: enabled ? onTap : null,
          splashFactory: NoSplash.splashFactory,
          overlayColor: AppTheme.overlay(colors.onSurface),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              child: Row(
                spacing: 14,
                children: [
                  if (icon != null)
                    Container(
                      width: 34,
                      height: 34,
                      decoration: ShapeDecoration(
                        color: colors.surfaceContainerHighest,
                        shape: smoothShape(9),
                      ),
                      child: Icon(
                        icon,
                        size: 18,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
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
                            color: !enabled
                                ? colors.onSurfaceVariant
                                : titleColor,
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
                  if (trailing case final trailing?)
                    trailing
                  else if (value != null || onTap != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        if (value case final value?)
                          Text(
                            value,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: 13.5,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        if (onTap != null)
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: colors.onSurfaceVariant,
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        minTileHeight: subtitle == null ? 60 : 72,
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
        horizontalTitleGap: 14,
        leading: icon == null
            ? null
            : Container(
                width: 40,
                height: 40,
                decoration: ShapeDecoration(
                  color: colors.surfaceContainerHighest,
                  shape: smoothShape(AppRadius.control),
                ),
                child: Icon(icon, size: 21, color: colors.onSurfaceVariant),
              ),
        titleTextStyle:
            ListTileTheme.of(context).titleTextStyle ??
            theme.textTheme.titleSmall,
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        trailing:
            trailing ??
            (value == null && onTap == null
                ? null
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      if (value case final value?)
                        Text(
                          value,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      if (onTap != null)
                        Icon(
                          Icons.chevron_right_rounded,
                          color: colors.onSurfaceVariant,
                        ),
                    ],
                  )),
        onTap: onTap,
        enabled: enabled,
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.action,
    this.onAction,
    this.padding = const EdgeInsets.fromLTRB(20, 12, 8, 0),
  });
  final String title;
  final String? action;
  final VoidCallback? onAction;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: SizedBox(
      height: 40,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(title, style: Theme.of(context).textTheme.titleLarge),
            ),
          ),
          if (action != null)
            FocusRing(
              radius: 999,
              child: TextButton(onPressed: onAction, child: Text(action!)),
            ),
        ],
      ),
    ),
  );
}
