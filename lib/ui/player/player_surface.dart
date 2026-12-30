import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../android_exo_player.dart';
import '../../app_language.dart';
import '../../media_controls.dart';
import '../../playback_preferences.dart';
import '../../playback_seek_preview.dart';
import '../../playback_session.dart';
import '../../source_account.dart';
import '../app_scope.dart';
import '../settings/source_account_view.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/choice_panel.dart';
import '../widgets/contained_slider.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'danmaku_overlay.dart';
import 'fade_presence.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_lock.dart';
import 'player_status.dart';
import 'player_video.dart';
import 'skip_settings.dart';
import 'swipe_controls.dart';
import 'window_opacity.dart';

String formatClock(Duration value) {
  final seconds = value.inSeconds;
  String two(int number) => number.toString().padLeft(2, '0');
  final clock = '${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  return seconds >= 3600 ? '${seconds ~/ 3600}:$clock' : clock;
}

enum _Popup { quality, speed, fit, skip, sleep, volume, opacity }

class PlayerSurface extends StatefulWidget {
  const PlayerSurface({
    super.key,
    required this.handle,
    required this.hint,
    this.touch = false,
    required this.fullscreen,
    required this.wide,
    required this.onFullscreen,
    this.onWide,
    this.onWheel,
    this.onPointerDown,
    this.onMiniWindow,
    required this.onSurface,
    required this.onSay,
  });
  final PlaybackHandle handle;
  final ValueListenable<String> hint;
  final bool touch;
  final bool fullscreen;
  final bool wide;
  final VoidCallback onFullscreen;
  final VoidCallback? onWide;
  final bool Function(PointerSignalEvent)? onWheel;
  final bool Function(PointerDownEvent)? onPointerDown;
  final VoidCallback? onMiniWindow;
  final VoidCallback onSurface;
  final ValueChanged<String> onSay;

  @override
  State<PlayerSurface> createState() => PlayerSurfaceState();
}

