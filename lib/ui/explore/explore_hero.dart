import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/drama_grid.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/poster_flight.dart';
import '../widgets/translated_text.dart';

const _shade = Color(0xFF161214);

typedef _HeroMetrics = ({
  double design,
  double height,
  double radius,
  EdgeInsets padding,
  Size cover,
  double coverRadius,
  double gap,
  double? width,
  double title,
  double meta,
  double button,
  bool detail,
});

_HeroMetrics _scale(_HeroMetrics base, double k) => (
  design: base.design,
  height: base.height * k,
  radius: base.radius * k,
  padding: base.padding * k,
  cover: base.cover * k,
  coverRadius: base.coverRadius * k,
  gap: base.gap * k,
  width: switch (base.width) {
    final width? => width * k,
    null => null,
  },
  title: base.title * k,
  meta: base.meta * k,
  button: base.button * k,
  detail: base.detail,
);

class ExploreHero extends StatelessWidget {
  const ExploreHero({
    super.key,
    required this.drama,
    required this.kicker,
    required this.meta,
    required this.action,
    required this.onPlay,
    required this.onDetail,
    this.progress,
  });
  final Drama drama;
  final String kicker;
  final String meta;
  final String action;
  final VoidCallback onPlay;
  final VoidCallback onDetail;
  final double? progress;

  _HeroMetrics _metrics(BuildContext context) =>
      switch (AppScope.formFactorOf(context)) {
        FormFactor.phone => (
          design: 358,
          height: 196,
          radius: 24,
          padding: const EdgeInsets.all(16),
          cover: const Size(109, 164),
          coverRadius: 16,
          gap: 16,
          width: null,
          title: 20,
          meta: 13,
          button: 40,
          detail: false,
        ),
        FormFactor.window => (
          design: 1312,
          height: 232,
          radius: 24,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          cover: const Size(128, 192),
          coverRadius: 18,
          gap: 24,
          width: 520,
          title: 28,
          meta: 14,
          button: 40,
          detail: true,
        ),
        FormFactor.pad => (
          design: 914,
          height: 224,
          radius: 24,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          cover: const Size(123, 184),
          coverRadius: 14,
          gap: 24,
          width: 440,
          title: 26,
          meta: 14,
          button: 48,
          detail: true,
        ),
        FormFactor.television => (
          design: 844,
          height: 116,
          radius: 20,
          padding: const EdgeInsets.fromLTRB(13, 11, 20, 11),
          cover: const Size(63, 94),
          coverRadius: 10,
          gap: 18,
          width: null,
          title: 22,
          meta: 13,
          button: 40,
          detail: true,
        ),
      };

