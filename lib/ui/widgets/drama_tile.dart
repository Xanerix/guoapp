import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import '../theme/app_theme.dart';
import 'cover_image.dart';
import 'focus_ring.dart';
import 'label_fit.dart';
import 'motion/motion_widgets.dart';
import 'motion/poster_flight.dart';
import 'translated_text.dart';

const _coverRadius = AppRadius.item;

class _PosterButton extends StatefulWidget {
  const _PosterButton({
    required this.dramaId,
    required this.cover,
    required this.caption,
    required this.label,
    required this.onTap,
    this.exploreBlur = false,
    this.flightOverlay,
    this.onMore,
    this.allowMouseMore = true,
    this.focusNode,
    this.autofocus = false,
    this.checked,
  });
  final String dramaId;
  final Widget cover;
  final List<Widget> caption;
  final String label;
  final VoidCallback onTap;
  final bool exploreBlur;
  final WidgetBuilder? flightOverlay;
  final VoidCallback? onMore;
  final bool allowMouseMore;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? checked;

  @override
  State<_PosterButton> createState() => _PosterButtonState();
}

class _PosterButtonState extends State<_PosterButton> {
  final _flight = PosterFlightAnchor();
  bool _focused = false;
  bool _hovered = false;
  bool _pressed = false;
  bool _showFeedback = false;
  bool _mouseDown = false;

  @override
  void dispose() {
    _flight.dispose();
    super.dispose();
  }

  void _handleTap() {
    if (widget.dramaId.isNotEmpty) {
      _flight.prime(
        widget.dramaId,
        radius: _coverRadius,
        exploreBlur: widget.exploreBlur,
        sourceOverlay: widget.flightOverlay,
      );
    }
    widget.onTap();
  }

  @override
  Widget build(BuildContext context) {
    final television = AppScope.of(context).television;
    final visible = focusVisible(_focused);
    final layer = _pressed
        ? 0.12
        : _hovered
        ? 0.06
        : 0.0;
    final feedbackDuration = Motion.of(context, Motion.short);
    Widget poster = PosterFlightSlot(
      anchor: _flight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.cover,
          if (_showFeedback)
            IgnorePointer(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.0, end: layer),
                duration: feedbackDuration,
                curve: Motion.standard,
                onEnd: () {
                  if (mounted && !_pressed && !_hovered) {
                    setState(() => _showFeedback = false);
                  }
                },
                builder: (context, alpha, _) => DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: smoothShape(_coverRadius),
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: alpha),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    if (television) {
      poster = FocusOutline(
        visible: visible,
        radius: _coverRadius,
        child: poster,
      );
    }
    final button = InkWell(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onTap: _handleTap,
      onTapDown: (details) =>
          _mouseDown = details.kind == PointerDeviceKind.mouse,
      onLongPress: widget.onMore == null
          ? null
          : () {
              if (!_mouseDown || widget.allowMouseMore) widget.onMore?.call();
            },
      onSecondaryTap: widget.allowMouseMore ? widget.onMore : null,
      onFocusChange: (focused) {
        if (_focused != focused) setState(() => _focused = focused);
      },
      onHover: (hovered) {
        if (_hovered == hovered) return;
        setState(() {
          _hovered = hovered;
          if (hovered) _showFeedback = true;
        });
      },
      onHighlightChanged: (pressed) {
        if (_pressed == pressed) return;
        setState(() {
          _pressed = pressed;
          if (pressed) _showFeedback = true;
        });
      },
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      splashFactory: NoSplash.splashFactory,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(aspectRatio: 2 / 3, child: poster),
          ...widget.caption,
        ],
      ),
    );
    final scale = _pressed
        ? 0.982
        : _hovered && AppScope.formFactorOf(context) != FormFactor.pad
        ? 1.018
        : 1.0;
    Widget content = AnimatedScale(
      scale: scale,
      duration: feedbackDuration,
      curve: Curves.easeOutCubic,
      child: button,
    );
    if (television) {
      content = AnimatedScale(
        scale: visible ? 1.06 : 1,
        duration: const Duration(milliseconds: 120),
        child: content,
      );
    }
    if (widget.onMore != null && television) {
      content = CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): widget.onMore!,
        },
        child: content,
      );
    }
    return Semantics(
      label: widget.label,
      checked: widget.checked,
      child: content,
    );
  }
}

Widget _line(BuildContext context, String text, TextStyle style, int lines) =>
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height:
            MediaQuery.textScalerOf(context).scale(style.fontSize!) *
            style.height! *
            lines,
        child: Text(
          text,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    );

