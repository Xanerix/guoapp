import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../danmaku_controller.dart';
import '../../danmaku_emoji.dart';
import '../../danmaku_models.dart';
import '../../danmaku_style.dart';
import '../../playback_preferences.dart';
import '../theme/app_theme.dart';

const danmakuMaxRows = 64;

class DanmakuFlight {
  const DanmakuFlight(this.item, this.segments, this.lane, this.width);
  final DanmakuItem item;
  final List<DanmakuSegment> segments;
  final int lane;
  final double width;
}

List<DanmakuFlight> planDanmaku(
  List<DanmakuItem> items, {
  required double width,
  required int rows,
  required double Function(List<DanmakuSegment> segments) measure,
  int lifetimeMs = danmakuLifetimeMs,
}) {
  if (!width.isFinite || width <= 0 || rows < 1) return const [];
  final lanes = List<DanmakuFlight?>.filled(
    rows.clamp(1, danmakuMaxRows),
    null,
  );
  final sorted = items.toList()..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  final seen = <String>{};
  final flights = <DanmakuFlight>[];
  var activeStart = 0;
  for (final item in sorted) {
    if (item.id.isEmpty ||
        item.text.trim().isEmpty ||
        item.timeMs < 0 ||
        !seen.add(item.id)) {
      continue;
    }
    while (activeStart < flights.length &&
        item.timeMs - flights[activeStart].item.timeMs >= lifetimeMs) {
      activeStart++;
    }
    if (flights.length - activeStart >= 24) {
      continue;
    }
    final trimmed = truncateDanmakuSegments(
      parseDanmakuSegments(item.text),
      100,
    );
    if (trimmed.isEmpty) continue;
    final segments = item.count > 1
        ? [...trimmed, DanmakuSegment.text(' ×${item.count}')]
        : trimmed;
    final size = measure(segments).ceilToDouble() + 8;
    final lane = lanes.indexWhere((previous) {
      if (previous == null) return true;
      final gap = item.timeMs - previous.item.timeMs;
      if (gap >= lifetimeMs) return true;
      return (width + previous.width) * gap / lifetimeMs - previous.width >=
              24 &&
          width - (width + size) * (lifetimeMs - gap) / lifetimeMs >= 24;
    });
    if (lane < 0) continue;
    final flight = DanmakuFlight(item, segments, lane, size);
    lanes[lane] = flight;
    flights.add(flight);
  }
  return flights;
}

TextStyle danmakuTextStyle({
  required double fontSize,
  required DanmakuStyle style,
  bool stroke = false,
}) {
  final weight = style.bold ? FontWeight.w700 : FontWeight.w500;
  final alpha = style.opacity;
  if (stroke) {
    return TextStyle(
      fontSize: fontSize,
      height: 1.2,
      fontWeight: weight,
      fontFamilyFallback: AppTheme.cjkFontFallback,
      foreground: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = style.stroke
        ..strokeJoin = StrokeJoin.round
        ..color = Colors.black.withValues(alpha: alpha),
    );
  }
  return TextStyle(
    fontSize: fontSize,
    height: 1.2,
    fontWeight: weight,
    fontFamilyFallback: AppTheme.cjkFontFallback,
    color: style.color.withValues(alpha: alpha),
    shadows: style.hasShadow
        ? [
            Shadow(
              color: Colors.black.withValues(alpha: .72 * alpha),
              blurRadius: style.shadow,
              offset: Offset(style.shadow * .3, style.shadow * .3),
            ),
          ]
        : null,
  );
}

class _EmojiImageCache {
  static final _images = <String, ui.Image>{};
  static final _failed = <String>{};
  static final _loading = <String>{};
  static final _listeners = <VoidCallback>{};

  static void addListener(VoidCallback listener) => _listeners.add(listener);
  static void removeListener(VoidCallback listener) =>
      _listeners.remove(listener);

  static ui.Image? imageFor(String asset) {
    final image = _images[asset];
    if (image != null) return image;
    if (!_failed.contains(asset) && _loading.add(asset)) {
      unawaited(_load(asset));
    }
    return null;
  }

