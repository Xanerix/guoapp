import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/app_language_en.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => applyLanguage('zh'));

  test('chinese keeps the source text and fills arguments', () {
    applyLanguage('zh');
    expect(tr('第 {0} 集', [3]), '第 3 集');
    expect(appLocale.languageCode, 'zh');
  });

  test('english translates known text and falls back to the source', () {
    applyLanguage('en');
    expect(tr('第 {0} 集', [3]), 'Episode 3');
    expect(
      tr('看到第 {0} 集 / 共 {1} 集', [2, 10]),
      'Watched to ep. 2 / 10 episodes',
    );
    expect(tr('来自站源的分类'), '来自站源的分类');
    expect(appLocale.languageCode, 'en');
  });

  test('switching reports whether the language changed', () {
    applyLanguage('zh');
    expect(applyLanguage('en'), isTrue);
    expect(applyLanguage('en'), isFalse);
    expect(applyLanguage('zh'), isTrue);
  });

  test('english texts keep every placeholder they use', () {
    final placeholder = RegExp(r'\{\d+\}');
    for (final MapEntry(:key, :value) in englishTexts.entries) {
      final source = placeholder.allMatches(key).map((m) => m[0]).toSet();
      final target = placeholder.allMatches(value).map((m) => m[0]).toSet();
      expect(source.containsAll(target), isTrue, reason: key);
    }
  });
}
