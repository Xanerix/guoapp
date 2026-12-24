import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/destructive_confirmation.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';

Future<void> showUserEditorDialog(
  BuildContext context,
  LocalStore store, {
  LocalProfile? profile,
}) => showDialog<void>(
  context: context,
  builder: (_) => UserEditor(store: store, profile: profile, dialog: true),
);

class UserEditor extends StatefulWidget {
  const UserEditor({
    super.key,
    required this.store,
    this.profile,
    this.dialog = false,
  });
  final LocalStore store;
  final LocalProfile? profile;
  final bool dialog;

  @override
  State<UserEditor> createState() => _UserEditorState();
}

class _UserEditorState extends State<UserEditor> {
  late final _name = TextEditingController(text: widget.profile?.name ?? '');
  final _pin = TextEditingController();
  final _confirm = TextEditingController();
  final _saveFocus = FocusNode();
  late final _sources = {
    ...?widget.profile?.sources,
    if (widget.profile == null)
      for (final site in SourceSite.values) site.id,
  };
  late var _download = widget.profile?.download ?? true;
  late var _browse = widget.profile?.browse ?? true;
  var _clearPin = false;
  var _busy = false;
  String? _error;

  LocalProfile? get _profile => widget.profile;
  bool get _admin => _profile?.admin ?? false;

