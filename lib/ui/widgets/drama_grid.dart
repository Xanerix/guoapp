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
  required double columnStride,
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

(int, double, double) _gridLayoutFor(
  FormFactor form,
  double width, {
  required double desktopColumnStride,
  bool progress = false,
}) => switch (form) {
  FormFactor.phone => (3, 10.0, progress ? 20.0 : 22.0),
  FormFactor.television => (
    progress ? 6 : ((width + 20) / 140).floor().clamp(3, 7),
    20.0,
    24.0,
  ),
  FormFactor.window => desktopGridMetrics(
    width,
    columnStride: desktopColumnStride,
    progress: progress,
  ),
  FormFactor.pad => _padGridMetrics(width, progress: progress),
};

(int, double, double) _gridLayout(BuildContext context, double width) =>
    _gridLayoutFor(
      AppScope.formFactorOf(context),
      width,
      desktopColumnStride: AppScope.of(context).desktopCardSize.columnStride,
    );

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
  int? _cacheEnd;

  Offset position(int index) =>
      Offset((index % value) * _columnStride, (index ~/ value) * _rowStride);
}

class AdaptivePosterGridDelegate extends SliverGridDelegate {
  AdaptivePosterGridDelegate({
    required this.formFactor,
    required this.desktopColumnStride,
    required this.textScaler,
    required this.television,
    this.dramaTile = false,
    this.adaptiveTelevisionColumns = false,
    this.columnsRef,
  });

  factory AdaptivePosterGridDelegate.drama(
    BuildContext context, {
    GridColumnsRef? columnsRef,
  }) => AdaptivePosterGridDelegate(
    formFactor: AppScope.formFactorOf(context),
    desktopColumnStride: AppScope.of(context).desktopCardSize.columnStride,
    textScaler: MediaQuery.textScalerOf(context),
    television: AppScope.of(context).television,
    dramaTile: true,
    columnsRef: columnsRef,
  );

  factory AdaptivePosterGridDelegate.progress(
    BuildContext context, {
    GridColumnsRef? columnsRef,
    bool adaptiveTelevisionColumns = false,
  }) => AdaptivePosterGridDelegate(
    adaptiveTelevisionColumns: adaptiveTelevisionColumns,
    formFactor: AppScope.formFactorOf(context),
    desktopColumnStride: AppScope.of(context).desktopCardSize.columnStride,
    textScaler: MediaQuery.textScalerOf(context),
    television: AppScope.of(context).television,
    dramaTile: false,
    columnsRef: columnsRef,
  );

