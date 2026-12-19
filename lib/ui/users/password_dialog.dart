import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/motion/motion_widgets.dart';

Future<bool> showPasswordDialog(
  BuildContext context, {
  required String title,
  String? helper,
  required Future<void> Function(String pin) onSubmit,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) =>
          _PasswordDialog(title: title, helper: helper, onSubmit: onSubmit),
    ) ??
    false;

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({
    required this.title,
    required this.helper,
    required this.onSubmit,
  });
  final String title;
  final String? helper;
  final Future<void> Function(String pin) onSubmit;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog>
    with SingleTickerProviderStateMixin {
  late final _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 350),
  );
  final _pin = TextEditingController();
  var _busy = false;
  String? _error;

  @override
  void dispose() {
    _shake.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(_pin.text);
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = failure is StateError ? failure.message : '$failure';
        });
        if (!Motion.reduced(context)) _shake.forward(from: 0);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return _buildDesktop(context);
    }
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 352,
        child: _shakeWrapper(
          FormTextField(
            controller: _pin,
            autofocus: true,
            obscure: true,
            enabled: !_busy,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: tr('密码'),
              helperText: widget.helper,
              errorText: _error,
            ),
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            onPressed: _busy ? null : _submit,
            child: FadeSwitcher(
              duration: Motion.short,
              child: Text(_busy ? tr('正在验证…') : tr('登录'), key: ValueKey(_busy)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _shakeWrapper(Widget child) => AnimatedBuilder(
    animation: _shake,
    builder: (context, child) => Transform.translate(
      offset: Offset(
        math.sin(_shake.value * math.pi * 4) * 8 * (1 - _shake.value),
        0,
      ),
      child: child,
    ),
    child: child,
  );

  Widget _buildDesktop(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    const border = SmoothInputBorder(radius: 9, borderSide: BorderSide.none);
    Widget button(
      Widget child, {
      required VoidCallback? onPressed,
      required bool primary,
    }) => FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        minimumSize: const Size(84, 34),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: smoothShape(9),
        backgroundColor: primary
            ? colors.primary
            : colors.onSurface.withValues(alpha: .08),
        foregroundColor: primary ? colors.onPrimary : colors.onSurface,
        overlayColor: primary ? colors.onPrimary : colors.onSurface,
        splashFactory: NoSplash.splashFactory,
      ),
      child: child,
    );

    return AlertDialog(
      constraints: const BoxConstraints.tightFor(width: 384),
      shape: smoothShape(18, side: BorderSide(color: colors.outlineVariant)),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
      titleTextStyle: theme.textTheme.titleMedium?.copyWith(fontSize: 17),
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      content: _shakeWrapper(
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            if (widget.helper case final helper?)
              Text(
                helper,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            FormTextField(
              controller: _pin,
              autofocus: true,
              obscure: true,
              enabled: !_busy,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                hintText: tr('密码'),
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: colors.onSurfaceVariant,
                ),
                isDense: true,
                filled: true,
                fillColor: colors.onSurface.withValues(alpha: dark ? .09 : .07),
                hoverColor: colors.onSurface.withValues(alpha: .04),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                enabledBorder: border,
                disabledBorder: border,
                focusedBorder: border.copyWith(
                  borderSide: BorderSide(
                    color: colors.primary.withValues(alpha: .7),
                  ),
                ),
                errorBorder: border.copyWith(
                  borderSide: BorderSide(
                    color: colors.error.withValues(alpha: .8),
                  ),
                ),
                focusedErrorBorder: border.copyWith(
                  borderSide: BorderSide(
                    color: colors.error.withValues(alpha: .8),
                  ),
                ),
                errorText: _error,
              ),
            ),
          ],
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      actionsOverflowButtonSpacing: 8,
      actions: [
        button(
          Text(tr('取消')),
          onPressed: () => Navigator.pop(context, false),
          primary: false,
        ),
        button(
          FadeSwitcher(
            duration: Motion.short,
            child: Text(_busy ? tr('正在验证…') : tr('登录'), key: ValueKey(_busy)),
          ),
          onPressed: _busy ? null : _submit,
          primary: true,
        ),
      ],
    );
  }
}
