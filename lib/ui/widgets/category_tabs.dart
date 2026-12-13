import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../page_animation.dart';
import '../app_scope.dart';
import '../shell/page_transition.dart';
import '../theme/motion.dart';
import '../theme/app_theme.dart';
import 'bar_button.dart';
import 'choice_panel.dart';
import 'focus_ring.dart';

class CategoryTabs<T> extends StatefulWidget {
  const CategoryTabs({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.startInset = 0,
    this.onShowAll,
    this.pager,
  });
  static const phoneHeight = 48.0;
  final List<ChoiceOption<T>> options;
  final double startInset;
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
  bool _bridgeJump = false;

  Duration get _duration => PageAnimationScope.of(context) == PageAnimation.none
      ? Duration.zero
      : Motion.of(context, Motion.medium);

  @override
  void didUpdateWidget(covariant CategoryTabs<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pager != widget.pager) _bridgeJump = false;
    if (oldWidget.selected != widget.selected) {
      final pager = widget.pager;
      final to = widget.options.indexWhere((o) => o.value == widget.selected);
      _bridgeJump =
          pager != null &&
          pager == oldWidget.pager &&
          pager.positions.length == 1 &&
          pager.position.hasContentDimensions &&
          ((pager.page ?? to.toDouble()) - to).abs() > 1;
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    final target = _keys[widget.selected]?.currentContext;
    if (target == null || !mounted) return;
    Scrollable.ensureVisible(
      target,
      alignment: 0.5,
      duration: _duration,
      curve: Curves.easeOutCubic,
    );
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
    _keys.removeWhere(
      (value, _) => !widget.options.any((option) => option.value == value),
    );
    final tabKeys = [
      for (final option in widget.options)
        _keys.putIfAbsent(option.value, GlobalKey.new),
    ];
    final television = form == FormFactor.television;
    final selected = widget.options.indexWhere(
      (o) => o.value == widget.selected,
    );
    final duration = _duration;
    final slide = widget.pager == null
        ? duration
        : _bridgeJump && duration != Duration.zero
        ? PageMotion.nonlinearDuration
        : Duration.zero;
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
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: selected.toDouble()),
                      duration: slide,
                      curve: Motion.standard,
                      builder: (context, index, child) => CustomPaint(
                        key: _row,
                        foregroundPainter: form == FormFactor.window
                            ? null
                            : _TabUnderline(
                                pager: index == selected ? widget.pager : null,
                                row: _row,
                                tabs: tabKeys,
                                index: index,
                                padding: padding,
                                color: colors.primary,
                              ),
                        child: child,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (index, option) in widget.options.indexed)
                            KeyedSubtree(
                              key: tabKeys[index],
                              child: _Tab(
                                label: option.label,
                                selected: option.value == widget.selected,
                                duration: duration,
                                fontSize: fontSize,
                                padding: padding,
                                onTap: () => widget.onSelected(option.value),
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

class _Tab extends StatelessWidget {
  const _Tab({
    required this.label,
    required this.selected,
    required this.duration,
    required this.fontSize,
    required this.padding,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final Duration duration;
  final double fontSize;
  final double padding;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (AppScope.formFactorOf(context) == FormFactor.window) {
      final ink = selected
          ? colors.onPrimaryContainer
          : colors.onSurfaceVariant;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 5),
        child: Semantics(
          selected: selected,
          button: true,
          child: Material(
            color: selected ? colors.primaryContainer : Colors.transparent,
            animationDuration: Duration.zero,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              overlayColor: AppTheme.overlay(ink),
              onTap: onTap,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                child: Center(
                  child: Text(
                    label,
                    maxLines: 1,
                    style: Theme.of(
                      context,
                    ).textTheme.titleSmall?.copyWith(color: ink),
                  ),
                ),
              ),
            ),
          ),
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
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: padding),
            child: Center(
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(
                  end: selected ? colors.primary : colors.onSurfaceVariant,
                ),
                duration: duration,
                curve: Curves.easeInOutCubic,
                builder: (context, color, _) => Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: fontSize,
                    fontWeight: FontWeight.w600,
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
    final controller = pager;
    final page =
        controller != null &&
            controller.positions.length == 1 &&
            controller.position.hasContentDimensions
        ? controller.page ?? index
        : index;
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
