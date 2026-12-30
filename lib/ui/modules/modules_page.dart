import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../lan_module_server.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../module_updates.dart';
import '../../native_messages.dart';
import '../../source_account.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../settings/settings_rows.dart';
import 'lan_transfer_dialog.dart';
import 'module_install.dart';
import 'module_subscriptions.dart';
import '../settings/source_account_view.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/bar_button.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/destructive_confirmation.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/notice_bar.dart';

class ModulesPage extends StatefulWidget {
  const ModulesPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ModulesPage> createState() => _ModulesPageState();
}

Map<String, String> _missingSources(
  LocalStore store,
  AppRepository repository,
) {
  final records = store.missingSourceRecords();
  final downloads = repository.missingSourceDownloads();
  final sources = {
    ...records.follows.keys,
    ...records.history.keys,
    ...downloads.keys,
  }.toList()..sort();
  String describe(String source) => [
    if (records.follows[source] case final count?) tr('追剧 {0} 部', [count]),
    if (records.history[source] case final count?) tr('观看记录 {0} 条', [count]),
    if (downloads[source] case final count?) tr('下载 {0} 集', [count]),
  ].join(tr('，'));
  return {for (final source in sources) source: describe(source)};
}

List<SourceModule> _arranged(List<SourceModule> modules, List<String> order) {
  final byId = {for (final module in modules) module.id: module};
  return [for (final id in order) ?byId.remove(id), ...byId.values];
}

List<String> get _tabLabels => [tr('已安装'), tr('模块仓库'), tr('内置'), tr('手动')];

