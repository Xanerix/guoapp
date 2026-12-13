import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../media_controls.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import 'cast_page.dart';
import 'danmaku_settings.dart';
import 'skip_settings.dart';
import 'playback_speed_slider.dart';

(Color, ThemeData)? _darkPlayerTheme;
(Color, ThemeData)? _darkTvPlayerTheme;

ThemeData playerTheme(BuildContext context, {bool television = false}) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.dark) return theme;
  final seed = theme.colorScheme.primary;
  final cached = television ? _darkTvPlayerTheme : _darkPlayerTheme;
  if (cached case (final cachedSeed, final dark) when cachedSeed == seed) {
    return dark;
  }
  final dark = AppTheme.build(seed, Brightness.dark, television: television);
  if (television) {
    _darkTvPlayerTheme = (seed, dark);
  } else {
    _darkPlayerTheme = (seed, dark);
  }
  return dark;
}

Future<void> showPlayerSheet(
  BuildContext context,
  WidgetBuilder builder, {
  bool dark = true,
  bool fitContent = false,
  Color? barrierColor,
}) {
  final theme = dark ? playerTheme(context) : Theme.of(context);
  final height = MediaQuery.sizeOf(context).height * .6;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    barrierColor: barrierColor,
    backgroundColor: theme.colorScheme.surfaceContainerLow,
    constraints: fitContent
        ? BoxConstraints(maxHeight: height)
        : BoxConstraints.tightFor(height: height),
    builder: (context) => Theme(
      data: theme,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: theme.colorScheme.onSurface),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 32,
                height: 4,
                margin: const EdgeInsets.only(top: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurfaceVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Flexible(child: Builder(builder: builder)),
          ],
        ),
      ),
    ),
  );
}

class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      child: Row(spacing: 8, children: children),
    ),
  );
}

const sheetTitle = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);

class DanmakuSettingsSheet extends StatelessWidget {
  const DanmakuSettingsSheet({
    super.key,
    required this.session,
    required this.onFailure,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SheetHeader(
        children: [
          Expanded(child: Text(tr('弹幕设置'), style: sheetTitle)),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
            tooltip: tr('关闭'),
          ),
        ],
      ),
      Expanded(
        child: DanmakuSettingsList(session: session, onFailure: onFailure),
      ),
    ],
  );
}

Future<void> showDanmakuSettingsDrawer(
  BuildContext context, {
  required PlaybackSession session,
  required VoidCallback onFailure,
}) {
  final theme = playerTheme(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: const Color(0x4D000000),
    transitionDuration: Motion.of(context, Motion.long),
    pageBuilder: (context, _, _) {
      final padding = MediaQuery.viewPaddingOf(context);
      return Align(
        alignment: Alignment.centerRight,
        child: Theme(
          data: theme,
          child: Material(
            color: theme.colorScheme.surfaceContainerLow.withValues(alpha: .94),
            elevation: 8,
            child: SizedBox(
              width: math.min(360.0, MediaQuery.sizeOf(context).width),
              height: double.infinity,
              child: Padding(
                padding: EdgeInsets.only(
                  top: math.max(padding.top, 8),
                  right: padding.right,
                  bottom: padding.bottom,
                ),
                child: DanmakuSettingsSheet(
                  session: session,
                  onFailure: onFailure,
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (context, animation, _, child) {
      if (Motion.reduced(context)) return child;
      final curved = CurvedAnimation(
        parent: animation,
        curve: Motion.enter,
        reverseCurve: Motion.exit,
      );
      return SlideTransition(
        position: Tween(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      );
    },
  );
}

class PlaybackSettings extends StatelessWidget {
  const PlaybackSettings({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SheetHeader(
        children: [
          Expanded(child: Text(tr('播放设置'), style: sheetTitle)),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
            tooltip: tr('关闭'),
          ),
        ],
      ),
      Expanded(
        child: PlaybackSettingsList(
          session: session,
          onFailure: onFailure,
          onMiniWindow: onMiniWindow,
          onCast: () {
            final navigator = Navigator.of(context);
            navigator.pop();
            unawaited(startCast(navigator.context, session));
          },
        ),
      ),
    ],
  );
}

class PlaybackSettingsList extends StatelessWidget {
  const PlaybackSettingsList({
    super.key,
    required this.session,
    required this.onFailure,
    this.onMiniWindow,
    required this.onCast,
  });
  final PlaybackSession session;
  final VoidCallback onFailure;
  final VoidCallback? onMiniWindow;
  final VoidCallback onCast;

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final label = TextStyle(fontSize: 14, color: colors.onSurfaceVariant);
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          PlaybackSpeedSlider(
            title: tr('倍速'),
            speed: session.speed,
            onCommit: (speed) => _change(() => session.setSpeed(speed)),
          ),
          const SizedBox(height: 10),
          _PlaybackGroup(
            icon: Icons.high_quality_outlined,
            title: tr('清晰度'),
            choices: [
              if (session.local)
                _Choice(
                  label: session.qualityLabel,
                  selected: true,
                  onSelected: null,
                )
              else
                for (final quality in {...session.qualities, 0})
                  _Choice(
                    label: quality == 0 ? tr('自动') : '${quality}P',
                    selected: quality == session.quality,
                    onSelected: session.ready
                        ? () => _change(() => session.setQuality(quality))
                        : null,
                  ),
            ],
          ),
          if (!session.audio)
            _PlaybackGroup(
              icon: Icons.aspect_ratio_rounded,
              title: tr('画面比例'),
              choices: [
                for (final fit in VideoFit.values)
                  _Choice(
                    label: fit.label,
                    selected: fit == session.videoFit,
                    onSelected: () => _change(() => session.setVideoFit(fit)),
                  ),
              ],
            ),
          _PlaybackGroup(
            icon: Icons.bedtime_outlined,
            title: sleepTimerLabel(session),
            choices: [
              for (final choice in sleepChoices)
                _Choice(
                  label: choice.label,
                  selected: choice.selected(session),
                  onSelected: () => choice.apply(session),
                ),
            ],
          ),
          const Divider(height: 1),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(top: 4, bottom: 8),
            shape: const Border(),
            collapsedShape: const Border(),
            leading: Icon(
              Icons.double_arrow_rounded,
              color: session.skipRange.enabled ? colors.primary : null,
            ),
            title: Text(tr('跳过片头片尾')),
            subtitle: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: session.skipRange.enabled
                    ? Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: .16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          skipRangeSummary(session.skipRange),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: colors.primary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      )
                    : Text(
                        tr('未设置'),
                        style: TextStyle(fontSize: 12, color: label.color),
                      ),
              ),
            ),
            children: [
              SkipSettingsPanel(session: session, onFailure: onFailure),
            ],
          ),
          if (session.danmakuSupported) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('弹幕')),
              value: session.danmakuEnabled,
              onChanged: (_) => _change(session.toggleDanmaku),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              shape: const Border(),
              collapsedShape: const Border(),
              leading: const Icon(Icons.text_fields_rounded),
              title: Text(tr('弹幕样式')),
              subtitle: Text(
                tr('字号、颜色、透明度、合并与显示区域'),
                style: TextStyle(fontSize: 12, color: label.color),
              ),
              children: [
                DanmakuSettings(
                  session: session,
                  onFailure: onFailure,
                  dense: true,
                ),
              ],
            ),
          ],
          if (MediaControls.backgroundToggleSupported ||
              !AppScope.of(context).television) ...[
            if (!session.danmakuSupported) const SizedBox(height: 8),
            if (MediaControls.backgroundToggleSupported)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('后台播放')),
                subtitle: Text(
                  Platform.isAndroid || Platform.isIOS
                      ? tr('离开应用或锁屏后继续播放')
                      : tr('最小化后继续播放'),
                  style: TextStyle(fontSize: 12, color: label.color),
                ),
                value: session.backgroundPlayback,
                onChanged: (value) =>
                    _change(() => session.setBackgroundPlayback(value)),
              ),
            if (!AppScope.of(context).television)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('退出播放页后继续播放')),
                subtitle: Text(
                  tr('播放中返回主界面时继续播放'),
                  style: TextStyle(fontSize: 12, color: label.color),
                ),
                value: session.keepPlayingOnExit,
                onChanged: (value) =>
                    _change(() => session.setKeepPlayingOnExit(value)),
              ),
          ],
          if (onMiniWindow case final onMiniWindow?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.picture_in_picture_alt_rounded),
              title: Text(tr('小窗播放')),
              onTap: onMiniWindow,
            ),
          if (castSupported)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cast_rounded),
              title: Text(tr('投屏')),
              onTap: onCast,
            ),
        ],
      );
    },
  );
}

