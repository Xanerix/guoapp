import 'dart:async';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_language.dart';
import '../widgets/contained_slider.dart';

final _opacity = ValueNotifier(100);

void _setOpacity(int percent) {
  if (_opacity.value == percent) return;
  _opacity.value = percent;
  unawaited(windowManager.setOpacity(percent / 100));
}

void resetWindowOpacity() => _setOpacity(100);

class WindowOpacitySlider extends StatelessWidget {
  const WindowOpacitySlider({super.key, this.onDragging});

  final ValueChanged<bool>? onDragging;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 44,
    height: 156,
    child: ValueListenableBuilder(
      valueListenable: _opacity,
      builder: (context, percent, _) => Column(
        children: [
          Tooltip(
            message: tr('恢复默认'),
            child: TextButton(
              onPressed: resetWindowOpacity,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                fixedSize: const Size(44, 24),
                minimumSize: Size.zero,
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              child: FittedBox(fit: BoxFit.scaleDown, child: Text('$percent%')),
            ),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: -1,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: Colors.white,
                  thumbColor: Colors.white,
                  inactiveTrackColor: Colors.white.withValues(alpha: .25),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: ContainedSlider(
                  slider: Slider(
                    value: percent.toDouble(),
                    min: 10,
                    max: 100,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    semanticFormatterCallback: (value) =>
                        tr('窗口不透明度 {0}%', [value.round()]),
                    onChangeStart: (_) => onDragging?.call(true),
                    onChanged: (value) => _setOpacity(value.round()),
                    onChangeEnd: (_) => onDragging?.call(false),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