class _ModulesPageState extends State<ModulesPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(
    length: _tabLabels.length,
    vsync: this,
    animationDuration: Duration.zero,
  )..addListener(_tabChanged);
  List<SourceModule>? _modules;
  List<String>? _moving;
  EdgeDraggingAutoScroller? _dragScroll;
  String? _error;
  final _indexes = <String, ModuleStore>{};
  final _indexErrors = <String, String>{};
  final _requests = <String, Future<void>>{};

  ModuleSubscription? get _selected {
    final sources = _store.moduleSubscriptions;
    return sources
            .where((s) => s.url == _store.selectedModuleIndexUrl)
            .firstOrNull ??
        sources.firstOrNull;
  }

  ModuleStore get _index => ModuleStore([
    ...?_indexes['']?.entries,
    for (final source in _store.moduleSubscriptions)
      if (source.enabled) ...?_indexes[source.url]?.entries,
  ], warning: _indexErrors.values.join('\n'));
  bool _busy = false;
  bool _checking = false;
  int _refreshTicket = 0;
  BundledUpdateScheduler? _updates;
  var _revision = 0;
  final _groupsScope = FocusScopeNode(
    debugLabel: 'modules-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'modules-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _groupFocus = [for (final _ in _tabLabels) FocusNode()];
  var _detailFocused = false;

  LocalStore get _store => widget.store;

  AppRepository get _repository => AppScope.of(context).repository;

  bool get _canInstall =>
      _store.profile.admin && !_store.locked && !_busy && !_checking;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refresh();
      _loadIndexes();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final updates = _repository.bundledUpdates;
    if (identical(updates, _updates)) return;
    _updates?.removeListener(_cloudUpdated);
    _updates = updates..addListener(_cloudUpdated);
  }

  void _cloudUpdated() {
    if (_canInstall) _refresh();
  }

  @override
  void dispose() {
    _updates?.removeListener(_cloudUpdated);
    _dragScroll?.stopAutoScroll();
    _tabs.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  void _tabChanged() {
    if (!_tabs.indexIsChanging) setState(() {});
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    final ticket = ++_refreshTicket;
    try {
      final modules = await _repository.modules();
      if (mounted && ticket == _refreshTicket) {
        setState(() {
          _modules = modules;
          _error = null;
          _revision++;
        });
      }
    } catch (failure) {
      if (mounted && ticket == _refreshTicket) {
        setState(() => _error = '$failure');
      }
    }
  }

  Future<void> _loadIndexes() async {
    await Future.wait([
      _loadIndex(''),
      for (final source in _store.moduleSubscriptions)
        if (source.enabled) _loadIndex(source.url),
    ]);
  }

  Future<void> _loadIndex(String url) {
    if (_requests[url] case final pending?) return pending;
    final epoch = _store.profileEpoch;
    late final Future<void> pending;
    bool current() =>
        mounted &&
        identical(_requests[url], pending) &&
        _store.profileEpoch == epoch;
    pending = _repository
        .moduleIndex(indexUrl: url)
        .then(
          (index) {
            if (current()) _indexes[url] = index;
          },
          onError: (Object error) {
            if (current()) _indexErrors[url] = '$error';
          },
        )
        .whenComplete(() {
          if (mounted && identical(_requests[url], pending)) {
            setState(() {
              _requests.remove(url);
            });
          }
        });
    setState(() {
      _requests[url] = pending;
      _indexes.remove(url);
      _indexErrors.remove(url);
    });
    return pending;
  }

  Future<void> _selectRepository() async {
    final sources = _store.moduleSubscriptions;
    final epoch = _store.profileEpoch;
    final url = await showDialog<String>(
      context: context,
      builder: (_) => ModuleRepositoryPicker(
        sources: sources,
        selected: _selected?.url ?? '',
      ),
    );
    if (url == null ||
        !mounted ||
        !_canInstall ||
        epoch != _store.profileEpoch) {
      return;
    }
    if (url.isEmpty) return _editRepository();
    await _saveRepositories(sources, url);
  }

  Future<void> _editRepository([ModuleSubscription? initial]) async {
    final sources = _store.moduleSubscriptions;
    final epoch = _store.profileEpoch;
    final result = await showDialog<({ModuleSubscription? value})>(
      context: context,
      builder: (_) =>
          ModuleRepositoryEditor(sources: sources, initial: initial),
    );
    if (result == null ||
        !mounted ||
        !_canInstall ||
        epoch != _store.profileEpoch) {
      return;
    }
    final next = [
      for (final item in sources)
        if (item.url != initial?.url) item else ?result.value,
      if (initial == null) ?result.value,
    ];
    await _saveRepositories(
      next,
      result.value?.url ?? next.firstOrNull?.url ?? '',
    );
  }

  Future<void> _saveRepositories(
    List<ModuleSubscription> sources,
    String selected,
  ) async {
    setState(() => _busy = true);
    try {
      await _store.setModuleSubscriptions(sources, selectedUrl: selected);
      if (!mounted) return;
      final active = {
        '',
        for (final item in sources)
          if (item.enabled) item.url,
      };
      _requests.removeWhere((url, _) => !active.contains(url));
      _indexes.removeWhere((url, _) => !active.contains(url));
      _indexErrors.removeWhere((url, _) => !active.contains(url));
      if (selected.isNotEmpty &&
          active.contains(selected) &&
          !_indexes.containsKey(selected)) {
        _loadIndex(selected);
      }
    } catch (error) {
      _show('$error', kind: NoticeKind.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message, {NoticeKind kind = NoticeKind.info}) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(noticeBar(message, kind: kind));
    }
  }

  Future<void> _run(Future<void> Function() work) async {
    if (!_canInstall) return;
    setState(() => _busy = true);
    try {
      await work();
    } catch (failure) {
      _show('$failure', kind: NoticeKind.error);
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  Future<void> _checkUpdates() async {
    if (!_canInstall) return;
    final epoch = _store.profileEpoch;
    bool current() =>
        mounted &&
        _store.profileEpoch == epoch &&
        _store.profile.admin &&
        !_store.locked;
    setState(() => _checking = true);
    try {
      final cloud = _repository.bundledUpdates.check();
      await _loadIndexes();
      final results = await cloud;
      if (!current()) return;
      await _refresh();
      if (!current()) return;
      final installed = _modules ?? const <SourceModule>[];
      final report = moduleUpdateReport(
        cloud: results,
        installed: _error == null ? installed : null,
        index: _index,
      );
      _show(
        report.message,
        kind: report.failed ? NoticeKind.error : NoticeKind.info,
      );
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _skipUnsupported(ModuleIndexEntry entry) {
    final index = _indexes[entry.indexUrl];
    if (!mounted || index == null || !index.entries.contains(entry)) return;
    setState(() {
      _indexes[entry.indexUrl] = ModuleStore(
        index.entries.where((item) => item != entry).toList(),
        warning: index.warning,
      );
    });
  }

  Future<void> _installIndexed(ModuleIndexEntry entry) => _run(() async {
    try {
      final module = await _repository.prepareModule(
        indexed: entry.id,
        indexUrl: entry.indexUrl,
        revision: entry.revision,
        bundled: entry.bundled,
      );
      await _install(module, bundled: entry.bundled);
    } on AppFailure catch (failure) {
      if (failure.code != 'unsupported_module_capability') rethrow;
      _skipUnsupported(entry);
      _show(tr('{0}：{1}', [entry.name, failure]));
    }
  });

  Future<void> _install(SourceModule module, {bool bundled = false}) async {
    if (!mounted) return;
    final epoch = _store.profileEpoch;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => _ModuleDialog(module: module, install: true),
    );
    if (accepted != true || !mounted || _store.profileEpoch != epoch) return;
    final warning = await applyModuleInstall(
      _repository,
      _store,
      module,
      allowSourceChange: module.changesSource,
      bundled: bundled,
    );
    _show(
      warning ?? tr('{0} 已安装', [module.name]),
      kind: warning == null ? NoticeKind.success : NoticeKind.info,
    );
  }

  Future<void> _installAll(List<ModuleIndexEntry> entries) async {
    final epoch = _store.profileEpoch;
    final source = _selected;
    if (source == null || !source.enabled) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => BatchInstallDialog(
        entries: entries,
        title: tr('安装 {0} 个站源？', [entries.length]),
        message: '${source.name}\n${source.url}\n${tr('这些站源会逐个安装并启用。')}',
      ),
    );
    if (!mounted || accepted != true || epoch != _store.profileEpoch) return;
    await _run(
      () async => _show(
        (await installIndexedModules(
          _repository,
          _store,
          entries,
          onUnsupported: _skipUnsupported,
          canContinue: () =>
              _store.profile.admin &&
              !_store.locked &&
              _store.profileEpoch == epoch,
        )).message,
      ),
    );
  }

  Future<void> _installFile() => _run(() async {
    final PlatformFile? file;
    try {
      file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
    } on PlatformException catch (error) {
      if (error.code == 'explorer_not_found') {
        throw AppFailure(tr('当前设备没有系统文件管理器，请使用「局域网传输安装」或「输入下载地址」'));
      }
      rethrow;
    }
    if (file == null) return;
    var location = file.path;
    if (location == null) {
      final size = await file.length();
      if (size == null || size > 8 * 1024 * 1024) {
        throw AppFailure(tr('安装包过大或无法读取'));
      }
      location = path.join(
        (await getApplicationCacheDirectory()).path,
        'module-picked.zip',
      );
      await File(location).writeAsBytes(await file.readAsBytes());
    }
    await _install(await _repository.prepareModule(file: location));
  });

  Future<void> _installAddress() async {
    final address = await showDialog<String>(
      context: context,
      builder: (_) => const _AddressDialog(),
    );
    if (address == null || address.isEmpty) return;
    await _run(
      () async => _install(await _repository.prepareModule(url: address)),
    );
  }

  Future<void> _installLan() async {
    final payload = await showLanTransferDialog(context);
    if (payload == null || !mounted) return;
    await _run(() async {
      switch (payload) {
        case LanModuleUrl(:final url):
          await _install(await _repository.prepareModule(url: url));
        case LanModuleFile(:final path):
          try {
            await _install(await _repository.prepareModule(file: path));
          } finally {
            try {
              await File(path).delete();
            } catch (_) {}
          }
      }
    });
  }

  Future<void> _uninstall(SourceModule module) async {
    if (await _confirmUninstall(module)) await _remove(module);
  }

  Future<bool> _confirmUninstall(SourceModule module) async {
    final title = tr('卸载 {0}？', [module.name]);
    final message = tr('该站源的追剧、观看记录和已下载视频会保留，但在重新安装前不再显示，正在下载的集会暂停。');
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return await showDestructiveConfirmation(
            context,
            title: title,
            message: message,
            action: tr('卸载'),
          ) ==
          true;
    }
    final accepted = await showDialog<bool>(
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
              child: Text(tr('卸载')),
            ),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _remove(SourceModule module) => _run(() async {
    if (_repository.supportsDownloads && SourceSite.isAvailable(module.id)) {
      await _repository.controlDownloads('pauseSource', id: module.id);
    }
    await _repository.uninstallModule(module.id);
    _show(tr('{0} 已卸载', [module.name]), kind: NoticeKind.success);
  });

  Future<void> _toggle(SourceModule module, bool value) {
    final repository = _repository;
    return saveSetting(context, () async {
      await _store.setSourceEnabled(module.id, value);
      if (!value && repository.supportsDownloads) {
        await repository.controlDownloads('pauseSource', id: module.id);
      }
    });
  }

  ValueChanged<bool>? _toggleFor(SourceModule module) =>
      _store.profile.admin &&
          module.error.isEmpty &&
          SourceSite.isAvailable(module.id)
      ? (value) => _toggle(module, value)
      : null;

  Future<void> _details(SourceModule module) => showDialog<void>(
    context: context,
    builder: (_) => _ModuleDialog(module: module, install: false),
  );

  Future<void> _menu(SourceModule module, ModuleIndexEntry? update) =>
      showDialog<void>(
        context: context,
        builder: (menu) => ListenableBuilder(
          listenable: _store,
          builder: (menu, _) {
            final enabled = _canInstall;
            return _ModuleMenu(
              module: module,
              update: update,
              enabled: _store.sourceEnabled(module.id),
              onToggle: _toggleFor(module),
              admin: _store.profile.admin,
              onUpdate: update != null && enabled
                  ? () {
                      Navigator.pop(menu);
                      _installIndexed(update);
                    }
                  : null,
              onUninstall: enabled
                  ? () async {
                      if (!await _confirmUninstall(module) || !menu.mounted) {
                        return;
                      }
                      Navigator.pop(menu);
                      await _remove(module);
                    }
                  : null,
            );
          },
        ),
      );

  EdgeInsets _listPadding({bool reorderable = false}) {
    if (AppScope.of(context).television) {
      return const EdgeInsets.fromLTRB(24, 8, televisionInset, 27);
    }
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final inset = desktop ? DesktopPageHeader.inset : 16.0;
    return EdgeInsets.fromLTRB(
      inset,
      desktop ? 16 : 8,
      inset,
      reorderable ? 12 : 24,
    );
  }

  Widget _list(List<Widget> children) => ListMotion(
    ids: children.indexed.map(
      (pair) => switch (pair.$2.key) {
        ValueKey<Object>(:final value) => value,
        _ => pair.$1,
      },
    ),
    builder: (changes) => ListView.separated(
      padding: _listPadding(),
      itemCount: children.length,
      findItemIndexCallback: changes.indexOf,
      itemBuilder: (_, index) {
        final child = children[index];
        final wave = StaggerWave(key: child.key, wave: index, child: child);
        return child.key == null ? wave : changes.item(wave);
      },
      separatorBuilder: (_, _) => const SizedBox(height: 12),
    ),
  );

  Future<void> _reorder(List<SourceModule> modules, int from, int to) async {
    final ids = [for (final module in modules) module.id];
    ids.insert(to, ids.removeAt(from));
    setState(() => _moving = ids);
    await saveSetting(context, () => _store.setSourceOrder(ids));
    if (mounted) setState(() => _moving = null);
  }

  Widget _reorderable(
    List<SourceModule> modules,
    List<Widget> header,
    Widget Function(SourceModule) card,
  ) => ReorderableListView(
    padding: _listPadding(reorderable: true),
    buildDefaultDragHandles: false,
    header: header.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(spacing: 12, children: header),
          ),
    onReorderItem: (from, to) => _reorder(modules, from, to),
    proxyDecorator: (child, _, animation) => ScaleTransition(
      scale: Tween(begin: 1.0, end: 1.03).animate(animation),
      child: Material(type: MaterialType.transparency, child: child),
    ),
    children: [
      for (final (index, module) in modules.indexed)
        ReorderableDelayedDragStartListener(
          key: ValueKey(module.id),
          index: index,
          child: StaggerWave(
            wave: index,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: card(module),
            ),
          ),
        ),
    ],
  );

  Widget _installedTile(List<SourceModule> modules, int index, Widget child) {
    if (modules.length < 2 || !_store.profile.admin || _store.locked) {
      return child;
    }
    final module = modules[index];
    final radius = AppScope.formFactorOf(context) == FormFactor.pad
        ? AppRadius.card
        : AppRadius.item;
    return DragTarget<SourceModule>(
      key: ValueKey(module.id),
      onWillAcceptWithDetails: (details) => details.data.id != module.id,
      onAcceptWithDetails: (details) {
        final from = modules.indexWhere((item) => item.id == details.data.id);
        if (from >= 0 && _canInstall) _reorder(modules, from, index);
      },
      builder: (context, candidates, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: smoothShape(
            radius,
            side: candidates.isEmpty
                ? BorderSide.none
                : BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                  ),
          ),
        ),
        child: LongPressDraggable<SourceModule>(
          data: module,
          maxSimultaneousDrags: _canInstall && _moving == null ? 1 : 0,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: Material(
            elevation: 4,
            shape: smoothShape(AppRadius.item),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(module.name),
            ),
          ),
          onDragStarted: () => _dragScroll = EdgeDraggingAutoScroller(
            Scrollable.of(context),
            velocityScalar: 12,
          ),
          onDragUpdate: (details) => _dragScroll?.startAutoScrollIfNecessary(
            Rect.fromCenter(
              center: details.globalPosition,
              width: 1,
              height: 64,
            ),
          ),
          onDragEnd: (_) {
            _dragScroll?.stopAutoScroll();
            _dragScroll = null;
          },
          child: child,
        ),
      ),
    );
  }

  Widget _moduleGrid(
    List<Widget> header,
    int count,
    Widget Function(int) tile,
  ) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 12.0;
      final padding = _listPadding();
      final width = constraints.maxWidth - padding.horizontal;
      final columns = math.max(1, (width + gap) ~/ (340 + gap));
      return ListView.separated(
        padding: padding,
        itemCount: header.length + (count + columns - 1) ~/ columns,
        separatorBuilder: (_, _) => const SizedBox(height: gap),
        itemBuilder: (_, row) {
          if (row < header.length) {
            return StaggerWave(wave: row, child: header[row]);
          }
          final first = (row - header.length) * columns;
          return IntrinsicHeight(
            child: Row(
              spacing: gap,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var offset = 0; offset < columns; offset++)
                  Expanded(
                    child: first + offset < count
                        ? StaggerWave(
                            wave: row + offset,
                            child: tile(first + offset),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          );
        },
      );
    },
  );

  Widget _installedTab() {
    final modules = switch (_modules) {
      final loaded? => _arranged(
        loaded,
        _moving ?? [for (final site in SourceSite.allValues) site.id],
      ),
      null => null,
    };
    final enabled = _canInstall;
    final latest = {
      for (final update in availableModuleUpdates(
        modules ?? const [],
        _index.entries,
        const {},
      ))
        update.module.id: update.latest,
    };
    Widget card(SourceModule module) => _InstalledCard(
      key: ValueKey(module.id),
      module: module,
      update: latest[module.id],
      enabled: _store.sourceEnabled(module.id),
      onToggle: _toggleFor(module),
      admin: _store.profile.admin,
      revision: _revision,
      onDetails: AppScope.of(context).television
          ? () => _menu(module, latest[module.id])
          : () => _details(module),
      onUpdate: enabled ? () => _installIndexed(latest[module.id]!) : null,
      onUninstall: enabled ? () => _uninstall(module) : null,
    );
    final header = [if (_error case final error?) _Note(error)];
    if (modules != null && modules.isNotEmpty) {
      final formFactor = AppScope.formFactorOf(context);
      final grid =
          formFactor == FormFactor.window || formFactor == FormFactor.pad;
      final sortable =
          modules.length > 1 &&
          _store.profile.admin &&
          !_store.locked &&
          !AppScope.of(context).television;
      if (grid || sortable) {
        return ListMotion(
          ids: modules.map((module) => module.id),
          builder: (changes) {
            Widget tile(SourceModule module) => changes.item(card(module));
            return grid
                ? _moduleGrid(
                    header,
                    modules.length,
                    (index) =>
                        _installedTile(modules, index, tile(modules[index])),
                  )
                : _reorderable(modules, header, tile);
          },
        );
      }
    }
    return _list([
      ...header,
      if (modules == null && _error == null)
        const _Loading()
      else if (modules != null && modules.isEmpty)
        _Note(tr('还没有安装模块。站源以模块的形式提供，可以从模块仓库、内置或手动安装。'))
      else if (modules != null)
        for (final module in modules) card(module),
    ]);
  }

  Widget _catalogTab({required bool bundled}) {
    final enabled = _canInstall;
    final source = bundled ? null : _selected;
    final url = source?.url ?? '';
    final index = _indexes[url];
    final error = _indexErrors[url] ?? _error;
    final listed = index?.entries ?? const <ModuleIndexEntry>[];
    final header = <Widget>[
      if (!bundled)
        SettingsCard(
          children: [
            if (source == null)
              SettingsTile(
                icon: Icons.add_rounded,
                title: tr('添加仓库'),
                subtitle: tr('输入可信仓库的 index.json 地址，即可浏览并安装模块。'),
                enabled: enabled,
                onTap: enabled ? () => _editRepository() : null,
              )
            else ...[
              SettingsTile(
                icon: Icons.storage_rounded,
                title: source.name,
                subtitle: source.enabled ? tr('切换或添加仓库') : tr('仓库已停用，点击切换或添加'),
                enabled: enabled,
                onTap: enabled ? _selectRepository : null,
              ),
              SettingsTile(
                icon: Icons.tune_rounded,
                title: tr('编辑仓库'),
                subtitle: source.url,
                enabled: enabled,
                onTap: enabled ? () => _editRepository(source) : null,
              ),
            ],
          ],
        ),
    ];
    if (!bundled && (source == null || !source.enabled)) return _list(header);
    if (error != null) return _list([...header, _Note(error)]);
    if (index == null || _modules == null) {
      return _list([...header, const _Loading()]);
    }
    final installed = {for (final module in _modules!) module.id: module};
    final missing = _missingSources(_store, _repository);
    final recoverable = <ModuleIndexEntry>[];
    final uninstalled = <ModuleIndexEntry>[];
    final switching = <ModuleIndexEntry>[];
    for (final entry in listed) {
      final module = installed[entry.id];
      if (module == null) {
        (missing.containsKey(entry.id) ? recoverable : uninstalled).add(entry);
      } else if (!bundled && !module.bundled && !entry.matches(module)) {
        switching.add(entry);
      }
    }
    final fresh = [...recoverable, ...uninstalled];
    final entries = [...fresh, ...switching];
    header.addAll([
      if (index.warning.isNotEmpty) _Note(localizeNativeMessage(index.warning)),
      if (!bundled && fresh.isNotEmpty)
        SettingsCard(
          children: [
            SettingsTile(
              icon: Icons.download_rounded,
              title: tr('安装全部未安装站源'),
              subtitle: tr('当前仓库列出 {0} 个模块，{1} 个未安装', [
                listed.length,
                fresh.length,
              ]),
              enabled: enabled,
              onTap: enabled ? () => _installAll(fresh) : null,
            ),
          ],
        ),
      if (listed.isEmpty && index.warning.isEmpty)
        _Note(bundled ? tr('这个安装包没有内置模块。') : tr('仓库里没有兼容的模块。'))
      else if (fresh.isEmpty && listed.isNotEmpty)
        _Note(
          bundled
              ? tr('内置模块都已安装。')
              : tr('当前仓库列出 {0} 个模块，{1} 个未安装', [listed.length, 0]),
        ),
    ]);
    if (entries.isEmpty) return _list(header);
    Widget card(ModuleIndexEntry entry) => _IndexCard(
      key: ValueKey((entry.indexUrl, entry.id, entry.version)),
      entry: entry,
      switching: installed.containsKey(entry.id),
      records: missing[entry.id],
      onInstall: enabled ? () => _installIndexed(entry) : null,
    );
    if (AppScope.formFactorOf(context) == FormFactor.pad) {
      return ListMotion(
        ids: entries.map((entry) => (entry.indexUrl, entry.id, entry.version)),
        builder: (changes) => _moduleGrid(
          header,
          entries.length,
          (index) => changes.item(card(entries[index])),
        ),
      );
    }
    return _list([...header, ...entries.map(card)]);
  }

  Widget _manualTab() {
    final enabled = _canInstall;
    return _list([
      GroupCard(
        children: [
          SettingsTile(
            title: tr('选择本地文件'),
            enabled: enabled,
            onTap: enabled ? _installFile : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: tr('输入下载地址'),
            enabled: enabled,
            onTap: enabled ? _installAddress : null,
          ),
        ],
      ),
      GroupCard(
        children: [
          SettingsTile(
            title: tr('局域网传输安装'),
            subtitle: tr('同一局域网下扫码发送地址或上传 .zip 安装包'),
            enabled: enabled,
            onTap: enabled ? _installLan : null,
          ),
        ],
      ),
    ]);
  }

  Widget? _refreshButton() {
    final installed = _tabs.index == 0;
    if (!installed && _tabs.index != 1) return null;
    if (!_store.profile.admin || _store.locked) return null;
    final source = _selected;
    if (!installed && (source == null || !source.enabled)) return null;
    final label = installed ? tr('检查站源更新') : tr('刷新');
    final spinning = installed ? _checking : _requests.containsKey(source!.url);
    final refresh = spinning || _busy || _checking
        ? null
        : installed
        ? _checkUpdates
        : () => _loadIndex(source!.url);
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return Tooltip(
        message: label,
        child: DesktopToolbarButton(
          onPressed: refresh,
          horizontalPadding: 0,
          child: SpinningIcon(
            spinning: spinning,
            icon: Icons.refresh_rounded,
            size: 20,
          ),
        ),
      );
    }
    return BarButton(
      icon: Icons.refresh_rounded,
      spinning: spinning,
      tooltip: label,
      onPressed: refresh,
    );
  }

  Widget _tabBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: TabBar(
      controller: _tabs,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      unselectedLabelStyle: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
      tabs: [for (final label in _tabLabels) Tab(text: label)],
    ),
  );

  Widget _progress() => CollapsibleBar(
    visible: _busy,
    duration: Motion.short,
    child: const LinearProgressIndicator(),
  );

  Widget _body() => Column(
    children: [
      _progress(),
      Expanded(
        child: StaggerScope(
          trigger: (_modules != null, _indexes.isNotEmpty),
          offsetY: 16,
          child: TabBarView(
            controller: _tabs,
            children: [
              _installedTab(),
              _catalogTab(bundled: false),
              _catalogTab(bundled: true),
              _manualTab(),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _content() => switch (_tabs.index) {
    0 => _installedTab(),
    1 => _catalogTab(bundled: false),
    2 => _catalogTab(bundled: true),
    _ => _manualTab(),
  };

  void _select(int index) => _tabs.index = index;

  FocusNode? _detailTarget({required bool resume}) {
    final last = _detailScope.focusedChild;
    if (resume && last != null && last.canRequestFocus) return last;
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget(resume: true);
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[_tabs.index]);
    return KeyEventResult.handled;
  }

  Widget _groupList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(televisionInset, 27, 12, 0),
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                tr('模块'),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ),
      Expanded(
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27),
            children: [
              for (final (index, label) in _tabLabels.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SettingsGroupItem(
                    label: label,
                    selected: index == _tabs.index,
                    focusNode: _groupFocus[index],
                    autofocus: index == _tabs.index,
                    onTap: () => _select(index),
                    onFocus: () => _select(index),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _detail() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 27, televisionInset, 0),
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    _tabLabels[_tabs.index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              ?_refreshButton(),
            ],
          ),
        ),
      ),
      _progress(),
      Expanded(
        child: StaggerScope(
          trigger: (
            _tabs.index,
            _modules != null,
            (_tabs.index == 1 || _tabs.index == 2) && _indexes.isNotEmpty,
          ),
          offsetY: 16,
          child: KeyedSubtree(key: ValueKey(_tabs.index), child: _content()),
        ),
      ),
    ],
  );

  Widget _television() => PopScope(
    canPop: !_detailFocused,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) revealFocus(_groupFocus[_tabs.index]);
    },
    child: Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 280,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _onGroupsKey(event),
                child: FocusScope(node: _groupsScope, child: _groupList()),
              ),
            ),
            Expanded(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) =>
                    setState(() => _detailFocused = focused),
                onKeyEvent: (_, event) => _onDetailKey(event),
                child: FocusScope(node: _detailScope, child: _detail()),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _desktop() {
    final root = ModalRoute.settingsOf(context)?.name == 'modules';
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DesktopPageHeader(
              title: tr('模块'),
              leading: root ? null : const BackButton(),
              actions: [?_refreshButton()],
            ),
            DesktopSegmentedControl(
              keyPrefix: 'modules-tab',
              selected: _tabs.index.toString(),
              options: {
                for (final (index, label) in _tabLabels.indexed)
                  '$index': label,
              },
              onSelected: (id) => _select(int.parse(id)),
            ),
            _progress(),
            Expanded(
              child: StaggerScope(
                trigger: (
                  _tabs.index,
                  _modules != null,
                  (_tabs.index == 1 || _tabs.index == 2) && _indexes.isNotEmpty,
                ),
                offsetY: 16,
                child: KeyedSubtree(
                  key: ValueKey(_tabs.index),
                  child: _content(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _store,
    builder: (context, _) => switch (AppScope.formFactorOf(context)) {
      FormFactor.window => _desktop(),
      FormFactor.television => _television(),
      FormFactor.phone || FormFactor.pad => Scaffold(
        appBar: AppBar(
          title: Text(tr('模块')),
          actions: [?_refreshButton(), const SizedBox(width: 8)],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(48),
            child: _tabBar(),
          ),
        ),
        body: _body(),
      ),
    },
  );
}

class _ModuleCard extends StatelessWidget {
  const _ModuleCard({
    required this.name,
    required this.adult,
    required this.version,
    required this.id,
    required this.body,
    this.trailing,
    this.leading = const [],
    this.actions = const [],
    this.onTap,
    this.installed = false,
  });
  final bool installed;
  final String name;
  final bool adult;
  final String version;
  final String id;
  final List<Widget> body;
  final Widget? trailing;
  final List<Widget> leading;
  final List<Widget> actions;
  final VoidCallback? onTap;

  void _reveal(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      box.showOnScreen(rect: (Offset.zero & box.size).inflate(16));
    }
  }

  Widget _desktopCard(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DefaultTextStyle.merge(
          style: theme.textTheme.titleMedium,
          child: _ModuleTitle(name, adult: adult),
        ),
        const SizedBox(height: 4),
        Text(
          [
            tr('版本：{0}', [version.isEmpty ? tr('未标注') : version]),
            tr('标识：{0}', [id]),
          ].join('  ·  '),
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        if (body.isNotEmpty) ...[const SizedBox(height: 6), ...body],
      ],
    );
    final controls = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: [...leading, ...actions, ?trailing],
    );
    return Material(
      color: colors.surfaceContainer,
      shape: smoothShape(AppRadius.item),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        splashFactory: NoSplash.splashFactory,
        overlayColor: AppTheme.overlay(colors.onSurface),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: LayoutBuilder(
            builder: (context, constraints) => constraints.maxWidth >= 640
                ? Row(
                    spacing: 16,
                    children: [
                      Expanded(child: details),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth * .5,
                        ),
                        child: controls,
                      ),
                    ],
                  )
                : Column(
                    spacing: 10,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [details, controls],
                  ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final formFactor = AppScope.formFactorOf(context);
    final desktop = formFactor == FormFactor.window;
    if (desktop && !installed) return _desktopCard(context);
    final grid = desktop || formFactor == FormFactor.pad;
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    final meta = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.35,
    );
    final footer = leading.isNotEmpty || actions.isNotEmpty;
    final bottom = footer ? 10.0 : 14.0;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DefaultTextStyle.merge(
          style: theme.textTheme.titleMedium?.copyWith(fontSize: 18),
          child: _ModuleTitle(name, adult: adult),
        ),
        const SizedBox(height: 2),
        Text(
          tr('版本：{0}', [version.isEmpty ? tr('未标注') : version]),
          style: meta,
        ),
        Text(tr('标识：{0}', [id]), style: meta),
        if (body.isNotEmpty) ...[const SizedBox(height: 6), ...body],
      ],
    );
    final header = television
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _televisionDetails(details, bottom)),
              if (trailing case final trailing?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 14, 12, 0),
                  child: trailing,
                ),
            ],
          )
        : Padding(
            padding: EdgeInsets.fromLTRB(18, 14, 12, bottom),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: details),
                ?trailing,
              ],
            ),
          );
    final content = InkWell(
      onTap: television ? null : onTap,
      splashFactory: desktop ? NoSplash.splashFactory : null,
      child: Column(
        children: [
          header,
          if (grid && footer) const Spacer(),
          if (footer) ...[
            Divider(
              height: 1,
              indent: 18,
              endIndent: 18,
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: grid
                  ? SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: leading.isEmpty
                            ? WrapAlignment.end
                            : WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          ...leading,
                          Wrap(spacing: 8, children: actions),
                        ],
                      ),
                    )
                  : Row(
                      spacing: 8,
                      children: [...leading, const Spacer(), ...actions],
                    ),
            ),
          ],
        ],
      ),
    );
    if (grid) {
      return Material(
        color: theme.colorScheme.surfaceContainer,
        shape: smoothShape(desktop ? AppRadius.item : AppRadius.card),
        clipBehavior: Clip.antiAlias,
        child: content,
      );
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused && television) _reveal(context);
      },
      child: GroupCard(children: [content]),
    );
  }

  Widget _televisionDetails(Widget details, double bottom) {
    final padded = Padding(
      padding: EdgeInsets.fromLTRB(18, 14, 12, bottom),
      child: details,
    );
    final tap = onTap;
    if (tap == null) return padded;
    return TileFocus(
      builder: (focusNode) =>
          InkWell(focusNode: focusNode, onTap: tap, child: padded),
    );
  }
}

