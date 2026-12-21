import 'package:flutter/material.dart';

import '../../app_language.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

class StatusView extends StatelessWidget {
  const StatusView({
    super.key,
    required this.title,
    this.titleWidget,
    this.message,
    this.icon = Icons.movie_filter_outlined,
    this.action,
    this.onAction,
    this.autofocus = false,
  }) : loading = false;

  StatusView.loading({super.key, String? title})
    : title = title ?? tr('正在加载'),
      titleWidget = null,
      message = null,
      icon = null,
      action = null,
      onAction = null,
      autofocus = false,
      loading = true;

  final String title;
  final Widget? titleWidget;
  final String? message;
  final IconData? icon;
  final String? action;
  final VoidCallback? onAction;
  final bool autofocus;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.titleLarge?.copyWith(
      fontSize: 19,
      fontWeight: FontWeight.w700,
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FadeSwitcher(
              scale: true,
              child: loading
                  ? const CircularProgressIndicator(key: ValueKey(true))
                  : Container(
                      key: const ValueKey(false),
                      width: 80,
                      height: 80,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(26),
                      ),
                      child: Icon(
                        icon,
                        size: 38,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
            ),
            const SizedBox(height: 20),
            if (titleWidget case final widget?)
              DefaultTextStyle.merge(
                textAlign: TextAlign.center,
                style: titleStyle,
                child: widget,
              )
            else
              Text(title, textAlign: TextAlign.center, style: titleStyle),
            if (message case final message?) ...[
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (action case final action?) ...[
              const SizedBox(height: 24),
              FocusRing(
                radius: 999,
                child: FilledButton(
                  autofocus: autofocus,
                  onPressed: onAction,
                  child: Text(action),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
