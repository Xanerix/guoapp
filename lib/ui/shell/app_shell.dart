import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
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
  mine('我的', Icons.person_outline_rounded, Icons.person_rounded),
  categories('分类', Icons.grid_view_outlined, Icons.grid_view_outlined);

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
    ).push(SecondaryPageRoute<T>(builder: builder));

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
  const ShellBars({
    super.key,
    required this.hidden,
    required this.onChoiceSheet,
    required super.child,
  });

  final ValueChanged<ModalBottomSheetRoute<dynamic>> onChoiceSheet;

  final ValueListenable<double> hidden;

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
    with WidgetsBindingObserver, TickerProviderStateMixin {
  final _navigators = [
    for (final _ in AppTab.values) GlobalKey<NavigatorState>(),
  ];
  late final _tabNavigators = [
    for (final tab in AppTab.values)
      Navigator(
        key: _navigators[tab.index],
        routeTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
        routeDirectionalTraversalEdgeBehavior:
            TraversalEdgeBehavior.parentScope,
        onGenerateInitialRoutes: (_, _) => [
          MaterialPageRoute<void>(
            builder: (_) => PrimaryScrollController(
              controller: _tabScrolls[tab.index],
              child: TabEntrance(
                epoch: _tabEntrance[tab.index],
                child: _root(tab),
              ),
            ),
          ),
        ],
      ),
  ];
  final _tabFocus = [for (final _ in AppTab.values) FocusNode()];
  final _tabScrolls = [for (final _ in AppTab.values) ScrollController()];
  final _tabEntrance = [for (final _ in AppTab.values) ValueNotifier<int>(0)];
  final _railEntrances = <MaterialPageRoute<void>, ValueNotifier<int>>{};
  final _followEntry = FocusNode();
  final _mineEntry = FocusNode();
  final _header = FocusNode();
  final _televisionTabs = GlobalKey();
  final _pagesKey = GlobalKey();
  final _explore = GlobalKey<ExplorePageState>();
  final _bars = ValueNotifier<double>(0);
  Animation<double>? _choiceSheet;
  late final AnimationController _barSnap;
  double _barSnapFrom = 0;
  double _barSnapTo = 0;
  late var _tab = widget.store.canBrowse ? AppTab.explore : AppTab.follow;
  late final _visitedTabs = <AppTab>{_tab};
  AppTab _categoriesOrigin = AppTab.explore;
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

  bool get canPopCurrentTab =>
      _tab == AppTab.categories || (_navigator?.canPop() ?? false);

  Future<bool> popCurrentTab() async {
    final navigator = _navigator;
    if (navigator != null && navigator.canPop()) return navigator.maybePop();
    return _returnFromCategories();
  }

  bool _returnFromCategories() {
    if (_tab != AppTab.categories) return false;
    final tabs = _tabs;
    _select(tabs.contains(_categoriesOrigin) ? _categoriesOrigin : tabs.first);
    return true;
  }

  @override
  void initState() {
    super.initState();
    _barSnap = AnimationController(vsync: this, duration: Motion.short)
      ..addListener(() {
        _bars.value = lerpDouble(
          _barSnapFrom,
          _barSnapTo,
          Curves.easeOutCubic.transform(_barSnap.value),
        )!;
      });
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
    for (final entrance in _tabEntrance) {
      entrance.dispose();
    }
    for (final entrance in _railEntrances.values) {
      entrance.dispose();
    }
    _railEntrances.clear();
    _followEntry.dispose();
    _mineEntry.dispose();
    _header.dispose();
    _barSnap.dispose();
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
        AppTab.categories =>
          widget.store.canBrowse &&
              AppScope.formFactorOf(context) == FormFactor.window,
        AppTab.history =>
          widget.store.historyTab && !AppScope.of(context).television,
        AppTab.mine => AppScope.formFactorOf(context) != FormFactor.window,
        AppTab.follow => true,
      })
        tab,
  ];

  void _select(AppTab tab) {
    final switching = tab != _tab;
    if (tab == AppTab.categories && _tab != tab) _categoriesOrigin = _tab;
    _barSnap.stop();
    _bars.value = 0;
    _visitedTabs.add(tab);
    setState(() => _tab = tab);
    if (switching &&
        !(_navigators[tab.index].currentState?.canPop() ?? false)) {
      _tabEntrance[tab.index].value++;
    }
    if (tab != AppTab.follow) return;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tab == AppTab.follow && !canPopCurrentTab) {
          _followUpdater?.trigger();
        }
      });
    } else {
      _followUpdater?.trigger();
    }
  }

  bool _scrolled(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) {
      if (notification is ScrollStartNotification && metrics is PageMetrics) {
        _barSnap.stop();
        _bars.value = 0;
      }
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      if (_barSnap.isAnimating) _barSnap.stop();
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
      _snapBars(hide ? 1 : 0);
    }
    return false;
  }

  void _followSheet(ModalBottomSheetRoute<dynamic> route) {
    final animation = route.animation!;
    setState(() => _choiceSheet = animation);
    route.completed.whenComplete(() {
      if (mounted && _choiceSheet == animation) {
        setState(() => _choiceSheet = null);
      }
    });
  }

  void _snapBars(double target) {
    if (_bars.value == target) return;
    _barSnap.stop();
    _barSnapFrom = _bars.value;
    _barSnapTo = target;
    final duration = Motion.of(context, Motion.short);
    if (duration == Duration.zero) {
      _bars.value = target;
      return;
    }
    _barSnap
      ..duration = duration
      ..forward(from: 0);
  }

  void _tap(AppTab tab) {
    if (tab != _tab) return _select(tab);
    final navigator = _navigator;
    if (navigator != null && navigator.canPop()) {
      navigator.popUntil((route) => route.isFirst);
      _tabEntrance[tab.index].value++;
      return;
    }
    if (tab == AppTab.explore) return _explore.currentState?.reselect();
    for (final position in _tabScrolls[tab.index].positions) {
      if (position.pixels <= position.minScrollExtent) continue;
      unawaited(
        position.moveTo(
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
    if (!mounted || _returnFromCategories()) return;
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
    AppTab.categories => CategoriesPage(store: widget.store),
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
    final covered = canPopCurrentTab;
    final stack = NotificationListener<NavigationNotification>(
      onNotification: (_) {
        if (canPopCurrentTab != covered) setState(() {});
        return false;
      },
      child: IndexedStack(
        key: _pagesKey,
        sizing: StackFit.expand,
        index: _tab.index,
        children: [
          for (final tab in AppTab.values)
            if (!widget.store.canBrowse &&
                    (tab == AppTab.explore || tab == AppTab.categories) ||
                !_visitedTabs.contains(tab))
              const SizedBox.shrink()
            else
              TickerMode(
                enabled: tab == _tab,
                child: _FreezeOffstage(
                  frozen: tab != _tab,
                  child: _tabNavigators[tab.index],
                ),
              ),
        ],
      ),
    );
    final foreground = ModalRoute.isCurrentOf(context) ?? true;
    final pages = ShellForeground(foreground: foreground, child: stack);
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
            onChoiceSheet: _followSheet,
            child: Scaffold(
              extendBody: true,
              body: NotificationListener<ScrollNotification>(
                onNotification: foreground && !covered ? _scrolled : null,
                child: pages,
              ),
              bottomNavigationBar: _PhoneBottomBar(
                choiceSheet: _choiceSheet,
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
                  destinations: _dockDestinations(tabs),
                ),
              ),
            ),
          );
        }(),
        FormFactor.pad || FormFactor.window => _wide(pages, tabs),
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
                          AppTab.explore ||
                          AppTab.history ||
                          AppTab.categories => null,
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

  List<NavigationDestination> _dockDestinations(List<AppTab> tabs) => [
    for (final tab in tabs)
      NavigationDestination(
        key: ValueKey('nav-${tab.name}'),
        icon: _badged(tab, Icon(tab.icon)),
        selectedIcon: tab.icon == tab.selectedIcon
            ? null
            : _badged(tab, Icon(tab.selectedIcon)),
        label: tab.label,
      ),
  ];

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
      final wasCurrent = existing.isCurrent;
      navigator.popUntil((route) => route == existing);
      if (!wasCurrent) _railEntrances[existing]?.value++;
      return;
    }
    final entrance = ValueNotifier<int>(0);
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(name: name),
      builder: (context) =>
          TabEntrance(epoch: entrance, child: builder(context)),
    );
    _railEntrances[route] = entrance;
    setState(() => routes.add(route));
    await navigator.push(route);
    _railEntrances.remove(route)?.dispose();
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
    } else {
      _tabEntrance[AppTab.explore.index].value++;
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
        if (window &&
            tab != _tab &&
            (tab == AppTab.categories ||
                (_railRoutes[tab]?.isNotEmpty ?? false))) {
          _navigators[tab.index].currentState?.popUntil(
            (route) => route.isFirst,
          );
        }
        _tap(tab);
      },
      selected: active == null && _tab == tab,
      startsGroup: window && tab == AppTab.follow,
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
      bool pinToBottom = false,
    }) => _RailDestination(
      name,
      label,
      icon,
      () => _openRailPage(name, builder),
      selected: active == name,
      pinToBottom: pinToBottom,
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
        tab(AppTab.categories),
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
          pinToBottom: true,
        ),
      if (store.profile.admin)
        page(
          'modules',
          tr('模块'),
          Icons.extension_outlined,
          (_) => ModulesPage(store: store),
          pinToBottom: true,
        ),
      page(
        'users',
        store.profile.name,
        Icons.switch_account_outlined,
        (context) => usersPage(context, store),
      ),
    ];
  }

  Widget _wide(Widget pages, List<AppTab> tabs) {
    final window = AppScope.formFactorOf(context) == FormFactor.window;
    final useRail =
        window ||
        (AppScope.roomyOf(context) &&
            MediaQuery.orientationOf(context) == Orientation.landscape);
    final showDock = !useRail && MediaQuery.viewInsetsOf(context).bottom == 0;
    final destinations =
        window || AppScope.formFactorOf(context) == FormFactor.pad
        ? _destinations(window)
        : null;
    final bodyContent = Column(
      children: [
        Expanded(child: pages),
        DockedPlaybackBar(store: widget.store, bottomInset: !showDock),
      ],
    );
    final inset = MediaQuery.paddingOf(context).left;
    final metrics = window ? _RailMetrics.desktop : _RailMetrics.tablet;
    final target = window
        ? (AppScope.desktopSideBarOf(context) ? 1.0 : 0.0)
        : (useRail ? 1.0 : 0.0);
    return Scaffold(
      bottomNavigationBar: !window
          ? TweenAnimationBuilder<double>(
              tween: Tween<double>(end: showDock ? 1 : 0),
              duration: Motion.of(context, Motion.medium),
              curve: Curves.easeOutCubic,
              builder: (context, progress, child) => progress == 0
                  ? const SizedBox.shrink()
                  : ClipRect(
                      child: Align(
                        alignment: Alignment.topCenter,
                        heightFactor: progress,
                        child: ExcludeFocus(
                          excluding: !showDock && progress > 0,
                          child: IgnorePointer(
                            ignoring: !showDock && progress > 0,
                            child: ExcludeSemantics(
                              excluding: !showDock && progress > 0,
                              child: child,
                            ),
                          ),
                        ),
                      ),
                    ),
              child: NavigationDock(
                preferences: const DockPreferences(
                  style: DockStyle.classic,
                  classicMaterial: DockMaterial.solid,
                  autoHide: false,
                ),
                bottomInset: MediaQuery.paddingOf(context).bottom,
                selectedIndex: tabs.indexOf(_tab),
                onSelected: (index) => _tap(tabs[index]),
                destinations: _dockDestinations(tabs),
              ),
            )
          : null,
      body: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: target),
        duration: Motion.of(context, Motion.medium),
        curve: Curves.easeOutCubic,
        child: RepaintBoundary(
          key: const ValueKey('wide-layout'),
          child: Builder(
            builder: (body) => MediaQuery.removePadding(
              context: body,
              removeLeft: useRail,
              child: bodyContent,
            ),
          ),
        ),
        builder: (context, progress, content) {
          final edge = window
              ? inset +
                    lerpDouble(
                      metrics.compactWidth,
                      metrics.expandedWidth,
                      progress,
                    )!
              : lerpDouble(0, inset + metrics.compactWidth, progress)!;
          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(left: edge, child: content!),
              if (destinations != null && (window || progress > 0))
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: edge,
                  child: ExcludeFocus(
                    excluding: !useRail,
                    child: IgnorePointer(
                      ignoring: !useRail,
                      child: ExcludeSemantics(
                        excluding: !useRail,
                        child: _SideBar(
                          destinations: destinations,
                          metrics: metrics,
                          progress: window ? progress : 0,
                          onSettings: window
                              ? () => openSettings(context, widget.store)
                              : null,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _PhoneBottomBar extends StatelessWidget {
  const _PhoneBottomBar({
    required this.choiceSheet,
    required this.foreground,
    required this.covered,
    required this.store,
    required this.preferences,
    required this.dockBuilder,
  });

  final Animation<double>? choiceSheet;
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
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final reserveDock = !covered && !keyboardOpen;
    final sheet = choiceSheet;
    final visible = reserveDock && (foreground || sheet != null);
    final playback = DockedPlaybackBar(store: store);
    final bottomInset = keyboardOpen
        ? MediaQuery.paddingOf(context).bottom
        : MediaQuery.viewPaddingOf(context).bottom;
    final dock = dockBuilder(classic ? bottomInset : 0.0);
    final content = AnimatedBuilder(
      animation: sheet == null ? hidden : Listenable.merge([hidden, sheet]),
      child: dock,
      builder: (context, child) {
        final dockHidden = visible
            ? lerpDouble(hidden.value, 1, sheet?.value ?? 0)!
            : 1.0;
        final active = foreground && sheet == null && dockHidden < 1;
        final shift = reserveDock ? extent * dockHidden : 0.0;
        return Transform.translate(
          offset: Offset(0, shift),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              playback,
              Align(
                alignment: Alignment.topCenter,
                heightFactor: reserveDock ? 1 : 0,
                child: Transform.translate(
                  offset: Offset(0, bottomInset * dockHidden),
                  child: TickerMode(
                    enabled: dockHidden < 1,
                    child: ExcludeFocus(
                      excluding: !active,
                      child: IgnorePointer(ignoring: !active, child: child),
                    ),
                  ),
                ),
              ),
              if (classic && !reserveDock && bottomInset > 0)
                SizedBox(height: bottomInset),
            ],
          ),
        );
      },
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
    this.startsGroup = false,
    this.pinToBottom = false,
    this.selectedIcon,
    this.badge,
  });

  final String name;
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool selected;
  final bool startsGroup;
  final bool pinToBottom;
  final IconData? selectedIcon;
  final DownloadOverview? badge;
}

class _SideBar extends StatefulWidget {
  const _SideBar({
    required this.destinations,
    required this.metrics,
    required this.progress,
    this.onSettings,
  });

  final List<_RailDestination> destinations;
  final _RailMetrics metrics;
  final double progress;
  final VoidCallback? onSettings;

  @override
  State<_SideBar> createState() => _SideBarState();
}

typedef _IndicatorSpan = ({
  double left,
  double top,
  double bottom,
  bool inScroll,
});

class _SideBarState extends State<_SideBar>
    with SingleTickerProviderStateMixin {
  static const _lead = Interval(0.0, 0.64, curve: Curves.easeInOutCubic);
  static const _trail = Interval(0.28, 1.0, curve: Curves.easeInOutCubic);

  final _barKey = GlobalKey();
  final _scrollAreaKey = GlobalKey();
  final _scroll = ScrollController();
  final _itemKeys = <String, GlobalKey>{};

  AnimationController? _indicatorController;
  _IndicatorSpan? _from;
  _IndicatorSpan? _to;
  Rect? _scrollClip;
  String? _selectedName;
  Size _lastSize = Size.zero;
  bool _animating = false;
  bool _syncScheduled = false;

  String? _findSelected(List<_RailDestination> destinations) {
    for (final item in destinations) {
      if (item.selected) return item.name;
    }
    return null;
  }

  bool _isMainDestination(String name) {
    final pinUser = widget.metrics == _RailMetrics.desktop;
    final limit = pinUser
        ? widget.destinations.length - 1
        : widget.destinations.length;
    for (var i = 0; i < limit; i++) {
      final item = widget.destinations[i];
      if (item.name == name) return !item.pinToBottom;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _selectedName = _findSelected(widget.destinations);
    _scroll.addListener(_onScroll);
    _scheduleSync(animate: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_animating && Motion.reduced(context)) {
      _finishIndicator();
    }
  }

  @override
  void didUpdateWidget(covariant _SideBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextSelected = _findSelected(widget.destinations);
    if (nextSelected != _selectedName) {
      _selectedName = nextSelected;
      if (nextSelected == null) {
        _finishIndicator();
        _from = null;
        _to = null;
      } else {
        final immediate = _measure(nextSelected);
        if (immediate != null && _to != null) {
          _startIndicator(immediate);
        }
        _scheduleSync(animate: immediate == null);
      }
      return;
    }
    if (oldWidget.progress != widget.progress ||
        oldWidget.metrics != widget.metrics ||
        oldWidget.destinations.length != widget.destinations.length) {
      _scheduleSync(animate: false);
    }
  }

  void _onScroll() {
    if (!mounted || _selectedName == null || _animating) return;
    final measured = _measure(_selectedName!);
    if (measured == null) return;
    if (_to != null &&
        (measured.top - _to!.top).abs() < 0.25 &&
        (measured.left - _to!.left).abs() < 0.25) {
      return;
    }
    setState(() {
      _from = measured;
      _to = measured;
      _scrollClip = _measureScrollClip();
    });
  }

  void _scheduleSync({required bool animate}) {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (!mounted) return;
      final name = _selectedName;
      if (name == null) return;
      final measured = _measure(name);
      if (measured == null) return;
      final clip = _measureScrollClip();
      if (animate && _to != null) {
        _scrollClip = clip;
        _startIndicator(measured);
        setState(() {});
        return;
      }
      if (_animating) {
        if (_to != null &&
            ((measured.top - _to!.top).abs() > 0.5 ||
                (measured.left - _to!.left).abs() > 0.5)) {
          _to = measured;
          _scrollClip = clip;
          setState(() {});
        }
        return;
      }
      if (_to == null ||
          (measured.top - _to!.top).abs() > 0.25 ||
          (measured.left - _to!.left).abs() > 0.25 ||
          clip != _scrollClip) {
        setState(() {
          _from = measured;
          _to = measured;
          _scrollClip = clip;
        });
      }
    });
  }

  Rect? _measureScrollClip() {
    final bar = _barKey.currentContext?.findRenderObject();
    final area = _scrollAreaKey.currentContext?.findRenderObject();
    if (bar is! RenderBox ||
        area is! RenderBox ||
        !bar.attached ||
        !area.attached ||
        !area.hasSize) {
      return null;
    }
    final topLeft = area.localToGlobal(Offset.zero, ancestor: bar);
    return topLeft & area.size;
  }

  _IndicatorSpan? _measure(String name) {
    final bar = _barKey.currentContext?.findRenderObject();
    final item = _itemKeys[name]?.currentContext?.findRenderObject();
    if (bar is! RenderBox ||
        item is! RenderBox ||
        !bar.attached ||
        !item.attached ||
        !item.hasSize) {
      return null;
    }
    final offset = item.localToGlobal(Offset.zero, ancestor: bar);
    final height = widget.metrics.indicatorHeight;
    final top = offset.dy + (item.size.height - height) / 2;
    return (
      left: offset.dx,
      top: top,
      bottom: top + height,
      inScroll: _isMainDestination(name),
    );
  }

  _IndicatorSpan? _currentSpan() {
    final to = _to;
    if (to == null) return null;
    final from = _from;
    if (!_animating || from == null) return to;
    final t = (_indicatorController?.value ?? 1.0).clamp(0.0, 1.0);
    final down = to.top >= from.top;
    final topFactor = (down ? _trail : _lead).transform(t);
    final bottomFactor = (down ? _lead : _trail).transform(t);
    final rawTop = lerpDouble(from.top, to.top, topFactor)!;
    final rawBottom = lerpDouble(from.bottom, to.bottom, bottomFactor)!;
    final maxHeight = widget.metrics.indicatorHeight + 112.0;
    double top = rawTop;
    double bottom = rawBottom;
    if (bottom - top > maxHeight) {
      if (down) {
        top = bottom - maxHeight;
      } else {
        bottom = top + maxHeight;
      }
    }
    return (
      left: lerpDouble(from.left, to.left, Curves.easeOutCubic.transform(t))!,
      top: top,
      bottom: bottom,
      inScroll: to.inScroll,
    );
  }

  void _startIndicator(_IndicatorSpan target) {
    final current = _currentSpan() ?? target;
    final distance = (target.top - current.top).abs();
    final ms = (340 + (distance * 0.16).round()).clamp(340, 440);
    final duration = Motion.of(context, Duration(milliseconds: ms));
    if (duration == Duration.zero || distance < 0.5) {
      _finishIndicator();
      _from = target;
      _to = target;
      return;
    }
    _from = current;
    _to = target;
    _animating = true;
    final controller = _indicatorController ??=
        (AnimationController(vsync: this)..addStatusListener((status) {
          if (status != AnimationStatus.completed || !_animating) return;
          _finishIndicator();
          if (mounted) setState(() {});
        }));
    controller.duration = duration;
    unawaited(controller.forward(from: 0));
  }

  void _finishIndicator() {
    _animating = false;
    _indicatorController?.stop();
    if (_to != null) _from = _to;
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _animating = false;
    _indicatorController?.dispose();
    _indicatorController = null;
    super.dispose();
  }

  GlobalKey _keyFor(String name) => _itemKeys.putIfAbsent(name, GlobalKey.new);

  @override
  Widget build(BuildContext context) {
    final destinations = widget.destinations;
    final activeNames = {for (final item in destinations) item.name};
    _itemKeys.removeWhere((name, _) => !activeNames.contains(name));
    final pinUser = widget.metrics == _RailMetrics.desktop;
    final items = pinUser
        ? destinations.take(destinations.length - 1)
        : destinations;
    final mainItems = items.where((item) => !item.pinToBottom).toList();
    final bottomItems = items.where((item) => item.pinToBottom).toList();
    final groupCount =
        mainItems.skip(1).where((item) => item.startsGroup).length +
        (bottomItems.isEmpty ? 0 : 1);
    final footerRows = widget.onSettings == null
        ? 1.0
        : 2.0 -
              const Interval(
                0.4,
                1.0,
                curve: Curves.easeOutCubic,
              ).transform(widget.progress.clamp(0.0, 1.0));
    const listBottom = 4.0;
    const footerBottom = 12.0;
    final palette = Theme.of(context).colorScheme;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: ColoredBox(
        key: const ValueKey('side-bar'),
        color: palette.surface,
        child: SafeArea(
          right: false,
          child: FocusTraversalGroup(
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.biggest != _lastSize) {
                  _lastSize = constraints.biggest;
                  _scheduleSync(animate: false);
                }
                final rowHeight = widget.metrics.rowHeightFor(
                  availableHeight:
                      constraints.maxHeight -
                      groupCount * _RailMetrics.groupSpacing -
                      listBottom -
                      footerBottom,
                  rows: mainItems.length + bottomItems.length + footerRows,
                );
                return Stack(
                  key: _barKey,
                  fit: StackFit.expand,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          key: _scrollAreaKey,
                          child: SingleChildScrollView(
                            controller: _scroll,
                            padding: EdgeInsets.fromLTRB(
                              widget.metrics.horizontalPadding,
                              widget.metrics.listTop(rowHeight),
                              widget.metrics.horizontalPadding,
                              listBottom,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final (index, item)
                                    in mainItems.indexed) ...[
                                  if (index > 0 && item.startsGroup)
                                    const SizedBox(
                                      height: _RailMetrics.groupSpacing,
                                    ),
                                  _RailItem(
                                    destination: item,
                                    progress: widget.progress,
                                    metrics: widget.metrics,
                                    rowHeight: rowHeight,
                                    itemKey: _keyFor(item.name),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        for (final item in bottomItems)
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: widget.metrics.horizontalPadding,
                            ),
                            child: _RailItem(
                              destination: item,
                              progress: widget.progress,
                              metrics: widget.metrics,
                              rowHeight: rowHeight,
                              itemKey: _keyFor(item.name),
                            ),
                          ),
                        if (bottomItems.isNotEmpty)
                          const SizedBox(height: _RailMetrics.groupSpacing),
                        if (pinUser)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: footerBottom,
                            ),
                            child: _UserSettingsFooter(
                              rowHeight: rowHeight,
                              rows: footerRows,
                              user: destinations.last,
                              userKey: _keyFor(destinations.last.name),
                              onSettings: widget.onSettings,
                              progress: widget.progress,
                            ),
                          ),
                      ],
                    ),
                    if (_selectedName != null)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedBuilder(
                            animation:
                                _animating && _indicatorController != null
                                ? _indicatorController!
                                : kAlwaysCompleteAnimation,
                            builder: (context, _) {
                              final span = _currentSpan();
                              if (span == null) return const SizedBox.shrink();
                              final bar = DecoratedBox(
                                key: const ValueKey('nav-rail-indicator'),
                                decoration: ShapeDecoration(
                                  color: palette.primary,
                                  shape: smoothShape(2),
                                ),
                              );
                              final height = math.max(
                                2.0,
                                span.bottom - span.top,
                              );
                              final clip = _scrollClip;
                              if (!_animating &&
                                  span.inScroll &&
                                  clip != null) {
                                return Stack(
                                  children: [
                                    Positioned.fromRect(
                                      rect: clip,
                                      child: ClipRect(
                                        child: Stack(
                                          children: [
                                            Positioned(
                                              left: span.left - clip.left,
                                              top: span.top - clip.top,
                                              width:
                                                  _RailMetrics.indicatorWidth,
                                              height: height,
                                              child: bar,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                );
                              }
                              return Stack(
                                children: [
                                  Positioned(
                                    left: span.left,
                                    top: span.top,
                                    width: _RailMetrics.indicatorWidth,
                                    height: height,
                                    child: bar,
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _UserSettingsFooter extends StatelessWidget {
  const _UserSettingsFooter({
    required this.rowHeight,
    required this.rows,
    required this.user,
    required this.userKey,
    required this.onSettings,
    required this.progress,
  });

  final double rowHeight;
  final double rows;
  final _RailDestination user;
  final GlobalKey userKey;
  final VoidCallback? onSettings;
  final double progress;

  @override
  Widget build(BuildContext context) {
    const metrics = _RailMetrics.desktop;
    final open = onSettings;
    final expandedInner = metrics.expandedWidth - 2 * metrics.horizontalPadding;
    final account = _RailItem(
      destination: user,
      rowHeight: rowHeight,
      progress: progress,
      metrics: metrics,
      itemKey: userKey,
      expandedWidth: open == null
          ? expandedInner
          : expandedInner - metrics.itemHeight - 6,
    );
    if (open == null) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: metrics.horizontalPadding),
        child: account,
      );
    }
    final p = progress.clamp(0.0, 1.0);
    final settingsWidth = lerpDouble(metrics.iconWidth, metrics.itemHeight, p)!;
    final settings = _RailItem(
      destination: _RailDestination(
        'settings',
        tr('设置'),
        Icons.settings_outlined,
        open,
      ),
      progress: 0,
      metrics: metrics,
      rowHeight: rowHeight,
      rotateOnHover: true,
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: metrics.horizontalPadding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final innerWidth = constraints.maxWidth;
          final settingsLeft = math.max(0.0, innerWidth - settingsWidth);
          final accountWidth = math.max(
            metrics.iconWidth,
            innerWidth - settingsWidth - 6,
          );
          final footerHeight = rowHeight * rows;
          final settingsTop = footerHeight - rowHeight;
          return SizedBox(
            height: footerHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  top: 0,
                  width: math.min(innerWidth, accountWidth),
                  height: rowHeight,
                  child: account,
                ),
                Positioned(
                  left: settingsLeft,
                  top: settingsTop,
                  width: settingsWidth,
                  height: rowHeight,
                  child: settings,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

enum _RailMetrics {
  desktop(
    expandedWidth: 208,
    compactWidth: 72,
    itemHeight: 46,
    iconSize: 22,
    indicatorHeight: 18,
  ),
  tablet(
    expandedWidth: 88,
    compactWidth: 88,
    itemHeight: 64,
    iconSize: 26,
    indicatorHeight: 22,
  );

  const _RailMetrics({
    required this.expandedWidth,
    required this.compactWidth,
    required this.itemHeight,
    required this.iconSize,
    required this.indicatorHeight,
  });

  static const double itemGap = 3;
  static const double groupSpacing = 20 - itemGap * 2;
  static const double indicatorWidth = 3;

  final double expandedWidth;
  final double compactWidth;
  final double itemHeight;
  final double iconSize;
  final double indicatorHeight;

  double get horizontalPadding => this == tablet ? 8 : 12;
  double get iconWidth => compactWidth - 2 * horizontalPadding;
  static const _headerCenter =
      DesktopTokens.headerTop + DesktopTokens.headerHeight / 2;

  double listTop(double rowHeight) =>
      this == desktop ? _headerCenter - rowHeight / 2 : 26.0 - itemGap;

  double rowHeightFor({required double availableHeight, required double rows}) {
    final normal = itemHeight + itemGap * 2;
    if (this != desktop) return normal;
    final fitted = (availableHeight - _headerCenter) / (rows - 0.5);
    return fitted.clamp(42.0 + itemGap * 2, normal);
  }
}

class _RailItem extends StatefulWidget {
  const _RailItem({
    required this.rowHeight,
    required this.destination,
    required this.progress,
    required this.metrics,
    this.itemKey,
    this.expandedWidth,
    this.rotateOnHover = false,
  });

  final double rowHeight;
  final _RailDestination destination;
  final double progress;
  final _RailMetrics metrics;
  final GlobalKey? itemKey;
  final double? expandedWidth;
  final bool rotateOnHover;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final destination = widget.destination;
    final metrics = widget.metrics;
    final desktop = metrics == _RailMetrics.desktop;
    final selected = destination.selected;
    final theme = Theme.of(context);
    final palette = theme.colorScheme;
    final shape = smoothShape(AppRadius.item);
    final selectedColor = desktop
        ? palette.accentOn(palette.surface, dark: .12, light: .09)
        : palette.accentOn(palette.surface);
    final baseColor = selected ? selectedColor : selectedColor.withAlpha(0);
    final fillColor = !desktop
        ? baseColor
        : _pressed
        ? Color.alphaBlend(palette.onSurface.withValues(alpha: .12), baseColor)
        : _hovered
        ? Color.alphaBlend(palette.onSurface.withValues(alpha: .06), baseColor)
        : baseColor;
    final labelColor = selected
        ? palette.primary
        : desktop && !_hovered
        ? Color.lerp(palette.onSurface, palette.onSurfaceVariant, .5)!
        : palette.onSurface;
    final iconColor = selected
        ? palette.primary
        : desktop && _hovered
        ? Color.lerp(palette.onSurfaceVariant, palette.onSurface, .65)!
        : palette.onSurfaceVariant;
    final colorDuration = Motion.of(
      context,
      _pressed
          ? const Duration(milliseconds: 90)
          : const Duration(milliseconds: 170),
    );
    final pressDuration = Motion.of(context, const Duration(milliseconds: 90));
    final iconData = selected
        ? destination.selectedIcon ?? destination.icon
        : destination.icon;
    final hasDistinctIcon =
        destination.selectedIcon != null &&
        destination.selectedIcon != destination.icon;
    Widget iconWidget = TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: iconColor),
      duration: colorDuration,
      curve: Curves.easeOut,
      builder: (context, color, _) {
        final glyph = Icon(
          iconData,
          key: hasDistinctIcon ? ValueKey(selected) : null,
          color: color,
          size: metrics.iconSize,
        );
        if (!hasDistinctIcon) return glyph;
        return AnimatedSwitcher(
          duration: Motion.of(context, const Duration(milliseconds: 180)),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeOut,
          transitionBuilder: (child, animation) => ScaleTransition(
            scale: Tween(begin: 0.86, end: 1.0).animate(animation),
            child: FadeTransition(opacity: animation, child: child),
          ),
          child: glyph,
        );
      },
    );
    if (widget.rotateOnHover && desktop) {
      iconWidget = AnimatedRotation(
        turns: _hovered ? 0.125 : 0.0,
        duration: Motion.of(context, const Duration(milliseconds: 240)),
        curve: Curves.easeOutCubic,
        child: iconWidget,
      );
    }
    iconWidget = AnimatedScale(
      scale: _pressed ? 0.92 : 1.0,
      duration: pressDuration,
      curve: Curves.easeOutCubic,
      child: iconWidget,
    );
    final badge = destination.badge;
    final icon = badge == null
        ? iconWidget
        : _DownloadBadge(downloads: badge, child: iconWidget);
    final leading = desktop
        ? Center(child: icon)
        : Column(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 3,
            children: [
              icon,
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  destination.label,
                  maxLines: 1,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: iconColor,
                    height: 1.25,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          );
    final p = widget.progress.clamp(0.0, 1.0);
    final labelOpacity = const Interval(
      0.22,
      0.92,
      curve: Curves.easeOut,
    ).transform(p);
    final itemExpandedWidth =
        widget.expandedWidth ??
        (metrics.expandedWidth - 2 * metrics.horizontalPadding);
    final labelWidth = math.max(
      0.0,
      itemExpandedWidth - metrics.iconWidth - 12,
    );
    return Container(
      height: widget.rowHeight,
      padding: const EdgeInsets.symmetric(vertical: _RailMetrics.itemGap),
      child: Semantics(
        button: true,
        selected: selected,
        label: destination.label,
        onTap: destination.onTap,
        excludeSemantics: true,
        child: FocusRing(
          key: widget.itemKey,
          radius: AppRadius.item,
          child: AnimatedContainer(
            duration: colorDuration,
            curve: Curves.easeOutCubic,
            decoration: ShapeDecoration(color: fillColor, shape: shape),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('nav-${destination.name}'),
                onTap: destination.onTap,
                onHover: desktop
                    ? (value) {
                        if (_hovered != value) setState(() => _hovered = value);
                      }
                    : null,
                onHighlightChanged: (value) {
                  if (_pressed != value) setState(() => _pressed = value);
                },
                customBorder: shape,
                splashFactory: desktop ? NoSplash.splashFactory : null,
                overlayColor: desktop
                    ? const WidgetStatePropertyAll(Colors.transparent)
                    : null,
                child: ClipRect(
                  clipBehavior: p < 1 ? Clip.hardEdge : Clip.none,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: metrics.iconWidth,
                        child: TooltipVisibility(
                          visible: desktop && p < 0.5,
                          child: Tooltip(
                            message: destination.label,
                            excludeFromSemantics: true,
                            child: leading,
                          ),
                        ),
                      ),
                      if (labelOpacity > 0)
                        Positioned(
                          left: metrics.iconWidth,
                          top: 0,
                          bottom: 0,
                          width: labelWidth,
                          child: Opacity(
                            opacity: labelOpacity,
                            child: Transform.translate(
                              offset: Offset(-6 * (1 - labelOpacity), 0),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: AnimatedDefaultTextStyle(
                                  duration: colorDuration,
                                  curve: Curves.easeOut,
                                  style: theme.textTheme.labelLarge!.copyWith(
                                    color: labelColor,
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
      ),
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