  @override
  Widget build(BuildContext context) {
    final base = _metrics(context);
    final television = AppScope.of(context).television;
    final backdrop = CoverBackdrop(
      drama: drama,
      sigma: 40,
      overlay: LinearGradient(
        stops: base.detail ? const [0, 0.55, 1] : const [0, 1],
        colors: television
            ? [
                _shade.withValues(alpha: 0.9),
                _shade.withValues(alpha: 0.72),
                _shade.withValues(alpha: 0.54),
              ]
            : base.detail
            ? [
                _shade.withValues(alpha: 0.9),
                _shade.withValues(alpha: 0.7),
                _shade.withValues(alpha: 0.2),
              ]
            : [_shade.withValues(alpha: 0.88), _shade.withValues(alpha: 0.55)],
      ),
    );
    final body = _ExploreHeroBody(hero: this, base: base, backdrop: backdrop);
    if (AppScope.formFactorOf(context) == FormFactor.pad) {
      return _HeroScale(k: 1, child: body);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final raw = math.max(
          1.0,
          dramaTileWidth(context, constraints.maxWidth) /
              dramaTileWidth(context, base.design),
        );
        final k = (raw * 100).round() / 100;
        return _HeroScale(k: k, child: body);
      },
    );
  }

  Widget _title(
    String title,
    _HeroMetrics metrics,
    int lines, {
    double? size,
    double height = 1.3,
  }) => Text(
    title,
    maxLines: lines,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: size ?? metrics.title,
      fontWeight: FontWeight.w800,
      height: height,
      color: Colors.white,
    ),
  );

  Widget _hero(
    BuildContext context,
    _HeroMetrics metrics,
    double k,
    Widget backdrop,
    PosterFlightAnchor flight, {
    required bool playFocused,
    required ValueChanged<bool> onPlayFocusChange,
  }) {
    final colors = Theme.of(context).colorScheme;
    final buttonText = Theme.of(context).textTheme.labelLarge;
    final television = AppScope.of(context).television;
    final muted = Colors.white.withValues(alpha: 0.78);
    final pad = AppScope.formFactorOf(context) == FormFactor.pad;
    final buttonSize = Size(0, metrics.button);
    final buttonFontSize = pad
        ? 16.0
        : television
        ? 14 * k
        : metrics.meta;
    final buttonPadding = (pad ? 22 : 20) * k;
    final dimPrimary =
        television &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional &&
        !playFocused;
    void primeFlight() {
      if (drama.id.isNotEmpty) {
        flight.prime(drama.id, radius: metrics.coverRadius, exploreBlur: true);
      }
    }

    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: (television ? 14 : 12) * k,
      children: [
        FocusRing(
          radius: 999,
          child: FilledButton.icon(
            autofocus: television && ShellForeground.of(context),
            onFocusChange: television ? onPlayFocusChange : null,
            onPressed: () {
              primeFlight();
              onPlay();
            },
            style: FilledButton.styleFrom(
              backgroundColor: dimPrimary
                  ? colors.primaryFixedDim.withValues(alpha: 0.24)
                  : colors.primaryFixedDim,
              foregroundColor: dimPrimary
                  ? Colors.white
                  : colors.onPrimaryFixed,
              minimumSize: buttonSize,
              padding: EdgeInsets.fromLTRB(
                (pad ? 16 : 14) * k,
                0,
                buttonPadding,
                0,
              ),
              iconSize: (pad ? 20 : 18) * k,
              textStyle: (buttonText ?? const TextStyle()).copyWith(
                fontSize: buttonFontSize,
                fontWeight: FontWeight.w700,
              ),
            ),
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(action),
          ),
        ),
        if (metrics.detail)
          FocusRing(
            radius: 999,
            child: FilledButton(
              onPressed: () {
                primeFlight();
                onDetail();
              },
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: 0.16),
                foregroundColor: Colors.white,
                minimumSize: buttonSize,
                padding: EdgeInsets.symmetric(horizontal: buttonPadding),
                textStyle: (buttonText ?? const TextStyle()).copyWith(
                  fontSize: buttonFontSize,
                ),
              ),
              child: Text(tr('详情')),
            ),
          ),
      ],
    );

    final progressBar = switch (progress) {
      final progress? => LinearProgressIndicator(
        value: progress.clamp(0.0, 1.0),
        minHeight: 4,
        color: colors.primaryFixedDim,
        backgroundColor: Colors.white.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(2),
        stopIndicatorColor: Colors.transparent,
      ),
      null => null,
    };

    final Widget info = television
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                kicker,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: metrics.meta - k,
                  fontWeight: FontWeight.w500,
                  height: 1.2,
                  color: muted,
                ),
              ),
              SizedBox(height: 3 * k),
              TranslatedText(
                drama.title,
                builder: (translation) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 1 * k,
                  children: [
                    _title(
                      drama.title,
                      metrics,
                      1,
                      size: 19 * k,
                      height: 1.2,
                    ),
                    Text(
                      translation,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5 * k,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        color: muted,
                      ),
                    ),
                  ],
                ),
                placeholder: _title(drama.title, metrics, 1, height: 1.2),
              ),
              SizedBox(height: 4 * k),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: metrics.meta,
                  height: 1.2,
                  color: muted,
                ),
              ),
              if (progressBar != null) ...[
                SizedBox(height: 7 * k),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: 320 * k),
                  child: progressBar,
                ),
              ],
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6 * k,
            children: [
              Text(
                kicker,
                style: TextStyle(
                  fontSize: metrics.meta - 1,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                  color: muted,
                ),
              ),
              TranslatedText(
                drama.title,
                builder: (translation) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2 * k,
                  children: [
                    _title(drama.title, metrics, 1),
                    Text(
                      translation,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: metrics.meta,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                        color: muted,
                      ),
                    ),
                  ],
                ),
                placeholder: _title(
                  drama.title,
                  metrics,
                  metrics.detail ? 1 : 2,
                ),
              ),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: metrics.meta,
                  height: 1.3,
                  color: muted,
                ),
              ),
              if (progressBar != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: progressBar,
                ),
              Expanded(
                child: Align(alignment: Alignment.bottomLeft, child: actions),
              ),
            ],
          );

    return Semantics(
      container: true,
      label: kicker,
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(metrics.radius),
        child: SizedBox(
          height: metrics.height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: _shade.withValues(alpha: 0.9)),
              backdrop,
              Padding(
                padding: metrics.padding,
                child: Row(
                  crossAxisAlignment: television
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  spacing: metrics.gap,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(
                          metrics.coverRadius,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x59000000),
                            blurRadius: 20,
                            offset: Offset(0, 8),
                          ),
                        ],
                      ),
                      child: SizedBox.fromSize(
                        size: metrics.cover,
                        child: PosterFlightSlot(
                          anchor: flight,
                          child: DramaCover(
                            drama: drama,
                            radius: metrics.coverRadius,
                            details: false,
                            exploreBlur: true,
                          ),
                        ),
                      ),
                    ),
                    if (metrics.width case final width?)
                      Flexible(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: width),
                          child: info,
                        ),
                      )
                    else
                      Expanded(child: info),
                    if (television)
                      Padding(
                        padding: EdgeInsets.only(left: 6 * k),
                        child: actions,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroScale extends InheritedWidget {
  const _HeroScale({required this.k, required super.child});
  final double k;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HeroScale>()!.k;

  @override
  bool updateShouldNotify(_HeroScale oldWidget) => k != oldWidget.k;
}

class _ExploreHeroBody extends StatefulWidget {
  const _ExploreHeroBody({
    required this.hero,
    required this.base,
    required this.backdrop,
  });
  final ExploreHero hero;
  final _HeroMetrics base;
  final Widget backdrop;

  @override
  State<_ExploreHeroBody> createState() => _ExploreHeroBodyState();
}

class _ExploreHeroBodyState extends State<_ExploreHeroBody> {
  final _flight = PosterFlightAnchor();
  bool _playFocused = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightChanged);
    _flight.dispose();
    super.dispose();
  }

  void _highlightChanged(FocusHighlightMode _) {
    if (mounted) setState(() {});
  }

  void _playFocusChanged(bool focused) {
    if (_playFocused != focused) setState(() => _playFocused = focused);
  }

  @override
  Widget build(BuildContext context) {
    final k = _HeroScale.of(context);
    return widget.hero._hero(
      context,
      _scale(widget.base, k),
      k,
      widget.backdrop,
      _flight,
      playFocused: _playFocused,
      onPlayFocusChange: _playFocusChanged,
    );
  }
}
