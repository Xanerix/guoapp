import 'package:flutter/material.dart';

import '../../app_build.dart';
import '../../local_store.dart';
import '../../webdav_sync.dart';
import '../../webdav_sync_data.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import 'lan_webdav_dialog.dart';
import 'settings_rows.dart';
import 'settings_sections.dart';

class WebDavCard extends StatelessWidget {
  const WebDavCard({super.key, required this.store});

  final LocalStore store;

  Future<void> _openEditor(
    BuildContext context,
    WebDavSyncController controller, {
    WebDavConfig? draft,
    bool fromLan = false,
  }) async {
    final result = await showDialog<_ConfigResult>(
      context: context,
      builder: (_) => _WebDavConfigDialog(
        controller: controller,
        initial: draft ?? controller.config,
        hasExisting: controller.configured,
        fromLan: fromLan,
      ),
    );
    if (result == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (result.cleared) {
        await controller.clearConfig();
        messenger.showSnackBar(const SnackBar(content: Text('已清除 WebDAV 配置')));
        return;
      }
      final config = result.config!;
      await controller.saveConfig(config);
      if (config.autoSync && context.mounted) {
        try {
          final sync = await controller.syncNow();
          if (context.mounted) {
            messenger.showSnackBar(SnackBar(content: Text(sync.message)));
          }
        } catch (failure) {
          if (context.mounted) {
            messenger.showSnackBar(
              SnackBar(content: Text('配置已保存，但首次同步失败：$failure')),
            );
          }
        }
      } else if (context.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('WebDAV 配置已保存')));
      }
    } catch (failure) {
      if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('$failure')));
      }
    }
  }

  Future<void> _openLanConfig(
    BuildContext context,
    WebDavSyncController controller,
  ) async {
    final received = await showLanWebDavDialog(
      context,
      initial: controller.config,
    );
    if (received == null || !context.mounted) return;
    await _openEditor(context, controller, draft: received, fromLan: true);
  }

  Future<void> _syncNow(
    BuildContext context,
    WebDavSyncController controller,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await controller.syncNow();
      if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(result.message)));
      }
    } catch (failure) {
      if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('$failure')));
      }
    }
  }

  Future<void> _overwrite(
    BuildContext context,
    WebDavSyncController controller, {
    required bool push,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(push ? '用本机覆盖云端？' : '用云端覆盖本机？'),
        content: Text(
          push
              ? '将使用当前用户本机的追剧、更新状态和观看记录直接替换云端文件，其他设备未合并的改动会被覆盖。'
              : '将使用云端文件直接替换当前用户本机的追剧、更新状态和观看记录，本机未同步的改动会丢失。',
        ),
        actions: [
          FocusRing(
            radius: 20,
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
          ),
          FocusRing(
            radius: 20,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(push ? '覆盖云端' : '覆盖本机'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (push) {
        await controller.pushOverwrite();
        if (context.mounted) {
          messenger.showSnackBar(const SnackBar(content: Text('已用本机记录覆盖云端')));
        }
      } else {
        await controller.pullOverwrite();
        if (context.mounted) {
          messenger.showSnackBar(const SnackBar(content: Text('已用云端记录覆盖本机')));
        }
      }
    } catch (failure) {
      if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('$failure')));
      }
    }
  }

  String _syncSubtitle(WebDavSyncController controller) {
    if (controller.syncing) return '正在双向合并同步…';
    if (controller.lastError case final error?) {
      return '上次失败：$error';
    }
    if (controller.lastSyncAt case final time?) {
      return '上次同步：${_formatTime(time)}';
    }
    return '点击立即与云端双向合并追剧与观看记录';
  }

  String _formatTime(DateTime time) {
    final now = DateTime.now();
    final diff = now.difference(time);
    if (diff.inSeconds < 60 && !diff.isNegative) return '刚刚';
    if (diff.inMinutes < 60 && !diff.isNegative) return '${diff.inMinutes} 分钟前';
    String two(int value) => value.toString().padLeft(2, '0');
    final hm = '${two(time.hour)}:${two(time.minute)}';
    if (time.year == now.year &&
        time.month == now.month &&
        time.day == now.day) {
      return '今天 $hm';
    }
    return '${time.year}-${two(time.month)}-${two(time.day)} $hm';
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context).webDavSync;
    if (controller == null) return const SizedBox.shrink();
    final admin = store.profile.admin;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final configured = controller.configured;
        final busy = controller.syncing;
        return SettingsCard(
          children: [
            SettingsTile(
              title: 'WebDAV 云同步',
              subtitle: !admin
                  ? adminOnly
                  : configured
                  ? controller.config.displayLocation
                  : '同步追剧、更新状态与观看记录，多端自动双向合并',
              value: configured ? '已配置' : '未配置',
              enabled: admin && !busy,
              onTap: () => _openEditor(context, controller),
            ),
            SettingsTile(
              title: '局域网扫码配置',
              subtitle: admin ? '同一局域网下用手机或电脑扫码填写服务器与密码，适合电视端' : adminOnly,
              enabled: admin && !busy,
              onTap: () => _openLanConfig(context, controller),
            ),
            if (configured) ...[
              SwitchTile(
                title: '自动同步',
                subtitle: admin ? '启动、切回前台以及追剧和播放进度变化时自动双向合并' : adminOnly,
                value: controller.config.autoSync,
                onChanged: admin
                    ? (value) =>
                          saveSetting(context, () => controller.setAutoSync(value))
                    : null,
              ),
              SettingsTile(
                title: '立即同步',
                subtitle: _syncSubtitle(controller),
                trailing: busy
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                enabled: !busy,
                onTap: () => _syncNow(context, controller),
              ),
              SettingsTile(
                title: '覆盖同步',
                subtitle: '用本机直接覆盖云端，或用云端直接覆盖本机',
                enabled: !busy,
                onTap: () async {
                  final choice = await showOptionDialog<String>(
                    context,
                    title: '选择覆盖方向',
                    options: const {
                      'push': '用本机覆盖云端',
                      'pull': '用云端覆盖本机',
                    },
                    selected: null,
                  );
                  if (choice == null || !context.mounted) return;
                  await _overwrite(
                    context,
                    controller,
                    push: choice == 'push',
                  );
                },
              ),
            ],
          ],
        );
      },
    );
  }
}

