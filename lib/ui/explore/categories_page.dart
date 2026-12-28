import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../core_bridge.dart';
import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../source_catalog.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/bar_button.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';

class CategoriesPage extends StatefulWidget {
  const CategoriesPage({super.key, required this.store});

  final LocalStore store;

  @override
  State<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends State<CategoriesPage> {
  static const _collapsedLimit = 16;

  final _scroll = ScrollController();
  late final _translationListenable = Listenable.merge([
    contentTranslation.active,
    contentTranslation.revision,
  ]);

  AppRepository? _repository;
  SourceCatalog? _catalog;
  CatalogCategory _parent = CatalogCategory.all;
  CatalogCategory _selected = CatalogCategory.all;
  final _childIds = <String, String>{};
  PageStorageBucket _offsets = PageStorageBucket();
  DramaFeed? _feed;
  final _feeds = <String, DramaFeed>{};
  bool _expanded = false;
  bool _childrenExpanded = false;
  bool _active = false;
  bool _loadingCategories = false;
  bool _disposed = false;
  ValueListenable<int>? _shellEntrance;
  int _lastShellEntrance = 0;
  int _entranceEpoch = 0;
  int _gridEpoch = 0;
  bool _replayingPage = false;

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
    }
    final entrance = TabEntrance.maybeOf(context);
    if (entrance != _shellEntrance) {
      _shellEntrance?.removeListener(_onShellEntrance);
      _shellEntrance = entrance;
      _lastShellEntrance = entrance?.value ?? 0;
      entrance?.addListener(_onShellEntrance);
    }
    _active = TickerMode.valuesOf(context).enabled;
    _syncSource();
  }

  void _onShellEntrance() {
    final next = _shellEntrance?.value ?? 0;
    if (next == _lastShellEntrance) return;
    _lastShellEntrance = next;
    if (!mounted) return;
    setState(() {
      _replayingPage = true;
      _entranceEpoch++;
      _gridEpoch++;
    });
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
    final previous = _catalog;
    _syncSource();
    if (_active || previous != _catalog) setState(() {});
  }

  void _syncSource() {
    final repository = _repository;
    if (repository == null) return;
    final id = widget.store.canBrowse ? widget.store.source : '';
    if (_catalog?.source.id == id && _catalog?.repository == repository) return;
    if (_catalog != null) {
      _dropFeeds();
      _catalog = null;
      _parent = _selected = CatalogCategory.all;
      _childIds.clear();
      _offsets = PageStorageBucket();
      _childrenExpanded = false;
      _expanded = false;
      _loadingCategories = false;
    }
    if (!_active || id.isEmpty) return;
    final catalog = _catalog = SourceCatalog(repository, SourceSite.byId(id));
    _select(CatalogCategory.all);
    unawaited(_loadCategories(catalog));
  }

  Future<void> _loadCategories(
    SourceCatalog catalog, {
    bool force = false,
  }) async {
    _loadingCategories = true;
    if (mounted) setState(() {});
    try {
      await catalog.loadCategories(force: force);
    } catch (_) {}
    if (_disposed || catalog != _catalog) return;
    _loadingCategories = false;
    final current = catalog.categories
        .where((item) => item.id == _parent.id)
        .firstOrNull;
    if (current != null &&
        (current.id == _selected.id || current.child(_selected.id) != null)) {
      setState(() => _parent = current);
    } else {
      _select(current ?? CatalogCategory.all);
    }
  }

  void _select(CatalogCategory parent) {
    final id = _childIds[parent.id];
    final category = id == null ? parent : parent.child(id) ?? parent;
    if (category.id == _selected.id && _feed != null) {
      if (_scroll.hasClients && _scroll.offset > 0) {
        unawaited(
          _scroll.position.moveTo(
            0,
            duration: Motion.of(context, Motion.long),
            curve: Motion.enter,
          ),
        );
      }
      return;
    }
    if (_parent.id != parent.id) _childrenExpanded = false;
    _parent = parent;
    _selected = category;
    _replayingPage = false;
    _gridEpoch++;
    final feed = _feed = _feeds[category.id] ?? _createFeed(category);
    if (feed.items.isEmpty && !feed.loading) {
      unawaited(feed.reload());
    }
    if (mounted) setState(() {});
  }

  DramaFeed _createFeed(CatalogCategory category) {
    final catalog = _catalog!;
    final lane = 'categories-${_feeds.length}';
    return _feeds[category.id] = DramaFeed(
      cached: () => catalog.cached(category),
      load: (page, force) async {
        final result = await catalog.fetch(
          category,
          page: page,
          lane: lane,
          force: force,
        );
        if (!_disposed && catalog == _catalog) {
          unawaited(
            widget.store.refreshDramas(result.items).catchError((Object _) {}),
          );
        }
        return result;
      },
    );
  }

  Future<void> _refresh() async {
    final catalog = _catalog;
    if (catalog == null) return;
    if (catalog.categories.length <= 1 && !_loadingCategories) {
      unawaited(_loadCategories(catalog, force: true));
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _feed?.reload(force: true);
  }

  void _metadataChanged() {
    final drama = _repository?.catalogUpdates.latest;
    if (drama == null || drama.source != _catalog?.source.id) return;
    _catalog?.remember([drama]);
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
    _feed = null;
  }

  String _label(CatalogCategory category) {
    final name = category.label;
    if (!contentTranslation.active.value) return name;
    final english = contentTranslation.lookup(name);
    return english == null ? name : '$name · $english';
  }

  @override
  Widget build(BuildContext context) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final inset = desktop ? DesktopPageHeader.inset : 16.0;
    final store = widget.store;
    final catalog = _catalog;
    final feed = _feed;
    final refreshAction = catalog == null
        ? null
        : desktop
        ? Tooltip(
            message: tr('刷新'),
            child: DesktopToolbarButton(
              onPressed: _refresh,
              horizontalPadding: 0,
              child: feed == null
                  ? SpinningIcon(
                      spinning: _loadingCategories,
                      icon: Icons.refresh_rounded,
                      size: 20,
                    )
                  : ListenableBuilder(
                      listenable: feed,
                      builder: (context, _) => SpinningIcon(
                        spinning: feed.loading || _loadingCategories,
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
              title: Text(tr('分类')),
              actions: [?refreshAction, const SizedBox(width: 8)],
            ),
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (desktop)
              DesktopPageHeader(title: tr('分类'), actions: [?refreshAction]),
            Expanded(
              child: catalog == null || feed == null
                  ? StatusView(
                      title: tr('暂无可用站源'),
                      message: store.profile.admin
                          ? tr('在模块管理中开启站源，即可浏览剧集。')
                          : null,
                      icon: Icons.public_off_rounded,
                    )
                  : ListenableBuilder(
                      listenable: feed,
                      builder: (context, _) => AutoLoadMore(
                        feed: feed,
                        child: PageStorage(
                          bucket: _offsets,
                          child: CustomScrollView(
                            key: PageStorageKey((
                              catalog.source.id,
                              _selected.id,
                            )),
                            controller: _scroll,
                            dragStartBehavior: AppScope.dragStartOf(context),
                            physics: const AlwaysScrollableScrollPhysics(),
                            slivers: [
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  inset,
                                  desktop
                                      ? DesktopPageHeader.contentGap(
                                          hasFilters: false,
                                        )
                                      : 8,
                                  inset,
                                  0,
                                ),
                                sliver: SliverToBoxAdapter(
                                  child: StaggeredEntrance(
                                    trigger: _entranceEpoch,
                                    offsetY: 14,
                                    child: AnimatedSize(
                                      duration: Motion.of(
                                        context,
                                        Motion.medium,
                                      ),
                                      curve: Motion.enter,
                                      alignment: Alignment.topLeft,
                                      child: ListenableBuilder(
                                        listenable: _translationListenable,
                                        builder: (context, _) =>
                                            _buildTags(catalog.categories),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              ..._buildContentSlivers(
                                feed,
                                inset,
                                catalog.source.id,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTags(List<CatalogCategory> categories) {
    final channels = <CatalogCategory>[];
    final topics = <CatalogCategory>[];
    for (final category in categories) {
      if (category.id.startsWith(SourceCatalog.topicPrefix)) {
        topics.add(category);
      } else {
        channels.add(category);
      }
    }

    Widget chip(CatalogCategory category, {bool child = false}) =>
        _CategoryChip(
          key: child
              ? ValueKey('subcategory-${category.id}')
              : ValueKey('category-${category.id}'),
          label: child && category.id == _parent.id
              ? tr('全部')
              : _label(category),
          selected: category.id == (child ? _selected.id : _parent.id),
          onTap: () {
            if (!child) return _select(category);
            if (category.id == _parent.id) {
              _childIds.remove(_parent.id);
            } else {
              _childIds[_parent.id] = category.id;
            }
            _select(_parent);
          },
        );

    Widget collapsibleWrap(List<CatalogCategory> items, {bool child = false}) {
      final selectedIndex = items.indexWhere(
        (c) => c.id == (child ? _selected.id : _parent.id),
      );
      final canCollapse = items.length > _collapsedLimit + 2;
      final expanded = (child ? _childrenExpanded : _expanded) || !canCollapse;
      final shown = expanded
          ? items
          : selectedIndex >= _collapsedLimit
          ? [...items.take(_collapsedLimit - 1), items[selectedIndex]]
          : items.take(_collapsedLimit).toList();
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final item in shown) chip(item, child: child),
          if (canCollapse)
            _ExpandChip(
              expanded: expanded,
              onTap: () => setState(() {
                if (child) {
                  _childrenExpanded = !_childrenExpanded;
                } else {
                  _expanded = !_expanded;
                }
              }),
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        if (topics.isEmpty)
          collapsibleWrap(channels)
        else ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final item in channels) chip(item)],
          ),
          collapsibleWrap(topics),
        ],
        if (_parent.children.isNotEmpty)
          collapsibleWrap([_parent, ..._parent.children], child: true),
      ],
    );
  }

  List<Widget> _buildContentSlivers(
    DramaFeed feed,
    double inset,
    String sourceId,
  ) {
    final items = feed.items;
    return [
      SliverRevealSwitcher(
        key: ValueKey('categories-stage-$sourceId'),
        status: items.isEmpty
            ? (feed.loading
                  ? DramaGridSkeleton(
                      key: const ValueKey('loading'),
                      padding: EdgeInsets.fromLTRB(inset, 18, inset, 0),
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
                      message: tr('换一个分类看看'),
                      icon: Icons.inbox_outlined,
                      action: tr('刷新'),
                      onAction: () => feed.reload(force: true),
                    ))
            : null,
        gridSliver: items.isEmpty
            ? null
            : SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 18, inset, 0),
                sliver: DramaSliverGrid(
                  items: items,
                  watchedOf: (drama) => widget.store.watched(drama.id) != null,
                  showScore: true,
                  exploreBlur: true,
                  stagger: true,
                  entranceEpoch: _gridEpoch,
                  waveOffset: _replayingPage ? 1 : 0,
                  onOpen: (drama) =>
                      openDramaDetail(context, widget.store, drama),
                  onMore: (drama) => quickFollow(context, widget.store, drama),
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
    ];
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return Semantics(
      selected: selected,
      button: true,
      inMutuallyExclusiveGroup: true,
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          shape: smoothShape(9),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: selected
              ? colors.accentOn(colors.surface)
              : colors.onSurface.withValues(alpha: dark ? .08 : .06),
          foregroundColor: selected ? colors.primary : colors.onSurfaceVariant,
          overlayColor: colors.onSurface,
          splashFactory: NoSplash.splashFactory,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _ExpandChip extends StatelessWidget {
  const _ExpandChip({required this.expanded, required this.onTap});

  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        shape: smoothShape(9),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: colors.onSurfaceVariant,
        overlayColor: colors.onSurface,
        splashFactory: NoSplash.splashFactory,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          Text(
            expanded ? tr('收起') : tr('展开'),
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
          ),
          Icon(
            expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            size: 16,
          ),
        ],
      ),
    );
  }
}
