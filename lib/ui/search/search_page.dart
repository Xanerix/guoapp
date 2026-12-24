import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
import '../widgets/desktop_page_header.dart';
import '../widgets/category_tabs.dart';
import '../widgets/choice_panel.dart';
import '../widgets/drama_grid.dart';
import '../widgets/follow_button.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/search_field.dart';
import '../widgets/status_view.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.source,
    this.query = '',
    this.tag = '',
    this.seed,
  });
  final LocalStore store;
  final SourceSite source;
  final String query;
  final String tag;
  final Drama? seed;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final _controller = TextEditingController(
    text: widget.tag.trim().isEmpty ? widget.query : widget.tag.trim(),
  );
  final _focus = FocusNode();
  final _resultsScroll = ScrollController();
  late final _translationListenable = Listenable.merge([
    contentTranslation.active,
    contentTranslation.revision,
  ]);
  late final List<CatalogCategory> _categories =
      widget.source.searchCategories.isEmpty
      ? const []
      : [CatalogCategory.all, ...widget.source.searchCategories];
  late AppRepository _repository;
  late SourceCatalog _catalog;
  final _categoryFeeds = <String, DramaFeed>{};
  bool _allSources = false;
  final _sourceFeeds = <String, DramaFeed>{};
  String _submitted = '';
  String _primaryHeaderName = '';
  late String _tag = widget.tag.trim();
  String _category = CatalogCategory.all.id;
  List<String> _suggestions = const [];
  Timer? _debounce;
  int _suggestion = 0;
  bool _ready = false;
  late TextEditingValue _previousEdit;
  ValueListenable<int>? _shellEntrance;
  int _lastShellEntrance = 0;
  int _entranceEpoch = 0;

  String get _singleKey => _tag.isEmpty ? _category : 'tag:$_tag';
  DramaFeed? get _results => _categoryFeeds[_singleKey];

  @override
  void initState() {
    super.initState();
    _previousEdit = _controller.value;
    _controller.addListener(_editingChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final entrance = TabEntrance.maybeOf(context);
    if (entrance != _shellEntrance) {
      _shellEntrance?.removeListener(_onShellEntrance);
      _shellEntrance = entrance;
      _lastShellEntrance = entrance?.value ?? 0;
      entrance?.addListener(_onShellEntrance);
    }
    if (_ready) {
      if (_allSources && AppScope.formFactorOf(context) != FormFactor.window) {
        _setScope(false);
      }
      return;
    }
    _ready = true;
    _repository = AppScope.of(context).repository;
    _catalog = SourceCatalog(_repository, widget.source);
    if (widget.seed case final seed?) _catalog.remember([seed]);
    final query = _tag.isEmpty ? widget.query : _tag;
    if (query.trim().isNotEmpty) _submit(query);
  }

  void _onShellEntrance() {
    final next = _shellEntrance?.value ?? 0;
    if (next == _lastShellEntrance) return;
    _lastShellEntrance = next;
    if (mounted) setState(() => _entranceEpoch++);
  }

  @override
  void dispose() {
    _shellEntrance?.removeListener(_onShellEntrance);
    _debounce?.cancel();
    _suggestion++;
    unawaited(_repository.cancelSuggestions());
    _disposeResults();
    _resultsScroll.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _forget(String query) {
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  void _disposeResults() {
    final feeds = <DramaFeed>{..._categoryFeeds.values, ..._sourceFeeds.values};
    _categoryFeeds.clear();
    _sourceFeeds.clear();
    for (final feed in feeds) {
      feed.dispose();
    }
  }

  DramaFeed? _primaryFeed() {
    if (!_allSources) return _results;
    if (!widget.store.canBrowse) return null;
    for (final site in widget.store.sources) {
      if (_sourceFeeds[site.id] case final feed?) return feed;
    }
    return null;
  }

  void _setScope(bool all) {
    if (_allSources == all) return;
    final previous = _primaryFeed();
    setState(() => _allSources = all);
    final query = _controller.text.trim();
    if (query.isNotEmpty && query == _submitted) {
      _ensureResults(query, _category);
      if (_primaryFeed() != previous &&
          _resultsScroll.hasClients &&
          _resultsScroll.offset > 0) {
        _resultsScroll.jumpTo(0);
      }
    } else {
      _disposeResults();
      _submitted = '';
    }
  }

  void _ensureResults(String query, String category) {
    if (_allSources) {
      if (!widget.store.canBrowse) return;
      for (final site in widget.store.sources) {
        final existing = _sourceFeeds[site.id];
        if (existing != null) {
          if (existing.items.isEmpty &&
              !existing.loading &&
              existing.error.isNotEmpty) {
            unawaited(existing.reload());
          }
          continue;
        }
        if (site.id == widget.source.id &&
            _tag.isEmpty &&
            widget.store.allowsSource(site.id)) {
          if (_categoryFeeds[CatalogCategory.all.id] case final shared?) {
            _sourceFeeds[site.id] = shared;
            if (shared.items.isEmpty &&
                !shared.loading &&
                shared.error.isNotEmpty) {
              unawaited(shared.reload());
            }
            continue;
          }
        }
        final catalog = SourceCatalog(_repository, site);
        final feed = DramaFeed(
          load: (page, _) {
            if (!widget.store.canBrowse ||
                !widget.store.allowsSource(site.id)) {
              return Future.value(CatalogPage(const []));
            }
            return catalog.search(query, page: page);
          },
        )..addListener(_feedChanged);
        _sourceFeeds[site.id] = feed;
        unawaited(feed.reload());
      }
      return;
    }
    final key = _singleKey;
    final existing = _categoryFeeds[key];
    if (existing != null) {
      if (existing.items.isEmpty &&
          !existing.loading &&
          existing.error.isNotEmpty) {
        unawaited(existing.reload());
      }
      return;
    }
    if (_tag.isEmpty && category == CatalogCategory.all.id) {
      if (_sourceFeeds[widget.source.id] case final shared?) {
        _categoryFeeds[key] = shared;
        if (shared.items.isEmpty &&
            !shared.loading &&
            shared.error.isNotEmpty) {
          unawaited(shared.reload());
        }
        return;
      }
    }
    final tag = _tag;
    late final DramaFeed results;
    results = DramaFeed(
      load: (page, _) => tag.isEmpty
          ? _catalog.search(query, page: page, category: category)
          : _catalog.searchTag(
              tag,
              page: page,
              isCurrent: () =>
                  mounted && _results == results && widget.store.canBrowse,
            ),
    )..addListener(_feedChanged);
    _categoryFeeds[key] = results;
    unawaited(results.reload());
  }

  void _feedChanged() {
    if (mounted) setState(() {});
  }

  void _submit(String text) {
    final query = text.trim();
    if (query.isEmpty) return;
    if (_tag.isNotEmpty && query != _tag) _tag = '';
    _controller.text = query;
    _focus.unfocus();
    _debounce?.cancel();
    _suggestion++;
    final privateSearch =
        _allSources &&
        widget.store.sources.any((site) => widget.store.isIncognito(site.id));
    if (_tag.isEmpty && !privateSearch) {
      unawaited(
        widget.store
            .rememberSearch(query, source: widget.source.id)
            .catchError((Object _) {}),
      );
    }
    _disposeResults();
    _submitted = query;
    _suggestions = const [];
    _ensureResults(query, _category);
    setState(() {});
  }

  void _selectCategory(String id) {
    if (id == _category) return;
    _category = id;
    if (_submitted.isNotEmpty) {
      _ensureResults(_submitted, id);
      if (_resultsScroll.hasClients && _resultsScroll.offset > 0) {
        _resultsScroll.jumpTo(0);
      }
    }
    setState(() {});
  }

  void _clearTag() {
    setState(() => _tag = '');
    if (_controller.text.trim().isNotEmpty) {
      _submit(_controller.text);
    } else {
      _disposeResults();
      setState(() => _submitted = '');
    }
  }

  Widget _tagFilter(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: switch (AppScope.formFactorOf(context)) {
        FormFactor.window => DesktopPageHeader.inset,
        FormFactor.television => televisionInset,
        _ => 16,
      },
      vertical: 8,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            InputChip(
              label: Text(tr('标签：{0}', [_tag])),
              onDeleted: _clearTag,
              deleteButtonTooltipMessage: tr('移除标签筛选'),
            ),
            Text(tr('在 {0} 中查找相同标签', [widget.source.name])),
          ],
        ),
        if (_catalog.tagSearchLimited)
          Text(
            tr('当前显示已加载内容中的同标签剧集'),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    ),
  );

  String _categoryName(CatalogCategory tab) =>
      tab.id == CatalogCategory.all.id ? tr(tab.name) : tab.name;

  String _categoryLabel(CatalogCategory tab) {
    final name = _categoryName(tab);
    final english = contentTranslation.active.value
        ? contentTranslation.lookup(name)
        : null;
    return english == null ? name : '$name · $english';
  }

  Future<void> _pickCategory(BuildContext anchor) async {
    final value = await showChoicePanel<String>(
      context: anchor,
      title: tr('全部分类'),
      options: [
        for (final tab in _categories)
          ChoiceOption(
            tab.id,
            _categoryName(tab),
            translate: contentTranslation.active.value
                ? _categoryName(tab)
                : null,
          ),
      ],
      selected: _category,
      grid: ChoiceGrid.categories,
    );
    if (value != null) _selectCategory(value);
  }

  Widget? _categoryTabs(BuildContext context) {
    if (_categories.isEmpty) return null;
    final form = AppScope.formFactorOf(context);
    final inset = switch (form) {
      FormFactor.phone => 0.0,
      FormFactor.pad => 24.0,
      FormFactor.window => DesktopPageHeader.inset,
      FormFactor.television => televisionInset,
    };
    return ListenableBuilder(
      listenable: _translationListenable,
      builder: (context, _) => Padding(
        padding: EdgeInsets.symmetric(horizontal: inset),
        child: CategoryTabs<String>(
          options: [
            for (final tab in _categories)
              ChoiceOption(tab.id, _categoryLabel(tab)),
          ],
          selected: _category,
          onSelected: _selectCategory,
          onShowAll: _pickCategory,
        ),
      ),
    );
  }

  void _editingChanged() {
    final previous = _previousEdit;
    final value = _controller.value;
    _previousEdit = value;
    if (previous.text == value.text &&
        previous.composing.isCollapsed == value.composing.isCollapsed) {
      return;
    }
    _debounce?.cancel();
    final generation = ++_suggestion;
    final query = value.text.trim();
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final clear = desktop && query.isEmpty && value.composing.isCollapsed;
    if (clear) _disposeResults();
    if (desktop || _suggestions.isNotEmpty) {
      setState(() {
        _suggestions = const [];
        if (clear) {
          _submitted = '';
          _tag = '';
        }
      });
    }
    if (!value.composing.isCollapsed ||
        !widget.source.searchSuggestions ||
        query.isEmpty ||
        query == _tag) {
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      try {
        final items = await _repository.suggestions(widget.source.id, query);
        if (mounted && generation == _suggestion) {
          setState(() => _suggestions = items);
        }
      } catch (_) {}
    });
  }

  void _open(Drama drama) => openDramaDetail(context, widget.store, drama);

  Widget _desktop(BuildContext context) {
    final root = ModalRoute.settingsOf(context)?.name == 'search';
    final categoryTabs = _tag.isEmpty ? _categoryTabs(context) : null;
    final tagFilter = _tag.isNotEmpty && !_allSources
        ? _tagFilter(context)
        : null;
    final scopeTarget = _allSources ? tr('全部站源') : widget.source.name;
    final searchTemplate = tr('在 {0} 中搜索');
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DesktopTokens.pageInset,
                DesktopTokens.headerTop,
                DesktopTokens.pageInset,
                DesktopTokens.gap,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: DesktopTokens.headerHeight,
                ),
                child: Row(
                  spacing: 12,
                  children: [
                    if (!root) const BackButton(),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: DesktopTokens.searchMaxWidth,
                          ),
                          child: DesktopSearchField(
                            controller: _controller,
                            focusNode: _focus,
                            autofocus:
                                widget.tag.isEmpty && widget.query.isEmpty,
                            hint: tr('在 {0} 中搜索', [scopeTarget]),
                            hintWidget: SlotText(
                              template: searchTemplate,
                              value: scopeTarget,
                              order: _allSources ? 1 : 0,
                            ),
                            onSubmitted: _submit,
                          ),
                        ),
                      ),
                    ),
                    if (_tag.isEmpty)
                      DesktopSegmentedControl(
                        inset: 0,
                        top: 0,
                        keyPrefix: 'search-scope',
                        options: {'current': tr('当前站源'), 'all': tr('全部站源')},
                        selected: _allSources ? 'all' : 'current',
                        onSelected: (id) => _setScope(id == 'all'),
                      ),
                  ],
                ),
              ),
            ),
            if (categoryTabs != null)
              StaggeredEntrance(
                trigger: _entranceEpoch,
                wave: 0,
                offsetY: 12,
                child: CollapsibleBar(
                  visible: !_allSources,
                  child: categoryTabs,
                ),
              ),
            ?tagFilter,
            Expanded(child: _bodySwitcher(context)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      return _desktop(context);
    }
    final field = SearchField(
      hint: tr('在 {0} 中搜索', [widget.source.name]),
      controller: _controller,
      focusNode: _focus,
      autofocus: _tag.isEmpty && widget.query.isEmpty,
      onSubmitted: _submit,
      letterKeyboard: widget.store.televisionKeyboard,
      matches: widget.source.searchSuggestions
          ? (query) => _repository.suggestions(widget.source.id, query)
          : null,
    );
    final tabs = _tag.isEmpty ? _categoryTabs(context) : _tagFilter(context);
    if (AppScope.of(context).television) {
      return Scaffold(
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                televisionInset,
                27,
                televisionInset,
                0,
              ),
              child: field,
            ),
            if (tabs != null) ...[const SizedBox(height: 8), tabs],
            Expanded(child: _bodySwitcher(context)),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(padding: const EdgeInsets.only(right: 16), child: field),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: tabs == null
            ? _bodySwitcher(context)
            : Column(
                children: [
                  tabs,
                  Expanded(child: _bodySwitcher(context)),
                ],
              ),
      ),
    );
  }

  Widget _bodySwitcher(BuildContext context) {
    final (child, fadeEnter) = _body(context);
    return FadeSwitcher(
      duration: const Duration(milliseconds: 180),
      fadeEnter: fadeEnter,
      child: child,
    );
  }

  Widget _sourceHeader(
    BuildContext context, {
    required String name,
    required bool visible,
    required bool loading,
    required int wave,
    required bool animateInitial,
  }) => CollapsibleBar(
    visible: visible,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(
        DesktopPageHeader.inset,
        8,
        DesktopPageHeader.inset,
        12,
      ),
      child: StaggeredEntrance(
        animateInitial: animateInitial,
        trigger: _entranceEpoch,
        wave: wave,
        offsetY: 14,
        child: Row(
          children: [
            Expanded(
              child: Text(name, style: Theme.of(context).textTheme.titleMedium),
            ),
            FadeSwitcher(
              duration: Motion.short,
              child: loading
                  ? const SizedBox.square(
                      key: ValueKey(true),
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const SizedBox.square(key: ValueKey(false), dimension: 16),
            ),
          ],
        ),
      ),
    ),
  );

  (Widget, bool) _body(BuildContext context) {
    final television = AppScope.of(context).television;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    if (_suggestions.isNotEmpty && _controller.text.trim() != _submitted) {
      return (
        ListView(
          dragStartBehavior: AppScope.dragStartOf(context),
          key: const ValueKey('suggest'),
          padding: television
              ? const EdgeInsets.fromLTRB(
                  televisionInset,
                  8,
                  televisionInset,
                  27,
                )
              : EdgeInsets.symmetric(
                  horizontal: desktop ? DesktopPageHeader.inset : 0,
                  vertical: 8,
                ),
          children: [
            for (final (index, item) in _suggestions.indexed)
              TileFocus(
                key: ValueKey(index),
                builder: (focusNode) => ListTile(
                  focusNode: focusNode,
                  dense: desktop,
                  shape: desktop ? smoothShape(9) : null,
                  contentPadding: desktop
                      ? const EdgeInsets.symmetric(horizontal: 10)
                      : null,
                  leading: Icon(
                    Icons.search_rounded,
                    size: desktop ? 18 : null,
                  ),
                  title: Text(item),
                  onTap: () => _submit(item),
                ),
              ),
          ],
        ),
        true,
      );
    }
    if (_submitted.isEmpty || (!_allSources && _results == null)) {
      return (
        KeyedSubtree(key: const ValueKey('recent'), child: _recent(context)),
        false,
      );
    }
    final single = _results;
    final fadeEnter = !_allSources && (single == null || single.items.isEmpty);
    return (_resultsView(context), fadeEnter);
  }

  Widget _resultsView(BuildContext context) {
    final television = AppScope.of(context).television;
    final inset = switch (AppScope.formFactorOf(context)) {
      FormFactor.window => DesktopPageHeader.inset,
      FormFactor.television => televisionInset,
      FormFactor.phone => 16.0,
      FormFactor.pad => 24.0,
    };
    final top = television ? 16.0 : 8.0;
    return ListenableBuilder(
      key: ValueKey(('results', _submitted, _tag)),
      listenable: widget.store,
      builder: (context, _) {
        final single = _results;
        final manual =
            !_allSources && _tag.isNotEmpty && _catalog.tagSearchLimited;
        final allFeeds = [
          if (_allSources && widget.store.canBrowse)
            for (final site in widget.store.sources)
              if (_sourceFeeds[site.id] case final feed?) (site, feed),
        ];
        final allEmpty =
            _allSources &&
            allFeeds.isNotEmpty &&
            allFeeds.every(
              (entry) =>
                  entry.$2.items.isEmpty &&
                  !entry.$2.loading &&
                  entry.$2.error.isEmpty &&
                  !entry.$2.hasMore,
            );
        final firstAll = allFeeds.isNotEmpty ? allFeeds.first : null;
        if (firstAll != null) _primaryHeaderName = firstAll.$1.name;
        final primaryFeed = _allSources ? firstAll?.$2 : single;
        final primaryHasItems =
            !allEmpty && primaryFeed != null && primaryFeed.items.isNotEmpty;
        final primaryActive =
            _allSources &&
            !allEmpty &&
            firstAll != null &&
            (firstAll.$2.items.isNotEmpty ||
                firstAll.$2.loading ||
                firstAll.$2.error.isNotEmpty ||
                firstAll.$2.hasMore);

        Widget? primaryStatus;
        Widget? primaryStatusSliver;
        if (!primaryHasItems) {
          if (_allSources) {
            if (allFeeds.isEmpty) {
              primaryStatus = StatusView(
                key: const ValueKey('all-no-source'),
                title: tr('暂无可用站源'),
                icon: Icons.public_off_rounded,
              );
            } else if (allEmpty) {
              primaryStatus = StatusView(
                key: const ValueKey('all-empty'),
                title: tr('没有找到「{0}」', [_submitted]),
                message: tr('换个关键词试试'),
                icon: Icons.search_off_rounded,
              );
            } else {
              primaryStatusSliver = SliverToBoxAdapter(
                child: CollapsibleBar(
                  visible: firstAll!.$2.loading,
                  child: StaggeredEntrance(
                    animateInitial: _allSources,
                    trigger: _entranceEpoch,
                    wave: 1,
                    offsetY: 14,
                    child: DramaGridSkeleton(
                      maxRows: 1,
                      padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
                    ),
                  ),
                ),
              );
            }
          } else if (single != null) {
            primaryStatus = single.loading
                ? DramaGridSkeleton(
                    key: const ValueKey('skeleton'),
                    padding: EdgeInsets.fromLTRB(
                      inset,
                      0,
                      inset,
                      television ? 27 : 24,
                    ),
                  )
                : single.error.isNotEmpty
                ? StatusView(
                    key: const ValueKey('error'),
                    title: tr('搜索失败'),
                    message: single.error,
                    icon: Icons.cloud_off_rounded,
                    action: tr('重试'),
                    onAction: () => single.reload(),
                  )
                : StatusView(
                    key: const ValueKey('empty'),
                    title: _tag.isEmpty
                        ? tr('没有找到「{0}」', [_submitted])
                        : tr('没有找到标签为「{0}」的剧集', [_tag]),
                    message: _tag.isEmpty ? tr('换个关键词试试') : tr('尝试其他标签或移除标签筛选'),
                    icon: Icons.search_off_rounded,
                    action: _tag.isNotEmpty && single.hasMore
                        ? tr('继续查找')
                        : null,
                    onAction: _tag.isNotEmpty && single.hasMore
                        ? single.loadMore
                        : null,
                  );
          }
        }

        final primaryBottom = _allSources
            ? ((primaryFeed?.hasMore ?? false) ||
                      (primaryFeed?.error.isNotEmpty ?? false)
                  ? 0.0
                  : 12.0)
            : 0.0;

        return AutoLoadMore(
          feed: (!_allSources && !manual) ? single : null,
          child: CustomScrollView(
            controller: _resultsScroll,
            dragStartBehavior: AppScope.dragStartOf(context),
            slivers: [
              SliverToBoxAdapter(
                key: const ValueKey('single-top-gap'),
                child: CollapsibleBar(
                  visible: !_allSources,
                  child: SizedBox(height: top),
                ),
              ),
              SliverToBoxAdapter(
                key: const ValueKey('primary-header'),
                child: _sourceHeader(
                  context,
                  name: _primaryHeaderName.isEmpty
                      ? widget.source.name
                      : _primaryHeaderName,
                  visible: primaryActive,
                  loading: firstAll?.$2.loading ?? false,
                  wave: 0,
                  animateInitial: _allSources,
                ),
              ),
              SliverRevealSwitcher(
                key: const ValueKey('primary-body'),
                status: primaryStatus,
                statusSliver: primaryStatusSliver,
                gridSliver: primaryHasItems
                    ? SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          inset,
                          0,
                          inset,
                          primaryBottom,
                        ),
                        sliver: DramaSliverGrid(
                          key: const ValueKey('primary-grid'),
                          items: primaryFeed.items,
                          watchedOf: (drama) =>
                              widget.store.watched(drama.id) != null,
                          autofocus: !_allSources && television,
                          stagger: true,
                          entranceEpoch: _entranceEpoch,
                          onOpen: _open,
                          onMore: (drama) =>
                              quickFollow(context, widget.store, drama),
                        ),
                      )
                    : null,
              ),
              if (!_allSources && primaryHasItems && single != null)
                SliverPadding(
                  key: const ValueKey('single-footer'),
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    8,
                    inset,
                    television ? 27 : 16,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: manual && single.canLoadMore
                        ? Center(
                            child: TextButton(
                              onPressed: single.loadMore,
                              child: Text(tr('继续查找')),
                            ),
                          )
                        : FeedFooter(feed: single),
                  ),
                ),
              if (_allSources &&
                  !allEmpty &&
                  firstAll != null &&
                  (firstAll.$2.hasMore || firstAll.$2.error.isNotEmpty))
                SliverPadding(
                  key: const ValueKey('primary-all-footer'),
                  padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
                  sliver: SliverToBoxAdapter(
                    child: firstAll.$2.canLoadMore
                        ? Center(
                            child: DesktopToolbarButton(
                              onPressed: firstAll.$2.loadMore,
                              child: Text(tr('加载更多结果')),
                            ),
                          )
                        : FeedFooter(feed: firstAll.$2),
                  ),
                ),
              if (_allSources && !allEmpty)
                for (var index = 1; index < allFeeds.length; index++) ...[
                  SliverToBoxAdapter(
                    key: ValueKey(('all-header', allFeeds[index].$1.id)),
                    child: _sourceHeader(
                      context,
                      name: allFeeds[index].$1.name,
                      visible:
                          allFeeds[index].$2.items.isNotEmpty ||
                          allFeeds[index].$2.loading ||
                          allFeeds[index].$2.error.isNotEmpty ||
                          allFeeds[index].$2.hasMore,
                      loading: allFeeds[index].$2.loading,
                      wave: index.clamp(0, 4),
                      animateInitial: true,
                    ),
                  ),
                  SliverRevealSwitcher(
                    key: ValueKey(('all-body', allFeeds[index].$1.id)),
                    statusSliver: allFeeds[index].$2.items.isEmpty
                        ? SliverToBoxAdapter(
                            child: CollapsibleBar(
                              visible: allFeeds[index].$2.loading,
                              child: StaggeredEntrance(
                                trigger: _entranceEpoch,
                                wave: (index + 1).clamp(0, 5),
                                offsetY: 14,
                                child: DramaGridSkeleton(
                                  maxRows: 1,
                                  padding: EdgeInsets.fromLTRB(
                                    inset,
                                    0,
                                    inset,
                                    12,
                                  ),
                                ),
                              ),
                            ),
                          )
                        : null,
                    gridSliver: allFeeds[index].$2.items.isNotEmpty
                        ? SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              inset,
                              0,
                              inset,
                              allFeeds[index].$2.hasMore ||
                                      allFeeds[index].$2.error.isNotEmpty
                                  ? 0
                                  : 12,
                            ),
                            sliver: DramaSliverGrid(
                              items: allFeeds[index].$2.items,
                              watchedOf: (drama) =>
                                  widget.store.watched(drama.id) != null,
                              stagger: true,
                              entranceEpoch: _entranceEpoch,
                              onOpen: _open,
                              onMore: (drama) =>
                                  quickFollow(context, widget.store, drama),
                            ),
                          )
                        : null,
                  ),
                  if (allFeeds[index].$2.hasMore ||
                      allFeeds[index].$2.error.isNotEmpty)
                    SliverPadding(
                      key: ValueKey(('all-footer', allFeeds[index].$1.id)),
                      padding: EdgeInsets.symmetric(
                        horizontal: inset,
                        vertical: 8,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: allFeeds[index].$2.canLoadMore
                            ? Center(
                                child: DesktopToolbarButton(
                                  onPressed: allFeeds[index].$2.loadMore,
                                  child: Text(tr('加载更多结果')),
                                ),
                              )
                            : FeedFooter(feed: allFeeds[index].$2),
                      ),
                    ),
                ],
              if (_allSources && !allEmpty && allFeeds.isNotEmpty)
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ),
        );
      },
    );
  }

  Widget _recent(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final recent = widget.store.recentSearches;
      return StaggerScope(
        trigger: _entranceEpoch,
        followEntrance: false,
        maxWave: 3,
        offsetY: 14,
        child: FadeSwitcher(child: _recentContent(context, recent)),
      );
    },
  );

  Widget _recentContent(BuildContext context, List<String> recent) {
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    final hasTabs =
        desktop && !_allSources && _tag.isEmpty && _categories.isNotEmpty;
    final baseWave = hasTabs ? 1 : 0;
    if (recent.isEmpty) {
      final scopeTarget = _allSources ? tr('全部站源') : widget.source.name;
      return StaggerWave(
        key: const ValueKey('empty'),
        wave: baseWave,
        child: StatusView(
          title: tr('在 {0} 中搜索', [scopeTarget]),
          titleWidget: desktop
              ? SlotText(
                  template: tr('在 {0} 中搜索'),
                  value: scopeTarget,
                  order: _allSources ? 1 : 0,
                  textAlign: TextAlign.center,
                )
              : null,
          message: tr('输入剧名或关键词'),
          icon: Icons.search_rounded,
        ),
      );
    }
    final theme = Theme.of(context);
    void clear() =>
        unawaited(widget.store.clearRecentSearches().catchError((Object _) {}));
    final sizeDuration = Motion.of(context, Motion.medium);
    final chips = ListMotion(
      ids: recent,
      filter: widget.store.profile.id,
      builder: (changes) => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final query in recent)
            changes.item(
              FocusRing(
                key: ValueKey(query),
                radius: 8,
                child: GestureDetector(
                  onLongPress: () => _forget(query),
                  onSecondaryTap: () => _forget(query),
                  child: ActionChip(
                    shape: desktop ? smoothShape(9) : null,
                    side: desktop ? BorderSide.none : null,
                    backgroundColor: desktop
                        ? theme.colorScheme.surfaceContainer
                        : null,
                    avatar: const Icon(Icons.history_rounded, size: 16),
                    label: Text(query),
                    onPressed: () => _submit(query),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return ListView(
      dragStartBehavior: AppScope.dragStartOf(context),
      key: const ValueKey('recent'),
      padding: AppScope.of(context).television
          ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
          : desktop
          ? const EdgeInsets.fromLTRB(32, 8, 32, 24)
          : const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        StaggerWave(
          wave: baseWave,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  tr('最近搜索'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (desktop)
                DesktopToolbarButton(onPressed: clear, child: Text(tr('清空')))
              else
                FocusRing(
                  child: TextButton(onPressed: clear, child: Text(tr('清空'))),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        StaggerWave(
          wave: baseWave + 1,
          child: sizeDuration == Duration.zero
              ? chips
              : AnimatedSize(
                  duration: sizeDuration,
                  curve: Motion.enter,
                  alignment: Alignment.topLeft,
                  child: chips,
                ),
        ),
      ],
    );
  }
}
