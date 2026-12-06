import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../settings/settings_rows.dart';
import '../settings/settings_sections.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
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

class UsersView extends StatelessWidget {
  const UsersView({super.key, required this.store, required this.open});
  final LocalStore store;
  final OpenSubpage open;

  void _edit([LocalProfile? profile]) => open(
    profile == null
        ? tr('添加用户')
        : profile.admin
        ? tr('编辑管理员')
        : tr('编辑用户'),
    (_) => UserEditor(store: store, profile: profile),
  );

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
          SettingsCard(
            children: [
              for (final profile in profiles)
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
                          radius: 20,
                          child: IconButton(
                            tooltip: tr('编辑 {0}', [profile.name]),
                            onPressed: () => _edit(profile),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                        )
                      : null,
                ),
              if (admin)
                SettingsTile(
                  title: tr('添加用户'),
                  subtitle: full ? tr('最多 {0} 个用户', [maxProfiles]) : null,
                  icon: Icons.person_add_alt_rounded,
                  enabled: !full,
                  onTap: _edit,
                ),
            ],
          ),
          SettingsCard(
            children: [
              ValueTile<String>(
                title: tr('无痕浏览'),
                subtitle: tr('不保存观看记录、搜索记录与本地缓存，退出或关闭后回到原站源'),
                options: incognitoBrowseModes,
                value: store.incognitoBrowse,
                onChanged: (value) =>
                    saveSetting(context, () => store.setIncognitoBrowse(value)),
              ),
              SwitchTile(
                title: tr('启动时需要登录'),
                subtitle: admin ? tr('每次打开应用先选择用户，有密码的用户需验证') : adminOnly,
                value: store.forceLogin,
                onChanged: admin
                    ? (value) =>
                          saveSetting(context, () => store.setForceLogin(value))
                    : null,
              ),
              if (store.profile.protected)
                SettingsTile(
                  title: tr('锁定当前用户'),
                  subtitle: tr('回到登录页，再次使用需要输入密码'),
                  trailing: const Icon(Icons.lock_outline_rounded),
                  onTap: store.lock,
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              [
                tr('各用户的追剧和观看记录独立保存，下载文件由本机共享。轻点用户即可切换，有密码的用户需要先验证。'),
                if (admin && profiles.length > 1 && !adminProtected)
                  tr('管理员当前未设置密码，其他用户可直接切回管理员。'),
              ].join('\n'),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                height: 1.6,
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