class _ConfigResult {
  const _ConfigResult({this.config, this.cleared = false});

  final WebDavConfig? config;
  final bool cleared;
}

class _WebDavConfigDialog extends StatefulWidget {
  const _WebDavConfigDialog({
    required this.controller,
    required this.initial,
    required this.hasExisting,
    required this.fromLan,
  });

  final WebDavSyncController controller;
  final WebDavConfig initial;
  final bool hasExisting;
  final bool fromLan;

  @override
  State<_WebDavConfigDialog> createState() => _WebDavConfigDialogState();
}

class _WebDavConfigDialogState extends State<_WebDavConfigDialog> {
  late final _url = TextEditingController(text: widget.initial.url);
  late final _directory = TextEditingController(
    text: widget.initial.directory.isEmpty && !widget.initial.configured
        ? appSlug
        : widget.initial.directory,
  );
  late final _username = TextEditingController(text: widget.initial.username);
  late final _password = TextEditingController(text: widget.initial.password);
  var _testing = false;
  String? _status;
  var _statusError = false;

  @override
  void dispose() {
    _url.dispose();
    _directory.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  WebDavConfig _draft() => WebDavConfig(
    url: _url.text.trim(),
    directory: _directory.text.trim(),
    username: _username.text.trim(),
    password: _password.text,
    autoSync: widget.initial.autoSync,
  );

  Future<void> _test() async {
    final config = _draft();
    try {
      config.validate();
    } on FormatException catch (error) {
      setState(() {
        _status = error.message;
        _statusError = true;
      });
      return;
    }
    setState(() {
      _testing = true;
      _status = '正在测试连接…';
      _statusError = false;
    });
    try {
      await widget.controller.testConnection(config);
      if (!mounted) return;
      setState(() {
        _status = '连接成功，远程目录可用';
        _statusError = false;
      });
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _status = '$failure';
        _statusError = true;
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _save() {
    final config = _draft();
    try {
      config.validate();
    } on FormatException catch (error) {
      setState(() {
        _status = error.message;
        _statusError = true;
      });
      return;
    }
    Navigator.pop(context, _ConfigResult(config: config));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.fromLan ? '确认局域网收到的配置' : 'WebDAV 服务器配置'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              FormTextField(
                controller: _url,
                url: true,
                enabled: !_testing,
                autofocus: !widget.fromLan,
                decoration: const InputDecoration(
                  labelText: '服务器地址',
                  hintText: 'https://dav.jianguoyun.com/dav/',
                ),
              ),
              FormTextField(
                controller: _directory,
                enabled: !_testing,
                decoration: const InputDecoration(
                  labelText: '远程目录',
                  hintText: appSlug,
                ),
              ),
              FormTextField(
                controller: _username,
                enabled: !_testing,
                decoration: const InputDecoration(
                  labelText: '用户名',
                  hintText: '选填',
                ),
              ),
              FormTextField(
                controller: _password,
                obscure: true,
                enabled: !_testing,
                decoration: const InputDecoration(
                  labelText: '密码 / 应用密码',
                  hintText: '选填，仅保存在本机',
                ),
              ),
              if (_status case final message?)
                Text(
                  message,
                  style: TextStyle(
                    color: _statusError ? colors.error : colors.primary,
                    fontSize: 13,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (widget.hasExisting && !widget.fromLan)
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: _testing
                  ? null
                  : () => Navigator.pop(
                      context,
                      const _ConfigResult(cleared: true),
                    ),
              style: TextButton.styleFrom(foregroundColor: colors.error),
              child: const Text('清除'),
            ),
          ),
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: _testing ? null : _test,
            child: Text(_testing ? '测试中…' : '测试连接'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: _testing ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: widget.fromLan,
            onPressed: _testing ? null : _save,
            child: const Text('保存'),
          ),
        ),
      ],
    );
  }
}