  static bool isFailed(String asset) => _failed.contains(asset);

  static Future<void> _load(String asset) async {
    ui.Codec? codec;
    try {
      final data = await rootBundle.load(asset);
      codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
      final frame = await codec.getNextFrame();
      _images[asset] = frame.image;
    } catch (_) {
      _failed.add(asset);
    } finally {
      codec?.dispose();
      _loading.remove(asset);
      if (_listeners.isNotEmpty) {
        for (final listener in _listeners.toList()) {
          listener();
        }
      }
    }
  }
}

class DanmakuOverlay extends StatelessWidget {
  const DanmakuOverlay({
    super.key,
    required this.controller,
    required this.video,
    this.fit = VideoFit.auto,
    this.style = const DanmakuStyle(),
    this.topLimit,
  });
  final DanmakuController controller;
  final Size? video;
  final VideoFit fit;
  final DanmakuStyle style;
  final double? topLimit;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (!constraints.hasBoundedWidth ||
              !constraints.hasBoundedHeight ||
              constraints.maxWidth <= 0 ||
              constraints.maxHeight <= 0) {
            return const SizedBox.shrink();
          }
          final dpr = MediaQuery.devicePixelRatioOf(context);
          final box = constraints.biggest;
          final shown = (video == null ? VideoFit.auto : fit).size(
            box,
            video ?? const Size(9, 16),
            dpr,
          );
          final width = math.min(box.width, shown.width);
          final videoHeight = math.min(box.height, shown.height);
          final videoTop = (box.height - videoHeight) / 2;
          final top = switch (topLimit) {
            final limit? => math.min(limit, videoTop),
            null => videoTop,
          };
          final height = videoTop + videoHeight - top;
          final fontSize = (width < 600 ? 16.0 : 20.0) * style.scale;
          final scaler = MediaQuery.textScalerOf(context);
          final rowHeight = scaler.scale(fontSize) * 1.5;
          final rows = ((height * style.coverage.fraction - 8) / rowHeight)
              .floor()
              .clamp(0, danmakuMaxRows);
          return Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.only(top: top),
              child: SizedBox(
                width: width,
                height: height,
                child: _DanmakuLayer(
                  controller: controller,
                  width: width,
                  rows: rows,
                  rowHeight: rowHeight,
                  fontSize: fontSize,
                  style: style,
                  scaler: scaler,
                  dpr: dpr.isFinite && dpr > 0 ? math.min(dpr, 2.5) : 1.0,
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _DanmakuLayer extends StatefulWidget {
  const _DanmakuLayer({
    required this.controller,
    required this.width,
    required this.rows,
    required this.rowHeight,
    required this.fontSize,
    required this.style,
    required this.scaler,
    required this.dpr,
  });
  final DanmakuController controller;
  final double width;
  final int rows;
  final double rowHeight;
  final double fontSize;
  final DanmakuStyle style;
  final TextScaler scaler;
  final double dpr;

  @override
  State<_DanmakuLayer> createState() => _DanmakuLayerState();
}

typedef _MeasuredEntry = ({List<DanmakuSegment> segments, double width});

class _DanmakuLayerState extends State<_DanmakuLayer>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _elapsed = Stopwatch();
  final _measureCache = <(String, int), _MeasuredEntry>{};
  final _measurePainter = TextPainter(
    textDirection: TextDirection.ltr,
    maxLines: 1,
  );
  Timer? _nextFlight;
  _RenderDanmakuCanvas? _canvas;
  Object? _measureKey;
  Object? _layoutKey;
  List<DanmakuFlight> _schedule = const [];
  TextStyle _fillStyle = const TextStyle();
  TextStyle? _outlineStyle;
  int _revision = -1;
  int _anchorMs = 0;
  double _rate = 1;
  double _clockMs = 0;
  bool _visible = false;
  int _dataRevision = -1;
  (int, int) _window = (0, 0);
  double _windowNow = double.negativeInfinity;

  int get _lifetimeMs => (danmakuLifetimeMs / widget.style.speed).round();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _sync();
  }

  @override
  void didUpdateWidget(_DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _revision = -1;
    }
    _sync();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _halt();
    _ticker.dispose();
    _measurePainter.dispose();
    _canvas = null;
    super.dispose();
  }

