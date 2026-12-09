import 'package:flutter/material.dart';

import '../app_scope.dart';

final _labels = <String, bool>{};

bool labelFits(BuildContext context, String text, double width) {
  final television = AppScope.of(context).television;
  final scaler = MediaQuery.textScalerOf(context);
  final key =
      '${television ? 1 : 0}\u0000${scaler.scale(12)}\u0000$width\u0000$text';
  final known = _labels[key];
  if (known != null) return known;
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: DefaultTextStyle.of(context).style.copyWith(
        fontSize: television ? 13 : 12,
        height: 1.3,
      ),
    ),
    textScaler: scaler,
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  final fits = painter.width <= width - 4;
  painter.dispose();
  if (_labels.length >= 4096) _labels.clear();
  return _labels[key] = fits;
}
