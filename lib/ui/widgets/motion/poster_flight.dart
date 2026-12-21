import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../models.dart';
import '../../app_scope.dart';
import '../../theme/app_theme.dart';
import '../cover_image.dart';

class PosterFlightOrigin {
  PosterFlightOrigin({
    required this.dramaId,
    required this.coverKey,
    required this.hidden,
    required this.radius,
    required this.exploreBlur,
    this.sourceOverlay,
    this.sourceSize,
  });

  final String dramaId;
  final GlobalKey coverKey;
  final ValueNotifier<bool> hidden;
  final double radius;
  final bool exploreBlur;
  final WidgetBuilder? sourceOverlay;
  final Size? sourceSize;
}

class PosterFlightAnchor {
  final GlobalKey key = GlobalKey();
  final ValueNotifier<bool> hidden = ValueNotifier<bool>(false);

  void prime(
    String dramaId, {
    required double radius,
    bool exploreBlur = false,
    WidgetBuilder? sourceOverlay,
  }) {
    final ro = key.currentContext?.findRenderObject();
    final size = ro is RenderBox && ro.attached && ro.hasSize ? ro.size : null;
    PosterFlight.prime(
      PosterFlightOrigin(
        dramaId: dramaId,
        coverKey: key,
        hidden: hidden,
        radius: radius,
        exploreBlur: exploreBlur,
        sourceOverlay: sourceOverlay,
        sourceSize: size,
      ),
    );
  }

  void dispose() => hidden.dispose();
}

abstract final class PosterFlight {
  static PosterFlightOrigin? _pending;

  static void prime(PosterFlightOrigin origin) {
    _pending = origin;
    scheduleMicrotask(() {
      if (identical(_pending, origin)) _pending = null;
    });
  }

  static PosterFlightOrigin? take(String dramaId) {
    final origin = _pending;
    _pending = null;
    if (origin == null || origin.dramaId != dramaId) return null;
    return origin;
  }
}

class PosterFlightSlot extends StatelessWidget {
  const PosterFlightSlot({
    super.key,
    required this.anchor,
    required this.child,
  });

  final PosterFlightAnchor anchor;
  final Widget child;

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: anchor.key,
    child: ValueListenableBuilder<bool>(
      valueListenable: anchor.hidden,
      child: child,
      builder: (context, hidden, content) =>
          Opacity(opacity: hidden ? 0 : 1, child: content),
    ),
  );
}

class PosterFlightMetrics {
  double radius = AppRadius.item;
  bool bordered = false;
}

class PosterFlightScope extends InheritedWidget {
  const PosterFlightScope({
    super.key,
    required this.dramaId,
    required this.hasOrigin,
    required this.targetKey,
    required this.targetMetrics,
    required this.targetHidden,
    required super.child,
  });

  final String dramaId;
  final bool hasOrigin;
  final GlobalKey targetKey;
  final PosterFlightMetrics targetMetrics;
  final ValueListenable<bool> targetHidden;

  static PosterFlightScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PosterFlightScope>();

  @override
  bool updateShouldNotify(PosterFlightScope oldWidget) =>
      dramaId != oldWidget.dramaId ||
      hasOrigin != oldWidget.hasOrigin ||
      targetKey != oldWidget.targetKey ||
      targetHidden != oldWidget.targetHidden;
}

class PosterFlightTarget extends StatelessWidget {
  const PosterFlightTarget({
    super.key,
    required this.dramaId,
    required this.radius,
    this.bordered = false,
    required this.child,
  });

  final String dramaId;
  final double radius;
  final bool bordered;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = PosterFlightScope.maybeOf(context);
    if (scope == null || scope.dramaId != dramaId) return child;
    scope.targetMetrics
      ..radius = radius
      ..bordered = bordered;
    return KeyedSubtree(
      key: scope.targetKey,
      child: ValueListenableBuilder<bool>(
        valueListenable: scope.targetHidden,
        child: child,
        builder: (context, hidden, content) =>
            Opacity(opacity: hidden ? 0 : 1, child: content),
      ),
    );
  }
}

class DetailPageRoute<T> extends PageRoute<T> {
  DetailPageRoute({
    required this.drama,
    required this.builder,
    required this.openDuration,
    required this.closeDuration,
    this.origin,
    this.initialSourceGlobalRect,
  });

