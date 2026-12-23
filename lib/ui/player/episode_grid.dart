import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../widgets/cover_image.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';

const _cellGap = 8.0;
const _listTop = 14.0;

class EpisodeGrid extends StatefulWidget {
  const EpisodeGrid({
    super.key,
    required this.episodes,
    required this.current,
    required this.selecting,
    required this.selected,
    required this.onSelectionChanged,
    required this.onPick,
    this.touch = false,
    this.desktopPlayer = false,
    this.header,
    this.downloaded = const {},
    this.downloading = const {},
    this.minCellWidth,
    this.inset = 16,
  });
  final List<Episode> episodes;
  final int current;
  final bool selecting;
  final Set<int> selected;
  final VoidCallback onSelectionChanged;
  final ValueChanged<int> onPick;
  final bool touch;
  final bool desktopPlayer;
  final Widget? header;
  final Set<int> downloaded;
  final Set<int> downloading;
  final double? minCellWidth;
  final double inset;

  @override
  State<EpisodeGrid> createState() => _EpisodeGridState();
}

class _EpisodeGridState extends State<EpisodeGrid> {
  static const _rangeSize = 50;
  final _rangeStart = ValueNotifier(0);
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  bool? _dragAdds;
  int _dragAnchor = 0;
  Set<int> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _gridWidth = 0;
  double _gridHeight = 0;
  int _columns = 5;
  int _revealed = -1;

  List<Episode> get _episodes => widget.episodes;
  Set<int> get _selected => widget.selected;
  bool _locked(int index) =>
      widget.downloaded.contains(index) || widget.downloading.contains(index);

