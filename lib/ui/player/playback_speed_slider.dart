import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../playback_preferences.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_page_header.dart';

class PlaybackSpeedSlider extends StatefulWidget {
  const PlaybackSpeedSlider({
    super.key,
    required this.title,
    required this.speed,
    required this.onCommit,
  });

  final String title;
  final double speed;
  final Future<void> Function(double) onCommit;

  @override
  State<PlaybackSpeedSlider> createState() => _PlaybackSpeedSliderState();
}

class _PlaybackSpeedSliderState extends State<PlaybackSpeedSlider> {
  double? _preview;
  int _revision = 0;

  void _show(double value) {
    _revision++;
    setState(() => _preview = snapPlaybackSpeed(value));
  }

  Future<void> _commit(double value) async {
    _show(value);
    final revision = _revision;
    try {
      await widget.onCommit(_preview!);
    } finally {
      if (mounted && revision == _revision) setState(() => _preview = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final dark = colors.brightness == Brightness.dark;
    final speed = _preview ?? widget.speed;
    return Column(
      children: [
        Row(
          spacing: 8,
          children: [
            if (!desktop)
              Icon(Icons.speed_rounded, size: 19, color: colors.primary),
            Expanded(
              child: Text(
                widget.title,
                style: desktop
                    ? theme.textTheme.titleSmall?.copyWith(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      )
                    : theme.textTheme.titleSmall,
              ),
            ),
            if (desktop)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: ShapeDecoration(
                  color: (dark ? Colors.white : Colors.black).withValues(
                    alpha: dark ? .07 : .05,
                  ),
                  shape: smoothShape(7),
                ),
                child: Text(
                  '$speed×',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 12.5,
                    color: colors.onSurface,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              )
            else
              Text(
                '$speed×',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.primary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            if (desktop)
              Tooltip(
                message: tr('恢复原速'),
                child: DesktopToolbarButton(
                  onPressed: speed == 1 ? null : () => _commit(1),
                  horizontalPadding: 0,
                  color: speed == 1
                      ? colors.onSurfaceVariant.withValues(alpha: .35)
                      : colors.onSurfaceVariant,
                  child: const Icon(Icons.restart_alt_rounded, size: 17),
                ),
              )
            else
              IconButton(
                tooltip: tr('恢复原速'),
                onPressed: speed == 1 ? null : () => _commit(1),
                icon: const Icon(Icons.restart_alt_rounded, size: 20),
              ),
          ],
        ),
        Row(
          children: [
            Text(
              '$minPlaybackSpeed×',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  tickMarkShape: SliderTickMarkShape.noTickMark,
                  trackHeight: desktop ? 4 : 5,
                  inactiveTrackColor: desktop
                      ? (dark ? Colors.white : Colors.black).withValues(
                          alpha: dark ? .12 : .10,
                        )
                      : colors.outlineVariant,
                  overlayColor: desktop
                      ? colors.primary.withValues(alpha: .14)
                      : null,
                  thumbShape: RoundSliderThumbShape(
                    enabledThumbRadius: desktop ? 7 : 8,
                  ),
                  overlayShape: RoundSliderOverlayShape(
                    overlayRadius: desktop ? 13 : 16,
                  ),
                ),
                child: Semantics(
                  label: widget.title,
                  child: Slider(
                    key: const ValueKey('playback-speed-slider'),
                    min: minPlaybackSpeed,
                    max: maxPlaybackSpeed,
                    divisions:
                        ((maxPlaybackSpeed - minPlaybackSpeed) *
                                playbackStepsPerUnit)
                            .round(),
                    value: speed,
                    semanticFormatterCallback: (value) =>
                        tr('{0} 倍速', [snapPlaybackSpeed(value)]),
                    onChanged: _show,
                    onChangeEnd: _commit,
                  ),
                ),
              ),
            ),
            Text('$maxPlaybackSpeed×', style: theme.textTheme.bodySmall),
          ],
        ),
      ],
    );
  }
}