  static const _flightCurve = Cubic(0.22, 1.0, 0.36, 1.0);

  final Drama drama;
  final WidgetBuilder builder;
  final Duration openDuration;
  final Duration closeDuration;
  final PosterFlightOrigin? origin;
  final Rect? initialSourceGlobalRect;

  final _routeKey = GlobalKey();
  final _targetKey = GlobalKey();
  final _targetMetrics = PosterFlightMetrics();
  final _targetHidden = ValueNotifier<bool>(false);

  bool _flightEnabled = false;
  double _lastFlightT = 0;
  double _lastPageOpacity = 0;
  double? _closeStartRaw;
  double _closeStartFlightT = 1;
  double _closeStartPageOpacity = 1;

  bool get _instant =>
      openDuration == Duration.zero && closeDuration == Duration.zero;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => openDuration;

  @override
  Duration get reverseTransitionDuration => closeDuration;

  @override
  void install() {
    super.install();
    if (!_instant && origin != null) {
      _setFlightVisible(true);
    }
    controller?.addStatusListener(_handleStatus);
  }

  @override
  bool didPop(T? result) {
    if (!_instant && origin != null && _canReverseFly()) {
      _setFlightVisible(true);
    } else {
      _setFlightVisible(false);
    }
    return super.didPop(result);
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _setFlightVisible(false);
      _closeStartRaw = null;
    }
  }

  void _setFlightVisible(bool active) {
    _flightEnabled = active;
    if (_targetHidden.value != active) _targetHidden.value = active;
    final source = origin;
    if (source != null) {
      try {
        if (source.hidden.value != active) source.hidden.value = active;
      } catch (_) {}
    }
  }

  void _cancelFlightFromLayout() {
    if (!_flightEnabled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_flightEnabled) _setFlightVisible(false);
    });
  }

  bool _canReverseFly() {
    final source = origin;
    if (source == null) return false;
    final routeBox = _routeKey.currentContext?.findRenderObject();
    if (routeBox is! RenderBox || !routeBox.attached || !routeBox.hasSize) {
      return false;
    }
    final viewport = Offset.zero & routeBox.size;
    final toLocal = Matrix4.tryInvert(routeBox.getTransformTo(null));
    if (toLocal == null) return false;
    bool visibleInViewport(GlobalKey key) {
      final ro = key.currentContext?.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) return false;
      final global = MatrixUtils.transformRect(
        ro.getTransformTo(null),
        Offset.zero & ro.size,
      );
      final local = MatrixUtils.transformRect(toLocal, global);
      if (local.isEmpty) return false;
      final overlap = local.intersect(viewport);
      if (overlap.isEmpty) return false;
      final ratio =
          (overlap.width * overlap.height) / (local.width * local.height);
      return ratio >= 0.35;
    }

    return visibleInViewport(_targetKey) && visibleInViewport(source.coverKey);
  }

  @override
  void dispose() {
    controller?.removeStatusListener(_handleStatus);
    _setFlightVisible(false);
    _targetHidden.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => PosterFlightScope(
    dramaId: drama.id,
    hasOrigin: !_instant && origin != null,
    targetKey: _targetKey,
    targetMetrics: _targetMetrics,
    targetHidden: _targetHidden,
    child: Builder(builder: builder),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (_instant) return child;
    final anim = controller ?? animation;
    final source = origin;
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return ClipRect(
      key: _routeKey,
      child: AnimatedBuilder(
        animation: anim,
        child: child,
        builder: (context, page) {
          final raw = anim.value;
          final closing =
              anim.status == AnimationStatus.reverse ||
              anim.status == AnimationStatus.dismissed;
          final settled = !closing && raw >= 1.0;
          final double flightT;
          final double pageOpacity;
          if (settled) {
            _lastFlightT = 1;
            _lastPageOpacity = 1;
            _closeStartRaw = null;
            flightT = 1;
            pageOpacity = 1;
          } else if (!closing) {
            _closeStartRaw = null;
            flightT = _flightCurve.transform(raw);
            pageOpacity = _flightEnabled
                ? Curves.easeOutCubic.transform((raw / 0.58).clamp(0.0, 1.0))
                : Curves.easeOut.transform((raw / 0.72).clamp(0.0, 1.0));
            _lastFlightT = flightT;
            _lastPageOpacity = pageOpacity;
          } else {
            if (_closeStartRaw == null) {
              _closeStartRaw = raw;
              _closeStartFlightT = raw >= 1.0 ? 1.0 : _lastFlightT;
              _closeStartPageOpacity = raw >= 1.0 ? 1.0 : _lastPageOpacity;
            }
            final p = _closeStartRaw! > 0
                ? (raw / _closeStartRaw!).clamp(0.0, 1.0)
                : 0.0;
            flightT =
                _closeStartFlightT * (1.0 - _flightCurve.transform(1.0 - p));
            pageOpacity =
                _closeStartPageOpacity *
                (_flightEnabled
                    ? Curves.easeOutCubic.transform(
                        ((p - 0.14) / 0.86).clamp(0.0, 1.0),
                      )
                    : Curves.easeInQuad.transform(p));
          }

          final flying = _flightEnabled && !settled && source != null;
          final fallbackDy = flying || settled
              ? 0.0
              : (closing ? 10.0 : 14.0) * (1 - flightT);
          final wrappedPage = ExcludeFocus(
            excluding: closing,
            child: IgnorePointer(
              ignoring: closing,
              child: Opacity(
                opacity: pageOpacity.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, fallbackDy),
                  child: page,
                ),
              ),
            ),
          );

          if (source == null) return wrappedPage;

          final arc = flying
              ? math.sin(math.pi * flightT.clamp(0.0, 1.0))
              : 0.0;
          final radius = lerpDouble(
            source.radius,
            _targetMetrics.radius,
            flightT,
          )!;
          final borderAlpha = flying && _targetMetrics.bordered
              ? (dark ? .10 : .08) * flightT
              : 0.0;
          final shadowColor = arc > 0.01
              ? Colors.black.withValues(alpha: (dark ? .42 : .22) * arc)
              : null;
          final borderColor = borderAlpha > 0.002
              ? (dark ? Colors.white : Colors.black).withValues(
                  alpha: borderAlpha,
                )
              : null;
          final overlayBuilder = source.sourceOverlay;
          final overlayOpacity = !flying || overlayBuilder == null
              ? 0.0
              : closing
              ? Curves.easeOut.transform(
                  ((0.72 - flightT) / 0.64).clamp(0.0, 1.0),
                )
              : Curves.easeOut.transform(
                  (1.0 - flightT / 0.68).clamp(0.0, 1.0),
                );
          final repo = AppScope.of(context).repository;
          final currentDrama = repo.catalogUpdates.current(drama);
          final flightDrama = repo.cachedCover(currentDrama) != null
              ? currentDrama
              : drama;
          final flyingPoster = flying
              ? IgnorePointer(
                  child: Material(
                    type: MaterialType.transparency,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        DramaCover(
                          drama: flightDrama,
                          radius: 0,
                          details: false,
                        ),
                        if (overlayBuilder != null)
                          Opacity(
                            opacity: overlayOpacity,
                            child: Builder(builder: overlayBuilder),
                          ),
                      ],
                    ),
                  ),
                )
              : const SizedBox.shrink();

          return _PosterFlightLayer(
            active: flying,
            flightT: flightT,
            radius: radius,
            shadowColor: shadowColor,
            shadowBlur: 26 * arc,
            shadowOffsetY: 10 * arc,
            borderColor: borderColor,
            sourceKey: source.coverKey,
            targetKey: _targetKey,
            fallbackSourceGlobalRect: initialSourceGlobalRect,
            sourceSize: overlayBuilder != null ? source.sourceSize : null,
            onUnavailable: _cancelFlightFromLayout,
            page: wrappedPage,
            poster: flyingPoster,
          );
        },
      ),
    );
  }
}

