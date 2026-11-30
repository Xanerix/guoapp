import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_account.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/source_fixture.dart';

void main() {
  setUp(installSourceFixture);
  tearDown(() => applyLanguage('zh'));

  test(
    'generic source account defaults to identifier and password without captcha',
    () {
      final account = SourceAccount.fromJson({'loggedIn': false, 'name': ''});
      expect(account.loggedIn, isFalse);
      expect(account.usesSliderCaptcha, isFalse);
      expect(account.registerUrl, isEmpty);
      expect(account.fields, isEmpty);
      final fields = account.effectiveFields;
      expect(fields.map((f) => f.key), ['identifier', 'password']);
      expect(fields[0].obscure, isFalse);
      expect(fields[1].obscure, isTrue);
      expect(fields.every((f) => f.required), isTrue);
    },
  );

  test('parses custom fields, hint, registerUrl and slider captcha', () {
    final account = SourceAccount.fromJson({
      'loggedIn': true,
      'name': 'alice',
      'hint': '请输入站点地址和凭证',
      'registerUrl': 'https://example.com/register',
      'captcha': 'slider',
      'fields': [
        {
          'key': 'server',
          'label': '服务器地址',
          'type': 'url',
          'hint': 'https://example.com',
        },
        {
          'name': 'token',
          'label': '访问令牌',
          'type': 'multiline',
          'required': false,
          'maxLength': 2048,
        },
        {'key': '   ', 'label': 'ignored'},
      ],
    });
    expect(account.loggedIn, isTrue);
    expect(account.name, 'alice');
    expect(account.hint, '请输入站点地址和凭证');
    expect(account.registerUrl, 'https://example.com/register');
    expect(validAccountRegisterUrl(account.registerUrl), isTrue);
    expect(account.usesSliderCaptcha, isTrue);
    expect(account.effectiveFields, hasLength(2));
    expect(account.effectiveFields[0].key, 'server');
    expect(account.effectiveFields[0].url, isTrue);
    expect(account.effectiveFields[0].effectiveMaxLength, 128);
    expect(account.effectiveFields[1].key, 'token');
    expect(account.effectiveFields[1].multiline, isTrue);
    expect(account.effectiveFields[1].required, isFalse);
    expect(account.effectiveFields[1].effectiveMaxLength, 2048);
  });

  test(
    'validAccountRegisterUrl accepts only http and https urls with host',
    () {
      expect(validAccountRegisterUrl('https://example.com/signup'), isTrue);
      expect(validAccountRegisterUrl('http://127.0.0.1:8080/reg'), isTrue);
      expect(validAccountRegisterUrl('javascript:alert(1)'), isFalse);
      expect(validAccountRegisterUrl('file:///etc/passwd'), isFalse);
      expect(validAccountRegisterUrl('https://'), isFalse);
      expect(validAccountRegisterUrl(''), isFalse);
    },
  );

  test(
    'sourceAccountAvailable reflects any installed site declaring account',
    () {
      SourceSite.install([
        const SourceSite('hongguo', '红果', '', available: true, account: false),
        const SourceSite('newsite', '新站源', '', available: true, account: true),
        const SourceSite(
          'disabled',
          '不可用',
          '',
          available: false,
          account: true,
        ),
      ]);
      expect(sourceAccountAvailable('hongguo'), isFalse);
      expect(sourceAccountAvailable('newsite'), isTrue);
      expect(sourceAccountAvailable('disabled'), isFalse);
      expect(sourceAccountAvailable('unknown'), isFalse);
    },
  );

  test('slider captcha track encodes expected json payload', () {
    const track = SliderCaptchaTrack(
      backgroundWidth: 300,
      backgroundHeight: 150,
      templateWidth: 50,
      templateHeight: 150,
      startTime: 1000,
      stopTime: 1500,
      points: [
        SliderCaptchaPoint(0, 0, 'down', 0),
        SliderCaptchaPoint(42, 1, 'up', 500),
      ],
    );
    expect(track.toJson(), {
      'bgImageWidth': 300,
      'bgImageHeight': 150,
      'templateImageWidth': 50,
      'templateImageHeight': 150,
      'startTime': 1000,
      'stopTime': 1500,
      'trackList': [
        {'x': 0, 'y': 0, 'type': 'down', 't': 0},
        {'x': 42, 'y': 1, 'type': 'up', 't': 500},
      ],
    });
  });

  test('parses guest auto registration flag', () {
    expect(SourceAccount.fromJson({'guest': true}).guest, isTrue);
    expect(const SourceAccount().guest, isFalse);
  });
}
