import 'dart:io';

import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/app_language_en.dart';
import 'package:duanju_app/desktop_player_bindings.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/theme_color.dart';
import 'package:duanju_app/watch_history.dart';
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

  test('default admin follows language without renaming saved profiles', () {
    final legacy = const LocalProfile.defaultAdmin().toJson()
      ..remove('useDefaultName');
    final admin = LocalProfile.fromJson(legacy);
    final custom = LocalProfile.fromJson({...legacy, 'name': '家长'});
    final viewer = LocalProfile.fromJson({
      ...legacy,
      'admin': false,
      'id': 'viewer',
    });
    final renamed = LocalProfile.fromJson({...legacy, 'useDefaultName': false});
    applyLanguage('en');
    expect(admin.name, 'Admin');
    expect(admin.toJson()['name'], '管理员');
    expect(custom.name, '家长');
    expect(viewer.name, '管理员');
    expect(renamed.name, '管理员');
    applyLanguage('zh');
    expect(admin.name, '管理员');
    expect(LocalProfile.fromJson({...legacy, 'name': 'Admin'}).name, '管理员');
  });

  test(
    'category labels follow language and keep source identifiers and names',
    () {
      const dramas = CatalogCategory('short_play', '短剧');
      const other = CatalogCategory('listen', '原声');
      applyLanguage('en');
      expect(CatalogCategory.all.label, 'All');
      expect(dramas.label, 'Short dramas');
      expect(dramas.name, '短剧');
      expect(dramas.id, 'short_play');
      expect(other.label, '原声');
      expect(const CatalogCategory('listen', '听书').label, 'Audiobooks');
      expect(const CatalogCategory('novel', '小说').label, 'Novels');
      applyLanguage('zh');
      expect(dramas.label, '短剧');
    },
  );

  test('dynamic option labels have English translations', () {
    applyLanguage('en');
    final labels = [
      for (final item in ThemeColor.values) item.label,
      for (final item in PlayerInputAction.values) item.label,
      for (final item in PlayerPointerInput.values) item.label,
      for (final item in DanmakuCoverage.values) item.label,
      for (final item in DanmakuMerge.values) item.label,
      for (final item in VideoFit.values) item.label,
      for (final item in WatchPeriod.values) item.label,
    ];
    expect(labels.where(RegExp(r'[㐀-鿿]').hasMatch), isEmpty);
  });

  test('all literal Chinese tr keys have English translations', () {
    final calls = RegExp(
      r'''\btr\(\s*(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")\s*[,)]''',
    );
    final chinese = RegExp(r'[㐀-鿿，、；：]');
    final missing = <String, String>{};
    final entries = Directory(
      'lib',
    ).listSync(recursive: true, followLinks: false);
    for (final file in entries.whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final match in calls.allMatches(source)) {
        final key = (match[1] ?? match[2]!).replaceAllMapped(
          RegExp(r'''\\([nrt'"\\$])'''),
          (escape) => switch (escape[1]) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            _ => escape[1]!,
          },
        );
        if (!chinese.hasMatch(key)) continue;
        if (englishTexts[key]?.trim().isNotEmpty != true) {
          final line = source.substring(0, match.start).split('\n').length;
          missing[key] = '${file.path}:$line';
        }
      }
    }
    expect(missing, isEmpty, reason: '${missing.length} missing translations');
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
