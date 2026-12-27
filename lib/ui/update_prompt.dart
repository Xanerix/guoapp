import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_language.dart';
import '../app_update.dart';
import '../core_bridge.dart';
import '../local_store.dart';
import 'app_scope.dart';
import 'modules/module_update_prompt.dart';
import 'widgets/focus_ring.dart';

var _backgroundStarted = false;
var _checked = false;
const _manualCooldown = Duration(seconds: 30);
DateTime? _lastManualCheck;
AppUpdate? _lastManualUpdate;

enum _UpdateChoice { mute, skip, dismiss, download, mirrorDownload }

void startBackgroundStartupTasks(BuildContext context, LocalStore store) {
  final repository = AppScope.of(context).repository;
  repository.bundledUpdates.start();
  if (_backgroundStarted) return;
  _backgroundStarted = true;
  if (store.shareUsage) {
    unawaited(
      currentAppVersion()
          .then((current) => repository.reportUsage(current))
          .catchError((_) {}),
    );
  }
}

Future<void> runStartupChecks(
  BuildContext context,
  LocalStore store, {
  bool checkModules = true,
}) async {
  startBackgroundStartupTasks(context, store);
  await _checkAppUpdateAtStartup(context, store);
  if (checkModules && context.mounted) {
    await checkModuleUpdatesAtStartup(context, store);
  }
}

Future<void> _checkAppUpdateAtStartup(
  BuildContext context,
  LocalStore store,
) async {
  if (_checked) return;
  _checked = true;
  final repository = AppScope.of(context).repository;
  final String current;
  final AppUpdate update;
  try {
    current = await currentAppVersion();
    if (!store.checkUpdates) return;
    final latest = await repository.checkUpdate(current);
    if (latest == null) return;
    update = latest;
  } catch (_) {
    return;
  }
  if (update.version == store.ignoredUpdate || !context.mounted) return;
  final choice = await _askUpdate(context, current, update, manual: false);
  switch (choice) {
    case _UpdateChoice.mute:
      await store.setCheckUpdates(false);
    case _UpdateChoice.skip:
      await store.setIgnoredUpdate(update.version);
    case _UpdateChoice.download:
      if (context.mounted) await _openRelease(context, update.url);
    case _UpdateChoice.mirrorDownload:
      if (context.mounted) await _openMirrorDownload(context, update);
    case _UpdateChoice.dismiss || null:
      return;
  }
}

Future<void> checkUpdateManually(BuildContext context) async {
  final repository = AppScope.of(context).repository;
  final messenger = ScaffoldMessenger.of(context);
  final String current;
  final AppUpdate? update;
  try {
    current = await currentAppVersion();
    final last = _lastManualCheck;
    if (last != null && DateTime.now().difference(last) < _manualCooldown) {
      update = _lastManualUpdate;
    } else {
      update = await repository.checkUpdate(current);
      _lastManualCheck = DateTime.now();
      _lastManualUpdate = update;
    }
  } catch (failure) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(switch (failure) {
          AppFailure() when failure.rawMessage.startsWith('检查更新失败：') =>
            failure.message,
          AppFailure() => tr('检查更新失败：{0}', [failure]),
          _ => tr('检查更新失败，请稍后再试'),
        }),
      ),
    );
    return;
  }
  if (update == null) {
    messenger.showSnackBar(SnackBar(content: Text(tr('已是最新版本'))));
    return;
  }
  if (!context.mounted) return;
  final choice = await _askUpdate(context, current, update, manual: true);
  if (!context.mounted) return;
  if (choice == _UpdateChoice.mirrorDownload) {
    await _openMirrorDownload(context, update);
  } else if (choice == _UpdateChoice.download) {
    await _openRelease(context, update.url);
  }
}

Future<_UpdateChoice?> _askUpdate(
  BuildContext context,
  String current,
  AppUpdate update, {
  required bool manual,
}) {
  final hasDirect = update.downloadUrl.isNotEmpty;
  return showDialog<_UpdateChoice>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(tr('发现新版本 {0}', [update.version])),
      content: Text(
        manual
            ? tr('当前版本 {0}。', [current])
            : tr('当前版本 {0}。选「不再提醒」后可在设置 › 关于中重新打开检查更新。', [current]),
      ),
      actions: [
        for (final (choice, label) in [
          if (!manual) (_UpdateChoice.mute, tr('不再提醒')),
          if (!manual) (_UpdateChoice.skip, tr('忽略此版本')),
          (_UpdateChoice.dismiss, tr('忽略')),
          if (hasDirect) (_UpdateChoice.download, tr('GitHub 发布页')),
        ])
          FocusRing(
            child: TextButton(
              onPressed: () => Navigator.pop(dialogContext, choice),
              child: Text(label),
            ),
          ),
        FocusRing(
          child: FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(
              dialogContext,
              hasDirect ? _UpdateChoice.mirrorDownload : _UpdateChoice.download,
            ),
            child: Text(hasDirect ? tr('加速下载') : tr('更新')),
          ),
        ),
      ],
    ),
  );
}

Future<void> _openMirrorDownload(BuildContext context, AppUpdate update) async {
  final repository = AppScope.of(context).repository;
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(tr('正在选择可用镜像…'))));
  try {
    final resolved = await repository.resolveUpdateDownload(update.downloadUrl);
    if (!context.mounted) return;
    messenger.hideCurrentSnackBar();
    await _openRelease(context, resolved);
  } catch (_) {
    if (!context.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(tr('镜像暂不可用，已改为打开 GitHub 发布页'))));
    await _openRelease(context, update.url);
  }
}

Future<void> _openRelease(BuildContext context, String url) async {
  final opened = await launchUrl(
    Uri.parse(url),
    mode: LaunchMode.externalApplication,
  ).catchError((_) => false);
  if (opened) return;
  await Clipboard.setData(ClipboardData(text: url));
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('无法打开浏览器，链接已复制'))));
  }
}
