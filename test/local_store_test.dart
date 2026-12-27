import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/drama_skip_range.dart';
import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_snapshot.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_preferences.dart';
import 'package:duanju_app/theme_color.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _FailingFiles extends LocalFiles {
  _FailingFiles(super.root);
  String failure = '';
  int writes = 0;
  final flushes = <bool>[];
  bool unreadable = false;

  @override
  Future<List<int>> load(File file) {
    if (unreadable) throw const FileSystemException('读取失败');
    return super.load(file);
  }

  @override
  Future<void> persist(File file, List<int> content, {bool flush = true}) async {
    writes++;
    flushes.add(flush);
    switch (failure) {
      case 'throw':
        throw const FileSystemException('写入失败');
      case 'after':
        await super.persist(file, content, flush: flush);
        throw const FileSystemException('写入后确认失败');
    }
    return super.persist(file, content, flush: flush);
  }
}

File _file(LocalStore store, String name) =>
    File(path.join(store.files.root.path, name));

Object? _read(LocalStore store, String name) =>
    jsonDecode(_file(store, name).readAsStringSync());

Future<LocalStore> _open([Map<String, Object> initial = const {}]) =>
    openStore(initial, null, temporaryFiles());

String _snapshot(Map<String, Object> values) => jsonEncode({
  'version': 1,
  'values': {
    'profiles': jsonEncode([
      const LocalProfile(id: 'default', name: '管理员', admin: true).toJson(),
    ]),
    ...values,
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final first = drama('1', title: '旧资料');
  final second = drama('2', title: '新资料');

  test(
    'unrelated preferences keep library views, permission changes rebuild them',
    () async {
      final store = await openStore();
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first));
      final favorites = store.favorites;
      final history = store.history;
      final sources = store.sources;
      final revision = store.libraryRevision;
      await store.setThemeMode('dark');
      await store.setPlayerWide(true);
      await store.setPlaybackPreferences(const PlaybackPreferences(speed: 2));
      await store.rememberSearch('新剧');
      expect(store.favorites, same(favorites));
      expect(store.history, same(history));
      expect(store.sources, same(sources));
      expect(store.libraryRevision, revision);
      expect(store.playbackPreferences.speed, 2);
      await store.setSourceEnabled(first.source, false);
      expect(store.libraryRevision, greaterThan(revision));
      expect(store.favorites, isEmpty);
      expect(store.history, isEmpty);
      expect(store.sources.any((source) => source.id == first.source), isFalse);
      await store.setSourceEnabled(first.source, true);
      expect(store.favorites.single.id, first.id);
      expect(store.history.single.drama.id, first.id);
    },
  );

  group('migration', () {
    test('a v1 snapshot and standalone settings move into files', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'favorites': jsonEncode([first.toJson()]),
          'history': jsonEncode([watching(first, episode: 3).toJson()]),
          'followStates': jsonEncode({
            first.id: {'knownEpisodes': 90, 'readEpisodes': 80},
          }),
          'playback': jsonEncode(const PlaybackPreferences(speed: 2).toJson()),
          'recentSearches': jsonEncode(['剧名']),
          'source': 'hongguo',
          'displayMode': 'pad',
          'themeMode': 'dark',
          'autoExport': true,
          'hideVip': false,
          'mediaHistory': '{}',
          'catalogView': '{}',
        }),
        'themeColor': 'teal',
        'followSystemColor': false,
        'checkUpdates': false,
        'sideBarExpanded': false,
        'followChecks.default': jsonEncode({
          first.id: [1000, 2],
        }),
        'seriesCandidates.default': '[]',
        'plugin_secret': 'not-ours',
      });
      expect(store.configurationError, isNull);
      expect(store.favorites.single.id, first.id);
      expect(store.watched(first.id)?.episode, 3);
      expect(store.following(first.id)?.newEpisodes, 10);
      expect(store.followChecks[first.id]?.failures, 2);
      expect(store.playbackPreferences.speed, 2);
      expect(store.recentSearches, ['剧名']);
      expect(store.source, 'hongguo');
      expect(store.displayMode, 'pad');
      expect(store.themeMode, 'dark');
      expect(store.themeColor, ThemeColor.teal);
      expect(store.followSystemColor, isFalse);
      expect(store.autoExport, isTrue);
      expect(store.checkUpdates, isFalse);
      expect(store.sideBarExpanded, isFalse);

      expect(store.preferences.getKeys(), {'sideBarExpanded', 'plugin_secret'});
      final settings = await store.files.read('users/default/settings.json');
      expect(settings, isNot(contains('hideVip')));
      expect(settings, isNot(contains('catalogView')));
      expect(
        _file(store, 'users/default/mediaHistory.json').existsSync(),
        false,
      );

      final restarted = await restartStore(store);
      expect(restarted.favorites.single.id, first.id);
      expect(restarted.watched(first.id)?.episode, 3);
      expect(restarted.themeColor, ThemeColor.teal);
      expect(restarted.autoExport, isTrue);
    });

    test('standalone auto export overrides an older snapshot value', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({'autoExport': true}),
        'autoExport': false,
      });
      expect(store.configurationError, isNull);
      expect((await restartStore(store)).autoExport, isFalse);
    });

    test('records saved before the snapshot move into files', () async {
      final store = await _open({
        'favorites': jsonEncode([first.toJson()]),
        'history': jsonEncode([watching(first, episode: 3).toJson()]),
        'themeMode': 'dark',
        'autoExport': true,
        'plugin_secret': 'not-ours',
      });
      expect(store.configurationError, isNull);
      expect(store.favorites.single.id, first.id);
      expect(store.watched(first.id)?.episode, 3);
      expect(store.themeMode, 'dark');
      expect(store.autoExport, isTrue);
      expect(store.preferences.getKeys(), {'plugin_secret'});

      await store.toggleFavorite(second);
      final restarted = await restartStore(store);
      expect(restarted.favorites.map((item) => item.id), [second.id, first.id]);
      expect(restarted.watched(first.id)?.episode, 3);
    });

    test('values written by other versions fall back to defaults', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'displayMode': 'standard',
          'themeMode': 'sepia',
          'sourceSwitches': 'not json',
          'sourceGateEnabled': false,
          'sourceGateHash': '',
        }),
        'themeColor': 'unknown',
        'miniWindow': '1,2',
      });
      expect(store.configurationError, isNull);
      expect(store.miniWindow, isNull);
      expect(store.playbackPreferences.autoPictureInPicture, isFalse);
      expect(store.displayMode, 'auto');
      expect(store.themeMode, 'system');
      expect(store.themeColor, ThemeColor.orange);
      expect(store.sourceEnabled('hongguo'), isTrue);
      expect(store.sourceEnabled('huangdou'), isTrue);
    });

    for (final (name, records) in [
      (
        'an unknown snapshot field',
        {
          LocalSnapshot.storageKey: _snapshot({
            'favorites': jsonEncode([first.toJson()]),
            'newerFeature': 'on',
          }),
        },
      ),
      (
        'unreadable profiles',
        {
          'profiles': 'broken-json',
          'favorites': jsonEncode([first.toJson()]),
        },
      ),
      (
        'an invalid profile',
        {
          'profiles': jsonEncode([
            {
              'id': 'default',
              'name': '管理员',
              'admin': true,
              'sources': [],
              'salt': 'bad',
            },
          ]),
          'favorites': jsonEncode([first.toJson()]),
        },
      ),
    ]) {
      test('$name locks access and keeps the raw records', () async {
        final store = await _open(records);
        expect(store.configurationError, isNotNull);
        expect(store.locked, isTrue);
        expect(store.canDownload, isFalse);
        expect(store.favorites, isEmpty);
        expect(store.sources, isEmpty);
        await expectLater(store.switchProfile('default'), throwsStateError);
        await store.toggleFavorite(second);

        for (final entry in records.entries) {
          expect(store.preferences.get(entry.key), entry.value);
        }
        expect(await store.exportRecoveryData(), contains('旧资料'));
        expect(await store.files.exists(), isFalse);
      });
    }
  });

  group('files', () {
    test('a broken record file is set aside and the rest loads', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first, position: 15));
      for (final name in ['history.json', 'history.json.bak']) {
        _file(store, 'users/default/$name').writeAsStringSync('{broken');
      }

      final restarted = await restartStore(store);
      expect(restarted.configurationError, isNull);
      expect(restarted.history, isEmpty);
      expect(restarted.favorites.single.id, first.id);
      expect(
        _file(restarted, 'users/default/history.json.corrupt').existsSync(),
        isTrue,
      );
    });

    test('a broken file falls back to its previous version', () async {
      final store = await _open();
      await store.saveWatch(watching(first, position: 15));
      await store.saveWatch(watching(first, position: 20));
      _file(store, 'users/default/history.json').writeAsStringSync('{broken');

      final restarted = await restartStore(store);
      expect(restarted.watched(first.id)?.position, 15);
    });

    test('records that cannot be opened are kept and load later', () async {
      final files = _FailingFiles(temporaryFiles().root);
      final store = await openStore(const {}, null, files);
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first, position: 15));

      files.unreadable = true;
      final restarted = await restartStore(store);
      expect(restarted.configurationError, isNotNull);
      expect(restarted.history, isEmpty);
      expect(
        _file(store, 'users/default/history.json.corrupt').existsSync(),
        isFalse,
      );

      files.unreadable = false;
      await restarted.reload();
      expect(restarted.configurationError, isNull);
      expect(restarted.watched(first.id)?.position, 15);
      expect(restarted.favorites.single.id, first.id);
    });

    test('a broken users file locks access', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      for (final name in ['users.json', 'users.json.bak']) {
        _file(store, name).writeAsStringSync('[]');
      }

      final restarted = await restartStore(store);
      expect(restarted.configurationError, isNotNull);
      expect(restarted.favorites, isEmpty);
      expect(await restarted.exportRecoveryData(), contains('旧资料'));

      _file(store, 'users.json').writeAsStringSync(
        jsonEncode({
          'profiles': [
            const LocalProfile(
              id: 'default',
              name: '管理员',
              admin: true,
            ).toJson(),
          ],
        }),
      );
      await restarted.reload();
      expect(restarted.configurationError, isNull);
      expect(restarted.favorites.single.id, first.id);
    });

    test('an interrupted replacement keeps a complete store', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final root = store.files.root;

      Directory('${root.path}.new').createSync();
      File(
        path.join('${root.path}.new', 'users', 'default', 'history.json'),
      ).createSync(recursive: true);
      expect((await restartStore(store)).favorites.single.id, first.id);
      expect(Directory('${root.path}.new').existsSync(), isFalse);

      root.renameSync('${root.path}.old');
      expect((await restartStore(store)).favorites.single.id, first.id);
      expect(Directory('${root.path}.old').existsSync(), isFalse);
    });

    test('playback progress rewrites only the history file', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final favorites = _file(store, 'users/default/favorites.json');
      final before = favorites.lastModifiedSync();

      await store.saveWatch(watching(first, position: 15));
      await store.saveWatch(watching(first, position: 20));
      expect(favorites.lastModifiedSync(), before);
      expect(store.watched(first.id)?.position, 20);
    });
  });

  group('failed writes', () {
    Future<LocalStore> launch(_FailingFiles files) =>
        openStore({}, null, files);

    for (final failure in ['throw', 'after']) {
      test('a "$failure" failure leaves memory and disk unchanged', () async {
        final files = _FailingFiles(temporaryFiles().root);
        final store = await launch(files);
        await store.toggleFavorite(first);
        await store.saveWatch(watching(first, position: 15));

        for (final change in <Future<void> Function()>[
          () => store.toggleFavorite(second),
          () => store.clearHistory(),
          () => store.setThemeMode('light'),
          () => store.setPlaybackPreferences(
            const PlaybackPreferences(speed: 2, autoAdvance: false),
          ),
        ]) {
          files.failure = failure;
          await expectLater(change(), throwsStateError);
          files.failure = '';
          for (final current in [store, await restartStore(store)]) {
            expect(current.favorites.map((item) => item.id), [first.id]);
            expect(current.watched(first.id)?.position, 15);
            expect(current.themeMode, 'system');
            expect(current.playbackPreferences.speed, 1);
          }
        }

        await store.toggleFavorite(second);
        expect((await restartStore(store)).favorites, hasLength(2));
      });
    }

    test(
      'failed removal preserves unread episodes from legacy split files',
      () async {
        final files = _FailingFiles(temporaryFiles().root);
        final store = await launch(files);
        await files.write('users/default/favorites.json', [first.toJson()]);
        await files.write('users/default/followStates.json', {
          first.id: {'knownEpisodes': 90, 'readEpisodes': 80},
        });
        await store.reload();
        for (final remove in [
          () => store.toggleFavorite(first),
          () => store.removeFavorites({first.id}),
        ]) {
          files.failure = 'after';
          await expectLater(remove(), throwsStateError);
          files.failure = '';
          for (final current in [store, await restartStore(store)]) {
            expect(current.isFavorite(first.id), isTrue);
            expect(current.following(first.id)?.newEpisodes, 10);
          }
        }
        await store.markUpdatesRead(first.id);
        expect((await restartStore(store)).following(first.id)?.newEpisodes, 0);
        await store.removeFavorites({first.id});
        expect((await restartStore(store)).favorites, isEmpty);
      },
    );

    test('a failed backup import keeps every old record', () async {
      final files = _FailingFiles(temporaryFiles().root);
      final store = await launch(files);
      await store.toggleFavorite(first);
      final old = await store.exportBackup();
      final backup = jsonDecode(old) as Map<String, dynamic>;
      ((backup['libraries'] as Map)['default'] as Map)
        ..['favorites'] = [second.toJson()]
        ..['followStates'] = {};
      final content = jsonEncode(backup);

      for (final failure in ['throw', 'after']) {
        files.failure = failure;
        await expectLater(store.importBackup(content), throwsStateError);
        files.failure = '';
        expect(await store.exportBackup(), old);
        expect(await (await restartStore(store)).exportBackup(), old);
      }

      await store.importBackup(content);
      expect((await restartStore(store)).favorites.single.id, second.id);
    });
  });

  test('frame refresh is local and notifies app config', () async {
    final store = await _open();
    expect(store.frameKeepAlive, isFalse);
    var changes = 0;
    store.appConfig.addListener(() => changes++);
    await store.setFrameKeepAlive(true);
    expect(changes, 1);
    expect(store.frameKeepAlive, isTrue);
    final backup = await store.exportBackup();
    expect(jsonDecode(backup), isNot(contains('frameKeepAlive')));
    final restarted = await restartStore(store);
    expect(restarted.frameKeepAlive, isTrue);
    await restarted.setFrameKeepAlive(false);
    await restarted.importBackup(backup);
    expect(restarted.frameKeepAlive, isFalse);
  });

  group('backup', () {
    test('a round trip restores records and settings', () async {
      final store = await _open({'plugin_secret': 'stays-local'});
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first, episode: 2, position: 11));
      await store.setThemeMode('dark');
      await store.setFollowSystemColor(false);
      await store.setThemeColor(ThemeColor.violet);
      await store.setAutoExport(true);
      await store.setShareUsage(false);
      await store.setHistoryTab(false);
      final backup = await store.exportBackup();
      expect(backup, isNot(contains('stays-local')));

      await store.toggleFavorite(first);
      await store.clearHistory();
      await store.setThemeMode('light');
      await store.setFollowSystemColor(true);
      await store.setThemeColor(ThemeColor.blue);
      await store.setAutoExport(false);
      await store.setShareUsage(true);
      await store.setHistoryTab(true);
      await store.importBackup(backup);

      final restarted = await restartStore(store);
      expect(restarted.favorites.single.id, first.id);
      expect(restarted.watched(first.id)?.position, 11);
      expect(restarted.themeMode, 'dark');
      expect(restarted.followSystemColor, isFalse);
      expect(restarted.themeColor, ThemeColor.violet);
      expect(restarted.autoExport, isTrue);
      expect(restarted.shareUsage, isFalse);
      expect(restarted.historyTab, isFalse);
      expect(restarted.preferences.getString('plugin_secret'), 'stays-local');
    });

    test('source switches survive a round trip', () async {
      installSourceFixture();
      final store = await _open();
      await store.setSourceEnabled('hongguo', false);
      final backup = jsonDecode(await store.exportBackup()) as Map;
      expect(backup['sourceSwitches'], {'hongguo': false});

      await store.setSourceEnabled('hongguo', true);
      await store.importBackup(jsonEncode(backup));

      final restarted = await restartStore(store);
      expect(restarted.sourceEnabled('hongguo'), isFalse);
    });

    test(
      'the admin source order sorts sources and survives a round trip',
      () async {
        installSourceFixture();
        final store = await _open();
        final original = [for (final site in SourceSite.values) site.id];
        await store.setSourceOrder(['guipian', 'hongguo']);
        expect(
          [for (final site in SourceSite.values) site.id],
          [
            if (allSourcesEnabled) 'guipian',
            'hongguo',
            ...original.where((id) => id != 'guipian' && id != 'hongguo'),
          ],
        );
        await store.setSourceOrder(['hongguo']);
        expect(store.sourceOrder, ['hongguo', 'guipian']);
        final backup = jsonDecode(await store.exportBackup()) as Map;
        expect(backup['sourceOrder'], ['hongguo', 'guipian']);

        await store.setSourceOrder(['guipian']);
        await store.importBackup(jsonEncode(backup));

        final restarted = await restartStore(store);
        expect(restarted.sourceOrder, ['hongguo', 'guipian']);
        expect(SourceSite.values.take(2).map((site) => site.id), [
          'hongguo',
          if (allSourcesEnabled) 'guipian',
        ]);
        expect(SourceSite.allValues.take(2).map((site) => site.id), [
          'hongguo',
          'guipian',
        ]);
      },
    );

    test('the backed up module list is offered once after a restore', () async {
      final store = await _open();
      final backup =
          jsonDecode(
                await store.exportBackup(
                  modules: const ['hongguo', '../x', 'hongguo', 'guipian'],
                ),
              )
              as Map;
      expect(backup['modules'], ['hongguo', 'guipian']);
      expect(store.takeRestoredModules(), isEmpty);

      await store.importBackup(jsonEncode(backup));

      expect(store.takeRestoredModules(), ['hongguo', 'guipian']);
      expect(store.takeRestoredModules(), isEmpty);
    });

    test('older backups without newer fields still import', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final backup = jsonDecode(await store.exportBackup()) as Map;
      for (final key in ['themeMode', 'followSystemColor', 'themeColor']) {
        backup.remove(key);
      }
      backup['autoExport'] = true;
      final library = (backup['libraries'] as Map)['default'] as Map;
      for (final key in ['playback', 'downloadPreferences', 'recentSearches']) {
        library.remove(key);
      }
      library
        ..['hideVip'] = true
        ..['mediaHistory'] = {}
        ..['catalogView'] = {}
        ..['seriesCandidates'] = [];

      await store.toggleFavorite(first);
      await store.setThemeMode('dark');
      await store.setThemeColor(ThemeColor.rose);
      await store.importBackup(jsonEncode(backup));
      expect(store.favorites.single.id, first.id);
      expect(store.themeMode, 'dark');
      expect(store.themeColor, ThemeColor.rose);
      expect(store.autoExport, isFalse);
      expect(
        store.playbackPreferences.toJson(),
        const PlaybackPreferences().toJson(),
      );
    });

    test(
      'cover blur settings restore and older launch flags migrate',
      () async {
        final store = await _open();
        expect(store.blurCoversButton, isTrue);
        expect(store.blurCoversLaunch, 'adult');
        expect(store.blurAllCovers, isTrue);
        await store.setBlurCoversButton(false);
        await store.setBlurCoversLaunch('all');
        await store.setBlurAllCovers(false);
        await store.setExploreBanner(false);
        final backup = jsonDecode(await store.exportBackup()) as Map;

        await store.setBlurCoversButton(true);
        await store.setBlurCoversLaunch('off');
        await store.setBlurAllCovers(true);
        await store.setExploreBanner(true);
        await store.importBackup(jsonEncode(backup));
        expect(store.blurCoversButton, isFalse);
        expect(store.blurCoversLaunch, 'all');
        expect(store.blurAllCovers, isFalse);
        expect(store.exploreBanner, isFalse);

        backup
          ..remove('blurCoversLaunch')
          ..['blurCoversOnLaunch'] = true;
        await store.importBackup(jsonEncode(backup));
        expect(store.blurCoversLaunch, 'all');

        backup['blurCoversOnLaunch'] = false;
        await store.importBackup(jsonEncode(backup));
        expect(store.blurCoversLaunch, 'off');

        backup['blurCoversLaunch'] = 'blurry';
        await expectLater(
          store.importBackup(jsonEncode(backup)),
          throwsFormatException,
        );
      },
    );

    test('device link records from older versions are ignored', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      final backup = jsonDecode(await store.exportBackup()) as Map;
      final library = (backup['libraries'] as Map)['default'] as Map;
      expect(library, isNot(contains('followSync')));
      library['followSync'] = [
        {'id': 'broken'},
      ];

      await store.toggleFavorite(first);
      await store.importBackup(jsonEncode(backup));
      expect(store.favorites.single.id, first.id);
      expect(
        jsonEncode(await store.files.dump()),
        isNot(contains('followSync')),
      );
    });

    for (final (name, change) in <(String, void Function(Map))>[
      ('another app', (data) => data['app'] = 'other'),
      ('an unknown theme mode', (data) => data['themeMode'] = 'sepia'),
      ('an unknown theme color', (data) => data['themeColor'] = 'gold'),
      ('a non-boolean setting', (data) => data['checkUpdates'] = 'yes'),
      ('a malformed module list', (data) => data['modules'] = ['../x']),
      ('a malformed source order', (data) => data['sourceOrder'] = ['../x']),
      (
        'a non-boolean source switch',
        (data) => data['sourceSwitches'] = {'hongguo': 'off'},
      ),
      (
        'a profile id with a path',
        (data) => (data['profiles'] as List).add({
          'id': '../escape',
          'name': '坏数据',
          'admin': false,
          'sources': [],
        }),
      ),
    ]) {
      test('a backup from $name is rejected before anything changes', () async {
        final store = await _open();
        await store.toggleFavorite(first);
        final old = await store.exportBackup();
        final data = jsonDecode(old) as Map;
        change(data);
        await expectLater(
          store.importBackup(jsonEncode(data)),
          throwsA(anything),
        );
        expect(await store.exportBackup(), old);
      });
    }
  });

  group('follows', () {
    test('three-state records from older versions still load', () async {
      final store = await _open({
        LocalSnapshot.storageKey: _snapshot({
          'favorites': jsonEncode([first.toJson(), second.toJson()]),
          'followStates': jsonEncode({
            first.id: {
              'status': 'watched',
              'manuallyWatched': true,
              'knownEpisodes': 90,
              'readEpisodes': 80,
            },
            second.id: {
              'status': 'planned',
              'manuallyWatched': false,
              'knownEpisodes': 80,
              'readEpisodes': 80,
            },
          }),
          'lanRecords': '{}',
          'profile.viewer.lanSettings': '{}',
        }),
      });
      expect(store.configurationError, isNull);
      expect(store.following(first.id)?.newEpisodes, 10);
      expect(store.following(second.id)?.hasUpdates, isFalse);

      await store.markUpdatesRead(first.id);
      final dump = jsonEncode(await store.files.dump());
      expect(dump, isNot(contains('lanRecords')));
      expect(dump, isNot(contains('lanSettings')));
      final collection = _read(store, 'users/default/favorites.json') as Map;
      final states = collection['followStates'] as Map;
      expect(states[first.id], {'knownEpisodes': 90, 'readEpisodes': 90});
      expect(
        (await restartStore(store)).following(first.id)?.hasUpdates,
        isFalse,
      );
    });

    test('new episodes stay marked until read, not until watched', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      expect(store.following(first.id)?.hasUpdates, isFalse);

      await store.refreshDrama(drama('1', title: '旧资料', episodes: 86));
      expect(store.following(first.id)?.newEpisodes, 6);
      await store.saveWatch(watching(first, episode: 86));
      expect(store.following(first.id)?.newEpisodes, 6);

      await store.markUpdatesRead(first.id);
      expect(store.following(first.id)?.hasUpdates, isFalse);
      await store.refreshDrama(drama('1', title: '旧资料', episodes: 80));
      expect(store.following(first.id)?.hasUpdates, isFalse);
    });

    test('follow checks keep only followed dramas', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      await store.saveFollowChecks({
        first.id: FollowCheck(DateTime(2026, 10, 30)),
        second.id: FollowCheck(DateTime(2026, 10, 30), failures: 1),
      }, epoch: store.profileEpoch);
      final restarted = await restartStore(store);
      expect(restarted.followChecks.keys, [first.id]);
    });

    test('unfollowing skips switched-off sources and keeps them', () async {
      final store = await _open();
      final third = drama('3', title: '第三部');
      for (final item in [first, second, third]) {
        await store.toggleFavorite(item);
      }
      await store.saveWatch(watching(first));
      await store.setSourceEnabled('hongguo', false);
      await store.removeFavorites({first.id});
      await store.setSourceEnabled('hongguo', true);
      expect(store.favorites, hasLength(3));

      await store.removeFavorites({first.id, third.id, 'hongguo:missing'});
      expect(store.favorites.map((item) => item.id), [second.id]);
      expect(store.following(first.id), isNull);
      expect(store.watched(first.id), isNotNull);
      expect((await restartStore(store)).favorites.single.id, second.id);
    });
  });

  group('history', () {
    test(
      'removing entries skips switched-off sources and keeps them',
      () async {
        final store = await _open();
        final third = drama('3', title: '第三部');
        for (final item in [first, second, third]) {
          await store.saveWatch(watching(item));
        }
        await store.setSourceEnabled('hongguo', false);
        await store.removeHistory({first.id});
        await store.setSourceEnabled('hongguo', true);
        expect(store.history, hasLength(3));

        await store.removeHistory({first.id, third.id, 'hongguo:missing'});
        expect(store.history.map((entry) => entry.drama.id), [second.id]);
        expect((await restartStore(store)).history.single.drama.id, second.id);
      },
    );

    test('quiet saves only notify when the visible history changes', () async {
      final store = await _open();
      var notified = 0;
      store.addListener(() => notified++);
      var minute = 0;
      Future<void> save(Drama item, {int episode = 1, bool quiet = true}) =>
          store.saveWatch(
            WatchEntry(
              drama: item,
              episode: episode,
              position: 10.0 + minute,
              duration: 100,
              updatedAt: DateTime(2026, 10, 20, 0, minute++),
            ),
            quiet: quiet,
          );

      await save(first);
      expect(notified, 1);
      await save(first);
      expect(notified, 1);
      expect(store.watched(first.id)?.position, 11);
      await save(first, episode: 2);
      expect(notified, 2);
      await save(second);
      expect(notified, 3);
      await save(first, episode: 2);
      expect(notified, 4);
      await save(first, episode: 2, quiet: false);
      expect(notified, 5);
      expect((await restartStore(store)).watched(first.id)?.position, 15);
    });

    test('quiet watch saves skip fsync while critical saves flush', () async {
      final files = _FailingFiles(temporaryFiles().root);
      final store = await openStore(const {}, null, files);
      files.flushes.clear();

      await store.saveWatch(watching(first, position: 15), quiet: true);
      expect(files.flushes, [false]);
      expect((await restartStore(store)).watched(first.id)?.position, 15);

      await store.saveWatch(watching(first, position: 25), quiet: false);
      expect(files.flushes, [false, true]);

      await store.toggleFavorite(first);
      expect(files.flushes.last, isTrue);

      await store.setThemeMode('dark');
      expect(files.flushes.last, isTrue);
    });

    test(
      'quiet watch saves detect drama and follow updates without jsonEncode',
      () async {
        final store = await _open();
        await store.toggleFavorite(first);
        var notified = 0;
        store.addListener(() => notified++);

        await store.saveWatch(watching(first, position: 10), quiet: true);
        expect(notified, 1);

        await store.saveWatch(watching(first, position: 20), quiet: true);
        expect(notified, 1);

        final updated = Drama(
          id: first.id,
          source: first.source,
          title: first.title,
          episodes: 85,
          tags: const ['热播'],
        );
        await store.saveWatch(watching(updated, position: 30), quiet: true);
        expect(notified, 2);
        expect(store.favorites.single.tags, ['热播']);
        expect(store.following(first.id)?.newEpisodes, 5);
      },
    );

    test('refreshDramas merges duplicate ids in one batch without losing earlier fields', () async {
      final store = await _open();
      await store.toggleFavorite(first);
      await store.saveWatch(watching(first));

      await store.refreshDramas([
        Drama(
          id: first.id,
          source: first.source,
          title: first.title,
          cover: 'https://example.com/new-cover.jpg',
        ),
        Drama(
          id: first.id,
          source: first.source,
          title: first.title,
          episodes: 99,
        ),
      ]);

      expect(store.favorites.single.cover, 'https://example.com/new-cover.jpg');
      expect(store.favorites.single.episodes, 99);
      expect(store.watched(first.id)?.drama.cover, 'https://example.com/new-cover.jpg');
      expect(store.watched(first.id)?.drama.episodes, 99);
    });
  });

  test('a recent search can be forgotten on its own', () async {
    final store = await _open();
    for (final query in ['甲', '乙', '丙']) {
      await store.rememberSearch(query);
    }
    await store.forgetSearch('乙');
    expect(store.recentSearches, ['丙', '甲']);
    final restarted = await restartStore(store);
    expect(restarted.recentSearches, ['丙', '甲']);
  });

  test('recent searches keep up to 100 entries across backups', () async {
    final store = await _open();
    for (var i = 1; i <= 105; i++) {
      await store.rememberSearch('关键词$i');
    }
    expect(store.recentSearches.length, 100);
    expect(store.recentSearches.first, '关键词105');
    expect(store.recentSearches.last, '关键词6');

    final backup = jsonDecode(await store.exportBackup()) as Map;
    await store.clearRecentSearches();
    await store.importBackup(jsonEncode(backup));
    expect(store.recentSearches.length, 100);
    expect(store.recentSearches.first, '关键词105');
    expect(store.recentSearches.last, '关键词6');

    final library = (backup['libraries'] as Map)['default'] as Map;
    library['recentSearches'] = [for (var i = 0; i <= 100; i++) '词$i'];
    await expectLater(
      store.importBackup(jsonEncode(backup)),
      throwsFormatException,
    );
  });

  test('WebDAV snapshot keeps combined favorites after restart', () async {
    final store = await _open();
    await store.toggleFavorite(first);
    final snapshot = await store.exportSyncSnapshot();
    await store.toggleFavorite(first);
    expect(store.favorites, isEmpty);
    expect(await store.applySyncSnapshot(snapshot, epoch: store.profileEpoch), isTrue);
    final restarted = await restartStore(store);
    expect(restarted.favorites.single.id, first.id);
    expect(restarted.following(first.id), isNotNull);
    final restored = await restarted.exportSyncSnapshot();
    expect(restored.followStates[first.id]?.toJson(), snapshot.followStates[first.id]?.toJson());
  });

  test('erasing all data clears preferences and blocks later writes', () async {
    final store = await _open({'plugin_secret': 'gone'});
    final leftover = await store.eraseAll(() async {
      await store.files.root.delete(recursive: true);
      return ['locked.log'];
    });
    expect(leftover, ['locked.log']);
    expect(store.preferences.getKeys(), isEmpty);
    await store.setCheckUpdates(false);
    expect(store.files.root.existsSync(), isFalse);
  });

  group('drama skip ranges', () {
    test('reads, writes, clears and persists per drama', () async {
      final store = await _open();
      expect(store.dramaSkip(first.id), DramaSkipRange.none);

      const range = DramaSkipRange(introSeconds: 85, outroSeconds: 110);
      await store.setDramaSkip(first.id, range, source: first.source);
      await store.setDramaSkip(
        second.id,
        const DramaSkipRange(introSeconds: 30),
        source: second.source,
      );

      expect(store.dramaSkip(first.id), range);
      expect(
        store.dramaSkip(second.id),
        const DramaSkipRange(introSeconds: 30),
      );

      final restarted = await restartStore(store);
      expect(restarted.dramaSkip(first.id), range);
      expect(
        restarted.dramaSkip(second.id),
        const DramaSkipRange(introSeconds: 30),
      );

      await restarted.setDramaSkip(first.id, DramaSkipRange.none);
      expect(restarted.dramaSkip(first.id), DramaSkipRange.none);
      final settings = _read(restarted, 'users/default/settings.json') as Map;
      final rawSkips = settings['dramaSkips'] as Map;
      expect(rawSkips.containsKey(first.id), isFalse);
      expect(rawSkips.containsKey(second.id), isTrue);
    });

    test('evicts oldest entries beyond max LRU capacity', () async {
      final store = await _open();
      final total = dramaSkipMaxEntries + 5;
      for (var i = 0; i < total; i++) {
        await store.setDramaSkip(
          'drama-$i',
          const DramaSkipRange(introSeconds: 15),
        );
      }
      expect(store.dramaSkip('drama-0'), DramaSkipRange.none);
      expect(store.dramaSkip('drama-4'), DramaSkipRange.none);
      expect(
        store.dramaSkip('drama-5'),
        const DramaSkipRange(introSeconds: 15),
      );
      expect(
        store.dramaSkip('drama-${total - 1}'),
        const DramaSkipRange(introSeconds: 15),
      );
      final settings = _read(store, 'users/default/settings.json') as Map;
      expect((settings['dramaSkips'] as Map).length, dramaSkipMaxEntries);
    });

    test('does not persist drama skip ranges during incognito mode', () async {
      final store = await _open();
      await store.setIncognitoBrowse('all');
      await store.setDramaSkip(
        first.id,
        const DramaSkipRange(introSeconds: 45, outroSeconds: 60),
        source: first.source,
      );
      expect(store.dramaSkip(first.id), DramaSkipRange.none);
      final restarted = await restartStore(store);
      expect(restarted.dramaSkip(first.id), DramaSkipRange.none);
    });

    test('exports, validates, restores and keeps legacy backups compatible', () async {
      final store = await _open();
      const range = DramaSkipRange(introSeconds: 90, outroSeconds: 120);
      await store.setDramaSkip(first.id, range);

      final exported = await store.exportBackup();
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      final library =
          (decoded['libraries'] as Map<String, dynamic>)['default']
              as Map<String, dynamic>;
      expect(library['dramaSkips'], {
        first.id: {'intro': 90, 'outro': 120},
      });

      await store.setDramaSkip(first.id, DramaSkipRange.none);
      expect(store.dramaSkip(first.id), DramaSkipRange.none);
      await store.importBackup(exported);
      expect(store.dramaSkip(first.id), range);

      final legacy = jsonDecode(exported) as Map<String, dynamic>;
      ((legacy['libraries'] as Map)['default'] as Map).remove('dramaSkips');
      await store.importBackup(jsonEncode(legacy));
      expect(store.dramaSkip(first.id), DramaSkipRange.none);

      final invalidValue = jsonDecode(exported) as Map<String, dynamic>;
      ((invalidValue['libraries'] as Map)['default'] as Map)['dramaSkips'] = {
        first.id: {'intro': dramaSkipMaxSeconds + 1, 'outro': 0},
      };
      await expectLater(
        store.importBackup(jsonEncode(invalidValue)),
        throwsFormatException,
      );

      final invalidType = jsonDecode(exported) as Map<String, dynamic>;
      ((invalidType['libraries'] as Map)['default'] as Map)['dramaSkips'] =
          'not-a-map';
      await expectLater(
        store.importBackup(jsonEncode(invalidType)),
        throwsFormatException,
      );
    });
  });
}
