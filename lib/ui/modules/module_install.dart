import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../module_updates.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';

Future<String?> applyModuleInstall(
  AppRepository repository,
  LocalStore store,
  SourceModule module, {
  bool enable = true,
  bool bundled = false,
  bool allowSourceChange = false,
}) async {
  if (module.indexUrl.isNotEmpty &&
      !store.moduleSubscriptions.any(
        (s) => s.enabled && s.url == module.indexUrl,
      )) {
    throw AppFailure(tr('仓库已停用或移除'));
  }
  final id = await repository.installModule(
    module.token,
    allowSourceChange: allowSourceChange,
  );
  if (bundled) repository.bundledUpdates.afterInstall();
  if (enable && !module.installed) {
    await store.setSourceEnabled(id, true);
  }
  final site = SourceSite.byId(id);
  if (site.devices && !await repository.sourceDevices(id)) {
    try {
      if (!await repository.sourceDevices(id, register: true)) {
        throw AppFailure(tr('设备注册未完成'));
      }
    } catch (failure) {
      return tr('{0} 已安装，但{1}；下次打开应用时会再次注册', [module.name, failure]);
    }
  }
  if (site.account) {
    try {
      final account = await repository.sourceAccount(id);
      if (account.guest && !account.loggedIn) {
        final result = await repository.ensureGuestSourceAccount(id);
        if (!result.loggedIn) {
          throw AppFailure(tr('游客账号注册未完成'));
        }
      }
    } catch (failure) {
      return tr('{0} 已安装，但{1}；稍后可在模块页手动登录', [module.name, failure]);
    }
  }
  return null;
}

Future<({int succeeded, int failed, String message})> installIndexedModules(
  AppRepository repository,
  LocalStore store,
  List<ModuleIndexEntry> entries, {
  bool enable = true,
  bool updating = false,
  void Function(ModuleIndexEntry)? onUnsupported,
  String? verb,
  bool Function()? canContinue,
}) async {
  final failures = <String>[];
  final notices = <String>[];
  var skipped = 0;
  var succeeded = 0;
  for (final entry in entries) {
    if (canContinue != null && !canContinue()) break;
    try {
      if (!entry.bundled &&
          !store.moduleSubscriptions.any(
            (s) => s.enabled && s.url == entry.indexUrl,
          )) {
        throw AppFailure(tr('仓库已停用或移除'));
      }
      final module = await repository.prepareModule(
        indexed: entry.id,
        bundled: entry.bundled,
        indexUrl: entry.indexUrl,
        revision: entry.revision,
      );
      if (canContinue != null && !canContinue()) break;
      if (module.installed != updating ||
          module.changesSource ||
          !entry.matches(module) ||
          module.version != entry.version ||
          module.adult != entry.adult ||
          (updating &&
              !isNewerModuleVersion(module.version, module.previous))) {
        throw AppFailure(tr('模块信息已变化，请刷新后重试'));
      }
      final warning = await applyModuleInstall(
        repository,
        store,
        module,
        enable: enable,
        bundled: entry.bundled,
      );
      succeeded++;
      if (warning != null) notices.add(warning);
    } catch (failure) {
      if (failure is AppFailure &&
          failure.code == 'unsupported_module_capability') {
        skipped++;
        onUnsupported?.call(entry);
        continue;
      }
      failures.add(tr('{0}：{1}', [entry.name, failure]));
    }
  }
  final message = succeeded == 0 && skipped == 0 && failures.isNotEmpty
      ? tr('站源{0}失败：{1}', [verb ?? tr('安装'), failures.join(tr('；'))])
      : [
          if (succeeded > 0 || skipped == 0)
            tr('已{0} {1} 个站源', [verb ?? tr('安装'), succeeded]),
          if (skipped > 0) tr('已跳过 {0} 个不支持的模块', [skipped]),
          if (failures.isNotEmpty)
            tr('{0} 个失败：{1}', [failures.length, failures.join(tr('；'))]),
          ...notices,
        ].join(tr('，'));
  return (succeeded: succeeded, failed: failures.length, message: message);
}