  @override
  void didUpdateWidget(EpisodeGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.selecting) _dragEnd();
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _rangeStart.dispose();
    _scroll.dispose();
    super.dispose();
  }

  double get _cellHeight =>
      widget.desktopPlayer && !episodesNamed(_episodes) ? 40.0 : 48.0;
  double get _rowExtent => _cellHeight + _cellGap;
  double get _top => _listTop + (_headerKey.currentContext?.size?.height ?? 0);

  double get _cellWidth =>
      (_gridWidth - widget.inset * 2 - _cellGap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    if (_episodes.isEmpty || !_scroll.hasClients) return null;
    final pitch = _cellWidth + _cellGap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            x % pitch > _cellWidth ||
            y % _rowExtent > _cellHeight)) {
      return null;
    }
    final rows = (_episodes.length / _columns).ceil();
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _rowExtent).floor().clamp(0, rows - 1);
    final index = row * _columns + column;
    if (index < _episodes.length) return index;
    return exact ? null : _episodes.length - 1;
  }

  void _mark(int index) {
    final adds = _dragAdds;
    if (adds == null) return;
    final first = index < _dragAnchor ? index : _dragAnchor;
    final last = index < _dragAnchor ? _dragAnchor : index;
    final range = [
      for (var item = first; item <= last; item++)
        if (!_locked(item)) item,
    ];
    _selected
      ..clear()
      ..addAll(_dragBase);
    adds ? _selected.addAll(range) : _selected.removeAll(range);
    widget.onSelectionChanged();
  }

  void _toggle(int index) {
    if (_locked(index)) return;
    if (!_selected.remove(index)) _selected.add(index);
    widget.onSelectionChanged();
  }

  void _dragStart(Offset point) {
    final index = _hit(point, exact: true);
    if (index == null) return;
    _dragAdds = !_selected.contains(index);
    _dragAnchor = index;
    _dragBase = Set.of(_selected);
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null) _mark(index);
    if (_edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _dragEnd() {
    _dragAdds = null;
    _dragPoint = null;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    const zone = 64.0;
    final depth = y < zone
        ? y - zone
        : y > _gridHeight - zone
        ? y - (_gridHeight - zone)
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  void _reveal({required bool animate}) {
    if (!mounted || !_scroll.hasClients || widget.current < 0) return;
    final top = _top + widget.current ~/ _columns * _rowExtent;
    final position = _scroll.position;
    final view = position.viewportDimension;
    final edge = widget.desktopPlayer ? _listTop : 0.0;
    if (top >= position.pixels + edge &&
        top + _cellHeight <= position.pixels + view - edge) {
      return;
    }
    final target = (top - (view - _cellHeight) / 3).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (animate) {
      final duration = Motion.of(context, const Duration(milliseconds: 200));
      if (duration == Duration.zero) {
        _scroll.jumpTo(target);
      } else {
        unawaited(
          _scroll.animateTo(
            target,
            duration: duration,
            curve: Curves.easeOutCubic,
          ),
        );
      }
    } else {
      _scroll.jumpTo(target);
    }
  }

  int get _lastRange => (_episodes.length - 1) ~/ _rangeSize * _rangeSize;

  String _rangeLabel(int start) {
    final end = min(start + _rangeSize, _episodes.length) - 1;
    final first = _episodes[start].number;
    return start == end ? '$first' : '$first–${_episodes[end].number}';
  }

  void _syncRange(ScrollMetrics metrics) {
    if (_episodes.length <= _rangeSize) return;
    final row = (metrics.extentBefore / _rowExtent).round();
    final lastInRow = (row + 1) * _columns - 1;
    _rangeStart.value = metrics.extentAfter == 0 && metrics.extentBefore > 0
        ? _lastRange
        : min(lastInRow ~/ _rangeSize * _rangeSize, _lastRange);
  }

  void _jumpToRange(int start) {
    if (!_scroll.hasClients || start >= _episodes.length) return;
    final offset = start ~/ _columns * _rowExtent;
    _scroll.jumpTo(min(offset, _scroll.position.maxScrollExtent));
    _rangeStart.value = start;
  }

  Widget _rangeMenu(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<int>(
      valueListenable: _rangeStart,
      builder: (context, start, _) {
        final active = min(start, _lastRange);
        return PopupMenuButton<int>(
          tooltip: tr('选集分段'),
          position: PopupMenuPosition.under,
          popUpAnimationStyle: AnimationStyle(
            curve: Motion.enter,
            reverseCurve: Motion.exit,
            duration: Motion.of(context, const Duration(milliseconds: 180)),
            reverseDuration: Motion.of(
              context,
              const Duration(milliseconds: 130),
            ),
          ),
          shape: smoothShape(AppRadius.control),
          menuPadding: const EdgeInsets.all(4),
          onSelected: _jumpToRange,
          itemBuilder: (context) => [
            for (var i = 0; i < _episodes.length; i += _rangeSize)
              PopupMenuItem<int>(
                value: i,
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  spacing: 6,
                  children: [
                    if (i == active)
                      Icon(Icons.check_rounded, color: colors.primary, size: 16)
                    else
                      const SizedBox.square(dimension: 16),
                    Text(_rangeLabel(i)),
                  ],
                ),
              ),
          ],
          child: Container(
            constraints: const BoxConstraints(
              minHeight: DesktopTokens.controlHeight,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Text(
                  _rangeLabel(active),
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final grid = _buildGrid();
    if (!widget.desktopPlayer) return grid;
    final theme = Theme.of(context);
    return Column(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: DesktopTokens.controlHeight,
          ),
          child: Row(
            children: [
              Text(
                widget.selecting ? tr('下载选集') : tr('选集'),
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.selecting
                      ? tr('已选 {0} 集', [_selected.length])
                      : tr('共 {0} 集', [_episodes.length]),
                  style: theme.textTheme.bodySmall,
                ),
              ),
              if (!widget.selecting && _episodes.length > _rangeSize)
                Material(
                  type: MaterialType.transparency,
                  shape: smoothShape(DesktopTokens.controlRadius),
                  clipBehavior: Clip.antiAlias,
                  child: _rangeMenu(context),
                ),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (event) {
              _syncRange(event.metrics);
              return false;
            },
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: (event) {
                _syncRange(event.metrics);
                return false;
              },
              child: grid,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildGrid() => LayoutBuilder(
    builder: (context, constraints) {
      _gridWidth = constraints.maxWidth;
      _gridHeight = constraints.maxHeight;
      final named = episodesNamed(_episodes);
      final available = _gridWidth - widget.inset * 2;
      final previousColumns = _columns;
      _columns = switch (widget.minCellWidth) {
        null when named => 1,
        null => 5,
        final minimum => max(
          1,
          ((available + _cellGap) / ((named ? 280.0 : minimum) + _cellGap))
              .floor(),
        ),
      };
      if (_revealed != widget.current || previousColumns != _columns) {
        final animate = _revealed >= 0;
        _revealed = widget.current;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _reveal(animate: animate),
        );
      }
      final selecting = widget.selecting;
      final rows = SliverFixedExtentList(
        itemExtent: _rowExtent,
        delegate: SliverChildBuilderDelegate(
          childCount: (_episodes.length / _columns).ceil(),
          (context, row) => Padding(
            padding: const EdgeInsets.only(bottom: _cellGap),
            child: Material(
              type: MaterialType.transparency,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _cellGap,
                children: [
                  for (
                    var index = row * _columns;
                    index < (row + 1) * _columns;
                    index++
                  )
                    Expanded(
                      child: index < _episodes.length
                          ? _EpisodeCell(
                              desktopPlayer: widget.desktopPlayer,
                              episode: _episodes[index],
                              named: named,
                              current: index == widget.current,
                              watched: index < widget.current,
                              selected: selecting
                                  ? _selected.contains(index)
                                  : null,
                              marker: widget.downloaded.contains(index)
                                  ? Icons.check_rounded
                                  : widget.downloading.contains(index)
                                  ? Icons.arrow_downward_rounded
                                  : null,
                              onPressed: _locked(index)
                                  ? null
                                  : !selecting
                                  ? () => widget.onPick(index)
                                  : widget.touch || widget.desktopPlayer
                                  ? () => _toggle(index)
                                  : null,
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          if (widget.header case final header?)
            SliverToBoxAdapter(
              child: KeyedSubtree(key: _headerKey, child: header),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _listTop,
              widget.inset,
              8,
            ),
            sliver: rows,
          ),
        ],
      );
      if (widget.touch) {
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: selecting
              ? (details) => _dragStart(details.localPosition)
              : null,
          onHorizontalDragUpdate: selecting
              ? (details) => _dragMove(details.localPosition)
              : null,
          onHorizontalDragEnd: selecting ? (_) => _dragEnd() : null,
          onHorizontalDragCancel: selecting ? _dragEnd : null,
          child: list,
        );
      }
      return Listener(
        onPointerDown: selecting
            ? (event) {
                if (!widget.desktopPlayer ||
                    event.buttons == kPrimaryMouseButton) {
                  _dragStart(event.localPosition);
                }
              }
            : null,
        onPointerMove: selecting
            ? (event) => _dragMove(event.localPosition)
            : null,
        onPointerUp: (_) => _dragEnd(),
        onPointerCancel: (_) => _dragEnd(),
        child: widget.desktopPlayer ? _withEdgeFades(context, list) : list,
      );
    },
  );

  Widget _withEdgeFades(BuildContext context, Widget list) {
    final surface = Theme.of(context).colorScheme.surface;
    return Stack(
      fit: StackFit.expand,
      children: [
        list,
        for (final edge in [Alignment.topCenter, Alignment.bottomCenter])
          Align(
            alignment: edge,
            child: IgnorePointer(
              child: Container(
                height: _listTop,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: edge,
                    end: -edge,
                    colors: [surface, surface.withValues(alpha: 0)],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.desktopPlayer,
    required this.episode,
    required this.named,
    required this.current,
    required this.watched,
    required this.selected,
    required this.onPressed,
    this.marker,
  });
  final bool desktopPlayer;
  final Episode episode;
  final bool named;
  final bool current;
  final bool watched;
  final bool? selected;
  final VoidCallback? onPressed;
  final IconData? marker;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (desktopPlayer) return _desktopCell(colors);
    final foreground = current
        ? colors.onPrimaryContainer
        : watched || marker != null
        ? colors.onSurfaceVariant
        : colors.onSurface;
    final shape = smoothShape(AppRadius.control);
    final style = TextStyle(
      fontSize: 15,
      fontWeight: current ? FontWeight.w700 : FontWeight.w500,
      color: foreground,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final background = current
        ? colors.primaryContainer
        : marker != null
        ? colors.surfaceContainer
        : theme.brightness == Brightness.dark
        ? colors.surfaceContainerHigh
        : colors.surfaceContainerLowest;
    final Widget body;
    if (!named && !current && marker == null && !episode.vip) {
      body = Center(child: Text('${episode.number}', style: style));
    } else {
      final label = Padding(
        padding: named
            ? EdgeInsets.fromLTRB(
                marker == null ? 14 : 24,
                0,
                episode.vip ? 34 : 14,
                0,
              )
            : EdgeInsets.zero,
        child: Row(
          mainAxisAlignment: named
              ? MainAxisAlignment.start
              : MainAxisAlignment.center,
          spacing: 4,
          children: [
            if (current)
              Icon(Icons.equalizer_rounded, size: 14, color: foreground),
            if (named)
              Expanded(
                child: Text(
                  episode.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              )
            else
              Text('${episode.number}', style: style),
          ],
        ),
      );
      body = marker == null && !episode.vip
          ? label
          : Stack(
              fit: StackFit.expand,
              children: [
                label,
                if (marker case final marker?)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Icon(marker, size: 13, color: foreground),
                  ),
                if (episode.vip)
                  const Positioned(
                    right: 0,
                    top: 0,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: vipGold,
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.only(
                            topRight: Radius.circular(AppRadius.control),
                            bottomLeft: Radius.circular(AppRadius.tag),
                          ),
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          'VIP',
                          style: TextStyle(
                            fontSize: 9,
                            height: 12 / 9,
                            fontWeight: FontWeight.w800,
                            color: onVipGold,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
    }
    return Semantics(
      button: true,
      selected: selected ?? current,
      label: [
        named ? episode.label : tr('第 {0} 集', [episode.number]),
        if (episode.vip) 'VIP',
        if (marker != null)
          marker == Icons.check_rounded ? tr('已下载') : tr('下载中'),
      ].join(tr('，')),
      excludeSemantics: true,
      child: Ink(
        decoration: ShapeDecoration(color: background, shape: shape),
        child: InkWell(
          customBorder: shape,
          overlayColor: AppTheme.overlay(foreground),
          onTap: onPressed,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: selected == true ? 1.0 : 0.0),
            duration: Motion.of(context, Motion.short),
            curve: Motion.standard,
            child: body,
            builder: (context, opacity, child) => DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: ShapeDecoration(
                shape: smoothShape(
                  AppRadius.control,
                  side: BorderSide(
                    color: colors.primary.withValues(alpha: opacity),
                    width: 2,
                  ),
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopCell(ColorScheme colors) {
    final checked = selected == true;
    final highlighted = selected ?? current;
    final dark = colors.brightness == Brightness.dark;
    final color = current
        ? colors.onPrimary
        : checked
        ? (dark ? Colors.white : colors.primary)
        : watched
        ? colors.onSurfaceVariant
        : colors.onSurface;
    final label = named ? episode.label : tr('第 {0} 集', [episode.number]);
    final shape = smoothShape(
      AppRadius.control,
      side: checked && !current
          ? BorderSide(color: colors.primary.withValues(alpha: .75))
          : BorderSide.none,
    );
    final title = Text(
      named ? episode.label : '${episode.number}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: highlighted ? FontWeight.w600 : FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final button = TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        shape: shape,
        foregroundColor: color,
        iconColor: color,
        overlayColor: color,
        splashFactory: NoSplash.splashFactory,
        padding: EdgeInsets.zero,
        backgroundColor: current
            ? colors.primary
            : checked
            ? colors.primary.withValues(alpha: dark ? .22 : .13)
            : colors.onSurface.withValues(
                alpha: watched
                    ? .035
                    : dark
                    ? .065
                    : .05,
              ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: named
                ? EdgeInsets.fromLTRB(12, 0, episode.vip ? 36 : 12, 0)
                : EdgeInsets.fromLTRB(4, episode.vip ? 6 : 0, 4, 0),
            child: Row(
              mainAxisAlignment: named
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              spacing: 3,
              children: [
                if (checked || current)
                  Icon(
                    checked ? Icons.check_rounded : Icons.play_arrow_rounded,
                    size: 14,
                  ),
                Flexible(
                  child: named
                      ? title
                      : FittedBox(fit: BoxFit.scaleDown, child: title),
                ),
              ],
            ),
          ),
          if (episode.vip)
            Positioned(
              right: 5,
              top: 3,
              child: Text(
                'VIP',
                style: TextStyle(
                  fontSize: 9,
                  height: 1,
                  fontWeight: FontWeight.w800,
                  color: current
                      ? colors.onPrimary
                      : dark
                      ? vipGold
                      : const Color(0xFF8A6200),
                ),
              ),
            ),
        ],
      ),
    );
    return Semantics(
      selected: highlighted,
      button: true,
      label: [
        label,
        if (current) tr('当前'),
        if (episode.vip) 'VIP',
      ].join(tr('，')),
      excludeSemantics: true,
      onTap: onPressed,
      child: Tooltip(
        message: label,
        child: selected == null
            ? button
            : MouseRegion(
                cursor: SystemMouseCursors.click,
                child: IgnorePointer(child: button),
              ),
      ),
    );
  }
}
