import 'dart:convert';

import 'package:duanju_app/header_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HeaderPreferences', () {
    test('defaults match frostedGradient style and default opacity', () {
      const prefs = HeaderPreferences();
      expect(prefs.style, HeaderStyle.frostedGradient);
      expect(prefs.opacity, headerDefaultOpacity);
    });

    test('copyWith updates style and clamps opacity', () {
      const initial = HeaderPreferences();
      final updated = initial.copyWith(
        style: HeaderStyle.solid,
        opacity: 0.55,
      );
      expect(updated.style, HeaderStyle.solid);
      expect(updated.opacity, 0.55);

      final clampedLow = updated.copyWith(opacity: 0.05);
      final clampedHigh = clampedLow.copyWith(opacity: 1.5);
      expect(clampedLow.opacity, headerOpacityMin);
      expect(clampedHigh.opacity, headerOpacityMax);
    });

    test('fromJson tolerates missing, invalid and non-finite fields', () {
      final parsed = HeaderPreferences.fromJson({
        'style': 'unknown',
        'opacity': double.nan,
      });
      expect(parsed.style, HeaderStyle.frostedGradient);
      expect(parsed.opacity, headerDefaultOpacity);

      final low = HeaderPreferences.fromJson({'opacity': 0.01});
      final high = HeaderPreferences.fromJson({'opacity': 2.0});
      expect(low.opacity, headerOpacityMin);
      expect(high.opacity, headerOpacityMax);
    });

    test('isValidBackupJson accepts valid data and rejects invalid fields', () {
      expect(
        HeaderPreferences.isValidBackupJson(const HeaderPreferences().toJson()),
        isTrue,
      );
      expect(
        HeaderPreferences.isValidBackupJson({'style': 'solid'}),
        isTrue,
      );
      expect(HeaderPreferences.isValidBackupJson('not-a-map'), isFalse);
      expect(
        HeaderPreferences.isValidBackupJson({'style': 'glass'}),
        isFalse,
      );
      expect(
        HeaderPreferences.isValidBackupJson({
          'opacity': headerOpacityMin - 0.01,
        }),
        isFalse,
      );
      expect(
        HeaderPreferences.isValidBackupJson({
          'opacity': headerOpacityMax + 0.01,
        }),
        isFalse,
      );
      expect(
        HeaderPreferences.isValidBackupJson({'opacity': '0.8'}),
        isFalse,
      );
    });
  });

  group('LocalStore header preferences', () {
    test('persists changes, emits appConfig and supports backup roundtrip', () async {
      final store = await openStore(const {}, null, temporaryFiles());
      expect(store.headerPreferences, const HeaderPreferences());

      var configNotifications = 0;
      store.appConfig.addListener(() => configNotifications++);

      const custom = HeaderPreferences(
        style: HeaderStyle.solid,
        opacity: 0.62,
      );
      await store.setHeaderPreferences(custom);
      expect(store.headerPreferences, custom);
      expect(configNotifications, 1);

      final restarted = await restartStore(store);
      expect(restarted.headerPreferences, custom);

      final exported = await restarted.exportBackup();
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      expect(decoded['header'], custom.toJson());

      await restarted.setHeaderPreferences(const HeaderPreferences());
      expect(restarted.headerPreferences, const HeaderPreferences());

      await restarted.importBackup(exported);
      expect(restarted.headerPreferences, custom);

      final legacy = jsonDecode(exported) as Map<String, dynamic>
        ..remove('header');
      await restarted.importBackup(jsonEncode(legacy));
      expect(restarted.headerPreferences, custom);

      final invalid = jsonDecode(exported) as Map<String, dynamic>;
      invalid['header'] = {'style': 'invalid-style'};
      await expectLater(
        restarted.importBackup(jsonEncode(invalid)),
        throwsFormatException,
      );
    });
  });
}
