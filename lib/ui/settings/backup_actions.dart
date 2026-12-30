import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../users/password_dialog.dart';
import '../widgets/focus_ring.dart';

Future<T> _runFilePicker<T>(Future<T> Function() work) async {
  try {
    return await work();
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器，无法选择或保存文件'));
    }
    rethrow;
  }
}

Future<String?> exportBackupFile(BuildContext context, LocalStore store) async {
  final repository = AppScope.of(context).repository;
  final modules = <String>[];
  final origins = <String, String>{};
  try {
    for (final module in await repository.modules()) {
      modules.add(module.id);
      if (!module.bundled && module.indexUrl.isNotEmpty) {
        origins[module.id] = module.indexUrl;
      }
    }
  } catch (failure) {
    throw StateError(tr('无法读取已安装模块，尚未写出备份文件：{0}', [failure]));
  }
  final content = await store.exportBackup(
    modules: modules,
    moduleOrigins: origins,
  );
  final saved = await _runFilePicker(
    () => FilePicker.saveFile(
      fileName:
          '$appSlug-backup-${DateTime.now().toIso8601String().substring(0, 10)}.json',
      bytes: Uint8List.fromList(utf8.encode(content)),
      mimeType: 'application/json',
    ),
  );
  return saved == null ? null : tr('备份已保存');
}

Future<String?> _pickBackup() async {
  final file = await _runFilePicker(
    () =>
        FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['json']),
  );
  if (file == null) return null;
  final size = await file.length();
  if (size == null || size > 8 * 1024 * 1024) {
    throw FormatException(tr('备份文件过大或无法读取'));
  }
  return utf8.decode(await file.readAsBytes());
}

String _subscriptionNotice(Map<String, dynamic> data) {
  if (data['moduleSubscriptions'] case final List items when items.isNotEmpty) {
    return tr('本机订阅保留，新增仓库需另行确认后才会访问。');
  }
  return '';
}

Future<String?> restoreBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup();
  if (content == null || !context.mounted) return null;
  final data = store.validateBackup(content);
  if (!context.mounted) return null;
  final modules = (data['modules'] as List?)?.length ?? 0;
  final accepted = await _confirm(
    context,
    title: tr('恢复备份？'),
    message: [
      modules > 0
          ? tr('包含 {0} 个用户、{1} 个模块。', [
              (data['profiles'] as List).length,
              modules,
            ])
          : tr('包含 {0} 个用户。', [(data['profiles'] as List).length]),
      tr('将替换本机的用户、追剧、观看记录、偏好设置和站源开关；已下载视频保留。'),
      modules > 0
          ? tr('恢复后使用备份内的管理员密码登录，并可选择安装本机缺少的模块。')
          : tr('恢复后使用备份内的管理员密码登录。'),
      _subscriptionNotice(data),
    ].join(),
    action: tr('恢复'),
  );
  if (accepted != true || !context.mounted) return null;
  final navigator = Navigator.of(context);
  await store.importBackup(content);
  navigator.popUntil((route) => route.isFirst);
  return null;
}

Future<String?> recoverBackupFile(
  BuildContext context,
  LocalStore store,
) async {
  final content = await _pickBackup();
  if (content == null || !context.mounted) return null;
  final data = store.validateBackup(content);
  final accepted = await _confirm(
    context,
    title: tr('从备份恢复用户与记录？'),
    message: [
      tr('将使用这份备份替换损坏的用户配置、追剧、观看记录和偏好设置；已下载视频保留。建议先导出原始配置。'),
      _subscriptionNotice(data),
    ].join(),
    action: tr('继续恢复'),
  );
  if (accepted != true || !context.mounted) return null;
  await showPasswordDialog(
    context,
    title: tr('验证管理员'),
    helper: tr('原配置或备份中的管理员密码'),
    onSubmit: (pin) => store.recoverBackup(content, pin: pin),
  );
  return null;
}

Future<String?> exportRecoveryFile(LocalStore store) async {
  final content = await store.exportRecoveryData();
  final saved = await _runFilePicker(
    () => FilePicker.saveFile(
      fileName: '$appSlug-recovery.json',
      bytes: Uint8List.fromList(utf8.encode(content)),
      mimeType: 'application/json',
    ),
  );
  return saved == null ? null : tr('原始配置已保存');
}

Future<bool?> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: Text(message),
    actions: [
      FocusRing(
        child: TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: Text(tr('取消')),
        ),
      ),
      FocusRing(
        child: FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ),
    ],
  ),
);
