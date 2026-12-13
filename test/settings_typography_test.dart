import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/settings/settings_rows.dart';
import 'package:duanju_app/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('settings values and switches share the same title typography', (
    tester,
  ) async {
    final theme = AppTheme.build(
      Colors.indigo,
      Brightness.light,
      television: false,
    );
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.phone,
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            body: SizedBox(
              width: 390,
              child: SettingsCard(
                children: [
                  ValueTile<int>(
                    title: '解码方式',
                    subtitle: '硬解失败自动回退软解，下次播放生效',
                    options: const {0: '默认（硬解优先）'},
                    value: 0,
                    onChanged: (_) {},
                  ),
                  SwitchTile(
                    title: '兼容渲染',
                    subtitle: '关闭 Impeller 改用 Skia，需重启生效',
                    value: false,
                    onChanged: (_) {},
                  ),
                  const SwitchTile(
                    title: '预开下一集',
                    value: false,
                    onChanged: null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    TextStyle style(String label) => tester
        .widget<RichText>(
          find.descendant(
            of: find.text(label),
            matching: find.byType(RichText),
          ),
        )
        .text
        .style!;

    final title = style('解码方式');
    expect(title.fontSize, theme.textTheme.titleSmall!.fontSize);
    expect(title.fontWeight, theme.textTheme.titleSmall!.fontWeight);
    expect(style('兼容渲染'), title);
    expect(style('预开下一集').color, theme.disabledColor);
    expect(style('关闭 Impeller 改用 Skia，需重启生效'), style('硬解失败自动回退软解，下次播放生效'));
  });
}
