import 'package:flutter/material.dart';

import '../app_scope.dart';

final _labelWidths = <String, double>{};

bool labelFits(BuildContext context, String text, double width) {
  final television = AppScope.of(context).television;
  final scaler = MediaQuery.textScalerOf(context);
  final key = '${television ? 1 : 0}\u0000${scaler.scale(12)}\u0000$text';
  final measured = _labelWidths[key];
  if (measured != null) return measured <= width - 4;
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
  final naturalWidth = painter.width;
  painter.dispose();
  if (_labelWidths.length >= 4096) _labelWidths.clear();
  _labelWidths[key] = naturalWidth;
  return naturalWidth <= width - 4;
}