ButtonStyle _cardButton(ColorScheme colors, {bool primary = false}) =>
    FilledButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: primary ? colors.primaryContainer : null,
      foregroundColor: primary ? colors.onPrimaryContainer : null,
    );

class _InstalledCard extends StatelessWidget {
  const _InstalledCard({
    super.key,
    required this.module,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.admin,
    required this.revision,
    required this.onDetails,
    required this.onUpdate,
    required this.onUninstall,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final bool admin;
  final int revision;
  final VoidCallback onDetails;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final formFactor = AppScope.formFactorOf(context);
    final desktop = formFactor == FormFactor.window;
    final uninstallStyle = formFactor == FormFactor.pad
        ? FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            foregroundColor: colors.error,
          )
        : null;
    final card = _ModuleCard(
      installed: true,
      name: module.name,
      adult: module.adult,
      version: module.version,
      id: module.id,
      body: [
        if (module.error.isNotEmpty)
          Text(
            localizeNativeMessage(module.error),
            style: TextStyle(color: colors.error),
          )
        else ...[
          if (module.description.isNotEmpty) Text(module.description),
          if (update case final update?)
            Text(
              tr('可更新到 {0}', [update.version]),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ],
      trailing: television
          ? null
          : desktop
          ? Semantics(
              label: module.name,
              child: CupertinoSwitch(
                value: enabled,
                activeTrackColor: colors.primary,
                onChanged: onToggle,
              ),
            )
          : FocusRing(
              radius: 20,
              child: Switch(value: enabled, onChanged: onToggle),
            ),
      onTap: onDetails,
      leading: [
        if (!television && sourceAccountAvailable(module.id))
          SourceAccountButton(
            key: ValueKey(module.id),
            source: module.id,
            sourceName: module.name,
            admin: admin,
            revision: revision,
            style: desktop
                ? FilledButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    shape: smoothShape(9),
                    visualDensity: VisualDensity.standard,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    backgroundColor: Colors.transparent,
                    foregroundColor: colors.onSurface,
                    splashFactory: NoSplash.splashFactory,
                  )
                : _cardButton(colors),
          ),
      ],
      actions: television
          ? const []
          : desktop
          ? [
              if (update != null)
                DesktopToolbarButton(
                  color: colors.primary,
                  onPressed: onUpdate,
                  child: Text(tr('更新')),
                ),
              DesktopToolbarButton(
                color: colors.error,
                onPressed: onUninstall,
                child: Text(tr('卸载')),
              ),
            ]
          : [
              if (update != null) ...[
                FocusRing(
                  child: FilledButton.tonalIcon(
                    style: _cardButton(colors, primary: true),
                    onPressed: onUpdate,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(tr('更新')),
                  ),
                ),
                FocusRing(
                  child: IconButton.filledTonal(
                    visualDensity: VisualDensity.compact,
                    style: uninstallStyle,
                    tooltip: tr('卸载'),
                    onPressed: onUninstall,
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ),
              ] else
                FocusRing(
                  child: FilledButton.tonalIcon(
                    style: uninstallStyle ?? _cardButton(colors),
                    onPressed: onUninstall,
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: Text(tr('卸载')),
                  ),
                ),
            ],
    );
    return television && !enabled ? Opacity(opacity: 0.4, child: card) : card;
  }
}

class _IndexCard extends StatelessWidget {
  const _IndexCard({
    super.key,
    required this.entry,
    required this.switching,
    required this.records,
    required this.onInstall,
  });
  final ModuleIndexEntry entry;
  final bool switching;
  final String? records;
  final VoidCallback? onInstall;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return _ModuleCard(
      name: entry.name,
      adult: entry.adult,
      version: entry.version,
      id: entry.id,
      body: [
        if (entry.description.isNotEmpty) Text(entry.description),
        if (switching) Text(tr('已安装相同 ID 的模块，更新来源不同。')),
        if (records != null)
          Text(
            tr('待恢复：{0}', [records]),
            style: TextStyle(color: colors.primary),
          ),
      ],
      trailing: AppScope.formFactorOf(context) == FormFactor.window
          ? DesktopToolbarButton(
              color: colors.primary,
              onPressed: onInstall,
              child: Text(switching ? tr('换源') : tr('安装')),
            )
          : FocusRing(
              child: FilledButton.tonalIcon(
                style: _cardButton(colors, primary: true),
                onPressed: onInstall,
                icon: const Icon(Icons.download_rounded),
                label: Text(switching ? tr('换源') : tr('安装')),
              ),
            ),
    );
  }
}

class _ModuleTitle extends StatelessWidget {
  const _ModuleTitle(this.text, {required this.adult});
  final String text;
  final bool adult;

