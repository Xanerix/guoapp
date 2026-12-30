import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_language.dart';
import '../../picture_in_picture.dart';
import '../../desktop_player_bindings.dart';
import '../../playback_session.dart';
import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import 'playback_handle.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'player_input.dart';
import 'window_opacity.dart';

bool playerVisible(AppLifecycleState? state) =>
    state == null ||
    state == AppLifecycleState.resumed ||
    state == AppLifecycleState.inactive ||
    PictureInPicture.instance.active;

Widget _video(PlaybackHandle handle) => PlayerVideo(
  key: ValueKey(handle.session.player),
  handle: handle,
  player: handle.session.player,
);

const _spinner = IgnorePointer(
  child: Center(
    child: SizedBox.square(
      dimension: 28,
      child: CircularProgressIndicator(strokeWidth: 3),
    ),
  ),
);

class PictureInPictureView extends StatelessWidget {
  const PictureInPictureView({super.key, required this.handle});
  final PlaybackHandle handle;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: handle.session,
    builder: (context, _) {
      final session = handle.session;
      return ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _video(handle),
            if (session.loading || session.ready && session.stalled) _spinner,
          ],
        ),
      );
    },
  );
}

class MiniWindowView extends StatefulWidget {
  const MiniWindowView({
    super.key,
    required this.handle,
    required this.onRestore,
    required this.onClose,
  });
  final PlaybackHandle handle;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  @override
  State<MiniWindowView> createState() => _MiniWindowViewState();
}

