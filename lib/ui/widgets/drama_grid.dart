import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_feed.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import 'drama_tile.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

(int, double, double) desktopGridMetrics(
  double width, {
  bool progress = false,
  double columnStride = 164.0,
}) {
  const gap = 18.0;
  final columns = math.max(2, ((width + gap) / columnStride).floor());
  return (columns, gap, progress ? 22.0 : 24.0);
}

(int, double, double) _padGridMetrics(double width, {bool progress = false}) {
  const gap = 16.0;
  final columns = ((width + gap) / 136).floor().clamp(1, 99);
  return (columns, gap, progress ? 20.0 : 22.0);
}

(int, double, double) _gridLayoutFor(FormFactor form, double width) =>
    switch (form) {
      FormFactor.phone => (3, 10.0, 22.0),
      FormFactor.television => (
        ((width + 20) / 140).floor().clamp(3, 7),
        20.0,
        24.0,
      ),
      FormFactor.window => desktopGridMetrics(width),
      FormFactor.pad => _padGridMetrics(width),
    };

(int, double, double) _posterGridLayoutFor(FormFactor form, double width) =>
    switch (form) {
      FormFactor.phone => (3, 10.0, 20.0),
      FormFactor.television => (6, 20.0, 24.0),
      FormFactor.window => desktopGridMetrics(width, progress: true),
      FormFactor.pad => _padGridMetrics(width, progress: true),
    };

(int, double, double) _gridLayout(BuildContext context, double width) =>
    _gridLayoutFor(AppScope.formFactorOf(context), width);

double dramaTileWidth(BuildContext context, double width) {
  final (columns, spacing, _) = _gridLayout(context, width);
  return (width - (columns - 1) * spacing) / columns;
}

SliverGridDelegate dramaGridDelegate(BuildContext context, double width) {
  final (columns, spacing, runSpacing) = _gridLayout(context, width);
  final tile = dramaTileWidth(context, width);
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: spacing,
    mainAxisSpacing: runSpacing,
    mainAxisExtent: DramaTile.extentFor(context, tile),
  );
}

class GridColumnsRef {
  int value = 1;
  int topRow = 0;
  double _columnStride = 0;
  double _rowStride = 0;

  Offset position(int index) =>
      Offset((index % value) * _columnStride, (index ~/ value) * _rowStride);
}

class AdaptivePosterGridDelegate extends SliverGridDelegate {
  AdaptivePosterGridDelegate({
    required this.formFactor,
    required this.textScaler,
    required this.television,
    this.dramaTile = false,
    this.columnsRef,
  });

  factory AdaptivePosterGridDelegate.drama(
    BuildContext context, {
    GridColumnsRef? columnsRef,
  }) => AdaptivePosterGridDelegate(
    formFactor: AppScope.formFactorOf(context),
    textScaler: MediaQuery.textScalerOf(context),
    television: AppScope.of(context).television,
    dramaTile: true,
    columnsRef: columnsRef,
  );

  factory AdaptivePosterGridDelegate.progress(
    BuildContext context, {
    GridColumnsRef? columnsRef,
  }) => AdaptivePosterGridDelegate(
    formFactor: AppScope.formFactorOf(context),
    textScaler: MediaQuery.textScalerOf(context),
    television: AppScope.of(context).television,
    dramaTile: false,
    columnsRef: columnsRef,
  );

  final FormFactor formFactor;
  final TextScaler textScaler;
  final bool television;
  final bool dramaTile;
  final GridColumnsRef? columnsRef;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    final (columns, spacing, runSpacing) = dramaTile
        ? _gridLayoutFor(formFactor, width)
        : _posterGridLayoutFor(formFactor, width);
    columnsRef?.value = columns;
    final usableWidth = math.max(0.0, width - spacing * (columns - 1));
    final tileWidth = usableWidth / columns;
    final mainExtent = dramaTile
        ? DramaTile.extentForMetrics(
            tileWidth,
            textScaler: textScaler,
            television: television,
          )
        : ProgressPoster.extentForMetrics(
            tileWidth,
            textScaler: textScaler,
            television: television,
          );
    final mainStride = mainExtent + runSpacing;
    columnsRef?._columnStride = tileWidth + spacing;
    columnsRef?._rowStride = mainStride;
    columnsRef?.topRow = mainStride > 0
        ? math.max(0, (constraints.scrollOffset / mainStride).floor())
        : 0;
    return SliverGridRegularTileLayout(
      crossAxisCount: columns,
      mainAxisStride: mainStride,
      crossAxisStride: tileWidth + spacing,
      childMainAxisExtent: mainExtent,
      childCrossAxisExtent: tileWidth,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(covariant AdaptivePosterGridDelegate oldDelegate) =>
      oldDelegate.formFactor != formFactor ||
      oldDelegate.textScaler != textScaler ||
      oldDelegate.television != television ||
      oldDelegate.dramaTile != dramaTile;
}

KeyEventResult wrapGridRow(int index, int columns, int count, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final primary = FocusManager.instance.primaryFocus;
  final last = count - 1;
  switch (event.logicalKey) {
    case LogicalKeyboardKey.arrowRight
        when index % columns == columns - 1 || index == last:
      if (index < last) primary?.nextFocus();
      return KeyEventResult.handled;
    case LogicalKeyboardKey.arrowLeft when index % columns == 0 && index > 0:
      primary?.previousFocus();
      return KeyEventResult.handled;
    default:
      return KeyEventResult.ignored;
  }
}

class DramaSliverGrid extends StatefulWidget {
  const DramaSliverGrid({
    super.key,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.watchedOf,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.stagger = false,
    this.staggerInitial = true,
    this.entranceEpoch = 0,
    this.waveOffset = 0,
  });
  final bool exploreBlur;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool Function(Drama drama)? watchedOf;
  final bool autofocus;
  final bool showScore;
  final bool stagger;
  final bool staggerInitial;
  final int entranceEpoch;
  final int waveOffset;

