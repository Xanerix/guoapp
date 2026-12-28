import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../dock_preferences.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../theme_color.dart';
import '../app_scope.dart';
import '../shell/navigation_dock.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/frosted_header.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/slider_tile.dart';
import 'interface_scale_tile.dart';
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
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return _buildDesktop(context);
    }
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
                          child: _swatchCheck(
                            Color(color.seed),
                            !following && store.themeColor == color,
                          ),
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
        if (Platform.isAndroid) const InterfaceScaleTile(),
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
    final dock = AppScope.formFactorOf(context) == FormFactor.phone
        ? _DockSection(store: store)
        : null;
    final header = AppScope.formFactorOf(context) == FormFactor.phone
        ? _HeaderSection(store: store)
        : null;
    return LayoutBuilder(
      builder: (context, box) {
        final gap = (box.maxWidth * .016).clamp(12.0, 32.0);
        if (box.maxWidth < 920) {
          final items = [theme, palette, ?dock, ?header, interface, content];
          return Column(
            spacing: gap,
            children: [
              for (final (index, item) in items.indexed)
                StaggerWave(wave: index, child: item),
            ],
          );
        }
        final left = [theme, palette, ?dock, ?header];
        final right = [interface, content];
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: gap,
          children: [
            Expanded(
              flex: 6,
              child: Column(
                spacing: gap,
                children: [
                  for (final (index, item) in left.indexed)
                    StaggerWave(wave: index, child: item),
                ],
              ),
            ),
            Expanded(
              flex: 5,
              child: Column(
                spacing: gap,
                children: [
                  for (final (index, item) in right.indexed)
                    StaggerWave(wave: index + 1, child: item),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDesktop(BuildContext context) {
    final scope = AppScope.of(context);
    final following = scope.systemColorAvailable && store.followSystemColor;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;

    Widget modeSegment(String key, String label) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Text(
        label,
        maxLines: 1,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: store.themeMode == key
              ? colors.onSurface
              : colors.onSurfaceVariant,
        ),
      ),
    );

    final items = [
      SettingsGroupHeader(tr('主题'), first: true),
      SettingsCard(
        children: [
          SettingsTile(
            title: tr('主题模式'),
            subtitle: tr('切换浅色、深色或跟随系统'),
            trailing: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: CupertinoSlidingSegmentedControl<String>(
                groupValue: store.themeMode,
                proportionalWidth: true,
                padding: const EdgeInsets.all(3),
                backgroundColor: colors.onSurface.withValues(
                  alpha: dark ? .07 : .06,
                ),
                thumbColor: dark
                    ? Colors.white.withValues(alpha: .14)
                    : Colors.white,
                onValueChanged: (value) {
                  if (value != null && value != store.themeMode) {
                    saveSetting(context, () => store.setThemeMode(value));
                  }
                },
                children: {
                  for (final entry in themeModes.entries)
                    entry.key: modeSegment(entry.key, entry.value),
                },
              ),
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
      ),
      SettingsGroupHeader(tr('主题色')),
      SettingsCard(
        children: [
          SwitchTile(
            title: tr('跟随系统取色'),
            subtitle: scope.systemColorAvailable
                ? tr('使用系统强调色作为应用主题色')
                : tr('本机不支持，使用预设色板'),
            value: following,
            onChanged: scope.systemColorAvailable
                ? (value) => saveSetting(
                    context,
                    () => store.setFollowSystemColor(value),
                  )
                : null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Row(
              children: [
                for (final color in ThemeColor.values)
                  Expanded(
                    child: _DesktopColorSwatch(
                      color: color,
                      selected: !following && store.themeColor == color,
                      onTap: () => saveSetting(
                        context,
                        () => store.setThemeColor(color, usePreset: true),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      SettingsGroupHeader(tr('界面与语言')),
      SettingsCard(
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
        ],
      ),
      SettingsGroupHeader(tr('页面内容')),
      SettingsCard(
        children: [
          SettingsTile(
            title: tr('视频卡片大小'),
            trailing: DesktopSegmentedControl.segments<DesktopCardSize>(
              context,
              keyPrefix: 'desktop-card-size',
              options: {
                DesktopCardSize.small: tr('小'),
                DesktopCardSize.standard: tr('默认'),
                DesktopCardSize.large: tr('大'),
                DesktopCardSize.extraLarge: tr('特大'),
              },
              selected: store.desktopCardSize,
              onSelected: (size) =>
                  saveSetting(context, () => store.setDesktopCardSize(size)),
            ),
          ),
          SwitchTile(
            title: tr('发现页横幅'),
            subtitle: tr('显示继续观看与今日推荐'),
            value: store.exploreBanner,
            onChanged: (value) =>
                saveSetting(context, () => store.setExploreBanner(value)),
          ),
          SwitchTile(
            title: tr('底栏显示历史'),
            subtitle: tr('关闭后仍可在「我的」查看'),
            value: store.historyTab,
            onChanged: (value) =>
                saveSetting(context, () => store.setHistoryTab(value)),
          ),
        ],
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        for (final (index, item) in items.indexed)
          StaggerWave(wave: index, child: item),
      ],
    );
  }
}

Widget _swatchCheck(
  Color swatch,
  bool selected, {
  double? size,
}) => ToggleIconSwitcher(
  child: selected
      ? Icon(
          Icons.check_rounded,
          key: const ValueKey(true),
          size: size,
          color: ThemeData.estimateBrightnessForColor(swatch) == Brightness.dark
              ? Colors.white
              : Colors.black,
        )
      : const SizedBox.shrink(key: ValueKey(false)),
);

class _DesktopColorSwatch extends StatelessWidget {
  const _DesktopColorSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final ThemeColor color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final swatch = Color(color.seed);
    final duration = Motion.of(context, Motion.short);
    final shape = smoothShape(AppRadius.item);
    return Semantics(
      selected: selected,
      button: true,
      label: color.label,
      child: FocusRing(
        radius: AppRadius.item,
        child: AnimatedContainer(
          duration: duration,
          curve: Motion.standard,
          decoration: ShapeDecoration(
            color: selected
                ? colors.primary.withValues(
                    alpha: colors.brightness == Brightness.dark ? .16 : .10,
                  )
                : Colors.transparent,
            shape: shape,
          ),
          child: Material(
            type: MaterialType.transparency,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              customBorder: shape,
              splashFactory: NoSplash.splashFactory,
              overlayColor: AppTheme.overlay(colors.onSurface),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
                child: Column(
                  spacing: 6,
                  children: [
                    AnimatedContainer(
                      duration: duration,
                      curve: Motion.standard,
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: swatch,
                        border: Border.all(
                          color: selected
                              ? colors.onSurface.withValues(alpha: .65)
                              : desktopSettingsBorderColor(colors),
                          width: selected ? 1.5 : 1,
                        ),
                      ),
                      child: _swatchCheck(swatch, selected, size: 15),
                    ),
                    AnimatedDefaultTextStyle(
                      duration: duration,
                      curve: Motion.standard,
                      style: Theme.of(context).textTheme.labelSmall!.copyWith(
                        fontSize: 11.5,
                        color: selected
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                      child: Text(
                        color.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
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
  Widget build(BuildContext context) => _MaterialButton(
    label: label,
    selected: selected,
    onTap: onTap,
    preview: preview,
  );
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
        decoration: ShapeDecoration(
          shape: smoothShape(
            10,
            side: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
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

class _DockSection extends StatefulWidget {
  const _DockSection({required this.store});

  final LocalStore store;

  @override
  State<_DockSection> createState() => _DockSectionState();
}

class _DockSectionState extends State<_DockSection> {
  int _previewIndex = 0;
  double? _draftOpacity;

  void _save(DockPreferences next) {
    saveSetting(context, () => widget.store.setDockPreferences(next));
  }

  Widget _materials(DockPreferences prefs) {
    final floating = prefs.style == DockStyle.floating;
    Widget option(DockMaterial material, String label) => _MaterialButton(
      label: label,
      selected: prefs.material == material,
      onTap: () {
        setState(() => _draftOpacity = null);
        _save(prefs.copyWith(material: material));
      },
    );

    const gap = 8.0;
    return LayoutBuilder(
      builder: (context, constraints) => TweenAnimationBuilder<double>(
        tween: Tween(end: floating ? 1.0 : 0.0),
        duration: Motion.of(context, const Duration(milliseconds: 200)),
        curve: Curves.easeOutCubic,
        builder: (context, visibility, child) => Row(
          children: [
            Expanded(child: option(DockMaterial.solid, tr('纯色'))),
            const SizedBox(width: gap),
            Expanded(child: option(DockMaterial.frosted, tr('磨砂'))),
            if (visibility > 0)
              ClipRect(
                child: Align(
                  widthFactor: visibility,
                  alignment: AlignmentDirectional.centerStart,
                  child: Opacity(opacity: visibility, child: child),
                ),
              ),
          ],
        ),
        child: IgnorePointer(
          ignoring: !floating,
          child: ExcludeFocus(
            excluding: !floating,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: gap),
              child: SizedBox(
                width: (constraints.maxWidth - 2 * gap) / 3,
                child: option(DockMaterial.liquidGlass, tr('液态玻璃')),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.store.dockPreferences;
    final previewPrefs = _draftOpacity == null
        ? prefs
        : prefs.withOpacity(_draftOpacity!);
    final destinations = [
      NavigationDestination(
        icon: const Icon(Icons.explore_outlined),
        selectedIcon: const Icon(Icons.explore),
        label: tr('发现'),
      ),
      NavigationDestination(
        icon: const Icon(Icons.bookmark_border_rounded),
        selectedIcon: const Icon(Icons.bookmark_rounded),
        label: tr('追剧'),
      ),
      if (widget.store.historyTab)
        NavigationDestination(
          icon: const Icon(Icons.history_rounded),
          label: tr('历史'),
        ),
      NavigationDestination(
        icon: const Icon(Icons.person_outline_rounded),
        selectedIcon: const Icon(Icons.person_rounded),
        label: tr('我的'),
      ),
    ];
    final selectedIndex = _previewIndex.clamp(0, destinations.length - 1);

    return _Section(
      title: tr('底栏'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: _DockPreview(
            preferences: previewPrefs,
            destinations: destinations,
            selectedIndex: selectedIndex,
            onSelected: (index) => setState(() => _previewIndex = index),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            spacing: 10,
            children: [
              Expanded(
                child: _Choice(
                  label: tr('悬浮'),
                  selected: prefs.style == DockStyle.floating,
                  onTap: () => _save(prefs.copyWith(style: DockStyle.floating)),
                  preview: const _DockStylePreview(DockStyle.floating),
                ),
              ),
              Expanded(
                child: _Choice(
                  label: tr('传统'),
                  selected: prefs.style == DockStyle.classic,
                  onTap: () => _save(prefs.copyWith(style: DockStyle.classic)),
                  preview: const _DockStylePreview(DockStyle.classic),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
          child: _materials(prefs),
        ),
        SliderTile(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          title: tr('不透明度'),
          value: prefs.opacity,
          min: dockOpacityMin,
          max: dockOpacityMax,
          divisions: 80,
          label: (value) => '${(value * 100).round()}%',
          onPreview: (value) => setState(() => _draftOpacity = value),
          onChanged: (value) => _save(prefs.withOpacity(value)),
        ),
        SwitchTile(
          title: tr('滚动时自动收起底栏'),
          subtitle: tr('向下浏览列表时自动隐藏底栏，关闭后始终固定'),
          value: prefs.autoHide,
          onChanged: (value) => _save(prefs.copyWith(autoHide: value)),
        ),
      ],
    );
  }
}

class _DockPreview extends StatelessWidget {
  const _DockPreview({
    required this.preferences,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final DockPreferences preferences;
  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final cards = [
      (
        const [Color(0xFFFF7A59), Color(0xFFFFB26B)],
        const [Color(0xFF8E3B2E), Color(0xFFB85B3F)],
      ),
      (
        const [Color(0xFF4E89FF), Color(0xFF7FD6FF)],
        const [Color(0xFF284980), Color(0xFF3E6BA3)],
      ),
      (
        const [Color(0xFF56C596), Color(0xFFA7E9AF)],
        const [Color(0xFF29664E), Color(0xFF3B8568)],
      ),
      (
        const [Color(0xFFB36BFF), Color(0xFFFF8EC7)],
        const [Color(0xFF5C338A), Color(0xFF85446C)],
      ),
    ];

    return Container(
      height: 116,
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(
        color: colors.surfaceContainerLow,
        shape: smoothShape(
          AppRadius.item,
          side: BorderSide(color: colors.outlineVariant),
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                for (final palette in cards)
                  Expanded(
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: const RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(10),
                          ),
                        ),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: dark ? palette.$2 : palette.$1,
                        ),
                      ),
                      child: Align(
                        alignment: const Alignment(0, .25),
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 10),
                          height: 8,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: .35),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: NavigationDock(
              preview: true,
              preferences: preferences,
              selectedIndex: selectedIndex,
              onSelected: onSelected,
              destinations: destinations,
            ),
          ),
        ],
      ),
    );
  }
}

class _DockStylePreview extends StatelessWidget {
  const _DockStylePreview(this.style);

  final DockStyle style;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final classic = style == DockStyle.classic;
    return Container(
      height: 54,
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(
        color: colors.surfaceContainerLow,
        shape: smoothShape(10, side: BorderSide(color: colors.outlineVariant)),
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: classic
              ? EdgeInsets.zero
              : const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Container(
            height: 14,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: .28),
              borderRadius: classic ? null : BorderRadius.circular(999),
              border: classic
                  ? Border(
                      top: BorderSide(
                        color: colors.primary.withValues(alpha: .55),
                        width: 1,
                      ),
                    )
                  : Border.all(color: colors.primary.withValues(alpha: .55)),
            ),
          ),
        ),
      ),
    );
  }
}

class _MaterialButton extends StatelessWidget {
  const _MaterialButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.preview,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? preview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final duration = Motion.of(context, Motion.short);
    final compact = preview == null;
    final text = AnimatedDefaultTextStyle(
      duration: duration,
      curve: Motion.standard,
      style: theme.textTheme.labelMedium!.copyWith(
        color: selected ? colors.primary : colors.onSurfaceVariant,
        fontWeight: compact
            ? (selected ? FontWeight.w600 : FontWeight.w500)
            : null,
      ),
      child: Text(
        label,
        maxLines: compact ? 1 : null,
        overflow: compact ? TextOverflow.ellipsis : null,
        textAlign: TextAlign.center,
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: FocusRing(
        radius: AppRadius.item,
        child: AnimatedContainer(
          duration: duration,
          curve: Motion.standard,
          decoration: ShapeDecoration(
            color: selected
                ? colors.accentOn(colors.surfaceContainer)
                : compact
                ? colors.surfaceContainerLow
                : Colors.transparent,
            shape: smoothShape(AppRadius.item),
          ),
          foregroundDecoration: ShapeDecoration(
            shape: smoothShape(
              AppRadius.item,
              side: BorderSide(
                color: selected
                    ? colors.primary
                    : compact
                    ? colors.outlineVariant
                    : Colors.transparent,
                width: selected || !compact ? 1.5 : 1,
              ),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            shape: smoothShape(AppRadius.item),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 5,
                  vertical: 10,
                ),
                child: compact
                    ? text
                    : Column(spacing: 8, children: [preview!, text]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeaderSection extends StatefulWidget {
  const _HeaderSection({required this.store});

  final LocalStore store;

  @override
  State<_HeaderSection> createState() => _HeaderSectionState();
}

class _HeaderSectionState extends State<_HeaderSection> {
  double? _draftOpacity;

  void _save(HeaderPreferences next) {
    saveSetting(context, () => widget.store.setHeaderPreferences(next));
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.store.headerPreferences;
    final previewPrefs = _draftOpacity == null
        ? prefs
        : prefs.copyWith(opacity: _draftOpacity);

    return _Section(
      title: tr('顶栏'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: _HeaderPreview(preferences: previewPrefs),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
          child: Row(
            spacing: 8,
            children: [
              for (final option in const [
                (HeaderStyle.solid, '默认'),
                (HeaderStyle.frostedGradient, '渐变磨砂'),
              ])
                Expanded(
                  child: _MaterialButton(
                    label: tr(option.$2),
                    selected: prefs.style == option.$1,
                    onTap: () {
                      setState(() => _draftOpacity = null);
                      _save(prefs.copyWith(style: option.$1));
                    },
                  ),
                ),
            ],
          ),
        ),
        CollapsibleBar(
          visible: prefs.style == HeaderStyle.frostedGradient,
          child: SliderTile(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            title: tr('不透明度'),
            value: prefs.opacity,
            min: headerOpacityMin,
            max: headerOpacityMax,
            divisions: 80,
            label: (value) => '${(value * 100).round()}%',
            onPreview: (value) => setState(() => _draftOpacity = value),
            onChanged: (value) => _save(prefs.copyWith(opacity: value)),
          ),
        ),
      ],
    );
  }
}

class _HeaderPreview extends StatelessWidget {
  const _HeaderPreview({required this.preferences});

  final HeaderPreferences preferences;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = theme.scaffoldBackgroundColor;
    final dark = colors.brightness == Brightness.dark;
    final frosted = preferences.style == HeaderStyle.frostedGradient;
    final cards = [
      (
        const [Color(0xFFFF7A59), Color(0xFFFFB26B)],
        const [Color(0xFF8E3B2E), Color(0xFFB85B3F)],
      ),
      (
        const [Color(0xFF4E89FF), Color(0xFF7FD6FF)],
        const [Color(0xFF284980), Color(0xFF3E6BA3)],
      ),
      (
        const [Color(0xFF56C596), Color(0xFFA7E9AF)],
        const [Color(0xFF29664E), Color(0xFF3B8568)],
      ),
      (
        const [Color(0xFFB36BFF), Color(0xFFFF8EC7)],
        const [Color(0xFF5C338A), Color(0xFF85446C)],
      ),
    ];

    final bar = SizedBox(
      height: 46,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            Expanded(
              child: Text(
                tr('追剧'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: colors.onSurface,
                ),
              ),
            ),
            Text(
              tr('刷新'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: colors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              tr('编辑'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: colors.primary,
              ),
            ),
          ],
        ),
      ),
    );

    final grid = Padding(
      padding: EdgeInsets.fromLTRB(10, frosted ? 0 : 8, 10, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          for (final palette in cards)
            Expanded(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: frosted
                      ? const RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.vertical(
                            bottom: Radius.circular(10),
                          ),
                        )
                      : smoothShape(10),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: dark ? palette.$2 : palette.$1,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .38),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .28),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    return Container(
      height: 124,
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(
        color: surface,
        shape: smoothShape(
          AppRadius.item,
          side: BorderSide(color: colors.outlineVariant),
        ),
      ),
      child: frosted
          ? Stack(
              fit: StackFit.expand,
              children: [
                grid,
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: FrostedPageHeader(
                    topInset: 0,
                    opacity: preferences.opacity,
                    feather: 18,
                    child: bar,
                  ),
                ),
              ],
            )
          : Column(
              children: [
                ColoredBox(color: surface, child: bar),
                Expanded(child: grid),
              ],
            ),
    );
  }
}
