import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'bar_button.dart';
import 'choice_panel.dart';
import 'focus_ring.dart';

class CategoryTabs<T> extends StatefulWidget {
  const CategoryTabs({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.onShowAll,
    this.pager,
  });
  final List<ChoiceOption<T>> options;
  final T selected;
  final PageController? pager;
  final ValueChanged<T> onSelected;
  final void Function(BuildContext anchor)? onShowAll;

  @override
  State<CategoryTabs<T>> createState() => _CategoryTabsState<T>();
}

class _CategoryTabsState<T> extends State<CategoryTabs<T>> {
  final _scroll = ScrollController();
  final _keys = <T, GlobalKey>{};
  final _row = GlobalKey();
  bool _overflows = false;
  Rect? _indicator;
  bool _sliding = false;

  @override
  void didUpdateWidget(covariant CategoryTabs<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    final context = _keys[widget.selected]?.currentContext;
    if (context == null || !mounted) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  void _measure(double inset) {
    if (!mounted) return;
    final tab = _keys[widget.selected]?.currentContext?.findRenderObject();
    final row = _row.currentContext?.findRenderObject();
    if (tab is! RenderBox || row is! RenderBox || !tab.attached) return;
    final origin = tab.localToGlobal(Offset.zero, ancestor: row);
    final rect = Rect.fromLTWH(
      origin.dx + inset,
      0,
      tab.size.width - inset * 2,
      0,
    );
    if (rect == _indicator) return;
    setState(() {
      _sliding = _indicator != null;
      _indicator = rect;
    });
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
      FormFactor.phone => (48.0, 15.0, 12.0, 32.0),
      FormFactor.pad || FormFactor.window => (48.0, 14.0, 14.0, 40.0),
      FormFactor.television => (44.0, 16.0, 16.0, 48.0),
    };
    _keys.removeWhere(
      (value, _) => !widget.options.any((option) => option.value == value),
    );
    final television = form == FormFactor.television;
    if (widget.pager == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure(padding));
    }
    final indicator = _indicator;
    final showAll = switch (widget.onShowAll) {
      final onShowAll? when _overflows => Padding(
        padding: EdgeInsets.only(right: television ? 10 : 0),
        child: Builder(
          builder: (anchor) => BarButton(
            icon: Icons.grid_view_rounded,
            tooltip: tr('全部分类'),
            onPressed: () => onShowAll(anchor),
          ),
        ),
      ),
      _ => null,
    };
    return Container(
      height: height,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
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
                      left: form == FormFactor.phone ? 4 : 0,
                    ),
                    child: Stack(
                      key: _row,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final option in widget.options)
                              KeyedSubtree(
                                key: _keys.putIfAbsent(
                                  option.value,
                                  GlobalKey.new,
                                ),
                                child: _Tab(
                                  label: option.label,
                                  selected: option.value == widget.selected,
                                  fontSize: fontSize,
                                  padding: padding,
                                  onTap: () => widget.onSelected(option.value),
                                ),
                              ),
                          ],
                        ),
                        if (widget.pager case final pager?)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _PagerIndicator(
                                  pager: pager,
                                  row: _row,
                                  tabs: [
                                    for (final option in widget.options)
                                      _keys[option.value]!,
                                  ],
                                  selected: widget.options.indexWhere(
                                    (option) => option.value == widget.selected,
                                  ),
                                  inset: padding,
                                  color: colors.primary,
                                ),
                              ),
                            ),
                          )
                        else if (indicator != null)
                          AnimatedPositioned(
                            duration: _sliding
                                ? Motion.of(context, Motion.medium)
                                : Duration.zero,
                            curve: Motion.standard,
                            left: indicator.left,
                            width: indicator.width,
                            bottom: 0,
                            height: 3,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.primary,
                                  borderRadius: const BorderRadius.vertical(
                                    top: Radius.circular(3),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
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
              ],
            ),
          ),
          if (!television) ?showAll,
        ],
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.label,
    required this.selected,
    required this.fontSize,
    required this.padding,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final double fontSize;
  final double padding;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      child: FocusRing(
        radius: 8,
        offset: -3,
        child: InkWell(
          onTap: onTap,
          focusColor: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: padding),
            child: Center(
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(
                  end: selected ? colors.onSurface : colors.onSurfaceVariant,
                ),
                duration: Motion.of(context, Motion.medium),
                curve: Motion.standard,
                builder: (context, color, _) => Text(
                  label,
                  style: TextStyle(
                    fontSize: fontSize,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: color,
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

class _PagerIndicator extends CustomPainter {
  _PagerIndicator({
    required this.pager,
    required this.row,
    required this.tabs,
    required this.selected,
    required this.inset,
    required this.color,
  }) : super(repaint: pager);
  final PageController pager;
  final GlobalKey row;
  final List<GlobalKey> tabs;
  final int selected;
  final double inset;
  final Color color;

  Rect? _rect(int index) {
    if (index < 0 || index >= tabs.length) return null;
    final tab = tabs[index].currentContext?.findRenderObject();
    final parent = row.currentContext?.findRenderObject();
    if (tab is! RenderBox || parent is! RenderBox || !tab.hasSize) return null;
    final origin = tab.localToGlobal(Offset.zero, ancestor: parent);
    return Rect.fromLTWH(origin.dx + inset, 0, tab.size.width - inset * 2, 0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final page =
        pager.hasClients &&
            pager.positions.length == 1 &&
            pager.position.hasContentDimensions
        ? pager.page ?? selected.toDouble()
        : selected.toDouble();
    final low = page.floor();
    final from = _rect(low);
    final to = _rect(low + 1) ?? from;
    if (from == null || to == null) return;
    final rect = Rect.lerp(from, to, page - low)!;
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTWH(rect.left, size.height - 3, rect.width, 3),
        topLeft: const Radius.circular(3),
        topRight: const Radius.circular(3),
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_PagerIndicator oldDelegate) =>
      oldDelegate.pager != pager ||
      oldDelegate.selected != selected ||
      oldDelegate.inset != inset ||
      oldDelegate.color != color ||
      oldDelegate.tabs.length != tabs.length;
}