  @override
  Widget build(BuildContext context) {
    if (!adult) return Text(text);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      spacing: 8,
      children: [
        Flexible(child: Text(text)),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: ShapeDecoration(
            color: colors.errorContainer,
            shape: smoothShape(AppRadius.tag),
          ),
          child: Text(
            tr('限制级'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onErrorContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

List<(String, String, int, bool, bool)> _moduleFacts(
  SourceModule module, {
  required bool install,
}) {
  final version = module.version.isEmpty ? tr('未标注') : module.version;
  final dynamicHosts = module.dynamicHosts;
  return [
    (
      tr('版本'),
      install && module.installed
          ? '${module.previous.isEmpty ? tr('未标注') : module.previous} → $version'
          : version,
      1,
      false,
      false,
    ),
    (tr('标识'), module.id, 1, false, false),
    if (install && module.changesSource)
      (
        tr('原来源'),
        module.previousIndexUrl.isEmpty ? tr('未绑定仓库') : module.previousIndexUrl,
        1,
        true,
        true,
      ),
    (
      tr('更新来源'),
      module.bundled
          ? tr('内置')
          : module.indexUrl.isEmpty
          ? tr('未绑定仓库')
          : module.indexUrl,
      1,
      false,
      true,
    ),
    (tr('内容分级'), module.adult ? tr('限制级') : tr('非限制级'), 1, false, false),
    (
      tr('可访问的域名'),
      module.hosts.isEmpty ? tr('无') : module.hosts.join('\n'),
      1,
      false,
      true,
    ),
    if (dynamicHosts != null)
      (
        tr('动态域名'),
        describeDynamicHostPolicy(module),
        3,
        isDynamicHostWarning(module),
        false,
      ),
    if (!install && dynamicHosts != null)
      (
        tr('当前动态域名'),
        dynamicHosts.active.isEmpty
            ? tr('尚未获取')
            : dynamicHosts.active.join('\n'),
        1,
        false,
        true,
      ),
    (
      tr('提供的功能'),
      [
        tr('目录、详情和播放'),
        for (final name in module.capabilities)
          moduleCapabilityNames[name] ?? name,
      ].join(tr('、')),
      2,
      false,
      false,
    ),
  ];
}

class _ModuleFact extends StatelessWidget {
  const _ModuleFact(this.title, this.body, {this.warning = false});
  final String title;
  final String body;
  final bool warning;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelLarge),
        Text(
          body,
          style: warning
              ? TextStyle(color: Theme.of(context).colorScheme.error)
              : null,
        ),
      ],
    ),
  );
}

class _ModuleDetails extends StatelessWidget {
  const _ModuleDetails({
    required this.module,
    required this.install,
    this.notes = const [],
  });
  final SourceModule module;
  final bool install;
  final List<Widget> notes;

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final theme = Theme.of(context);
    final label = theme.textTheme.labelLarge;
    final facts = _moduleFacts(module, install: install);
    final content = SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: television ? 4 : 0,
        children: [
          ...notes,
          if (module.description.isNotEmpty)
            television
                ? _FoldedText(module.description, maxLines: 3)
                : Text(module.description),
          if (television)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Table(
                columnWidths: const {0: IntrinsicColumnWidth()},
                defaultVerticalAlignment: TableCellVerticalAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  for (final (title, body, lines, warning, list) in facts)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 24, bottom: 12),
                          child: Text(title, style: label),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: DefaultTextStyle.merge(
                            style: warning
                                ? TextStyle(color: theme.colorScheme.error)
                                : null,
                            child: _FoldedText(
                              body,
                              maxLines: lines,
                              list: list && body.contains('\n'),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            )
          else
            for (final (title, body, _, warning, _) in facts)
              _ModuleFact(title, body, warning: warning),
        ],
      ),
    );
    return television ? SizedBox(width: 600, child: content) : content;
  }
}