  void _changed() {
    if (_sync()) setState(() {});
  }

  bool _sync() {
    final controller = widget.controller;
    var changed = false;
    if (controller.motionRevision != _revision) {
      _revision = controller.motionRevision;
      _anchorMs = controller.positionMs;
      _rate = controller.rate;
      _elapsed
        ..reset()
        ..start();
      _clockMs = _anchorMs.toDouble();
      _window = _windowAt(_clockMs);
      _canvas?.updateMotion(_clockMs, _window);
    }
    _drive();
    if (_visible != controller.visible ||
        _dataRevision != controller.dataRevision) {
      _visible = controller.visible;
      _dataRevision = controller.dataRevision;
      changed = true;
    }
    return changed;
  }

  double get _nowMs => _anchorMs + _elapsed.elapsedMicroseconds / 1000 * _rate;

  void _tick([Object? _]) {
    final now = _nowMs;
    _clockMs = now;
    _window = _windowAt(now);
    _canvas?.updateMotion(now, _window);
    _drive();
  }

  void _halt() {
    _ticker.stop();
    _nextFlight?.cancel();
    _nextFlight = null;
  }

  void _drive() {
    final (first, last) = _window;
    final moving = widget.controller.moving && widget.rows > 0;
    if (moving && first < last) {
      _nextFlight?.cancel();
      _nextFlight = null;
      if (!_ticker.isActive) _ticker.start();
      return;
    }
    _halt();
    if (!moving || last >= _schedule.length) return;
    final wait = (_schedule[last].item.timeMs - _nowMs) / _rate;
    _nextFlight = Timer(
      Duration(milliseconds: math.max(0, wait.ceil())),
      _tick,
    );
  }

  int _lowerBoundFirst(double minTimeMs) {
    var low = 0;
    var high = _schedule.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_schedule[mid].item.timeMs <= minTimeMs) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  int _upperBoundLast(int low, double now) {
    var high = _schedule.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_schedule[mid].item.timeMs <= now) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  (int, int) _windowAt(double now) {
    final length = _schedule.length;
    if (length == 0) {
      _windowNow = now;
      return (0, 0);
    }
    final lifetime = _lifetimeMs;
    int first;
    int last;
    if (now >= _windowNow && _window.$1 <= length && _window.$2 <= length) {
      first = _window.$1;
      while (first < length && now >= _schedule[first].item.timeMs + lifetime) {
        first++;
      }
      last = math.max(first, _window.$2);
      while (last < length && _schedule[last].item.timeMs <= now) {
        last++;
      }
    } else {
      first = _lowerBoundFirst(now - lifetime);
      last = _upperBoundLast(first, now);
    }
    _windowNow = now;
    return (first, last);
  }

