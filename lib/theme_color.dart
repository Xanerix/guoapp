import 'app_language.dart';

enum ThemeColor {
  white('白色', 0xFFFFFFFF),
  orange('暖橙', 0xFFFF664F),
  rose('玫红', 0xFFC25485),
  amber('琥珀', 0xFFB37000),
  teal('青绿', 0xFF009C84),
  blue('海蓝', 0xFF0089D0),
  indigo('靛蓝', 0xFF2563EB),
  violet('蓝紫', 0xFF7970D5);

  const ThemeColor(this._label, this.seed);
  final String _label;
  String get label => tr(_label);
  final int seed;

  static ThemeColor? byName(Object? name) =>
      values.where((color) => color.name == name).firstOrNull;
}
