import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../diagnostic_bundle.dart';
import '../../diary_service.dart';
import '../../runtime_diagnostics.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/destructive_confirmation.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import 'settings_rows.dart';

enum _Run { all, current, previous }

class DiaryView extends StatefulWidget {
  const DiaryView({super.key});

  @override
  State<DiaryView> createState() => _DiaryViewState();
}

class _DiaryViewState extends State<DiaryView> {
  final _scroll = ScrollController();
  var _focused = false;
  var _busy = false;
  var _run = _Run.all;
  var _module = '';
  var _level = '';

  @override
  void initState() {
    super.initState();
    _refresh(initial: true);
  }

  @override
  void dispose() {
    DiaryService.releaseHistory();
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
    final target = (position.pixels + step).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return KeyEventResult.ignored;
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  Future<void> _perform(String failure, Future<String?> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? message;
    try {
      message = await work();
    } catch (error) {
      message = error is PlatformException && error.code == 'explorer_not_found'
          ? tr('当前设备没有系统文件管理器，无法选择或保存文件')
          : failure;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _refresh({bool initial = false}) =>
      _perform(tr('刷新日志失败，请重试'), () async {
        await DiaryService.refreshNativeLogs();
        return initial ? null : tr('日志已刷新');
      });

  Future<void> _loadOlder() => _perform(tr('加载更早记录失败，请重试'), () async {
    await DiaryService.loadOlder();
    return DiaryService.hasMore ? null : tr('已加载到最早记录');
  });

  Future<void> _share(List<DiaryRecord> entries, {required bool export}) =>
      _perform(export ? tr('导出失败') : tr('复制日志失败，请重试'), () async {
        final text = StringBuffer();
        const androidClipboardMaxCodeUnits = 256 * 1024;
        for (final entry in entries) {
          if (text.isNotEmpty) text.writeln();
          text.write(entry.text);
          if (!export &&
              Platform.isAndroid &&
              text.length > androidClipboardMaxCodeUnits) {
            return tr('日志过大，无法复制。请缩小筛选范围或导出文本文件。');
          }
        }
        if (!export) {
          await Clipboard.setData(ClipboardData(text: text.toString()));
          return tr('已复制 {0} 条日志', [entries.length]);
        }
        final saved = await FilePicker.saveFile(
          fileName:
              '$appSlug-logs-${DateTime.now().millisecondsSinceEpoch}.txt',
          bytes: utf8.encode(text.toString()),
          mimeType: 'text/plain',
        );
        return saved == null ? null : tr('已导出 {0} 条日志', [entries.length]);
      });

  Future<void> _export(List<DiaryRecord> entries) async {
    final runtime = RuntimeDiagnostics.instance;
    final previous = DiaryService.previousRun;
    final logPath = DiaryService.nativeLogPath;
    final offerDump =
        runtime.canDump &&
        entries.any(
          (e) =>
              e.run == previous && e.event == 'app.exit' && e.level == 'error',
        ) &&
        await DiagnosticBundle.previousDump(previous, logPath) != null;
    if (!mounted) return;
    final type = await showOptionDialog<String>(
      context,
      title: tr('导出日志'),
      options: {
        'txt': tr('日志文本（TXT）'),
        'zip': tr('诊断包（ZIP，含设备与系统信息）'),
        if (offerDump) 'dump': tr('诊断包和上次 Windows 转储（含敏感数据）'),
      },
      selected: null,
    );
    if (!mounted || type == null) return;
    if (type == 'txt') return _share(entries, export: true);
    if (type == 'dump') {
      final confirm = await showDestructiveConfirmation(
        context,
        title: tr('包含未脱敏的内存转储？'),
        message: tr('转储可能包含账号、令牌或播放内容。请勿将此文件附在公开的 Issue 中。'),
        action: tr('包含转储'),
      );
      if (!mounted || confirm != true || !runtime.canDump) return;
    }
    await _perform(tr('导出失败'), () async {
      final bytes = await DiagnosticBundle.build(
        entries,
        current: DiaryService.currentRun,
        previous: previous,
        environment: runtime.environment,
        dumpLogPath: type == 'dump' ? logPath : null,
      );
      if (!mounted || type == 'dump' && !runtime.canDump) return null;
      final saved = await FilePicker.saveFile(
        fileName:
            '$appSlug-diagnostics-${DateTime.now().millisecondsSinceEpoch}.zip',
        bytes: bytes,
        mimeType: 'application/zip',
      );
      return saved == null ? null : tr('已导出 {0} 条日志', [entries.length]);
    });
  }

  Future<void> _toggleDump() async {
    final runtime = RuntimeDiagnostics.instance;
    final enable = !runtime.dumpEnabled;
    if (enable) {
      final confirm = await showDestructiveConfirmation(
        context,
        title: tr('本次运行启用 Windows 转储？'),
        message: tr('崩溃时在本机保存一份小型内存转储，可能包含敏感数据。重启、切换用户或进入无痕后自动关闭。'),
        action: tr('启用转储'),
      );
      if (!mounted || confirm != true) return;
    }
    await _perform(tr('更改转储设置失败'), () async {
      await runtime.setDumpEnabled(enable);
      return null;
    });
  }

  Future<void> _clear() async {
    final confirmed = await showDestructiveConfirmation(
      context,
      title: tr('清空全部应用日志？'),
      message: tr('将永久删除本机所有应用日志，包括未加载和不符合筛选条件的记录。已导出的文件会保留。'),
      action: tr('清空全部'),
    );
    if (!mounted || confirmed != true) return;
    await _perform(tr('清空日志失败，请刷新后重试'), () async {
      await DiaryService.clear();
      _run = _Run.all;
      _module = _level = '';
      return tr('应用日志已清空');
    });
  }

  Widget _filter<T extends Object>(
    String title,
    T value,
    Map<T, String> options,
    ValueChanged<T> select,
  ) => FocusRing(
    child: TextButton.icon(
      iconAlignment: IconAlignment.end,
      icon: const Icon(Icons.expand_more_rounded, size: 18),
      label: Text(
        options[value]!,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onPressed: () async {
        final next = await showOptionDialog<T>(
          context,
          title: title,
          options: options,
          selected: value,
        );
        if (!mounted || next == null || next == value) return;
        setState(() => select(next));
        if (_scroll.hasClients) _scroll.jumpTo(0);
      },
    ),
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: DiaryService.revision,
    builder: (context, _, _) {
      final records = DiaryService.records;
      final modules = {
        if (_module.isNotEmpty) _module,
        for (final e in records) e.module,
      }..remove('');
      final run = switch (_run) {
        _Run.all => null,
        _Run.current => DiaryService.currentRun,
        _Run.previous => DiaryService.previousRun,
      };
      final entries = [
        for (final record in records)
          if ((_run == _Run.all || record.run == run) &&
              (_module.isEmpty || _module == record.module) &&
              (_level.isEmpty || _level == record.level))
            record,
      ];
      final desktop = AppScope.formFactorOf(context) == FormFactor.window;
      final television = AppScope.of(context).television;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final exit = DiaryService.exitSummary;
      final inset = desktop ? 6.0 : 16.0;
      Widget action(IconData icon, String label, VoidCallback? onPressed) {
        final press = _busy ? null : onPressed;
        if (desktop) {
          return DesktopToolbarButton(
            onPressed: press,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Icon(icon, size: 16),
                Flexible(child: Text(label)),
              ],
            ),
          );
        }
        return FocusRing(
          child: TextButton.icon(
            onPressed: press,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
        );
      }

      final toolbar = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 4,
            children: [
              _filter(tr('运行范围'), _run, {
                _Run.all: tr('全部运行'),
                _Run.current: tr('本次运行'),
                _Run.previous: tr('上次运行'),
              }, (value) => _run = value),
              _filter(tr('模块'), _module, {
                '': tr('全部模块'),
                for (final name in modules.toList()..sort()) name: name,
              }, (value) => _module = value),
              _filter(tr('日志级别'), _level, {
                '': tr('全部级别'),
                'info': tr('信息'),
                'warning': tr('警告'),
                'error': tr('错误'),
              }, (value) => _level = value),
            ],
          ),
          if (exit != null && _run != _Run.current)
            Text(exit.isEmpty ? tr('上次退出原因不可用') : tr('上次退出：{0}', [exit])),
          Text(
            tr('已加载 {0} 条，仅复制和导出符合筛选的 {1} 条日志', [
              records.length,
              entries.length,
            ]),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          Wrap(
            spacing: 4,
            children: [
              action(Icons.refresh_rounded, tr('刷新'), _refresh),
              action(
                Icons.copy_rounded,
                tr('复制'),
                entries.isEmpty ? null : () => _share(entries, export: false),
              ),
              action(
                Icons.save_alt_rounded,
                tr('导出'),
                entries.isEmpty ? null : () => _export(entries),
              ),
              if (RuntimeDiagnostics.instance.canDump)
                action(
                  Icons.memory_rounded,
                  RuntimeDiagnostics.instance.dumpEnabled
                      ? tr('关闭转储')
                      : tr('启用转储'),
                  _toggleDump,
                ),
              action(Icons.delete_outline_rounded, tr('清空全部'), _clear),
              if (DiaryService.hasMore)
                action(Icons.history_rounded, tr('加载更早记录'), _loadOlder),
            ],
          ),
        ],
      );
      return Padding(
        padding: EdgeInsets.fromLTRB(inset, 0, inset, inset),
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StaggerWave(
                wave: 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight * .6,
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    child: television
                        ? MediaQuery(
                            data: MediaQuery.of(context).copyWith(
                              navigationMode: NavigationMode.directional,
                            ),
                            child: toolbar,
                          )
                        : toolbar,
                  ),
                ),
              ),
              SizedBox(
                height: 4,
                child: _busy ? const LinearProgressIndicator() : null,
              ),
              Expanded(
                child: StaggerWave(
                  wave: 1,
                  child: entries.isEmpty
                      ? _empty(records.isEmpty)
                      : _logCard(entries, colors, desktop),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _empty(bool noRecords) {
    if (_busy) return StatusView.loading();
    return StatusView(
      title: _run == _Run.previous && DiaryService.previousRun == null
          ? tr('未找到上次运行记录')
          : noRecords
          ? tr('暂无应用日志')
          : tr('没有符合筛选条件的日志'),
      icon: Icons.receipt_long_outlined,
    );
  }

  Widget _logCard(List<DiaryRecord> entries, ColorScheme colors, bool desktop) {
    final list = ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.all(12),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[entries.length - 1 - index];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text(
            entry.text,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: switch (entry.level) {
                'error' => colors.error,
                'warning' => colors.onSurface,
                _ => colors.onSurfaceVariant,
              },
            ),
          ),
        );
      },
    );
    final card = Material(
      color: desktop
          ? desktopSettingsCardColor(colors)
          : colors.surfaceContainer,
      shape: desktop
          ? smoothShape(
              AppRadius.item,
              side: BorderSide(color: desktopSettingsBorderColor(colors)),
            )
          : smoothShape(
              20,
              side: focusVisible(_focused)
                  ? BorderSide(color: colors.onSurface, width: 2)
                  : BorderSide.none,
            ),
      clipBehavior: Clip.antiAlias,
      child: AppScope.of(context).television
          ? list
          : SelectionArea(child: list),
    );
    return desktop
        ? card
        : Focus(
            onFocusChange: (focused) => setState(() => _focused = focused),
            onKeyEvent: (_, event) => _onKey(event),
            child: card,
          );
  }
}