class DramaTile extends StatelessWidget {
  const DramaTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.subtitle,
    this.rank,
    this.onMore,
    this.focusNode,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.watched = false,
  });
  final Drama drama;
  final VoidCallback onTap;
  final bool showScore;
  final bool exploreBlur;
  final bool watched;
  final String? subtitle;
  final int? rank;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final bool autofocus;

  static TextStyle titleStyle(BuildContext context, {bool watched = false}) =>
      TextStyle(
        fontSize: AppScope.of(context).television ? 15 : 14,
        fontWeight: watched ? FontWeight.w400 : FontWeight.w600,
        height: 1.3,
        color: watched ? Theme.of(context).colorScheme.onSurfaceVariant : null,
      );

  static TextStyle subtitleStyle(BuildContext context) => TextStyle(
    fontSize: AppScope.of(context).television ? 13 : 12,
    height: 1.3,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  );

  static double extentFor(BuildContext context, double width) =>
      extentForMetrics(
        width,
        textScaler: MediaQuery.textScalerOf(context),
        television: AppScope.of(context).television,
      );

  static double extentForMetrics(
    double width, {
    required TextScaler textScaler,
    required bool television,
  }) {
    final title = textScaler.scale(television ? 15 : 14) * 1.3 * 2;
    final subtitle = textScaler.scale(television ? 13 : 12) * 1.3;
    return (width * 1.5 + 9 + title + 4 + subtitle).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) => _PosterButton(
    dramaId: drama.id,
    exploreBlur: exploreBlur,
    flightOverlay: (context) => DramaCover.buildOverlay(
      context,
      drama: AppScope.of(context).repository.catalogUpdates.current(drama),
      rank: rank,
      showScore: showScore,
    ),
    cover: DramaCover(
      drama: drama,
      radius: _coverRadius,
      rank: rank,
      showScore: showScore,
      exploreBlur: exploreBlur,
    ),
    label: [
      if (rank != null) tr('第{0}名', [rank]),
      drama.title,
      if (watched) tr('已看过'),
      tr('{0}集', [drama.episodes]),
      if (drama.vip) 'VIP',
      if (showScore && drama.score.isNotEmpty) tr('评分{0}', [drama.score]),
    ].join(tr('，')),
    onTap: onTap,
    onMore: onMore,
    allowMouseMore: !desktopPlatform,
    focusNode: focusNode,
    autofocus: autofocus,
    caption: [
      const SizedBox(height: 9),
      if (subtitle case final subtitle?) ...[
        _line(context, drama.title, titleStyle(context, watched: watched), 2),
        const SizedBox(height: 4),
        _line(context, subtitle, subtitleStyle(context), 1),
      ] else
        TranslatedText(
          drama.title,
          builder: (translation) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _line(
                context,
                drama.title,
                titleStyle(context, watched: watched),
                1,
              ),
              const SizedBox(height: 4),
              _line(context, translation, subtitleStyle(context), 2),
            ],
          ),
          placeholder: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _line(
                context,
                drama.title,
                titleStyle(context, watched: watched),
                2,
              ),
              const SizedBox(height: 4),
              _line(context, drama.category, subtitleStyle(context), 1),
            ],
          ),
        ),
    ],
  );
}

class ProgressPoster extends StatelessWidget {
  const ProgressPoster({
    super.key,
    required this.drama,
    required this.progress,
    required this.caption,
    this.longCaption,
    required this.onTap,
    this.tag,
    this.onMore,
    this.focusNode,
    this.width,
    this.selected,
    this.badge,
    this.cornerBadge,
  });
  final Drama drama;
  final double? progress;
  final String caption;
  final String? longCaption;
  final String? tag;
  final String? badge;
  final (String, String)? cornerBadge;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final double? width;
  final bool? selected;

  static double extentFor(BuildContext context, double width) =>
      extentForMetrics(
        width,
        textScaler: MediaQuery.textScalerOf(context),
        television: AppScope.of(context).television,
      );