  double _measureFast(List<DanmakuSegment> segments, TextStyle style) {
    final extent = danmakuEmojiExtent(
      fontSize: widget.fontSize,
      textScaler: widget.scaler,
    );
    if (segments.length == 1 && segments.first.text != null) {
      final text = segments.first.text!;
      if (text.isEmpty) return 0;
      _measurePainter
        ..text = TextSpan(text: text, style: style)
        ..textScaler = widget.scaler
        ..setPlaceholderDimensions(null)
        ..layout();
      return _measurePainter.width;
    }
    final spans = <InlineSpan>[];
    var placeholders = 0;
    for (final segment in segments) {
      final text = segment.text;
      if (text != null) {
        if (text.isEmpty) continue;
        spans.add(TextSpan(text: text, style: style));
        continue;
      }
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: SizedBox(width: extent, height: extent),
        ),
      );
      placeholders++;
    }
    if (spans.isEmpty) return 0;
    _measurePainter
      ..text = TextSpan(style: style, children: spans)
      ..textScaler = widget.scaler
      ..setPlaceholderDimensions(
        placeholders > 0
            ? List<PlaceholderDimensions>.filled(
                placeholders,
                PlaceholderDimensions(
                  size: Size(extent, extent),
                  alignment: PlaceholderAlignment.middle,
                ),
              )
            : null,
      )
      ..layout();
    return _measurePainter.width;
  }

  List<DanmakuFlight> _planCached(
    List<DanmakuItem> items, {
    required double width,
    required int rows,
    required int lifetimeMs,
    required TextStyle fill,
  }) {
    if (!width.isFinite || width <= 0 || rows < 1 || items.isEmpty) {
      return const [];
    }
    final measureKey = (widget.fontSize, widget.scaler, widget.style.bold);
    if (_measureKey != measureKey) {
      _measureKey = measureKey;
      _measureCache.clear();
    } else if (_measureCache.length > 1024) {
      _measureCache.clear();
    }
    final lanes = List<DanmakuFlight?>.filled(
      rows.clamp(1, danmakuMaxRows),
      null,
    );
    var alreadySorted = true;
    for (var i = 1; i < items.length; i++) {
      if (items[i].timeMs < items[i - 1].timeMs) {
        alreadySorted = false;
        break;
      }
    }
    final sorted = alreadySorted
        ? items
        : (items.toList()..sort((a, b) => a.timeMs.compareTo(b.timeMs)));
    final seen = <String>{};
    final flights = <DanmakuFlight>[];
    var activeStart = 0;
    for (final item in sorted) {
      if (item.id.isEmpty ||
          item.text.trim().isEmpty ||
          item.timeMs < 0 ||
          !seen.add(item.id)) {
        continue;
      }
      while (activeStart < flights.length &&
          item.timeMs - flights[activeStart].item.timeMs >= lifetimeMs) {
        activeStart++;
      }
      if (flights.length - activeStart >= 24) {
        continue;
      }
      final cacheKey = (item.text, item.count);
      var measured = _measureCache[cacheKey];
      if (measured == null) {
        final trimmed = truncateDanmakuSegments(
          parseDanmakuSegments(item.text),
          100,
        );
        if (trimmed.isEmpty) continue;
        final segments = item.count > 1
            ? [...trimmed, DanmakuSegment.text(' ×${item.count}')]
            : trimmed;
        final size = _measureFast(segments, fill).ceilToDouble() + 8;
        measured = (segments: segments, width: size);
        _measureCache[cacheKey] = measured;
      }
      final size = measured.width;
      var lane = -1;
      for (var i = 0; i < lanes.length; i++) {
        final previous = lanes[i];
        if (previous == null) {
          lane = i;
          break;
        }
        final gap = item.timeMs - previous.item.timeMs;
        if (gap >= lifetimeMs ||
            ((width + previous.width) * gap / lifetimeMs - previous.width >=
                    24 &&
                width - (width + size) * (lifetimeMs - gap) / lifetimeMs >=
                    24)) {
          lane = i;
          break;
        }
      }
      if (lane < 0) continue;
      final flight = DanmakuFlight(item, measured.segments, lane, size);
      lanes[lane] = flight;
      flights.add(flight);
    }
    return flights;
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (!controller.visible || widget.rows == 0) {
      _canvas = null;
      return const SizedBox.shrink();
    }
    final style = widget.style;
    final layoutKey = (
      controller,
      controller.dataRevision,
      widget.width,
      widget.rows,
      widget.rowHeight,
      widget.fontSize,
      widget.scaler,
      style,
    );
    if (_layoutKey != layoutKey) {
      _layoutKey = layoutKey;
      _fillStyle = danmakuTextStyle(fontSize: widget.fontSize, style: style);
      _outlineStyle = style.hasStroke
          ? danmakuTextStyle(
              fontSize: widget.fontSize,
              style: style,
              stroke: true,
            )
          : null;
      _schedule = _planCached(
        controller.items,
        width: widget.width,
        rows: widget.rows,
        lifetimeMs: _lifetimeMs,
        fill: _fillStyle,
      );
      _windowNow = double.negativeInfinity;
      _window = _windowAt(_clockMs);
      _drive();
    }
    return _DanmakuCanvas(
      schedule: _schedule,
      window: _window,
      clockMs: _clockMs,
      width: widget.width,
      rowHeight: widget.rowHeight,
      lifetimeMs: _lifetimeMs,
      fontSize: widget.fontSize,
      style: style,
      fill: _fillStyle,
      outline: _outlineStyle,
      scaler: widget.scaler,
      dpr: widget.dpr,
      onAttach: (canvas) => _canvas = canvas,
    );
  }
}