  @override
  void dispose() {
    _name.dispose();
    _pin.dispose();
    _confirm.dispose();
    _saveFocus.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() task) async {
    final restoreSaveFocus = _saveFocus.hasPrimaryFocus;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await task();
      if (mounted) await Navigator.maybePop(context);
    } catch (failure) {
      if (mounted) {
        setState(
          () => _error = failure is StateError ? failure.message : '$failure',
        );
        if (restoreSaveFocus) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _busy || _saveFocus.context == null) return;
            if (_saveFocus.enclosingScope?.hasPrimaryFocus == true) {
              _saveFocus.requestFocus();
            }
          });
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _save() => _run(() async {
    if (!_clearPin && _pin.text != _confirm.text) {
      throw StateError(tr('两次输入的密码不一致'));
    }
    await widget.store.saveProfile(
      id: _profile?.id,
      name: _name.text,
      sources: _sources.toList(),
      download: _download,
      browse: _browse,
      pin: _clearPin
          ? ''
          : _pin.text.isEmpty
          ? null
          : _pin.text,
    );
  });

  Future<void> _delete() async {
    final profile = _profile!;
    final confirmed = await showDestructiveConfirmation(
      context,
      title: tr('删除 {0}？', [profile.name]),
      message: tr('会同时删除该用户的追剧和观看记录，下载文件保留。'),
      action: tr('删除'),
    );
    if (confirmed == true && mounted) {
      await _run(() => widget.store.deleteProfile(profile.id));
    }
  }

  String get _title => _profile == null
      ? tr('添加用户')
      : _admin
      ? tr('编辑管理员')
      : tr('编辑用户');

  (String, String) get _pinText {
    final profile = _profile;
    if (profile == null) return (tr('设置密码（可选）'), tr('不设密码时切换到该用户无需验证'));
    if (profile.protected) return (tr('新密码'), tr('留空保留原密码'));
    return (tr('设置密码（可选）'), tr('不设密码时切换到该用户无需验证'));
  }

  Widget _pinGroup(BuildContext context, Widget fields, String hint) {
    final theme = Theme.of(context);
    return AnimatedOpacity(
      duration: Motion.of(context, Motion.short),
      curve: Motion.standard,
      opacity: _clearPin ? .55 : 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: widget.dialog ? 6 : 8,
        children: [
          fields,
          Text(
            hint,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: widget.dialog ? 12.5 : 13,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sourceCount(BuildContext context) {
    final theme = Theme.of(context);
    final count = SourceSite.values
        .where((s) => _sources.contains(s.id))
        .length;
    return SlotText(
      template: tr('已选 {0} 个'),
      value: '$count',
      order: count,
      duration: Motion.short,
      style: theme.textTheme.bodySmall?.copyWith(
        fontSize: widget.dialog ? 12.5 : 13,
        color: theme.colorScheme.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  Widget _errorMessage(BuildContext context) {
    final theme = Theme.of(context);
    final error = _error;
    return CollapsibleBar(
      visible: error != null,
      child: Padding(
        padding: widget.dialog
            ? const EdgeInsets.only(top: 14)
            : const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: FadeSwitcher(
            alignment: AlignmentDirectional.centerStart,
            child: error == null
                ? const SizedBox.shrink()
                : Semantics(
                    key: ValueKey(error),
                    liveRegion: true,
                    child: Text(
                      error,
                      style: widget.dialog
                          ? theme.textTheme.bodySmall?.copyWith(
                              fontSize: 13,
                              color: theme.colorScheme.error,
                            )
                          : theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _saveLabel() => Stack(
    alignment: Alignment.center,
    children: [
      Opacity(opacity: 0, child: Text(tr('正在保存…'))),
      FadeSwitcher(
        duration: Motion.short,
        child: Text(_busy ? tr('正在保存…') : tr('保存'), key: ValueKey(_busy)),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    if (widget.dialog) return _buildDialog(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (pinLabel, pinHint) = _pinText;
    final canClear = _profile?.protected == true;
    final pinFields = [
      _Field(
        label: pinLabel,
        controller: _pin,
        hint: tr('至少 6 位'),
        obscure: true,
        enabled: !_clearPin,
      ),
      _Field(
        label: tr('再次输入密码'),
        controller: _confirm,
        obscure: true,
        enabled: !_clearPin,
      ),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        GroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 20,
                children: [
                  _Field(
                    label: tr('用户名'),
                    controller: _name,
                    hint: tr('1 至 40 个字符'),
                    maxLength: 40,
                  ),
                  _pinGroup(
                    context,
                    LayoutBuilder(
                      builder: (context, constraints) =>
                          constraints.maxWidth >= 456
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 16,
                              children: [
                                for (final field in pinFields)
                                  Expanded(child: field),
                              ],
                            )
                          : Column(spacing: 20, children: pinFields),
                    ),
                    pinHint,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (canClear) ...[
          const SizedBox(height: 12),
          GroupCard(
            children: [
              SwitchTile(
                title: tr('取消此用户密码'),
                subtitle: tr('保存后切换到该用户不再需要验证'),
                value: _clearPin,
                onChanged: (value) => setState(() => _clearPin = value),
              ),
            ],
          ),
        ],
        if (!_admin) ...[
          const SizedBox(height: 12),
          GroupCard(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('允许访问的站源'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _sourceCount(context),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = (constraints.maxWidth / 200).floor().clamp(
                      1,
                      4,
                    );
                    final sites = SourceSite.values;
                    return Column(
                      children: [
                        for (var row = 0; row < sites.length; row += columns)
                          Row(
                            children: [
                              for (var i = row; i < row + columns; i++)
                                Expanded(
                                  child: i < sites.length
                                      ? _SourceCheck(
                                          name: sites[i].name,
                                          value: _sources.contains(sites[i].id),
                                          onChanged: (value) => setState(
                                            () => value
                                                ? _sources.add(sites[i].id)
                                                : _sources.remove(sites[i].id),
                                          ),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                            ],
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GroupCard(
            children: [
              SwitchTile(
                title: tr('允许浏览发现与搜索'),
                subtitle: tr('关闭后隐藏发现页与搜索，仅可观看追剧和观看记录中的剧集'),
                value: _browse,
                onChanged: (value) => setState(() => _browse = value),
              ),
              SwitchTile(
                title: tr('允许下载'),
                subtitle: tr('可下载和管理本机视频；关闭后仅在线观看，下载入口置灰'),
                value: _download,
                onChanged: (value) => setState(() => _download = value),
              ),
            ],
          ),
        ],
        if (_admin) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              tr('管理员可以访问全部站源和功能；如需限制其他用户切回管理员，可为管理员设置密码。'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.6,
              ),
            ),
          ),
        ],
        _errorMessage(context),
        const SizedBox(height: 24),
        Row(
          spacing: 12,
          children: [
            if (_profile != null && !_admin)
              FocusRing(
                child: TextButton(
                  style: TextButton.styleFrom(foregroundColor: colors.error),
                  onPressed: _busy ? null : _delete,
                  child: Text(tr('删除用户')),
                ),
              ),
            const Spacer(),
            FocusRing(
              child: FilledButton(
                focusNode: _saveFocus,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  animationDuration: Motion.of(context, Motion.short),
                ),
                onPressed: _busy ? null : _save,
                child: _saveLabel(),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDialog(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (pinLabel, pinHint) = _pinText;
    final canClear = _profile?.protected == true;
    final sites = SourceSite.values;

    Widget actionButton(
      Widget label, {
      required VoidCallback? onPressed,
      required bool primary,
    }) => FilledButton(
      focusNode: primary ? _saveFocus : null,
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        minimumSize: const Size(84, 34),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: smoothShape(9),
        backgroundColor: primary
            ? colors.primary
            : colors.onSurface.withValues(alpha: .08),
        foregroundColor: primary ? colors.onPrimary : colors.onSurface,
        overlayColor: primary ? colors.onPrimary : colors.onSurface,
        splashFactory: NoSplash.splashFactory,
        animationDuration: Motion.of(context, Motion.short),
      ),
      child: label,
    );

    return Dialog(
      shape: smoothShape(18, side: BorderSide(color: colors.outlineVariant)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        _title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 17,
                        ),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: tr('取消'),
                    child: DesktopToolbarButton(
                      onPressed: _busy
                          ? null
                          : () => Navigator.maybePop(context),
                      horizontalPadding: 0,
                      child: const Icon(Icons.close_rounded, size: 18),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 2, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _DesktopField(
                      label: tr('用户名'),
                      controller: _name,
                      hint: tr('1 至 40 个字符'),
                      maxLength: 40,
                      autofocus: _profile == null,
                    ),
                    const SizedBox(height: 14),
                    _pinGroup(
                      context,
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 12,
                        children: [
                          Expanded(
                            child: _DesktopField(
                              label: pinLabel,
                              controller: _pin,
                              hint: tr('至少 6 位'),
                              obscure: true,
                              enabled: !_clearPin,
                            ),
                          ),
                          Expanded(
                            child: _DesktopField(
                              label: tr('再次输入密码'),
                              controller: _confirm,
                              obscure: true,
                              enabled: !_clearPin,
                            ),
                          ),
                        ],
                      ),
                      pinHint,
                    ),
                    if (canClear) ...[
                      const SizedBox(height: 14),
                      _DesktopSwitchCard(
                        children: [
                          _DesktopSwitchRow(
                            title: tr('取消此用户密码'),
                            subtitle: tr('保存后切换到该用户不再需要验证'),
                            value: _clearPin,
                            onChanged: (value) =>
                                setState(() => _clearPin = value),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14),
                    if (!_admin) ...[
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  tr('允许访问的站源'),
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    fontSize: 13,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              _sourceCount(context),
                            ],
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final site in sites)
                                _DesktopSourceChip(
                                  name: site.name,
                                  selected: _sources.contains(site.id),
                                  onTap: () => setState(
                                    () => _sources.contains(site.id)
                                        ? _sources.remove(site.id)
                                        : _sources.add(site.id),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _DesktopSwitchCard(
                        children: [
                          _DesktopSwitchRow(
                            title: tr('允许浏览发现与搜索'),
                            subtitle: tr('关闭后隐藏发现页与搜索，仅可观看追剧和观看记录中的剧集'),
                            value: _browse,
                            onChanged: (value) =>
                                setState(() => _browse = value),
                          ),
                          _DesktopSwitchRow(
                            title: tr('允许下载'),
                            subtitle: tr('可下载和管理本机视频；关闭后仅在线观看，下载入口置灰'),
                            value: _download,
                            onChanged: (value) =>
                                setState(() => _download = value),
                          ),
                        ],
                      ),
                    ],
                    if (_admin)
                      Text(
                        tr('管理员可以访问全部站源和功能；如需限制其他用户切回管理员，可为管理员设置密码。'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                          height: 1.55,
                        ),
                      ),
                    _errorMessage(context),
                  ],
                ),
              ),
            ),
            Divider(
              height: 1,
              color: colors.outlineVariant.withValues(alpha: 0.5),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Row(
                spacing: 8,
                children: [
                  if (_profile != null && !_admin)
                    DesktopToolbarButton(
                      color: colors.error,
                      onPressed: _busy ? null : _delete,
                      child: Text(tr('删除用户')),
                    ),
                  const Spacer(),
                  actionButton(
                    Text(tr('取消')),
                    onPressed: _busy ? null : () => Navigator.maybePop(context),
                    primary: false,
                  ),
                  actionButton(
                    _saveLabel(),
                    onPressed: _busy ? null : _save,
                    primary: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DesktopField extends StatelessWidget {
  const _DesktopField({
    required this.label,
    required this.controller,
    this.hint,
    this.obscure = false,
    this.enabled = true,
    this.autofocus = false,
    this.maxLength,
  });

  final String label;
  final TextEditingController controller;
  final String? hint;
  final bool obscure;
  final bool enabled;
  final bool autofocus;
  final int? maxLength;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    const border = SmoothInputBorder(radius: 9, borderSide: BorderSide.none);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            fontSize: 13,
            color: colors.onSurfaceVariant,
          ),
        ),
        FormTextField(
          controller: controller,
          enabled: enabled,
          autofocus: autofocus,
          obscure: obscure,
          maxLength: maxLength,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
            isDense: true,
            filled: true,
            fillColor: colors.onSurface.withValues(
              alpha: enabled ? (dark ? .09 : .07) : .04,
            ),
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
          ),
        ),
      ],
    );
  }
}

class _DesktopSwitchCard extends StatelessWidget {
  const _DesktopSwitchCard({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      shape: smoothShape(AppRadius.control),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (index, child) in children.indexed) ...[
            if (index > 0)
              Divider(
                height: 1,
                indent: 14,
                endIndent: 14,
                color: colors.outlineVariant.withValues(alpha: 0.5),
              ),
            child,
          ],
        ],
      ),
    );
  }
}

class _DesktopSwitchRow extends StatelessWidget {
  const _DesktopSwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return InkWell(
      onTap: () => onChanged(!value),
      splashFactory: NoSplash.splashFactory,
      overlayColor: AppTheme.overlay(colors.onSurface),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          spacing: 12,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
            Semantics(
              label: title,
              child: CupertinoSwitch(
                value: value,
                activeTrackColor: colors.primary,
                onChanged: onChanged,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DesktopSourceChip extends StatelessWidget {
  const _DesktopSourceChip({
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return Semantics(
      checked: selected,
      button: true,
      label: name,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: selected ? 1 : 0),
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        builder: (context, t, child) => TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            shape: smoothShape(9),
            visualDensity: VisualDensity.standard,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            backgroundColor: Color.lerp(
              colors.onSurface.withValues(alpha: dark ? .08 : .06),
              colors.accentOn(colors.surface),
              t,
            ),
            foregroundColor: Color.lerp(
              colors.onSurfaceVariant,
              colors.primary,
              t,
            ),
            overlayColor: colors.onSurface,
            splashFactory: NoSplash.splashFactory,
            animationDuration: Duration.zero,
          ),
          child: child!,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            SizedBox.square(
              dimension: 15,
              child: ToggleIconSwitcher(
                child: selected
                    ? const Icon(
                        Icons.check_rounded,
                        key: ValueKey(true),
                        size: 15,
                      )
                    : const SizedBox.shrink(key: ValueKey(false)),
              ),
            ),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.controller,
    this.hint,
    this.obscure = false,
    this.enabled = true,
    this.maxLength,
  });
  final String label;
  final TextEditingController controller;
  final String? hint;
  final bool obscure;
  final bool enabled;
  final int? maxLength;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            fontSize: 13,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        FormTextField(
          controller: controller,
          enabled: enabled,
          obscure: obscure,
          maxLength: maxLength,
          decoration: InputDecoration(
            hintText: hint,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
          ),
        ),
      ],
    );
  }
}

class _SourceCheck extends StatelessWidget {
  const _SourceCheck({
    required this.name,
    required this.value,
    required this.onChanged,
  });
  final String name;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: FocusRing(
      radius: 24,
      scale: 1,
      child: Material(
        type: MaterialType.transparency,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusColor: AppScope.of(context).television
              ? Colors.transparent
              : null,
          onTap: () => onChanged(!value),
          child: SizedBox(
            height: 48,
            child: Row(
              spacing: 4,
              children: [
                ExcludeFocus(
                  child: Checkbox(
                    key: Motion.reduced(context) ? ValueKey(value) : null,
                    value: value,
                    onChanged: (value) => onChanged(value!),
                  ),
                ),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: Motion.of(context, Motion.short),
                    curve: Motion.standard,
                    style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                      fontSize: 15,
                      color: value
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
