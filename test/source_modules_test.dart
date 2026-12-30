import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() => applyLanguage('zh'));
  tearDown(() => applyLanguage('zh'));

  test(
    'subscription URLs are normalized and reject credentials and fragments',
    () {
      ModuleSubscription parse(String url) =>
          ModuleSubscription.fromJson({'name': ' Test ', 'url': url});
      final subscription = parse(
        ' https://EXAMPLE.org:443/test/../index.json ',
      );
      expect(subscription.name, 'Test');
      expect(subscription.url, 'https://example.org/index.json');
      expect(subscription.enabled, isTrue);
      for (final url in [
        'http://example.org',
        'https://a:b@example.org',
        'https://example.org/#test',
        'https:///missing',
        'bad url',
      ]) {
        expect(() => parse(url), throwsFormatException);
      }
    },
  );

  test('module index offers only newer versions', () {
    expect(isNewerModuleVersion('1.0.1', '1.0.0'), isTrue);
    expect(isNewerModuleVersion('1.10.0', '1.9.9'), isTrue);
    expect(isNewerModuleVersion('2.0.0', '1.99.99'), isTrue);
    expect(isNewerModuleVersion('1.0.0', '1.0.0'), isFalse);
    expect(isNewerModuleVersion('1.0.0', '1.0.1'), isFalse);
    expect(isNewerModuleVersion('1.0.0', 'dev'), isTrue);
    expect(isNewerModuleVersion('1.0.0', ''), isTrue);
    expect(isNewerModuleVersion('latest', '1.0.0'), isFalse);
  });

  test('parses legacy v1 and v2 dynamic host module payloads', () {
    final legacy = SourceModule.fromJson({
      'id': 'legacy',
      'name': '旧模块',
      'hosts': ['a.example.com'],
    });
    expect(legacy.api, 1);
    expect(legacy.dynamicHosts, isNull);

    final dynamicMod = SourceModule.fromJson({
      'id': 'rotating',
      'name': '轮换站',
      'api': 2,
      'hosts': ['nav.example.com'],
      'capabilities': ['account'],
      'dynamicHosts': {
        'mode': 'discovered',
        'sources': ['nav.example.com'],
        'max': 4,
        'httpsOnly': true,
        'includeSubdomains': true,
        'active': ['a1b2.xyz'],
      },
    });
    expect(dynamicMod.api, 2);
    expect(dynamicMod.dynamicHosts, isNotNull);
    expect(dynamicMod.dynamicHosts!.isDiscovered, isTrue);
    expect(dynamicMod.dynamicHosts!.isScript, isFalse);
    expect(dynamicMod.dynamicHosts!.sources, ['nav.example.com']);
    expect(dynamicMod.dynamicHosts!.max, 4);
    expect(dynamicMod.dynamicHosts!.httpsOnly, isTrue);
    expect(dynamicMod.dynamicHosts!.includeSubdomains, isTrue);
    expect(dynamicMod.dynamicHosts!.active, ['a1b2.xyz']);
  });

  test('formats dynamic host descriptions and warning flags', () {
    const safeDiscovered = SourceModule(
      id: 'd1',
      name: '导航站',
      api: 2,
      dynamicHosts: DynamicHostPolicy(
        mode: 'discovered',
        sources: ['nav.example.com'],
        max: 4,
      ),
    );
    expect(isDynamicHostWarning(safeDiscovered), isFalse);
    expect(
      describeDynamicHostPolicy(safeDiscovered),
      '由 nav.example.com 动态发现的 HTTPS 公网域名（最多 4 个）',
    );

    const accountDiscovered = SourceModule(
      id: 'd2',
      name: '带账号导航站',
      api: 2,
      capabilities: ['account'],
      dynamicHosts: DynamicHostPolicy(
        mode: 'discovered',
        sources: ['nav.example.com'],
        max: 2,
        includeSubdomains: true,
      ),
    );
    expect(isDynamicHostWarning(accountDiscovered), isTrue);
    expect(
      describeDynamicHostPolicy(accountDiscovered),
      contains('账号凭证可能发往动态域名'),
    );

    const scriptMod = SourceModule(
      id: 's1',
      name: '脚本注册站',
      api: 2,
      dynamicHosts: DynamicHostPolicy(mode: 'script', max: 3, httpsOnly: false),
    );
    expect(isDynamicHostWarning(scriptMod), isTrue);
    expect(
      describeDynamicHostPolicy(scriptMod),
      '模块可自行注册任意 HTTP / HTTPS 公网域名（最多 3 个），请仅安装信任来源的模块',
    );

    applyLanguage('en');
    expect(
      describeDynamicHostPolicy(safeDiscovered),
      'Public HTTPS domains discovered from nav.example.com (up to 4)',
    );
    expect(
      describeDynamicHostPolicy(scriptMod),
      'Module can register any public HTTP / HTTPS domain (up to 3). Only install from trusted sources',
    );
  });
}
