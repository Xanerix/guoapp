import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../page_animation.dart';
import '../theme/app_theme.dart';
import 'page_transition.dart';
import '../../app_language.dart';
import '../../dock_preferences.dart';
import '../settings/settings_page.dart';
import '../../download_converter.dart';
import '../../merge_queue.dart';
import '../../download_overview.dart';
import '../../follow_updater.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../ranking_models.dart';
import '../app_scope.dart';
import '../downloads/downloads_page.dart';
import '../modules/modules_page.dart';
import '../search/search_page.dart';
import '../explore/categories_page.dart';
import '../explore/explore_page.dart';
import '../explore/ranking_page.dart';
import '../explore/source_actions.dart';
import '../explore/source_switch_page.dart';
import '../follow/follow_page.dart';
import '../history/history_page.dart';
import '../mine/mine_page.dart';
import '../player/docked_playback_bar.dart';
import '../update_prompt.dart';
import '../widgets/page_header.dart';
import '../modules/module_install.dart';
import 'navigation_dock.dart';
import '../theme/motion.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/notice_bar.dart';
import '../widgets/source_bar.dart';

enum AppTab {
  explore('发现', Icons.explore_outlined, Icons.explore),
  follow('追剧', Icons.bookmark_border_rounded, Icons.bookmark_rounded),
  history('历史', Icons.history_rounded, Icons.history_rounded),
  mine('我的', Icons.person_outline_rounded, Icons.person_rounded);

  const AppTab(this._label, this.icon, this.selectedIcon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;
  final IconData selectedIcon;
}

Future<T?> openPage<T>(BuildContext context, WidgetBuilder builder) =>
    Navigator.of(
      context,
      rootNavigator: switch (AppScope.formFactorOf(context)) {
        FormFactor.phone || FormFactor.television => true,
        FormFactor.pad || FormFactor.window => false,
      },
    ).push(MaterialPageRoute<T>(builder: builder));

class ShellForeground extends InheritedWidget {
  const ShellForeground({
    super.key,
    required this.foreground,
    required super.child,
  });
  final bool foreground;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellForeground>()
          ?.foreground ??
      true;

  @override
  bool updateShouldNotify(ShellForeground oldWidget) =>
      foreground != oldWidget.foreground;
}

class ShellBars extends InheritedWidget {
  const ShellBars({super.key, required this.hidden, required super.child});

  final Animation<double> hidden;

  @override
  bool updateShouldNotify(ShellBars oldWidget) => hidden != oldWidget.hidden;
}

class SlideOnScroll extends StatelessWidget {
  const SlideOnScroll({super.key, required this.distance, required this.child});

