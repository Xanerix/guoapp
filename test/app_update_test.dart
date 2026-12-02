import 'package:duanju_app/app_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('拆分架构 APK 的版本号还原为构建号', () {
    expect(baseBuildNumber('101'), 101);
    expect(baseBuildNumber('2101'), 101);
    expect(baseBuildNumber('4101'), 101);
    expect(baseBuildNumber(''), 0);
  });

  test('展示版本号按需附加构建通道', () {
    expect(formatDisplayVersion('2.0.7', channel: ''), '2.0.7');
    expect(
      formatDisplayVersion(
        '2.0.7',
        channel: 'pre-release · 20261203 · 70c0876',
      ),
      '2.0.7 (pre-release · 20261203 · 70c0876)',
    );
    expect(formatDisplayVersion('', channel: 'pre-release'), '');
  });
}
