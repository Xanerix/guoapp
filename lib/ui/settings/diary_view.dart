import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../diary_service.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'settings_rows.dart';

final _failure = RegExp('err|fail|exception|异常|失败', caseSensitive: false);

class DiaryView extends StatefulWidget {
  const DiaryView({super.key});

  @override
  State<DiaryView> createState() => _DiaryViewState();
}

class _DiaryViewState extends State<DiaryView> {
  final _scroll = ScrollController();
  var _focused = false;

  @override
  void initState() {
    super.initState();
    DiaryService.refreshNativeLogs().whenComplete(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    if (step < 0 && position.pixels <= 0) return KeyEventResult.ignored;
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: DiaryService.fullText));
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('日记已复制'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StaggerWave(
          wave: 0,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              desktop ? 6 : 12,
              0,
              desktop ? 6 : 12,
              8,
            ),
            child: Row(
              spacing: 8,
              children: [
                if (desktop) ...[
                  DesktopToolbarButton(
                    onPressed: _copy,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [
                        const Icon(Icons.copy_rounded, size: 16),
                        Text(tr('复制全部')),
                      ],
                    ),
                  ),
                  DesktopToolbarButton(
                    onPressed: DiaryService.clear,
                    color: colors.onSurfaceVariant,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [
                        const Icon(Icons.delete_outline_rounded, size: 16),
                        Text(tr('清空')),
                      ],
                    ),
                  ),
                ] else ...[
                  FocusRing(
                    radius: 999,
                    child: TextButton.icon(
                      onPressed: _copy,
                      icon: const Icon(Icons.copy_rounded),
                      label: Text(tr('复制全部')),
                    ),
                  ),
                  FocusRing(
                    radius: 999,
                    child: TextButton.icon(
                      onPressed: DiaryService.clear,
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: Text(tr('清空')),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        Expanded(
          child: StaggerWave(
            wave: 1,
            child: ValueListenableBuilder(
              valueListenable: DiaryService.revision,
              builder: (context, _, _) {
                final entries = DiaryService.entries.reversed.toList();
                if (entries.isEmpty) {
                  return StatusView(
                    title: tr('暂无日记记录'),
                    icon: Icons.receipt_long_outlined,
                  );
                }
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    desktop ? 6 : 16,
                    0,
                    desktop ? 6 : 16,
                    desktop ? 6 : 16,
                  ),
                  child: Focus(
                    onFocusChange: (focused) =>
                        setState(() => _focused = focused),
                    onKeyEvent: (_, event) => _onKey(event),
                    child: Material(
                      color: desktop
                          ? desktopSettingsCardColor(colors)
                          : colors.surfaceContainer,
                      shape: desktop
                          ? smoothShape(
                              AppRadius.item,
                              side: BorderSide(
                                color: focusVisible(_focused)
                                    ? colors.primary
                                    : desktopSettingsBorderColor(colors),
                                width: focusVisible(_focused) ? 1.5 : 1,
                              ),
                            )
                          : RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: focusVisible(_focused)
                                  ? BorderSide(
                                      color: colors.onSurface,
                                      width: 2,
                                    )
                                  : BorderSide.none,
                            ),
                      clipBehavior: Clip.antiAlias,
                      child: SelectionArea(
                        child: ListView.builder(
                          controller: _scroll,
                          padding: const EdgeInsets.all(12),
                          itemCount: entries.length,
                          itemBuilder: (context, index) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(
                              entries[index],
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                color: _failure.hasMatch(entries[index])
                                    ? colors.error
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
