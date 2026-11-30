import 'dart:ui';

import 'app_language_en.dart';

const appLanguages = {'system': '跟随系统', 'zh': '简体中文', 'en': 'English'};

var _english = false;

bool get englishActive => _english;

Locale get appLocale =>
    _english ? const Locale('en', 'US') : const Locale('zh', 'CN');

bool applyLanguage(String setting) {
  final english = switch (setting) {
    'en' => true,
    'zh' => false,
    _ => PlatformDispatcher.instance.locale.languageCode != 'zh',
  };
  if (english == _english) return false;
  _english = english;
  return true;
}

String tr(String text, [List<Object?> args = const []]) {
  var result = _english ? englishTexts[text] ?? text : text;
  for (var i = 0; i < args.length; i++) {
    result = result.replaceAll('{$i}', '${args[i]}');
  }
  return result;
}
