import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';

class PlayerDanmakuButton extends StatelessWidget {
  const PlayerDanmakuButton({
    super.key,
    required this.onPressed,
    this.size = 48,
  });

  final VoidCallback onPressed;
  final double size;

  static bool available(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.android &&
      AppScope.formFactorOf(context) == FormFactor.phone;

  @override
  Widget build(BuildContext context) => IconButton(
    onPressed: onPressed,
    icon: const Icon(Icons.tune_rounded),
    color: Colors.white,
    tooltip: tr('弹幕设置'),
    style: IconButton.styleFrom(
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
    ),
  );
}
