import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/app_theme.dart';
import 'contained_slider.dart';

class SliderTile extends StatefulWidget {
  const SliderTile({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.onPreview,
    this.subtitle,
    this.divisions,
    this.label,
    this.padding = const EdgeInsets.fromLTRB(0, 10, 0, 6),
  });

  final String title;
  final String? subtitle;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double value)? label;
  final ValueChanged<double> onChanged;
  final ValueChanged<double?>? onPreview;
  final EdgeInsetsGeometry padding;

  @override
  State<SliderTile> createState() => _SliderTileState();
}

class _SliderTileState extends State<SliderTile> {
  double? _draft;
  bool _dragging = false;

  @override
  void didUpdateWidget(SliderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging) _draft = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final dark = colors.brightness == Brightness.dark;
    final value = _draft ?? widget.value;
    final valueText = widget.label?.call(value) ?? '${(value * 100).round()}%';
    final label = desktop
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: ShapeDecoration(
              color: (dark ? Colors.white : Colors.black).withValues(
                alpha: dark ? .07 : .05,
              ),
              shape: smoothShape(7),
            ),
            child: Text(
              valueText,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 12.5,
                color: colors.onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          )
        : Text(
            valueText,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      widget.title,
                      style: desktop
                          ? theme.textTheme.titleSmall?.copyWith(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w500,
                            )
                          : theme.textTheme.bodyLarge,
                    ),
                    if (widget.subtitle case final subtitle?)
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: desktop ? 12.5 : null,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              label,
            ],
          ),
          SizedBox(
            height: desktop ? 34 : 40,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                tickMarkShape: desktop ? SliderTickMarkShape.noTickMark : null,
                inactiveTrackColor: desktop
                    ? (dark ? Colors.white : Colors.black).withValues(
                        alpha: dark ? .12 : .10,
                      )
                    : null,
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
              child: MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(navigationMode: NavigationMode.directional),
                child: ContainedSlider(
                  slider: Slider(
                    value: value.clamp(widget.min, widget.max),
                    min: widget.min,
                    max: widget.max,
                    divisions: widget.divisions,
                    label: widget.label?.call(value),
                    semanticFormatterCallback: widget.label,
                    onChangeStart: (_) => _dragging = true,
                    onChanged: (next) {
                      setState(() => _draft = next);
                      widget.onPreview?.call(next);
                    },
                    onChangeEnd: (next) {
                      _dragging = false;
                      widget.onPreview?.call(null);
                      if (next == widget.value) {
                        setState(() => _draft = null);
                      } else {
                        widget.onChanged(next);
                      }
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
