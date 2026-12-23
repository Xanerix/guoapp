import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../drama_feed.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../shell/app_shell.dart';
import '../theme/motion.dart';
import '../detail/detail_page.dart';
import '../widgets/bar_button.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/page_header.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/source_bar.dart';
import '../widgets/status_view.dart';
import 'explore_hero.dart';
import 'resume_strip.dart';
import 'source_actions.dart';
import 'source_welcome.dart';

class ExplorePage extends StatefulWidget {
  const ExplorePage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ExplorePage> createState() => ExplorePageState();
}

class ExplorePageState extends State<ExplorePage> {
  ExploreFeed? _explore;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  final _tabsKey = GlobalKey();
  final _refreshKey = GlobalKey<PullRefreshState>();
  final _pages = <String, _CategoryPageState>{};
  late final _translationListenable = Listenable.merge([
    contentTranslation.active,
    contentTranslation.revision,
  ]);
  PageController? _pager;
  String? _pagerSource;
  bool _paged = false;
  bool _dragging = false;
  String _shown = '';
  String? _revealedSource;
  final _revealedTabs = <String>{};
  final _pendingTabReplays = <String>{};
  final _tabEpochs = <String, int>{};
  ValueListenable<int>? _shellEntrance;
  int _lastShellEntrance = 0;
  int _entranceEpoch = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _explore ??= ExploreFeed(AppScope.of(context).repository, widget.store);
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
    replayEntrance();
  }

  @override
  void dispose() {
    _shellEntrance?.removeListener(_onShellEntrance);
    _explore?.dispose();
    _pager?.dispose();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  ScrollController? get _activeScroll =>
      _paged ? _pages[_explore?.tab.id]?.scroll : _scroll;

  GlobalKey<PullRefreshState>? get _activeRefresh =>
      _paged ? _pages[_explore?.tab.id]?.refresh : _refreshKey;

  Future<void> refresh() async {
    final scroll = _activeScroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
    final explore = _explore;
    if (explore == null) return;
    if (mounted &&
        AppScope.formFactorOf(context) == FormFactor.window &&
        explore.tabs.isNotEmpty) {
      await explore.feedOf(explore.tabs.first).reload(force: true);
      return;
    }
    await explore.refresh();
  }

  void replayEntrance() {
    if (!mounted) return;
    setState(() => _entranceEpoch++);
  }

  void reselect() {
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients) return;
    if (scroll.offset <= 0) {
      final pull = _activeRefresh?.currentState;
      unawaited(pull != null ? pull.show() : refresh());
      return;
    }
    unawaited(
      scroll.position.moveTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  void _selectTab(String id) {
    if (id != _explore!.tab.id) {
      _pendingTabReplays.add(id);
      _tabEpochs[id] = (_tabEpochs[id] ?? 0) + 1;
      _explore!.select(id);
      return;
    }
    final scroll = _activeScroll;
    if (scroll == null || !scroll.hasClients || scroll.offset <= 0) return;
    unawaited(
      scroll.position.moveTo(
        0,
        duration: Motion.of(context, Motion.long),
        curve: Motion.enter,
      ),
    );
  }

  void _open(Drama drama, {bool autoplay = false}) =>
      openDramaDetail(context, widget.store, drama, autoplay: autoplay);

  String _tabName(CatalogCategory tab) =>
      tab.id == CatalogCategory.all.id || tab.id == recommendTab.id
      ? tr(tab.name)
      : tab.name;

  String? _tabTranslation(CatalogCategory tab) =>
      contentTranslation.active.value
      ? contentTranslation.lookup(_tabName(tab))
      : null;

  String _tabLabel(CatalogCategory tab) {
    final name = _tabName(tab);
    final english = _tabTranslation(tab);
    return english == null ? name : '$name · $english';
  }

  Future<void> _pickCategory(BuildContext anchor) async {
    final explore = _explore!;
    final value = await showChoicePanel<String>(
      context: anchor,
      title: tr('全部分类'),
      options: [
        for (final tab in explore.tabs)
          ChoiceOption(
            tab.id,
            _tabName(tab),
            translate: contentTranslation.active.value ? _tabName(tab) : null,
          ),
      ],
      selected: explore.tab.id,
      grid: ChoiceGrid.categories,
    );
    if (value != null) {
      if (value != explore.tab.id) {
        _pendingTabReplays.add(value);
        _tabEpochs[value] = (_tabEpochs[value] ?? 0) + 1;
      }
      explore.select(value);
    }
  }

  void _searchSubmitted(SourceSite source, String query) {
    if (query.trim().isEmpty) return;
    _search.clear();
    openSearch(context, widget.store, source, query: query);
  }

  void _resetScroll(ExploreFeed explore, {required bool deferred}) {
    final source = '${explore.source?.id}|';
    final shown = '$source${explore.tab.id}';
    if (shown == _shown) return;
    final switched = _shown.startsWith(source);
    _shown = shown;
    if (deferred && switched) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _toTop());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _explore!.structure,
    builder: (context, _) {
      final explore = _explore!;
      final source = explore.source;
      if (source?.id != _revealedSource) {
        _revealedSource = source?.id;
        _revealedTabs.clear();
        _pendingTabReplays.clear();
        _tabEpochs.clear();
      }
      final form = AppScope.formFactorOf(context);
      final television = form == FormFactor.television;
      final desktop = form == FormFactor.window;
      _paged = !television && !desktop;
      if (!_paged && !desktop) _resetScroll(explore, deferred: false);
      if (source == null) {
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (desktop)
                  DesktopPageHeader(title: tr('发现'), actions: const [])
                else if (!television)
                  PageHeader(title: tr('发现')),
                Expanded(
                  child: !television
                      ? SourceWelcome(store: widget.store)
                      : SourceSite.values.isEmpty
                      ? StatusView(
                          title: tr('还没有安装站源'),
                          message: widget.store.profile.admin
                              ? tr('站源以模块的形式提供，请在 我的 › 模块 安装。')
                              : tr('请联系管理员安装站源模块。'),
                          icon: Icons.extension_off_rounded,
                        )
                      : StatusView(
                          title: tr('暂无可用站源'),
                          message: tr('请在 我的 › 模块 中开启站源，或联系管理员开放权限。'),
                          icon: Icons.public_off_rounded,
                        ),
                ),
              ],
            ),
          ),
        );
      }
      if (desktop) return _buildDesktop(context, explore, source);
      final inset = switch (form) {
        FormFactor.phone => 16.0,
        FormFactor.pad || FormFactor.window => 32.0,
        FormFactor.television => televisionInset,
      };
      final tabs = ListenableBuilder(
        listenable: _translationListenable,
        builder: (context, _) => Padding(
          padding: EdgeInsets.only(
            left: television ? inset : 0,
            right: form == FormFactor.phone || desktop ? 0 : inset,
          ),
          child: CategoryTabs<String>(
            key: _tabsKey,
            startInset: television || desktop ? 0 : inset,
            options: [
              for (final tab in explore.tabs)
                ChoiceOption(tab.id, _tabLabel(tab)),
            ],
            selected: explore.tab.id,
            pager: _swipes(form) ? _pagerFor(explore) : null,
            onSelected: _selectTab,
            onShowAll: _pickCategory,
          ),
        ),
      );
      final sourceBar = ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) => SourceBar(
          source: source.name,
          categories: desktop ? tabs : null,
          searchController: _search,
          recentSearches: widget.store.recentSearches,
          onForgetSearch: (query) =>
              widget.store.forgetSearch(query).catchError((Object _) {}),
          onSwitchSource: (anchor) => pickSource(anchor, widget.store),
          onOpenSearch: () => openSearch(context, widget.store, source),
          onSearchSubmitted: (query) => _searchSubmitted(source, query),
          leading: [
            if (widget.store.blurCoversButton)
              if (CoverBlurScope.of(context) case final blur?)
                BarButton(
                  appearance: BarAppearance.plain,
                  icon: blur.mode != CoverBlur.off
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  tooltip: blur.mode != CoverBlur.off ? tr('显示封面') : tr('模糊封面'),
                  onPressed: blur.onToggle,
                ),
          ],
          actions: [
            if (desktop)
              BarButton(
                appearance: BarAppearance.plain,
                icon: Icons.refresh_rounded,
                tooltip: tr('刷新'),
                onPressed: explore.refresh,
              ),
          ],
        ),
      );
      if (form == FormFactor.phone) {
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(
                      top: CategoryTabs.phoneHeight,
                    ),
                    child: _pagerView(explore, inset, tabs),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: SlideOnScroll(
                      distance: -PageHeader.phoneHeight,
                      child: RepaintBoundary(
                        child: ColoredBox(
                          color: Theme.of(context).scaffoldBackgroundColor,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [sourceBar, tabs],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      return Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              if (!television) sourceBar,
              if (!television && !desktop) tabs,
              if (television)
                ListenableBuilder(
                  listenable: explore.feed!,
                  builder: (context, _) => explore.feed!.items.isEmpty
                      ? tabs
                      : const SizedBox.shrink(),
                ),
              Expanded(
                child: _paged
                    ? _pagerView(explore, inset, tabs)
                    : ListenableBuilder(
                        listenable: explore.feed!,
                        builder: (context, _) => _content(
                          explore,
                          explore.tab,
                          explore.feed!,
                          inset,
                          television,
                          tabs,
                          _scroll,
                          _refreshKey,
                        ),
                      ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _buildDesktop(
    BuildContext context,
    ExploreFeed explore,
    SourceSite source,
  ) {
    const inset = DesktopPageHeader.inset;
    final primaryTab = explore.tabs.first;
    final feed = explore.feedOf(primaryTab);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListenableBuilder(
          listenable: widget.store,
          builder: (context, _) {
            final blur = widget.store.blurCoversButton
                ? CoverBlurScope.of(context)
                : null;
            final resumeEntries = widget.store.exploreBanner
                ? widget.store.history
                      .where((entry) => entry.drama.source == source.id)
                      .take(8)
                      .toList()
                : const <WatchEntry>[];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DesktopPageHeader(
                  title: tr('发现'),
                  actions: [
                    if (blur != null)
                      Tooltip(
                        message: blur.mode != CoverBlur.off
                            ? tr('显示封面')
                            : tr('模糊封面'),
                        child: DesktopToolbarButton(
                          onPressed: blur.onToggle,
                          horizontalPadding: 0,
                          child: Icon(
                            blur.mode != CoverBlur.off
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 20,
                          ),
                        ),
                      ),
                    Tooltip(
                      message: tr('刷新'),
                      child: DesktopToolbarButton(
                        onPressed: refresh,
                        horizontalPadding: 0,
                        child: ListenableBuilder(
                          listenable: feed,
                          builder: (context, _) => SpinningIcon(
                            spinning: feed.loading,
                            icon: Icons.refresh_rounded,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: ListenableBuilder(
                    listenable: feed,
                    builder: (context, _) {
                      final items = feed.items;
                      final hasResume = resumeEntries.isNotEmpty;
                      final topGap = DesktopPageHeader.contentGap(
                        hasFilters: false,
                      );
                      final slivers = <Widget>[
                        SliverToBoxAdapter(
                          child: _HeroSlot(
                            key: ValueKey('desktop-resume-${source.id}'),
                            hasHero: hasResume,
                            child: FadeSwitcher(
                              alignment: Alignment.topCenter,
                              child: hasResume
                                  ? Column(
                                      key: const ValueKey('resume-section'),
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        DesktopResumeStrip(
                                          key: ValueKey(
                                            'resume-strip-${source.id}',
                                          ),
                                          entries: resumeEntries,
                                          entranceEpoch: _entranceEpoch,
                                          onPlay: (drama) =>
                                              _open(drama, autoplay: true),
                                          onDetail: _open,
                                          onMore: (drama) => quickFollow(
                                            context,
                                            widget.store,
                                            drama,
                                          ),
                                        ),
                                        StaggeredEntrance(
                                          trigger: _entranceEpoch,
                                          wave: 1,
                                          offsetY: 14,
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                              inset,
                                              22,
                                              inset,
                                              13,
                                            ),
                                            child: Semantics(
                                              header: true,
                                              child: Text(
                                                _tabName(primaryTab),
                                                style: const TextStyle(
                                                  fontSize: 18,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    )
                                  : const SizedBox(
                                      key: ValueKey('no-resume'),
                                      width: double.infinity,
                                    ),
                            ),
                          ),
                        ),
                        SliverRevealSwitcher(
                          key: ValueKey('desktop-stage-${source.id}'),
                          status: items.isEmpty
                              ? (feed.loading
                                    ? DramaGridSkeleton(
                                        key: const ValueKey('loading'),
                                        padding: EdgeInsets.fromLTRB(
                                          inset,
                                          hasResume ? 0 : topGap,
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
                                        onAction: () =>
                                            feed.reload(force: true),
                                      )
                                    : StatusView(
                                        key: const ValueKey('empty'),
                                        title: tr('这里还没有剧'),
                                        icon: Icons.inbox_outlined,
                                        action: tr('刷新'),
                                        onAction: () =>
                                            feed.reload(force: true),
                                      ))
                              : null,
                          gridSliver: items.isEmpty
                              ? null
                              : SliverPadding(
                                  padding: EdgeInsets.fromLTRB(
                                    inset,
                                    hasResume ? 0 : topGap,
                                    inset,
                                    0,
                                  ),
                                  sliver: DramaSliverGrid(
                                    items: items,
                                    watchedOf: (drama) =>
                                        widget.store.watched(drama.id) != null,
                                    showScore: primaryTab.id != recommendTab.id,
                                    exploreBlur: true,
                                    stagger: true,
                                    entranceEpoch: _entranceEpoch,
                                    waveOffset: hasResume && _entranceEpoch > 0
                                        ? 1
                                        : 0,
                                    onOpen: _open,
                                    onMore: (drama) => quickFollow(
                                      context,
                                      widget.store,
                                      drama,
                                    ),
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
                            sliver: SliverToBoxAdapter(
                              child: FeedFooter(feed: feed),
                            ),
                          ),
                      ];
                      return Stack(
                        children: [
                          AutoLoadMore(
                            feed: feed,
                            child: CustomScrollView(
                              key: ValueKey('desktop-explore-${source.id}'),
                              controller: _scroll,
                              dragStartBehavior: AppScope.dragStartOf(context),
                              physics: const AlwaysScrollableScrollPhysics(),
                              slivers: slivers,
                            ),
                          ),
                          if (items.isNotEmpty)
                            Positioned(
                              left: 0,
                              right: 0,
                              top: 0,
                              child: IgnorePointer(
                                child: ExcludeSemantics(
                                  excluding: !feed.loading,
                                  child: AnimatedOpacity(
                                    opacity: feed.loading ? 1 : 0,
                                    duration: Motion.of(context, Motion.medium),
                                    curve: Motion.standard,
                                    child: TickerMode(
                                      enabled: feed.loading,
                                      child: const LinearProgressIndicator(
                                        minHeight: 2,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  bool _swipes(FormFactor form) =>
      form == FormFactor.phone || form == FormFactor.pad;

  PageController _pagerFor(ExploreFeed explore) {
    final source = explore.source?.id;
    final pager = _pager;
    if (pager != null && source == _pagerSource) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _pagerSource = source;
    _dragging = false;
    final index = explore.tabs.indexWhere((tab) => tab.id == explore.tab.id);
    return _pager = PageController(initialPage: math.max(index, 0));
  }

  Widget _categoryPage(
    ExploreFeed explore,
    CatalogCategory tab,
    double inset,
    Widget tabs,
  ) {
    return _CategoryPage(
      key: ValueKey(tab.id),
      id: tab.id,
      pages: _pages,
      builder: (context, page) {
        final feed = explore.feedOf(tab);
        return ListenableBuilder(
          listenable: feed,
          builder: (context, _) => _content(
            explore,
            tab,
            feed,
            inset,
            false,
            tabs,
            page.scroll,
            page.refresh,
            page: page,
          ),
        );
      },
    );
  }

  Widget _pagerView(ExploreFeed explore, double inset, Widget tabs) {
    final pager = _pagerFor(explore);
    final pages = explore.tabs;
    final index = pages.indexWhere((tab) => tab.id == explore.tab.id);
    if (index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow(index));
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _pageScrolled,
      child: PageView.builder(
        key: ValueKey(explore.source?.id),
        controller: pager,
        dragStartBehavior: AppScope.dragStartOf(context),
        allowImplicitScrolling: true,
        itemCount: pages.length,
        itemBuilder: (context, index) {
          final tab = pages[index];
          return _categoryPage(explore, tab, inset, tabs);
        },
      ),
    );
  }

  bool _pageScrolled(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _dragging = true;
    } else if (notification is ScrollEndNotification && _dragging) {
      _dragging = false;
      final explore = _explore!;
      final page = _pager?.page?.round();
      final pages = explore.tabs;
      if (page != null && page >= 0 && page < pages.length) {
        explore.select(pages[page].id);
      }
    }
    return false;
  }

  void _follow(int index) {
    final pager = _pager;
    if (!mounted || pager == null || !pager.hasClients || _dragging) return;
    final page = pager.page;
    if (page == null || (page - index).abs() < .01) return;
    pager.jumpToPage(index);
  }

  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _content(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    double inset,
    bool television,
    Widget tabs,
    ScrollController scroll,
    GlobalKey<PullRefreshState> refreshKey, {
    _CategoryPageState? page,
  }) {
    final hero = _hero(explore, tab);
    final items = explore.itemsIn(tab);
    final phone = AppScope.formFactorOf(context) == FormFactor.phone;
    if (feed.items.isEmpty) {
      final status = _status(feed, inset);
      return _ExploreContent(
        status: phone
            ? Padding(
                key: status.key,
                padding: const EdgeInsets.only(top: PageHeader.phoneHeight),
                child: status,
              )
            : status,
      );
    }
    final activeTab = tab.id == explore.tab.id;
    final staggerInitial =
        page?.resolveStagger(_revealedTabs, _pendingTabReplays) ??
        (_pendingTabReplays.remove(tab.id) || _revealedTabs.add(tab.id));
    final epoch = (_tabEpochs[tab.id] ?? 0) + (activeTab ? _entranceEpoch : 0);
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    return _ExploreContent(
      grid: _grid(
        explore,
        tab,
        feed,
        hero,
        items,
        inset,
        television,
        tabs,
        phone,
        desktop,
        scroll,
        refreshKey,
        staggerInitial: staggerInitial,
        entranceEpoch: epoch,
      ),
    );
  }

  Widget _status(DramaFeed feed, double inset) {
    if (feed.loading) {
      final desktop = AppScope.formFactorOf(context) == FormFactor.window;
      return DramaGridSkeleton(
        key: const ValueKey('loading'),
        padding: EdgeInsets.fromLTRB(inset, desktop ? 20 : 16, inset, 0),
      );
    }
    if (feed.error.isNotEmpty) {
      return StatusView(
        key: const ValueKey('error'),
        title: tr('暂时无法加载'),
        message: feed.error,
        icon: Icons.cloud_off_rounded,
        action: tr('重试'),
        onAction: () => feed.reload(force: true),
      );
    }
    return StatusView(
      key: const ValueKey('empty'),
      title: tr('这里还没有剧'),
      message: tr('换一个分类看看'),
      icon: Icons.inbox_outlined,
      action: tr('刷新'),
      onAction: () => feed.reload(force: true),
    );
  }

  Widget _grid(
    ExploreFeed explore,
    CatalogCategory tab,
    DramaFeed feed,
    Widget? hero,
    List<Drama> items,
    double inset,
    bool television,
    Widget tabs,
    bool phone,
    bool desktop,
    ScrollController controller,
    GlobalKey<PullRefreshState> refreshKey, {
    required bool staggerInitial,
    required int entranceEpoch,
  }) {
    final heroSection = hero == null
        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
        : Padding(
            key: hero.key,
            padding: EdgeInsets.fromLTRB(
              inset,
              phone
                  ? 12
                  : television
                  ? 10
                  : 16,
              inset,
              0,
            ),
            child: hero,
          );
    final scroll = CustomScrollView(
      controller: controller,
      dragStartBehavior: AppScope.dragStartOf(context),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (phone)
          const SliverToBoxAdapter(
            child: SizedBox(height: PageHeader.phoneHeight),
          ),
        if (television)
          SliverPadding(
            padding: const EdgeInsets.only(top: 2),
            sliver: SliverToBoxAdapter(child: tabs),
          ),
        SliverToBoxAdapter(
          child: StaggeredEntrance(
            enabled: hero != null,
            animateInitial: staggerInitial,
            trigger: entranceEpoch,
            child: television
                ? heroSection
                : _HeroSlot(
                    key: ValueKey(tab.id),
                    hasHero: hero != null,
                    child: FadeSwitcher(
                      alignment: Alignment.topCenter,
                      child: heroSection,
                    ),
                  ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            inset,
            desktop
                ? 20
                : television
                ? 18
                : 16,
            inset,
            0,
          ),
          sliver: DramaSliverGrid(
            items: items,
            rankOf: (drama) => explore.rankIn(tab, drama),
            watchedOf: (drama) => widget.store.watched(drama.id) != null,
            autofocus:
                television && hero == null && ShellForeground.of(context),
            showScore: tab.id != recommendTab.id,
            exploreBlur: true,
            stagger: true,
            staggerInitial: staggerInitial,
            entranceEpoch: entranceEpoch,
            waveOffset: hero != null ? 1 : 0,
            onOpen: _open,
            onMore: (drama) => quickFollow(context, widget.store, drama),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            inset,
            8,
            inset,
            television ? 27 : 16 + MediaQuery.paddingOf(context).bottom,
          ),
          sliver: SliverToBoxAdapter(child: FeedFooter(feed: feed)),
        ),
      ],
    );
    return Stack(
      children: [
        AutoLoadMore(
          feed: feed,
          child: television
              ? scroll
              : PullRefresh(
                  key: refreshKey,
                  edgeOffset: phone ? PageHeader.phoneHeight : 0,
                  onRefresh: explore.refresh,
                  child: scroll,
                ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: phone ? PageHeader.phoneHeight : 0,
          child: SlideOnScroll(
            distance: -PageHeader.phoneHeight,
            child: IgnorePointer(
              child: ExcludeSemantics(
                excluding: !feed.loading,
                child: AnimatedOpacity(
                  opacity: feed.loading ? 1 : 0,
                  duration: Motion.of(context, Motion.medium),
                  curve: Motion.standard,
                  child: TickerMode(
                    enabled: feed.loading,
                    child: const LinearProgressIndicator(minHeight: 2),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget? _hero(ExploreFeed explore, CatalogCategory tab) {
    if (explore.resumeIn(tab) case final entry?) {
      final drama = entry.drama;
      final total = drama.episodes;
      final next = entry.finished && entry.episode < total
          ? entry.episode + 1
          : entry.episode;
      return ExploreHero(
        key: ValueKey(('resume', drama.id)),
        drama: drama,
        kicker: tr('继续观看'),
        meta: total > 0
            ? tr('看到第 {0} 集 · 共 {1} 集', [entry.episode, total])
            : tr('看到第 {0} 集', [entry.episode]),
        progress: total > 0 ? entry.episode / total : null,
        action: tr('继续第 {0} 集', [next]),
        onPlay: () => _open(drama, autoplay: true),
        onDetail: () => _open(drama),
      );
    }
    if (explore.featuredIn(tab) case final drama?) {
      return ExploreHero(
        key: ValueKey(('featured', drama.id)),
        drama: drama,
        kicker: tr('今日推荐'),
        meta: [
          if (drama.category.isNotEmpty) drama.category,
          if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
        ].join(' · '),
        action: tr('立即观看'),
        onPlay: () => _open(drama, autoplay: true),
        onDetail: () => _open(drama),
      );
    }
    return null;
  }
}

class _HeroSlot extends StatefulWidget {
  const _HeroSlot({super.key, required this.hasHero, required this.child});
  final bool hasHero;
  final Widget child;

  @override
  State<_HeroSlot> createState() => _HeroSlotState();
}

class _HeroSlotState extends State<_HeroSlot>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.hasHero ? 1 : 0,
  );
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Motion.enter,
    reverseCurve: Motion.exit,
  );

  @override
  void didUpdateWidget(covariant _HeroSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hasHero == widget.hasHero) return;
    final duration = Motion.of(context, Motion.long);
    if (duration == Duration.zero) {
      _controller.value = widget.hasHero ? 1 : 0;
      return;
    }
    _controller.duration = duration;
    if (widget.hasHero) {
      unawaited(_controller.forward());
    } else {
      unawaited(_controller.reverse());
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _curve,
    child: widget.child,
    builder: (context, child) {
      final factor = _curve.value.clamp(0.0, 1.0);
      return ClipRect(
        clipBehavior: factor >= 1 ? Clip.none : Clip.hardEdge,
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: factor >= 1 ? null : factor,
          child: child,
        ),
      );
    },
  );
}

class _ExploreContent extends StatefulWidget {
  const _ExploreContent({this.status, this.grid})
    : assert((status == null) != (grid == null));

  final Widget? status;
  final Widget? grid;

  @override
  State<_ExploreContent> createState() => _ExploreContentState();
}

class _ExploreContentState extends State<_ExploreContent>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _statusCurve;
  Animation<double>? _statusOpacity;
  Widget? _leavingStatus;

  @override
  void didUpdateWidget(covariant _ExploreContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.status != null) {
      _clearReveal();
      return;
    }
    if (oldWidget.status != null && widget.grid != null) {
      _startReveal(oldWidget.status!);
    }
  }

  void _startReveal(Widget leaving) {
    _clearReveal();
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero) return;
    _leavingStatus = leaving;
    final controller = _controller ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        _clearReveal();
        if (mounted) setState(() {});
      }));
    controller.duration = duration;
    final statusCurve = _statusCurve = CurvedAnimation(
      parent: controller,
      curve: Motion.exit,
    );
    _statusOpacity = Tween(begin: 1.0, end: 0.0).animate(statusCurve);
    unawaited(controller.forward(from: 0));
  }

  void _clearReveal() {
    _leavingStatus = null;
    _statusOpacity = null;
    _statusCurve?.dispose();
    _statusCurve = null;
    _controller?.stop();
  }

  @override
  void dispose() {
    _clearReveal();
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeStatus = widget.status ?? _leavingStatus;
    final revealing = _leavingStatus != null && widget.grid != null;
    final grid = widget.grid;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (activeStatus != null)
          KeyedSubtree(
            key: const ValueKey('status'),
            child: ExcludeFocus(
              excluding: revealing,
              child: IgnorePointer(
                ignoring: revealing,
                child: ExcludeSemantics(
                  excluding: revealing,
                  child: FadeTransition(
                    opacity: _statusOpacity ?? kAlwaysCompleteAnimation,
                    child: FadeSwitcher(child: activeStatus),
                  ),
                ),
              ),
            ),
          ),
        if (grid != null)
          KeyedSubtree(key: const ValueKey('grid'), child: grid),
      ],
    );
  }
}

class _CategoryPage extends StatefulWidget {
  const _CategoryPage({
    super.key,
    required this.id,
    required this.pages,
    required this.builder,
  });
  final String id;
  final Map<String, _CategoryPageState> pages;
  final Widget Function(BuildContext context, _CategoryPageState page) builder;

  @override
  State<_CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<_CategoryPage> {
  final scroll = ScrollController();
  final refresh = GlobalKey<PullRefreshState>();
  bool? _staggerInitial;

  bool resolveStagger(Set<String> revealed, Set<String> pending) =>
      _staggerInitial ??=
          (pending.remove(widget.id) || revealed.add(widget.id));

  @override
  void initState() {
    super.initState();
    widget.pages[widget.id] = this;
  }

  @override
  void dispose() {
    if (identical(widget.pages[widget.id], this)) {
      widget.pages.remove(widget.id);
    }
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, this);
}
