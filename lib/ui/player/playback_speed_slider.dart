import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../playback_preferences.dart';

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
    final speed = _preview ?? widget.speed;
    return Column(
      children: [
        Row(
          spacing: 8,
          children: [
            Icon(Icons.speed_rounded, size: 19, color: colors.primary),
            Expanded(
              child: Text(widget.title, style: theme.textTheme.titleSmall),
            ),
            Text(
              '$speed×',
              style: theme.textTheme.titleMedium?.copyWith(
                color: colors.primary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            IconButton(
              tooltip: tr('恢复原速'),
              onPressed: speed == 1 ? null : () => _commit(1),
              icon: const Icon(Icons.restart_alt_rounded, size: 20),
            ),
          ],
        ),
        Row(
          children: [
            Text('$minPlaybackSpeed×', style: theme.textTheme.bodySmall),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  tickMarkShape: SliderTickMarkShape.noTickMark,
                  trackHeight: 5,
                  inactiveTrackColor: colors.outlineVariant,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 8,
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
