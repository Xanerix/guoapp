import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import '../settings/settings_sections.dart';
import '../shell/app_shell.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import 'password_dialog.dart';
import 'user_editor.dart';

const maxProfiles = 20;

String profileSummary(LocalProfile profile) {
  if (profile.admin) return tr('管理员 · 全部权限');
  final sources = [
    for (final site in SourceSite.values)
      if (profile.sources.contains(site.id)) site.name,
  ];
  return [
    sources.isEmpty ? tr('未开放站源') : sources.join(' / '),
    if (!profile.browse) tr('仅看追剧'),
    profile.download ? tr('可下载') : tr('仅在线观看'),
  ].join(' · ');
}

Future<void> switchToProfile(
  BuildContext context,
  LocalStore store,
  LocalProfile profile,
) async {
  if (!profile.protected) {
    await saveSetting(context, () => store.switchProfile(profile.id));
    return;
  }
  await showPasswordDialog(
    context,
    title: tr('登录 {0}', [profile.name]),
    onSubmit: (pin) => store.switchProfile(profile.id, pin: pin),
  );
}

class UsersPage extends StatelessWidget {
  const UsersPage({super.key, required this.store});

  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    if (AppScope.formFactorOf(context) != FormFactor.window) {
      return Scaffold(
        appBar: AppBar(title: Text(tr('用户'))),
        body: StaggerScope(
          maxWave: 4,
          offsetY: 16,
          child: ListView(
            dragStartBehavior: AppScope.dragStartOf(context),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              UsersView(
                store: store,
                open: (title, body) => openPage<void>(
                  context,
                  (context) => Scaffold(
                    appBar: AppBar(title: Text(title)),
                    body: body(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final admin = store.profile.admin;
        final profiles = store.profiles;
        final adminProtected = profiles.firstWhere((p) => p.admin).protected;
        final full = profiles.length >= maxProfiles;
        final notes = [
          tr('各用户追剧与历史独立保存，下载文件本机共享。'),
          if (admin && profiles.length > 1 && !adminProtected)
            tr('管理员未设密码，其他用户可直接切回。'),
        ].join('\n');

        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DesktopPageHeader(
                  title: tr('用户'),
                  actions: [
                    if (store.profile.protected)
                      Tooltip(
                        message: tr('锁定当前用户'),
                        child: DesktopToolbarButton(
                          onPressed: store.lock,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 6,
                            children: [
                              const Icon(Icons.lock_outline_rounded, size: 17),
                              Text(tr('锁定')),
                            ],
                          ),
                        ),
                      ),
                    if (admin)
                      Tooltip(
                        message: full ? tr('最多 {0} 个用户', [maxProfiles]) : '',
                        child: DesktopToolbarButton(
                          color: colors.primary,
                          onPressed: full
                              ? null
                              : () => showUserEditorDialog(context, store),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 6,
                            children: [
                              const Icon(
                                Icons.person_add_alt_rounded,
                                size: 17,
                              ),
                              Text(tr('添加用户')),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                Expanded(
                  child: StaggerScope(
                    maxWave: 4,
                    offsetY: 16,
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(
                        DesktopPageHeader.inset,
                        DesktopPageHeader.contentGap(hasFilters: false),
                        DesktopPageHeader.inset,
                        32,
                      ),
                      children: [
                        StaggerWave(
                          wave: 0,
                          child: AnimatedSize(
                            duration: Motion.of(context, Motion.medium),
                            alignment: Alignment.topCenter,
                            curve: Motion.standard,
                            child: ListMotion(
                              ids: profiles.map(
                                (profile) => 'profile-${profile.id}',
                              ),
                              builder: (changes) => _DesktopGroupCard(
                                children: [
                                  for (final profile in profiles)
                                    changes.item(
                                      _DesktopProfileRow(
                                        key: ValueKey('profile-${profile.id}'),
                                        profile: profile,
                                        subtitle: profileSummary(profile),
                                        current: profile.id == store.profile.id,
                                        onTap: profile.id == store.profile.id
                                            ? null
                                            : () => switchToProfile(
                                                context,
                                                store,
                                                profile,
                                              ),
                                        onEdit: admin
                                            ? () => showUserEditorDialog(
                                                context,
                                                store,
                                                profile: profile,
                                              )
                                            : null,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        StaggerWave(
                          wave: 1,
                          child: _DesktopGroupCard(
                            children: [
                              _DesktopToggleRow(
                                title: tr('启动时需要登录'),
                                subtitle: admin
                                    ? tr('打开应用时先选择并验证用户')
                                    : adminOnly,
                                value: store.forceLogin,
                                onChanged: admin
                                    ? (value) => saveSetting(
                                        context,
                                        () => store.setForceLogin(value),
                                      )
                                    : null,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        StaggerWave(
                          wave: 2,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              notes,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 13,
                                color: colors.onSurfaceVariant,
                                height: 1.55,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DesktopGroupCard extends StatelessWidget {
  const _DesktopGroupCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      shape: smoothShape(AppRadius.item),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (index, child) in children.indexed) ...[
            if (index > 0)
              Divider(
                height: 1,
                indent: 18,
                endIndent: 18,
                color: colors.outlineVariant.withValues(alpha: 0.5),
              ),
            child,
          ],
        ],
      ),
    );
  }
}

class _DesktopProfileRow extends StatelessWidget {
  const _DesktopProfileRow({
    super.key,
    required this.profile,
    required this.subtitle,
    required this.current,
    this.onTap,
    this.onEdit,
  });

  final LocalProfile profile;
  final String subtitle;
  final bool current;
  final VoidCallback? onTap;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accentFill = colors.accentOn(colors.surfaceContainer);
    return InkWell(
      onTap: onTap,
      splashFactory: NoSplash.splashFactory,
      overlayColor: AppTheme.overlay(colors.onSurface),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Row(
          spacing: 14,
          children: [
            AnimatedContainer(
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: current ? accentFill : colors.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.person_outline_rounded,
                size: 20,
                color: current ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          profile.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      _Badge(
                        visible: current,
                        child: Container(
                          height: 20,
                          padding: const EdgeInsets.symmetric(horizontal: 7),
                          alignment: Alignment.center,
                          decoration: ShapeDecoration(
                            color: accentFill,
                            shape: smoothShape(AppRadius.tag),
                          ),
                          child: Text(
                            tr('当前'),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: colors.primary,
                            ),
                          ),
                        ),
                      ),
                      _Badge(
                        visible: profile.protected,
                        child: Icon(
                          Icons.lock_outline_rounded,
                          size: 15,
                          color: colors.onSurfaceVariant,
                          semanticLabel: tr('有密码'),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (onEdit != null)
              Tooltip(
                message: tr('编辑 {0}', [profile.name]),
                child: DesktopToolbarButton(
                  onPressed: onEdit,
                  child: Text(tr('编辑')),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DesktopToggleRow extends StatelessWidget {
  const _DesktopToggleRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final enabled = onChanged != null;
    return InkWell(
      onTap: enabled ? () => onChanged!(!value) : null,
      splashFactory: NoSplash.splashFactory,
      overlayColor: AppTheme.overlay(colors.onSurface),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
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
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: enabled ? null : colors.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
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

class UsersView extends StatelessWidget {
  const UsersView({super.key, required this.store, required this.open});
  final LocalStore store;
  final OpenSubpage open;

  void _edit(BuildContext context, [LocalProfile? profile]) {
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      showUserEditorDialog(context, store, profile: profile);
      return;
    }
    open(
      profile == null
          ? tr('添加用户')
          : profile.admin
          ? tr('编辑管理员')
          : tr('编辑用户'),
      (_) => UserEditor(store: store, profile: profile),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final admin = store.profile.admin;
      final profiles = store.profiles;
      final adminProtected = profiles.firstWhere((p) => p.admin).protected;
      final full = profiles.length >= maxProfiles;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          StaggerWave(
            wave: 0,
            child: AnimatedSize(
              duration: Motion.of(context, Motion.medium),
              alignment: Alignment.topCenter,
              curve: Motion.standard,
              child: ListMotion(
                ids: profiles.map((profile) => 'profile-${profile.id}'),
                builder: (changes) => SettingsCard(
                  children: [
                    for (final profile in profiles)
                      changes.item(
                        ProfileTile(
                          key: ValueKey('profile-${profile.id}'),
                          profile: profile,
                          subtitle: profileSummary(profile),
                          current: profile.id == store.profile.id,
                          onTap: profile.id == store.profile.id
                              ? null
                              : () => switchToProfile(context, store, profile),
                          trailing: admin
                              ? FocusRing(
                                  child: IconButton(
                                    tooltip: tr('编辑 {0}', [profile.name]),
                                    onPressed: () => _edit(context, profile),
                                    icon: const Icon(Icons.edit_outlined),
                                  ),
                                )
                              : null,
                        ),
                      ),
                    if (admin)
                      SettingsTile(
                        title: tr('添加用户'),
                        subtitle: full ? tr('最多 {0} 个用户', [maxProfiles]) : null,
                        icon: Icons.person_add_alt_rounded,
                        enabled: !full,
                        onTap: () => _edit(context),
                      ),
                  ],
                ),
              ),
            ),
          ),
          StaggerWave(
            wave: 1,
            child: SettingsCard(
              children: [
                SwitchTile(
                  title: tr('启动时需要登录'),
                  subtitle: admin ? tr('打开应用时先选择并验证用户') : adminOnly,
                  value: store.forceLogin,
                  onChanged: admin
                      ? (value) => saveSetting(
                          context,
                          () => store.setForceLogin(value),
                        )
                      : null,
                ),
                if (store.profile.protected)
                  SettingsTile(
                    title: tr('锁定当前用户'),
                    subtitle: tr('返回登录页，再次进入需输密码'),
                    trailing: const Icon(Icons.lock_outline_rounded),
                    onTap: store.lock,
                  ),
              ],
            ),
          ),
          StaggerWave(
            wave: 2,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                [
                  tr('各用户追剧与历史独立保存，下载文件本机共享。'),
                  if (admin && profiles.length > 1 && !adminProtected)
                    tr('管理员未设密码，其他用户可直接切回。'),
                ].join('\n'),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  height: 1.6,
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

class ProfileTile extends StatelessWidget {
  const ProfileTile({
    super.key,
    required this.profile,
    required this.subtitle,
    this.current = false,
    this.onTap,
    this.trailing,
    this.autofocus = false,
  });
  final LocalProfile profile;
  final String subtitle;
  final bool current;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        minTileHeight: 68,
        contentPadding: EdgeInsets.fromLTRB(
          20,
          4,
          trailing == null ? 20 : 12,
          4,
        ),
        horizontalTitleGap: 16,
        autofocus: autofocus,
        leading: AnimatedContainer(
          duration: Motion.of(context, Motion.short),
          curve: Motion.standard,
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: current
                ? colors.primaryContainer
                : colors.surfaceContainerHighest,
            shape: BoxShape.circle,
          ),
          child: TweenAnimationBuilder<Color?>(
            tween: ColorTween(
              end: current
                  ? colors.onPrimaryContainer
                  : colors.onSurfaceVariant,
            ),
            duration: Motion.of(context, Motion.short),
            curve: Motion.standard,
            builder: (context, color, _) =>
                Icon(Icons.person_outline_rounded, size: 22, color: color),
          ),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(
                profile.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            _Badge(
              visible: current,
              child: Container(
                height: 22,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Text(
                  tr('当前'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSecondaryContainer,
                  ),
                ),
              ),
            ),
            _Badge(
              visible: profile.protected,
              child: Icon(
                Icons.lock_outline_rounded,
                size: 16,
                color: colors.onSurfaceVariant,
                semanticLabel: tr('有密码'),
              ),
            ),
          ],
        ),
        subtitle: Text(subtitle),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: !visible,
    child: AnimatedSize(
      duration: Motion.of(context, Motion.short),
      curve: Motion.standard,
      child: ToggleIconSwitcher(
        child: visible
            ? Padding(
                key: const ValueKey(true),
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: child,
              )
            : const SizedBox.shrink(key: ValueKey(false)),
      ),
    ),
  );
}