Rect? measureGlobalRect(GlobalKey key) {
  final ro = key.currentContext?.findRenderObject();
  if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
  return MatrixUtils.transformRect(
    ro.getTransformTo(null),
    Offset.zero & ro.size,
  );
}

class _PosterFlightLayer extends MultiChildRenderObjectWidget {
  _PosterFlightLayer({
    required this.active,
    required this.flightT,
    required this.radius,
    required this.shadowColor,
    required this.shadowBlur,
    required this.shadowOffsetY,
    required this.borderColor,
    required this.sourceKey,
    required this.targetKey,
    required this.fallbackSourceGlobalRect,
    required this.sourceSize,
    required this.onUnavailable,
    required Widget page,
    required Widget poster,
  }) : super(children: [page, poster]);

  final bool active;
  final double flightT;
  final double radius;
  final Color? shadowColor;
  final double shadowBlur;
  final double shadowOffsetY;
  final Color? borderColor;
  final GlobalKey sourceKey;
  final GlobalKey targetKey;
  final Rect? fallbackSourceGlobalRect;
  final Size? sourceSize;
  final VoidCallback onUnavailable;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPosterFlight(
    active,
    flightT,
    radius,
    shadowColor,
    shadowBlur,
    shadowOffsetY,
    borderColor,
    sourceKey,
    targetKey,
    fallbackSourceGlobalRect,
    sourceSize,
    onUnavailable,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPosterFlight renderObject,
  ) {
    renderObject
      ..active = active
      ..flightT = flightT
      ..radius = radius
      ..shadowColor = shadowColor
      ..shadowBlur = shadowBlur
      ..shadowOffsetY = shadowOffsetY
      ..borderColor = borderColor
      ..sourceKey = sourceKey
      ..targetKey = targetKey
      ..fallbackSourceGlobalRect = fallbackSourceGlobalRect
      ..sourceSize = sourceSize
      ..onUnavailable = onUnavailable;
  }
}