Future<void> offerRestoredModules(
  BuildContext context,
  LocalStore store,
) async {
  if (!store.profile.admin || store.locked) return;
  final epoch = store.profileEpoch;
  bool current() =>
      context.mounted &&
      store.profile.admin &&
      !store.locked &&
      store.profileEpoch == epoch;
  final repository = AppScope.of(context).repository;
  final messenger = ScaffoldMessenger.of(context);
  final incoming = store.takeRestoredSubscriptions();
  if (incoming.isNotEmpty) {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('添加备份中的仓库？')),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(tr('仅添加信任的仓库。仓库提供的模块会在应用内运行。')),
            for (final source in incoming)
              Text('${source.name}\n${source.url}'),
          ],
        ),
        actions: [
          FocusRing(
            child: TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('跳过')),
            ),
          ),
          FocusRing(
            child: FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('添加')),
            ),
          ),
        ],
      ),
    );
    if (!current()) return;
    if (accepted == true) {
      try {
        final selected = store.selectedModuleIndexUrl;
        await store.setModuleSubscriptions([
          ...store.moduleSubscriptions,
          ...incoming,
        ], selectedUrl: selected.isEmpty ? incoming.first.url : selected);
      } catch (error) {
        if (current()) {
          messenger.showSnackBar(SnackBar(content: Text('$error')));
        }
      }
    }
  }
  if (!current()) return;
  final wanted = store.takeRestoredModules();
  final origins = store.takeRestoredModuleOrigins();
  if (wanted.isEmpty) return;
  final List<ModuleIndexEntry> entries;
  final List<String> unknown;
  try {
    final installed = {
      for (final module in await repository.modules()) module.id,
    };
    final missing = wanted.toSet().difference(installed);
    if (missing.isEmpty || !current()) return;
    final sources = {for (final id in missing) ?origins[id]};
    final bundled = await repository.moduleIndex();
    if (!current()) return;
    final online = await loadModuleIndexes(
      store.moduleSubscriptions.where((s) => sources.contains(s.url)),
      (url) => repository.moduleIndex(indexUrl: url),
    );
    final latest = {
      for (final entry in online.entries)
        if (entry.indexUrl.isNotEmpty && entry.indexUrl == origins[entry.id])
          entry.id: entry,
      for (final entry in bundled.entries)
        if (entry.bundled) entry.id: entry,
    };
    entries = [for (final id in missing) ?latest[id]];
    unknown = [
      for (final id in missing)
        if (!latest.containsKey(id)) id,
    ];
  } catch (failure) {
    if (!current()) return;
    messenger.showSnackBar(
      SnackBar(content: Text(tr('无法读取模块仓库，备份里的模块未安装：{0}', [failure]))),
    );
    return;
  }
  if (current() && entries.isEmpty && unknown.isNotEmpty) {
    messenger.showSnackBar(
      SnackBar(content: Text(tr('未找到原仓库，请手动安装：{0}', [unknown.join(tr('、'))]))),
    );
  }
  if (entries.isEmpty ||
      !context.mounted ||
      !store.profile.admin ||
      store.locked ||
      store.profileEpoch != epoch) {
    return;
  }
  final accepted = await showDialog<bool>(
    context: context,
    builder: (_) => BatchInstallDialog(
      entries: entries,
      title: tr('安装备份里的模块？'),
      message: [
        tr('可恢复 {0} 个模块，安装后沿用备份中的站源开关。', [entries.length]),
        ...entries
            .map((entry) => entry.bundled ? tr('内置') : entry.indexUrl)
            .toSet(),
        if (unknown.isNotEmpty) tr('未找到原仓库，请手动安装：{0}', [unknown.join(tr('、'))]),
      ].join('\n'),
    ),
  );
  if (accepted != true ||
      !context.mounted ||
      !store.profile.admin ||
      store.locked ||
      store.profileEpoch != epoch) {
    return;
  }
  messenger.showSnackBar(
    SnackBar(content: Text(tr('正在安装 {0} 个模块', [entries.length]))),
  );
  final result = await installIndexedModules(
    repository,
    store,
    entries,
    enable: false,
    canContinue: () =>
        store.profile.admin && !store.locked && store.profileEpoch == epoch,
  );
  if (context.mounted && store.profileEpoch == epoch) {
    messenger.showSnackBar(SnackBar(content: Text(result.message)));
  }
}

class BatchInstallDialog extends StatelessWidget {
  const BatchInstallDialog({
    super.key,
    required this.entries,
    required this.title,
    required this.message,
  });
  final List<ModuleIndexEntry> entries;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final adult = entries.where((entry) => entry.adult).length;
    return AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(message),
            Text(tr('各站源可访问的域名和功能，安装后可在「已安装」里查看。')),
            for (final entry in entries)
              Row(
                spacing: 8,
                children: [
                  Expanded(child: Text('${entry.name} · ${entry.version}')),
                  if (entry.adult)
                    Text(tr('限制级'), style: TextStyle(color: colors.error)),
                ],
              ),
            if (adult > 0)
              Text(
                tr('包含 {0} 个限制级站源。', [adult]),
                style: TextStyle(color: colors.error),
              ),
            Text(tr('安装失败的会跳过，完成后提示结果。')),
          ],
        ),
      ),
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
            child: Text(tr('全部安装')),
          ),
        ),
      ],
    );
  }
}
