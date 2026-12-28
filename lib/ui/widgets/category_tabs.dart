import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import 'bar_button.dart';
import 'choice_panel.dart';
import 'desktop_page_header.dart';
import 'focus_ring.dart';

class CategoryTabs<T extends Object> extends StatefulWidget {
  const CategoryTabs({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.startInset = 0,
    this.secondary = false,
    this.onShowAll,
    this.pager,
  });
  static const phoneHeight = 48.0;
  final List<ChoiceOption<T>> options;
  final double startInset;
  final bool secondary;
  final T selected;
  final PageController? pager;
  final ValueChanged<T> onSelected;
  final void Function(BuildContext anchor)? onShowAll;

  @override
  State<CategoryTabs<T>> createState() => _CategoryTabsState<T>();
}

class _CategoryTabsState<T extends Object> extends State<CategoryTabs<T>> {
  final _scroll = ScrollController();
  final _keys = <T, GlobalKey>{};
  final _row = GlobalKey();
  BuildContext? _selectedSegment;
  bool _overflows = false;

  @override
  void initState() {
    super.initState();
    widget.pager?.addListener(_followPage);
    if (widget.secondary &&
        widget.options.firstOrNull?.value != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void didUpdateWidget(covariant CategoryTabs<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pager != widget.pager) {
      oldWidget.pager?.removeListener(_followPage);
      widget.pager?.addListener(_followPage);
    }
    if (oldWidget.selected != widget.selected && widget.pager == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    widget.pager?.removeListener(_followPage);
    _scroll.dispose();
    super.dispose();
  }

  void _followPage() {
    final page = _pageOf(widget.pager);
    if (page == null || widget.options.isEmpty || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions || position.maxScrollExtent <= 0) return;

    double? offsetFor(int index) {
      final tab = _keys[widget.options[index].value]?.currentContext
          ?.findRenderObject();
      if (tab is! RenderBox || !tab.hasSize) return null;
      return RenderAbstractViewport.of(tab)
          .getOffsetToReveal(tab, .5)
          .offset
          .clamp(position.minScrollExtent, position.maxScrollExtent);
    }

    final value = page.clamp(0.0, widget.options.length - 1.0);
    final low = value.floor();
    final from = offsetFor(low);
    if (from == null) return;
    final to = value == low ? from : offsetFor(low + 1) ?? from;
    final offset = from + (to - from) * (value - low);
    if ((position.pixels - offset).abs() > .01) _scroll.jumpTo(offset);
  }

  void _reveal() {
    if (!mounted) return;
    final target = _selectedSegment ?? _keys[widget.selected]?.currentContext;
    if (target == null || !target.mounted) return;
    Scrollable.ensureVisible(target, alignment: 0.5);
  }

  bool _metricsChanged(ScrollMetricsNotification notification) {
    final overflows = notification.metrics.maxScrollExtent > 0;
    if (overflows != _overflows) setState(() => _overflows = overflows);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final form = AppScope.formFactorOf(context);
    final colors = Theme.of(context).colorScheme;
    final (height, fontSize, padding, fade) = switch (form) {
      FormFactor.phone => (CategoryTabs.phoneHeight, 16.0, 12.0, 26.0),
      FormFactor.pad || FormFactor.window => (48.0, 15.0, 14.0, 32.0),
      FormFactor.television => (44.0, 16.0, 16.0, 48.0),
    };
    final television = form == FormFactor.television;
    final desktop = form == FormFactor.window;
    _selectedSegment = null;
    _keys.removeWhere(
      (value, _) =>
          desktop || !widget.options.any((option) => option.value == value),
    );
    final tabKeys = [
      if (!desktop)
        for (final option in widget.options)
          _keys.putIfAbsent(option.value, GlobalKey.new),
    ];
    final selected = widget.options.indexWhere(
      (o) => o.value == widget.selected,
    );
    final showAll = switch (widget.onShowAll) {
      final onShowAll? when _overflows => Padding(
        padding: EdgeInsets.only(right: television ? 10 : 0),
        child: Builder(
          builder: (anchor) => BarButton(
            icon: Icons.grid_view_rounded,
            appearance: television
                ? BarAppearance.standard
                : BarAppearance.plain,
            tooltip: tr('全部分类'),
            onPressed: () => onShowAll(anchor),
          ),
        ),
      ),
      _ => null,
    };
    return SizedBox(
      height: height,
      child: Row(
        children: [
          if (television) ?showAll,
          Expanded(
            child: Stack(
              children: [
                NotificationListener<ScrollMetricsNotification>(
                  onNotification: _metricsChanged,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.only(
                      left: (widget.startInset - padding).clamp(
                        0.0,
                        double.infinity,
                      ),
                      right: television ? 0 : 4,
                    ),
                    child: desktop
                        ? Center(
                            child: DesktopSegmentedControl.segments<T>(
                              context,
                              options: {
                                for (final option in widget.options)
                                  option.value: option.label,
                              },
                              selected: widget.selected,
                              onSelected: widget.onSelected,
                              keyPrefix: 'search-category',
                              onSelectedBuilt: (context) =>
                                  _selectedSegment ??= context,
                            ),
                          )
                        : CustomPaint(
                            key: _row,
                            foregroundPainter: widget.secondary
                                ? null
                                : _TabUnderline(
                                    pager: widget.pager,
                                    row: _row,
                                    tabs: tabKeys,
                                    index: selected.toDouble(),
                                    padding: padding,
                                    color: colors.primary,
                                  ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final (index, option)
                                    in widget.options.indexed)
                                  KeyedSubtree(
                                    key: tabKeys[index],
                                    child: _Tab(
                                      pager: widget.pager,
                                      index: index,
                                      label: option.label,
                                      selected: option.value == widget.selected,
                                      secondary: widget.secondary,
                                      fontSize: fontSize,
                                      padding: padding,
                                      onTap: () =>
                                          widget.onSelected(option.value),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                  ),
                ),
                if (_overflows)
                  Positioned(
                    top: 0,
                    right: 0,
                    bottom: 0,
                    width: fade,
                    child: IgnorePointer(
                      child: ListenableBuilder(
                        listenable: _scroll,
                        builder: (context, child) =>
                            _scroll.hasClients &&
                                _scroll.position.hasContentDimensions &&
                                _scroll.position.extentAfter <= 0
                            ? const SizedBox.shrink()
                            : child!,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                colors.surface.withValues(alpha: 0),
                                colors.surface,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (!television) ?showAll,
        ],
      ),
    );
  }
}

double? _pageOf(PageController? pager) =>
    pager != null &&
        pager.positions.length == 1 &&
        pager.position.hasContentDimensions
    ? pager.page
    : null;

class _Tab extends StatelessWidget {
  final PageController? pager;
  final int index;

  const _Tab({
    required this.pager,
    required this.index,
    required this.label,
    required this.selected,
    required this.secondary,
    required this.fontSize,
    required this.padding,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final bool secondary;
  final double fontSize;
  final double padding;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget title(BuildContext context, Widget? child) {
      final page = _pageOf(pager);
      final weight = page == null
          ? (selected ? 1.0 : 0.0)
          : (1.0 - (page - index).abs()).clamp(0.0, 1.0);
      return Text(
        label,
        maxLines: 1,
        style: TextStyle(
          fontSize: secondary ? fontSize - 1 : fontSize,
          fontWeight: !secondary || selected
              ? FontWeight.w600
              : FontWeight.w500,
          color: Color.lerp(colors.onSurfaceVariant, colors.primary, weight),
        ),
      );
    }

    Widget content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: secondary ? padding - 3 : padding,
      ),
      child: Center(
        child: pager == null
            ? title(context, null)
            : ListenableBuilder(listenable: pager!, builder: title),
      ),
    );
    if (secondary) {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: smoothShape(9),
            color: selected
                ? colors.accentOn(colors.surface)
                : Colors.transparent,
          ),
          child: content,
        ),
      );
    }
    return Semantics(
      selected: selected,
      child: FocusRing(
        radius: 8,
        offset: -3,
        child: InkWell(
          onTap: onTap,
          focusColor: Colors.transparent,
          customBorder: smoothShape(8),
          child: content,
        ),
      ),
    );
  }
}

class _TabUnderline extends CustomPainter {
  _TabUnderline({
    required this.pager,
    required this.row,
    required this.tabs,
    required this.index,
    required this.padding,
    required this.color,
  }) : super(repaint: pager);

  final PageController? pager;
  final GlobalKey row;
  final List<GlobalKey> tabs;
  final double index;
  final double padding;
  final Color color;

  Rect? _rect(int i, double height) {
    final tab = tabs[i].currentContext?.findRenderObject();
    final parent = row.currentContext?.findRenderObject();
    if (tab is! RenderBox || parent is! RenderBox || !tab.hasSize) return null;
    final center = tab.localToGlobal(
      Offset(tab.size.width / 2, height - 5.5),
      ancestor: parent,
    );
    final textWidth = tab.size.width - padding * 2;
    return Rect.fromCenter(
      center: center,
      width: (textWidth * .6).clamp(22.0, 40.0),
      height: 3,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (tabs.isEmpty || index < 0) return;
    final page = _pageOf(pager) ?? index;
    final value = page.clamp(0.0, tabs.length - 1.0);
    final low = value.floor();
    final from = _rect(low, size.height);
    if (from == null) return;
    final to = low == value ? from : _rect(low + 1, size.height) ?? from;
    final rect = Rect.lerp(from, to, value - low)!;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(1.5)),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_TabUnderline oldDelegate) =>
      oldDelegate.pager != pager ||
      oldDelegate.index != index ||
      oldDelegate.padding != padding ||
      oldDelegate.color != color ||
      oldDelegate.tabs != tabs;
}