  final FormFactor formFactor;
  final double desktopColumnStride;
  final TextScaler textScaler;
  final bool television;
  final bool dramaTile;
  final bool adaptiveTelevisionColumns;
  final GridColumnsRef? columnsRef;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    final (columns, spacing, runSpacing) = _gridLayoutFor(
      formFactor,
      width,
      desktopColumnStride: desktopColumnStride,
      progress: !dramaTile && !(television && adaptiveTelevisionColumns),
    );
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
    final cacheEnd =
        constraints.scrollOffset +
        constraints.cacheOrigin +
        constraints.remainingCacheExtent;
    columnsRef?._cacheEnd = mainStride > 0 && cacheEnd.isFinite
        ? (cacheEnd / mainStride).ceil() * columns
        : null;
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
      oldDelegate.desktopColumnStride != desktopColumnStride ||
      oldDelegate.textScaler != textScaler ||
      oldDelegate.television != television ||
      oldDelegate.dramaTile != dramaTile ||
      oldDelegate.adaptiveTelevisionColumns != adaptiveTelevisionColumns;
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
  bool _initialized = false;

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
    if (widget.stagger && widget.staggerInitial && widget.items.isNotEmpty) {
      _startBatch(start: 0, waveOffset: widget.waveOffset);
    }
  }

  @override
  void didUpdateWidget(covariant DramaSliverGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final items = widget.items;
    if (!widget.stagger || items.isEmpty) {
      _stopReveal();
      return;
    }
    if (widget.entranceEpoch != oldWidget.entranceEpoch) {
      _startBatch(
        start: 0,
        waveOffset: widget.waveOffset,
        baseRow: _columns.topRow,
      );
      return;
    }
    final previous = oldWidget.items;
    if (identical(previous, items)) return;
    final shared = math.min(previous.length, items.length);
    var start = 0;
    while (start < shared && previous[start].id == items[start].id) {
      start++;
    }
    if (start == items.length) {
      if (_batchStart >= start) _stopReveal();
      return;
    }
    if (start > 0 && start >= (_columns._cacheEnd ?? items.length)) return;
    _startBatch(
      start: start,
      waveOffset: previous.isEmpty ? widget.waveOffset : 0,
    );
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
    addRepaintBoundaries: !widget.stagger,
    gridDelegate: AdaptivePosterGridDelegate.drama(
      context,
      columnsRef: _columns,
    ),
    itemCount: widget.items.length,
    itemBuilder: (context, index) {
      final drama = widget.items[index];
      final tile = _GridPoster(
        key: widget.stagger ? null : ValueKey(drama.id),
        grid: widget,
        drama: drama,
        index: index,
        columns: _columns,
        watched: widget.watchedOf?.call(drama) ?? false,
        rank: widget.rankOf?.call(drama),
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

class _GridPoster extends StatefulWidget {
  const _GridPoster({
    super.key,
    required this.grid,
    required this.drama,
    required this.index,
    required this.columns,
    required this.watched,
    required this.rank,
  });

  final DramaSliverGrid grid;
  final Drama drama;
  final int index;
  final GridColumnsRef columns;
  final bool watched;
  final int? rank;

  bool get autofocus => grid.autofocus && index == 0;

  @override
  State<_GridPoster> createState() => _GridPosterState();
}

class _GridPosterState extends State<_GridPoster> {
  Widget? _tile;

  @override
  void didUpdateWidget(_GridPoster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!sameDrama(oldWidget.drama, widget.drama) ||
        oldWidget.watched != widget.watched ||
        oldWidget.rank != widget.rank ||
        oldWidget.autofocus != widget.autofocus ||
        oldWidget.grid.showScore != widget.grid.showScore ||
        oldWidget.grid.exploreBlur != widget.grid.exploreBlur ||
        (oldWidget.grid.onMore == null) != (widget.grid.onMore == null)) {
      _tile = null;
    }
  }

  @override
  Widget build(BuildContext context) => _tile ??= Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => wrapGridRow(
      widget.index,
      widget.columns.value,
      widget.grid.items.length,
      event,
    ),
    child: DramaTile(
      drama: widget.drama,
      rank: widget.rank,
      watched: widget.watched,
      autofocus: widget.autofocus,
      showScore: widget.grid.showScore,
      exploreBlur: widget.grid.exploreBlur,
      onTap: () => widget.grid.onOpen(widget.drama),
      onMore: widget.grid.onMore == null
          ? null
          : () => widget.grid.onMore?.call(widget.drama),
    ),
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
  DramaFeed? _scheduled;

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
    _scheduled = null;
    _feedChanged();
  }

  @override
  void dispose() {
    widget.feed?.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    final feed = widget.feed;
    if (feed == null ||
        !feed.canLoadMore ||
        _scrollable == null ||
        identical(_scheduled, feed)) {
      return;
    }
    _scheduled = feed;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_scheduled, feed)) return;
      _scheduled = null;
      final scrollable = _scrollable;
      if (!feed.canLoadMore || scrollable == null || !scrollable.mounted) {
        return;
      }
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions && position.extentAfter < 600) {
        unawaited(feed.loadMore());
      }
    });
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    _scrollable = context;
    if (metrics.extentAfter < 600) _feedChanged();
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