class _PosterFlightParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderPosterFlight extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PosterFlightParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PosterFlightParentData> {
  _RenderPosterFlight(
    this._active,
    this._flightT,
    this._radius,
    this._shadowColor,
    this._shadowBlur,
    this._shadowOffsetY,
    this._borderColor,
    this._sourceKey,
    this._targetKey,
    this._fallbackSourceGlobalRect,
    this._sourceSize,
    this._onUnavailable,
  );

  bool _active;
  double _flightT;
  double _radius;
  Color? _shadowColor;
  double _shadowBlur;
  double _shadowOffsetY;
  Color? _borderColor;
  GlobalKey _sourceKey;
  GlobalKey _targetKey;
  Rect? _fallbackSourceGlobalRect;
  Size? _sourceSize;
  VoidCallback _onUnavailable;
  Rect? _lastDestRect;
  final _clipLayer = LayerHandle<ClipRSuperellipseLayer>();
  final _transformLayer = LayerHandle<TransformLayer>();

  set active(bool value) {
    if (_active == value) return;
    _active = value;
    markNeedsLayout();
  }

  set flightT(double value) {
    if (_flightT == value) return;
    _flightT = value;
    markNeedsPaint();
  }

  set radius(double value) {
    if (_radius == value) return;
    _radius = value;
    markNeedsPaint();
  }

  set shadowColor(Color? value) {
    if (_shadowColor == value) return;
    _shadowColor = value;
    markNeedsPaint();
  }

  set shadowBlur(double value) {
    if (_shadowBlur == value) return;
    _shadowBlur = value;
    markNeedsPaint();
  }

  set shadowOffsetY(double value) {
    if (_shadowOffsetY == value) return;
    _shadowOffsetY = value;
    markNeedsPaint();
  }

  set borderColor(Color? value) {
    if (_borderColor == value) return;
    _borderColor = value;
    markNeedsPaint();
  }

  set sourceKey(GlobalKey value) {
    if (_sourceKey == value) return;
    _sourceKey = value;
    markNeedsPaint();
  }

  set targetKey(GlobalKey value) {
    if (_targetKey == value) return;
    _targetKey = value;
    markNeedsPaint();
  }

  set fallbackSourceGlobalRect(Rect? value) {
    if (_fallbackSourceGlobalRect == value) return;
    _fallbackSourceGlobalRect = value;
    markNeedsLayout();
  }

  set sourceSize(Size? value) {
    if (_sourceSize == value) return;
    _sourceSize = value;
    markNeedsLayout();
  }

