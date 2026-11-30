import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/app_language_en.dart';
import 'package:duanju_app/models.dart';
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
    expect(['a', 'b'].join(tr('、')), 'a, b');
    expect(['a', 'b'].join(tr('；')), 'a; b');
    expect(appLocale.languageCode, 'en');
  });

  test('switching reports whether the language changed', () {
    applyLanguage('zh');
    expect(languageSetting, 'zh');
    expect(applyLanguage('en'), isTrue);
    expect(languageSetting, 'en');
    expect(applyLanguage('en'), isFalse);
    expect(applyLanguage('zh'), isTrue);
    expect(languageSetting, 'zh');
  });

  test('placeholder substitution does not re-expand argument text', () {
    applyLanguage('en');
    expect(
      tr('{0} 集未能导出：{1}', ['{1}', 'disk full']),
      '{1} episodes couldn\'t be exported: disk full',
    );
  });

  test('english fallback episode title is not treated as a named episode', () {
    applyLanguage('en');
    final episode = Episode(const {'id': '1', 'currentEpisode': 3}, 3);
    expect(episode.title, 'Ep. 3');
    expect(episode.named, isFalse);
    expect(episode.label, 'Episode 3');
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