class _FoldedText extends StatelessWidget {
  const _FoldedText(this.text, {required this.maxLines, this.list = false});
  final String text;
  final int maxLines;
  final bool list;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final items = list ? text.split('\n') : [text];
      final shown = items.first;
      final suffix = items.length > 1 ? ' +${items.length - 1}' : null;
      final painter = TextPainter(
        text: TextSpan(text: shown, style: DefaultTextStyle.of(context).style),
        maxLines: maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: constraints.maxWidth);
      final folded = suffix != null || painter.didExceedMaxLines;
      painter.dispose();
      final label = Text(
        shown,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
      final content = suffix == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: label),
                Text(suffix),
              ],
            );
      if (!folded) return content;
      return FocusRing(
        radius: 8,
        scale: 1,
        child: InkWell(
          focusColor: Colors.transparent,
          customBorder: smoothShape(8),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => _FullTextDialog(text),
          ),
          child: content,
        ),
      );
    },
  );
}

class _FullTextDialog extends StatefulWidget {
  const _FullTextDialog(this.text);
  final String text;

  @override
  State<_FullTextDialog> createState() => _FullTextDialogState();
}

class _FullTextDialogState extends State<_FullTextDialog> {
  final _scroll = ScrollController();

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
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: SizedBox(
      width: 600,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) => _onKey(event),
        child: SingleChildScrollView(
          controller: _scroll,
          child: Text(widget.text),
        ),
      ),
    ),
  );
}

