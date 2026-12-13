import 'app_language.dart';

enum PageAnimation {
  nonlinear('非线性滑动'),
  fadeSlide('左右滑动'),
  fade('淡入淡出'),
  none('关闭');

  const PageAnimation(this._label);
  static const defaultMode = fadeSlide;

  final String _label;
  String get label => tr(_label);
}