class _DanmakuCanvas extends LeafRenderObjectWidget {
  const _DanmakuCanvas({
    required this.schedule,
    required this.window,
    required this.clockMs,
    required this.width,
    required this.rowHeight,
    required this.lifetimeMs,
    required this.fontSize,
    required this.style,
    required this.fill,
    required this.outline,
    required this.scaler,
    required this.dpr,
    required this.onAttach,
  });

  final List<DanmakuFlight> schedule;
  final (int, int) window;
  final double clockMs;
  final double width;
  final double rowHeight;
  final int lifetimeMs;
  final double fontSize;
  final DanmakuStyle style;
  final TextStyle fill;
  final TextStyle? outline;
  final TextScaler scaler;
  final double dpr;
  final ValueChanged<_RenderDanmakuCanvas?> onAttach;

  @override
  _RenderDanmakuCanvas createRenderObject(BuildContext context) {
    final renderObject = _RenderDanmakuCanvas(
      schedule,
      window,
      clockMs,
      width,
      rowHeight,
      lifetimeMs,
      fontSize,
      style,
      fill,
      outline,
      scaler,
      dpr,
    );
    onAttach(renderObject);
    return renderObject;
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDanmakuCanvas renderObject,
  ) {
    onAttach(renderObject);
    renderObject.updateConfig(
      schedule: schedule,
      window: window,
      clockMs: clockMs,
      laneWidth: width,
      rowHeight: rowHeight,
      lifetimeMs: lifetimeMs,
      fontSize: fontSize,
      style: style,
      fill: fill,
      outline: outline,
      scaler: scaler,
      dpr: dpr,
    );
  }

  @override
  void didUnmountRenderObject(_RenderDanmakuCanvas renderObject) {
    onAttach(null);
  }
}

class _BakedDanmaku {
  _BakedDanmaku({
    required this.image,
    required this.pad,
    required this.complete,
  });
  final ui.Image image;
  final double pad;
  final bool complete;
}

class _RenderDanmakuCanvas extends RenderBox {
  _RenderDanmakuCanvas(
    this._schedule,
    this._window,
    this._clockMs,
    this._laneWidth,
    this._rowHeight,
    this._lifetimeMs,
    this._fontSize,
    this._style,
    this._fill,
    this._outline,
    this._scaler,
    this._dpr,
  );

  final _sprites = <String, _BakedDanmaku>{};
  final _fillPainter = TextPainter(
    textDirection: TextDirection.ltr,
    maxLines: 1,
  );
  final _strokePainter = TextPainter(
    textDirection: TextDirection.ltr,
    maxLines: 1,
  );
  final _fallbackPainter = TextPainter(
    textDirection: TextDirection.ltr,
    maxLines: 1,
  );
  final _spritePaint = Paint()..filterQuality = FilterQuality.low;
  final _emojiPaint = Paint()..filterQuality = FilterQuality.medium;

