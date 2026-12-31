import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../download_collections.dart';
import '../../download_converter.dart';
import '../../download_overview.dart';
import '../../local_store.dart';
import '../../merge_queue.dart';
import '../../models.dart';
import '../../native_messages.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/bar_button.dart';
import '../widgets/cover_image.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import '../widgets/television_group_page.dart';
import 'download_actions.dart';
import 'downloaded_drama_page.dart';
import 'merge_actions.dart';

typedef _View = ({
  List<DownloadJob> pending,
  List<DownloadedDrama> downloaded,
  List<SourceSite> sources,
  String source,
  Set<String>? selection,
});

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.store,
    required this.downloads,
    required this.converter,
    required this.merges,
    this.showDownloaded = false,
  });
  final LocalStore store;
  final DownloadOverview downloads;
  final DownloadConverter converter;
  final MergeQueue merges;
  final bool showDownloaded;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(
    length: 3,
    initialIndex: widget.showDownloaded ? 1 : 0,
    vsync: this,
    animationDuration: Duration.zero,
  )..addListener(_tabChanged);
  final _sources = ['', '', ''];
  Set<String>? _selection;
  bool _busy = false;
  final _gridColumns = GridColumnsRef();
  final _backFocus = FocusNode();

  bool get _pendingTab => _tabs.index == 0;
  bool get _downloadedTab => _tabs.index == 1;
  bool get _mergeTab => _tabs.index == 2;

  @override
  void initState() {
    super.initState();
    widget.downloads.watch();
  }

  @override
  void didUpdateWidget(DownloadsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads) {
      oldWidget.downloads.unwatch();
      widget.downloads.watch();
    }
  }

  @override
  void dispose() {
    widget.downloads.unwatch();
    _backFocus.dispose();
    _tabs.dispose();
    super.dispose();
  }

  void _tabChanged() {
    if (_tabs.indexIsChanging) return;
    setState(() => _selection = null);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) showMessage(context, error.toString());
    } finally {
      await widget.downloads.refresh();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _control(DownloadJob job) => _run(
    () => AppScope.of(
      context,
    ).repository.controlDownloads(job.active ? 'pause' : 'resume', id: job.id),
  );

  void _controlAll(String command, List<DownloadJob> jobs) => _run(() async {
    final repository = AppScope.of(context).repository;
    final result = await controlDownloadJobs(repository, command, [
      for (final job in jobs) job.id,
    ]);
    if (result.failures.isNotEmpty && mounted) {
      showMessage(
        context,
        tr('{0} 集未能处理：{1}', [
          result.failures.length,
          result.failures.values.first,
        ]),
      );
    }
  });

  Future<void> _cancel(_View view) async {
    final ids = view.selection!;
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('取消下载 {0} 集？', [ids.length]),
          message: tr('已下载的部分会一起删除。'),
          action: tr('取消下载'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids.toList(), done: tr('已取消下载')));
    if (!mounted) return;
    setState(() => _selection = null);
    restoreListFocus(
      context,
      this,
      view.pending.map((job) => job.id),
      view.selection!,
      fallback: [_backFocus],
    );
  }

  _View _viewFor(int index) {
    final jobs = widget.downloads.jobs;
    final pending = index == 0
        ? widget.downloads.pending
        : const <DownloadJob>[];
    final downloaded = index == 1
        ? widget.downloads.groups
        : const <DownloadedDrama>[];
    final sources = switch (index) {
      0 => downloadSources(pending),
      1 => downloadSources(jobs.where((job) => job.completed)),
      _ => const <SourceSite>[],
    };
    final source = sources.any((site) => site.id == _sources[index])
        ? _sources[index]
        : '';
    final visiblePending = source.isEmpty
        ? pending
        : pending.where((job) => job.drama.source == source).toList();
    final visibleDownloaded = source.isEmpty
        ? downloaded
        : downloaded.where((item) => item.drama.source == source).toList();
    return (
      pending: visiblePending,
      downloaded: visibleDownloaded,
      sources: sources,
      source: source,
      selection: index != _tabs.index
          ? null
          : _selection?.intersection(
              index == 0
                  ? {for (final job in visiblePending) job.id}
                  : {for (final item in visibleDownloaded) item.drama.id},
            ),
    );
  }

  Widget _page(BuildContext context, int index, _View view) => switch (index) {
    0 => _pendingList(context, view),
    1 => _downloadedGrid(context, view),
    _ => _mergeList(context),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.store,
      widget.downloads,
      widget.converter,
      widget.merges,
      _tabs,
    ]),
    builder: (context, _) {
      final index = _tabs.index;
      final view = _viewFor(index);
      final body = !widget.downloads.available
          ? StatusView(
              title: tr('当前用户没有下载权限'),
              icon: Icons.lock_outline_rounded,
            )
          : _page(context, index, view);
      final touch = switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.pad => true,
        FormFactor.window || FormFactor.television => false,
      };
      final scopedBody = StaggerScope(
        trigger: (index, view.source),
        offsetY: AppScope.of(context).television ? 16 : 18,
        child: body,
      );
      final swiped = touch && widget.downloads.available
          ? StaggerScope(
              trigger: view.source,
              child: TabBarView(
                controller: _tabs,
                physics: _selection == null
                    ? null
                    : const NeverScrollableScrollPhysics(),
                children: [
                  for (var page = 0; page < _tabs.length; page++)
                    _page(context, page, page == index ? view : _viewFor(page)),
                ],
              ),
            )
          : scopedBody;
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _selection = null);
        },
        child: switch (AppScope.formFactorOf(context)) {
          FormFactor.window => _desktop(context, view, scopedBody),
          FormFactor.phone => _touch(context, view, swiped),
          FormFactor.pad => LayoutBuilder(
            builder: (context, constraints) {
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              return _touch(
                context,
                view,
                swiped,
                wide:
                    constraints.maxWidth >=
                    AppBreakpoints.expanded * math.max(1, scale),
              );
            },
          ),
          FormFactor.television => _television(context, view, scopedBody),
        },
      );
    },
  );

  Widget _textButton(String label, VoidCallback? onPressed, {IconData? icon}) {
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      if (icon != null) {
        return Tooltip(
          message: label,
          child: DesktopToolbarButton(
            onPressed: onPressed,
            horizontalPadding: 0,
            child: Icon(icon, size: 20),
          ),
        );
      }
      return DesktopToolbarButton(onPressed: onPressed, child: Text(label));
    }
    if (AppScope.of(context).television && icon != null) {
      return BarButton(icon: icon, tooltip: label, onPressed: onPressed);
    }
    return FocusRing(
      child: icon == null
          ? TextButton(onPressed: onPressed, child: Text(label))
          : TextButton.icon(
              onPressed: onPressed,
              icon: Icon(icon, size: 18),
              label: Text(label),
            ),
    );
  }

  Widget _pauseAll(_View view, {bool icon = true}) {
    final active = [
      for (final job in view.pending)
        if (job.active) job,
    ];
    return _textButton(
      tr('全部暂停'),
      active.isEmpty || _busy ? null : () => _controlAll('pause', active),
      icon: icon ? Icons.pause_rounded : null,
    );
  }

  Widget _resumeAll(_View view, {bool icon = true}) {
    final paused = [
      for (final job in view.pending)
        if (job.resumable) job,
    ];
    return _textButton(
      tr('全部继续'),
      paused.isEmpty || _busy ? null : () => _controlAll('resume', paused),
      icon: icon ? Icons.play_arrow_rounded : null,
    );
  }

  bool _editable(_View view) => _pendingTab
      ? view.pending.isNotEmpty
      : _downloadedTab && view.downloaded.isNotEmpty;

  Widget _editButton(_View view, {bool icon = true}) => _textButton(
    tr('编辑'),
    _editable(view) ? () => setState(() => _selection = {}) : null,
    icon: icon ? Icons.check_box_outlined : null,
  );

  String _selectedTitle(Set<String> selection) => _downloadedTab
      ? tr('已选择 {0} 部', [selection.length])
      : tr('已选择 {0} 集', [selection.length]);

  Widget _clearMerges({bool icon = true}) => _textButton(
    tr('清除已结束'),
    widget.merges.tasks.any((task) => task.finished)
        ? widget.merges.clearFinished
        : null,
    icon: icon ? Icons.clear_all_rounded : null,
  );

  Future<void> _mergeSelected(_View view) async {
    final groups = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item.episodes,
    ];
    setState(() => _busy = true);
    final queued = await enqueueMerges(context, widget.merges, groups);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (queued) _selection = null;
    });
  }

  Future<void> _removeSelected(_View view) async {
    final items = [
      for (final item in view.downloaded)
        if (view.selection!.contains(item.drama.id)) item,
    ];
    final ids = [
      for (final item in items)
        for (final job in item.episodes) job.id,
    ];
    if (ids.isEmpty ||
        !await confirmRemoval(
          context,
          title: tr('删除 {0} 部剧？', [items.length]),
          message: tr('共 {0} 集，视频文件会一起删除。', [ids.length]),
          action: tr('删除'),
        ) ||
        !mounted) {
      return;
    }
    await _run(() => removeDownloads(context, ids, done: tr('已删除')));
    if (!mounted) return;
    setState(() => _selection = null);
    restoreListFocus(
      context,
      this,
      view.downloaded.map((item) => item.drama.id),
      view.selection!,
      fallback: [_backFocus],
    );
  }

  List<Widget> _selectionActions(_View view) => _downloadedTab
      ? [_mergeSelectedButton(view), _removeSelectedButton(view)]
      : [_cancelButton(view)];

  Widget _selectionButton({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
    bool destructive = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return DesktopToolbarButton(
        color: destructive ? colors.error : null,
        onPressed: onPressed,
        child: Text(label),
      );
    }
    return FocusRing(
      child: FilledButton.icon(
        style: destructive
            ? FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              )
            : null,
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label),
      ),
    );
  }

  Widget _removeSelectedButton(_View view) => _selectionButton(
    label: tr('删除'),
    icon: Icons.delete_outline_rounded,
    destructive: true,
    onPressed: view.selection!.isEmpty || _busy
        ? null
        : () => _removeSelected(view),
  );

  Widget _mergeSelectedButton(_View view) {
    final selection = view.selection!;
    return _selectionButton(
      label: selection.isEmpty
          ? tr('合并')
          : tr('各自合并 {0} 部', [selection.length]),
      icon: Icons.merge_rounded,
      onPressed: selection.isEmpty || _busy ? null : () => _mergeSelected(view),
    );
  }

  Widget _selectAll(_View view) {
    final all = _downloadedTab
        ? {for (final item in view.downloaded) item.drama.id}
        : {for (final job in view.pending) job.id};
    final everything = view.selection!.length == all.length;
    return _textButton(
      everything ? tr('取消全选') : tr('全选'),
      () => setState(() => _selection = everything ? {} : all),
    );
  }

  Widget _cancelButton(_View view) {
    final selection = view.selection!;
    return _selectionButton(
      label: tr('取消下载'),
      icon: Icons.close_rounded,
      destructive: true,
      onPressed: selection.isEmpty || _busy ? null : () => _cancel(view),
    );
  }

  List<String> _tabLabels() {
    final (:pending, :downloaded) = widget.downloads.counts;
    return [
      pending == 0 ? tr('下载中') : tr('下载中 {0}', [pending]),
      downloaded == 0 ? tr('已下载') : tr('已下载 {0}', [downloaded]),
      widget.merges.active == 0
          ? tr('合并')
          : tr('合并 {0}', [widget.merges.active]),
    ];
  }

  Widget _tabBar(double inset) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
        tabs: [for (final label in _tabLabels()) Tab(text: label)],
      ),
    );
  }

  Widget _touch(
    BuildContext context,
    _View view,
    Widget body, {
    bool wide = false,
  }) {
    final selection = view.selection;
    final tabs = PreferredSize(
      preferredSize: const Size.fromHeight(48),
      child: _tabBar(4),
    );
    return Scaffold(
      appBar: wide
          ? AppBar(
              leading: _wideLeading(context, view),
              title: _wideTitle(view),
              actions: [?_wideActions(view), const SizedBox(width: 8)],
              bottom: tabs,
            )
          : selection == null
          ? AppBar(
              title: Text(tr('下载')),
              actions: [
                if (_pendingTab && view.pending.isNotEmpty) ...[
                  IconButton(
                    tooltip: tr('全部暂停'),
                    onPressed: view.pending.any((job) => job.active) && !_busy
                        ? () => _controlAll('pause', [
                            for (final job in view.pending)
                              if (job.active) job,
                          ])
                        : null,
                    icon: const Icon(Icons.pause_rounded),
                  ),
                  IconButton(
                    tooltip: tr('全部继续'),
                    onPressed:
                        view.pending.any((job) => job.resumable) && !_busy
                        ? () => _controlAll('resume', [
                            for (final job in view.pending)
                              if (job.resumable) job,
                          ])
                        : null,
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                  _editButton(view, icon: false),
                ],
                if (_downloadedTab && view.downloaded.isNotEmpty)
                  _editButton(view, icon: false),
                if (_mergeTab) _clearMerges(icon: false),
                const SizedBox(width: 8),
              ],
              bottom: tabs,
            )
          : AppBar(
              leading: IconButton(
                tooltip: tr('退出编辑'),
                onPressed: () => setState(() => _selection = null),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text(_selectedTitle(selection)),
              actions: [_selectAll(view), const SizedBox(width: 8)],
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _chipsSlot(context, _sourceChips(view, inset: 16, scroll: !wide)),
            Expanded(child: body),
          ],
        ),
      ),
      bottomNavigationBar: wide || selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    spacing: 12,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final action in _selectionActions(view))
                        Expanded(child: action),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _desktopSourceMenu(_View view) {
    final index = _tabs.index;
    final labels = {
      '': tr('全部站源'),
      for (final source in view.sources) source.id: source.name,
    };
    return MenuAnchor(
      menuChildren: [
        for (final entry in labels.entries)
          MenuItemButton(
            key: ValueKey('download-source-${entry.key}'),
            requestFocusOnHover: false,
            leadingIcon: entry.key == view.source
                ? const Icon(Icons.check_rounded, size: 18)
                : const SizedBox.square(dimension: 18),
            onPressed: () => setState(() => _sources[index] = entry.key),
            child: Text(entry.value),
          ),
      ],
      builder: (context, controller, _) => DesktopToolbarButton(
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 112),
              child: Text(
                labels[view.source]!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _desktop(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    final labels = _tabLabels();
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DesktopPageHeader(
              title: selection == null ? tr('下载') : _selectedTitle(selection),
              actions: selection != null
                  ? [
                      _selectAll(view),
                      ..._selectionActions(view),
                      DesktopToolbarButton(
                        color: Theme.of(context).colorScheme.primary,
                        onPressed: () => setState(() => _selection = null),
                        child: Text(tr('完成')),
                      ),
                    ]
                  : [
                      if (_pendingTab && view.pending.isNotEmpty) ...[
                        _pauseAll(view),
                        _resumeAll(view),
                      ],
                      if (_mergeTab)
                        _clearMerges(icon: false)
                      else
                        _editButton(view, icon: false),
                    ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DesktopPageHeader.inset,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: 8,
                children: [
                  Expanded(
                    child: DesktopSegmentedControl(
                      keyPrefix: 'download-tab',
                      inset: 0,
                      selected: _tabs.index.toString(),
                      options: {
                        for (final (index, label) in labels.indexed)
                          '$index': label,
                      },
                      onSelected: (id) => _tabs.index = int.parse(id),
                    ),
                  ),
                  if (view.sources.length >= 2) _desktopSourceMenu(view),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget _wideLeading(BuildContext context, _View view) => ToggleIconSwitcher(
    child: view.selection == null
        ? IconButton(
            key: const ValueKey('back'),
            focusNode: _backFocus,
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: () => Navigator.maybePop(context),
            icon: const BackButtonIcon(),
          )
        : IconButton(
            key: const ValueKey('close'),
            tooltip: tr('退出编辑'),
            onPressed: () => setState(() => _selection = null),
            icon: const Icon(Icons.close_rounded),
          ),
  );

  Widget _wideTitle(_View view) => FadeSwitcher(
    duration: Motion.short,
    alignment: AlignmentDirectional.centerStart,
    child: Text(
      view.selection == null ? tr('下载') : _selectedTitle(view.selection!),
      key: ValueKey(view.selection == null),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );

  Widget? _wideActions(_View view) {
    if (view.selection == null && !_editable(view) && !_mergeTab) return null;
    return FadeSwitcher(
      duration: Motion.short,
      alignment: AlignmentDirectional.centerEnd,
      child: view.selection != null
          ? Row(
              key: const ValueKey('editing'),
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                _selectAll(view),
                ..._selectionActions(view),
                _textButton(tr('完成'), () => setState(() => _selection = null)),
              ],
            )
          : _pendingTab && view.pending.isNotEmpty
          ? Row(
              key: const ValueKey('normal'),
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [_pauseAll(view), _resumeAll(view), _editButton(view)],
            )
          : _downloadedTab && view.downloaded.isNotEmpty
          ? KeyedSubtree(
              key: const ValueKey('downloaded'),
              child: _editButton(view),
            )
          : _mergeTab
          ? KeyedSubtree(key: const ValueKey('merges'), child: _clearMerges())
          : const SizedBox.shrink(key: ValueKey('none')),
    );
  }

  Widget _television(BuildContext context, _View view, Widget body) {
    final selection = view.selection;
    return TelevisionGroupPage(
      title: tr('下载'),
      labels: _tabLabels(),
      index: _tabs.index,
      onSelected: (index) => _tabs.index = index,
      editing: selection != null,
      preferContent: true,
      detailTitle: selection == null
          ? [tr('下载中'), tr('已下载'), tr('合并')][_tabs.index]
          : _selectedTitle(selection),
      actions: _wideActions(view),
      belowHeader: _chipsSlot(
        context,
        _sourceChips(view, inset: 24, scroll: true),
      ),
      child: body,
    );
  }

  Widget _chipsSlot(BuildContext context, Widget? chips) => AnimatedSize(
    duration: Motion.of(context, Motion.short),
    curve: Motion.standard,
    alignment: Alignment.topCenter,
    child: chips ?? const SizedBox(width: double.infinity),
  );

  Widget? _sourceChips(
    _View view, {
    required double inset,
    bool scroll = false,
  }) {
    if (view.sources.length < 2) return null;
    Widget chip(String id, String label) => FocusRing(
      radius: 8,
      child: ChoiceChip(
        key: ValueKey('download-source-$id'),
        label: Text(label),
        showCheckmark: false,
        selected: view.source == id,
        onSelected: (_) => setState(() => _sources[_tabs.index] = id),
      ),
    );
    final chips = [
      chip('', tr('全部')),
      for (final site in view.sources) chip(site.id, site.name),
    ];
    if (scroll) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(
          inset,
          8,
          AppScope.of(context).television ? televisionInset : inset,
          4,
        ),
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 8, inset, 4),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  double _contentInset(BuildContext context) =>
      switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.pad => 16,
        FormFactor.window => DesktopPageHeader.inset,
        FormFactor.television => 24,
      };

  EdgeInsets _listPadding(BuildContext context, double top) {
    if (AppScope.of(context).television) {
      return const EdgeInsets.fromLTRB(24, 8, televisionInset, 27);
    }
    final inset = _contentInset(context);
    return EdgeInsets.fromLTRB(inset, top, inset, 32);
  }

  Widget _taskList(
    BuildContext context,
    ListChanges changes, {
    required int count,
    required Widget Function(int index) item,
    Widget? summary,
  }) {
    final pad = AppScope.formFactorOf(context) == FormFactor.pad;
    final inset = _contentInset(context);
    final headerCount = summary == null ? 0 : 1;
    final gap = pad || AppScope.of(context).television ? 12.0 : 8.0;
    Widget list(int columns) => ListView.separated(
      findItemIndexCallback: columns == 1
          ? (key) {
              final index = changes.indexOf(key);
              return index == null ? null : index + headerCount;
            }
          : null,
      padding: _listPadding(context, summary != null || pad ? 8 : 12),
      itemCount: headerCount + (count + columns - 1) ~/ columns,
      separatorBuilder: (_, index) =>
          SizedBox(height: index < headerCount ? 4 : gap),
      itemBuilder: (_, index) {
        if (index < headerCount) return summary!;
        final first = (index - headerCount) * columns;
        if (columns == 1) return item(first);
        return Row(
          spacing: gap,
          children: [
            Expanded(child: item(first)),
            Expanded(
              child: first + 1 < count
                  ? item(first + 1)
                  : const SizedBox.shrink(),
            ),
          ],
        );
      },
    );
    if (!pad) return list(1);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth - 2 * inset - gap) / 2;
        final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
        return list(width >= 400 * math.max(1, scale) ? 2 : 1);
      },
    );
  }

  Widget _pendingList(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.pending.isEmpty),
      child: _pendingBody(context, view),
    ),
  );

  Widget _pendingBody(BuildContext context, _View view) {
    if (view.pending.isEmpty) {
      return StaggerWave(
        wave: 0,
        child: StatusView(
          title: tr('没有正在下载的剧集'),
          message: _missingHint(context),
          icon: Icons.download_rounded,
        ),
      );
    }
    final counts = <String, int>{};
    for (final job in view.pending) {
      final state =
          job.converting && widget.converter.progressOf(job.id) == null
          ? 'queued'
          : job.state;
      counts[state] = (counts[state] ?? 0) + 1;
    }
    final summary = [
      for (final (state, label) in [
        ('downloading', tr('下载中')),
        ('converting', tr('处理中')),
        ('queued', tr('等待')),
        ('paused', tr('已暂停')),
        ('failed', tr('失败')),
      ])
        if (counts[state] case final count?) '$label $count',
    ].join(' · ');
    return ListMotion(
      ids: view.pending.map((job) => job.id),
      focusOwner: AppScope.of(context).television ? this : null,
      filter: view.source,
      builder: (changes) => _taskList(
        context,
        changes,
        count: view.pending.length,
        summary: StaggerWave(
          wave: 0,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              summary,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        item: (index) {
          final job = view.pending[index];
          return changes.item(
            StaggerWave(
              key: ValueKey(job.id),
              wave: index + 1,
              child: _JobRow(
                job: job,
                conversion: widget.converter.progressOf(job.id),
                selected: view.selection?.contains(job.id),
                busy: _busy,
                onToggle: () => _toggle(job.id),
                onSelect: () => setState(() => _selection = {job.id}),
                onControl: () => _control(job),
              ),
            ),
          );
        },
      ),
    );
  }

  String? _missingHint(BuildContext context) => missingSourceHint(
    AppScope.of(context).repository.missingSourceDownloads(),
    tr('集下载'),
  );

  Widget _mergeList(BuildContext context) {
    final tasks = widget.merges.tasks.reversed.toList();
    if (tasks.isEmpty) {
      return StaggerWave(
        wave: 0,
        child: StatusView(
          title: tr('没有合并任务'),
          message: tr('在已下载的剧集里选择多集，或在「已下载」点「编辑」合并整部剧'),
          icon: Icons.merge_rounded,
        ),
      );
    }
    return ListMotion(
      ids: tasks.map((task) => task.id),
      builder: (changes) => _taskList(
        context,
        changes,
        count: tasks.length,
        item: (index) => changes.item(
          StaggerWave(
            key: ValueKey(tasks[index].id),
            wave: index,
            child: _MergeRow(
              task: tasks[index],
              onCancel: () => widget.merges.cancel(tasks[index]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _downloadedGrid(BuildContext context, _View view) => FadeSwitcher(
    scale: true,
    child: KeyedSubtree(
      key: ValueKey(view.downloaded.isEmpty),
      child: _downloadedBody(context, view),
    ),
  );

  Widget _downloadedBody(BuildContext context, _View view) {
    if (view.downloaded.isEmpty) {
      return StaggerWave(
        wave: 0,
        child: StatusView(
          title: tr('没有下载完成的剧集'),
          message: _missingHint(context),
          icon: Icons.download_done_rounded,
        ),
      );
    }
    return ListMotion(
      ids: view.downloaded.map((item) => item.drama.id),
      focusOwner: AppScope.of(context).television ? this : null,
      filter: view.source,
      builder: (changes) => GridView.builder(
        findChildIndexCallback: changes.indexOf,
        padding: AppScope.of(context).television
            ? const EdgeInsets.fromLTRB(24, 18, televisionInset, 27)
            : _listPadding(context, 12),
        gridDelegate: AdaptivePosterGridDelegate.progress(
          context,
          adaptiveTelevisionColumns: true,
          columnsRef: _gridColumns,
        ),
        itemCount: view.downloaded.length,
        itemBuilder: (context, index) {
          final item = view.downloaded[index];
          final cols = math.max(1, _gridColumns.value);
          final relRow = math.max(0, (index ~/ cols) - _gridColumns.topRow);
          return changes.item(
            StaggerWave(
              key: ValueKey(item.drama.id),
              wave: relRow + (index % cols),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => wrapGridRow(
                  index,
                  _gridColumns.value,
                  view.downloaded.length,
                  event,
                ),
                child: ProgressPoster(
                  drama: item.drama,
                  progress: null,
                  caption: tr('{0} 集 · {1}', [
                    item.episodes.length,
                    formatBytes(item.bytes),
                  ]),
                  tag: SourceSite.byId(item.drama.source).name,
                  badge: item.pending > 0
                      ? tr('{0} 集下载中', [item.pending])
                      : null,
                  selected: view.selection?.contains(item.drama.id),
                  onTap: view.selection != null
                      ? () => _toggle(item.drama.id)
                      : () => openPage<void>(
                          context,
                          (_) => DownloadedDramaPage(
                            store: widget.store,
                            downloads: widget.downloads,
                            merges: widget.merges,
                            drama: item.drama,
                          ),
                        ),
                  onMore: view.selection == null
                      ? () => setState(() => _selection = {item.drama.id})
                      : AppScope.of(context).television
                      ? () => _toggle(item.drama.id)
                      : null,
                ),
              ),
            ),
            position: _gridColumns.position,
          );
        },
      ),
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    required this.job,
    required this.conversion,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onSelect,
    required this.onControl,
  });
  final DownloadJob job;
  final double? conversion;
  final bool? selected;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onSelect;
  final VoidCallback onControl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final radius =
        television || AppScope.formFactorOf(context) == FormFactor.pad
        ? AppRadius.card
        : 16.0;
    final downloading = job.state == 'downloading';
    final failed = job.state == 'failed';
    final waiting = job.converting && conversion == null;
    final converted = (conversion ?? 0) > 0 ? conversion : null;
    final state = downloading
        ? '${(job.progress * 100).round()}%'
        : waiting
        ? tr('等待处理')
        : converted != null
        ? '${job.stateLabel} ${(converted * 100).round()}%'
        : job.stateLabel;
    final detail = switch (job.state) {
      'failed' => localizeNativeMessage(job.error),
      'queued' || 'converting' => '',
      _ when job.total > 0 =>
        '${formatBytes(job.bytes)} / ${formatBytes(job.total)}',
      _ when job.bytes > 0 => formatBytes(job.bytes),
      _ => '',
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    final title = tr('{0} 第 {1} 集', [job.drama.title, job.episode.number]);
    return Semantics(
      label: [title, state, if (detail.isNotEmpty) detail].join(tr('，')),
      checked: selected,
      child: FocusRing(
        radius: radius,
        child: Material(
          color: colors.surfaceContainer,
          shape: smoothShape(
            radius,
            side: selected == true
                ? BorderSide(color: colors.primary, width: 2)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: selected != null
                ? onToggle
                : television && !job.converting
                ? onControl
                : null,
            onLongPress: selected == null && !television ? onSelect : null,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                spacing: 16,
                children: [
                  if (selected case final selected?)
                    ExcludeFocus(
                      excluding: television,
                      child: Checkbox(
                        value: selected,
                        onChanged: (_) => onToggle(),
                      ),
                    ),
                  SizedBox(
                    width: 48,
                    height: 72,
                    child: DramaCover(
                      drama: job.drama,
                      radius: 8,
                      details: false,
                    ),
                  ),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          Row(
                            spacing: 8,
                            children: [
                              Flexible(
                                child: Text(
                                  job.drama.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                tr('第 {0} 集', [job.episode.number]),
                                style: TextStyle(
                                  fontSize: 14,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              SourceTag(job.drama.source),
                            ],
                          ),
                          LinearProgressIndicator(
                            value: waiting
                                ? 0
                                : job.converting
                                ? converted
                                : job.progress,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(2),
                            color: downloading || job.converting
                                ? null
                                : colors.outline,
                          ),
                          Row(
                            spacing: 12,
                            children: [
                              Text(
                                state,
                                style: secondary.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: failed
                                      ? colors.error
                                      : downloading || job.converting
                                      ? colors.primary
                                      : null,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: secondary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (selected == null && !job.converting)
                    ExcludeFocus(
                      excluding: television,
                      child: IconButton.filledTonal(
                        tooltip: failed
                            ? tr('重试')
                            : job.active
                            ? tr('暂停')
                            : tr('继续'),
                        onPressed: busy ? null : onControl,
                        icon: ToggleIconSwitcher(
                          child: Icon(
                            key: ValueKey((failed, job.active)),
                            failed
                                ? Icons.refresh_rounded
                                : job.active
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _remainingLabel(Duration remaining) {
  final seconds = remaining.inSeconds + 1;
  if (seconds < 60) return tr('约剩 {0} 秒', [seconds]);
  final minutes = seconds ~/ 60;
  if (minutes < 60) return tr('约剩 {0} 分 {1} 秒', [minutes, seconds % 60]);
  return tr('约剩 {0} 小时 {1} 分', [minutes ~/ 60, minutes % 60]);
}

class _MergeRow extends StatelessWidget {
  const _MergeRow({required this.task, required this.onCancel});
  final MergeTask task;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final running = task.state == MergeState.running;
    final failed = task.state == MergeState.failed;
    final progress = task.progress;
    final state = switch (task.state) {
      MergeState.queued => tr('等待合并'),
      MergeState.running when progress != null =>
        '${task.status} ${(progress * 100).floor()}%',
      MergeState.running => task.status,
      MergeState.done => tr('已完成'),
      MergeState.failed => tr('失败'),
      MergeState.cancelled => tr('已取消'),
    };
    final detail = switch (task.state) {
      MergeState.running => switch (task.remaining) {
        final remaining? => _remainingLabel(remaining),
        null => '',
      },
      MergeState.queued => tr('{0} 集', [task.jobs.length]),
      _ => task.message,
    };
    final secondary = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    return Semantics(
      label: [
        task.fileName,
        state,
        if (detail.isNotEmpty) detail,
      ].join(tr('，')),
      child: Material(
        color: colors.surfaceContainer,
        shape: smoothShape(
          AppScope.of(context).television ||
                  AppScope.formFactorOf(context) == FormFactor.pad
              ? AppRadius.card
              : 16,
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 16,
            children: [
              SizedBox(
                width: 48,
                height: 72,
                child: DramaCover(drama: task.drama, radius: 8, details: false),
              ),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      LinearProgressIndicator(
                        value: switch (task.state) {
                          MergeState.running => progress,
                          MergeState.done => 1,
                          _ => 0,
                        },
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(2),
                        color: running ? null : colors.outline,
                      ),
                      Row(
                        spacing: 12,
                        children: [
                          Text(
                            state,
                            style: secondary.copyWith(
                              fontWeight: FontWeight.w600,
                              color: failed
                                  ? colors.error
                                  : running
                                  ? colors.primary
                                  : null,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              detail,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: secondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!task.finished)
                FocusRing(
                  child: IconButton.filledTonal(
                    tooltip: tr('取消合并'),
                    onPressed: onCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
