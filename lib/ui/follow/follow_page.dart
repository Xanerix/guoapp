import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../follow_list.dart';
import '../../follow_updater.dart';
import '../../header_preferences.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_modules.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../settings/settings_rows.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/destructive_confirmation.dart';
import '../widgets/drama_grid.dart';
import '../widgets/drama_tile.dart';
import '../widgets/focus_ring.dart';
import '../widgets/frosted_header.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

typedef _View = ({
  List<Drama> follows,
  List<SourceSite> sources,
  String source,
  List<FollowEntry> shown,
  Set<String>? selection,
});

class FollowPage extends StatefulWidget {
  const FollowPage({
    super.key,
    required this.store,
    this.updater,
    required this.entryFocus,
    required this.onExitUp,
  });
  final LocalStore store;
  final FollowUpdater? updater;
  final FocusNode entryFocus;
  final VoidCallback onExitUp;

  @override
  State<FollowPage> createState() => _FollowPageState();
}

class _FollowPageState extends State<FollowPage> {
  final _query = TextEditingController();
  final _titleIndex = TitleSearchIndex<FollowEntry>(
    (entries) => entries.expand((entry) => entry.searchableTitles),
  );
  final _searchFocus = FocusNode();
  final _refreshButton = FocusNode();
  final _editButton = FocusNode();
  final _sectionColumns = <GridColumnsRef>[];
  var _source = '';

  GridColumnsRef _columnsFor(int section) {
    while (_sectionColumns.length <= section) {
      _sectionColumns.add(GridColumnsRef());
    }
    return _sectionColumns[section];
  }

  Set<String>? _selection;
  Future<void>? _refreshing;
  late Listenable _listenable = _buildListenable();
  int? _entriesRevision;
  List<FollowEntry> _entries = const [];

  List<FollowEntry> _groupedEntries(List<Drama> follows) {
    final store = widget.store;
    if (_entriesRevision != store.libraryRevision) {
      _entries = groupFollowedDramas(
        follows,
        stateOf: store.following,
        watchOf: store.watched,
      );
      _entriesRevision = store.libraryRevision;
    }
    return _entries;
  }

  Listenable _buildListenable() => Listenable.merge([
    widget.store,
    _query,
    if (widget.updater != null) widget.updater!,
  ]);

  @override
  void didUpdateWidget(FollowPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) _entriesRevision = null;
    if (oldWidget.store != widget.store ||
        oldWidget.updater != widget.updater) {
      _listenable = _buildListenable();
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _searchFocus.dispose();
    _refreshButton.dispose();
    _editButton.dispose();
    super.dispose();
  }