  @override
  State<DramaSliverGrid> createState() => _DramaSliverGridState();
}

class _DramaSliverGridState extends State<DramaSliverGrid>
    with SingleTickerProviderStateMixin {
  final _columns = GridColumnsRef();
  AnimationController? _reveal;
  StaggerSpec _spec = StaggerSpec.zero;
  bool _animating = false;
  int _batchStart = 0;
  int _baseRow = 0;
  int _batchWaveOffset = 0;
  List<String> _ids = const [];
  bool _initialized = false;

  static List<String> _captureIds(List<Drama> items) => [
    for (final item in items) item.id,
  ];

  static bool _sameIds(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _isAppended(List<String> previous, List<String> next) {
    if (previous.isEmpty || next.length <= previous.length) return false;
    for (var i = 0; i < previous.length; i++) {
      if (previous[i] != next[i]) return false;
    }
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) {
      if (_animating && Motion.reduced(context)) {
        _stopReveal();
      }
      return;
    }
    _initialized = true;
    _ids = _captureIds(widget.items);
    if (widget.stagger && widget.staggerInitial && _ids.isNotEmpty) {
      _startBatch(start: 0, waveOffset: widget.waveOffset);
    }
  }

  @override
  void didUpdateWidget(covariant DramaSliverGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextIds = _captureIds(widget.items);
    if (!widget.stagger || nextIds.isEmpty) {
      _stopReveal();
      _ids = nextIds;
      return;
    }
    if (widget.entranceEpoch != oldWidget.entranceEpoch) {
      _startBatch(
        start: 0,
        waveOffset: widget.waveOffset,
        baseRow: _columns.topRow,
      );
      _ids = nextIds;
      return;
    }
    if (_sameIds(_ids, nextIds)) return;
    if (_isAppended(_ids, nextIds)) {
      _startBatch(start: _ids.length, waveOffset: 0);
    } else {
      _startBatch(start: 0, waveOffset: _ids.isEmpty ? widget.waveOffset : 0);
    }
    _ids = nextIds;
  }

  void _startBatch({
    required int start,
    required int waveOffset,
    int baseRow = 0,
  }) {
    _stopReveal();
    final count = widget.items.length - start;
    if (count <= 0) return;
    final maxWave = math.min(7, math.max(0, count - 1) + waveOffset);
    final spec = StaggerSpec.of(context, maxWave: maxWave);
    if (spec.isZero) return;
    _batchStart = start;
    _baseRow = baseRow;
    _batchWaveOffset = waveOffset;
    _spec = spec;
    _animating = true;
    final controller = _reveal ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed || !_animating) return;
        _stopReveal();
        if (mounted) setState(() {});
      }));
    controller.duration = spec.totalDuration;
    unawaited(controller.forward(from: 0));
  }

  void _stopReveal() {
    _animating = false;
    _reveal?.stop();
    _spec = StaggerSpec.zero;
    _batchStart = 0;
    _baseRow = 0;
    _batchWaveOffset = 0;
  }

  int _waveFor(int index) {
    final columns = math.max(1, _columns.value);
    if (_batchStart == 0) {
      final relRow = math.max(0, (index ~/ columns) - _baseRow);
      return relRow + (index % columns) + _batchWaveOffset;
    }
    final baseRow = _batchStart ~/ columns;
    final baseCol = _batchStart % columns;
    final relRow = (index ~/ columns) - baseRow;
    final col = index % columns;
    return relRow <= 0 ? math.max(0, col - baseCol) : relRow + col;
  }

  @override
  void dispose() {
    _stopReveal();
    _reveal?.dispose();
    _reveal = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SliverGrid.builder(
    gridDelegate: AdaptivePosterGridDelegate.drama(
      context,
      columnsRef: _columns,
    ),
    itemCount: widget.items.length,
    itemBuilder: (context, index) {
      final drama = widget.items[index];
      final tile = Focus(
        key: widget.stagger ? null : ValueKey(drama.id),
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) =>
            wrapGridRow(index, _columns.value, widget.items.length, event),
        child: DramaTile(
          drama: drama,
          rank: widget.rankOf?.call(drama),
          watched: widget.watchedOf?.call(drama) ?? false,
          autofocus: widget.autofocus && index == 0,
          showScore: widget.showScore,
          exploreBlur: widget.exploreBlur,
          onTap: () => widget.onOpen(drama),
          onMore: widget.onMore == null ? null : () => widget.onMore!(drama),
        ),
      );
      if (!widget.stagger) return tile;
      final progress = _animating && index >= _batchStart ? _reveal : null;
      return StaggeredItem(
        key: ValueKey(drama.id),
        progress: progress,
        wave: progress == null ? 0 : _waveFor(index),
        spec: _spec,
        child: tile,
      );
    },
  );
}

