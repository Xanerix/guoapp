import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../local_store.dart';
import '../../page_animation.dart';
import '../../theme_color.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';
import 'translation_tile.dart';

Map<String, String> get themeModes => {
  'light': tr('浅色'),
  'dark': tr('深色'),
  'system': tr('跟随系统'),
};

Map<String, String> get displayModes => {
  'auto': tr('自动识别设备'),
  'television': tr('电视'),
  'phone': tr('手机'),
  'pad': tr('平板'),
  'window': tr('窗口'),
};

Map<String, String> get availableDisplayModes => {
  for (final MapEntry(:key, :value) in displayModes.entries)
    if (desktopPlatform || key != 'window') key: value,
};

String platformDisplayMode(String mode) =>
    mode == 'window' && !desktopPlatform ? 'pad' : mode;

String _languageLabel(String key) =>
    key == 'system' ? tr(appLanguages[key]!) : appLanguages[key]!;

class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({super.key, required this.store});
  final LocalStore store;

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final following = scope.systemColorAvailable && store.followSystemColor;
    final colors = Theme.of(context).colorScheme;
    final theme = _Section(
      title: tr('主题模式'),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            spacing: 10,
            children: [
              for (final mode in themeModes.entries)
                Expanded(
                  child: _Choice(
                    label: mode.value,
                    selected: mode.key == store.themeMode,
                    onTap: () => saveSetting(
                      context,
                      () => store.setThemeMode(mode.key),
                    ),
                    preview: _ModePreview(mode.key),
                  ),
                ),
            ],
          ),
        ),
        SwitchTile(
          title: tr('纯黑深色'),
          subtitle: tr('深色模式背景改为纯黑，适合 OLED'),
          value: store.pureBlack,
          onChanged: (value) =>
              saveSetting(context, () => store.setPureBlack(value)),
        ),
      ],
    );
    final palette = _Section(
      title: tr('主题色'),
      children: [
        SettingsTile(
          icon: Icons.auto_awesome_outlined,
          title: tr('跟随系统取色'),
          subtitle: scope.systemColorAvailable ? null : tr('本机不支持，使用预设色板'),
          enabled: scope.systemColorAvailable,
          trailing: Icon(
            following ? Icons.check_circle_rounded : Icons.circle_outlined,
            color: following ? colors.primary : colors.outline,
          ),
          onTap: scope.systemColorAvailable
              ? () =>
                    saveSetting(context, () => store.setFollowSystemColor(true))
              : null,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
          child: LayoutBuilder(
            builder: (context, box) {
              final columns = box.maxWidth >= 600
                  ? 8
                  : box.maxWidth >= 256
                  ? 4
                  : 2;
              const gap = 6.0;
              final diameter = (box.maxWidth / columns * .5).clamp(34.0, 54.0);
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final color in ThemeColor.values)
                    SizedBox(
                      width: (box.maxWidth - gap * (columns - 1)) / columns,
                      child: _Choice(
                        label: color.label,
                        selected: !following && store.themeColor == color,
                        onTap: () => saveSetting(
                          context,
                          () => store.setThemeColor(color, usePreset: true),
                        ),
                        preview: Container(
                          width: diameter,
                          height: diameter,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(color.seed),
                            border: Border.all(color: colors.outlineVariant),
                          ),
                          child: !following && store.themeColor == color
                              ? Icon(
                                  Icons.check_rounded,
                                  color:
                                      ThemeData.estimateBrightnessForColor(
                                            Color(color.seed),
                                          ) ==
                                          Brightness.dark
                                      ? Colors.white
                                      : Colors.black,
                                )
                              : null,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
    final interface = _Section(
      title: tr('界面与语言'),
      children: [
        ValueTile(
          title: tr('语言'),
          options: {
            for (final key in appLanguages.keys) key: _languageLabel(key),
          },
          value: store.language,
          onChanged: (value) =>
              saveSetting(context, () => store.setLanguage(value)),
        ),
        if (englishActive && ContentTranslation.supported)
          TranslationTile(store: store),
        ValueTile(
          title: tr('界面模式'),
          options: availableDisplayModes,
          value: platformDisplayMode(store.displayMode),
          onChanged: (value) =>
              saveSetting(context, () => store.setDisplayMode(value)),
        ),
        ValueTile(
          title: tr('页面动画'),
          options: {for (final mode in PageAnimation.values) mode: mode.label},
          value: store.pageAnimation,
          onChanged: (value) =>
              saveSetting(context, () => store.setPageAnimation(value)),
        ),
      ],
    );
    final content = _Section(
      title: tr('页面内容'),
      children: [
        SwitchTile(
          title: tr('发现页横幅'),
          subtitle: tr('显示继续观看与今日推荐'),
          value: store.exploreBanner,
          onChanged: (value) =>
              saveSetting(context, () => store.setExploreBanner(value)),
        ),
        if (AppScope.formFactorOf(context) == FormFactor.window)
          SwitchTile(
            title: tr('窗口使用侧栏导航'),
            value: store.desktopSidebar,
            onChanged: (value) =>
                saveSetting(context, () => store.setDesktopSidebar(value)),
          ),
        if (!scope.television)
          SwitchTile(
            title: tr('底栏显示历史'),
            subtitle: tr('关闭后仍可在「我的」查看'),
            value: store.historyTab,
            onChanged: (value) =>
                saveSetting(context, () => store.setHistoryTab(value)),
          )
        else
          SwitchTile(
            title: tr('搜索字母键盘'),
            subtitle: tr('按拼音首字母搜，关闭时用系统输入法'),
            value: store.televisionKeyboard,
            onChanged: (value) =>
                saveSetting(context, () => store.setTelevisionKeyboard(value)),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final gap = (box.maxWidth * .016).clamp(12.0, 32.0);
        if (box.maxWidth < 920) {
          return Column(
            spacing: gap,
            children: [theme, palette, interface, content],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: gap,
          children: [
            Expanded(
              flex: 6,
              child: Column(spacing: gap, children: [theme, palette]),
            ),
            Expanded(
              flex: 5,
              child: Column(spacing: gap, children: [interface, content]),
            ),
          ],
        );
      },
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GroupCard(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
      ),
      ...children,
    ],
  );
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.preview,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final Widget preview;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: FocusRing(
        radius: AppRadius.item,
        child: Material(
          color: selected
              ? colors.accentOn(colors.surfaceContainer)
              : Colors.transparent,
          animationDuration: Duration.zero,
          shape: smoothShape(
            AppRadius.item,
            side: BorderSide(
              color: selected ? colors.primary : Colors.transparent,
              width: 1.5,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 10),
              child: Column(
                spacing: 8,
                children: [
                  preview,
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: selected
                          ? colors.primary
                          : colors.onSurfaceVariant,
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
}

class _ModePreview extends StatelessWidget {
  const _ModePreview(this.mode);
  final String mode;

  @override
  Widget build(BuildContext context) {
    const light = Color(0xffedf1f7);
    const dark = Color(0xff20232a);
    return LayoutBuilder(
      builder: (context, box) => Container(
        height: (box.maxWidth * .46).clamp(54.0, 120.0),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              mode == 'dark' ? dark : light,
              mode == 'light' ? light : dark,
            ],
            stops: const [.5, .5],
          ),
        ),
        child: CircleAvatar(
          radius: 19,
          backgroundColor: mode == 'dark' ? light : dark,
          foregroundColor: mode == 'dark' ? dark : light,
          child: Icon(switch (mode) {
            'light' => Icons.light_mode_outlined,
            'dark' => Icons.dark_mode_outlined,
            _ => Icons.brightness_auto_outlined,
          }, size: 22),
        ),
      ),
    );
  }
}