class _ModuleDialog extends StatelessWidget {
  const _ModuleDialog({required this.module, required this.install});
  final SourceModule module;
  final bool install;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      !install
          ? module.name
          : module.changesSource
          ? tr('更换 {0} 的来源？', [module.name])
          : module.installed
          ? tr('更新 {0}？', [module.name])
          : tr('安装 {0}？', [module.name]),
    ),
    content: _ModuleDetails(
      module: module,
      install: install,
      notes: [
        if (install && module.changesSource)
          Text(tr('换源后保留追剧和观看记录，站源账号需重新登录。')),
      ],
    ),
    actions: [
      if (install) ...[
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
            child: Text(
              module.changesSource
                  ? tr('换源并安装')
                  : module.installed
                  ? tr('更新')
                  : tr('安装'),
            ),
          ),
        ),
      ] else
        FocusRing(
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(tr('关闭')),
          ),
        ),
    ],
  );
}

class _ModuleMenu extends StatelessWidget {
  const _ModuleMenu({
    required this.module,
    required this.update,
    required this.enabled,
    required this.onToggle,
    required this.admin,
    required this.onUpdate,
    required this.onUninstall,
  });
  final SourceModule module;
  final ModuleIndexEntry? update;
  final bool enabled;
  final ValueChanged<bool>? onToggle;
  final bool admin;
  final VoidCallback? onUpdate;
  final VoidCallback? onUninstall;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final toggle = onToggle;
    return AlertDialog(
      title: Text(module.name),
      content: _ModuleDetails(
        module: module,
        install: false,
        notes: [
          if (module.error.isNotEmpty)
            Text(
              localizeNativeMessage(module.error),
              style: TextStyle(color: colors.error),
            ),
          if (update case final update?)
            Text(
              tr('可更新到 {0}', [update.version]),
              style: TextStyle(color: colors.primary),
            ),
        ],
      ),
      actions: [
        if (sourceAccountAvailable(module.id))
          SourceAccountButton(
            source: module.id,
            sourceName: module.name,
            admin: admin,
          ),
        if (update != null)
          FocusRing(
            child: FilledButton.tonalIcon(
              onPressed: onUpdate,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(tr('更新')),
            ),
          ),
        FocusRing(
          child: FilledButton.tonalIcon(
            autofocus: toggle == null,
            onPressed: onUninstall,
            icon: const Icon(Icons.delete_outline_rounded),
            label: Text(tr('卸载')),
          ),
        ),
        FocusRing(
          child: FilledButton.tonalIcon(
            autofocus: true,
            onPressed: toggle == null ? null : () => toggle(!enabled),
            icon: Icon(
              enabled
                  ? Icons.block_rounded
                  : Icons.check_circle_outline_rounded,
            ),
            label: Text(enabled ? tr('禁用') : tr('启用')),
          ),
        ),
      ],
    );
  }
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog();

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('从地址安装')),
    content: FormTextField(
      controller: _controller,
      autofocus: true,
      url: true,
      decoration: const InputDecoration(hintText: 'https://…/module.zip'),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      FocusRing(
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ),
      FocusRing(
        child: FilledButton(onPressed: _submit, child: Text(tr('下一步'))),
      ),
    ],
  );
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(24),
    child: Center(child: CircularProgressIndicator()),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.6,
      ),
    ),
  );
}