class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({super.key, required this.feed, required this.child});
  final DramaFeed? feed;
  final Widget child;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  BuildContext? _scrollable;

  @override
  void initState() {
    super.initState();
    widget.feed?.addListener(_feedChanged);
  }

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed == widget.feed) return;
    oldWidget.feed?.removeListener(_feedChanged);
    widget.feed?.addListener(_feedChanged);
  }

  @override
  void dispose() {
    widget.feed?.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    final feed = widget.feed;
    if (feed == null || !feed.canLoadMore) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scrollable = _scrollable;
      if (!mounted || scrollable == null || !scrollable.mounted) return;
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions) {
        _check(position, 0, scrollable);
      }
    });
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    _scrollable = context;
    final feed = widget.feed;
    if (feed != null && metrics.extentAfter < 600 && feed.canLoadMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) => feed.loadMore());
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _check(
          notification.metrics,
          notification.depth,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _check(
            notification.metrics,
            notification.depth,
            notification.context,
          ),
          child: widget.child,
        ),
      );
}

class FeedFooter extends StatelessWidget {
  const FeedFooter({super.key, required this.feed});
  final DramaFeed feed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SizedBox(
      height: 72,
      child: FadeSwitcher(
        duration: Motion.short,
        child: KeyedSubtree(
          key: ValueKey(
            feed.loadingMore
                ? 0
                : feed.error.isNotEmpty
                ? 1
                : feed.hasMore
                ? 2
                : 3,
          ),
          child: Center(
            child: feed.loadingMore
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                : feed.error.isNotEmpty
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          feed.error,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FocusRing(
                        child: TextButton(
                          onPressed: feed.hasMore
                              ? feed.loadMore
                              : () => feed.reload(force: true),
                          child: Text(tr('重试')),
                        ),
                      ),
                    ],
                  )
                : feed.hasMore
                ? null
                : Text(tr('已经到底了'), style: caption),
          ),
        ),
      ),
    );
  }
}

class DramaGridSkeleton extends StatefulWidget {
  const DramaGridSkeleton({super.key, required this.padding, this.maxRows});
  final EdgeInsets padding;
  final int? maxRows;

  @override
  State<DramaGridSkeleton> createState() => _DramaGridSkeletonState();
}

class _DramaGridSkeletonState extends State<DramaGridSkeleton>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  late final _opacity = Tween(
    begin: .45,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _pulse, curve: Motion.standard));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: tr('正在加载'),
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final padding = widget.padding;
          final width = constraints.maxWidth - padding.horizontal;
          final (columns, _, runSpacing) = _gridLayout(context, width);
          final extent = DramaTile.extentFor(
            context,
            dramaTileWidth(context, width),
          );
          final rows =
              widget.maxRows ??
              (constraints.hasBoundedHeight
                  ? ((constraints.maxHeight - padding.vertical) /
                            (extent + runSpacing))
                        .ceil()
                        .clamp(1, 12)
                  : 4);
          final fill = Theme.of(context).colorScheme.surfaceContainerHighest;
          final grid = GridView.builder(
            primary: false,
            physics: const NeverScrollableScrollPhysics(),
            padding: padding,
            gridDelegate: dramaGridDelegate(context, width),
            itemCount: rows * columns,
            itemBuilder: (context, _) => _SkeletonTile(fill: fill),
          );
          final content = widget.maxRows == null
              ? grid
              : SizedBox(
                  height:
                      rows * extent +
                      math.max(0, rows - 1) * runSpacing +
                      padding.vertical,
                  child: grid,
                );
          return FadeTransition(opacity: _opacity, child: content);
        },
      ),
    ),
  );
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile({required this.fill});
  final Color fill;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(DramaTile.titleStyle(context).fontSize!) * 1.3;
    final subtitle =
        scaler.scale(DramaTile.subtitleStyle(context).fontSize!) * 1.3;
    Widget bar(double height, double width) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height: height,
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: width,
          heightFactor: .7,
          child: DecoratedBox(
            decoration: ShapeDecoration(color: fill, shape: smoothShape(4)),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: fill,
              shape: smoothShape(AppRadius.item),
            ),
          ),
        ),
        const SizedBox(height: 9),
        bar(title, .9),
        bar(title, .6),
        const SizedBox(height: 4),
        bar(subtitle, .4),
      ],
    );
  }
}