  List<DanmakuFlight> _schedule;
  (int, int) _window;
  double _clockMs;
  double _laneWidth;
  double _rowHeight;
  int _lifetimeMs;
  double _fontSize;
  DanmakuStyle _style;
  TextStyle _fill;
  TextStyle? _outline;
  TextScaler _scaler;
  double _dpr;
  bool _awaitingEmoji = false;

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _EmojiImageCache.addListener(_onEmojiLoaded);
  }

  @override
  void detach() {
    _EmojiImageCache.removeListener(_onEmojiLoaded);
    super.detach();
  }

  @override
  void dispose() {
    _EmojiImageCache.removeListener(_onEmojiLoaded);
    _clearSprites();
    _fillPainter.dispose();
    _strokePainter.dispose();
    _fallbackPainter.dispose();
    super.dispose();
  }

  void _onEmojiLoaded() {
    if (!_awaitingEmoji || !attached) return;
    _awaitingEmoji = false;
    var invalidated = false;
    _sprites.removeWhere((_, sprite) {
      if (sprite.complete) return false;
      sprite.image.dispose();
      invalidated = true;
      return true;
    });
    if (invalidated) markNeedsPaint();
  }

  void _clearSprites() {
    for (final sprite in _sprites.values) {
      sprite.image.dispose();
    }
    _sprites.clear();
    _awaitingEmoji = false;
  }

  void _evictOutOfWindow() {
    if (_sprites.isEmpty) return;
    final (first, last) = _window;
    if (first >= last || _schedule.isEmpty) {
      _clearSprites();
      return;
    }
    final activeIds = <String>{};
    for (var i = first; i < last; i++) {
      activeIds.add(_schedule[i].item.id);
    }
    _sprites.removeWhere((id, sprite) {
      if (activeIds.contains(id)) return false;
      sprite.image.dispose();
      return true;
    });
  }

  void updateMotion(double clockMs, (int, int) window) {
    final changed = clockMs != _clockMs || window != _window;
    _clockMs = clockMs;
    if (window != _window) {
      _window = window;
      _evictOutOfWindow();
    }
    if (changed) markNeedsPaint();
  }

  void updateConfig({
    required List<DanmakuFlight> schedule,
    required (int, int) window,
    required double clockMs,
    required double laneWidth,
    required double rowHeight,
    required int lifetimeMs,
    required double fontSize,
    required DanmakuStyle style,
    required TextStyle fill,
    required TextStyle? outline,
    required TextScaler scaler,
    required double dpr,
  }) {
    final visualChanged =
        fontSize != _fontSize ||
        style != _style ||
        scaler != _scaler ||
        dpr != _dpr;
    final scheduleChanged = !identical(schedule, _schedule);
    final geometryChanged =
        laneWidth != _laneWidth ||
        rowHeight != _rowHeight ||
        lifetimeMs != _lifetimeMs;
    final motionChanged = clockMs != _clockMs || window != _window;

    _schedule = schedule;
    _window = window;
    _clockMs = clockMs;
    _laneWidth = laneWidth;
    _rowHeight = rowHeight;
    _lifetimeMs = lifetimeMs;
    _fontSize = fontSize;
    _style = style;
    _fill = fill;
    _outline = outline;
    _scaler = scaler;
    _dpr = dpr;

    if (visualChanged) {
      _clearSprites();
    } else if (scheduleChanged || motionChanged) {
      _evictOutOfWindow();
    }
    if (visualChanged || scheduleChanged || geometryChanged || motionChanged) {
      markNeedsPaint();
    }
  }

  _BakedDanmaku? _bake(DanmakuFlight flight) {
    final extent = danmakuEmojiExtent(fontSize: _fontSize, textScaler: _scaler);
    final segments = flight.segments;
    final emojiAssets = <String>[];
    final fillSpans = <InlineSpan>[];
    final strokeStyle = _outline;
    final strokeSpans = strokeStyle != null ? <InlineSpan>[] : null;
    for (final segment in segments) {
      final text = segment.text;
      if (text != null) {
        if (text.isEmpty) continue;
        fillSpans.add(TextSpan(text: text, style: _fill));
        strokeSpans?.add(TextSpan(text: text, style: strokeStyle));
        continue;
      }
      emojiAssets.add(segment.asset!);
      final placeholder = WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: SizedBox(width: extent, height: extent),
      );
      fillSpans.add(placeholder);
      strokeSpans?.add(placeholder);
    }
    if (fillSpans.isEmpty) return null;

    final placeholders = emojiAssets.isEmpty
        ? null
        : List<PlaceholderDimensions>.filled(
            emojiAssets.length,
            PlaceholderDimensions(
              size: Size(extent, extent),
              alignment: PlaceholderAlignment.middle,
            ),
          );

    _fillPainter
      ..text = TextSpan(style: _fill, children: fillSpans)
      ..textScaler = _scaler
      ..setPlaceholderDimensions(placeholders)
      ..layout();

    final textWidth = _fillPainter.width;
    final textHeight = _fillPainter.height;
    if (textWidth <= 0 || textHeight <= 0) return null;

    if (strokeSpans != null) {
      _strokePainter
        ..text = TextSpan(style: strokeStyle, children: strokeSpans)
        ..textScaler = _scaler
        ..setPlaceholderDimensions(placeholders)
        ..layout();
    }

    final pad =
        (_style.stroke * 0.5 + (_style.hasShadow ? _style.shadow * 2.5 : 0) + 2)
            .ceilToDouble();
    final logicalW = textWidth + pad * 2;
    final logicalH = textHeight + pad * 2;
    final pixelW = (logicalW * _dpr).ceil().clamp(1, 4096);
    final pixelH = (logicalH * _dpr).ceil().clamp(1, 512);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, pixelW.toDouble(), pixelH.toDouble()),
    );
    canvas.scale(_dpr, _dpr);
    canvas.translate(pad, pad);
    if (strokeSpans != null) {
      _strokePainter.paint(canvas, Offset.zero);
    }
    _fillPainter.paint(canvas, Offset.zero);

    var complete = true;
    if (emojiAssets.isNotEmpty) {
      final boxes = _fillPainter.inlinePlaceholderBoxes ?? const [];
      final count = math.min(emojiAssets.length, boxes.length);
      for (var i = 0; i < count; i++) {
        final asset = emojiAssets[i];
        final dst = boxes[i].toRect();
        final emojiImage = _EmojiImageCache.imageFor(asset);
        if (emojiImage != null) {
          canvas.drawImageRect(
            emojiImage,
            Rect.fromLTWH(
              0,
              0,
              emojiImage.width.toDouble(),
              emojiImage.height.toDouble(),
            ),
            dst,
            _emojiPaint,
          );
        } else if (_EmojiImageCache.isFailed(asset)) {
          _fallbackPainter
            ..text = TextSpan(text: '🙂', style: _fill)
            ..textScaler = _scaler
            ..layout();
          _fallbackPainter.paint(
            canvas,
            Offset(
              dst.left + (dst.width - _fallbackPainter.width) / 2,
              dst.top + (dst.height - _fallbackPainter.height) / 2,
            ),
          );
        } else {
          complete = false;
          _awaitingEmoji = true;
        }
      }
    }

    final picture = recorder.endRecording();
    final image = picture.toImageSync(pixelW, pixelH);
    picture.dispose();
    return _BakedDanmaku(image: image, pad: pad, complete: complete);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final (first, last) = _window;
    if (first >= last || _schedule.isEmpty) return;
    final canvas = context.canvas;
    final dpr = _dpr;
    final invDpr = 1.0 / dpr;
    final lifetime = _lifetimeMs;
    final laneWidth = _laneWidth;
    final rowHeight = _rowHeight;
    final now = _clockMs;

    canvas.save();
    canvas.clipRect(offset & size);
    canvas.translate(offset.dx, offset.dy);
    canvas.scale(invDpr, invDpr);
    for (var i = first; i < last; i++) {
      final flight = _schedule[i];
      var sprite = _sprites[flight.item.id];
      if (sprite == null) {
        sprite = _bake(flight);
        if (sprite == null) continue;
        _sprites[flight.item.id] = sprite;
      }
      final progress = ((now - flight.item.timeMs) / lifetime).clamp(0.0, 1.0);
      final x = laneWidth - (laneWidth + flight.width) * progress;
      final y = 8.0 + flight.lane * rowHeight;
      canvas.drawImage(
        sprite.image,
        Offset(
          ((x - sprite.pad) * dpr).roundToDouble(),
          ((y - sprite.pad) * dpr).roundToDouble(),
        ),
        _spritePaint,
      );
    }
    canvas.restore();
  }
}