class _MiniWindowViewState extends State<MiniWindowView> {
  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.mini,
  );
  Timer? _hideTimer;
  bool _controlsShown = false;
  bool _opacityOpen = false;
  bool _draggingOpacity = false;
  double? _seekValue;
  bool _passthrough = PictureInPicture.instance.windowPassthrough;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    PictureInPicture.instance.addListener(_pipChanged);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    PictureInPicture.instance.removeListener(_pipChanged);
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }

  void _pointerActivity(PointerEvent event) {
    if (event.delta != Offset.zero) _showControls();
  }

  void _showControls() {
    if (_passthrough) return;
    if (!_controlsShown) setState(() => _controlsShown = true);
    _hideTimer?.cancel();
    if (!_draggingOpacity) {
      _hideTimer = Timer(const Duration(seconds: 2), _hideControls);
    }
  }

  void _hideControls() {
    _hideTimer?.cancel();
    if (_draggingOpacity) return;
    if (_controlsShown || _opacityOpen) {
      setState(() {
        _controlsShown = false;
        _opacityOpen = false;
      });
    }
  }

  void _pipChanged() {
    final passthrough = PictureInPicture.instance.windowPassthrough;
    if (passthrough == _passthrough) return;
    _hideTimer?.cancel();
    setState(() {
      _passthrough = passthrough;
      _controlsShown = false;
      _opacityOpen = false;
      _draggingOpacity = false;
      _seekValue = null;
    });
  }

  bool _key(KeyEvent event) {
    if (!mounted ||
        PlayerKeyClaim.isClaimed(event) ||
        ModalRoute.of(context)?.isCurrent == false ||
        focusedTextField() != null) {
      return false;
    }
    final down = event is KeyDownEvent;
    final keyboard = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (down) widget.onRestore();
      PlayerKeyClaim.claim(event);
      return true;
    }
    final action = _inputs.bindings.resolveKey(event, PlayerInputScope.mini);
    if (action == null) return false;
    if (down || action.repeats && event is KeyRepeatEvent) {
      _inputs.invoke(action);
    }
    PlayerKeyClaim.claim(event);
    return true;
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) widget.onRestore();
    },
    child: MouseRegion(
      onEnter: _pointerActivity,
      onHover: _pointerActivity,
      onExit: (_) => _hideControls(),
      child: ListenableBuilder(
        listenable: _session,
        builder: (context, _) => StreamBuilder<bool>(
          stream: _session.player.stream.playing,
          initialData: _session.player.state.playing,
          builder: (context, snapshot) =>
              _body(context, playing: snapshot.data ?? false),
        ),
      ),
    ),
  );

  Widget _body(BuildContext context, {required bool playing}) {
    return PlayerPointerRegion(
      controller: _inputs,
      enabled: !_passthrough,
      child: _bodyContent(context, playing: playing),
    );
  }

  Widget _bodyContent(BuildContext context, {required bool playing}) {
    final session = _session;
    final visible =
        !_passthrough &&
        (_controlsShown || session.paused || _seekValue != null);
    return Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _video(widget.handle),
          if (!_passthrough)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showControls,
              onPanStart: (_) => unawaited(windowManager.startDragging()),
              onDoubleTap: widget.onRestore,
            ),
          if (session.loading || session.ready && session.stalled) _spinner,
          if (session.error != null)
            IgnorePointer(
              child: Center(
                child: Text(
                  tr('暂时无法播放'),
                  style: TextStyle(color: Colors.white, fontSize: 14),
                ),
              ),
            ),
          if (!_passthrough)
            IgnorePointer(
              ignoring: !visible,
              child: ExcludeFocus(
                excluding: !visible,
                child: AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: Motion.of(context, Motion.short),
                  child: _controls(context, playing: playing, visible: visible),
                ),
              ),
            ),
          if (!_passthrough && defaultTargetPlatform == TargetPlatform.windows)
            ..._edges(),
        ],
      ),
    );
  }

  Widget _controls(
    BuildContext context, {
    required bool playing,
    required bool visible,
  }) {
    final session = _session;
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 140 || size.width < 152;
    final short = size.height < 104;
    final hasOpacity = defaultTargetPlatform == TargetPlatform.windows;
    final windowButton = compact ? 32.0 : 36.0;
    final showTransport = !_opacityOpen || size.height >= 200;
    final showProgress = !_opacityOpen || size.height >= 140;
    final button = compact ? 32.0 : 38.0;
    final transport = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _icon(
          Icons.skip_previous_rounded,
          tr('上一集'),
          session.hasPrevious ? () => unawaited(session.previous()) : null,
          size: button,
        ),
        _icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          playing ? tr('暂停') : tr('播放'),
          session.ready ? session.togglePlayback : null,
          size: compact ? 36 : 44,
          iconSize: compact ? 26 : 30,
          animated: true,
        ),
        _icon(
          Icons.skip_next_rounded,
          tr('下一集'),
          session.hasNext ? () => unawaited(session.next()) : null,
          size: button,
        ),
      ],
    );
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: compact ? 70 : 100,
          child: const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Color(0x81000000),
                    Color(0xB3000000),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 6,
          right: 6,
          child: Material(
            color: const Color(0x85000000),
            shape: const StadiumBorder(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasOpacity)
                  GestureDetector(
                    onDoubleTap: resetWindowOpacity,
                    child: _icon(
                      Icons.opacity_rounded,
                      tr('窗口不透明度'),
                      () => setState(() => _opacityOpen = !_opacityOpen),
                      size: windowButton,
                      iconSize: 18,
                    ),
                  ),
                _icon(
                  Icons.open_in_full_rounded,
                  tr('还原'),
                  widget.onRestore,
                  size: windowButton,
                  iconSize: 18,
                ),
                _icon(
                  Icons.close_rounded,
                  tr('关闭'),
                  widget.onClose,
                  size: windowButton,
                  iconSize: 20,
                ),
              ],
            ),
          ),
        ),
        if (showTransport)
          Positioned(
            left: 6,
            right: short ? (hasOpacity ? 108 : 76) : 6,
            bottom: 26,
            child: FittedBox(fit: BoxFit.scaleDown, child: transport),
          ),
        if (_opacityOpen)
          Positioned(
            top: windowButton + 10,
            right: (size.width - 50).clamp(0.0, 6 + windowButton * 2.5 - 22),
            bottom: showTransport ? 74 : (showProgress ? 30 : 6),
            child: Align(
              alignment: Alignment.topCenter,
              child: Material(
                color: const Color(0xE0141414),
                borderRadius: BorderRadius.circular(12),
                child: WindowOpacitySlider(
                  onDragging: (dragging) {
                    _draggingOpacity = dragging;
                    _showControls();
                  },
                ),
              ),
            ),
          ),
        if (showProgress)
          Positioned(
            left: 6,
            right: 6,
            bottom: 6,
            height: 20,
            child: PlaybackProgressBuilder(
              player: session.player,
              active: visible,
              builder: (context) => _progress(context),
            ),
          ),
      ],
    );
  }

  Widget _progress(BuildContext context) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration.inMilliseconds;
    final max = duration > 0 ? duration.toDouble() : 1.0;
    final enabled = session.ready && duration > 0;
    final colors = Theme.of(context).colorScheme;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
      ),
      child: ContainedSlider(
        slider: Slider(
          value: (_seekValue ?? state.position.inMilliseconds.toDouble()).clamp(
            0.0,
            max,
          ),
          max: max,
          semanticFormatterCallback: (value) =>
              formatClock(Duration(milliseconds: value.round())),
          onChangeStart: enabled
              ? (value) => setState(() => _seekValue = value)
              : null,
          onChanged: enabled
              ? (value) => setState(() => _seekValue = value)
              : null,
          onChangeEnd: (value) {
            if (_passthrough) return;
            setState(() => _seekValue = null);
            _showControls();
            if (enabled) {
              unawaited(session.seekTo(Duration(milliseconds: value.round())));
            }
          },
        ),
      ),
    );
  }

  Widget _icon(
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    double size = 36,
    double iconSize = 22,
    bool animated = false,
  }) => IconButton(
    onPressed: onPressed == null
        ? null
        : () {
            _showControls();
            onPressed();
          },
    icon: animated
        ? ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon)))
        : Icon(icon),
    iconSize: iconSize,
    tooltip: label,
    color: Colors.white,
    disabledColor: Colors.white.withValues(alpha: .36),
    style: IconButton.styleFrom(
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
    ),
  );

  List<Widget> _edges() {
    const thickness = 6.0;
    const corner = 12.0;
    Widget edge(
      ResizeEdge edge,
      MouseCursor cursor, {
      double? left,
      double? top,
      double? right,
      double? bottom,
      double? width,
      double? height,
    }) => Positioned(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      width: width,
      height: height,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => unawaited(windowManager.startResizing(edge)),
        ),
      ),
    );
    return [
      edge(
        ResizeEdge.top,
        SystemMouseCursors.resizeUpDown,
        left: corner,
        right: corner,
        top: 0,
        height: thickness,
      ),
      edge(
        ResizeEdge.bottom,
        SystemMouseCursors.resizeUpDown,
        left: corner,
        right: corner,
        bottom: 0,
        height: thickness,
      ),
      edge(
        ResizeEdge.left,
        SystemMouseCursors.resizeLeftRight,
        left: 0,
        top: corner,
        bottom: corner,
        width: thickness,
      ),
      edge(
        ResizeEdge.right,
        SystemMouseCursors.resizeLeftRight,
        right: 0,
        top: corner,
        bottom: corner,
        width: thickness,
      ),
      edge(
        ResizeEdge.topLeft,
        SystemMouseCursors.resizeUpLeftDownRight,
        left: 0,
        top: 0,
        width: corner,
        height: corner,
      ),
      edge(
        ResizeEdge.bottomRight,
        SystemMouseCursors.resizeUpLeftDownRight,
        right: 0,
        bottom: 0,
        width: corner,
        height: corner,
      ),
      edge(
        ResizeEdge.topRight,
        SystemMouseCursors.resizeUpRightDownLeft,
        right: 0,
        top: 0,
        width: corner,
        height: corner,
      ),
      edge(
        ResizeEdge.bottomLeft,
        SystemMouseCursors.resizeUpRightDownLeft,
        left: 0,
        bottom: 0,
        width: corner,
        height: corner,
      ),
    ];
  }
}
