import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'source_modules.dart';

class BundledUpdate {
  const BundledUpdate(this.id, this.status, [this.version = '']);

  final String id;
  final String status;
  final String version;

  bool get retryable => status == 'check_failed' || status == 'download_failed';
  bool get failed => !const {'updated', 'current', 'removed'}.contains(status);

  String describe(String name) => switch (status) {
    'updated' => tr('{0} 已更新至 {1}', [name, version]),
    'download_failed' => tr('{0} 更新包下载失败', [name]),
    'verification_failed' => tr('{0} 更新包校验失败，已保留原版本', [name]),
    'invalid' || 'install_failed' => tr('{0} 模块安装失败，请查看诊断日志', [name]),
    'incompatible' => tr('{0} 暂无兼容的云更新版本', [name]),
    'unconfigured' => tr('当前构建未配置站源云更新'),
    _ => tr('{0} 更新检查失败，请稍后重试', [name]),
  };
}

class BundledUpdateScheduler extends ChangeNotifier {
  BundledUpdateScheduler(
    this._fetch, {
    DateTime Function()? now,
    this.retryDelays = const [
      Duration(seconds: 30),
      Duration(minutes: 2),
      Duration(minutes: 10),
    ],
  }) : _now = now ?? DateTime.now;

  final Future<List<BundledUpdate>> Function() _fetch;
  final DateTime Function() _now;
  final List<Duration> retryDelays;
  Future<List<BundledUpdate>>? _active;
  Timer? _retry;
  DateTime? _nextCheck;
  bool _started = false;
  bool _disposed = false;
  bool _recheck = false;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    onResumed();
  }

  void onResumed() {
    if (!_started || _disposed || _retry != null || _active != null) return;
    if (_nextCheck == null || !_now().isBefore(_nextCheck!)) unawaited(check());
  }

  void afterInstall() {
    if (_disposed) return;
    if (_active != null) {
      _recheck = true;
    } else {
      unawaited(check());
    }
  }

  Future<List<BundledUpdate>> check() => _active ??= _run(0);

  Future<List<BundledUpdate>> _run(int attempt) async {
    _retry?.cancel();
    _retry = null;
    final results = <BundledUpdate>[];
    try {
      do {
        _recheck = false;
        try {
          results.addAll(await Future.sync(_fetch));
        } catch (_) {
          results.add(const BundledUpdate('', 'check_failed'));
        }
        if (_recheck) {
          results.removeWhere((item) => item.status != 'updated');
          attempt = 0;
        }
      } while (_recheck && !_disposed);
      if (!_disposed) {
        _nextCheck = _now().add(const Duration(hours: 6));
        if (results.any((item) => item.retryable) &&
            !results.any((item) => item.status == 'verification_failed') &&
            attempt < retryDelays.length) {
          _retry = Timer(retryDelays[attempt], () {
            _active ??= _run(attempt + 1);
          });
        }
        if (results.any((item) => item.status == 'updated')) notifyListeners();
      }
      return results;
    } finally {
      _active = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    super.dispose();
  }
}

({String message, bool failed}) moduleUpdateReport({
  required List<BundledUpdate> cloud,
  required List<SourceModule>? installed,
  required ModuleStore? index,
}) {
  final names = {
    for (final module in installed ?? const <SourceModule>[])
      module.id: module.name,
  };
  final updates = availableModuleUpdates(
    installed ?? const [],
    index?.entries ?? const [],
    const {},
  );
  final indexFailed = index == null || index.warning.isNotEmpty;
  final invalid = installed?.any((module) => module.error.isNotEmpty) ?? false;
  final messages = [
    for (final result in cloud)
      if (result.failed || result.status == 'updated')
        result.describe(names[result.id] ?? tr('内置站源')),
    if (installed == null) tr('无法读取已安装站源') else if (invalid) tr('部分站源未能检查更新'),
    if (indexFailed) tr('在线仓库检查失败，请稍后重试'),
    if (updates.isNotEmpty) tr('{0} 个已安装站源可以更新。', [updates.length]),
  ];
  return (
    message: messages.isEmpty ? tr('未发现可用的站源更新') : messages.join(tr('；')),
    failed:
        indexFailed ||
        invalid ||
        installed == null ||
        cloud.any((entry) => entry.failed),
  );
}

Future<ModuleStore> loadModuleIndexes(
  Iterable<ModuleSubscription> subscriptions,
  Future<ModuleStore> Function(String url) fetch,
) async {
  final indexes = await Future.wait([
    for (final subscription in subscriptions)
      if (subscription.enabled)
        fetch(subscription.url).catchError(
          (Object _) => ModuleStore(const [], warning: subscription.name),
        ),
  ]);
  return ModuleStore(
    [for (final index in indexes) ...index.entries],
    warning: [
      for (final index in indexes)
        if (index.warning.isNotEmpty) index.warning,
    ].join(tr('、')),
  );
}

class ModuleUpdate {
  const ModuleUpdate(this.module, this.latest);
  final SourceModule module;
  final ModuleIndexEntry latest;
}

List<ModuleUpdate> availableModuleUpdates(
  List<SourceModule> installed,
  List<ModuleIndexEntry> entries,
  Map<String, String> ignored,
) {
  final byId = {for (final module in installed) module.id: module};
  final latest = <String, ModuleIndexEntry>{};
  for (final entry in entries) {
    final module = byId[entry.id];
    if (module == null || !entry.matches(module)) continue;
    final previous = latest[entry.id];
    if (previous == null ||
        isNewerModuleVersion(entry.version, previous.version)) {
      latest[entry.id] = entry;
    }
  }
  return [
    for (final module in installed)
      if (latest[module.id] case final entry?)
        if (module.error.isEmpty &&
            isNewerModuleVersion(entry.version, module.version) &&
            ignored[entry.reminderKey] != entry.version)
          ModuleUpdate(module, entry),
  ];
}

class ModuleUpdatePreferences {
  ModuleUpdatePreferences(this.preferences);
  static const storageKey = 'moduleUpdates.ignored.v1';
  final SharedPreferences preferences;

  Map<String, String> get ignored {
    try {
      final raw = preferences.getString(storageKey);
      if (raw == null) return const {};
      final value = jsonDecode(raw);
      if (value is! Map) return const {};
      return {
        for (final entry in value.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } catch (_) {
      return const {};
    }
  }

  Future<void> ignore(List<ModuleUpdate> updates) async {
    final next = {
      ...ignored,
      for (final update in updates)
        update.latest.reminderKey: update.latest.version,
    };
    if (!await preferences.setString(storageKey, jsonEncode(next))) {
      throw StateError(tr('站源更新提醒偏好未能保存'));
    }
  }
}