class PlayerSurfaceState extends State<PlayerSurface> {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _links = {for (final popup in _Popup.values) popup: LayerLink()};
  Timer? _hideTimer;
  Timer? _pointerTimer;
  Timer? _closeTimer;
  Timer? _tapTimer;
  Timer? _streakTimer;
  int? _primaryPointer;
  Offset? _primaryDown;
  int? _secondaryPointer;
  Offset? _secondaryDown;
  Offset? _lastDesktopTap;
  int _streak = 0;
  int _streakTaps = 0;
  bool _holding = false;
  bool _visible = true;
  bool _desktopPaused = false;
  bool _overBar = false;
  bool _moreOpen = false;
  bool _draggingOpacity = false;
  bool _overOpacity = false;
  final _opacityClick = Stopwatch();
  bool _pointer = false;
  _Popup? _popup;
  bool _hoverPopup = false;
  late final _seek = PlaybackSeekPreview(
    () => _session,
    onSettled: () {
      if (_desktopPaused) _scheduleHide();
    },
  );
  Player? _bound;
  final _textWidthCache = <(String, bool, TextScaler), double>{};

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    _session.addListener(_bind);
    _session.skipNotice.addListener(_onSkipNotice);
    _bind();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
  }

  @override
  void didUpdateWidget(PlayerSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.handle.session, _session)) {
      oldWidget.handle.session.removeListener(_bind);
      oldWidget.handle.session.skipNotice.removeListener(_onSkipNotice);
      _session.addListener(_bind);
      _session.skipNotice.addListener(_onSkipNotice);
      _bind();
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
    } else if (oldWidget.touch != widget.touch) {
      _bind();
    }
  }

  void _onSkipNotice() {
    if (!mounted) return;
    final message = _session.takePendingSkipNotice();
    if (message != null) widget.onSay(message);
  }

  void _bind() {
    _seek.syncSource();
    final paused = !widget.touch && _session.ready && _session.paused;
    if (paused != _desktopPaused) {
      _desktopPaused = paused;
      if (paused) {
        _visible = true;
        _scheduleHide();
      }
    }
    final player = _session.player;
    if (identical(player, _bound)) return;
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    for (final changes in [stream.duration, stream.buffering, stream.volume]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) _scheduleHide();
        _refresh();
      }),
    );
  }

  @override
  void dispose() {
    _session.removeListener(_bind);
    _session.skipNotice.removeListener(_onSkipNotice);
    _hideTimer?.cancel();
    _pointerTimer?.cancel();
    _closeTimer?.cancel();
    _seek.dispose();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    if (_holding) _session.endBoost();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  bool get _controlsVisible =>
      !_session.locked &&
      (_visible ||
          (widget.touch && _session.paused) ||
          _session.stalled ||
          !_session.ready);

  bool get _lockable => widget.touch && widget.fullscreen && !desktopPlatform;

  void _lock() {
    _pressEnd();
    _tapTimer?.cancel();
    _hideTimer?.cancel();
    if (_streak != 0) setState(_commitStreak);
    _close();
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(true);
    widget.onSay(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    widget.onSay(tr('已解锁'));
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    final delay = _desktopPaused
        ? const Duration(seconds: 2)
        : Duration(milliseconds: widget.touch ? 3000 : 500);
    _hideTimer = Timer(delay, () {
      if (!mounted) return;
      final state = _session.player.state;
      if (_moreOpen ||
          _popup != null ||
          _seek.value != null ||
          (!_desktopPaused &&
              (_overBar || !state.playing || state.buffering)) ||
          _session.boosting) {
        return;
      }
      setState(() => _visible = false);
    });
  }

  void _movePointer() {
    if (_desktopPaused && !_overBar) _show();
    if (!_pointer) setState(() => _pointer = true);
    _pointerTimer?.cancel();
    _pointerTimer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _pointer = false);
    });
  }

  void _show() {
    if (!mounted) return;
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _openOpacity() {
    if (_opacityClick.isRunning && _opacityClick.elapsed <= kDoubleTapTimeout) {
      _opacityClick.stop();
      resetWindowOpacity();
    } else {
      _opacityClick
        ..reset()
        ..start();
    }
    _open(_Popup.opacity);
  }

  void _open(_Popup popup, {bool hover = false}) {
    if (_moreOpen || _draggingOpacity) return;
    _closeTimer?.cancel();
    if (_popup != popup) {
      setState(() {
        _popup = popup;
        _hoverPopup = hover;
      });
    }
    _show();
  }

  void _closeLater(_Popup popup) {
    if (_draggingOpacity || _popup != popup || (widget.touch && !_hoverPopup)) {
      return;
    }
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 200), _close);
  }

  bool dismissPopup() {
    if (_popup == null) return false;
    _close();
    return true;
  }

  void _close() {
    _closeTimer?.cancel();
    if (!mounted || _popup == null) return;
    _draggingOpacity = false;
    setState(() => _popup = null);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_visible && !_session.paused && _session.ready && !_session.stalled) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _show();
    }
  }

  void _tapUp(TapUpDetails details, double width) {
    widget.onSurface();
    final x = details.localPosition.dx;
    final side = !_session.store.playbackPreferences.doubleTapSeek
        ? 0
        : x < width / 4
        ? -1
        : x > width * 3 / 4
        ? 1
        : 0;
    if (_streak != 0) {
      if (side == _streak.sign) return _streakTap(side);
      setState(_commitStreak);
    }
    if (_tapTimer?.isActive ?? false) {
      _tapTimer!.cancel();
      if (side == 0) {
        _session.togglePlayback();
      } else {
        _startStreak(side);
      }
      return;
    }
    _tapTimer = Timer(const Duration(milliseconds: 300), _toggleControls);
  }

  void _wheel(PointerSignalEvent event) {
    if (_overBar || _popup != null || _moreOpen) return;
    widget.onWheel?.call(event);
  }

  void _pointerDown(PointerDownEvent event) {
    if (_overBar || _popup != null || _moreOpen) return;
    widget.onPointerDown?.call(event);
  }

  void _desktopPointerDown(PointerDownEvent event) {
    _pointerDown(event);
    if (dismissPopup()) return;
    if (event.buttons == kPrimaryMouseButton) {
      _primaryPointer = event.pointer;
      _primaryDown = event.position;
    } else if (event.buttons == kSecondaryMouseButton) {
      _secondaryPointer = event.pointer;
      _secondaryDown = event.position;
    }
  }

  void _desktopPointerMove(PointerMoveEvent event) {
    if (event.pointer == _primaryPointer &&
        _primaryDown != null &&
        (event.position - _primaryDown!).distance > kTouchSlop) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer &&
        _secondaryDown != null &&
        (event.position - _secondaryDown!).distance > kTouchSlop) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
  }

  void _desktopPointerUp(PointerUpEvent event) {
    if (event.pointer == _primaryPointer) {
      final down = _primaryDown;
      _primaryPointer = null;
      _primaryDown = null;
      if (down == null || (event.position - down).distance > kTouchSlop) {
        return;
      }
      if ((_tapTimer?.isActive ?? false) &&
          _lastDesktopTap != null &&
          (event.position - _lastDesktopTap!).distance <= kDoubleTapSlop) {
        _tapTimer!.cancel();
        _lastDesktopTap = null;
        widget.onFullscreen();
        return;
      }
      _lastDesktopTap = event.position;
      _tapTimer?.cancel();
      _tapTimer = Timer(kDoubleTapTimeout, () {
        _lastDesktopTap = null;
        if (!mounted) return;
        widget.onSurface();
        _session.togglePlayback();
      });
      return;
    }
    if (event.pointer == _secondaryPointer) {
      final down = _secondaryDown;
      _secondaryPointer = null;
      _secondaryDown = null;
      if (down == null ||
          widget.fullscreen ||
          (event.position - down).distance > kTouchSlop) {
        return;
      }
      widget.onWide?.call();
    }
  }

  void _desktopPointerCancel(PointerCancelEvent event) {
    if (event.pointer == _primaryPointer) {
      _primaryPointer = null;
      _primaryDown = null;
    }
    if (event.pointer == _secondaryPointer) {
      _secondaryPointer = null;
      _secondaryDown = null;
    }
  }

  void _startStreak(int side) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    _streak = side;
    _streakTaps = 0;
    unawaited(HapticFeedback.selectionClick());
    _armStreak();
  }

  void _streakTap(int side) {
    _streakTaps++;
    if (_streakTaps.isEven) {
      _streak += side;
      unawaited(HapticFeedback.selectionClick());
    }
    _armStreak();
  }

  void _armStreak() {
    _streakTimer?.cancel();
    _streakTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(_commitStreak);
    });
    setState(() {});
  }

  void _commitStreak() {
    _streakTimer?.cancel();
    final steps = _streak;
    _streak = 0;
    final state = _session.player.state;
    if (steps == 0 || !_session.ready || state.duration <= Duration.zero) {
      return;
    }
    final target = (state.position.inMilliseconds + steps * 10000).clamp(
      0,
      state.duration.inMilliseconds,
    );
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _pressStart() {
    if (!_session.ready) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    _holding = true;
  }

  void _pressEnd() {
    if (!_holding) return;
    _holding = false;
    _session.endBoost();
  }

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    _close();
    widget.onSurface();
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _openDanmakuSettings() async {
    _close();
    _hideTimer?.cancel();
    _overBar = false;
    await showDanmakuSettingsDrawer(
      context,
      session: _session,
      onFailure: _saveFailed,
    );
    if (!mounted) return;
    widget.onSurface();
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      final state = _session.player.state;
      final locked = _session.locked;
      final visible = _controlsVisible;
      final popup = visible ? _popup : null;
      return MouseRegion(
        onHover: (_) => _movePointer(),
        cursor: visible || _pointer
            ? MouseCursor.defer
            : SystemMouseCursors.none,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              child: PlayerVideo(
                key: ValueKey(_session.player),
                handle: widget.handle,
                player: _session.player,
                fit: _session.videoFit,
              ),
            ),
            DanmakuOverlay(
              controller: _session.danmaku,
              video: _session.videoSize,
              fit: _session.videoFit,
              style: _session.danmakuStyle,
            ),
            if (widget.touch)
              Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: _wheel,
                onPointerDown: _pointerDown,
                child: SwipeControls(
                  session: _session,
                  enabled: !locked,
                  levels: _session.store.playbackPreferences.swipeLevels,
                  episodes:
                      widget.fullscreen &&
                      _session.store.playbackPreferences.swipeEpisodes,
                  child: LayoutBuilder(
                    builder: (context, constraints) => GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: locked
                          ? null
                          : (details) => _tapUp(details, constraints.maxWidth),
                      onLongPressStart: locked ? null : (_) => _pressStart(),
                      onLongPressEnd: locked ? null : (_) => _pressEnd(),
                      onLongPressCancel: locked ? null : _pressEnd,
                    ),
                  ),
                ),
              )
            else
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: _wheel,
                onPointerDown: _desktopPointerDown,
                onPointerMove: _desktopPointerMove,
                onPointerUp: _desktopPointerUp,
                onPointerCancel: _desktopPointerCancel,
              ),
            FadePresence(
              duration: Motion.medium,
              child: _session.ready && _session.stalled
                  ? const IgnorePointer(
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : null,
            ),
            FadePresence(
              duration: Motion.medium,
              child: _session.loading
                  ? PlaybackLoading(session: _session)
                  : null,
            ),
            FadePresence(
              duration: Motion.medium,
              child: switch (_session.error) {
                final error? => PlaybackFailure(
                  session: _session,
                  error: error,
                ),
                null => null,
              },
            ),
            _pausedMark(
              _session.ready && _session.paused && (widget.touch || !visible),
            ),
            FadePresence(
              scaleFrom: .9,
              child: _streak != 0 ? _streakBadge() : null,
            ),
            RepaintBoundary(
              child: IgnorePointer(
                ignoring: !visible,
                child: ExcludeFocus(
                  excluding: !visible,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: state.playing || _desktopPaused
                        ? Motion.of(context, const Duration(milliseconds: 180))
                        : Duration.zero,
                    child: Listener(
                      onPointerDown: widget.touch
                          ? (_) => _scheduleHide()
                          : null,
                      child: _controls(context, visible),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 80,
              child: MouseRegion(
                hitTestBehavior: HitTestBehavior.translucent,
                onEnter: (_) => _overBar = true,
                onHover: (_) => _show(),
                onExit: (_) {
                  _overBar = false;
                  _scheduleHide();
                },
              ),
            ),
            if (popup != null && widget.touch && !_hoverPopup)
              GestureDetector(behavior: HitTestBehavior.opaque, onTap: _close),
            for (final anchor in _Popup.values)
              Positioned.fill(
                key: ValueKey(anchor),
                child: _popupLayer(context, anchor, popup == anchor),
              ),
            _hint(),
            if (_session.saveWarning case final warning?) _saveWarning(warning),
            PlayerLockOverlay(
              locked: locked,
              alignments: [Alignment.centerLeft, Alignment.centerRight],
              padding: const EdgeInsets.only(left: 20, right: 20),
              onUnlock: _unlock,
              onBlocked: () => widget.onSay(tr('已锁定，点击锁图标解锁')),
            ),
          ],
        ),
      );
    },
  );

  Widget _pausedMark(bool shown) => Positioned(
    right: 20,
    bottom: 92,
    child: IgnorePointer(
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: Motion.of(context, Motion.short),
        curve: shown ? Motion.enter : Motion.exit,
        child: AnimatedScale(
          scale: shown ? 1 : .8,
          duration: Motion.of(context, Motion.short),
          curve: shown ? Motion.enter : Motion.exit,
          child: Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: .4),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.play_arrow_rounded,
              size: 42,
              color: Colors.white.withValues(alpha: .9),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _streakBadge() {
    final forward = _streak > 0;
    return IgnorePointer(
      child: Align(
        alignment: Alignment(forward ? .75 : -.75, 0),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: .5),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(
                forward
                    ? Icons.fast_forward_rounded
                    : Icons.fast_rewind_rounded,
                size: 20,
                color: Colors.white,
              ),
              Text(
                tr('{0} {1} 秒', [
                  forward ? tr('快进') : tr('快退'),
                  _streak.abs() * 10,
                ]),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context, bool visible) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: double.infinity,
              height: 200,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0xC7000000)],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_lockable)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 20),
              child: PlayerLockButton(locked: false, onPressed: _lock),
            ),
          ),
        Positioned(
          left: 6,
          right: 6,
          bottom: 52,
          height: 28,
          child: RepaintBoundary(
            child: PlaybackProgressBuilder(
              player: _session.player,
              active: visible,
              preview: _seek,
              builder: (context) => _slider(context, colors),
            ),
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 10,
          height: 48,
          child: LayoutBuilder(
            builder: (context, constraints) =>
                _toolbar(context, constraints.maxWidth, visible),
          ),
        ),
        if (widget.fullscreen &&
            (_session.preferences.showClock ||
                _session.preferences.showNetworkSpeed))
          Positioned(
            top: 12,
            right: 20,
            child: IgnorePointer(
              child: Row(
                spacing: 12,
                children: [
                  if (_session.preferences.showNetworkSpeed)
                    NetworkSpeedText(
                      session: _session,
                      active: visible,
                      style: _statusStyle,
                    ),
                  if (_session.preferences.showClock)
                    ClockText(style: _statusStyle, active: visible),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _slider(BuildContext context, ColorScheme colors) {
    final state = _session.player.state;
    final duration = state.duration;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seek.value ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final skip = skipTrackFractions(_session.skipRange, duration);
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        trackShape: SkipProgressTrackShape(
          introFraction: skip.intro,
          outroFraction: skip.outro,
          markerColor: colors.primaryFixedDim.withValues(alpha: .72),
        ),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: position,
          max: max,
          secondaryTrackValue: state.buffer.inMilliseconds.toDouble().clamp(
            0.0,
            max,
          ),
          semanticFormatterCallback: (value) =>
              formatClock(Duration(milliseconds: value.round())),
          onChangeStart: _session.ready && duration > Duration.zero
              ? (value) {
                  _hideTimer?.cancel();
                  _seek.begin(value);
                }
              : null,
          onChanged: _session.ready && duration > Duration.zero
              ? _seek.update
              : null,
          onChangeEnd: (value) {
            _seek.finish(value);
            widget.onSurface();
            _scheduleHide();
          },
        ),
      ),
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  static const _iconSlot = 48.0;

  static TextStyle _textButtonStyle(bool bold) => TextStyle(
    fontSize: 14,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
  );

  double _textWidth(String text, TextStyle style, {bool bold = false}) {
    final scaler = MediaQuery.textScalerOf(context);
    final key = (text, bold, scaler);
    final cached = _textWidthCache[key];
    if (cached != null) return cached;
    if (_textWidthCache.length > 64) _textWidthCache.clear();
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return _textWidthCache[key] = width;
  }

  double _textSlot(String text, {bool bold = false}) {
    final width = _textWidth(text, _textButtonStyle(bold), bold: bold) + 28;
    return width < 64 ? 64 : width;
  }

  Widget _toolbar(BuildContext context, double width, bool visible) {
    final colors = Theme.of(context).colorScheme;
    final state = _session.player.state;
    final playing = state.playing;
    final ready = _session.ready;
    final sleeping = _session.sleepAt != null || _session.sleepAtEpisodeEnd;
    final elapsedSample = formatClock(state.duration);
    final clockSample = '$elapsedSample / $elapsedSample';
    final clockStyle = TextStyle(
      fontSize: 13,
      color: Colors.white.withValues(alpha: .86),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final speed = '${_session.speed}x';
    final desktop = !widget.touch;
    final speedWidth = _textSlot(speed, bold: true);
    final qualityLabel = _session.formatQualityLabel(compact: desktop);
    final qualityWidth = _textSlot(qualityLabel);
    final canWide = desktop && !widget.fullscreen && widget.onWide != null;
    final hasBackground = MediaControls.backgroundToggleSupported;
    final hasMini = widget.onMiniWindow != null;
    final hasOpacity =
        desktop && defaultTargetPlatform == TargetPlatform.windows;
    final clockWidth = _textWidth(clockSample, clockStyle);
    final baseWidth = _iconSlot * (desktop ? 5 : 4) + 8;
    final extrasWidth =
        speedWidth +
        qualityWidth +
        (canWide ? _iconSlot : 0) +
        (_session.danmakuSupported ? _iconSlot * 2 + 4 : 0) +
        (_session.audio ? 0 : _iconSlot) +
        _iconSlot * 2 +
        (hasMini ? _iconSlot : 0) +
        (hasOpacity ? _iconSlot : 0) +
        (hasBackground ? _iconSlot : 0) +
        (castSupported ? _iconSlot : 0);
    final more = desktop && width < baseWidth + clockWidth + extrasWidth;
    final clockRoom = width - baseWidth - (more ? _iconSlot : 0);
    var room = clockRoom - clockWidth;
    bool fits(double slot) {
      if (room < slot) {
        room = 0;
        return false;
      }
      room -= slot;
      return true;
    }

    final showDesktopMini = desktop && hasMini && fits(_iconSlot);
    final showSpeed = fits(speedWidth);
    final showQuality = fits(qualityWidth);
    final showWide = canWide && fits(_iconSlot);
    final showOpacity = hasOpacity && fits(_iconSlot);
    final showDanmaku = _session.danmakuSupported && fits(_iconSlot + 4);
    final showDanmakuSettings = showDanmaku && fits(_iconSlot);
    final showFit = !_session.audio && fits(_iconSlot);
    final showSkip = fits(_iconSlot);
    final showMiniWindow = desktop
        ? showDesktopMini
        : hasMini && fits(_iconSlot);
    final showSleep = fits(_iconSlot);
    final showBackground = hasBackground && fits(_iconSlot);
    final showCast = castSupported && fits(_iconSlot);
    final danmakuLabel = _session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕');
    final backgroundLabel = _session.backgroundPlayback
        ? tr('关闭后台播放')
        : tr('开启后台播放');
    final portrait = _session.aspectRatio < 1;
    final wideLabel = portrait
        ? (widget.wide ? tr('退出竖屏适配') : tr('适配竖屏'))
        : (widget.wide ? tr('退出宽屏') : tr('宽屏'));
    final fitLabel = tr('画面比例 · {0}', [_session.videoFit.label]);
    final skipLabel = tr('跳过片头片尾 · {0}', [
      skipRangeSummary(_session.skipRange),
    ]);
    void toggleDanmaku() => unawaited(_change(_session.toggleDanmaku));
    void toggleBackground() => unawaited(
      _change(() async {
        final next = !_session.backgroundPlayback;
        await _session.setBackgroundPlayback(next);
        widget.onSay(next ? tr('已开启后台播放') : tr('已关闭后台播放'));
      }),
    );
    void cast() {
      _close();
      unawaited(startCast(context, _session));
    }

    return Row(
      children: [
        _icon(
          Icons.skip_previous_rounded,
          tr('上一集'),
          _session.hasPrevious ? () => unawaited(_session.previous()) : null,
        ),
        _icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          playing ? tr('暂停') : tr('播放'),
          ready ? _session.togglePlayback : null,
          size: 48,
          iconSize: 30,
          animated: true,
        ),
        _icon(
          Icons.skip_next_rounded,
          tr('下一集'),
          _session.hasNext ? () => unawaited(_session.next()) : null,
        ),
        const SizedBox(width: 8),
        if (clockRoom >= _textWidth(elapsedSample, clockStyle))
          PlaybackProgressBuilder(
            player: _session.player,
            active: visible,
            preview: _seek,
            listenBuffer: false,
            builder: (context) {
              final current = _session.player.state;
              final position = _seek.position ?? current.position;
              final elapsed = formatClock(position);
              final full = '$elapsed / ${formatClock(current.duration)}';
              return Text(
                clockRoom >= clockWidth ? full : elapsed,
                semanticsLabel: full,
                maxLines: 1,
                style: clockStyle,
              );
            },
          ),
        if (showDanmaku) ...[
          const SizedBox(width: 4),
          _icon(
            _session.danmakuEnabled
                ? Icons.subtitles_rounded
                : Icons.subtitles_off_rounded,
            danmakuLabel,
            toggleDanmaku,
            color: _session.danmakuEnabled ? colors.primary : null,
            animated: true,
          ),
          if (showDanmakuSettings)
            _icon(
              Icons.tune_rounded,
              tr('弹幕设置'),
              () => unawaited(_openDanmakuSettings()),
            ),
        ],
        const Spacer(),
        if (showQuality)
          _popupTarget(
            _Popup.quality,
            _text(
              qualityLabel,
              tr('清晰度'),
              ready && !_session.local ? () => _open(_Popup.quality) : null,
            ),
          ),
        if (showSpeed)
          _popupTarget(
            _Popup.speed,
            _text(
              speed,
              tr('倍速'),
              ready ? () => _open(_Popup.speed) : null,
              bold: true,
            ),
          ),
        if (showFit)
          _popupTarget(
            _Popup.fit,
            _icon(
              Icons.aspect_ratio_rounded,
              fitLabel,
              () => _open(_Popup.fit),
              color: _session.videoFit == VideoFit.auto ? null : colors.primary,
            ),
          ),
        if (showSkip)
          _popupTarget(
            _Popup.skip,
            _icon(
              Icons.double_arrow_rounded,
              skipLabel,
              () => _open(_Popup.skip),
              color: _session.skipRange.enabled ? colors.primary : null,
            ),
          ),
        if (showSleep)
          _popupTarget(
            _Popup.sleep,
            _icon(
              sleeping ? Icons.bedtime_rounded : Icons.bedtime_outlined,
              sleepTimerLabel(_session),
              () => _open(_Popup.sleep),
              color: sleeping ? colors.primary : null,
              animated: true,
            ),
          ),
        if (showBackground)
          _icon(
            _session.backgroundPlayback
                ? Icons.headphones_rounded
                : Icons.headphones_outlined,
            backgroundLabel,
            toggleBackground,
            color: _session.backgroundPlayback ? colors.primary : null,
            animated: true,
          ),
        if (desktop)
          _popupTarget(
            _Popup.volume,
            _icon(
              state.volume == 0
                  ? Icons.volume_off_rounded
                  : Icons.volume_up_rounded,
              state.volume == 0 ? tr('取消静音') : tr('静音'),
              () => _session.toggleMute(),
              animated: true,
            ),
          ),
        if (showOpacity)
          _popupTarget(
            _Popup.opacity,
            _icon(Icons.opacity_rounded, tr('窗口不透明度'), _openOpacity),
          ),
        if (showMiniWindow)
          _icon(
            Icons.picture_in_picture_alt_rounded,
            tr('画中画'),
            widget.onMiniWindow,
          ),
        if (showCast) _icon(Icons.cast_rounded, tr('投屏'), cast),
        if (more)
          _moreButton([
            if (!showQuality)
              (
                tr('清晰度'),
                ready && !_session.local ? () => _open(_Popup.quality) : null,
                _Popup.quality,
              ),
            if (!showSpeed)
              (
                tr('倍速'),
                ready ? () => _open(_Popup.speed) : null,
                _Popup.speed,
              ),
            if (!showDanmaku && _session.danmakuSupported)
              (danmakuLabel, toggleDanmaku, null),
            if (!showDanmakuSettings && _session.danmakuSupported)
              (tr('弹幕设置'), _openDanmakuSettings, null),
            if (!showFit && !_session.audio)
              (fitLabel, () => _open(_Popup.fit), _Popup.fit),
            if (!showSkip) (skipLabel, () => _open(_Popup.skip), _Popup.skip),
            if (!showSleep)
              (
                sleepTimerLabel(_session),
                () => _open(_Popup.sleep),
                _Popup.sleep,
              ),
            if (!showBackground && hasBackground)
              (backgroundLabel, toggleBackground, null),
            if (!showOpacity && hasOpacity)
              (tr('窗口不透明度'), () => _open(_Popup.opacity), _Popup.opacity),
            if (!showMiniWindow && hasMini)
              (tr('画中画'), widget.onMiniWindow, null),
            if (!showCast && castSupported) (tr('投屏'), cast, null),
            if (!showWide && canWide) (wideLabel, widget.onWide, null),
          ]),
        if (showWide)
          _icon(
            portrait
                ? Icons.stay_current_portrait_rounded
                : Icons.width_wide_rounded,
            wideLabel,
            widget.onWide,
            color: widget.wide ? colors.primary : null,
          ),
        _icon(
          widget.fullscreen
              ? Icons.fullscreen_exit_rounded
              : Icons.fullscreen_rounded,
          widget.fullscreen ? tr('退出全屏') : tr('全屏'),
          widget.onFullscreen,
          animated: true,
        ),
      ],
    );
  }

  Widget _moreButton(List<(String, VoidCallback?, _Popup?)> actions) {
    Widget button = Builder(
      builder: (context) => _icon(Icons.more_horiz_rounded, tr('更多'), () async {
        _moreOpen = true;
        _close();
        final action = await showAnchoredPanel<VoidCallback>(
          context: context,
          width: 256,
          theme: playerTheme(context),
          menu: true,
          builder: (_) => SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (label, action, popup) in actions)
                  PopupMenuItem<VoidCallback>(
                    value: action,
                    enabled: action != null,
                    height: 38,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: const TextStyle(fontSize: 14),
                          ),
                        ),
                        if (popup != null)
                          const Icon(Icons.chevron_right_rounded, size: 17),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
        if (!mounted) return;
        _moreOpen = false;
        widget.onSurface();
        _scheduleHide();
        if (context.mounted) action?.call();
      }),
    );
    for (final (_, _, popup) in actions) {
      if (popup != null) {
        button = CompositedTransformTarget(link: _links[popup]!, child: button);
      }
    }
    return button;
  }

  void _popupExit(_Popup popup) {
    if (popup == _Popup.opacity) _overOpacity = false;
    _closeLater(popup);
  }

  Widget _popupTarget(_Popup popup, Widget child) {
    final enabled =
        popup == _Popup.opacity ||
        (_session.ready && (popup != _Popup.quality || !_session.local));
    return CompositedTransformTarget(
      link: _links[popup]!,
      child: MouseRegion(
        onEnter: enabled
            ? (event) {
                if (event.kind == PointerDeviceKind.mouse) {
                  if (popup == _Popup.opacity) _overOpacity = true;
                  _open(popup, hover: true);
                }
              }
            : null,
        onExit: (_) => _popupExit(popup),
        child: child,
      ),
    );
  }

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 44,
    double iconSize = 24,
    Color? color,
    bool animated = false,
  }) {
    final button = IconButton(
      tooltip: widget.touch ? null : label,
      onPressed: onPressed,
      icon: animated
          ? ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon)))
          : Icon(icon),
      iconSize: iconSize,
      color: color ?? Colors.white,
      disabledColor: Colors.white.withValues(alpha: .36),
      style: IconButton.styleFrom(
        fixedSize: Size.square(size),
        overlayColor: widget.touch ? Colors.transparent : Colors.white,
        splashFactory: widget.touch ? null : NoSplash.splashFactory,
      ),
    );
    return Semantics(
      label: label,
      button: true,
      excludeSemantics: true,
      onTap: onPressed,
      enabled: onPressed != null,
      child: widget.touch
          ? button
          : _HoverScale(enabled: onPressed != null, child: button),
    );
  }

  Widget _text(
    String text,
    String label,
    VoidCallback? onPressed, {
    bool bold = false,
  }) {
    final button = TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        fixedSize: const Size.fromHeight(40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white.withValues(alpha: .6),
        overlayColor: widget.touch ? Colors.transparent : Colors.white,
        splashFactory: widget.touch ? null : NoSplash.splashFactory,
        textStyle: _textButtonStyle(bold),
      ),
      child: Text(text),
    );
    return Semantics(
      label: label,
      button: true,
      child: widget.touch
          ? button
          : _HoverScale(enabled: onPressed != null, child: button),
    );
  }

  Widget _popupLayer(BuildContext context, _Popup anchor, bool active) {
    final verticalSlider = anchor == _Popup.volume || anchor == _Popup.opacity;
    final right = anchor == _Popup.skip || (!widget.touch && !verticalSlider);
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.topLeft,
        child: CompositedTransformFollower(
          link: _links[anchor]!,
          showWhenUnlinked: false,
          targetAnchor: right ? Alignment.topRight : Alignment.topCenter,
          followerAnchor: right
              ? Alignment.bottomRight
              : Alignment.bottomCenter,
          offset: const Offset(0, -6),
          child: FadePresence(
            scaleFrom: .92,
            alignment: Alignment.bottomCenter,
            child: !active
                ? null
                : MouseRegion(
                    onEnter: (_) {
                      if (anchor == _Popup.opacity) _overOpacity = true;
                      _closeTimer?.cancel();
                    },
                    onExit: (_) => _popupExit(anchor),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: (constraints.maxHeight - 74).clamp(
                          0.0,
                          double.infinity,
                        ),
                      ),
                      child: _popupBody(context, anchor),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _popupBody(BuildContext context, _Popup popup) {
    final body = switch (popup) {
      _Popup.volume => _volume(context),
      _Popup.opacity => WindowOpacitySlider(
        onDragging: (dragging) {
          _draggingOpacity = dragging;
          if (dragging) {
            _closeTimer?.cancel();
          } else if (!_overOpacity) {
            _closeLater(_Popup.opacity);
          }
        },
      ),
      _Popup.speed => _options<double>(
        values: playbackSpeedOptions(_session.speed).reversed.toList(),
        selected: _session.speed,
        label: (value) => '${value}x',
        onSelected: (value) => _change(() => _session.setSpeed(value)),
      ),
      _Popup.quality => _options<int>(
        values: [..._session.qualities, 0],
        selected: _session.quality,
        label: (value) => value == 0 ? tr('自动') : '${value}P',
        onSelected: (value) => _change(() => _session.setQuality(value)),
      ),
      _Popup.fit => _options<VideoFit>(
        values: VideoFit.values,
        selected: _session.videoFit,
        label: (value) => value.label,
        onSelected: (value) => _change(() => _session.setVideoFit(value)),
      ),
      _Popup.skip => () {
        final dark = playerTheme(context);
        final maxHeight = (MediaQuery.sizeOf(context).height - 120).clamp(
          180.0,
          440.0,
        );
        return Theme(
          data: dark,
          child: DefaultTextStyle.merge(
            style: TextStyle(color: dark.colorScheme.onSurface),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 316, maxHeight: maxHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    if (widget.touch)
                      Row(
                        spacing: 6,
                        children: [
                          const Icon(
                            Icons.double_arrow_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                          Expanded(
                            child: Text(
                              tr('跳过片头片尾'),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          if (_session.skipRange.enabled)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: dark.colorScheme.primary.withValues(
                                  alpha: .2,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                tr('已开启'),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: dark.colorScheme.primary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    SkipSettingsPanel(
                      session: _session,
                      onFailure: _saveFailed,
                      overlay: true,
                      desktopMenu: !widget.touch,
                      onFeedback: widget.onSay,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }(),
      _Popup.sleep => _options<SleepChoice>(
        values: sleepChoices,
        selected: sleepChoices.firstWhere(
          (choice) => choice.selected(_session),
        ),
        label: (value) => value.label,
        onSelected: (value) => _change(() async => value.apply(_session)),
      ),
    };
    return Material(
      color: const Color(0xE0141414),
      shape: smoothShape(12),
      child: Padding(padding: const EdgeInsets.all(6), child: body),
    );
  }

  Widget _options<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required void Function(T) onSelected,
  }) {
    final colors = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      primary: false,
      child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final value in values)
              InkWell(
                customBorder: smoothShape(8),
                hoverColor: Colors.white.withValues(alpha: .14),
                onTap: () => onSelected(value),
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 72,
                    minHeight: 36,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  child: Text(
                    label(value),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: value == selected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: value == selected ? colors.primary : Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _volume(BuildContext context) {
    final volume = _session.player.state.volume.clamp(0.0, 100.0);
    return SizedBox(
      width: 44,
      height: 156,
      child: Column(
        children: [
          Text(
            '${volume.round()}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: -1,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: Colors.white,
                  thumbColor: Colors.white,
                  inactiveTrackColor: Colors.white.withValues(alpha: .25),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: ContainedSlider(
                  slider: Slider(
                    value: volume,
                    max: 100,
                    semanticFormatterCallback: (value) =>
                        tr('音量 {0}%', [value.round()]),
                    onChanged: _session.setVolume,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hint() => ValueListenableBuilder(
    valueListenable: widget.hint,
    builder: (context, hint, _) {
      final boosting = _session.boosting;
      final text = boosting ? tr('倍速播放中') : hint;
      return FadePresence(
        child: text.isEmpty
            ? null
            : IgnorePointer(
                child: Align(
                  alignment: const Alignment(0, -.5),
                  child: AnimatedContainer(
                    duration: Motion.of(context, Motion.medium),
                    curve: Motion.standard,
                    padding: boosting
                        ? const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          )
                        : const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                    decoration: ShapeDecoration(
                      color: Colors.black.withValues(
                        alpha: boosting ? .6 : .72,
                      ),
                      shape: smoothShape(boosting ? 10 : 12),
                    ),
                    child: Text(
                      text,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: boosting ? 13 : 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
      );
    },
  );

  Widget _saveWarning(String warning) => Positioned(
    top: 12,
    left: 12,
    right: 12,
    child: Align(
      alignment: Alignment.topCenter,
      child: Material(
        color: const Color(0xE6322424),
        shape: smoothShape(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  warning,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: _session.saveProgress,
                child: Text(tr('重试保存')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class PlaybackProgressBuilder extends StatefulWidget {
  const PlaybackProgressBuilder({
    super.key,
    required this.player,
    required this.builder,
    this.active = true,
    this.listenBuffer = true,
    this.minInterval = Duration.zero,
    this.preview,
  });
  final Player player;
  final WidgetBuilder builder;
  final bool active;
  final bool listenBuffer;
  final Duration minInterval;
  final PlaybackSeekPreview? preview;

  @override
  State<PlaybackProgressBuilder> createState() =>
      _PlaybackProgressBuilderState();
}

class _PlaybackProgressBuilderState extends State<PlaybackProgressBuilder> {
  final List<StreamSubscription<Duration>> _subscriptions = [];
  final Stopwatch _throttle = Stopwatch();
  Timer? _pendingRefresh;
  AndroidExoPlayer? _highFreqTarget;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(PlaybackProgressBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.player, widget.player) ||
        oldWidget.active != widget.active ||
        oldWidget.listenBuffer != widget.listenBuffer ||
        oldWidget.minInterval != widget.minInterval) {
      _listen();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _listen() {
    _cancel();
    if (!widget.active) return;
    if (widget.minInterval < const Duration(seconds: 1)) {
      final platform = widget.player.platform;
      if (platform is AndroidExoPlayer) {
        _highFreqTarget = platform;
        platform.addProgressConsumer();
      }
    }
    final stream = widget.player.stream;
    final streams = [stream.position, if (widget.listenBuffer) stream.buffer];
    for (final changes in streams) {
      _subscriptions.add(changes.listen(_onProgress));
    }
  }

  void _onProgress(Duration _) {
    if (!mounted || !widget.active || _pendingRefresh != null) return;
    final interval = widget.minInterval;
    if (_throttle.isRunning) {
      final remaining = interval - _throttle.elapsed;
      if (remaining > Duration.zero) {
        _pendingRefresh = Timer(remaining, _refreshProgress);
        return;
      }
    }
    _refreshProgress();
  }

  void _refreshProgress() {
    _pendingRefresh = null;
    if (!mounted || !widget.active) return;
    if (widget.minInterval > Duration.zero) {
      _throttle
        ..reset()
        ..start();
    }
    setState(() {});
  }

  void _cancel() {
    _pendingRefresh?.cancel();
    _pendingRefresh = null;
    final target = _highFreqTarget;
    if (target != null) {
      _highFreqTarget = null;
      target.removeProgressConsumer();
    }
    _throttle
      ..stop()
      ..reset();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    if (preview == null || !widget.active) return widget.builder(context);
    return ListenableBuilder(
      listenable: preview,
      builder: (context, _) => widget.builder(context),
    );
  }
}

class PlaybackLoading extends StatelessWidget {
  const PlaybackLoading({super.key, required this.session});
  final PlaybackSession session;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black.withValues(alpha: .78),
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            session.loadingMessage,
            style: const TextStyle(color: Colors.white, fontSize: 14),
          ),
        ],
      ),
    ),
  );
}

class PlaybackFailure extends StatelessWidget {
  const PlaybackFailure({
    super.key,
    required this.session,
    required this.error,
    this.retryFocus,
  });
  final PlaybackSession session;
  final String error;
  final FocusNode? retryFocus;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: Colors.black.withValues(alpha: .9),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.play_disabled_rounded,
                size: 48,
                color: colors.primary,
              ),
              const SizedBox(height: 16),
              Text(
                tr('暂时无法播放'),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Text(
                  error,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .78),
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (session.loginRequired &&
                      sourceAccountAvailable(session.detail.drama.source))
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: () async {
                        if (await showSourceAccountLogin(
                              context,
                              source: session.detail.drama.source,
                            ) !=
                            null) {
                          await session.retry();
                        }
                      },
                      child: Text(tr('去登录')),
                    )
                  else
                    FilledButton(
                      focusNode: retryFocus,
                      onPressed: session.retry,
                      child: Text(
                        session.localFailure ? tr('重试本地播放') : tr('重试'),
                      ),
                    ),
                  if (!session.loginRequired && session.currentPosition > 0)
                    TextButton(
                      onPressed: session.retryFromStart,
                      child: Text(tr('从头播放')),
                    ),
                  if (session.localFailure)
                    TextButton(
                      onPressed: session.switchOnline,
                      child: Text(tr('改为在线播放')),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HoverScale extends StatefulWidget {
  const _HoverScale({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  State<_HoverScale> createState() => _HoverScaleState();
}

class _HoverScaleState extends State<_HoverScale> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: AnimatedScale(
      scale: _hovered && widget.enabled ? 1.06 : 1,
      duration: Motion.of(context, const Duration(milliseconds: 120)),
      child: widget.child,
    ),
  );
}
