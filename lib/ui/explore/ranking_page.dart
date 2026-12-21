import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../widgets/bar_button.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';

class RankingsPage extends StatefulWidget {
  const RankingsPage({
    super.key,
    required this.store,
    this.initialBoards = const [],
  });

  final LocalStore store;
  final List<RankingBoard> initialBoards;

  @override
  State<RankingsPage> createState() => _RankingsPageState();
}

class _RankingsPageState extends State<RankingsPage> {
  final _scroll = ScrollController();
  late final _translationListenable = Listenable.merge([
    contentTranslation.active,
    contentTranslation.revision,
  ]);

  AppRepository? _repository;
  String _sourceId = '';
  List<RankingBoard> _boards = const [];
  RankingBoard? _selected;
  DramaFeed? _feed;
  final _feeds = <String, DramaFeed>{};
  final _ranks = <String, Map<String, int>>{};
  bool _loadingBoards = false;
  int _boardsRequest = 0;
  bool _disposed = false;
  ValueListenable<int>? _shellEntrance;
  int _lastShellEntrance = 0;
  int _entranceEpoch = 0;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_storeChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.of(context).repository;
    if (_repository != repository) {
      _repository?.catalogUpdates.removeListener(_metadataChanged);
      _repository = repository;
      repository.catalogUpdates.addListener(_metadataChanged);
      _syncSource(useInitial: true);
    }
    final entrance = TabEntrance.maybeOf(context);
    if (entrance != _shellEntrance) {
      _shellEntrance?.removeListener(_onShellEntrance);
      _shellEntrance = entrance;
      _lastShellEntrance = entrance?.value ?? 0;
      entrance?.addListener(_onShellEntrance);
    }
  }

  void _onShellEntrance() {
    final next = _shellEntrance?.value ?? 0;
    if (next == _lastShellEntrance) return;
    _lastShellEntrance = next;
    if (mounted) setState(() => _entranceEpoch++);
  }

  @override
  void dispose() {
    _disposed = true;
    _shellEntrance?.removeListener(_onShellEntrance);
    widget.store.removeListener(_storeChanged);
    _repository?.catalogUpdates.removeListener(_metadataChanged);
    _dropFeeds();
    _scroll.dispose();
    super.dispose();
  }

  void _storeChanged() {
    final before = _sourceId;
    _syncSource();
    if (mounted && before == _sourceId) {
      setState(() {});
    }
  }

  void _syncSource({bool useInitial = false}) {
    final repository = _repository;
    if (repository == null) return;
    final id = widget.store.canBrowse ? widget.store.source : '';
    if (id == _sourceId && (!useInitial || _boards.isNotEmpty)) return;
    _sourceId = id;
    _dropFeeds();
    _selected = null;
    if (id.isEmpty) {
      _boards = const [];
      _loadingBoards = false;
      if (mounted) setState(() {});
      return;
    }
    final initial = useInitial
        ? [
            for (final board in widget.initialBoards)
              if (board.source == id) board,
          ]
        : const <RankingBoard>[];
    if (initial.isNotEmpty) {
      _boards = initial;
      _loadingBoards = false;
      _select(initial.first);
    } else {
      _boards = const [];
      _loadingBoards = true;
      if (mounted) setState(() {});
    }
    unawaited(_loadBoards(id));
  }

  Future<void> _loadBoards(String sourceId) async {
    final repository = _repository;
    if (repository == null) return;
    final request = ++_boardsRequest;
    try {
      final all = await repository.rankingBoards();
      if (_disposed || request != _boardsRequest || sourceId != _sourceId) {
        return;
      }
      final boards = [
        for (final board in all)
          if (board.source == sourceId) board,
      ];
      _boards = boards;
      _loadingBoards = false;
      if (boards.isEmpty) {
        _dropFeeds();
        _selected = null;
        if (mounted) setState(() {});
        return;
      }
      final current = _selected;
      final kept = current == null
          ? null
          : boards.where((b) => b.id == current.id).firstOrNull;
      if (kept == null) {
        _select(boards.first);
      } else {
        _selected = kept;
        if (mounted) setState(() {});
      }
    } catch (_) {
      if (_disposed || request != _boardsRequest || sourceId != _sourceId) {
        return;
      }
      _loadingBoards = false;
      if (mounted) setState(() {});
    }
  }

  void _selectById(String id) {
    final board = _boards.where((b) => b.id == id).firstOrNull;
    if (board != null) _select(board);
  }

  void _select(RankingBoard board) {
    if (_selected?.id == board.id && _feed != null) return;
    _selected = board;
    _entranceEpoch++;
    final feed = _feed = _feeds[board.id] ?? _createFeed(board);
    if (feed.items.isEmpty && !feed.loading) {
      unawaited(feed.reload());
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (mounted) setState(() {});
  }

  DramaFeed _createFeed(RankingBoard board) {
    final repository = _repository!;
    final ranks = _ranks[board.id] = <String, int>{};
    final feed = _feeds[board.id] = DramaFeed(
      load: (page, force) async {
        final result = await repository.rankings(
          board,
          page: page,
          force: force,
        );
        if (page == 1) ranks.clear();
        for (final item in result.items) {
          ranks[item.drama.id] = item.rank;
        }
        final dramas = [for (final item in result.items) item.drama];
        unawaited(widget.store.refreshDramas(dramas).catchError((Object _) {}));
        return CatalogPage(
          dramas,
          hasMore: result.hasMore,
          warning: result.warning,
          page: result.page,
        );
      },
    );
    unawaited(feed.reload());
    return feed;
  }

  Future<void> _refresh() async {
    if (_boards.isEmpty) {
      if (_sourceId.isNotEmpty) await _loadBoards(_sourceId);
      return;
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _feed?.reload(force: true);
  }

  void _metadataChanged() {
    final drama = _repository?.catalogUpdates.latest;
    if (drama == null || drama.source != _sourceId) return;
    for (final feed in _feeds.values) {
      feed.update(drama);
    }
    unawaited(widget.store.refreshDrama(drama).catchError((Object _) {}));
  }

  void _dropFeeds() {
    for (final feed in _feeds.values) {
      feed.dispose();
    }
    _feeds.clear();
    _ranks.clear();
    _feed = null;
  }

  String _boardLabel(RankingBoard board) {
    if (!contentTranslation.active.value) return board.name;
    final english = contentTranslation.lookup(board.name);
    return english == null ? board.name : '${board.name} · $english';
  }

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final inset = desktop ? DesktopPageHeader.inset : 16.0;
    final selected = _selected;
    final feed = _feed;
    final hasFilters = _boards.length > 1 && selected != null;

    final refreshAction = selected == null
        ? null
        : desktop
        ? Tooltip(
            message: tr('刷新'),
            child: DesktopToolbarButton(
              onPressed: _refresh,
              horizontalPadding: 0,
              child: feed == null
                  ? SpinningIcon(
                      spinning: _loadingBoards,
                      icon: Icons.refresh_rounded,
                      size: 20,
                    )
                  : ListenableBuilder(
                      listenable: feed,
                      builder: (context, _) => SpinningIcon(
                        spinning: _loadingBoards || feed.loading,
                        icon: Icons.refresh_rounded,
                        size: 20,
                      ),
                    ),
            ),
          )
        : BarButton(
            icon: Icons.refresh_rounded,
            tooltip: tr('刷新'),
            onPressed: _refresh,
          );

    return Scaffold(
      appBar: desktop
          ? null
          : AppBar(
              title: Text(tr('排行榜')),
              actions: [?refreshAction, const SizedBox(width: 8)],
            ),
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (desktop)
              DesktopPageHeader(title: tr('排行榜'), actions: [?refreshAction]),
            if (hasFilters)
              ListenableBuilder(
                listenable: _translationListenable,
                builder: (context, _) => Align(
                  alignment: Alignment.centerLeft,
                  child: DesktopSegmentedControl(
                    options: {
                      for (final board in _boards) board.id: _boardLabel(board),
                    },
                    selected: selected.id,
                    onSelected: _selectById,
                    keyPrefix: 'ranking-board',
                    inset: inset,
                  ),
                ),
              ),
            Expanded(
              child: _buildBody(
                inset: inset,
                desktop: desktop,
                hasFilters: hasFilters,
                selected: selected,
                feed: feed,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody({
    required double inset,
    required bool desktop,
    required bool hasFilters,
    required RankingBoard? selected,
    required DramaFeed? feed,
  }) {
    final topPadding = desktop
        ? DesktopPageHeader.contentGap(hasFilters: hasFilters)
        : hasFilters
        ? 14.0
        : 10.0;

    if (selected == null || feed == null) {
      if (_loadingBoards) {
        return DramaGridSkeleton(
          padding: EdgeInsets.fromLTRB(inset, topPadding, inset, 0),
        );
      }
      return StatusView(
        title: tr('这里还没有剧'),
        icon: Icons.leaderboard_outlined,
        action: tr('刷新'),
        onAction: _refresh,
      );
    }

    final ranks = _ranks[selected.id];
    return ListenableBuilder(
      listenable: feed,
      builder: (context, _) {
        final items = feed.items;
        return AutoLoadMore(
          feed: feed,
          child: CustomScrollView(
            controller: _scroll,
            dragStartBehavior: AppScope.dragStartOf(context),
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverRevealSwitcher(
                key: ValueKey('ranking-stage-$_sourceId'),
                status: items.isEmpty
                    ? (feed.loading
                          ? DramaGridSkeleton(
                              key: const ValueKey('loading'),
                              padding: EdgeInsets.fromLTRB(
                                inset,
                                topPadding,
                                inset,
                                0,
                              ),
                            )
                          : feed.error.isNotEmpty
                          ? StatusView(
                              key: const ValueKey('error'),
                              title: tr('暂时无法加载'),
                              message: feed.error,
                              icon: Icons.cloud_off_rounded,
                              action: tr('重试'),
                              onAction: () => feed.reload(force: true),
                            )
                          : StatusView(
                              key: const ValueKey('empty'),
                              title: tr('这里还没有剧'),
                              icon: Icons.leaderboard_outlined,
                              action: tr('刷新'),
                              onAction: () => feed.reload(force: true),
                            ))
                    : null,
                gridSliver: items.isEmpty
                    ? null
                    : SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          inset,
                          topPadding,
                          inset,
                          0,
                        ),
                        sliver: DramaSliverGrid(
                          items: items,
                          rankOf: (drama) => ranks?[drama.id],
                          watchedOf: (drama) =>
                              widget.store.watched(drama.id) != null,
                          showScore: true,
                          exploreBlur: true,
                          stagger: true,
                          entranceEpoch: _entranceEpoch,
                          onOpen: (drama) =>
                              openDramaDetail(context, widget.store, drama),
                          onMore: (drama) =>
                              quickFollow(context, widget.store, drama),
                        ),
                      ),
              ),
              if (items.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    8,
                    inset,
                    16 + MediaQuery.paddingOf(context).bottom,
                  ),
                  sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
                ),
            ],
          ),
        );
      },
    );
  }
}