  static double extentForMetrics(
    double width, {
    required TextScaler textScaler,
    required bool television,
  }) {
    final title = textScaler.scale(television ? 15 : 14) * 1.3;
    final caption = textScaler.scale(television ? 13 : 12) * 1.3;
    return (width * 1.5 + 8 + title + 2 + caption).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final captionStyle = TextStyle(
      fontSize: television ? 13 : 12,
      height: 1.3,
      color: colors.onSurfaceVariant,
    );
    List<Widget> progressOverlays(BuildContext context) => [
      if (tag case final tag?)
        Positioned(
          left: 8,
          top: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: ShapeDecoration(
              color: Colors.black.withValues(alpha: 0.55),
              shape: smoothShape(AppRadius.tag),
            ),
            child: Text(
              tag,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        ),
      if (badge case final badge? when selected == null)
        Positioned(
          right: 8,
          top: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: ShapeDecoration(
              color: colors.primary,
              shape: smoothShape(AppRadius.tag),
            ),
            child: Text(
              badge,
              style: TextStyle(
                color: colors.onPrimary,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                height: 1.3,
              ),
            ),
          ),
        ),
      if (television)
        const IgnorePointer(
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.all(Radius.circular(_coverRadius)),
              ),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [.55, 1],
                colors: [Colors.transparent, Color(0xB3000000)],
              ),
            ),
          ),
        ),
      if (cornerBadge case (final line1, final line2))
        Positioned(
          left: television ? 8 : 6,
          right: television ? 8 : 6,
          bottom: progress != null ? (television ? 16 : 8) : 6,
          child: Align(
            alignment: Alignment.bottomRight,
            child: IgnorePointer(
              child: Container(
                key: const ValueKey('poster-corner-badge'),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: ShapeDecoration(
                  color: Colors.black.withValues(alpha: 0.68),
                  shape: smoothShape(AppRadius.tag),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      line1,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: television ? 11.5 : 10.5,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    Text(
                      line2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: television ? 10.5 : 9.5,
                        fontWeight: FontWeight.w500,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      if (progress case final progress?)
        Positioned(
          left: television ? 8 : _coverRadius,
          right: television ? 8 : _coverRadius,
          bottom: television ? 8 : 0,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(television ? 2 : 1.5),
            child: LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: television ? 4 : 3,
              color: colors.primaryFixedDim,
              backgroundColor: Colors.white.withValues(alpha: 0.3),
              borderRadius: BorderRadius.zero,
              stopIndicatorColor: Colors.transparent,
            ),
          ),
        ),
    ];
    final hasProgressOverlay =
        tag != null ||
        (badge != null && selected == null) ||
        television ||
        cornerBadge != null ||
        progress != null;
    final button = _PosterButton(
      dramaId: drama.id,
      flightOverlay: hasProgressOverlay
          ? (context) => IgnorePointer(
              child: Stack(
                fit: StackFit.expand,
                children: progressOverlays(context),
              ),
            )
          : null,
      cover: Stack(
        fit: StackFit.expand,
        children: [
          DramaCover(drama: drama, radius: _coverRadius, details: false),
          ...progressOverlays(context),
          if (selected case final selected?) ...[
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: selected ? 1 : 0,
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: smoothShape(
                      _coverRadius,
                      side: BorderSide(color: colors.primary, width: 3),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 8,
              top: 8,
              child: AnimatedContainer(
                duration: Motion.of(context, Motion.short),
                curve: Motion.standard,
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: selected
                      ? colors.primary
                      : Colors.black.withValues(alpha: 0.35),
                  border: selected
                      ? null
                      : Border.all(color: Colors.white, width: 2),
                ),
                child: ToggleIconSwitcher(
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          key: const ValueKey(true),
                          size: 18,
                          color: colors.onPrimary,
                        )
                      : const SizedBox.shrink(key: ValueKey(false)),
                ),
              ),
            ),
          ],
        ],
      ),
      label: [
        drama.title,
        ?tag,
        ?badge,
        if (cornerBadge case (final line1, final line2)) ...[line1, line2],
        longCaption ?? caption,
      ].join(tr('，')),
      checked: selected,
      onTap: onTap,
      onMore: onMore,
      focusNode: focusNode,
      caption: [
        const SizedBox(height: 8),
        _line(
          context,
          drama.title,
          TextStyle(
            fontSize: television ? 15 : 14,
            fontWeight: FontWeight.w600,
            height: 1.3,
          ),
          1,
        ),
        const SizedBox(height: 2),
        if (longCaption case final long?)
          _AdaptiveLine(short: caption, long: long, style: captionStyle)
        else
          _line(context, caption, captionStyle, 1),
      ],
    );
    return switch (width) {
      final width? => SizedBox(width: width, child: button),
      null => button,
    };
  }
}

class _AdaptiveLine extends StatelessWidget {
  const _AdaptiveLine({
    required this.short,
    required this.long,
    required this.style,
  });
  final String short;
  final String long;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final shortChild = _line(context, short, style, 1);
    final longChild = _line(context, long, style, 1);
    return LayoutBuilder(
      builder: (context, constraints) =>
          labelFits(context, long, constraints.maxWidth)
          ? longChild
          : shortChild,
    );
  }
}