  final double distance;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hidden = context
        .dependOnInheritedWidgetOfExactType<ShellBars>()
        ?.hidden;
    if (hidden == null) return child;
    return AnimatedBuilder(
      animation: hidden,
      child: child,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, distance * hidden.value),
        child: child,
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.store});
  final LocalStore store;

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _navigators = [
    for (final _ in AppTab.values) GlobalKey<NavigatorState>(),
  ];
  final _tabFocus = [for (final _ in AppTab.values) FocusNode()];
  final _tabScrolls = [for (final _ in AppTab.values) ScrollController()];
  final _followEntry = FocusNode();
  final _mineEntry = FocusNode();
  final _header = FocusNode();
  final _televisionTabs = GlobalKey();
  final _pagesKey = GlobalKey();
  final _explore = GlobalKey<ExplorePageState>();
  late final _bars = AnimationController(vsync: this);
  late var _tab = widget.store.canBrowse ? AppTab.explore : AppTab.follow;
  late final _visitedTabs = <AppTab>{_tab};
  var _headerFocused = false;
  FocusNode? _lastFocus;
  Timer? _exitWindow;
  Timer? _startupTimer;
  DownloadOverview? _downloads;
  DownloadConverter? _converter;
  MergeQueue? _merges;
  FollowUpdater? _followUpdater;

  NavigatorState? get _navigator => _navigators[_tab.index].currentState;

  List<RankingBoard> _allRankingBoards = const [];
  Object? _rankingSignature;
  int _rankingRequest = 0;

  bool get canPopCurrentTab => _navigator?.canPop() ?? false;

  Future<bool> popCurrentTab() async {
    final navigator = _navigator;
    if (navigator == null || !navigator.canPop()) return false;
    return navigator.maybePop();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_followFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        await offerRestoredModules(context, widget.store);
      } catch (_) {}
      if (!mounted) return;
      _startupTimer = Timer(const Duration(seconds: 2), () {
        if (!mounted) return;
        unawaited(runStartupChecks(context, widget.store));
      });
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_downloads == null) {
      final overview = DownloadOverview(
        AppScope.of(context).repository,
        widget.store,
      );
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
        overview.setForeground(false);
      }
      _downloads = overview;
    }
    _converter ??= DownloadConverter(
      AppScope.of(context).repository,
      _downloads!,
    );
    _merges ??= MergeQueue(AppScope.of(context).repository)
      ..onFinished = _mergeFinished;
    _followUpdater ??= FollowUpdater(
      AppScope.of(context).repository,
      widget.store,
    )..start();
    _syncRankingBoards();
  }

  void _syncRankingBoards() {
    final signature = (
      widget.store.canBrowse,
      widget.store.profile.id,
      SourceSite.values,
    );
    if (signature == _rankingSignature) return;
    _rankingSignature = signature;
    final request = ++_rankingRequest;
    if (!widget.store.canBrowse) {
      _allRankingBoards = const [];
      return;
    }
    final repository = AppScope.of(context).repository;
    unawaited(
      repository.rankingBoards().then((boards) {
        if (!mounted || request != _rankingRequest) return;
        if (_sameRankingBoards(_allRankingBoards, boards)) return;
        setState(() => _allRankingBoards = boards);
      }, onError: (_) {}),
    );
  }

  bool _sameRankingBoards(List<RankingBoard> a, List<RankingBoard> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].source != b[i].source ||
          a[i].name != b[i].name) {
        return false;
      }
    }
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _downloads?.setForeground(true);
        _followUpdater?.trigger(delay: const Duration(seconds: 3));
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _downloads?.setForeground(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeListener(_followFocus);
    for (final node in _tabFocus) {
      node.dispose();
    }
    for (final scroll in _tabScrolls) {
      scroll.dispose();
    }
    _followEntry.dispose();
    _mineEntry.dispose();
    _header.dispose();
    _bars.dispose();
    _exitWindow?.cancel();
    _startupTimer?.cancel();
    _converter?.dispose();
    _merges?.dispose();
    _downloads?.dispose();
    _followUpdater?.dispose();
    super.dispose();
  }

  List<AppTab> get _tabs => [
    for (final tab in AppTab.values)
      if (switch (tab) {
        AppTab.explore => widget.store.canBrowse,
        AppTab.history =>
          widget.store.historyTab && !AppScope.of(context).television,
        AppTab.mine => AppScope.formFactorOf(context) != FormFactor.window,
        AppTab.follow => true,
      })
        tab,
  ];

  void _select(AppTab tab) {
    _settleBars(0);
    _visitedTabs.add(tab);
    setState(() => _tab = tab);
    if (tab == AppTab.follow) _followUpdater?.trigger();
  }

  bool _scrolled(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) {
      if (notification is ScrollStartNotification && metrics is PageMetrics) {
        _settleBars(0);
      }
      return false;
    }
    if (notification is ScrollStartNotification) {
      _bars.stop();
    } else if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0;
      final before = metrics.extentBefore;
      final next = (_bars.value + delta / PageHeader.phoneHeight).clamp(
        0.0,
        (before / PageHeader.phoneHeight).clamp(0.0, 1.0),
      );
      if (next != _bars.value) _bars.value = next;
    } else if (notification is ScrollEndNotification) {
      final hide =
          _bars.value >= .5 && metrics.extentBefore >= PageHeader.phoneHeight;
      _settleBars(hide ? 1 : 0);
    }
    return false;
  }

  void _settleBars(double target) {
    if (_bars.value == target) {
      _bars.stop();
      return;
    }
    _bars.animateTo(
      target,
      duration: PageAnimationScope.of(context) == PageAnimation.none
          ? Duration.zero
          : Motion.of(context, Motion.short),
      curve: Curves.easeOutCubic,
    );
  }

  void _tap(AppTab tab) {
    if (tab != _tab) return _select(tab);
    final navigator = _navigator;
    if (navigator != null && navigator.canPop()) {
      return navigator.popUntil((route) => route.isFirst);
    }
    if (tab == AppTab.explore) return _explore.currentState?.reselect();
    for (final position in _tabScrolls[tab.index].positions) {
      if (position.pixels <= position.minScrollExtent) continue;
      unawaited(
        position.animateTo(
          position.minScrollExtent,
          duration: Motion.of(context, Motion.long),
          curve: Motion.enter,
        ),
      );
    }
  }

  void _mergeFinished(MergeTask task) {
    if (task.state == MergeState.cancelled) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          task.state == MergeState.done
              ? '「${task.fileName}」${task.message}'
              : tr('「{0}」合并失败：{1}', [task.fileName, task.message]),
        ),
      ),
    );
  }

  void _followFocus() {
    final previous = _lastFocus;
    final focused = _lastFocus = FocusManager.instance.primaryFocus;
    final index = _tabFocus.indexWhere((node) => node == focused);
    if (index < 0) return;
    if (previous?.ancestors.contains(_header) ?? false) {
      _select(AppTab.values[index]);
    } else if (index != _tab.index) {
      _tabFocus[_tab.index].requestFocus();
    }
  }

  Future<void> _back() async {
    final navigator = _navigator;
    if (navigator != null && await navigator.maybePop()) return;
    if (!mounted) return;
    final television = AppScope.of(context).television;
    final home = _tabs.first;
    if (_tab == home && (!television || _headerFocused)) {
      _armExit();
      return;
    }
    if (_tab == AppTab.explore) _explore.currentState?.refresh();
    _select(home);
    if (television) _tabFocus[home.index].requestFocus();
  }

  void _armExit() {
    const window = Duration(seconds: 2);
    setState(() {
      _exitWindow = Timer(window, () {
        if (mounted) setState(() => _exitWindow = null);
      });
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(noticeBar(tr('再按一次返回退出应用'), duration: window));
  }

  Widget _root(AppTab tab) => switch (tab) {
    AppTab.explore => ExplorePage(key: _explore, store: widget.store),
    AppTab.follow => FollowPage(
      store: widget.store,
      updater: _followUpdater,
      entryFocus: _followEntry,
      onExitUp: _tabFocus[AppTab.follow.index].requestFocus,
    ),
    AppTab.history => HistoryPage(store: widget.store, root: true),
    AppTab.mine => MinePage(
      store: widget.store,
      downloads: _downloads!,
      converter: _converter!,
      merges: _merges!,
      entryFocus: _mineEntry,
      onExitUp: _tabFocus[AppTab.mine.index].requestFocus,
    ),
  };

  @override
  Widget build(BuildContext context) {
    _syncRankingBoards();
    final television = AppScope.of(context).television;
    final form = AppScope.formFactorOf(context);
    final tabs = _tabs;
    final home = tabs.first;
    if (!tabs.contains(_tab)) _tab = home;
    _visitedTabs.add(_tab);
    final stack = NotificationListener<NavigationNotification>(
      onNotification: (_) {
        setState(() {});
        return false;
      },
      child: AnimatedPageStack(
        key: _pagesKey,
        fullWidthSlide: AppScope.formFactorOf(context) == FormFactor.window,
        animation: television
            ? PageAnimation.none
            : PageAnimationScope.of(context),
        fadeLeadingEdge: switch (AppScope.formFactorOf(context)) {
          FormFactor.window || FormFactor.pad => true,
          _ => false,
        },
        index: _tab.index,
        children: [
          for (final tab in AppTab.values)
            if ((tab == AppTab.explore && !widget.store.canBrowse) ||
                !_visitedTabs.contains(tab))
              const SizedBox.shrink()
            else
              _FreezeOffstage(
                frozen: tab != _tab,
                child: Navigator(
                  key: _navigators[tab.index],
                  routeTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
                  routeDirectionalTraversalEdgeBehavior:
                      TraversalEdgeBehavior.parentScope,
                  onGenerateInitialRoutes: (_, _) => [
                    MaterialPageRoute<void>(
                      builder: (_) => PrimaryScrollController(
                        controller: _tabScrolls[tab.index],
                        child: _root(tab),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
    final foreground = ModalRoute.isCurrentOf(context) ?? true;
    final pages = ShellForeground(foreground: foreground, child: stack);
    final covered = canPopCurrentTab;
    return PopScope(
      canPop:
          _exitWindow != null &&
          _tab == home &&
          !covered &&
          (!television || _headerFocused),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: switch (form) {
        FormFactor.phone => () {
          final dockPrefs = widget.store.dockPreferences;
          return ShellBars(
            hidden: _bars,
            child: Scaffold(
              extendBody: true,
              body: NotificationListener<ScrollNotification>(
                onNotification: foreground && !covered ? _scrolled : null,
                child: pages,
              ),
              bottomNavigationBar: _PhoneBottomBar(
                foreground: foreground,
                covered: covered,
                store: widget.store,
                preferences: dockPrefs,
                dockBuilder: (bottomInset) => NavigationDock(
                  translation: dockPrefs.autoHide ? _bars : null,
                  preferences: dockPrefs,
                  bottomInset: bottomInset,
                  selectedIndex: tabs.indexOf(_tab),
                  onSelected: (index) => _tap(tabs[index]),
                  destinations: [
                    for (final tab in tabs)
                      NavigationDestination(
                        key: ValueKey('nav-${tab.name}'),
                        icon: _badged(tab, Icon(tab.icon)),
                        selectedIcon: _badged(tab, Icon(tab.selectedIcon)),
                        label: tab.label,
                      ),
                  ],
                ),
              ),
            ),
          );
        }(),
        FormFactor.pad || FormFactor.window => _wide(pages),
        FormFactor.television => Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                if (!covered)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      televisionInset,
                      27,
                      televisionInset,
                      8,
                    ),
                    child: Focus(
                      focusNode: _header,
                      canRequestFocus: false,
                      skipTraversal: true,
                      onFocusChange: (focused) =>
                          setState(() => _headerFocused = focused),
                      onKeyEvent: (_, event) {
                        final entry = switch (_tab) {
                          AppTab.follow => _followEntry,
                          AppTab.mine => _mineEntry,
                          AppTab.explore || AppTab.history => null,
                        };
                        if (event is KeyUpEvent ||
                            event.logicalKey != LogicalKeyboardKey.arrowDown ||
                            entry?.context == null) {
                          return KeyEventResult.ignored;
                        }
                        revealFocus(entry!);
                        return KeyEventResult.handled;
                      },
                      child: _televisionHeader(),
                    ),
                  ),
                Expanded(child: pages),
              ],
            ),
          ),
        ),
      },
    );
  }

  Widget _badged(AppTab tab, Widget icon) => tab == AppTab.mine
      ? _DownloadBadge(downloads: _downloads!, child: icon)
      : icon;

  Widget _televisionHeader() {
    final visibleTabs = _tabs;
    final tabs = Row(
      key: _televisionTabs,
      spacing: 6,
      children: [
        for (final tab in visibleTabs)
          _TelevisionTab(
            tab: tab,
            selected: tab == _tab,
            autofocus: tab == visibleTabs.first,
            focusNode: _tabFocus[tab.index],
            onTap: () => _select(tab),
          ),
      ],
    );
    final store = widget.store;
    if (!store.canBrowse || store.source.isEmpty) {
      return SizedBox(height: 48, child: tabs);
    }
    final source = SourceSite.byId(store.source);
    return SourceBar(
      source: source.name,
      televisionLeading: tabs,
      onSwitchSource: (anchor) => pickSource(anchor, store),
      onOpenSearch: () => openSearch(context, store, source),
      onSearchSubmitted: (query) =>
          openSearch(context, store, source, query: query),
    );
  }

  final _railRoutes = <AppTab, List<MaterialPageRoute<void>>>{};

  Future<void> _openRailPage(String name, WidgetBuilder builder) async {
    final navigator = _navigator;
    if (navigator == null) return;
    final routes = _railRoutes.putIfAbsent(_tab, () => []);
    final existing = routes
        .where((route) => route.settings.name == name && route.isActive)
        .firstOrNull;
    if (existing != null) {
      navigator.popUntil((route) => route == existing);
      return;
    }
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(name: name),
      builder: builder,
    );
    setState(() => routes.add(route));
    await navigator.push(route);
    if (mounted) setState(() => routes.remove(route));
  }

  void _showSourceHome() {
    if (!mounted || !widget.store.canBrowse) return;
    if (_railRoutes[_tab]?.lastOrNull?.settings.name != 'sources') return;
    _navigator?.popUntil((route) => route.isFirst);
    if (_tab != AppTab.explore) {
      _navigators[AppTab.explore.index].currentState?.popUntil(
        (route) => route.isFirst,
      );
      _select(AppTab.explore);
    }
  }

  List<_RailDestination> _destinations(bool window) {
    final store = widget.store;
    final source = store.source;
    final active = window ? _railRoutes[_tab]?.lastOrNull?.settings.name : null;
    final currentBoards = source.isEmpty
        ? const <RankingBoard>[]
        : [
            for (final board in _allRankingBoards)
              if (board.source == source) board,
          ];
    _RailDestination tab(AppTab tab) => _RailDestination(
      tab.name,
      tab.label,
      tab.icon,
      () {
        if (window && tab != _tab && (_railRoutes[tab]?.isNotEmpty ?? false)) {
          _navigators[tab.index].currentState?.popUntil(
            (route) => route.isFirst,
          );
        }
        _tap(tab);
      },
      selected: active == null && _tab == tab,
      selectedIcon: tab.selectedIcon,
      badge: !window && tab == AppTab.mine ? _downloads : null,
    );
    if (!window) return _tabs.map(tab).toList();
    _RailDestination page(
      String name,
      String label,
      IconData icon,
      WidgetBuilder builder, {
      DownloadOverview? badge,
    }) => _RailDestination(
      name,
      label,
      icon,
      () => _openRailPage(name, builder),
      selected: active == name,
      badge: badge,
    );
    return [
      if (store.canBrowse) ...[
        tab(AppTab.explore),
        if (source.isNotEmpty) ...[
          page(
            'search',
            tr('搜索'),
            Icons.search_rounded,
            (_) => SearchPage(store: store, source: SourceSite.byId(source)),
          ),
        ],
        page(
          'categories',
          tr('分类'),
          Icons.grid_view_outlined,
          (_) => CategoriesPage(store: store),
        ),
        if (currentBoards.isNotEmpty)
          page(
            'ranking',
            tr('排行榜'),
            Icons.leaderboard_outlined,
            (_) => RankingsPage(store: store, initialBoards: currentBoards),
          ),
      ],
      tab(AppTab.follow),
      if (store.historyTab) tab(AppTab.history),
      if (store.canDownload)
        page(
          'downloads',
          tr('下载'),
          Icons.download_outlined,
          (_) => DownloadsPage(
            store: store,
            downloads: _downloads!,
            converter: _converter!,
            merges: _merges!,
          ),
          badge: _downloads,
        ),
      if (store.canBrowse)
        page(
          'sources',
          source.isEmpty ? tr('切换站源') : SourceSite.byId(source).name,
          Icons.swap_horiz_rounded,
          (_) => SourceSwitchPage(store: store, onSelected: _showSourceHome),
        ),
      if (store.profile.admin)
        page(
          'modules',
          tr('模块'),
          Icons.extension_outlined,
          (_) => ModulesPage(store: store),
        ),
      page(
        'users',
        store.profile.name,
        Icons.switch_account_outlined,
        (context) => usersPage(context, store),
      ),
    ];
  }

  Widget _wide(Widget pages) {
    final window = AppScope.formFactorOf(context) == FormFactor.window;
    final destinations = _destinations(window);
    final roomy = AppScope.roomyOf(context);
    final expanded = roomy && (window || widget.store.sideBarExpanded);
    final bodyContent = Column(
      children: [
        Expanded(child: pages),
        DockedPlaybackBar(store: widget.store, bottomInset: true),
      ],
    );
    final inset = MediaQuery.paddingOf(context).left;
    final animate =
        roomy && PageAnimationScope.of(context) != PageAnimation.none;
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final targetWidth = math.max(
            0.0,
            constraints.maxWidth -
                inset -
                _RailMetrics.compactWidth -
                (expanded ? _RailMetrics.labelWidth : 0),
          );
          return TweenAnimationBuilder<double>(
            tween: Tween(end: expanded ? 1 : 0),
            duration: animate ? Motion.of(context, Motion.long) : Duration.zero,
            curve: PageMotion.nonlinearCurve,
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: targetWidth,
              maxWidth: targetWidth,
              child: RepaintBoundary(
                key: const ValueKey('wide-layout'),
                child: Builder(
                  builder: (body) => MediaQuery.removePadding(
                    context: body,
                    removeLeft: true,
                    child: bodyContent,
                  ),
                ),
              ),
            ),
            builder: (context, progress, content) {
              final edge =
                  inset +
                  _RailMetrics.compactWidth +
                  _RailMetrics.labelWidth * progress;
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    left: edge,
                    child: _SlidingContent(
                      key: const ValueKey('wide-content'),
                      expanded: expanded,
                      progress: progress,
                      child: content!,
                    ),
                  ),
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: edge,
                    child: _SideBar(
                      destinations: destinations,
                      pinUser: window,
                      expanded: expanded,
                      progress: progress,
                      onSettings: window
                          ? () => openSettings(context, widget.store)
                          : null,
                      onToggle: !window && roomy
                          ? () => widget.store.setSideBarExpanded(!expanded)
                          : null,
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _PhoneBottomBar extends StatelessWidget {
  const _PhoneBottomBar({
    required this.foreground,
    required this.covered,
    required this.store,
    required this.preferences,
    required this.dockBuilder,
  });

  final bool foreground;
  final bool covered;
  final LocalStore store;
  final DockPreferences preferences;
  final Widget Function(double bottomInset) dockBuilder;

  @override
  Widget build(BuildContext context) {
    final classic = preferences.style == DockStyle.classic;
    final hidden = preferences.autoHide
        ? context.dependOnInheritedWidgetOfExactType<ShellBars>()!.hidden
        : const AlwaysStoppedAnimation<double>(0.0);
    final extent = NavigationDock.extentOf(context, style: preferences.style);
    final animate = PageAnimationScope.of(context) != PageAnimation.none;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final reserveDock = !covered && !keyboardOpen;
    final visible = foreground && reserveDock;
    final playback = DockedPlaybackBar(store: store);
    final bottomInset = keyboardOpen
        ? MediaQuery.paddingOf(context).bottom
        : MediaQuery.viewPaddingOf(context).bottom;
    final dock = dockBuilder(classic ? bottomInset : 0.0);
    final content = TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1 : 0),
      duration: animate
          ? Motion.of(context, visible ? Motion.long : Motion.short)
          : Duration.zero,
      curve: Motion.standard,
      child: dock,
      builder: (context, shown, child) => AnimatedBuilder(
        animation: hidden,
        child: child,
        builder: (context, child) {
          final active = visible && hidden.value < 1;
          final scrolled = shown * hidden.value;
          final dockHidden = (1 - shown) + scrolled;
          final shift = extent * (reserveDock ? dockHidden : scrolled);
          return Transform.translate(
            offset: Offset(0, shift),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                playback,
                Align(
                  alignment: Alignment.topCenter,
                  heightFactor: reserveDock ? 1 : shown,
                  child: Transform.translate(
                    offset: Offset(0, bottomInset * dockHidden),
                    child: TickerMode(
                      enabled: active && shown == 1,
                      child: ExcludeFocus(
                        excluding: !active,
                        child: IgnorePointer(ignoring: !active, child: child),
                      ),
                    ),
                  ),
                ),
                if (classic && !reserveDock && bottomInset > 0)
                  SizedBox(height: bottomInset * (1 - shown)),
              ],
            ),
          );
        },
      ),
    );
    return ClipRect(
      child: classic
          ? content
          : SafeArea(
              top: false,
              left: false,
              right: false,
              maintainBottomViewPadding: !keyboardOpen,
              child: content,
            ),
    );
  }
}

class _SlidingContent extends StatefulWidget {
  const _SlidingContent({
    super.key,
    required this.expanded,
    required this.progress,
    required this.child,
  });

  final bool expanded;
  final double progress;
  final Widget child;

  @override
  State<_SlidingContent> createState() => _SlidingContentState();
}

class _SlidingContentState extends State<_SlidingContent> {
  final _viewport = GlobalKey();
  ui.Image? _previous;
  double _width = 0;
  double _start = 0;

  double get _remaining =>
      widget.expanded ? 1 - widget.progress : widget.progress;

  @override
  void didUpdateWidget(_SlidingContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_remaining == 0) {
      _previous?.dispose();
      _previous = null;
    } else if (oldWidget.expanded != widget.expanded) {
      final surface = _viewport.currentContext?.findRenderObject();
      if (surface is RenderRepaintBoundary &&
          surface.attached &&
          surface.hasSize &&
          !surface.size.isEmpty &&
          !surface.debugNeedsPaint) {
        try {
          final frame = surface.toImageSync(
            pixelRatio: View.of(context).devicePixelRatio,
          );
          _previous?.dispose();
          _previous = frame;
          _width = surface.size.width;
          _start = _remaining;
        } catch (_) {
          _previous?.dispose();
          _previous = null;
        }
      }
    }
  }

  @override
  void dispose() {
    _previous?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    key: _viewport,
    child: ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_previous case final image?)
            IgnorePointer(
              child: Opacity(
                opacity: const Interval(
                  .15,
                  .85,
                ).transform((_remaining / _start).clamp(0.0, 1.0)),
                child: ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: _width,
                    maxWidth: _width,
                    child: RawImage(
                      key: const ValueKey('rail-previous-frame'),
                      image: image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.low,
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

class _FreezeOffstage extends StatefulWidget {
  const _FreezeOffstage({required this.frozen, required this.child});
  final bool frozen;
  final Widget child;

  @override
  State<_FreezeOffstage> createState() => _FreezeOffstageState();
}

class _FreezeOffstageState extends State<_FreezeOffstage> {
  MediaQueryData? _mediaQuery;

  @override
  Widget build(BuildContext context) {
    final live = !widget.frozen || _mediaQuery == null;
    if (live) {
      _mediaQuery = MediaQuery.of(context);
    }
    return MediaQuery(
      data: _mediaQuery!,
      child: _FreezeLayoutOffstage(frozen: widget.frozen, child: widget.child),
    );
  }
}

class _FreezeLayoutOffstage extends SingleChildRenderObjectWidget {
  const _FreezeLayoutOffstage({required this.frozen, required super.child});
  final bool frozen;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFreezeLayoutOffstage(frozen);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFreezeLayoutOffstage renderObject,
  ) {
    renderObject.frozen = frozen;
  }
}

class _RenderFreezeLayoutOffstage extends RenderProxyBox {
  _RenderFreezeLayoutOffstage(this._frozen);
  bool _frozen;
  bool _hasLaidOutChild = false;

  set frozen(bool value) {
    if (_frozen == value) return;
    _frozen = value;
    if (!_frozen) markNeedsLayout();
  }

  @override
  void adoptChild(RenderObject child) {
    _hasLaidOutChild = false;
    super.adoptChild(child);
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final bounded = constraints.hasBoundedWidth && constraints.hasBoundedHeight;
    if (_frozen && _hasLaidOutChild && bounded) {
      size = constraints.biggest;
      return;
    }
    if (bounded) {
      size = constraints.biggest;
      child.layout(BoxConstraints.tight(size), parentUsesSize: false);
    } else {
      child.layout(constraints, parentUsesSize: true);
      size = child.size;
    }
    _hasLaidOutChild = true;
  }
}

// Adapted from LimbusCalc's lib/shell/navigation.dart (GPL-3.0).
class _RailDestination {
  const _RailDestination(
    this.name,
    this.label,
    this.icon,
    this.onTap, {
    this.selected = false,
    this.selectedIcon,
    this.badge,
  });

  final String name;
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool selected;
  final IconData? selectedIcon;
  final DownloadOverview? badge;
}

class _SideBar extends StatelessWidget {
  const _SideBar({
    required this.destinations,
    required this.pinUser,
    required this.expanded,
    required this.progress,
    this.onSettings,
    this.onToggle,
  });

  final double progress;
  final List<_RailDestination> destinations;
  final bool pinUser;
  final bool expanded;
  final VoidCallback? onSettings;
  final VoidCallback? onToggle;

  Widget _items(BuildContext context, List<_RailDestination> items) {
    final selected = items.indexWhere((d) => d.selected);
    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final d in items)
              _RailItem(destination: d, progress: progress),
          ],
        ),
        if (selected >= 0)
          _RailIndicator(
            index: selected,
            color: Theme.of(context).colorScheme.primary,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = pinUser
        ? destinations.sublist(0, destinations.length - 1)
        : destinations;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: ColoredBox(
        key: const ValueKey('side-bar'),
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          right: false,
          child: FocusTraversalGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (onToggle != null)
                  _RailHeader(expanded: expanded, onToggle: onToggle!)
                else if (!pinUser)
                  const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.only(
                      top: pinUser ? 16 - _RailMetrics.itemGap : 4,
                      bottom: 4,
                    ),
                    child: _items(context, items),
                  ),
                ),
                if (pinUser)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _UserSettingsFooter(
                      user: destinations.last,
                      onSettings: onSettings,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UserSettingsFooter extends StatelessWidget {
  const _UserSettingsFooter({required this.user, required this.onSettings});

  final _RailDestination user;
  final VoidCallback? onSettings;

  static const _fade = Duration(milliseconds: 220);

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).colorScheme;
    final selected = user.selected;
    final shape = smoothShape(AppRadius.item);
    final selectedColor = palette.accentOn(palette.surface);
    final duration = Motion.of(context, _fade);
    final iconColor = selected ? palette.primary : palette.onSurfaceVariant;

    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _RailMetrics.horizontalPadding,
            vertical: _RailMetrics.itemGap,
          ),
          child: Row(
            spacing: 6,
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: user.label,
                  onTap: user.onTap,
                  excludeSemantics: true,
                  child: FocusRing(
                    radius: AppRadius.item,
                    child: AnimatedContainer(
                      duration: duration,
                      curve: Curves.easeOut,
                      height: _RailMetrics.itemHeight,
                      decoration: ShapeDecoration(
                        color: selected
                            ? selectedColor
                            : selectedColor.withAlpha(0),
                        shape: shape,
                      ),
                      child: Material(
                        type: MaterialType.transparency,
                        child: InkWell(
                          key: ValueKey('nav-${user.name}'),
                          onTap: user.onTap,
                          customBorder: shape,
                          splashFactory: NoSplash.splashFactory,
                          overlayColor: AppTheme.overlay(palette.onSurface),
                          child: Row(
                            children: [
                              SizedBox(
                                width: _RailMetrics.iconWidth,
                                child: Center(
                                  child: TweenAnimationBuilder<Color?>(
                                    tween: ColorTween(end: iconColor),
                                    duration: duration,
                                    builder: (context, c, _) => Icon(
                                      selected
                                          ? user.selectedIcon ?? user.icon
                                          : user.icon,
                                      color: c,
                                      size: 24,
                                    ),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 10),
                                  child: AnimatedDefaultTextStyle(
                                    duration: duration,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge!
                                        .copyWith(
                                          color: selected
                                              ? palette.primary
                                              : palette.onSurface,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                        ),
                                    child: Text(
                                      user.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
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
                ),
              ),
              if (onSettings case final open?)
                Tooltip(
                  message: tr('设置'),
                  excludeFromSemantics: true,
                  child: Semantics(
                    button: true,
                    label: tr('设置'),
                    onTap: open,
                    excludeSemantics: true,
                    child: FocusRing(
                      radius: AppRadius.item,
                      child: SizedBox.square(
                        dimension: _RailMetrics.itemHeight,
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: const ValueKey('nav-settings'),
                            onTap: open,
                            customBorder: shape,
                            splashFactory: NoSplash.splashFactory,
                            overlayColor: AppTheme.overlay(palette.onSurface),
                            child: Center(
                              child: Icon(
                                Icons.settings_outlined,
                                color: palette.onSurfaceVariant,
                                size: 22,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (selected) _RailIndicator(index: 0, color: palette.primary),
      ],
    );
  }
}

class _RailHeader extends StatelessWidget {
  const _RailHeader({required this.expanded, required this.onToggle});

  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: _RailMetrics.compactWidth,
          child: Center(
            child: FocusRing(
              radius: AppRadius.control,
              child: IconButton(
                key: const ValueKey('nav-rail-toggle'),
                tooltip: expanded ? tr('收起侧栏') : tr('展开侧栏'),
                onPressed: onToggle,
                icon: const Icon(Icons.menu),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

abstract final class _RailMetrics {
  static const double compactWidth = 80;
  static const double labelWidth = 232 - compactWidth;
  static const double iconWidth = compactWidth - 2 * horizontalPadding;
  static const double itemHeight = 52;
  static const double itemGap = 3;
  static const double horizontalPadding = 12;
  static const double indicatorHeight = 20;
  static const double indicatorWidth = 3;

  static const double extent = itemHeight + itemGap * 2;

  static (double, double) indicatorSpan(int index) {
    final center = index * extent + itemGap + itemHeight / 2;
    return (center - indicatorHeight / 2, center + indicatorHeight / 2);
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({required this.destination, required this.progress});

  final _RailDestination destination;
  final double progress;

  static const _fade = Duration(milliseconds: 220);

  @override
  Widget build(BuildContext context) {
    final selected = destination.selected;
    final onTap = destination.onTap;
    final palette = Theme.of(context).colorScheme;
    final color = selected ? palette.primary : palette.onSurfaceVariant;
    final shape = smoothShape(AppRadius.item);
    final selectedColor = palette.accentOn(palette.surface);
    final duration = Motion.of(context, _fade);
    final labelOpacity = const Interval(
      .18,
      .90,
      curve: Curves.easeOut,
    ).transform(progress);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: _RailMetrics.horizontalPadding,
        vertical: _RailMetrics.itemGap,
      ),
      child: Semantics(
        button: true,
        selected: selected,
        label: destination.label,
        onTap: onTap,
        excludeSemantics: true,
        child: FocusRing(
          radius: AppRadius.item,
          child: AnimatedContainer(
            duration: duration,
            curve: Curves.easeOut,
            height: _RailMetrics.itemHeight,
            decoration: ShapeDecoration(
              color: selected ? selectedColor : selectedColor.withAlpha(0),
              shape: shape,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('nav-${destination.name}'),
                onTap: onTap,
                customBorder: shape,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: _RailMetrics.iconWidth,
                      child: TooltipVisibility(
                        visible: progress == 0,
                        child: Tooltip(
                          message: destination.label,
                          excludeFromSemantics: true,
                          child: Center(
                            child: TweenAnimationBuilder<Color?>(
                              tween: ColorTween(end: color),
                              duration: duration,
                              builder: (context, c, _) {
                                final icon = Icon(
                                  selected
                                      ? destination.selectedIcon ??
                                            destination.icon
                                      : destination.icon,
                                  color: c,
                                  size: 24,
                                );
                                final badge = destination.badge;
                                return badge == null
                                    ? icon
                                    : _DownloadBadge(
                                        downloads: badge,
                                        child: icon,
                                      );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: _RailMetrics.iconWidth,
                      top: 0,
                      bottom: 0,
                      width: _RailMetrics.labelWidth - 12,
                      child: Offstage(
                        offstage: labelOpacity == 0,
                        child: Opacity(
                          opacity: labelOpacity,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: AnimatedDefaultTextStyle(
                              duration: duration,
                              style: Theme.of(context).textTheme.labelLarge!
                                  .copyWith(
                                    color: selected
                                        ? palette.primary
                                        : palette.onSurface,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                              child: Text(
                                destination.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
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
      ),
    );
  }
}

class _RailIndicator extends StatefulWidget {
  const _RailIndicator({required this.index, required this.color});

  final int index;
  final Color color;

  @override
  State<_RailIndicator> createState() => _RailIndicatorState();
}

class _RailIndicatorState extends State<_RailIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: PageMotion.railIndicatorDuration,
    value: 1,
  );

  late (double, double) _from = _RailMetrics.indicatorSpan(widget.index);
  late (double, double) _to = _from;

  static const _lead = Interval(0, 0.62);
  static const _trail = Interval(0.32, 1);

  (double, double) get _span {
    final t = _controller.value;
    double lerp(double a, double b, Interval interval) =>
        a +
        (b - a) *
            PageMotion.railIndicatorCurve.transform(interval.transform(t));
    final down = _to.$1 > _from.$1;
    return (
      lerp(_from.$1, _to.$1, down ? _trail : _lead),
      lerp(_from.$2, _to.$2, down ? _lead : _trail),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (PageAnimationScope.of(context) == PageAnimation.none) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(_RailIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) return;
    final target = _RailMetrics.indicatorSpan(widget.index);
    if (PageAnimationScope.of(context) == PageAnimation.none) {
      _from = _to = target;
      _controller.value = 1;
      return;
    }
    _from = _span;
    _to = target;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final (top, bottom) = _span;
        return Positioned(
          left: _RailMetrics.horizontalPadding,
          top: top,
          width: _RailMetrics.indicatorWidth,
          height: bottom - top,
          child: IgnorePointer(
            child: DecoratedBox(
              key: const ValueKey('nav-rail-indicator'),
              decoration: ShapeDecoration(
                color: widget.color,
                shape: smoothShape(2),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DownloadBadge extends StatelessWidget {
  const _DownloadBadge({required this.downloads, required this.child});
  final DownloadOverview downloads;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, child) {
      final count = downloads.active;
      return Badge(
        isLabelVisible: count > 0,
        label: ToggleIconSwitcher(
          child: Text(
            count > 99 ? '99+' : '$count',
            key: ValueKey(count > 99 ? 100 : count),
          ),
        ),
        child: child,
      );
    },
    child: child,
  );
}

class _TelevisionTab extends StatelessWidget {
  const _TelevisionTab({
    required this.tab,
    required this.selected,
    required this.autofocus,
    required this.focusNode,
    required this.onTap,
  });
  final AppTab tab;
  final bool selected;
  final bool autofocus;
  final FocusNode focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      selected: selected,
      child: FocusPill(
        focusNode: focusNode,
        selected: selected,
        textStyle: theme.textTheme.titleMedium?.copyWith(
          fontSize: 16,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        child: InkWell(
          key: ValueKey('nav-${tab.name}'),
          focusNode: focusNode,
          autofocus: autofocus,
          focusColor: Colors.transparent,
          onTap: onTap,
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            alignment: Alignment.center,
            child: Text(tab.label),
          ),
        ),
      ),
    );
  }
}