  set onUnavailable(VoidCallback value) {
    _onUnavailable = value;
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    _transformLayer.layer = null;
    super.dispose();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PosterFlightParentData) {
      child.parentData = _PosterFlightParentData();
    }
  }

  Rect? _globalToLocalRect(Rect? global) {
    if (global == null) return null;
    final toLocal = Matrix4.tryInvert(getTransformTo(null));
    if (toLocal == null) return null;
    return MatrixUtils.transformRect(toLocal, global);
  }

  Rect? _measureDescendant(GlobalKey key) {
    final ro = key.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    return MatrixUtils.transformRect(
      ro.getTransformTo(this),
      Offset.zero & ro.size,
    );
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final page = firstChild;
    final poster = lastChild;
    if (page != null) {
      page.layout(BoxConstraints.tight(size), parentUsesSize: false);
      (page.parentData! as _PosterFlightParentData).offset = Offset.zero;
    }
    if (poster == null || identical(poster, page)) return;
    if (!_active) {
      poster.layout(const BoxConstraints.tightFor(width: 0, height: 0));
      (poster.parentData! as _PosterFlightParentData).offset = Offset.zero;
      return;
    }
    final exact = _sourceSize;
    final double baseWidth;
    final double baseHeight;
    if (exact != null && !exact.isEmpty) {
      baseWidth = exact.width;
      baseHeight = exact.height;
    } else {
      final fallback = _fallbackSourceGlobalRect;
      baseWidth = math.max(180.0, fallback?.width ?? 180.0);
      baseHeight = fallback != null && fallback.width > 0
          ? baseWidth * (fallback.height / fallback.width)
          : baseWidth * 1.5;
    }
    poster.layout(
      BoxConstraints.tightFor(width: baseWidth, height: baseHeight),
      parentUsesSize: true,
    );
    (poster.parentData! as _PosterFlightParentData).offset = Offset.zero;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final page = firstChild;
    if (page != null) {
      final data = page.parentData! as _PosterFlightParentData;
      context.paintChild(page, data.offset + offset);
    }
    final poster = lastChild;
    if (!_active || poster == null || identical(poster, page)) {
      _clipLayer.layer = null;
      _transformLayer.layer = null;
      return;
    }
    final dest = _measureDescendant(_targetKey) ?? _lastDestRect;
    if (dest != null) _lastDestRect = dest;
    final source =
        _globalToLocalRect(measureGlobalRect(_sourceKey)) ??
        _globalToLocalRect(_fallbackSourceGlobalRect);
    if (source == null || dest == null || poster.size.isEmpty) {
      _clipLayer.layer = null;
      _transformLayer.layer = null;
      _onUnavailable();
      return;
    }
    final rect = Rect.lerp(source, dest, _flightT)!;
    if (rect.isEmpty) {
      _clipLayer.layer = null;
      _transformLayer.layer = null;
      return;
    }
    final paintRect = rect.shift(offset);
    if (_shadowColor case final shadow? when _shadowBlur > 0.1) {
      final shadowRRect = RSuperellipse.fromRectAndRadius(
        paintRect.shift(Offset(0, _shadowOffsetY)),
        Radius.circular(_radius),
      );
      context.canvas.drawRSuperellipse(
        shadowRRect,
        Paint()
          ..color = shadow
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, _shadowBlur * 0.5),
      );
    }
    final sx = rect.width / poster.size.width;
    final sy = rect.height / poster.size.height;
    final clipBounds = Offset.zero & paintRect.size;
    final clipShape = RSuperellipse.fromRectAndRadius(
      clipBounds,
      Radius.circular(_radius),
    );
    _clipLayer.layer = context.pushClipRSuperellipse(
      needsCompositing,
      paintRect.topLeft,
      clipBounds,
      clipShape,
      (clipContext, clipOffset) {
        _transformLayer.layer = clipContext.pushTransform(
          needsCompositing,
          clipOffset,
          Matrix4.diagonal3Values(sx, sy, 1),
          (innerContext, innerOffset) {
            innerContext.paintChild(poster, innerOffset);
          },
          oldLayer: _transformLayer.layer,
        );
      },
      oldLayer: _clipLayer.layer,
    );
    if (_borderColor case final border?) {
      final borderShape = RSuperellipse.fromRectAndRadius(
        paintRect.deflate(0.5),
        Radius.circular(math.max(0, _radius - 0.5)),
      );
      context.canvas.drawRSuperellipse(
        borderShape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = border,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final page = firstChild;
    if (page == null) return false;
    final data = page.parentData! as _PosterFlightParentData;
    return result.addWithPaintOffset(
      offset: data.offset,
      position: position,
      hitTest: (result, transformed) =>
          page.hitTest(result, position: transformed),
    );
  }
}
