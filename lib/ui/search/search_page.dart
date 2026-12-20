import 'dart:async';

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
  DramaFeed? _results;
  bool _allSources = false;
  final _sourceFeeds = <String, DramaFeed>{};
  String _submitted = '';
  late String _tag = widget.tag.trim();
  String _category = CatalogCategory.all.id;
  List<String> _suggestions = const [];
  Timer? _debounce;
  int _suggestion = 0;
  bool _ready = false;
  late TextEditingValue _previousEdit;

  @override
  void initState() {
    super.initState();
    _previousEdit = _controller.value;
    _controller.addListener(_editingChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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

  @override
  void dispose() {
    _debounce?.cancel();
    _suggestion++;
    unawaited(_repository.cancelSuggestions());
    _disposeResults();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _forget(String query) {
    unawaited(HapticFeedback.selectionClick());
    unawaited(widget.store.forgetSearch(query).catchError((Object _) {}));
  }

  void _disposeResults() {
    _results?.dispose();
    _results = null;
    for (final feed in _sourceFeeds.values) {
      feed.dispose();
    }
    _sourceFeeds.clear();
  }

  void _setScope(bool all) {
    if (_allSources == all) return;
    setState(() => _allSources = all);
    final query = _controller.text.trim();
    if (query.isNotEmpty && query == _submitted) {
      _loadResults(query, _category);
    } else {
      _disposeResults();
      _submitted = '';
    }
  }

  void _loadResults(String query, String category) {
    _disposeResults();
    if (_allSources) {
      if (!widget.store.canBrowse) return;
      for (final site in widget.store.sources) {
        final catalog = SourceCatalog(_repository, site);
        final feed = DramaFeed(
          load: (page, _) {
            if (!widget.store.canBrowse ||
                !widget.store.allowsSource(site.id)) {
              return Future.value(CatalogPage(const []));
            }
            return catalog.search(query, page: page);
          },
        );
        _sourceFeeds[site.id] = feed;
        unawaited(feed.reload());
        feed.addListener(_sourceChanged);
      }
      return;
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
    )..addListener(() => setState(() {}));
    _results = results;
    unawaited(results.reload());
  }

  void _sourceChanged() => setState(() {});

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
    _loadResults(query, _category);
    setState(() {
      _submitted = query;
      _suggestions = const [];
    });
  }

  void _selectCategory(String id) {
    if (id == _category) return;
    _category = id;
    if (_submitted.isNotEmpty) {
      _loadResults(_submitted, id);
    }
    setState(() {});
  }

  void _clearTag() {
    setState(() => _tag = '');
    if (_controller.text.trim().isNotEmpty) {
      _submit(_controller.text);
    } else {
      _results?.dispose();
      setState(() {
        _results = null;
        _submitted = '';
      });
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
    final tabs = _allSources
        ? null
        : _tag.isEmpty
        ? _categoryTabs(context)
        : _tagFilter(context);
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
                            hint: tr('在 {0} 中搜索', [
                              _allSources ? tr('全部站源') : widget.source.name,
                            ]),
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
            ?tabs,
            Expanded(child: FadeSwitcher(child: _body(context))),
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
            Expanded(child: FadeSwitcher(child: _body(context))),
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
            ? FadeSwitcher(child: _body(context))
            : Column(
                children: [
                  tabs,
                  Expanded(child: FadeSwitcher(child: _body(context))),
                ],
              ),
      ),
    );
  }

  Widget _allResults() => ListenableBuilder(
    key: ValueKey(('all', _submitted)),
    listenable: widget.store,
    builder: (context, _) {
      final feeds = [
        if (widget.store.canBrowse)
          for (final site in widget.store.sources)
            if (_sourceFeeds[site.id] case final feed?) (site, feed),
      ];
      if (feeds.isEmpty) {
        return StatusView(title: tr('暂无可用站源'), icon: Icons.public_off_rounded);
      }
      if (feeds.every(
        (entry) =>
            entry.$2.items.isEmpty &&
            !entry.$2.loading &&
            entry.$2.error.isEmpty &&
            !entry.$2.hasMore,
      )) {
        return StatusView(
          title: tr('没有找到「{0}」', [_submitted]),
          message: tr('换个关键词试试'),
          icon: Icons.search_off_rounded,
        );
      }
      const inset = DesktopPageHeader.inset;
      return CustomScrollView(
        slivers: [
          for (final (site, feed) in feeds)
            if (feed.items.isNotEmpty ||
                feed.loading ||
                feed.error.isNotEmpty ||
                feed.hasMore) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(inset, 8, inset, 12),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          site.name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      if (feed.loading)
                        const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                    ],
                  ),
                ),
              ),
              if (feed.items.isNotEmpty)
                SliverPadding(
                  key: ValueKey(site.id),
                  padding: const EdgeInsets.symmetric(horizontal: inset),
                  sliver: DramaSliverGrid(
                    items: feed.items,
                    watchedOf: (drama) =>
                        widget.store.watched(drama.id) != null,
                    onOpen: _open,
                    onMore: (drama) =>
                        quickFollow(context, widget.store, drama),
                  ),
                ),
              if (feed.hasMore || feed.error.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: inset,
                    vertical: 8,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: feed.canLoadMore
                        ? Center(
                            child: DesktopToolbarButton(
                              onPressed: feed.loadMore,
                              child: Text(tr('加载更多结果')),
                            ),
                          )
                        : FeedFooter(feed: feed),
                  ),
                ),
            ],
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      );
    },
  );

  Widget _body(BuildContext context) {
    final television = AppScope.of(context).television;
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    if (_suggestions.isNotEmpty && _controller.text.trim() != _submitted) {
      return ListView(
        dragStartBehavior: AppScope.dragStartOf(context),
        key: const ValueKey('suggest'),
        padding: television
            ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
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
                leading: Icon(Icons.search_rounded, size: desktop ? 18 : null),
                title: Text(item),
                onTap: () => _submit(item),
              ),
            ),
        ],
      );
    }
    if (_allSources && _submitted.isNotEmpty) return _allResults();
    final results = _results;
    if (results == null) {
      return KeyedSubtree(
        key: const ValueKey('recent'),
        child: _recent(context),
      );
    }
    if (results.items.isEmpty) {
      if (results.loading) {
        return StatusView.loading(key: ValueKey('loading'), title: tr('正在搜索'));
      }
      if (results.error.isNotEmpty) {
        return StatusView(
          key: const ValueKey('error'),
          title: tr('搜索失败'),
          message: results.error,
          icon: Icons.cloud_off_rounded,
          action: tr('重试'),
          onAction: () => results.reload(),
        );
      }
      return StatusView(
        key: const ValueKey('empty'),
        title: _tag.isEmpty
            ? tr('没有找到「{0}」', [_submitted])
            : tr('没有找到标签为「{0}」的剧集', [_tag]),
        message: _tag.isEmpty ? tr('换个关键词试试') : tr('尝试其他标签或移除标签筛选'),
        icon: Icons.search_off_rounded,
        action: _tag.isNotEmpty && results.hasMore ? tr('继续查找') : null,
        onAction: _tag.isNotEmpty && results.hasMore ? results.loadMore : null,
      );
    }
    final inset = switch (AppScope.formFactorOf(context)) {
      FormFactor.window => DesktopPageHeader.inset,
      FormFactor.television => televisionInset,
      FormFactor.phone => 16.0,
      FormFactor.pad => 24.0,
    };
    return ListenableBuilder(
      key: ValueKey(('results', _submitted, _category, _tag)),
      listenable: widget.store,
      builder: (context, _) {
        final manual = _tag.isNotEmpty && _catalog.tagSearchLimited;
        final grid = CustomScrollView(
          dragStartBehavior: AppScope.dragStartOf(context),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                television ? 16 : 8,
                inset,
                0,
              ),
              sliver: DramaSliverGrid(
                items: results.items,
                watchedOf: (drama) => widget.store.watched(drama.id) != null,
                autofocus: television,
                onOpen: _open,
                onMore: (drama) => quickFollow(context, widget.store, drama),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                8,
                inset,
                television ? 27 : 16,
              ),
              sliver: SliverToBoxAdapter(
                child: manual && results.canLoadMore
                    ? Center(
                        child: TextButton(
                          onPressed: results.loadMore,
                          child: Text(tr('继续查找')),
                        ),
                      )
                    : FeedFooter(feed: results),
              ),
            ),
          ],
        );
        return manual ? grid : AutoLoadMore(feed: results, child: grid);
      },
    );
  }

  Widget _recent(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final recent = widget.store.recentSearches;
      return FadeSwitcher(child: _recentContent(context, recent));
    },
  );

  Widget _recentContent(BuildContext context, List<String> recent) {
    if (recent.isEmpty) {
      return StatusView(
        key: const ValueKey('empty'),
        title: tr('在 {0} 中搜索', [_allSources ? tr('全部站源') : widget.source.name]),
        message: tr('输入剧名或关键词'),
        icon: Icons.search_rounded,
      );
    }
    final theme = Theme.of(context);
    final desktop = AppScope.formFactorOf(context) == FormFactor.window;
    void clear() =>
        unawaited(widget.store.clearRecentSearches().catchError((Object _) {}));
    return ListView(
      dragStartBehavior: AppScope.dragStartOf(context),
      key: const ValueKey('recent'),
      padding: AppScope.of(context).television
          ? const EdgeInsets.fromLTRB(televisionInset, 8, televisionInset, 27)
          : desktop
          ? const EdgeInsets.fromLTRB(32, 8, 32, 24)
          : const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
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
                radius: 999,
                child: TextButton(onPressed: clear, child: Text(tr('清空'))),
              ),
          ],
        ),
        const SizedBox(height: 8),
        AnimatedSize(
          duration: Motion.of(context, Motion.medium),
          curve: Motion.enter,
          alignment: Alignment.topLeft,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final query in recent)
                FocusRing(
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
            ],
          ),
        ),
      ],
    );
  }
}