typedef SleepChoice = ({
  String label,
  bool Function(PlaybackSession) selected,
  void Function(PlaybackSession) apply,
});

final List<SleepChoice> sleepChoices = [
  (
    label: tr('关闭'),
    selected: (session) =>
        session.sleepMinutes == 0 && !session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(),
  ),
  (
    label: tr('播完本集'),
    selected: (session) => session.sleepAtEpisodeEnd,
    apply: (session) => session.setSleepTimer(episodeEnd: true),
  ),
  for (final minutes in const [15, 30, 60, 90])
    (
      label: tr('{0} 分钟', [minutes]),
      selected: (session) => session.sleepMinutes == minutes,
      apply: (session) => session.setSleepTimer(minutes: minutes),
    ),
];

String sleepTimerLabel(PlaybackSession session) {
  if (session.sleepAtEpisodeEnd) return tr('定时停止 · 本集播完后暂停');
  final at = session.sleepAt;
  if (at == null) return tr('定时停止');
  final time =
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
  return tr('定时停止 · {0} 暂停', [time]);
}

class _PlaybackGroup extends StatelessWidget {
  const _PlaybackGroup({
    required this.icon,
    required this.title,
    required this.choices,
  });

  final IconData icon;
  final String title;
  final List<_Choice> choices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 9,
        children: [
          Row(
            spacing: 8,
            children: [
              Icon(icon, size: 19, color: colors.primary),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.titleSmall),
                ),
              ),
            ],
          ),
          LayoutBuilder(
            builder: (context, box) {
              const gap = 8.0;
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final minimum = (englishActive ? 86.0 : 64.0) * scale;
              final capacity = ((box.maxWidth + gap) / (minimum + gap))
                  .floor()
                  .clamp(1, 4);
              final rows = (choices.length / capacity).ceil();
              final columns = (choices.length / rows).ceil();
              final width = (box.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final choice in choices)
                    SizedBox(width: width, child: choice),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onSelected,
  });
  final String label;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = selected ? colors.onPrimary : colors.onSurface;
    return Semantics(
      selected: selected,
      button: true,
      enabled: onSelected != null,
      child: Material(
        color: selected ? colors.primary : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        animationDuration: Duration.zero,
        child: InkWell(
          onTap: onSelected,
          overlayColor: AppTheme.overlay(foreground),
          child: Container(
            constraints: const BoxConstraints(minHeight: 42),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
            alignment: Alignment.center,
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: onSelected == null && !selected
                    ? colors.onSurfaceVariant
                    : foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
