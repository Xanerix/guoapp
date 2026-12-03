import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../mcp/mcp_settings.dart';
import '../widgets/group_card.dart';
import 'settings_rows.dart';

class McpCard extends StatefulWidget {
  const McpCard({super.key});

  @override
  State<McpCard> createState() => _McpCardState();
}

class _McpCardState extends State<McpCard> {
  @override
  void initState() {
    super.initState();
    unawaited(McpSettings.instance.load());
  }

  Future<void> _editPort() async {
    final controller = TextEditingController(
      text: '${McpSettings.instance.port}',
    );
    final port = await showDialog<int>(
      context: context,
      builder: (context) => _PortDialog(controller: controller),
    );
    controller.dispose();
    if (port == null) return;
    await McpSettings.instance.setPort(port);
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已复制')));
  }

  String _clientConfig() => jsonEncode({
    'mcpServers': {
      'guoapp': {
        'type': 'http',
        'url': McpSettings.instance.urls.firstOrNull ?? '',
        'headers': {'Authorization': 'Bearer ${McpSettings.instance.token}'},
      },
    },
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: McpSettings.instance,
    builder: (context, _) {
      final settings = McpSettings.instance;
      final urls = settings.urls;
      return SettingsCard(
        children: [
          SwitchTile(
            title: tr('MCP 调试服务'),
            subtitle: tr('允许局域网内的 MCP 客户端查看日志、调试与安装站源模块'),
            value: settings.enabled,
            onChanged: (value) => unawaited(settings.setEnabled(value)),
          ),
          if (settings.enabled)
            SettingsTile(
              title: tr('MCP 端口'),
              subtitle:
                  settings.error ??
                  (settings.running ? tr('服务运行中，仅同一局域网可访问') : null),
              value: '${settings.port}',
              onTap: () => unawaited(_editPort()),
            ),
          if (settings.enabled && urls.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final url in urls)
                    SelectableText(
                      url,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: SelectableText(
                      '${tr('令牌')}：${settings.token}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      TextButton.icon(
                        onPressed: () => unawaited(_copy(urls.first)),
                        icon: const Icon(Icons.link_rounded, size: 18),
                        label: Text(tr('复制地址')),
                      ),
                      TextButton.icon(
                        onPressed: () => unawaited(_copy(_clientConfig())),
                        icon: const Icon(
                          Icons.settings_ethernet_rounded,
                          size: 18,
                        ),
                        label: Text(tr('复制客户端配置')),
                      ),
                      TextButton.icon(
                        onPressed: () => unawaited(settings.resetToken()),
                        icon: const Icon(Icons.key_rounded, size: 18),
                        label: Text(tr('重置令牌')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

class _PortDialog extends StatelessWidget {
  const _PortDialog({required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('MCP 端口'),
    content: TextField(
      controller: controller,
      autofocus: true,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(5),
      ],
      decoration: const InputDecoration(
        labelText: '端口',
        helperText: '1024 - 65535，默认 ${McpSettings.defaultPort}',
      ),
      onSubmitted: (value) => _save(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('取消')),
      ),
      TextButton(
        onPressed: () => _save(context, controller.text),
        child: Text(tr('保存')),
      ),
    ],
  );

  void _save(BuildContext context, String value) {
    final port = int.tryParse(value.trim());
    if (port == null || port < 1024 || port > 65535) return;
    Navigator.pop(context, port);
  }
}
