import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../boss_key.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';

class BossKeyTile extends StatelessWidget {
  const BossKeyTile({super.key});

  Future<void> _choose(BuildContext context) async {
    await suspendBossKey();
    if (!context.mounted) return resumeBossKey();
    final choice = AppScope.formFactorOf(context) == FormFactor.window
        ? await showDesktopDialog<({BossKey? key})>(
            context,
            builder: (context) => const _BossKeyDialog(),
          )
        : await showDialog<({BossKey? key})>(
            context: context,
            builder: (context) => const _BossKeyDialog(),
          );
    if (choice == null || !context.mounted) return resumeBossKey();
    await saveSetting(context, () => setBossKey(choice.key));
  }

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([bossKey, bossKeyEnabled]),
      builder: (context, _) {
        final value = bossKey.value;
        return SettingsTile(
          title: tr('老板键快捷键'),
          subtitle: tr('全局生效，随时隐藏窗口并暂停'),
          value: desktop ? null : value?.label ?? tr('未设置'),
          trailing: desktop
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    if (value != null)
                      DesktopKeyCap(
                        label: value.label,
                        active: bossKeyEnabled.value,
                      )
                    else
                      Text(
                        tr('未设置'),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontSize: 13,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                )
              : null,
          onTap: () => _choose(context),
        );
      },
    );
  }
}

class BossKeySwitchTile extends StatelessWidget {
  const BossKeySwitchTile({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([bossKey, bossKeyEnabled]),
    builder: (context, _) {
      final value = bossKey.value;
      return SwitchTile(
        title: tr('老板键'),
        subtitle: value == null
            ? tr('先在下方设置快捷键')
            : tr('按下 {0} 隐藏或恢复窗口', [value.label]),
        value: value != null && bossKeyEnabled.value,
        onChanged: value == null
            ? null
            : (enabled) =>
                  saveSetting(context, () => setBossKeyEnabled(enabled)),
      );
    },
  );
}

class BossKeyResumeTile extends StatelessWidget {
  const BossKeyResumeTile({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([bossKeyEnabled, bossKeyResume]),
    builder: (context, _) => SwitchTile(
      title: tr('恢复窗口后继续播放'),
      subtitle: bossKeyEnabled.value
          ? tr('用老板键恢复窗口时，继续隐藏前正在播放的内容')
          : tr('需先开启老板键'),
      value: bossKeyResume.value,
      onChanged: bossKeyEnabled.value
          ? (value) => saveSetting(context, () => setBossKeyResume(value))
          : null,
    ),
  );
}

class _BossKeyDialog extends StatefulWidget {
  const _BossKeyDialog();

  @override
  State<_BossKeyDialog> createState() => _BossKeyDialogState();
}

class _BossKeyDialogState extends State<_BossKeyDialog> {
  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    final value = BossKey.fromEvent(event);
    if (value == null) return KeyEventResult.ignored;
    Navigator.pop(context, (key: value));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final current = bossKey.value;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      final colors = Theme.of(context).colorScheme;
      return Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: DesktopSettingsDialogFrame(
          title: tr('老板键'),
          maxWidth: 420,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: ShapeDecoration(
                  color: desktopSettingsCardColor(colors),
                  shape: smoothShape(
                    AppRadius.item,
                    side: BorderSide(
                      color: colors.primary.withValues(alpha: .35),
                    ),
                  ),
                ),
                child: Text(
                  tr('按下新的快捷键：字母、数字或 F1~F12，可搭配修饰键。'),
                  style: TextStyle(fontSize: 13.5, color: colors.onSurface),
                ),
              ),
              if (current != null)
                Row(
                  spacing: 8,
                  children: [
                    Text(
                      tr('当前快捷键'),
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    DesktopKeyCap(label: current.label, active: true),
                  ],
                ),
            ],
          ),
          leadingAction: current != null
              ? DesktopToolbarButton(
                  color: colors.error,
                  onPressed: () => Navigator.pop(context, (key: null)),
                  child: Text(tr('清除')),
                )
              : null,
          actions: [
            DesktopDialogButton(
              label: tr('取消'),
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      );
    }
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: AlertDialog(
        title: Text(tr('老板键')),
        content: Text(
          [
            tr('按下新的快捷键：字母、数字或 F1~F12，可搭配修饰键。'),
            if (current != null) tr('当前：{0}', [current.label]),
          ].join('\n'),
        ),
        actions: [
          if (current != null)
            FocusRing(
              child: TextButton(
                onPressed: () => Navigator.pop(context, (key: null)),
                child: Text(tr('清除')),
              ),
            ),
          FocusRing(
            child: TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('取消')),
            ),
          ),
        ],
      ),
    );
  }
}
