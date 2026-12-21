import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_skip_range.dart';
import '../../playback_session.dart';
import '../theme/app_theme.dart';
import 'player_surface.dart';

String skipRangeSummary(DramaSkipRange range) {
  if (range.isEmpty) return tr('未设置');
  if (range.introSeconds > 0 && range.outroSeconds > 0) {
    return tr('片头 {0} · 片尾 {1}', [
      formatSkipClock(range.introSeconds),
      formatSkipClock(range.outroSeconds),
    ]);
  }
  if (range.introSeconds > 0) {
    return tr('片头 {0}', [formatSkipClock(range.introSeconds)]);
  }
  return tr('片尾 {0}', [formatSkipClock(range.outroSeconds)]);
}

({double intro, double outro}) skipTrackFractions(
  DramaSkipRange range,
  Duration duration,
) {
  final total = duration.inSeconds;
  if (total <= 0) return (intro: 0.0, outro: 0.0);
  final introSec = effectiveIntroSeconds(
    introSeconds: range.introSeconds,
    durationSeconds: total,
  );
  final trigger = outroTriggerSeconds(
    introSeconds: range.introSeconds,
    outroSeconds: range.outroSeconds,
    durationSeconds: total,
  );
  return (
    intro: introSec > 0 ? (introSec / total).clamp(0.0, 1.0) : 0.0,
    outro: trigger != null ? ((total - trigger) / total).clamp(0.0, 1.0) : 0.0,
  );
}

class SkipProgressTrackShape extends RoundedRectSliderTrackShape {
  const SkipProgressTrackShape({
    this.introFraction = 0,
    this.outroFraction = 0,
    this.markerColor,
  });

  final double introFraction;
  final double outroFraction;
  final Color? markerColor;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
    if (introFraction <= 0 && outroFraction <= 0) return;
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (rect.width <= 0 || rect.height <= 0) return;
    final base =
        markerColor ??
        (sliderTheme.activeTrackColor ?? Colors.white).withValues(alpha: .48);
    final paint = Paint()..color = base;
    final tickPaint = Paint()..color = Colors.white.withValues(alpha: .9);
    final radius = Radius.circular(rect.height / 2);
    final tickHeight = rect.height + 4;
    final tickTop = rect.center.dy - tickHeight / 2;
    if (introFraction > 0) {
      final width = (rect.width * introFraction.clamp(0.0, 1.0)).clamp(
        0.0,
        rect.width,
      );
      if (width > 0) {
        context.canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(rect.left, rect.top, width, rect.height),
            radius,
          ),
          paint,
        );
        context.canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(rect.left + width - 1, tickTop, 2, tickHeight),
            const Radius.circular(1),
          ),
          tickPaint,
        );
      }
    }
    if (outroFraction > 0) {
      final width = (rect.width * outroFraction.clamp(0.0, 1.0)).clamp(
        0.0,
        rect.width,
      );
      if (width > 0) {
        final start = rect.right - width;
        context.canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(start, rect.top, width, rect.height),
            radius,
          ),
          paint,
        );
        context.canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(start - 1, tickTop, 2, tickHeight),
            const Radius.circular(1),
          ),
          tickPaint,
        );
      }
    }
  }
}

class SkipTimelineBar extends StatelessWidget {
  const SkipTimelineBar({
    super.key,
    required this.range,
    required this.position,
    required this.duration,
    this.height = 6,
  });

