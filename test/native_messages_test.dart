import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/native_messages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() => applyLanguage('en'));
  tearDown(() => applyLanguage('zh'));

  test('only native failures follow the active display language', () {
    const original = '本地文件缺失或不完整，请重新下载或选择在线播放';
    final failure = AppFailure.fromNative({
      'error': original,
      'code': 'local_media',
    });
    expect(failure.code, 'local_media');
    expect(
      failure.message,
      'The local file is missing or incomplete. Download it again or stream online',
    );
    expect('$failure', failure.message);
    expect(failure.rawMessage, original);
    expect(rawFailureMessage(failure), original);
    expect(
      rawFailureMessage(StateError('test')),
      StateError('test').toString(),
    );
    expect(AppFailure(original).message, original);
    applyLanguage('zh');
    expect(failure.message, original);
    expect('$failure', original);
    const warning = '榜单刷新失败（example.org HTTP 429，请在 3 秒后重试），显示上次取得的榜单。';
    expect(localizeNativeMessage(warning), warning);
  });

  test(
    'rate limit displays preserve the original response, code and retry instant',
    () {
      const original = 'example.org HTTP 403：Cloudflare 拒绝了当前请求，请在 12 秒后重试';
      const response = {
        'ok': false,
        'error': original,
        'code': 'source_blocked',
        'retryAt': '2026-12-01T08:00:01.123456789+08:00',
      };
      final failure = AppFailure.fromNative(response);
      expect(
        '$failure',
        'example.org HTTP 403: Cloudflare blocked this request. Try again in 12 seconds',
      );
      expect(rawFailureMessage(failure), original);
      expect(failure.code, 'source_blocked');
      expect(failure.retryAt, DateTime.utc(2026, 12, 1, 0, 0, 1, 123, 456));
      expect(
        localizeNativeMessage('example.org HTTP 429，请在 1 秒后重试'),
        'example.org HTTP 429. Try again in 1 second',
      );
      expect(
        localizeNativeMessage('example.org HTTP 200：站点要求浏览器验证，当前请求无法通过'),
        'example.org HTTP 200: The site requires browser verification that this request cannot pass',
      );
      final fallback = AppFailure.fromNative({'retryAt': 'invalid'});
      expect(fallback.message, 'Failed to load. Please try again');
      expect(fallback.retryAt, isNull);
      expect(fallback.code, isEmpty);
    },
  );

  test(
    'unrecognized source text, account checks and diagnostics stay intact',
    () {
      for (final text in [
        '',
        'context deadline exceeded',
        '  自定义站源：播放凭证刷新失败；地址无效\n',
        '验证码错误，请重试',
        '安全验证失败',
        '该账号已注册，用户名已存在',
        '红果 App 取流失败：站源需要登录',
        '自定义站点 HTTP 403：请明天再来，请在 30 秒后重试',
        '剧集已下架或不存在',
        'https://example.org/下载地址无效',
        'https://example.org/连接失败：原始内容',
        'Error: 站点连接失败：来自第三方',
        'open D:\\片库\\地址无效: access denied',
      ]) {
        final failure = AppFailure.fromNative({
          'error': text,
          'code': 'source_login',
        });
        expect(failure.message, text, reason: text);
        expect(failure.code, 'source_login');
        expect(rawFailureMessage(failure), text);
      }
    },
  );

  test('download and storage messages retain media, paths and HTTP status', () {
    const path = r'open D:\剧库\下载地址无效；{0}.mp4: access denied';
    expect(
      localizeNativeMessage('无法检查目标目录：$path'),
      'Could not check the destination folder: $path',
    );
    expect(
      localizeNativeMessage('下载目录正在迁移，请稍后重试'),
      'Moving the download folder. Try again later',
    );
    expect(
      localizeNativeMessage(
        '下载地址返回的类型是 text/html; charset=utf-8，不是视频，请刷新下载地址后重试',
      ),
      'The download URL returned text/html; charset=utf-8 instead of video. Refresh the URL and try again',
    );
    expect(
      localizeNativeMessage('媒体服务器返回 HTTP 503，请稍后重试'),
      'The media server returned HTTP 503. Try again later',
    );
    expect(
      localizeNativeMessage('播放列表没有可下载的媒体'),
      'No downloadable media in the playlist',
    );
    expect(
      localizeNativeMessage('保存下载记录失败，请检查剩余存储空间'),
      'Could not save download records. Check free space',
    );
    expect(localizeNativeMessage('已读取系统静态代理'), 'Static system proxy loaded');
  });

  test('network failure keeps the connection error before DNS details', () {
    expect(
      localizeNativeMessage(
        '资源 cdn.example.org 连接失败: dial tcp: timeout（备用 DNS 没有查到可再尝试的地址）',
      ),
      'Could not connect to cdn.example.org: dial tcp: timeout (fallback DNS returned no other addresses)',
    );
    expect(
      localizeNativeMessage(
        '资源 cdn.example.org 连接失败: connection refused（备用 DNS 查询失败：DoH 未返回可用公网地址：非公网地址：::1）',
      ),
      'Could not connect to cdn.example.org: connection refused (fallback DNS lookup failed: DoH returned no usable public address: Non-public address: ::1)',
    );
  });

  test('network failures translate nested Go errors without changing URLs', () {
    const url = 'https://cdn.example.org/测试?[redacted]';
    final text = localizeNativeMessage(
      '下载连接失败：Get "$url": 资源 cdn.example.org 连接失败（备用 DNS 查询失败：DoH 未返回可用公网 IPv4 地址：非公网地址：10.0.0.2）: dial tcp: timeout',
    );
    expect(
      text,
      'Download connection failed: Get "$url": Could not connect to cdn.example.org (fallback DNS lookup failed: DoH returned no usable public IPv4 address: Non-public address: 10.0.0.2): dial tcp: timeout',
    );
    expect(localizeNativeMessage(text), text);
    expect(
      localizeNativeMessage('示例源请求失败：已尝试 3 个域名，最后错误：播放凭证刷新失败'),
      '示例源 request failed after trying 3 domains. Last error: Could not refresh the playback token',
    );
    expect(
      localizeNativeMessage('获取播放列表失败: 第三方返回的错误'),
      'Could not get the playlist: 第三方返回的错误',
    );
  });

  test('warning composition keeps internal punctuation and source details', () {
    const persistence = '剧库尚未保存，最新结果仅在本次运行中保留；请检查剩余空间和存储权限后重试保存';
    final warning = localizeNativeMessage(
      '站源自定义；提示；$persistence；推荐位置已失效，请刷新推荐',
    );
    expect(warning, startsWith('站源自定义；提示; The library could not be saved.'));
    expect(warning, endsWith('Refresh recommendations'));
    expect(
      localizeNativeMessage(
        '榜单刷新失败（example.org HTTP 429，请在 5 秒后重试），显示上次取得的榜单。',
      ),
      'Could not refresh rankings (example.org HTTP 429. Try again in 5 seconds). Showing the previous rankings.',
    );
  });

  test('module errors keep filenames, limits, versions and source names', () {
    expect(
      localizeNativeMessage(
        '读取模块索引失败：模块仓库索引格式无效，请检查订阅地址；HTTP 503；索引格式为第 5 版，请更新应用',
      ),
      'Could not read the module index: Invalid module repository index. Check the subscription URL; HTTP 503; Index format version 5. Update the app',
    );
    expect(
      localizeNativeMessage('下载 测试源{1} 的 main.js 失败：文件校验不符；文件超过 4 MB'),
      'Could not download main.js for 测试源{1}: File checksum mismatch; File exceeds 4 MB',
    );
    expect(
      localizeNativeMessage('模块接口版本为 3，当前应用支持 1~2'),
      'Module API version 3. This app supports versions 1–2',
    );
    expect(
      localizeNativeMessage('模块标识或别名 "abc" 与已有站源 "测试" 重复'),
      'Module ID or alias "abc" conflicts with existing source "测试"',
    );
    expect(
      localizeNativeMessage('动态域名 cdn.example.org 仅允许 HTTPS 访问'),
      'Dynamic host cdn.example.org requires HTTPS',
    );
    expect(
      localizeNativeMessage('manifest.json 超过 64 KB'),
      'manifest.json exceeds 64 KB',
    );
  });

  test(
    'cast, playback, danmaku and poster messages preserve device details',
    () {
      expect(
        localizeNativeMessage('投屏设备「客厅 {0}」拒绝了 Play 操作（错误码 701 暂不允许）'),
        'Casting device “客厅 {0}” rejected Play (error code 701 暂不允许)',
      );
      expect(localizeNativeMessage('播放会话已过期'), 'Playback session expired');
      expect(
        localizeNativeMessage('本集暂不支持弹幕'),
        "Danmaku isn't available for this episode",
      );
      expect(
        localizeNativeMessage('海报请求失败：HTTP 404'),
        'Poster request failed: HTTP 404',
      );
    },
  );
}
