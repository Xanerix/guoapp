import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/slider_tile.dart';

class InterfaceScaleTile extends StatefulWidget {
  const InterfaceScaleTile({super.key});

  @override
  State<InterfaceScaleTile> createState() => _InterfaceScaleTileState();
}

class _InterfaceScaleTileState extends State<InterfaceScaleTile> {
  late Future<int?> _scale = AppDevice.interfaceScale();

  Future<void> _choose(int current) async {
    var selected = current;
    var percent = current > 0 ? current : 100;
    final value = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          Widget option(int value, String title, String subtitle) => TileFocus(
            builder: (node) => ListTile(
              focusNode: node,
              autofocus: value == current,
              contentPadding: EdgeInsets.zero,
              title: Text(title),
              subtitle: Text(subtitle),
              selected: selected == value,
              trailing: selected == value
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => update(() => selected = value),
            ),
          );

          return AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 20,
            ),
            title: Text(tr('界面缩放')),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  option(AppDevice.scaleAuto, tr('自动'), tr('按设备调整（默认）')),
                  option(AppDevice.scaleSystem, tr('跟随系统'), tr('使用系统显示大小')),
                  option(percent, tr('自定义'), tr('以自动大小为 100%')),
                  if (selected > 0)
                    SliderTile(
                      title: tr('界面缩放'),
                      value: percent.toDouble(),
                      min: 50,
                      max: 150,
                      divisions: 20,
                      label: (value) => '${value.round()}%',
                      onChanged: (next) => update(() {
                        percent = next.round();
                        selected = percent;
                      }),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    tr('需要重启应用才能生效，正在进行的下载会中断。'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            actions: [
              FocusRing(
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr('取消')),
                ),
              ),
              FocusRing(
                child: FilledButton(
                  onPressed: selected == current
                      ? null
                      : () => Navigator.pop(context, selected),
                  child: Text(tr('应用并重启')),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (value == null || !mounted) return;
    if (!await AppDevice.setInterfaceScale(value) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('界面缩放未能保存，请重试'))));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<int?>(
    future: _scale,
    builder: (context, snapshot) {
      final value = snapshot.data;
      final ready = snapshot.connectionState == ConnectionState.done;
      return SettingsTile(
        title: tr('界面缩放'),
        enabled: ready,
        subtitle: ready && value == null ? tr('读取失败，请重试') : null,
        value: switch (value) {
          null => null,
          AppDevice.scaleAuto => tr('自动'),
          AppDevice.scaleSystem => tr('跟随系统'),
          _ => '$value%',
        },
        onTap: () {
          if (value == null) {
            setState(() => _scale = AppDevice.interfaceScale());
          } else {
            _choose(value);
          }
        },
      );
    },
  );
}