  final DramaSkipRange range;
  final Duration position;
  final Duration duration;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final totalMs = duration.inMilliseconds;
    final progress = totalMs > 0
        ? (position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final fractions = skipTrackFractions(range, duration);
    final introColor = colors.primary;
    final outroColor = colors.tertiary;
    final ink = colors.onSurface;
    return SizedBox(
      height: height + 6,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final introWidth = width * fractions.intro;
          final outroWidth = width * fractions.outro;
          final markerX = width * progress;
          final radius = BorderRadius.circular(height / 2);
          return Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.centerLeft,
            children: [
              Container(
                height: height,
                decoration: BoxDecoration(
                  color: ink.withValues(alpha: .14),
                  borderRadius: radius,
                ),
              ),
              if (totalMs > 0 && progress > 0)
                Container(
                  width: markerX,
                  height: height,
                  decoration: BoxDecoration(
                    color: ink.withValues(alpha: .28),
                    borderRadius: radius,
                  ),
                ),
              if (introWidth > 0)
                Positioned(
                  left: 0,
                  width: introWidth.clamp(4.0, width),
                  child: Container(
                    height: height,
                    decoration: BoxDecoration(
                      color: introColor.withValues(alpha: .88),
                      borderRadius: BorderRadius.horizontal(
                        left: Radius.circular(height / 2),
                        right: Radius.circular(
                          fractions.intro >= 1 ? height / 2 : 2,
                        ),
                      ),
                    ),
                  ),
                ),
              if (outroWidth > 0)
                Positioned(
                  right: 0,
                  width: outroWidth.clamp(4.0, width),
                  child: Container(
                    height: height,
                    decoration: BoxDecoration(
                      color: outroColor.withValues(alpha: .88),
                      borderRadius: BorderRadius.horizontal(
                        left: Radius.circular(
                          fractions.outro >= 1 ? height / 2 : 2,
                        ),
                        right: Radius.circular(height / 2),
                      ),
                    ),
                  ),
                ),
              if (totalMs > 0)
                Positioned(
                  left: (markerX - 1.5).clamp(
                    0.0,
                    (width - 3).clamp(0.0, width),
                  ),
                  child: Container(
                    width: 3,
                    height: height + 6,
                    decoration: BoxDecoration(
                      color: ink,
                      borderRadius: BorderRadius.circular(1.5),
                      boxShadow: const [
                        BoxShadow(color: Color(0x66000000), blurRadius: 3),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class SkipSettingsList extends StatelessWidget {
  const SkipSettingsList({
    super.key,
    required this.session,
    required this.onFailure,
    this.onFeedback,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;
  final ValueChanged<String>? onFeedback;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
    children: [
      SkipSettingsPanel(
        session: session,
        onFailure: onFailure,
        onFeedback: onFeedback,
      ),
    ],
  );
}

class SkipSettingsPanel extends StatelessWidget {
  const SkipSettingsPanel({
    super.key,
    required this.session,
    required this.onFailure,
    this.overlay = false,
    this.desktopMenu = false,
    this.onFeedback,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;
  final bool overlay;
  final bool desktopMenu;
  final ValueChanged<String>? onFeedback;

  Future<void> _apply(Future<void> Function() change, [String? message]) async {
    try {
      await change();
      if (message != null) onFeedback?.call(message);
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => PlaybackProgressBuilder(
      player: session.player,
      listenBuffer: false,
      minInterval: const Duration(milliseconds: 500),
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        final state = session.player.state;
        final duration = state.duration;
        final totalSeconds = duration.inSeconds;
        final hasDuration = totalSeconds > 0;
        final range = session.skipRange;
        final introEffective = effectiveIntroSeconds(
          introSeconds: range.introSeconds,
          durationSeconds: totalSeconds,
        );
        final outroTrigger = outroTriggerSeconds(
          introSeconds: range.introSeconds,
          outroSeconds: range.outroSeconds,
          durationSeconds: totalSeconds,
        );
        final introIgnored =
            hasDuration && range.introSeconds > 0 && introEffective == 0;
        final outroIgnored =
            hasDuration && range.outroSeconds > 0 && outroTrigger == null;
        final currentIntro = session.captureIntroSeconds();
        final currentOutro = session.captureOutroSeconds();
        final cardColor = overlay
            ? Colors.white.withValues(alpha: .07)
            : colors.surfaceContainerHigh.withValues(alpha: .72);
        final muted = colors.onSurfaceVariant;
        const divider = Divider(height: 1, thickness: 1, color: Colors.white12);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: overlay ? 8 : 10,
          children: [
            _TimelinePreview(
              range: range,
              position: state.position,
              duration: duration,
              introEffective: introEffective,
              outroTrigger: outroTrigger,
              introIgnored: introIgnored,
              outroIgnored: outroIgnored,
              cardColor: desktopMenu ? null : cardColor,
            ),
            _SkipCard(
              desktopMenu: desktopMenu,
              icon: Icons.first_page_rounded,
              accent: colors.primary,
              title: tr('跳过片头'),
              seconds: range.introSeconds,
              detail: introIgnored
                  ? tr('当前集较短，片头跳过暂不生效')
                  : range.introSeconds > 0
                  ? tr('每集从 {0} 开始播放', [formatSkipClock(range.introSeconds)])
                  : null,
              warning: introIgnored,
              captureLabel: session.ready
                  ? tr('设为 {0}', [formatSkipClock(currentIntro)])
                  : tr('设为当前'),
              canCapture: session.ready,
              cardColor: cardColor,
              onStep: (delta) => _apply(
                () => session.setIntroSeconds(
                  session.skipRange.introSeconds + delta,
                ),
              ),
              onCapture: () {
                final seconds = session.captureIntroSeconds();
                _apply(
                  () => session.setIntroSeconds(seconds),
                  seconds > 0
                      ? tr('已设片头 {0}', [formatSkipClock(seconds)])
                      : tr('已关闭跳过片头'),
                );
              },
              onClear: () =>
                  _apply(() => session.setIntroSeconds(0), tr('已关闭跳过片头')),
            ),
            if (desktopMenu) divider,
            _SkipCard(
              desktopMenu: desktopMenu,
              icon: Icons.last_page_rounded,
              accent: desktopMenu ? colors.primary : colors.tertiary,
              title: tr('跳过片尾'),
              seconds: range.outroSeconds,
              detail: outroIgnored
                  ? tr('剩余正片不足，片尾跳过暂不生效')
                  : outroTrigger != null
                  ? tr('播至 {0} 自动下一集', [formatSkipClock(outroTrigger)])
                  : range.outroSeconds > 0
                  ? tr('按距结尾时长计算')
                  : null,
              warning: outroIgnored,
              captureLabel: session.ready && currentOutro != null
                  ? tr('设为 {0}', [formatSkipClock(currentOutro)])
                  : tr('设为当前'),
              canCapture: session.ready && hasDuration,
              cardColor: cardColor,
              onStep: (delta) => _apply(
                () => session.setOutroSeconds(
                  session.skipRange.outroSeconds + delta,
                ),
              ),
              onCapture: () {
                final seconds = session.captureOutroSeconds();
                if (seconds == null) return;
                _apply(
                  () => session.setOutroSeconds(seconds),
                  seconds > 0
                      ? tr('已设片尾 {0}', [formatSkipClock(seconds)])
                      : tr('已关闭跳过片尾'),
                );
              },
              onClear: () =>
                  _apply(() => session.setOutroSeconds(0), tr('已关闭跳过片尾')),
            ),
            if (desktopMenu) divider,
            Row(
              children: [
                if (desktopMenu) const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr('仅对当前剧集生效'),
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ),
                if (desktopMenu)
                  TextButton(
                    style: _menuButtonStyle(colors.primary),
                    onPressed: range.enabled
                        ? () => _apply(session.clearSkipRange, tr('已关闭跳过片头片尾'))
                        : null,
                    child: Text(tr('重置全部')),
                  )
                else if (range.enabled)
                  TextButton.icon(
                    onPressed: () =>
                        _apply(session.clearSkipRange, tr('已关闭跳过片头片尾')),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 28),
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    icon: const Icon(Icons.restart_alt_rounded, size: 15),
                    label: Text(tr('重置全部')),
                  ),
              ],
            ),
          ],
        );
      },
    ),
  );
}

class _TimelinePreview extends StatelessWidget {
  const _TimelinePreview({
    required this.range,
    required this.position,
    required this.duration,
    required this.introEffective,
    required this.outroTrigger,
    required this.introIgnored,
    required this.outroIgnored,
    required this.cardColor,
  });

  final DramaSkipRange range;
  final Duration position;
  final Duration duration;
  final int introEffective;
  final int? outroTrigger;
  final bool introIgnored;
  final bool outroIgnored;
  final Color? cardColor;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final total = duration.inSeconds;
    final hasDuration = total > 0;
    final caption = TextStyle(
      fontSize: 11,
      color: colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final contentEnd = outroTrigger ?? total;
    final contentLength = hasDuration ? (contentEnd - introEffective) : 0;
    final showMainSpan =
        hasDuration &&
        (introEffective > 0 || outroTrigger != null) &&
        contentLength > 0;
    return Container(
      padding: cardColor == null
          ? const EdgeInsets.fromLTRB(8, 6, 8, 0)
          : const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          SkipTimelineBar(range: range, position: position, duration: duration),
          Row(
            children: [
              Text(
                introEffective > 0 ? formatSkipClock(introEffective) : '00:00',
                style: caption.copyWith(
                  color: introEffective > 0
                      ? colors.primary
                      : colors.onSurfaceVariant,
                  fontWeight: introEffective > 0
                      ? FontWeight.w600
                      : FontWeight.w400,
                ),
              ),
              Expanded(
                child: Text(
                  !hasDuration
                      ? tr('等待读取本集时长')
                      : showMainSpan
                      ? tr('正片 {0}', [formatSkipClock(contentLength)])
                      : formatClock(position),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: caption.copyWith(
                    color: introIgnored || outroIgnored
                        ? colors.error
                        : colors.onSurfaceVariant,
                  ),
                ),
              ),
              Text(
                outroTrigger != null
                    ? formatSkipClock(outroTrigger!)
                    : formatClock(duration),
                style: caption.copyWith(
                  color: outroTrigger != null
                      ? colors.tertiary
                      : colors.onSurfaceVariant,
                  fontWeight: outroTrigger != null
                      ? FontWeight.w600
                      : FontWeight.w400,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

ButtonStyle _menuButtonStyle(Color color) =>
    TextButton.styleFrom(
      foregroundColor: color,
      disabledForegroundColor: Colors.white38,
      minimumSize: const Size(36, 36),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      shape: smoothShape(8),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      splashFactory: NoSplash.splashFactory,
      textStyle: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    ).copyWith(
      overlayColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.pressed)) return Colors.white24;
        if (states.contains(WidgetState.focused) ||
            states.contains(WidgetState.hovered)) {
          return Colors.white.withValues(alpha: .14);
        }
        return null;
      }),
    );

class _SkipCard extends StatelessWidget {
  const _SkipCard({
    required this.desktopMenu,
    required this.icon,
    required this.accent,
    required this.title,
    required this.seconds,
    required this.detail,
    required this.warning,
    required this.captureLabel,
    required this.canCapture,
    required this.cardColor,
    required this.onStep,
    required this.onCapture,
    required this.onClear,
  });

  final bool desktopMenu;
  final IconData icon;
  final Color accent;
  final String title;
  final int seconds;
  final String? detail;
  final bool warning;
  final String captureLabel;
  final bool canCapture;
  final Color cardColor;
  final ValueChanged<int> onStep;
  final VoidCallback onCapture;
  final VoidCallback onClear;

  Widget _desktopSection(ColorScheme colors) {
    final active = seconds > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text.rich(
                TextSpan(
                  text: '$title  ',
                  children: [
                    TextSpan(
                      text: active ? formatSkipClock(seconds) : tr('关闭'),
                      style: TextStyle(
                        color: active ? accent : colors.onSurfaceVariant,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: Colors.white,
                ),
              ),
            ),
            TextButton(
              style: _menuButtonStyle(accent),
              onPressed: canCapture ? onCapture : null,
              child: Text(captureLabel),
            ),
          ],
        ),
        Row(
          children: [
            for (final delta in const [-15, -5, 5, 15])
              _RepeatStepButton(
                desktopMenu: true,
                label: '${delta > 0 ? '+' : ''}${delta}s',
                enabled: delta < 0 ? active : seconds < dramaSkipMaxSeconds,
                onStep: () => onStep(delta),
              ),
            Tooltip(
              message: '${tr('清除')} · $title',
              child: TextButton(
                style: _menuButtonStyle(Colors.white),
                onPressed: active ? onClear : null,
                child: const Icon(Icons.close_rounded, size: 17),
              ),
            ),
          ],
        ),
        if (warning && detail != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
            child: Text(
              detail!,
              style: TextStyle(fontSize: 12, color: colors.error),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (desktopMenu) return _desktopSection(colors);
    final active = seconds > 0;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(12),
        border: active
            ? Border.all(color: accent.withValues(alpha: .36))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Row(
                  spacing: 6,
                  children: [
                    Icon(
                      icon,
                      size: 17,
                      color: active ? accent : colors.onSurfaceVariant,
                    ),
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? accent.withValues(alpha: .18)
                            : colors.onSurface.withValues(alpha: .08),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        active ? formatSkipClock(seconds) : tr('关闭'),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: active
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: active ? accent : colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _CapturePill(
                label: captureLabel,
                accent: accent,
                onPressed: canCapture ? onCapture : null,
              ),
            ],
          ),
          if (detail case final detail?)
            Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: warning ? colors.error : colors.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          Row(
            spacing: 6,
            children: [
              Expanded(
                child: Container(
                  height: 30,
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: .07),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Row(
                    children: [
                      _RepeatStepButton(
                        label: '-15s',
                        enabled: seconds > 0,
                        onStep: () => onStep(-15),
                      ),
                      _StepDivider(),
                      _RepeatStepButton(
                        label: '-5s',
                        enabled: seconds > 0,
                        onStep: () => onStep(-5),
                      ),
                      _StepDivider(),
                      _RepeatStepButton(
                        label: '+5s',
                        enabled: seconds < dramaSkipMaxSeconds,
                        onStep: () => onStep(5),
                      ),
                      _StepDivider(),
                      _RepeatStepButton(
                        label: '+15s',
                        enabled: seconds < dramaSkipMaxSeconds,
                        onStep: () => onStep(15),
                      ),
                    ],
                  ),
                ),
              ),
              if (active)
                Tooltip(
                  message: tr('清除'),
                  child: Material(
                    color: colors.onSurface.withValues(alpha: .08),
                    borderRadius: BorderRadius.circular(8),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onClear,
                      child: const SizedBox(
                        width: 30,
                        height: 30,
                        child: Icon(Icons.close_rounded, size: 16),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CapturePill extends StatelessWidget {
  const _CapturePill({
    required this.label,
    required this.accent,
    required this.onPressed,
  });

  final String label;
  final Color accent;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    return Material(
      color: enabled
          ? accent.withValues(alpha: .2)
          : colors.onSurface.withValues(alpha: .06),
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Icon(
                Icons.my_location_rounded,
                size: 13,
                color: enabled
                    ? accent
                    : colors.onSurfaceVariant.withValues(alpha: .5),
              ),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: enabled
                      ? accent
                      : colors.onSurfaceVariant.withValues(alpha: .5),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StepDivider extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: 14,
    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .1),
  );
}

class _RepeatStepButton extends StatefulWidget {
  const _RepeatStepButton({
    required this.label,
    required this.enabled,
    required this.onStep,
    this.desktopMenu = false,
  });

  final bool desktopMenu;
  final String label;
  final bool enabled;
  final VoidCallback onStep;

  @override
  State<_RepeatStepButton> createState() => _RepeatStepButtonState();
}

class _RepeatStepButtonState extends State<_RepeatStepButton> {
  Timer? _timer;

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void _fire() {
    if (!widget.enabled) {
      _stop();
      return;
    }
    unawaited(HapticFeedback.selectionClick());
    widget.onStep();
  }

  void _startRepeat() {
    if (!widget.enabled) return;
    _stop();
    _fire();
    _timer = Timer.periodic(const Duration(milliseconds: 180), (_) => _fire());
  }

  @override
  void didUpdateWidget(_RepeatStepButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _stop();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPressStart: widget.enabled ? (_) => _startRepeat() : null,
        onLongPressEnd: (_) => _stop(),
        onLongPressCancel: _stop,
        child: widget.desktopMenu
            ? TextButton(
                style: _menuButtonStyle(Colors.white).copyWith(
                  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                ),
                onPressed: widget.enabled ? _fire : null,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(widget.label),
                ),
              )
            : InkWell(
                onTap: widget.enabled ? _fire : null,
                child: Center(
                  child: Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: widget.enabled
                          ? colors.onSurface
                          : colors.onSurfaceVariant.withValues(alpha: .38),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}
