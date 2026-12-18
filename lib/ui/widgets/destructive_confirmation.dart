import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import 'focus_ring.dart';

Future<bool?> showDestructiveConfirmation(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) {
  final colors = Theme.of(context).colorScheme;
  final desktop = AppScope.formFactorOf(context) == FormFactor.window;
  return showDialog<bool>(
    context: context,
    builder: (context) => desktop
        ? _desktopConfirmation(
            context,
            title: title,
            message: message,
            action: action,
          )
        : AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              FocusRing(
                radius: 20,
                child: TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(tr('取消')),
                ),
              ),
              FocusRing(
                radius: 20,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  ),
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(action),
                ),
              ),
            ],
          ),
  );
}

Widget _desktopConfirmation(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  Widget button(String label, {required bool confirm}) => FilledButton(
    autofocus: !confirm,
    onPressed: () => Navigator.pop(context, confirm),
    style: FilledButton.styleFrom(
      minimumSize: const Size(84, 34),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: smoothShape(9),
      backgroundColor: confirm
          ? colors.error
          : colors.onSurface.withValues(alpha: .08),
      foregroundColor: confirm ? colors.onError : colors.onSurface,
      overlayColor: confirm ? colors.onError : colors.onSurface,
      splashFactory: NoSplash.splashFactory,
    ),
    child: Text(label),
  );

  return AlertDialog(
    constraints: const BoxConstraints.tightFor(width: 384),
    shape: smoothShape(18, side: BorderSide(color: colors.outlineVariant)),
    scrollable: true,
    titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
    titleTextStyle: theme.textTheme.titleMedium?.copyWith(fontSize: 17),
    title: Text(title),
    contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
    contentTextStyle: theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    ),
    content: Text(message),
    actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
    actionsOverflowButtonSpacing: 8,
    actions: [button(tr('取消'), confirm: false), button(action, confirm: true)],
  );
}
