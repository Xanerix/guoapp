import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../desktop_player_bindings.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../detail/season_strip.dart';
import '../downloads/download_actions.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/contained_slider.dart';
import '../widgets/motion/motion_widgets.dart';
import 'cast_page.dart';
import 'danmaku_overlay.dart';
import 'danmaku_settings.dart';
import '../widgets/follow_button.dart';
import 'episode_grid.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_home_button.dart';
import 'player_lock.dart';
import 'player_status.dart';
import 'fade_presence.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'skip_settings.dart';
import 'swipe_controls.dart';
import 'window_fullscreen.dart';
import 'player_input.dart';

enum _Panel { episodes, settings, danmaku, skip, speed, quality, fit }

class LandscapePlayerPage extends StatefulWidget {
  const LandscapePlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.onFullscreen,
    this.onMiniWindow,
    this.followSensor = true,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final VoidCallback? onFullscreen;
  final bool followSensor;
  final VoidCallback? onMiniWindow;

  @override
  State<LandscapePlayerPage> createState() => _LandscapePlayerPageState();
}

class _LandscapePlayerPageState extends State<LandscapePlayerPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  late final _tabs = TabController(length: 2, initialIndex: 1, vsync: this);
  final _selected = <int>{};
  final _links = {
    _Panel.speed: LayerLink(),
    _Panel.quality: LayerLink(),
    _Panel.fit: LayerLink(),
  };
  Player? _bound;
  Timer? _hideTimer;
  Timer? _tapTimer;
  Timer? _streakTimer;
  Timer? _seekTimer;
  Timer? _hintTimer;
  String _hint = '';
  bool? _full;
  bool _visible = true;
  bool _selecting = false;
  bool _holding = false;
  bool _dragging = false;
  double? _seekValue;
  double? _seekTarget;
  int _streak = 0;
  int _streakTaps = 0;
  _Panel? _panel;
  int _sidePanelMount = 0;
  int _sheets = 0;
  bool _sidePanelShown = false;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.onFullscreen == null && widget.followSensor) {
      unawaited(AppDevice.setPlayerOrientation(PlayerOrientation.auto));
    }
    _session.addListener(_bind);
    _session.skipNotice.addListener(_onSkipNotice);
    _tabs.addListener(_tabChanged);
    _bind();
    _scheduleHide();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
  }

  @override
  void didUpdateWidget(LandscapePlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.handle.session, _session)) {
      oldWidget.handle.session.removeListener(_bind);
      oldWidget.handle.session.skipNotice.removeListener(_onSkipNotice);
      _session.addListener(_bind);
      _session.skipNotice.addListener(_onSkipNotice);
      _bind();
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
    }
  }

  void _onSkipNotice() {
    if (!mounted) return;
    final message = _session.takePendingSkipNotice();
    if (message != null) _say(message);
  }

  void _tabChanged() => setState(() {
    _selecting = false;
    _selected.clear();
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final full = MediaQuery.orientationOf(context) == Orientation.landscape;
    if (full == _full) return;
    _full = full;
    _panel = null;
    _visible = true;
    _scheduleHide();
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ).catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_bind);
    _session.skipNotice.removeListener(_onSkipNotice);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _hideTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    _seekTimer?.cancel();
    _hintTimer?.cancel();
    _tabs.dispose();
    if (_holding) _session.endBoost();
    if (widget.onFullscreen == null) {
      if (_full == true && desktopPlatform) {
        unawaited(setWindowFullScreen(false));
      }
      unawaited(AppDevice.releaseOrientation());
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.edgeToEdge,
        ).catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.setForeground(playerVisible(state));

  void _bind() {
    final player = _session.player;
    if (identical(player, _bound)) {
      _refresh();
      return;
    }
    _bound = player;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final stream = player.stream;
    _subscriptions.add(
      stream.position.listen((position) {
        final target = _seekTarget;
        if (target != null && (position.inMilliseconds - target).abs() < 1000) {
          _endSeek();
        }
      }),
    );
    _subscriptions.add(
      stream.playing.listen((playing) {
        if (playing) _scheduleHide();
        _refresh();
      }),
    );
    for (final changes in [stream.duration, stream.buffering]) {
      _subscriptions.add(changes.listen((_) => _refresh()));
    }
    _refresh();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _endSeek() {
    _seekTimer?.cancel();
    _seekTarget = null;
    _seekValue = null;
  }

  bool get _pinned =>
      _session.paused ||
      !_session.ready ||
      _dragging ||
      _panel != null ||
      _sheets > 0;

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _pinned || !_visible) return;
      setState(() => _visible = false);
    });
  }

  void _show() {
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _toggleControls() {
    if (_visible && !_pinned) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _show();
    }
  }

  void _say(String text) {
    _hintTimer?.cancel();
    setState(() => _hint = text);
    _hintTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _hint = '');
    });
  }

  void _lock() {
    if (_holding) _pressEnd();
    _hideTimer?.cancel();
    _tapTimer?.cancel();
    _streakTimer?.cancel();
    _streak = 0;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _panel = null);
    _session.setLocked(true);
    _say(tr('已锁定，点屏幕显示锁图标'));
  }

  void _unlock() {
    unawaited(HapticFeedback.selectionClick());
    _session.setLocked(false);
    _show();
    _say(tr('已解锁'));
  }

  void _tapUp(TapUpDetails details, double width, bool full) {
    if (_session.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
      return;
    }
    final x = details.localPosition.dx;
    final side =
        !full && widget.onFullscreen == null ||
            !_session.store.playbackPreferences.doubleTapSeek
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
    if (!_session.ready || _session.locked) return;
    _session.holdBoost();
    unawaited(HapticFeedback.selectionClick());
    setState(() => _holding = true);
  }

  void _pressEnd() {
    if (!_holding) return;
    _session.endBoost();
    setState(() => _holding = false);
  }

  void _rotate(bool full) => unawaited(
    desktopPlatform
        ? setWindowFullScreen(!full)
        : AppDevice.setPlayerOrientation(
            full ? PlayerOrientation.portrait : PlayerOrientation.landscape,
          ),
  );

  void _back(bool full) {
    if (_session.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
      return;
    }
    if (_panel != null) {
      setState(() => _panel = null);
      _scheduleHide();
    } else if (full) {
      _rotate(true);
    } else if (_selecting) {
      _select(false);
    }
  }

  void _openPanel(_Panel panel) {
    _hideTimer?.cancel();
    setState(() => _panel = panel);
  }

  void _closePanel() {
    setState(() => _panel = null);
    _scheduleHide();
  }

  void _select(bool selecting) => setState(() {
    _selecting = selecting;
    _selected.clear();
  });

  void _saveFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      _saveFailed();
    }
  }

  Future<void> _sheet(WidgetBuilder builder) async {
    _hideTimer?.cancel();
    setState(() => _sheets++);
    try {
      await showPlayerSheet(context, builder, dark: false);
    } finally {
      if (mounted) {
        setState(() {
          _sheets--;
          _visible = true;
        });
        _scheduleHide();
      }
    }
  }

  Future<void> _openSettings() => _sheet(
    (_) => PlaybackSettings(session: _session, onFailure: _saveFailed),
  );

  Future<void> _openDanmakuSettings() => _sheet(
    (_) => DanmakuSettingsSheet(session: _session, onFailure: _saveFailed),
  );

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  void _download() {
    final detail = _session.detail;
    final episodes = [
      for (final index in _selected.toList()..sort()) detail.episodes[index],
    ];
    _select(false);
    unawaited(downloadEpisodes(context, widget.store, detail, episodes));
  }

  @override
  Widget build(BuildContext context) {
    final full = MediaQuery.orientationOf(context) == Orientation.landscape;
    final theme = Theme.of(context);
    final dark = playerTheme(context);
    final video = Theme(
      data: dark,
      child: Builder(builder: (context) => _video(context, full)),
    );
    return DesktopPlayerShortcuts(
      controller: _inputs,
      repeatSeek: false,
      child: PopScope(
        canPop: !full && !_selecting && _panel == null && !_session.locked,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back(full);
        },
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: full
              ? AppTheme.systemBars(Brightness.dark)
              : AppTheme.systemBars(theme.brightness).copyWith(
                  statusBarIconBrightness: Brightness.light,
                  statusBarBrightness: Brightness.dark,
                ),
          child: full
              ? Scaffold(backgroundColor: Colors.black, body: video)
              : Scaffold(
                  backgroundColor: theme.colorScheme.surface,
                  body: Column(
                    children: [
                      ColoredBox(
                        color: Colors.black,
                        child: SizedBox(
                          width: double.infinity,
                          height: MediaQuery.paddingOf(context).top,
                        ),
                      ),
                      AspectRatio(aspectRatio: 16 / 9, child: video),
                      Expanded(
                        child: RepaintBoundary(child: _details(context)),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _video(BuildContext context, bool full) {
    return PlayerPointerRegion(
      controller: _inputs,
      enabled: _panel == null,
      child: _videoBody(context, full),
    );
  }

  late final _inputs = PlayerInputController(
    session: () => _session,
    scope: PlayerInputScope.video,
    onHint: _say,
    onFullscreen:
        widget.onFullscreen ??
        () => _rotate(
          MediaQuery.sizeOf(context).width > MediaQuery.sizeOf(context).height,
        ),
  );

  Widget _videoBody(BuildContext context, bool full) {
    final session = _session;
    final locked = session.locked;
    final visible = !locked && (_visible || _pinned);
    final sidePanel = switch (_panel) {
      final panel? when full && _sidePanel(panel) => _panelBody(context, panel),
      _ => null,
    };
    if (sidePanel != null && !_sidePanelShown) _sidePanelMount++;
    _sidePanelShown = sidePanel != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: PlayerVideo(
            key: ValueKey(session.player),
            handle: widget.handle,
            player: session.player,
            fit: session.videoFit,
          ),
        ),
        DanmakuOverlay(
          controller: session.danmaku,
          video: session.videoSize,
          fit: session.videoFit,
          style: session.danmakuStyle,
        ),
        SwipeControls(
          session: session,
          enabled: full && !locked,
          levels: session.store.playbackPreferences.swipeLevels,
          episodes: session.store.playbackPreferences.swipeEpisodes,
          child: LayoutBuilder(
            builder: (context, constraints) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: locked
                  ? null
                  : (details) => _tapUp(details, constraints.maxWidth, full),
              onLongPressStart: locked ? null : (_) => _pressStart(),
              onLongPressEnd: locked ? null : (_) => _pressEnd(),
              onLongPressCancel: locked ? null : _pressEnd,
            ),
          ),
        ),
        FadePresence(
          duration: Motion.medium,
          child: session.ready && session.stalled
              ? const IgnorePointer(
                  child: Center(child: CircularProgressIndicator()),
                )
              : null,
        ),
        FadePresence(
          duration: Motion.medium,
          child: session.loading ? PlaybackLoading(session: session) : null,
        ),
        FadePresence(
          duration: Motion.medium,
          child: switch (session.error) {
            final error? => PlaybackFailure(session: session, error: error),
            null => null,
          },
        ),
        FadePresence(
          scaleFrom: .9,
          child: _streak != 0 ? _streakBadge(full) : null,
        ),
        RepaintBoundary(
          child: IgnorePointer(
            ignoring: !visible,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: Listener(
                onPointerDown: (_) => _scheduleHide(),
                child: full
                    ? _fullControls(context, visible)
                    : _miniControls(context, visible),
              ),
            ),
          ),
        ),
        if (full && !visible && session.store.playbackPreferences.progressLine)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 2,
            child: RepaintBoundary(
              child: IgnorePointer(child: _thinProgress(context)),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          top: full ? 24 : 12,
          child: FadePresence(
            child: session.boosting
                ? IgnorePointer(child: Center(child: _boostBadge()))
                : null,
          ),
        ),
        if (session.saveWarning case final warning?)
          Positioned(
            left: 12,
            right: 12,
            bottom: full ? 120 : 64,
            child: _saveWarning(warning),
          ),
        Positioned.fill(
          child: FadePresence(
            child: switch (_panel) {
              final panel? when full => GestureDetector(
                onTap: _closePanel,
                child: ColoredBox(
                  color: _sidePanel(panel)
                      ? const Color(0x4D000000)
                      : Colors.transparent,
                ),
              ),
              _ => null,
            },
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          bottom: 0,
          width: 360,
          child: FadePresence(
            // A fresh key on every show keeps reopen-during-fade from reusing
            // the closing panel's state, matching the old unmount behavior.
            key: ValueKey(_sidePanelMount),
            duration: Motion.long,
            slideFrom: const Offset(1, 0),
            child: sidePanel,
          ),
        ),
        if (_panel case final panel? when full)
          if (!_sidePanel(panel))
            Positioned(
              left: 0,
              top: 0,
              child: CompositedTransformFollower(
                link: _links[panel]!,
                showWhenUnlinked: false,
                targetAnchor: Alignment.topCenter,
                followerAnchor: Alignment.bottomCenter,
                offset: const Offset(0, -6),
                child: _popup(context, panel),
              ),
            ),
        FadePresence(
          duration: Motion.medium,
          child: _hint.isEmpty
              ? null
              : IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -.5),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: ShapeDecoration(
                        color: Colors.black.withValues(alpha: .72),
                        shape: smoothShape(AppRadius.control),
                      ),
                      child: Text(
                        _hint,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        PlayerLockOverlay(
          locked: locked,
          alignments: [Alignment.centerLeft, Alignment.centerRight],
          padding: EdgeInsets.only(
            left: full
                ? math.max(MediaQuery.viewPaddingOf(context).left, 20)
                : 6,
            right: full
                ? math.max(MediaQuery.viewPaddingOf(context).right, 20)
                : 6,
          ),
          onUnlock: _unlock,
          onBlocked: () => _say(tr('已锁定，点击锁图标解锁')),
        ),
      ],
    );
  }

  bool _sidePanel(_Panel panel) =>
      panel == _Panel.episodes ||
      panel == _Panel.settings ||
      panel == _Panel.danmaku ||
      panel == _Panel.skip;

  Widget _miniControls(BuildContext context, bool visible) {
    final session = _session;
    final padding = MediaQuery.paddingOf(context);
    final left = padding.left + 4;
    final right = padding.right + 4;
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: _Shade(height: 64, top: true),
          ),
        ),
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _Shade(height: 96, top: false),
          ),
        ),
        Positioned(
          left: left,
          right: right,
          top: 0,
          height: 48,
          child: Row(
            children: [
              _icon(
                Icons.arrow_back_rounded,
                tr('返回'),
                () => unawaited(Navigator.maybePop(context)),
              ),
              if (PlayerHomeButton.available(context))
                const PlayerHomeButton(size: 44),
              const Spacer(),
              if (widget.onMiniWindow case final onMiniWindow?)
                _icon(
                  Icons.picture_in_picture_alt_rounded,
                  tr('小窗'),
                  onMiniWindow,
                ),
              _icon(Icons.settings_rounded, tr('播放设置'), _openSettings),
            ],
          ),
        ),
        Positioned(
          left: left,
          right: right,
          bottom: 4,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Transform.translate(
                offset: const Offset(0, 7),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: SizedBox(
                    height: 20,
                    child: _progress(context, thumb: 6, active: visible),
                  ),
                ),
              ),
              SizedBox(
                height: 44,
                child: Row(
                  children: [
                    _playButton(size: 40, iconSize: 26),
                    const SizedBox(width: 4),
                    _clock(13, active: visible),
                    const Spacer(),
                    if (session.danmakuSupported) ...[
                      _danmakuButton(context),
                      _icon(
                        Icons.tune_rounded,
                        tr('弹幕设置'),
                        () => unawaited(_openDanmakuSettings()),
                        size: 40,
                      ),
                    ],
                    _icon(
                      Icons.fullscreen_rounded,
                      tr('全屏'),
                      widget.onFullscreen ?? () => _rotate(false),
                      size: 40,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _fullControls(BuildContext context, bool visible) {
    final session = _session;
    final preferences = session.store.playbackPreferences;
    final padding = MediaQuery.viewPaddingOf(context);
    final left = math.max(padding.left, 20.0);
    final right = math.max(padding.right, 20.0);
    final top = math.max(padding.top, 8.0);
    final bottom = math.max(padding.bottom, 8.0);
    const shadow = [Shadow(color: Color(0x66000000), blurRadius: 2)];
    final ready = session.ready;
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: _Shade(height: 110, top: true),
          ),
        ),
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: _Shade(height: 150, top: false),
          ),
        ),
        if (!desktopPlatform)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: left),
              child: PlayerLockButton(locked: false, onPressed: _lock),
            ),
          ),
        Positioned(
          left: left,
          right: right,
          top: top,
          height: 56,
          child: Row(
            children: [
              _icon(Icons.arrow_back_rounded, tr('退出全屏'), () => _rotate(true)),
              if (PlayerHomeButton.available(context))
                const PlayerHomeButton(size: 44),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      session.detail.drama.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        shadows: shadow,
                      ),
                    ),
                    Text(
                      session.episode.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: .78),
                        fontSize: 12,
                        shadows: shadow,
                      ),
                    ),
                  ],
                ),
              ),
              FollowIcon(
                store: widget.store,
                drama: session.detail.drama,
                color: Colors.white,
                activeColor: Theme.of(context).colorScheme.primaryFixedDim,
                size: 22,
                extent: 44,
              ),
              const SizedBox(width: 8),
              if (preferences.showNetworkSpeed) ...[
                NetworkSpeedText(
                  session: session,
                  active: visible,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .78),
                    fontSize: 12,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 12),
              ],
              _FullSystemStatus(
                active: visible,
                showClock: preferences.showClock,
              ),
              const SizedBox(width: 4),
              if (session.danmakuSupported) ...[
                _danmakuButton(context),
                _icon(
                  Icons.tune_rounded,
                  tr('弹幕设置'),
                  () => _openPanel(_Panel.danmaku),
                  size: 40,
                ),
              ],
              if (widget.onMiniWindow case final onMiniWindow?)
                _icon(
                  Icons.picture_in_picture_alt_rounded,
                  tr('小窗'),
                  onMiniWindow,
                ),
              _icon(
                Icons.settings_rounded,
                tr('播放设置'),
                () => _openPanel(_Panel.settings),
              ),
            ],
          ),
        ),
        Positioned(
          left: left + 8,
          right: right + 8,
          bottom: bottom + 52,
          height: 28,
          child: _progress(context, thumb: 8, active: visible),
        ),
        Positioned(
          left: left,
          right: right,
          bottom: bottom,
          height: 48,
          child: Row(
            children: [
              _playButton(size: 44, iconSize: 30),
              const SizedBox(width: 4),
              _clock(13, active: visible),
              const SizedBox(width: 8),
              _icon(
                Icons.skip_previous_rounded,
                tr('上一集'),
                session.hasPrevious
                    ? () => unawaited(session.previous())
                    : null,
                iconSize: 28,
              ),
              _icon(
                Icons.skip_next_rounded,
                tr('下一集'),
                session.hasNext ? () => unawaited(session.next()) : null,
                iconSize: 28,
              ),
              const Spacer(),
              _icon(
                Icons.playlist_play_rounded,
                tr('选集'),
                () => _openPanel(_Panel.episodes),
                iconSize: 28,
              ),
              CompositedTransformTarget(
                link: _links[_Panel.quality]!,
                child: _textButton(
                  session.qualityLabel,
                  tr('清晰度'),
                  ready && !session.local
                      ? () => _openPanel(_Panel.quality)
                      : null,
                ),
              ),
              CompositedTransformTarget(
                link: _links[_Panel.speed]!,
                child: _textButton(
                  '${session.speed}x',
                  tr('倍速'),
                  ready ? () => _openPanel(_Panel.speed) : null,
                  bold: true,
                ),
              ),
              CompositedTransformTarget(
                link: _links[_Panel.fit]!,
                child: _icon(
                  Icons.aspect_ratio_rounded,
                  tr('画面比例 · {0}', [session.videoFit.label]),
                  () => _openPanel(_Panel.fit),
                  color: session.videoFit == VideoFit.auto
                      ? null
                      : Theme.of(context).colorScheme.primary,
                ),
              ),
              _icon(
                Icons.double_arrow_rounded,
                tr('跳过片头片尾 · {0}', [skipRangeSummary(session.skipRange)]),
                () => _openPanel(_Panel.skip),
                color: session.skipRange.enabled
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
              _icon(
                Icons.fullscreen_exit_rounded,
                tr('退出全屏'),
                () => _rotate(true),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _playButton({required double size, required double iconSize}) {
    final playing = !_session.paused;
    return _icon(
      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      playing ? tr('暂停') : tr('播放'),
      _session.ready ? _session.togglePlayback : null,
      size: size,
      iconSize: iconSize,
      animated: true,
    );
  }

  Widget _clock(double fontSize, {required bool active}) =>
      PlaybackProgressBuilder(
        player: _session.player,
        active: active,
        listenBuffer: false,
        builder: (context) {
          final state = _session.player.state;
          final position = _seekValue != null
              ? Duration(milliseconds: _seekValue!.round())
              : state.position;
          return Text(
            '${formatClock(position)} / ${formatClock(state.duration)}',
            maxLines: 1,
            style: TextStyle(
              fontSize: fontSize,
              color: Colors.white.withValues(alpha: .86),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
        },
      );

  Widget _danmakuButton(BuildContext context) {
    final enabled = _session.danmakuEnabled;
    return _icon(
      enabled ? Icons.subtitles_rounded : Icons.subtitles_off_rounded,
      enabled ? tr('关闭弹幕') : tr('打开弹幕'),
      () => _change(_session.toggleDanmaku),
      color: enabled ? Theme.of(context).colorScheme.primary : null,
      size: 40,
      animated: true,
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
  }) => IconButton(
    onPressed: onPressed,
    icon: animated
        ? ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon)))
        : Icon(icon),
    iconSize: iconSize,
    tooltip: label,
    color: color ?? Colors.white,
    disabledColor: Colors.white.withValues(alpha: .36),
    style: IconButton.styleFrom(
      fixedSize: Size.square(size),
      padding: EdgeInsets.zero,
    ),
  );

  Widget _textButton(
    String text,
    String label,
    VoidCallback? onPressed, {
    bool bold = false,
  }) => Semantics(
    label: label,
    button: true,
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        fixedSize: const Size.fromHeight(40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white.withValues(alpha: .6),
        textStyle: TextStyle(
          fontSize: 14,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      child: Text(text),
    ),
  );

  Widget _progress(
    BuildContext context, {
    required double thumb,
    required bool active,
  }) => RepaintBoundary(
    child: PlaybackProgressBuilder(
      player: _session.player,
      active: active,
      builder: (context) => _progressBar(context, thumb: thumb),
    ),
  );

  Widget _progressBar(BuildContext context, {required double thumb}) {
    final session = _session;
    final state = session.player.state;
    final duration = state.duration;
    final seekable = session.ready && duration > Duration.zero;
    final max = duration.inMilliseconds > 0
        ? duration.inMilliseconds.toDouble()
        : 1.0;
    final position = (_seekValue ?? state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    final colors = Theme.of(context).colorScheme;
    final skip = skipTrackFractions(session.skipRange, duration);
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        padding: EdgeInsets.zero,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
        inactiveTrackColor: Colors.white.withValues(alpha: .25),
        secondaryActiveTrackColor: Colors.white.withValues(alpha: .4),
        thumbShape: RoundSliderThumbShape(enabledThumbRadius: thumb),
        overlayShape: SliderComponentShape.noOverlay,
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
          onChangeStart: seekable
              ? (value) {
                  _seekTimer?.cancel();
                  _seekTarget = null;
                  _hideTimer?.cancel();
                  setState(() {
                    _dragging = true;
                    _seekValue = value;
                  });
                }
              : null,
          onChanged: seekable
              ? (value) => setState(() => _seekValue = value)
              : null,
          onChangeEnd: (value) {
            _dragging = false;
            if (seekable) {
              _seekTarget = value;
              _seekTimer?.cancel();
              _seekTimer = Timer(const Duration(seconds: 2), () {
                if (mounted) setState(_endSeek);
              });
              unawaited(session.seekTo(Duration(milliseconds: value.round())));
              setState(() {});
            } else {
              setState(_endSeek);
            }
            _scheduleHide();
          },
        ),
      ),
    );
  }

  Widget _thinProgress(BuildContext context) => PlaybackProgressBuilder(
    player: _session.player,
    listenBuffer: false,
    minInterval: const Duration(seconds: 1),
    builder: (context) {
      final state = _session.player.state;
      final duration = state.duration.inMilliseconds;
      return LinearProgressIndicator(
        value: duration > 0 ? state.position.inMilliseconds / duration : 0,
        minHeight: 2,
        color: Theme.of(context).colorScheme.primary,
        backgroundColor: Colors.white.withValues(alpha: .2),
      );
    },
  );

  Widget _streakBadge(bool full) {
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

  Widget _boostBadge() => Container(
    height: 32,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .5),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        const Icon(Icons.fast_forward_rounded, size: 16, color: Colors.white),
        Text(
          tr('{0}播放中', [_session.store.playbackPreferences.boostLabel]),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );

  Widget _saveWarning(String warning) => Material(
    color: const Color(0xE6322424),
    shape: smoothShape(10),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              warning,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
          TextButton(onPressed: _session.saveProgress, child: Text(tr('重试保存'))),
        ],
      ),
    ),
  );

  Widget _panelBody(BuildContext context, _Panel panel) {
    final colors = Theme.of(context).colorScheme;
    final right = MediaQuery.viewPaddingOf(context).right;
    final session = _session;
    final episodes = panel == _Panel.episodes;
    return Material(
      color: colors.surfaceContainerLow.withValues(alpha: .94),
      child: Padding(
        padding: EdgeInsets.only(right: right, top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              children: [
                Text(switch (panel) {
                  _Panel.episodes => tr('选集'),
                  _Panel.danmaku => tr('弹幕设置'),
                  _Panel.skip => tr('跳过片头片尾'),
                  _ => tr('播放设置'),
                }, style: sheetTitle),
                Expanded(
                  child: Text(
                    episodes
                        ? tr('共 {0} 集', [session.detail.episodes.length])
                        : '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _closePanel,
                  icon: const Icon(Icons.close_rounded),
                  tooltip: tr('关闭'),
                ),
              ],
            ),
            Expanded(
              child: episodes
                  ? EpisodeGrid(
                      episodes: session.detail.episodes,
                      current: session.index,
                      selecting: false,
                      selected: const {},
                      touch: true,
                      onSelectionChanged: () {},
                      onPick: (index) {
                        _closePanel();
                        if (index != session.index) {
                          unawaited(session.play(index));
                        }
                      },
                    )
                  : panel == _Panel.danmaku
                  ? DanmakuSettingsList(
                      session: session,
                      onFailure: _saveFailed,
                    )
                  : panel == _Panel.skip
                  ? SkipSettingsList(
                      session: session,
                      onFailure: _saveFailed,
                      onFeedback: _say,
                    )
                  : PlaybackSettingsList(
                      session: session,
                      onFailure: _saveFailed,
                      onCast: () {
                        _closePanel();
                        unawaited(startCast(context, session));
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _popup(BuildContext context, _Panel panel) {
    final session = _session;
    return Material(
      color: const Color(0xE0141414),
      shape: smoothShape(AppRadius.control),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: switch (panel) {
          _Panel.speed => _options<double>(
            values: playbackSpeedOptions(session.speed).reversed.toList(),
            selected: session.speed,
            label: (value) => '${value}x',
            onSelected: (value) => _change(() => session.setSpeed(value)),
          ),
          _Panel.fit => _options<VideoFit>(
            values: VideoFit.values,
            selected: session.videoFit,
            label: (value) => value.label,
            onSelected: (value) => _change(() => session.setVideoFit(value)),
          ),
          _ => _options<int>(
            values: [...session.qualities, 0],
            selected: session.quality,
            label: (value) => value == 0 ? tr('自动') : '${value}P',
            onSelected: (value) => _change(() => session.setQuality(value)),
          ),
        },
      ),
    );
  }

  Widget _options<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required void Function(T) onSelected,
  }) {
    final colors = Theme.of(context).colorScheme;
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final value in values)
            InkWell(
              customBorder: smoothShape(8),
              onTap: () {
                _closePanel();
                onSelected(value);
              },
              child: Container(
                height: 36,
                constraints: const BoxConstraints(minWidth: 72),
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
    );
  }

  Widget _details(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.outlineVariant)),
            ),
            child: SizedBox(
              height: 48,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, label) in [tr('简介'), tr('选集')].indexed)
                        Expanded(child: _tabButton(context, index, label)),
                    ],
                  ),
                  IgnorePointer(
                    child: AnimatedBuilder(
                      animation: _tabs.animation!,
                      builder: (context, child) => Align(
                        alignment: Alignment(_tabs.animation!.value * 2 - 1, 1),
                        child: child,
                      ),
                      child: FractionallySizedBox(
                        widthFactor: .5,
                        child: Center(
                          heightFactor: 1,
                          child: Container(
                            width: 32,
                            height: 3,
                            decoration: BoxDecoration(
                              color: colors.primary,
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(3),
                              ),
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
            child: TabBarView(
              controller: _tabs,
              physics: _selecting ? const NeverScrollableScrollPhysics() : null,
              children: [_intro(context), _episodes(context)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabButton(BuildContext context, int index, String label) {
    final colors = Theme.of(context).colorScheme;
    final selected = _tabs.index == index;
    return Semantics(
      selected: selected,
      child: InkWell(
        onTap: () {
          if (_selecting) _select(false);
          _tabs.animateTo(
            index,
            duration: Motion.of(context, Motion.long),
            curve: Motion.standard,
          );
        },
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? colors.primary : colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _intro(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final session = _session;
    final drama = session.detail.drama;
    final meta = [
      SourceSite.byId(drama.source).name,
      tr('共 {0} 集', [session.detail.episodes.length]),
      if (drama.releaseLabel != tr('状态未知')) drama.releaseLabel,
      if (drama.category.isNotEmpty) drama.category,
    ];
    final description = drama.description.trim();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  drama.title,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            Transform.translate(
              offset: const Offset(8, 0),
              child: FollowIcon(
                store: widget.store,
                drama: drama,
                color: colors.onSurfaceVariant,
                activeColor: colors.primary,
                extent: 44,
              ),
            ),
          ],
        ),
        Text(
          meta.join(' · '),
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        Text(
          description.isEmpty ? tr('暂无简介') : description,
          style: TextStyle(
            fontSize: 14,
            height: 1.6,
            color: description.isEmpty
                ? colors.onSurfaceVariant
                : colors.onSurface,
          ),
        ),
        if (session.detail.seasons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: SeasonStrip(
              seasons: session.detail.seasons,
              current: drama.id,
              store: widget.store,
              metaSize: 13,
              tagSize: 12,
              sectionSize: 15,
              collapsed: false,
              currentStatus: tr('正在播放'),
              onSelected: (season) => unawaited(_playSeason(season)),
            ),
          ),
      ],
    );
  }

  Future<void> _playSeason(DramaSeason season) async {
    if (_session.switchingSeason) return;
    if (!await _session.playSeason(season) && mounted) {
      _say(tr('{0}切换失败，请稍后重试', [season.label]));
    }
  }

  Widget _episodes(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final session = _session;
    final episodes = session.detail.episodes;
    final drama = session.detail.drama;
    final all = _selected.length == episodes.length;
    final status = drama.releaseLabel == tr('状态未知')
        ? ''
        : '${drama.releaseLabel} · ';
    final header = SizedBox(
      height: 48,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
        child: Row(
          children: [
            Expanded(
              child: AnimatedSwitcher(
                duration: Motion.of(context, Motion.short),
                switchInCurve: Motion.enter,
                switchOutCurve: Motion.exit,
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  alignment: AlignmentDirectional.centerStart,
                  children: [...previousChildren, ?currentChild],
                ),
                child: Text(
                  _selecting
                      ? tr('已选 {0} 集', [_selected.length])
                      : tr('{0}共 {1} 集', [status, episodes.length]),
                  key: ValueKey(_selecting),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: Motion.of(context, Motion.short),
              curve: Motion.standard,
              alignment: Alignment.centerRight,
              child: _canDownload && !_selecting
                  ? IconButton(
                      onPressed: () => _select(true),
                      icon: const Icon(Icons.download_rounded),
                      tooltip: tr('下载选集'),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
    return Column(
      children: [
        Expanded(
          child: EpisodeGrid(
            header: header,
            episodes: episodes,
            current: session.index,
            selecting: _selecting,
            selected: _selected,
            touch: true,
            onSelectionChanged: () => setState(() {}),
            onPick: (index) {
              if (index != session.index) unawaited(session.play(index));
            },
          ),
        ),
        AnimatedSize(
          duration: Motion.of(context, Motion.short),
          curve: Motion.standard,
          alignment: Alignment.topCenter,
          child: _selecting
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => _select(false),
                        child: Text(tr('取消')),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          all
                              ? _selected.clear()
                              : _selected.addAll(
                                  List.generate(episodes.length, (i) => i),
                                );
                        }),
                        child: Text(all ? tr('取消全选') : tr('全选')),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: _selected.isEmpty ? null : _download,
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: Text(tr('下载')),
                      ),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

String _two(int value) => value.toString().padLeft(2, '0');

class _FullSystemStatus extends StatefulWidget {
  const _FullSystemStatus({required this.active, required this.showClock});
  final bool active;
  final bool showClock;

  @override
  State<_FullSystemStatus> createState() => _FullSystemStatusState();
}

class _FullSystemStatusState extends State<_FullSystemStatus> {
  static const _interval = Duration(seconds: 20);
  Timer? _clockTimer;
  DateTime _now = DateTime.now();
  DateTime? _lastBatteryAt;
  bool _batteryLoading = false;
  ({int level, bool charging})? _battery;

  @override
  void initState() {
    super.initState();
    _sync(fromLifecycle: true);
  }

  @override
  void didUpdateWidget(_FullSystemStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _sync(fromLifecycle: true);
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  void _sync({required bool fromLifecycle}) {
    if (!widget.active) {
      _clockTimer?.cancel();
      _clockTimer = null;
      return;
    }
    _tick(notify: !fromLifecycle);
    _clockTimer ??= Timer.periodic(_interval, (_) => _tick(notify: true));
  }

  void _tick({required bool notify}) {
    final now = DateTime.now();
    if (now.hour != _now.hour || now.minute != _now.minute) {
      if (notify && mounted) {
        setState(() => _now = now);
      } else {
        _now = now;
      }
    }
    if (!_batteryLoading &&
        (_lastBatteryAt == null ||
            now.difference(_lastBatteryAt!) >= _interval)) {
      _lastBatteryAt = now;
      _batteryLoading = true;
      unawaited(_pollBattery());
    }
  }

  Future<void> _pollBattery() async {
    try {
      final battery = await AppDevice.battery();
      if (!mounted) return;
      if (battery != _battery) {
        if (widget.active) {
          setState(() => _battery = battery);
        } else {
          _battery = battery;
        }
      }
    } finally {
      _batteryLoading = false;
    }
  }

  Widget _batteryMark(({int level, bool charging}) battery) {
    const levels = [
      Icons.battery_0_bar_rounded,
      Icons.battery_1_bar_rounded,
      Icons.battery_2_bar_rounded,
      Icons.battery_3_bar_rounded,
      Icons.battery_4_bar_rounded,
      Icons.battery_5_bar_rounded,
      Icons.battery_6_bar_rounded,
      Icons.battery_full_rounded,
    ];
    final level = battery.level.clamp(0, 100);
    return Semantics(
      label: tr('电量 {0}%', [level]),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          Icon(
            battery.charging
                ? Icons.battery_charging_full_rounded
                : levels[(level * 7 / 100).round()],
            size: 18,
            color: Colors.white,
          ),
          Text(
            '$level%',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final battery = _battery;
    if (battery == null && !widget.showClock) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (battery != null) ...[
          _batteryMark(battery),
          const SizedBox(width: 12),
        ],
        if (widget.showClock)
          Text(
            '${_two(_now.hour)}:${_two(_now.minute)}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}

class _Shade extends StatelessWidget {
  const _Shade({required this.height, required this.top});
  final double height;
  final bool top;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: height,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: top ? Alignment.topCenter : Alignment.bottomCenter,
          end: top ? Alignment.bottomCenter : Alignment.topCenter,
          colors: const [Color(0x99000000), Color(0x00000000)],
        ),
      ),
    ),
  );
}