  void _keepFocus(FocusNode target) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !AppScope.of(context).television) return;
        final focused = FocusManager.instance.primaryFocus;
        if (focused != null && focused is! FocusScopeNode) return;
        if (target.context?.mounted ?? false) {
          revealFocus(target);
        } else {
          widget.onExitUp();
        }
      });

  void _startEditing() {
    setState(() => _selection = {});
    _keepFocus(widget.entryFocus);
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

  Future<void> _refresh(String source) {
    final active = _refreshing;
    if (active != null) return active;
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return Future.value();
    final task = _runRefresh(updater, source);
    _refreshing = task;
    return task.whenComplete(() {
      if (identical(_refreshing, task)) _refreshing = null;
    });
  }

  Future<void> _runRefresh(FollowUpdater updater, String source) async {
    final result = await updater.refresh(
      source: source.isEmpty ? null : source,
    );
    if (!mounted) return;
    final String message;
    if (result.cancelled) {
      message = result.updated > 0
          ? tr('已停止，发现 {0} 部有更新', [result.updated])
          : tr('已停止检查更新');
    } else if (result.checked == 0) {
      message = tr('当前追剧无需检查更新');
    } else if (result.updated > 0) {
      message = result.failed > 0
          ? tr('发现 {0} 部有更新，{1} 部检查失败', [result.updated, result.failed])
          : tr('发现 {0} 部追剧有更新', [result.updated]);
    } else if (result.failed == result.checked) {
      message = tr('检查更新失败，请稍后再试');
    } else if (result.failed > 0) {
      message = tr('暂无更新，{0} 部检查失败', [result.failed]);
    } else {
      message = tr('已检查 {0} 部追剧，暂无更新', [result.checked]);
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _open(FollowEntry entry) {
    if (entry.hasUpdates) {
      saveSetting(
        context,
        () => widget.store.markUpdatesReadBatch(entry.followedIds),
      );
    }
    openDramaDetail(context, widget.store, entry.displayDrama);
  }

  Future<void> _unfollow(_View view, List<FollowEntry> selected) async {
    final ids = {for (final entry in selected) ...entry.followedIds};
    if (ids.isEmpty) return;
    final hasSeries = ids.length > selected.length;
    final title = !hasSeries
        ? tr('取消追剧 {0} 部？', [ids.length])
        : selected.length == 1
        ? tr('取消追剧该系列（共 {0} 季）？', [ids.length])
        : tr('取消追剧 {0} 项（共 {1} 季）？', [selected.length, ids.length]);
    final content = hasSeries ? tr('将取消所选系列中全部已追季，观看记录会保留。') : tr('观看记录会保留。');
    final confirmed = await showDestructiveConfirmation(
      context,
      title: title,
      message: content,
      action: tr('取消追剧'),
    );
    if (confirmed != true || !mounted) return;
    await saveSetting(context, () => widget.store.removeFavorites(ids));
    if (!mounted) return;
    setState(() => _selection = null);
    restoreListFocus(
      context,
      this,
      [
        for (final updated in [true, false])
          for (final entry in view.shown)
            if (entry.hasUpdates == updated) entry.key,
      ],
      view.selection!,
      fallback: [widget.entryFocus],
      onEmpty: widget.onExitUp,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _listenable,
    builder: (context, _) {
      final follows = widget.store.favorites;
      final sources = followedSources(follows);
      final source = sources.any((site) => site.id == _source) ? _source : '';
      final entries = _groupedEntries(follows);
      final matches = _titleIndex.matcher(entries, _query.text);
      final all = _query.text.trim().isEmpty;
      final shown = source.isEmpty && all
          ? entries
          : [
              for (final entry in entries)
                if ((source.isEmpty || entry.source == source) &&
                    (all || entry.searchableTitles.any(matches)))
                  entry,
            ];
      final view = (
        follows: follows,
        sources: sources,
        source: source,
        shown: shown,
        selection: _selection?.intersection({
          for (final entry in shown) entry.key,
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

  Set<String> _ids(_View view) => {for (final entry in view.shown) entry.key};

  Widget _search({FocusNode? focusNode}) => SearchField(
    hint: tr('搜索追剧'),
    controller: _query,
    focusNode: focusNode,
    onSubmitted: (_) {},
    letterKeyboard: widget.store.televisionKeyboard,
    matches: (query) async {
      final entries = _groupedEntries(widget.store.favorites);
      final matches = _titleIndex.matcher(entries, query);
      final all = query.trim().isEmpty;
      return {
        for (final entry in entries)
          if (all || entry.searchableTitles.any(matches))
            entry.displayDrama.title,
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

  bool _hasRefreshTargets(_View view) => view.source.isEmpty
      ? view.follows.isNotEmpty
      : view.follows.any((drama) => drama.source == view.source);

  Widget? _refreshButtonFor(_View view, {bool icon = true}) {
    final updater = widget.updater;
    if (updater == null || !updater.supportsRefresh) return null;
    if (updater.manualRefreshing) {
      final total = updater.manualTotal;
      final label = total > 0
          ? tr('检查中 {0}/{1}', [updater.manualCompleted, total])
          : tr('检查中');
      return FocusRing(
        child: TextButton.icon(
          focusNode: _refreshButton,
          onPressed: updater.cancelRefresh,
          icon: const SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          label: Text(label),
        ),
      );
    }
    final refresh = _hasRefreshTargets(view)
        ? () => _refresh(view.source)
        : null;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return Tooltip(
        message: tr('刷新'),
        child: DesktopToolbarButton(
          onPressed: refresh,
          horizontalPadding: 0,
          child: const Icon(Icons.refresh_rounded, size: 20),
        ),
      );
    }
    return _textButton(
      tr('刷新'),
      refresh,
      icon: icon ? Icons.refresh_rounded : null,
      focusNode: _refreshButton,
    );
  }

  Widget _editButtonFor(_View view, {bool icon = true}) => _textButton(
    tr('编辑'),
    view.shown.isEmpty ? null : _startEditing,
    icon: icon ? Icons.check_box_outlined : null,
    focusNode: _editButton,
  );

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

  Widget _unfollowButton(_View view, {bool desktop = false}) {
    final colors = Theme.of(context).colorScheme;
    final selection = view.selection!;
    final selected = [
      for (final entry in view.shown)
        if (selection.contains(entry.key)) entry,
    ];
    final onPressed = selected.isEmpty ? null : () => _unfollow(view, selected);
    if (desktop) {
      return DesktopToolbarButton(
        color: colors.error,
        onPressed: onPressed,
        child: Text(tr('取消追剧')),
      );
    }
    return FocusRing(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: colors.error,
          foregroundColor: colors.onError,
        ),
        onPressed: onPressed,
        icon: const Icon(Icons.bookmark_remove_outlined, size: 18),
        label: Text(tr('取消追剧')),
      ),
    );
  }

  List<Widget> _editActions(_View view, {bool desktop = false}) => [
    _selectAll(view, desktop: desktop),
    _unfollowButton(view, desktop: desktop),
    if (desktop)
      DesktopToolbarButton(
        color: Theme.of(context).colorScheme.primary,
        onPressed: _finishEditing,
        child: Text(tr('完成')),
      )
    else
      _textButton(tr('完成'), _finishEditing),
  ];

  Widget _title(String text, double size) => Semantics(
    header: true,
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: size,
        fontWeight: FontWeight.w700,
        height: 1.25,
      ),
    ),
  );

  Widget _sourceChip(String id, String label, _View view) => FocusRing(
    radius: 8,
    child: ChoiceChip(
      key: ValueKey('follow-source-$id'),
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
    final headerPrefs = widget.store.headerPreferences;
    final frosted = headerPrefs.style == HeaderStyle.frostedGradient;
    final titleHeader = FadeSwitcher(
      child: selection == null
          ? PageHeader(
              key: const ValueKey(false),
              title: tr('追剧'),
              actions: [
                ?_refreshButtonFor(view, icon: false),
                _editButtonFor(view, icon: false),
              ],
            )
          : PageHeader(
              key: const ValueKey(true),
              title: tr('已选择 {0} 部', [selection.length]),
              actions: [
                _selectAll(view),
                _textButton(tr('完成'), _finishEditing),
              ],
            ),
    );
    final Widget body;
    if (frosted) {
      final topInset = MediaQuery.paddingOf(context).top;
      final headerExtent = topInset + PageHeader.phoneHeight;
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
              pullEdgeOffset: headerExtent,
              header: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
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
                child: titleHeader,
              ),
            ),
          ],
        ),
      );
    } else {
      body = SafeArea(
        bottom: false,
        child: _content(
          context,
          view,
          inset: 16,
          header: [
            titleHeader,
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _search(),
            ),
            ?_sources(view, inset: 16, scroll: true),
          ],
        ),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: selection == null
          ? null
          : Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                12 + MediaQuery.paddingOf(context).bottom,
              ),
              child: SizedBox(height: 48, child: _unfollowButton(view)),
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
              title: selection == null
                  ? tr('追剧')
                  : tr('已选择 {0} 部', [selection.length]),
              search: selection == null
                  ? DesktopSearchField(
                      controller: _query,
                      focusNode: _searchFocus,
                      hint: tr('搜索追剧'),
                    )
                  : null,
              actions: selection == null
                  ? [
                      ?_refreshButtonFor(view),
                      DesktopToolbarButton(
                        onPressed: view.shown.isEmpty ? null : _startEditing,
                        child: Text(tr('编辑')),
                      ),
                    ]
                  : _editActions(view, desktop: true),
            ),
            if (view.sources.length >= 2)
              DesktopSegmentedControl(
                keyPrefix: 'follow-source',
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
    final title = _title(tr('追剧'), 28);
    final search = _search();
    final refresh = _refreshButtonFor(view);
    final edit = _editButtonFor(view);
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
                child: FadeSwitcher(
                  child: view.selection == null
                      ? Padding(
                          key: const ValueKey(false),
                          padding: const EdgeInsets.only(left: 12),
                          child: LayoutBuilder(
                            builder: (context, constraints) => Row(
                              spacing: 8,
                              children: [
                                Expanded(child: title),
                                SizedBox(
                                  width: (constraints.maxWidth + 48 - 460)
                                      .clamp(140.0, 280.0),
                                  child: search,
                                ),
                                ?refresh,
                                edit,
                              ],
                            ),
                          ),
                        )
                      : Row(
                          key: const ValueKey(true),
                          spacing: 8,
                          children: [
                            IconButton(
                              tooltip: tr('退出编辑'),
                              onPressed: _finishEditing,
                              icon: const Icon(Icons.close_rounded),
                            ),
                            Expanded(
                              child: _title(
                                tr('已选择 {0} 部', [view.selection!.length]),
                                28,
                              ),
                            ),
                            ..._editActions(view),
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

  Widget _television(BuildContext context, _View view) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event is KeyUpEvent ||
          event.logicalKey != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      final moved = FocusManager.instance.primaryFocus?.focusInDirection(
        TraversalDirection.up,
      );
      if (moved != true) widget.onExitUp();
      return KeyEventResult.handled;
    },
    child: Scaffold(
      body: SafeArea(
        top: false,
        child: _content(
          context,
          view,
          inset: televisionInset,
          top: 14,
          header: [
            if (view.follows.isNotEmpty || view.selection != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  televisionInset,
                  0,
                  televisionInset,
                  8,
                ),
                child: SizedBox(
                  height: 48,
                  child: FadeSwitcher(
                    child: Row(
                      key: ValueKey(view.selection == null),
                      spacing: 12,
                      children: view.selection == null
                          ? [
                              SizedBox(
                                width: 260,
                                child: _search(
                                  focusNode: view.shown.isEmpty
                                      ? widget.entryFocus
                                      : null,
                                ),
                              ),
                              const Spacer(),
                              ?_refreshButtonFor(view),
                              _editButtonFor(view),
                            ]
                          : [
                              Expanded(
                                child: _title(
                                  tr('已选择 {0} 部', [view.selection!.length]),
                                  24,
                                ),
                              ),
                              ..._editActions(view),
                            ],
                    ),
                  ),
                ),
              ),
            ?_sources(view, inset: televisionInset),
          ],
        ),
      ),
    ),
  );

  Widget _content(
    BuildContext context,
    _View view, {
    required double inset,
    double top = 0,
    double pullEdgeOffset = 0,
    required List<Widget> header,
  }) {
    final updated = [
      for (final entry in view.shown)
        if (entry.hasUpdates) entry,
    ];
    final rest = [
      for (final entry in view.shown)
        if (!entry.hasUpdates) entry,
    ];
    final sections = <(String?, List<FollowEntry>)>[
      if (updated.isNotEmpty) (tr('有更新'), updated),
      if (rest.isNotEmpty) (updated.isEmpty ? null : tr('其他追剧'), rest),
    ];
    final first = view.shown.isEmpty
        ? null
        : (updated.firstOrNull ?? rest.first);
    final pullable =
        !AppScope.of(context).television &&
        view.selection == null &&
        widget.updater?.supportsRefresh == true &&
        _hasRefreshTargets(view);
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final hasFilters = view.sources.length >= 2;
    final sectionSlivers = <Widget>[];
    var waveBase = 0;
    for (final (section, (label, dramas)) in sections.indexed) {
      final columnsRef = _columnsFor(section);
      final cols = math.max(1, columnsRef.value);
      final topRow = columnsRef.topRow;
      final sectionWave = waveBase;
      final gridWaveBase = topRow > 0
          ? 0
          : sectionWave + (label != null ? 1 : 0);
      if (label != null) {
        sectionSlivers.add(
          SliverPadding(
            padding: desktop
                ? DesktopPageHeader.sectionPadding(
                    first: section == 0,
                    hasFilters: hasFilters,
                  )
                : EdgeInsets.fromLTRB(inset + 4, 12, inset, 10),
            sliver: SliverToBoxAdapter(
              child: StaggerWave(
                wave: sectionWave,
                child: Semantics(
                  header: true,
                  child: Text.rich(
                    TextSpan(
                      text: label,
                      children: [
                        TextSpan(
                          text: '  ${dramas.length}',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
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
      }
      sectionSlivers.add(
        SliverPadding(
          key: ValueKey(dramas.first.hasUpdates),
          padding: EdgeInsets.fromLTRB(
            inset,
            label != null
                ? 0
                : (desktop
                      ? DesktopPageHeader.contentGap(hasFilters: hasFilters)
                      : 12),
            inset,
            0,
          ),
          sliver: ListMotion(
            focusOwner: AppScope.of(context).television ? this : null,
            filter: (view.source, _query.text, widget.store.profile.id),
            ids: dramas.map((entry) => entry.key),
            builder: (changes) => SliverGrid.builder(
              findChildIndexCallback: changes.indexOf,
              gridDelegate: AdaptivePosterGridDelegate.progress(
                context,
                columnsRef: columnsRef,
              ),
              itemCount: dramas.length,
              itemBuilder: (context, index) {
                final entry = dramas[index];
                final currentCols = math.max(1, columnsRef.value);
                final relRow = math.max(
                  0,
                  (index ~/ currentCols) - columnsRef.topRow,
                );
                final wave = gridWaveBase + relRow + (index % currentCols);
                return changes.item(
                  StaggerWave(
                    key: ValueKey(entry.key),
                    wave: wave,
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) => wrapGridRow(
                        index,
                        columnsRef.value,
                        dramas.length,
                        event,
                      ),
                      child: _poster(
                        context,
                        entry,
                        view.selection,
                        focusNode: entry == first ? widget.entryFocus : null,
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
      final totalRows = (dramas.length + cols - 1) ~/ cols;
      final visibleRows = math.max(0, totalRows - topRow);
      waveBase += (topRow > 0 ? 0 : (label != null ? 1 : 0)) + visibleRows;
    }
    final scroll = StaggerScope(
      trigger: view.source,
      child: CustomScrollView(
        dragStartBehavior: AppScope.dragStartOf(context),
        physics: pullable ? const AlwaysScrollableScrollPhysics() : null,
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
                    key: ValueKey(view.follows.isEmpty),
                    title: view.follows.isEmpty ? tr('还没有追剧') : tr('没有匹配的追剧'),
                    message: view.follows.isEmpty
                        ? missingSourceHint(
                                widget.store.missingSourceRecords().follows,
                                tr('部追剧'),
                              ) ??
                              (widget.store.canBrowse
                                  ? null
                                  : tr('当前用户已关闭发现与搜索，可由管理员在剧集详情页「为其他用户追剧」添加。'))
                        : null,
                    icon: view.follows.isEmpty
                        ? Icons.bookmark_border_rounded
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
    return PullRefresh(
      enabled: pullable,
      edgeOffset: pullEdgeOffset,
      onRefresh: () => _refresh(view.source),
      child: scroll,
    );
  }

  Widget _poster(
    BuildContext context,
    FollowEntry entry,
    Set<String>? selection, {
    FocusNode? focusNode,
  }) {
    final drama = entry.displayDrama;
    final watch = widget.store.watched(drama.id);
    final total = drama.episodes;
    final String caption;
    String? longCaption;
    if (watch == null) {
      caption = total > 0 ? tr('未观看 · 共 {0} 集', [total]) : tr('未观看');
    } else if (total > 0 && watch.episode >= total && watch.finished) {
      caption = tr('已看完');
    } else {
      caption = tr('看到第 {0} 集', [watch.episode]);
      if (total > 0) {
        longCaption = tr('看到第 {0} 集 / 共 {1} 集', [watch.episode, total]);
      }
    }
    final cornerBadge = entry.isSeries
        ? (
            entry.watchingSeason != null
                ? tr('在看第{0}季', [entry.watchingSeason!])
                : tr('未观看'),
            tr('共{0}季', [entry.seasonCount]),
          )
        : null;
    return ProgressPoster(
      drama: drama,
      focusNode: focusNode,
      progress: watch != null && total > 0 ? watch.episode / total : 0,
      caption: caption,
      longCaption: longCaption,
      tag: SourceSite.byId(drama.source).name,
      badge: entry.updateBadge,
      cornerBadge: cornerBadge,
      selected: selection?.contains(entry.key),
      onTap: selection == null ? () => _open(entry) : () => _toggle(entry.key),
      onMore: selection == null
          ? () => setState(() => _selection = {entry.key})
          : null,
    );
  }
}
