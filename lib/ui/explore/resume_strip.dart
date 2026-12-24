import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/drama_grid.dart';
import '../widgets/motion/list_motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/motion/poster_flight.dart';
import '../widgets/translated_text.dart';

class DesktopResumeStrip extends StatefulWidget {
  const DesktopResumeStrip({
    super.key,
    required this.entries,
    required this.onPlay,
    required this.onDetail,
    required this.onMore,
    this.entranceEpoch = 0,
  });

  final List<WatchEntry> entries;
  final ValueChanged<Drama> onPlay;
  final ValueChanged<Drama> onDetail;
  final ValueChanged<Drama> onMore;
  final int entranceEpoch;

  @override
  State<DesktopResumeStrip> createState() => _DesktopResumeStripState();
}

class _DesktopResumeStripState extends State<DesktopResumeStrip>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  AnimationController? _reveal;
  StaggerSpec _spec = StaggerSpec.zero;
  bool _animating = false;
  bool _started = false;
  int _startIndex = 0;
  double _stride = 1;
  bool _canLeft = false;
  bool _canRight = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _play();
      return;
    }
    if (_animating && Motion.reduced(context)) {
      _stop();
    }
  }

  @override
  void didUpdateWidget(covariant DesktopResumeStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entranceEpoch != oldWidget.entranceEpoch) {
      _play();
    }
  }

  void _play() {
    _stop();
    if (widget.entries.isEmpty) return;
    _startIndex = _scroll.hasClients && _stride > 0
        ? math.max(0, (_scroll.offset / _stride).floor())
        : 0;
    final visibleCount = math.max(1, widget.entries.length - _startIndex);
    final maxWave = math.min(4, visibleCount - 1);
    final spec = StaggerSpec.of(context, maxWave: maxWave, offsetY: 14);
    if (spec.isZero) return;
    _spec = spec;
    _animating = true;
    final controller = _reveal ??= (AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed || !_animating) return;
        _stop();
        if (mounted) setState(() {});
      }));
    controller.duration = spec.totalDuration;
    unawaited(controller.forward(from: 0));
  }

  void _stop() {
    _animating = false;
    _reveal?.stop();
    _spec = StaggerSpec.zero;
  }

  @override
  void dispose() {
    _stop();
    _reveal?.dispose();
    _reveal = null;
    _scroll.dispose();
    super.dispose();
  }

  void _updateArrows(ScrollMetrics metrics) {
    final left = metrics.pixels > 1;
    final right = metrics.pixels < metrics.maxScrollExtent - 1;
    if (left == _canLeft && right == _canRight) return;
    setState(() {
      _canLeft = left;
      _canRight = right;
    });
  }

  void _step(int direction, double stride) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target = (position.pixels + direction * stride).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    unawaited(
      position.moveTo(
        target,
        duration: Motion.of(context, Motion.medium),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Widget _arrowButton({
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final foreground = Theme.of(context).colorScheme.onSurface;
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: foreground,
        iconColor: foreground,
        minimumSize: const Size.square(28),
        padding: EdgeInsets.zero,
        shape: smoothShape(8),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        splashFactory: NoSplash.splashFactory,
        overlayColor: foreground,
      ),
      child: Icon(icon, size: 19),
    );
  }

  @override
  Widget build(BuildContext context) {
    const inset = DesktopPageHeader.inset;
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = math.max(0.0, constraints.maxWidth - inset * 2);
        final (columns, gap, _) = desktopGridMetrics(
          contentWidth,
          columnStride: 196,
        );
        final tileWidth = (contentWidth - gap * (columns - 1)) / columns;
        final cardWidth = tileWidth * 2 + gap;
        const cardHeight = 158.0;
        const scale = 1.05;
        final showArrows = _canLeft || _canRight;
        final stride = _stride = cardWidth + gap;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: DesktopPageHeader.sectionPadding(
                first: true,
                hasFilters: false,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        tr('继续观看'),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  ExcludeFocus(
                    excluding: !showArrows,
                    child: ExcludeSemantics(
                      excluding: !showArrows,
                      child: IgnorePointer(
                        ignoring: !showArrows,
                        child: AnimatedOpacity(
                          opacity: showArrows ? 1 : 0,
                          duration: Motion.of(context, Motion.short),
                          curve: Motion.standard,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _arrowButton(
                                icon: Icons.chevron_left_rounded,
                                onPressed: _canLeft
                                    ? () => _step(-1, stride)
                                    : null,
                              ),
                              const SizedBox(width: 4),
                              _arrowButton(
                                icon: Icons.chevron_right_rounded,
                                onPressed: _canRight
                                    ? () => _step(1, stride)
                                    : null,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: cardHeight,
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification.metrics.axis == Axis.horizontal) {
                    _updateArrows(notification.metrics);
                  }
                  return false;
                },
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (notification) {
                    if (notification.metrics.axis == Axis.horizontal) {
                      _updateArrows(notification.metrics);
                    }
                    return false;
                  },
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(
                      context,
                    ).copyWith(scrollbars: false),
                    child: ListMotion(
                      ids: widget.entries.map(
                        (entry) => 'resume-${entry.drama.id}',
                      ),
                      filter: (widget.entranceEpoch, columns),
                      builder: (changes) => ListView.separated(
                        findItemIndexCallback: changes.indexOf,
                        controller: _scroll,
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: inset),
                        itemCount: widget.entries.length,
                        separatorBuilder: (_, _) => SizedBox(width: gap),
                        itemBuilder: (context, index) {
                          final entry = widget.entries[index];
                          return changes.item(
                            StaggeredItem(
                              key: ValueKey('resume-${entry.drama.id}'),
                              progress: _animating ? _reveal : null,
                              wave: math.max(0, index - _startIndex),
                              spec: _spec,
                              child: _ResumeCard(
                                width: cardWidth,
                                height: cardHeight,
                                scale: scale,
                                entry: entry,
                                onPlay: () => widget.onPlay(entry.drama),
                                onDetail: () => widget.onDetail(entry.drama),
                                onMore: () => widget.onMore(entry.drama),
                              ),
                            ),
                            position: (i) => Offset(i * stride, 0),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ResumeCard extends StatefulWidget {
  const _ResumeCard({
    required this.width,
    required this.height,
    required this.scale,
    required this.entry,
    required this.onPlay,
    required this.onDetail,
    required this.onMore,
  });

  final double width;
  final double height;
  final double scale;
  final WatchEntry entry;
  final VoidCallback onPlay;
  final VoidCallback onDetail;
  final VoidCallback onMore;

  @override
  State<_ResumeCard> createState() => _ResumeCardState();
}

class _ResumeCardState extends State<_ResumeCard> {
  final _flight = PosterFlightAnchor();
  bool _hovered = false;

  @override
  void dispose() {
    _flight.dispose();
    super.dispose();
  }

  void _prime(double coverRadius) {
    final id = widget.entry.drama.id;
    if (id.isNotEmpty) {
      _flight.prime(id, radius: coverRadius, exploreBlur: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final entry = widget.entry;
    final drama = entry.drama;
    final total = drama.episodes;
    final next = entry.finished && entry.episode < total
        ? entry.episode + 1
        : entry.episode;
    final meta = total > 0
        ? tr('看到第 {0} 集 · 共 {1} 集', [entry.episode, total])
        : tr('看到第 {0} 集', [entry.episode]);

    final s = widget.scale;
    final pad = (12 * s).roundToDouble();
    final coverHeight = widget.height - pad * 2;
    final coverWidth = (coverHeight * 2 / 3).roundToDouble();
    final coverRadius = (10 * s).clamp(9.0, 13.0);
    final titleSize = 15 * s;
    final metaSize = 13 * s;

    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onSecondaryTap: widget.onMore,
          child: Material(
            color: colors.surfaceContainer,
            shape: smoothShape(AppRadius.item),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                _prime(coverRadius);
                widget.onPlay();
              },
              splashFactory: NoSplash.splashFactory,
              overlayColor: AppTheme.overlay(colors.onSurface),
              child: Padding(
                padding: EdgeInsets.all(pad),
                child: Row(
                  spacing: (14 * s).roundToDouble(),
                  children: [
                    SizedBox(
                      width: coverWidth,
                      height: coverHeight,
                      child: PosterFlightSlot(
                        anchor: _flight,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            DramaCover(
                              drama: drama,
                              radius: coverRadius,
                              details: false,
                              exploreBlur: true,
                            ),
                            IgnorePointer(
                              child: AnimatedOpacity(
                                opacity: _hovered ? 1 : 0,
                                duration: Motion.of(context, Motion.short),
                                child: DecoratedBox(
                                  decoration: ShapeDecoration(
                                    color: Colors.black.withValues(alpha: 0.34),
                                    shape: smoothShape(coverRadius),
                                  ),
                                  child: Center(
                                    child: AnimatedScale(
                                      scale: _hovered ? 1 : 0.88,
                                      duration: Motion.of(
                                        context,
                                        Motion.short,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      child: Icon(
                                        Icons.play_arrow_rounded,
                                        color: Colors.white,
                                        size: 32 * s,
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
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TranslatedText(
                            drama.title,
                            builder: (translation) => Text(
                              '${drama.title} · $translation',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontSize: titleSize,
                                fontWeight: FontWeight.w600,
                                height: 1.3,
                              ),
                            ),
                            placeholder: Text(
                              drama.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontSize: titleSize,
                                fontWeight: FontWeight.w600,
                                height: 1.3,
                              ),
                            ),
                          ),
                          SizedBox(height: 5 * s),
                          Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: metaSize,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          if (total > 0)
                            Padding(
                              padding: EdgeInsets.only(top: 8 * s),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(2),
                                child: LinearProgressIndicator(
                                  value: (entry.episode / total).clamp(
                                    0.0,
                                    1.0,
                                  ),
                                  minHeight: 4,
                                  color: colors.primary,
                                  backgroundColor: colors.onSurface.withValues(
                                    alpha: .10,
                                  ),
                                  stopIndicatorColor: Colors.transparent,
                                ),
                              ),
                            ),
                          const Spacer(),
                          Row(
                            children: [
                              Icon(
                                Icons.play_arrow_rounded,
                                size: 17 * s,
                                color: colors.primary,
                              ),
                              const SizedBox(width: 2),
                              Expanded(
                                child: Text(
                                  tr('继续第 {0} 集', [next]),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: metaSize,
                                    fontWeight: FontWeight.w600,
                                    color: colors.primary,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: () {
                                  _prime(coverRadius);
                                  widget.onDetail();
                                },
                                style: TextButton.styleFrom(
                                  minimumSize: Size(0, 28 * s),
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 9 * s,
                                  ),
                                  shape: smoothShape(8),
                                  visualDensity: VisualDensity.standard,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  foregroundColor: colors.onSurfaceVariant,
                                  overlayColor: colors.onSurface,
                                  splashFactory: NoSplash.splashFactory,
                                  textStyle: TextStyle(
                                    fontSize: metaSize,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                child: Text(tr('详情')),
                              ),
                            ],
                          ),
                        ],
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
