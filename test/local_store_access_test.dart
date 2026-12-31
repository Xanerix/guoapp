import 'dart:convert';

import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

Map<String, Object> _viewer(List<String> sources) => {
  'profiles': jsonEncode([
    LocalProfile(
      id: 'default',
      name: '管理员',
      admin: true,
      salt: '0' * 32,
      pinHash: '1' * 64,
    ).toJson(),
    LocalProfile(
      id: 'viewer',
      name: '访客',
      sources: sources,
      download: false,
    ).toJson(),
  ]),
  'activeProfile': 'viewer',
};

Future<LocalStore> _withVisitor() async {
  final store = await openStore();
  await store.saveProfile(
    id: 'default',
    name: '管理员',
    sources: [],
    download: true,
    pin: 'abcdef12',
  );
  await store.saveProfile(name: '访客', sources: ['hongguo'], download: false);
  return store;
}

void main() {
  final hongguo = drama('1', title: '红果剧');
  final huangdou = drama('2', source: 'huangdou', title: '黄豆剧');

  test(
    'conversion limits use device defaults and persist locally for all profiles',
    () async {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final store = await openStore();
      expect(store.conversionConcurrency, 2);
      final tv = await LocalStore.open(
        store.preferences,
        store.files,
        television: true,
      );
      addTearDown(tv.dispose);
      expect(tv.conversionConcurrency, 1);
      await store.setConversionConcurrency(9);
      expect((await restartStore(store)).conversionConcurrency, 4);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final desktop = await openStore();
      expect(desktop.conversionConcurrency, 3);
      await desktop.setConversionConcurrency(0);
      expect(desktop.conversionConcurrency, 1);
      await desktop.setConversionConcurrency(10);
      await desktop.saveProfile(
        name: '访客',
        sources: ['hongguo'],
        download: true,
      );
      await desktop.switchProfile(
        desktop.profiles.firstWhere((p) => !p.admin).id,
      );
      expect(desktop.conversionConcurrency, 8);
      await expectLater(desktop.setConversionConcurrency(1), throwsStateError);
      expect(desktop.conversionConcurrency, 8);
    },
  );

  group('profiles', () {
    test('users can be added and switched without an admin password', () async {
      final store = await openStore();
      await store.saveProfile(
        name: '访客',
        sources: ['hongguo'],
        download: false,
      );
      expect(store.profiles, hasLength(2));
      expect(store.forceLogin, isFalse);

      final visitor = store.profiles.firstWhere((profile) => !profile.admin);
      await store.switchProfile(visitor.id);
      expect(store.profile.id, visitor.id);
      await store.switchProfile('default');
      expect(store.profile.id, 'default');

      final restarted = await restartStore(store);
      expect(restarted.locked, isFalse);
      expect(restarted.profiles, hasLength(2));

      await restarted.setForceLogin(true);
      final prompted = await restartStore(restarted);
      expect(prompted.locked, isTrue);
      await prompted.switchProfile(visitor.id);
      expect(prompted.locked, isFalse);

      await prompted.switchProfile('default');
      await prompted.saveProfile(
        id: 'default',
        name: '管理员',
        sources: [],
        download: true,
        pin: 'abcdef12',
      );
      expect(prompted.adminProtected, isTrue);
      expect(
        jsonEncode(await prompted.files.dump()),
        isNot(contains('abcdef12')),
      );
      await prompted.saveProfile(
        id: 'default',
        name: '管理员',
        sources: [],
        download: true,
        pin: '',
      );
      expect(prompted.adminProtected, isFalse);
    });

    test('each user sees only their own records and sources', () async {
      final store = await _withVisitor();
      await store.toggleFavorite(hongguo);
      final visitor = store.profiles.firstWhere((profile) => !profile.admin);
      await store.switchProfile(visitor.id);

      expect(store.favorites, isEmpty);
      expect(store.sources.map((site) => site.id), ['hongguo']);
      expect(store.canDownload, isFalse);
      await store.toggleFavorite(huangdou);
      expect(store.favorites, isEmpty);
      await expectLater(
        store.setSourceEnabled('hongguo', false),
        throwsStateError,
      );
      await expectLater(store.setSourceOrder(['hongguo']), throwsStateError);

      await expectLater(
        store.switchProfile('default', pin: 'wrong'),
        throwsStateError,
      );
      expect(store.profile.id, visitor.id);
      await store.switchProfile('default', pin: 'abcdef12');
      expect(store.favorites.single.id, hongguo.id);
    });

    test('a protected administrator is locked after restart', () async {
      final store = await _withVisitor();
      expect(store.forceLogin, isTrue);

      final restarted = await restartStore(store);
      expect(restarted.locked, isTrue);
      expect(restarted.sources, isEmpty);
      expect(restarted.canDownload, isFalse);
      await restarted.switchProfile('default', pin: 'abcdef12');
      expect(restarted.canDownload, isTrue);
      await restarted.setForceLogin(false);

      final unlocked = await restartStore(restarted);
      expect(unlocked.locked, isFalse);
      unlocked.lock();
      expect(unlocked.locked, isTrue);
    });

    test('repeated wrong passwords pause further attempts', () async {
      final store = await _withVisitor();
      store.lock();
      for (var attempt = 0; attempt < 3; attempt++) {
        await expectLater(
          store.switchProfile('default', pin: 'wrong'),
          throwsA(
            isA<StateError>().having((e) => e.message, 'message', '密码不正确'),
          ),
        );
      }
      await expectLater(
        store.switchProfile('default', pin: 'abcdef12'),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', contains('频繁')),
        ),
      );
      expect(store.locked, isTrue);
    });

    test('browse permission persists and rejects invalid values', () async {
      final store = await _withVisitor();
      await store.saveProfile(
        name: '孩子',
        sources: ['hongguo'],
        download: false,
        browse: false,
      );
      final child = store.profiles.firstWhere(
        (profile) => profile.name == '孩子',
      );
      expect(child.browse, isFalse);
      expect(store.canBrowse, isTrue);

      await store.switchProfile(child.id);
      expect(store.canBrowse, isFalse);
      expect(store.allowsSource('hongguo'), isTrue);

      await store.switchProfile('default', pin: 'abcdef12');
      await store.setForceLogin(false);
      await store.switchProfile(child.id);
      final restarted = await restartStore(store);
      expect(restarted.profile.id, child.id);
      expect(restarted.canBrowse, isFalse);

      expect(
        () => LocalProfile.fromJson({
          'id': 'child',
          'name': '孩子',
          'admin': false,
          'sources': ['hongguo'],
          'browse': 'no',
        }),
        throwsFormatException,
      );
      expect(
        LocalProfile.fromJson({
          'id': 'legacy',
          'name': '旧配置',
          'admin': false,
          'sources': ['hongguo'],
        }).browse,
        isTrue,
      );
    });

    test('admin can manage follows for other users', () async {
      final store = await _withVisitor();
      final visitor = store.profiles.firstWhere((profile) => !profile.admin);
      expect(store.canManageOtherFollows, isTrue);
      expect(await store.profilesFollowing(hongguo.id), isEmpty);

      await store.setFavoriteForProfile(visitor.id, hongguo, following: true);
      expect(await store.profilesFollowing(hongguo.id), {visitor.id});
      expect(store.favorites, isEmpty);

      await expectLater(
        store.setFavoriteForProfile(visitor.id, huangdou, following: true),
        throwsStateError,
      );

      await store.switchProfile(visitor.id);
      expect(store.canManageOtherFollows, isFalse);
      expect(store.favorites.single.id, hongguo.id);
      expect(store.following(hongguo.id), isNotNull);
      await expectLater(store.profilesFollowing(hongguo.id), throwsStateError);

      await store.switchProfile('default', pin: 'abcdef12');
      await store.setFavoriteForProfile(visitor.id, hongguo, following: false);
      expect(await store.profilesFollowing(hongguo.id), isEmpty);

      await store.switchProfile(visitor.id);
      expect(store.favorites, isEmpty);
    });
  });

  group('sources', () {
    test('available sources start switched on', () async {
      final store = await openStore();
      expect(
        store.sources.map((site) => site.id),
        SourceSite.values.map((site) => site.id),
      );
    });

    test('switches persist and follow the build edition', () async {
      final store = await openStore();
      await store.setSourceEnabled('hongguo', false);
      if (allSourcesEnabled) {
        await store.setSourceEnabled('dsd', true);
      } else {
        await expectLater(
          store.setSourceEnabled('dsd', true),
          throwsStateError,
        );
      }

      final restarted = await restartStore(store);
      expect(restarted.allowsSource('hongguo'), isFalse);
      expect(restarted.allowsSource('dsd'), allSourcesEnabled);
      expect(restarted.source, allSourcesEnabled ? 'hanxiaoquan' : '');
    });

    for (final source in ['huangdou', 'dsd']) {
      test('a restored $source user keeps identity across editions', () async {
        final store = await openStore({
          ..._viewer([source]),
          'sourceSwitches': jsonEncode({source: true}),
          'profile.viewer.source': source,
        });
        expect(store.configurationError, isNull);
        expect(store.profile.id, 'viewer');
        expect(store.profile.sources, [source]);
        expect(store.allowsSource(source), allSourcesEnabled);
        expect(store.allowsSource('hongguo'), isFalse);
        expect(store.source, allSourcesEnabled ? source : '');
      });
    }
  });

  test('installed sources match the source list', () {
    expect(
      SourceSite.values.map((site) => site.id),
      allSourcesEnabled
          ? SourceSite.allValues.map((site) => site.id)
          : ['hongguo'],
    );
    expect(SourceSite.isKnown('dsd'), isTrue);
    expect(SourceSite.isAvailable('dsd'), allSourcesEnabled);
  });
}
