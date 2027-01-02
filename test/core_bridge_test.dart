import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ranking_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/source_fixture.dart';

List<Future<Object?> Function()> _requests(
  NativeRepository repository,
  Drama drama,
) {
  final episode = Episode({'id': '1'}, 1);
  return [
    () => repository.catalog(drama.source),
    () => repository.cached(drama.source),
    () => repository.categories(drama.source),
    () => repository.detail(drama),
    () => repository.cover(drama),
    () => repository.resolve(drama, episode),
    () => repository.resolveScoped(
      drama,
      episode,
      playbackScope: 'scope',
      offline: true,
    ),
    () => repository.preloadScoped(
      drama,
      episode,
      playbackScope: 'scope',
      offline: true,
    ),
    () => repository.enqueueDownloads(DramaDetail(drama, [episode]), [episode]),
    () => repository.localPlayback(drama, episode),
  ];
}

Matcher _failure(Object message) => throwsA(
  isA<AppFailure>().having((failure) => failure.message, 'message', message),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('module preview carries the selected repository and revision', () async {
    const url = 'https://example.org/index.json';
    final repository = NativeRepository(
      nativeRequest: (body) async {
        final request = jsonDecode(body) as Map<String, dynamic>;
        expect(request['indexUrl'], url);
        final entry = {
          'id': 'one',
          'name': 'One',
          'version': '1.2.3',
          'indexUrl': url,
          'revision': 'snapshot',
        };
        if (request['action'] == 'moduleIndex') {
          return {
            'ok': true,
            'data': {
              'items': [entry],
            },
          };
        }
        expect(request['action'], 'prepareModule');
        expect(request['revision'], 'snapshot');
        expect(request['source'], 'one');
        return {
          'ok': true,
          'data': {
            ...entry,
            'installed': true,
            'previousIndexUrl': 'https://other.test/index.json',
          },
        };
      },
    );
    final entry = (await repository.moduleIndex(indexUrl: url)).entries.single;
    final preview = await repository.prepareModule(
      indexed: entry.id,
      indexUrl: entry.indexUrl,
      revision: entry.revision,
    );
    expect(preview.changesSource, isTrue);
    expect(preview.indexUrl, url);
  });

  test(
    'cloud update results retain per-module status and legacy uncertainty',
    () async {
      final results = [
        {
          'updated': false,
          'items': [
            {'id': 'hongguo', 'status': 'current', 'version': '1.0.13'},
            {'id': 'other', 'status': 'download_failed'},
          ],
        },
        {'updated': false},
      ];
      final repository = NativeRepository(
        nativeRequest: (body) async {
          expect(jsonDecode(body)['action'], 'updateBundledModules');
          return {'ok': true, 'data': results.removeAt(0)};
        },
      );
      final current = await repository.updateBundledModules();
      expect(current.first.version, '1.0.13');
      expect(current.first.failed, isFalse);
      expect(current.last.retryable, isTrue);
      final legacy = await repository.updateBundledModules();
      expect(legacy.single.failed, isTrue);
      expect(legacy.single.retryable, isFalse);
    },
  );

  test(
    'preload transfers ownership only when the player will buffer',
    () async {
      final calls = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        nativeRequest: (body) async {
          calls.add(jsonDecode(body) as Map<String, dynamic>);
          return {
            'ok': true,
            'data': {'url': 'https://example.test/clip.mp4', 'session': 'clip'},
          };
        },
      );
      final show = drama('queue');
      final episode = Episode({'id': 'next'}, 2);
      await repository.preload(show, episode);
      final next = await repository.preload(
        show,
        episode,
        queueManaged: true,
        quality: 1080,
        online: true,
      );
      expect(next?.session, 'clip');
      expect(calls, hasLength(2));
      expect(calls.first.containsKey('queueManaged'), isFalse);
      expect(calls.last['queueManaged'], isTrue);
      expect(calls.last['action'], 'preload');
      expect(calls.last['quality'], 1080);
      expect(calls.last['force'], isTrue);
      expect(calls.last['index'], 2);
    },
  );

  test(
    'scoped playback keeps download restrictions and drops stale plans',
    () async {
      final store = await openStore(viewerPreferences);
      final calls = <Map<String, dynamic>>[];
      final pending = Completer<Map<String, dynamic>>();
      final repository = NativeRepository(
        nativeRequest: (body) async {
          final request = jsonDecode(body) as Map<String, dynamic>;
          calls.add(request);
          if (request['action'] == 'resolve') return pending.future;
          return {
            'ok': true,
            'data': {'url': 'clip'},
          };
        },
      )..access = store;
      final show = drama('restricted');
      final episode = Episode({'id': 'next'}, 2);
      await repository.preloadScoped(show, episode, playbackScope: 'scope');
      final opening = repository.resolveScoped(
        show,
        episode,
        playbackScope: 'scope',
        offline: true,
      );
      expect(calls.map((call) => call['force']), [true, true]);
      expect(calls.map((call) => call['offline']), [false, true]);
      await store.switchProfile('viewer');
      pending.complete({
        'ok': true,
        'data': {'url': 'loopback', 'session': 'old', 'offline': true},
      });
      await expectLater(opening, _failure('用户已切换，请重新操作'));
      expect(calls.map((call) => call['action']), [
        'preload',
        'resolve',
        'release',
      ]);
      expect(calls.last['session'], 'old');
    },
  );

  test(
    'playback status requires a confirmed block on the requested stream',
    () async {
      final calls = <Map<String, dynamic>>[];
      final repository = NativeRepository(
        nativeRequest: (body) async {
          final request = jsonDecode(body) as Map<String, dynamic>;
          calls.add(request);
          return {
            'ok': true,
            'data': {'networkBlocked': request['session'] == 'blocked'},
          };
        },
      );
      expect(await repository.playbackNetworkBlocked(''), isFalse);
      expect(await repository.playbackNetworkBlocked('playing'), isFalse);
      expect(await repository.playbackNetworkBlocked('blocked'), isTrue);
      expect(calls, [
        {'action': 'playbackStatus', 'session': 'playing'},
        {'action': 'playbackStatus', 'session': 'blocked'},
      ]);
    },
  );

  test('native rate limits retain the retry instant and error details', () {
    final failure = AppFailure.fromNative({
      'ok': false,
      'error': '站源限流',
      'code': 'source_blocked',
      'retryAt': '2026-12-01T08:00:01.123456789+08:00',
    });
    expect(failure.message, '站源限流');
    expect(failure.code, 'source_blocked');
    expect(failure.retryAt, DateTime.utc(2026, 12, 1, 0, 0, 1, 123, 456));
    for (final response in <Map<String, dynamic>>[
      {'error': '旧版核心错误'},
      {'retryAt': 'invalid'},
    ]) {
      expect(AppFailure.fromNative(response).retryAt, isNull);
    }
  });

  test('sources outside this edition never reach the native core', () async {
    final repository = NativeRepository(background: true);
    for (final source in [
      ...SourceSite.allValues
          .where((site) => !SourceSite.isAvailable(site.id))
          .map((site) => site.id),
      'unknown',
    ]) {
      for (final request in _requests(repository, drama('1', source: source))) {
        await expectLater(request(), _failure('当前版本不包含此站源'));
      }
    }
  });

  test('a user without the source or downloads is stopped first', () async {
    final store = await openStore({
      'profiles': jsonEncode([
        LocalProfile(
          id: 'default',
          name: '管理员',
          admin: true,
          salt: '0' * 32,
          pinHash: '1' * 64,
        ).toJson(),
        const LocalProfile(
          id: 'viewer',
          name: '只看红果',
          sources: ['hongguo'],
          download: false,
        ).toJson(),
      ]),
      'activeProfile': 'viewer',
    });
    final repository = NativeRepository()..access = store;
    expect(repository.supportsDownloads, isFalse);

    final denied = drama('2', source: 'huangdou');
    for (final request in _requests(repository, denied)) {
      await expectLater(
        request(),
        _failure(allSourcesEnabled ? '当前用户没有此操作权限' : '当前版本不包含此站源'),
      );
    }
    final allowed = drama('1');
    final episode = Episode({'id': '1'}, 1);
    for (final request in [
      () => repository.enqueueDownloads(DramaDetail(allowed, [episode]), [
        episode,
      ]),
      () => repository.localPlayback(allowed, episode),
    ]) {
      await expectLater(request(), _failure('当前用户没有此操作权限'));
    }
    await expectLater(repository.downloads(), _failure('当前用户仅支持在线观看'));
  });

  test('a locked administrator is stopped before any request', () async {
    final store = await openStore({
      'profiles': jsonEncode([
        LocalProfile(
          id: 'default',
          name: '管理员',
          admin: true,
          salt: '0' * 32,
          pinHash: '1' * 64,
        ).toJson(),
      ]),
    });
    expect(store.locked, isTrue);
    final calls = <Map<String, dynamic>>[];
    final repository = NativeRepository(
      nativeRequest: (body) async {
        calls.add(jsonDecode(body) as Map<String, dynamic>);
        return {'ok': false, 'error': 'already released'};
      },
    )..access = store;
    await expectLater(repository.catalog('hongguo'), _failure('请先解锁当前用户'));
    await expectLater(
      repository.playbackNetworkBlocked('stream'),
      _failure('请先解锁当前用户'),
    );
    await repository.releasePlaybackScope('');
    await repository.releasePlaybackScope('old-scope');
    expect(calls.single['action'], 'releasePlaybackScope');
    expect(calls.single['playbackScope'], 'old-scope');
  });

  test('a user without browse permission cannot explore or search', () async {
    final store = await openStore({
      'profiles': jsonEncode([
        LocalProfile(
          id: 'default',
          name: '管理员',
          admin: true,
          salt: '0' * 32,
          pinHash: '1' * 64,
        ).toJson(),
        const LocalProfile(
          id: 'child',
          name: '孩子',
          sources: ['hongguo'],
          download: false,
          browse: false,
        ).toJson(),
      ]),
      'activeProfile': 'child',
    });
    final repository = NativeRepository()..access = store;
    expect(await repository.rankingBoards(), isEmpty);
    const board = RankingBoard(id: 'hot', source: 'hongguo', name: '热播榜');
    for (final request in [
      () => repository.catalog('hongguo'),
      () => repository.catalog('hongguo', query: '测试'),
      () => repository.cached('hongguo'),
      () => repository.categories('hongguo'),
      () => repository.recommendations('hongguo', '全部'),
      () => repository.suggestions('hongguo', '测试'),
      () => repository.rankings(board),
    ]) {
      await expectLater(request(), _failure('当前用户没有此操作权限'));
    }
    for (final request in [
      () => repository.sourceAccountCaptcha('sorani'),
      () => repository.sourceAccountLogin('sorani', {'identifier': 'u'}),
      () => repository.sourceAccountLogout('sorani'),
      () => repository.ensureGuestSourceAccount('sorani'),
    ]) {
      await expectLater(request(), _failure('仅管理员可登录或退出站源账号'));
    }
  });

  test(
    'guest auto-login skips captcha when source does not declare slider',
    () async {
      final calls = <Map<String, dynamic>>[];
      const deviceId = '0123456789abcdef0123456789abcdef';
      final repository = NativeRepository(
        nativeRequest: (body) async {
          final req = jsonDecode(body) as Map<String, dynamic>;
          calls.add(req);
          if (req['action'] == 'installId') {
            return {
              'ok': true,
              'data': {'id': deviceId},
            };
          }
          if (req['action'] == 'sourceAccount') {
            final command = req['command'];
            if (command == null) {
              return {
                'ok': true,
                'data': {'loggedIn': false, 'guest': true},
              };
            }
            if (command == 'register') {
              final account = req['account'] as Map<String, dynamic>;
              expect(account['identifier'], deviceId);
              expect(account['password'], deviceId);
              expect(account.containsKey('captchaId'), isFalse);
              return {
                'ok': true,
                'data': {'loggedIn': true, 'guest': true, 'name': '游客'},
              };
            }
          }
          fail('unexpected request: $req');
        },
      );

      final account = await repository.ensureGuestSourceAccount('huangdou');
      expect(account.loggedIn, isTrue);
      expect(account.name, '游客');
      expect(calls.map((c) => '${c['action']}:${c['command'] ?? ''}'), [
        'sourceAccount:',
        'installId:',
        'sourceAccount:register',
      ]);
    },
  );

  test(
    'guest auto-login without captcha falls back to login when account exists',
    () async {
      final commands = <String>[];
      const deviceId = 'fedcba9876543210fedcba9876543210';
      final repository = NativeRepository(
        nativeRequest: (body) async {
          final req = jsonDecode(body) as Map<String, dynamic>;
          if (req['action'] == 'installId') {
            return {
              'ok': true,
              'data': {'id': deviceId},
            };
          }
          if (req['action'] == 'sourceAccount') {
            final command = (req['command'] as String?) ?? '';
            commands.add(command);
            if (command == '') {
              return {
                'ok': true,
                'data': {'loggedIn': false, 'guest': true},
              };
            }
            if (command == 'register') {
              return {'ok': false, 'error': '账号已存在'};
            }
            if (command == 'login') {
              return {
                'ok': true,
                'data': {'loggedIn': true, 'guest': true, 'name': '老设备'},
              };
            }
          }
          fail('unexpected request: $req');
        },
      );

      final account = await repository.ensureGuestSourceAccount('huangdou');
      expect(account.loggedIn, isTrue);
      expect(account.name, '老设备');
      expect(commands, ['', 'register', 'login']);
    },
  );
}
