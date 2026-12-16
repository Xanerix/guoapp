import 'dart:convert';

import 'package:duanju_app/dock_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DockPreferences', () {
    test(
      'defaults match expected style, material and per-material opacities',
      () {
        const prefs = DockPreferences();
        expect(prefs.style, DockStyle.floating);
        expect(prefs.material, DockMaterial.liquidGlass);
        expect(prefs.autoHide, isTrue);
        expect(prefs.solidOpacity, dockDefaultSolidOpacity);
        expect(prefs.frostedOpacity, dockDefaultFrostedOpacity);
        expect(prefs.liquidGlassOpacity, dockDefaultLiquidGlassOpacity);
        expect(prefs.opacity, dockDefaultLiquidGlassOpacity);
      },
    );

    test('styles remember their materials and share opacity by material', () {
      const initial = DockPreferences();
      final classic = initial.copyWith(style: DockStyle.classic);
      expect(classic.material, DockMaterial.frosted);
      expect(classic.copyWith(material: DockMaterial.liquidGlass), classic);

      final solid = classic
          .copyWith(material: DockMaterial.solid)
          .withOpacity(.6);
      final floating = solid.copyWith(style: DockStyle.floating);
      expect(floating.material, DockMaterial.liquidGlass);
      expect(floating.opacity, dockDefaultLiquidGlassOpacity);
      expect(floating.copyWith(material: DockMaterial.solid).opacity, .6);
      final changed = floating.copyWith(material: DockMaterial.frosted);
      final restored = DockPreferences.fromJson(changed.toJson());
      expect(restored.material, DockMaterial.frosted);
      expect(
        restored.copyWith(style: DockStyle.classic).material,
        DockMaterial.solid,
      );
    });

    test(
      'legacy backups migrate the active style and keep glass floating only',
      () {
        const legacy = {'style': 'classic', 'material': 'liquidGlass'};
        expect(DockPreferences.isValidBackupJson(legacy), isTrue);
        final migrated = DockPreferences.fromJson(legacy);
        expect(migrated.material, DockMaterial.frosted);
        expect(migrated.floatingMaterial, DockMaterial.liquidGlass);
        expect(migrated.toJson()['material'], 'frosted');
        for (final style in DockStyle.values) {
          final prefs = DockPreferences.fromJson({
            'style': style.name,
            'material': 'solid',
          });
          expect(prefs.material, DockMaterial.solid);
          expect(
            prefs,
            const DockPreferences().copyWith(
              style: style,
              material: DockMaterial.solid,
            ),
          );
        }
      },
    );

    test('withOpacity updates target material independently and clamps', () {
      const initial = DockPreferences();
      final updatedFrosted = initial.withOpacity(0.55, DockMaterial.frosted);
      expect(updatedFrosted.frostedOpacity, 0.55);
      expect(updatedFrosted.solidOpacity, dockDefaultSolidOpacity);
      expect(updatedFrosted.liquidGlassOpacity, dockDefaultLiquidGlassOpacity);

      final clampedLow = updatedFrosted.withOpacity(0.05, DockMaterial.solid);
      final clampedHigh = clampedLow.withOpacity(1.5, DockMaterial.liquidGlass);
      expect(clampedHigh.solidOpacity, dockOpacityMin);
      expect(clampedHigh.frostedOpacity, 0.55);
      expect(clampedHigh.liquidGlassOpacity, dockOpacityMax);
    });

    test('fromJson tolerates missing, invalid and non-finite fields', () {
      final parsed = DockPreferences.fromJson({
        'style': 'unknown',
        'material': 123,
        'autoHide': 'yes',
        'solidOpacity': double.nan,
        'frostedOpacity': 0.01,
        'liquidGlassOpacity': 2.0,
      });
      expect(parsed.style, DockStyle.floating);
      expect(parsed.material, DockMaterial.liquidGlass);
      expect(parsed.autoHide, isTrue);
      expect(parsed.solidOpacity, dockDefaultSolidOpacity);
      expect(parsed.frostedOpacity, dockOpacityMin);
      expect(parsed.liquidGlassOpacity, dockOpacityMax);
    });

    test('isValidBackupJson accepts valid data and rejects invalid fields', () {
      expect(
        DockPreferences.isValidBackupJson(const DockPreferences().toJson()),
        isTrue,
      );
      expect(DockPreferences.isValidBackupJson({'style': 'classic'}), isTrue);
      expect(DockPreferences.isValidBackupJson('not-a-map'), isFalse);
      expect(DockPreferences.isValidBackupJson({'style': 'pill'}), isFalse);
      expect(DockPreferences.isValidBackupJson({'material': 'wood'}), isFalse);
      expect(
        DockPreferences.isValidBackupJson({'floatingMaterial': 'wood'}),
        isFalse,
      );
      expect(
        DockPreferences.isValidBackupJson({'classicMaterial': 'liquidGlass'}),
        isFalse,
      );
      expect(DockPreferences.isValidBackupJson({'autoHide': 1}), isFalse);
      expect(
        DockPreferences.isValidBackupJson({
          'frostedOpacity': dockOpacityMin - 0.01,
        }),
        isFalse,
      );
      expect(
        DockPreferences.isValidBackupJson({
          'liquidGlassOpacity': dockOpacityMax + 0.01,
        }),
        isFalse,
      );
      expect(
        DockPreferences.isValidBackupJson({'solidOpacity': '1.0'}),
        isFalse,
      );
    });
  });

  group('LocalStore dock preferences', () {
    test(
      'persists changes, emits appConfig and supports backup roundtrip',
      () async {
        final store = await openStore(const {}, null, temporaryFiles());
        expect(store.dockPreferences, const DockPreferences());

        var configNotifications = 0;
        store.appConfig.addListener(() => configNotifications++);

        const custom = DockPreferences(
          style: DockStyle.classic,
          floatingMaterial: DockMaterial.frosted,
          classicMaterial: DockMaterial.solid,
          autoHide: false,
          solidOpacity: 0.9,
          frostedOpacity: 0.65,
          liquidGlassOpacity: 0.5,
        );
        await store.setDockPreferences(custom);
        expect(store.dockPreferences, custom);
        expect(configNotifications, 1);

        final restarted = await restartStore(store);
        expect(restarted.dockPreferences, custom);

        final exported = await restarted.exportBackup();
        final decoded = jsonDecode(exported) as Map<String, dynamic>;
        expect(decoded['dock'], custom.toJson());

        await restarted.setDockPreferences(const DockPreferences());
        expect(restarted.dockPreferences, const DockPreferences());

        await restarted.importBackup(exported);
        expect(restarted.dockPreferences, custom);

        final legacy = jsonDecode(exported) as Map<String, dynamic>
          ..remove('dock');
        await restarted.importBackup(jsonEncode(legacy));
        expect(restarted.dockPreferences, custom);

        final invalid = jsonDecode(exported) as Map<String, dynamic>;
        invalid['dock'] = {'style': 'invalid-style'};
        await expectLater(
          restarted.importBackup(jsonEncode(invalid)),
          throwsFormatException,
        );
      },
    );
  });
}
