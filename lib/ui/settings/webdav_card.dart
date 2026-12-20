import 'package:flutter/material.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../local_store.dart';
import '../../webdav_sync.dart';
import '../../webdav_sync_data.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/destructive_confirmation.dart';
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
    Widget dialogBuilder(BuildContext _) => _WebDavConfigDialog(
      controller: controller,
      initial: draft ?? controller.config,
      hasExisting: controller.configured,
      fromLan: fromLan,
    );
    final result = AppScope.formFactorOf(context) == FormFactor.window
        ? await showDesktopDialog<_ConfigResult>(
            context,
            builder: dialogBuilder,
          )
        : await showDialog<_ConfigResult>(
            context: context,
            builder: dialogBuilder,
          );
    if (result == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (result.cleared) {
        await controller.clearConfig();
        messenger.showSnackBar(SnackBar(content: Text(tr('已清除 WebDAV 配置'))));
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
              SnackBar(content: Text(tr('配置已保存，但首次同步失败：{0}', [failure]))),
            );
          }
        }
      } else if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(tr('WebDAV 配置已保存'))));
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
    final confirmed = await showDestructiveConfirmation(
      context,
      title: push ? tr('用本机覆盖云端？') : tr('用云端覆盖本机？'),
      message: push
          ? tr('将使用当前用户本机的追剧、更新状态、观看记录和搜索历史直接替换云端文件，其他设备未合并的改动会被覆盖。')
          : tr('将使用云端文件直接替换当前用户本机的追剧、更新状态、观看记录和搜索历史，本机未同步的改动会丢失。'),
      action: push ? tr('覆盖云端') : tr('覆盖本机'),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (push) {
        await controller.pushOverwrite();
        if (context.mounted) {
          messenger.showSnackBar(SnackBar(content: Text(tr('已用本机记录覆盖云端'))));
        }
      } else {
        await controller.pullOverwrite();
        if (context.mounted) {
          messenger.showSnackBar(SnackBar(content: Text(tr('已用云端记录覆盖本机'))));
        }
      }
    } catch (failure) {
      if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('$failure')));
      }
    }
  }

  String _syncSubtitle(WebDavSyncController controller) {
    if (controller.syncing) return tr('正在双向合并同步…');
    if (controller.lastError case final error?) {
      return tr('上次失败：{0}', [error]);
    }
    if (controller.lastSyncAt case final time?) {
      return tr('上次同步：{0}', [_formatTime(time)]);
    }
    return tr('立即双向合并追剧、历史与搜索');
  }

  String _formatTime(DateTime time) {
    final now = DateTime.now();
    final diff = now.difference(time);
    if (diff.inSeconds < 60 && !diff.isNegative) return tr('刚刚');
    if (diff.inMinutes < 60 && !diff.isNegative) {
      return tr('{0} 分钟前', [diff.inMinutes]);
    }
    String two(int value) => value.toString().padLeft(2, '0');
    final hm = '${two(time.hour)}:${two(time.minute)}';
    if (time.year == now.year &&
        time.month == now.month &&
        time.day == now.day) {
      return tr('今天 {0}', [hm]);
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
              title: tr('WebDAV 云同步'),
              subtitle: !admin
                  ? adminOnly
                  : configured
                  ? controller.config.displayLocation
                  : tr('跨设备同步追剧、历史与搜索'),
              value: configured ? tr('已配置') : tr('未配置'),
              enabled: admin && !busy,
              onTap: () => _openEditor(context, controller),
            ),
            SettingsTile(
              title: tr('局域网扫码配置'),
              subtitle: admin ? tr('局域网内用手机或电脑扫码填写') : adminOnly,
              enabled: admin && !busy,
              onTap: () => _openLanConfig(context, controller),
            ),
            if (configured) ...[
              SwitchTile(
                title: tr('自动同步'),
                subtitle: admin
                    ? tr('连续播放时每 5 分钟同步进度，切到后台时同步未上传的记录')
                    : adminOnly,
                value: controller.config.autoSync,
                onChanged: admin
                    ? (value) => saveSetting(
                        context,
                        () => controller.setAutoSync(value),
                      )
                    : null,
              ),
              SettingsTile(
                title: tr('立即同步'),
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
                title: tr('覆盖同步'),
                subtitle: tr('用本机覆盖云端，或用云端覆盖本机'),
                enabled: !busy,
                onTap: () async {
                  final choice = await showOptionDialog<String>(
                    context,
                    title: tr('选择覆盖方向'),
                    options: {'push': tr('用本机覆盖云端'), 'pull': tr('用云端覆盖本机')},
                    selected: null,
                  );
                  if (choice == null || !context.mounted) return;
                  await _overwrite(context, controller, push: choice == 'push');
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
      _status = tr('正在测试连接…');
      _statusError = false;
    });
    try {
      await widget.controller.testConnection(config);
      if (!mounted) return;
      setState(() {
        _status = tr('连接成功，远程目录可用');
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
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      final dark = colors.brightness == Brightness.dark;
      final border = SmoothInputBorder(
        radius: 9,
        borderSide: BorderSide(color: desktopSettingsBorderColor(colors)),
      );
      Widget field({
        required String label,
        required TextEditingController controller,
        String? hint,
        bool url = false,
        bool obscure = false,
        bool autofocus = false,
      }) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 5,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: colors.onSurfaceVariant,
            ),
          ),
          TextField(
            controller: controller,
            enabled: !_testing,
            autofocus: autofocus,
            obscureText: obscure,
            keyboardType: url ? TextInputType.url : null,
            style: const TextStyle(fontSize: 13.5),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: TextStyle(
                fontSize: 13.5,
                color: colors.onSurfaceVariant.withValues(alpha: .7),
              ),
              isDense: true,
              filled: true,
              fillColor: dark
                  ? Colors.black.withValues(alpha: .22)
                  : Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              enabledBorder: border,
              disabledBorder: border,
              focusedBorder: SmoothInputBorder(
                radius: 9,
                borderSide: BorderSide(
                  color: colors.primary.withValues(alpha: .7),
                ),
              ),
            ),
          ),
        ],
      );
      return DesktopSettingsDialogFrame(
        title: widget.fromLan ? tr('确认局域网收到的配置') : tr('WebDAV 服务器配置'),
        maxWidth: 460,
        canClose: !_testing,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            field(
              label: tr('服务器地址'),
              controller: _url,
              hint: 'https://dav.jianguoyun.com/dav/',
              url: true,
              autofocus: !widget.fromLan,
            ),
            field(label: tr('远程目录'), controller: _directory, hint: appSlug),
            Row(
              spacing: 10,
              children: [
                Expanded(
                  child: field(
                    label: tr('用户名'),
                    controller: _username,
                    hint: tr('选填'),
                  ),
                ),
                Expanded(
                  child: field(
                    label: tr('密码 / 应用密码'),
                    controller: _password,
                    hint: tr('选填，仅存本机'),
                    obscure: true,
                  ),
                ),
              ],
            ),
            Text(
              tr('WebDAV 仅同步当前用户的追剧、历史和搜索，密码仅存本机。旧版无法读取压缩文件，请先将所有设备升级到新版。'),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: colors.onSurfaceVariant,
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
        leadingAction: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            if (widget.hasExisting && !widget.fromLan)
              DesktopToolbarButton(
                onPressed: _testing
                    ? null
                    : () => Navigator.pop(
                        context,
                        const _ConfigResult(cleared: true),
                      ),
                color: colors.error,
                child: Text(tr('清除')),
              ),
            DesktopToolbarButton(
              onPressed: _testing ? null : _test,
              color: colors.primary,
              child: Text(_testing ? tr('测试中…') : tr('测试连接')),
            ),
          ],
        ),
        actions: [
          DesktopDialogButton(
            label: tr('取消'),
            onPressed: _testing ? null : () => Navigator.pop(context),
          ),
          DesktopDialogButton(
            label: tr('保存'),
            tone: DesktopDialogButtonTone.primary,
            autofocus: widget.fromLan,
            onPressed: _testing ? null : _save,
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(widget.fromLan ? tr('确认局域网收到的配置') : tr('WebDAV 服务器配置')),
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
                decoration: InputDecoration(
                  labelText: tr('服务器地址'),
                  hintText: 'https://dav.jianguoyun.com/dav/',
                ),
              ),
              FormTextField(
                controller: _directory,
                enabled: !_testing,
                decoration: InputDecoration(
                  labelText: tr('远程目录'),
                  hintText: appSlug,
                ),
              ),
              FormTextField(
                controller: _username,
                enabled: !_testing,
                decoration: InputDecoration(
                  labelText: tr('用户名'),
                  hintText: tr('选填'),
                ),
              ),
              FormTextField(
                controller: _password,
                obscure: true,
                enabled: !_testing,
                decoration: InputDecoration(
                  labelText: tr('密码 / 应用密码'),
                  hintText: tr('选填，仅保存在本机'),
                ),
              ),
              Text(
                tr('WebDAV 仅同步当前用户的追剧、历史和搜索，密码仅存本机。旧版无法读取压缩文件，请先将所有设备升级到新版。'),
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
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
              child: Text(tr('清除')),
            ),
          ),
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: _testing ? null : _test,
            child: Text(_testing ? tr('测试中…') : tr('测试连接')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: TextButton(
            onPressed: _testing ? null : () => Navigator.pop(context),
            child: Text(tr('取消')),
          ),
        ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: widget.fromLan,
            onPressed: _testing ? null : _save,
            child: Text(tr('保存')),
          ),
        ),
      ],
    );
  }
}
