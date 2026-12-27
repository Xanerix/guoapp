import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../../watch_history.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../theme/motion.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/destructive_confirmation.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/frosted_header.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

typedef _View = ({
  List<WatchEntry> history,
  List<SourceSite> sources,
  String source,
  List<WatchEntry> shown,
  Set<String>? selection,
});

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.store, this.root = false});
  final LocalStore store;
  final bool root;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  final _query = TextEditingController();
  final _titleIndex = TitleSearchIndex<WatchEntry>(
    (history) => history.map((entry) => entry.drama.title),
  );
  final _firstPoster = FocusNode();
  final _editButton = FocusNode();
  final _searchField = FocusNode();
  final _sectionColumns = <GridColumnsRef>[];
  var _source = '';

  GridColumnsRef _columnsFor(int section) {
    while (_sectionColumns.length <= section) {
      _sectionColumns.add(GridColumnsRef());
    }
    return _sectionColumns[section];
  }

  Set<String>? _selection;
  late Listenable _listenable = Listenable.merge([widget.store, _query]);

  @override
  void didUpdateWidget(HistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _listenable = Listenable.merge([widget.store, _query]);
    }
  }

  @override
  void initState() {
    super.initState();
    if (!widget.root) _keepFocus(_firstPoster);
  }

  @override
  void dispose() {
    _query.dispose();
    _firstPoster.dispose();
    _editButton.dispose();
    _searchField.dispose();
    super.dispose();
  }

  void _keepFocus(FocusNode target) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        if (target.context?.mounted ?? false) revealFocus(target);
      });

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(_firstPoster);
  }

  void _finishEditing() {
    setState(() => _selection = null);
    _keepFocus(_editButton);
  }

  void _toggle(String id) => setState(() {
    final selection = {...?_selection};
    if (!selection.remove(id)) selection.add(id);
    _selection = selection;
  });

  Future<void> _remove(
    _View view,
    Set<String> ids, {
    required bool clear,
  }) async {
    if (ids.isEmpty) return;
    final title = clear ? tr('清空观看记录？') : tr('删除 {0} 条观看记录？', [ids.length]);
    final message = clear
        ? tr('将删除当前列出的 {0} 条观看记录，追剧不受影响。', [ids.length])
        : tr('追剧不受影响。');
    final action = clear ? tr('清空') : tr('删除');
    final confirmed = await showDestructiveConfirmation(
      context,
      title: title,
      message: message,
      action: action,
    );
    if (confirmed != true || !mounted) return;
    await saveSetting(context, () => widget.store.removeHistory(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    restoreListFocus(
      context,
      this,
      view.shown.map((entry) => entry.drama.id),
      ids,
      fallback: [_firstPoster, _searchField],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _listenable,
    builder: (context, _) {
      final history = widget.store.history;
      final sources = watchedSources(history);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final matches = _titleIndex.matcher(history, _query.text);
      final shown = source.isEmpty && _query.text.isEmpty
          ? history
          : [
              for (final entry in history)
                if ((source.isEmpty || entry.drama.source == source) &&
                    matches(entry.drama.title))
                  entry,
            ];
      final view = (
        history: history,
        sources: sources,
        source: source,
        shown: shown,
        selection: _selection?.intersection({
          for (final entry in shown) entry.drama.id,
        }),
      );
      return PopScope(
        canPop: _selection == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _finishEditing();
        },
        child: switch (AppScope.formFactorOf(context)) {
          FormFactor.phone => _phone(context, view),
          FormFactor.pad => _wide(context, view),
          FormFactor.window => _desktop(context, view),
          FormFactor.television => _television(context, view),
        },
      );
    },
  );

  Set<String> _ids(_View view) => {
    for (final entry in view.shown) entry.drama.id,
  };

  Widget _search({double height = 40, FocusNode? focusNode}) => SearchField(
    hint: tr('搜索观看记录'),
    controller: _query,
    focusNode: focusNode,
    height: height,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async {
      final history = widget.store.history;
      final matches = _titleIndex.matcher(history, query);
      return {
        for (final entry in history)
          if (matches(entry.drama.title)) entry.drama.title,
      }.toList();
    },
  );

  Widget _textButton(
    String label,
    VoidCallback? onPressed, {
    IconData? icon,
    FocusNode? focusNode,
  }) => FocusRing(
    child: icon == null
        ? TextButton(
            focusNode: focusNode,
            onPressed: onPressed,
            child: Text(label),
          )
        : TextButton.icon(
            focusNode: focusNode,
            onPressed: onPressed,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
  );

  List<Widget> _browseActions(_View view, {bool icons = true}) => [
    _textButton(
      tr('编辑'),
      view.shown.isEmpty ? null : _startEditing,
      icon: icons ? Icons.check_box_outlined : null,
      focusNode: _editButton,
    ),
    _textButton(
      tr('清空'),
      view.shown.isEmpty ? null : () => _remove(view, _ids(view), clear: true),
      icon: icons ? Icons.delete_outline_rounded : null,
    ),
  ];

  Widget _selectAll(_View view, {bool desktop = false}) {
    final all = _ids(view);
    final everything = view.selection!.length == all.length;
    final label = everything ? tr('取消全选') : tr('全选');
    void toggle() => setState(() => _selection = everything ? {} : all);
    if (desktop) {
      return DesktopToolbarButton(
        onPressed: all.isEmpty ? null : toggle,
        child: Text(all.isEmpty ? tr('全选') : label),
      );
    }
    return _textButton(label, toggle);
  }

  Widget _deleteButton(_View view) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    return FocusRing(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: selection.isEmpty
            ? null
            : () => _remove(view, selection, clear: false),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(tr('删除')),
      ),
    );
  }

  List<Widget> _editActions(_View view) => [
    _selectAll(view),
    _deleteButton(view),
    _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(_View view, double size) => Semantics(
    header: true,
    child: FadeSwitcher(
      duration: Motion.short,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        key: ValueKey(view.selection == null),
        view.selection == null
            ? tr('观看记录')
            : tr('已选择 {0} 部', [view.selection!.length]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: size,
          fontWeight: FontWeight.w700,
          height: 1.25,
        ),
      ),
    ),
  );

  Widget _trailing(_View view, Widget search, {double spacing = 8}) =>
      FadeSwitcher(
        duration: Motion.short,
        alignment: AlignmentDirectional.centerEnd,
        child: Row(
          key: ValueKey(view.selection == null),
          mainAxisSize: MainAxisSize.min,
          spacing: spacing,
          children: view.selection == null
              ? [search, ..._browseActions(view)]
              : _editActions(view),
        ),
      );

  Widget _sourceChip(String id, String label, _View view) => FocusRing(
    radius: 8,
    child: ChoiceChip(
      key: ValueKey('history-source-$id'),
      label: Text(label),
      showCheckmark: false,
      selected: view.source == id,
      onSelected: (_) => setState(() => _source = id),
    ),
  );

  Widget? _sources(_View view, {required double inset, bool scroll = false}) {
    if (view.sources.length < 2) return null;
    final chips = [
      _sourceChip('', tr('全部'), view),
      for (final site in view.sources) _sourceChip(site.id, site.name, view),
    ];
    if (scroll) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
        child: Row(spacing: 8, children: chips),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  Widget _phone(BuildContext context, _View view) {
    final selection = view.selection;
    final root = widget.root;
    final headerPrefs = widget.store.headerPreferences;
    final frosted = headerPrefs.style == HeaderStyle.frostedGradient;
    PreferredSizeWidget buildAppBar({required bool transparent}) => AppBar(
      primary: !transparent,
      backgroundColor: transparent ? Colors.transparent : null,
      surfaceTintColor: transparent ? Colors.transparent : null,
      elevation: transparent ? 0 : null,
      scrolledUnderElevation: transparent ? 0 : null,
      toolbarHeight: transparent ? kToolbarHeight : null,
      leading: selection == null
          ? null
          : IconButton(
              tooltip: tr('退出编辑'),
              onPressed: _finishEditing,
              icon: const Icon(Icons.close_rounded),
            ),
      title: FadeSwitcher(
        duration: Motion.short,
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          key: ValueKey(selection == null),
          selection == null ? tr('观看记录') : tr('已选择 {0} 部', [selection.length]),
        ),
      ),
      actions: [
        FadeSwitcher(
          duration: Motion.short,
          alignment: AlignmentDirectional.centerEnd,
          child: Row(
            key: ValueKey(selection == null),
            mainAxisSize: MainAxisSize.min,
            children: selection == null
                ? _browseActions(view, icons: false)
                : [_selectAll(view)],
          ),
        ),
        const SizedBox(width: 8),
      ],
    );
    final titleHeader = root
        ? FadeSwitcher(
            child: selection == null
                ? PageHeader(
                    key: const ValueKey(false),
                    title: tr('观看记录'),
                    actions: _browseActions(view, icons: false),
                  )
                : PageHeader(
                    key: const ValueKey(true),
                    title: tr('已选择 {0} 部', [selection.length]),
                    actions: [
                      _selectAll(view),
                      _textButton(tr('完成'), _finishEditing),
                    ],
                  ),
          )
        : null;
    final Widget body;
    if (frosted) {
      final topInset = MediaQuery.paddingOf(context).top;
      final headerHeight = root ? PageHeader.phoneHeight : kToolbarHeight;
      final headerExtent = topInset + headerHeight;
      final headerChild = root
          ? titleHeader!
          : SizedBox(
              height: kToolbarHeight,
              child: buildAppBar(transparent: true),
            );
      body = SafeArea(
        top: false,
        bottom: false,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _content(
              context,
              view,
              inset: 16,
              top: headerExtent,
              header: [
                Padding(
                  padding: EdgeInsets.fromLTRB(16, root ? 0 : 4, 16, 8),
                  child: _search(),
                ),
                ?_sources(view, inset: 16, scroll: true),
              ],
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FrostedPageHeader(
                topInset: topInset,
                opacity: headerPrefs.opacity,
                child: headerChild,
              ),
            ),
          ],
        ),
      );
    } else {
      body = SafeArea(
        top: root,
        bottom: false,
        child: _content(
          context,
          view,
          inset: 16,
          header: [
            ?titleHeader,
            Padding(
              padding: EdgeInsets.fromLTRB(16, root ? 0 : 4, 16, 8),
              child: _search(),
            ),
            ?_sources(view, inset: 16, scroll: true),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: root || frosted ? null : buildAppBar(transparent: false),
      body: body,
      bottomNavigationBar: selection == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(height: 48, child: _deleteButton(view)),
              ),
            ),
    );
  }

  Widget _desktop(BuildContext context, _View view) {
    final selection = view.selection;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: _content(
          context,
          view,
          inset: DesktopPageHeader.inset,
          header: [
            DesktopPageHeader(
              leading: !widget.root && selection == null
                  ? const BackButton()
                  : null,
              title: selection == null
                  ? tr('历史')
                  : tr('已选择 {0} 部', [selection.length]),
              search: selection == null
                  ? DesktopSearchField(
                      controller: _query,
                      focusNode: _searchField,
                      hint: tr('搜索观看记录'),
                    )
                  : null,
              actions: selection == null
                  ? [
                      Tooltip(
                        message: tr('清空'),
                        child: DesktopToolbarButton(
                          onPressed: view.shown.isEmpty
                              ? null
                              : () => _remove(view, _ids(view), clear: true),
                          horizontalPadding: 0,
                          child: const Icon(
                            Icons.delete_outline_rounded,
                            size: 20,
                          ),
                        ),
                      ),
                      DesktopToolbarButton(
                        onPressed: view.shown.isEmpty ? null : _startEditing,
                        child: Text(tr('编辑')),
                      ),
                    ]
                  : [
                      _selectAll(view, desktop: true),
                      DesktopToolbarButton(
                        color: Theme.of(context).colorScheme.error,
                        onPressed: selection.isEmpty
                            ? null
                            : () => _remove(view, selection, clear: false),
                        child: Text(tr('删除')),
                      ),
                      DesktopToolbarButton(
                        color: Theme.of(context).colorScheme.primary,
                        onPressed: _finishEditing,
                        child: Text(tr('完成')),
                      ),
                    ],
            ),
            if (view.sources.length >= 2)
              DesktopSegmentedControl(
                keyPrefix: 'history-source',
                selected: view.source,
                onSelected: (id) => setState(() => _source = id),
                options: {
                  '': tr('全部'),
                  for (final site in view.sources) site.id: site.name,
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _wide(BuildContext context, _View view) {
    final leading = ToggleIconSwitcher(
      child: view.selection == null
          ? widget.root
                ? const SizedBox(key: ValueKey(false), width: 8)
                : const BackButton(key: ValueKey(false))
          : IconButton(
              key: const ValueKey(true),
              tooltip: tr('退出编辑'),
              onPressed: _finishEditing,
              icon: const Icon(Icons.close_rounded),
            ),
    );
    final title = _title(view, 28);
    final search = _search();
    final actions = view.selection == null
        ? _browseActions(view)
        : _editActions(view);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: _content(
          context,
          view,
          inset: 32,
          header: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 32, 16),
              child: SizedBox(
                height: 48,
                child: LayoutBuilder(
                  builder: (context, constraints) => Row(
                    spacing: 8,
                    children: [
                      leading,
                      Expanded(child: title),
                      FadeSwitcher(
                        child: Row(
                          key: ValueKey(view.selection != null),
                          mainAxisSize: MainAxisSize.min,
                          spacing: 8,
                          children: [
                            if (view.selection == null)
                              SizedBox(
                                width: (constraints.maxWidth + 36 - 400).clamp(
                                  160.0,
                                  280.0,
                                ),
                                child: search,
                              ),
                            ...actions,
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            ?_sources(view, inset: 32),
          ],
        ),
      ),
    );
  }

  Widget _television(BuildContext context, _View view) => Scaffold(
    body: SafeArea(
      child: _content(
        context,
        view,
        inset: televisionInset,
        top: 27,
        header: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              televisionInset,
              0,
              televisionInset,
              8,
            ),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 12,
                children: [
                  Expanded(child: _title(view, 24)),
                  _trailing(
                    view,
                    SizedBox(
                      width: 260,
                      child: _search(focusNode: _searchField),
                    ),
                    spacing: 12,
                  ),
                ],
              ),
            ),
          ),
          ?_sources(view, inset: televisionInset),
        ],
      ),
    ),
  );

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    required List<Widget> header,
  }) {
    final periodOf = WatchPeriod.classifier(DateTime.now());
    final periods = <WatchPeriod, List<WatchEntry>>{};
    for (final entry in view.shown) {
      periods.putIfAbsent(periodOf(entry.updatedAt), () => []).add(entry);
    }
    final first = view.shown.firstOrNull;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final sectionSlivers = <Widget>[];
    var waveBase = 0;
    for (final (section, MapEntry(key: period, value: entries))
        in periods.entries.indexed) {
      final columnsRef = _columnsFor(section);
      final cols = math.max(1, columnsRef.value);
      final topRow = columnsRef.topRow;
      final sectionWave = waveBase;
      final gridWaveBase = topRow > 0 ? 0 : sectionWave + 1;
      sectionSlivers.add(
        SliverPadding(
          padding: desktop
              ? DesktopPageHeader.sectionPadding(
                  first: section == 0,
                  hasFilters: view.sources.length >= 2,
                )
              : EdgeInsets.fromLTRB(inset + 4, 12, inset, 10),
          sliver: SliverToBoxAdapter(
            child: StaggerWave(
              wave: sectionWave,
              child: Semantics(
                header: true,
                child: Text(
                  period.label,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      sectionSlivers.add(
        SliverPadding(
          key: ValueKey(period),
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: ListMotion(
            focusOwner: AppScope.of(context).television ? this : null,
            filter: (view.source, _query.text, widget.store.profile.id),
            ids: entries.map((entry) => entry.drama.id),
            builder: (changes) => SliverGrid.builder(
              findChildIndexCallback: changes.indexOf,
              gridDelegate: AdaptivePosterGridDelegate.progress(
                context,
                columnsRef: columnsRef,
              ),
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                final currentCols = math.max(1, columnsRef.value);
                final relRow = math.max(
                  0,
                  (index ~/ currentCols) - columnsRef.topRow,
                );
                final wave = gridWaveBase + relRow + (index % currentCols);
                return changes.item(
                  StaggerWave(
                    key: ValueKey(entry.drama.id),
                    wave: wave,
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) => wrapGridRow(
                        index,
                        columnsRef.value,
                        entries.length,
                        event,
                      ),
                      child: _poster(
                        context,
                        entry,
                        view.selection,
                        focusNode: entry == first ? _firstPoster : null,
                      ),
                    ),
                  ),
                  position: columnsRef.position,
                );
              },
            ),
          ),
        ),
      );
      final totalRows = (entries.length + cols - 1) ~/ cols;
      final visibleRows = math.max(0, totalRows - topRow);
      waveBase += (topRow > 0 ? 0 : 1) + visibleRows;
    }
    return StaggerScope(
      trigger: view.source,
      child: CustomScrollView(
        dragStartBehavior: AppScope.dragStartOf(context),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: top),
            sliver: SliverList.list(children: header),
          ),
          if (view.shown.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: StaggerWave(
                wave: 0,
                child: FadeSwitcher(
                  scale: true,
                  child: StatusView(
                    key: ValueKey(view.history.isEmpty),
                    title: view.history.isEmpty ? tr('还没有观看记录') : tr('没有匹配的记录'),
                    message: view.history.isEmpty
                        ? missingSourceHint(
                            widget.store.missingSourceRecords().history,
                            tr('条观看记录'),
                          )
                        : null,
                    icon: view.history.isEmpty
                        ? Icons.history_rounded
                        : Icons.search_off_rounded,
                  ),
                ),
              ),
            )
          else ...[
            ...sectionSlivers,
            SliverPadding(
              padding: EdgeInsets.only(
                bottom: AppScope.of(context).television
                    ? 27
                    : 32 + MediaQuery.paddingOf(context).bottom,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _poster(
    BuildContext context,
    WatchEntry entry,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.drama;
    final total = drama.episodes;
    final finished = total > 0 && entry.episode >= total && entry.finished;
    return ProgressPoster(
      drama: drama,
      focusNode: focusNode,
      progress: total > 0 ? entry.episode / total : 0,
      caption: finished ? tr('已看完') : tr('看到第 {0} 集', [entry.episode]),
      longCaption: !finished && total > 0
          ? tr('看到第 {0} 集 / 共 {1} 集', [entry.episode, total])
          : null,
      tag: SourceSite.byId(drama.source).name,
      selected: selection?.contains(drama.id),
      onTap: selection == null
          ? () => openDramaDetail(context, widget.store, drama)
          : () => _toggle(drama.id),
      onMore: selection == null
          ? () => setState(() => _selection = {drama.id})
          : null,
    );
  }
}
