import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../desktop_player_bindings.dart';
import '../../models.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../../wide_window.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/desktop_page_header.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/motion/playback_route.dart';
import 'episode_grid.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_surface.dart';
import 'player_input.dart';
import 'window_fullscreen.dart';

const _panelWidth = 360.0;

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.padFullscreen,
    this.onWindowFullscreen,
    this.onMiniWindow,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final ValueNotifier<bool>? padFullscreen;
  final ValueChanged<bool>? onWindowFullscreen;
  final VoidCallback? onMiniWindow;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage>
    with
        WidgetsBindingObserver,
        SingleTickerProviderStateMixin,
        WindowListener {
  static const _panelCurve = Cubic(0.22, 1.0, 0.36, 1.0);

  late final _panelController = AnimationController(vsync: this);
  bool _panelInitialized = false;
  bool _lastPanelShown = false;
  final _focus = FocusNode(debugLabel: 'player');
  final _surfaceKey = GlobalKey<PlayerSurfaceState>();
  final _hint = ValueNotifier('');
  final _selected = <int>{};
  Timer? _hintTimer;
  late bool _wide = widget.store.playerWide;
  bool _portraitFit = false;
  final _pip = PictureInPicture.instance;
  late ({double? aspect, bool mini}) _lastWideInputs;
  bool _wideSyncScheduled = false;
  bool _windowFullscreen = false;
  LogicalKeyboardKey? _seekKey;
  int? _seekEpisode;
  late final _inputs = PlayerInputController(
    session: () => _playback,
    scope: PlayerInputScope.video,
    onFullscreen: () => unawaited(_toggleFullscreen()),
    onHint: _say,
  );
  bool _selecting = false;
  bool? _panelVisible;

  PlaybackSession get _playback => widget.handle.session;
  Drama get _drama => _playback.detail.drama;
  List<Episode> get _episodes => _playback.detail.episodes;
  bool get _touch => widget.padFullscreen != null;
  bool get _fullscreen => widget.padFullscreen?.value ?? _windowFullscreen;
  bool get _desktopWindow => desktopPlatform && !_touch;
  bool get _wideAllowed =>
      !_touch &&
      !_playback.audio &&
      _playback.aspectKnown &&
      (_playback.aspectRatio >= 1 ||
          defaultTargetPlatform == TargetPlatform.windows);
  bool get _portrait => _wideAllowed && _playback.aspectRatio < 1;
  bool get _wideEffective => _portrait ? _portraitFit : _wide && _wideAllowed;
  bool get _filled => _fullscreen || _wideEffective && !_selecting;
  bool get _widePaused => !_desktopWindow || _fullscreen || _pip.window;
  ({double? aspect, bool mini}) get _wideInputs => (
    aspect: _wideAllowed
        ? wideTargetAspect(_playback.aspectRatio, _playback.videoFit)
        : null,
    mini: _pip.window,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_key);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      windowManager.addListener(this);
    }
    _lastWideInputs = _wideInputs;
    _playback.addListener(_wideChanged);
    _pip.addListener(_wideChanged);
    if (_wideEffective || _portrait) unawaited(_syncWideWindow());
  }

  @override
  void didUpdateWidget(PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handle.session != _playback) {
      oldWidget.handle.session.removeListener(_wideChanged);
      _playback.addListener(_wideChanged);
    }
    if (desktopPlatform &&
        oldWidget.padFullscreen == null &&
        _touch &&
        !_fullscreen &&
        !_pip.window) {
      unawaited(WideWindow.instance.restore());
    }
    _wideChanged();
  }

  @override
  void onWindowUnmaximize() {
    if (_portrait && !_widePaused) unawaited(_syncWideWindow());
  }

  void _wideChanged() {
    final next = _wideInputs;
    if (next == _lastWideInputs) return;
    final aspectChanged = next.aspect != _lastWideInputs.aspect;
    _lastWideInputs = next;
    if (aspectChanged) setState(() {});
    unawaited(_syncWideWindow());
  }

  Future<void> _syncWideWindow() async {
    if (_widePaused) return;
    final window = WideWindow.instance;
    if (_selecting || (!_portrait && !_wideEffective)) return window.restore();
    if (window.active && window.portrait != _portrait) {
      unawaited(window.restore());
    }
    if (_wideSyncScheduled) return;
    _wideSyncScheduled = true;
    Future<void> pending;
    do {
      pending = window.settled;
      await pending;
      await WidgetsBinding.instance.endOfFrame;
    } while (mounted && !_widePaused && pending != window.settled);
    _wideSyncScheduled = false;
    if (!mounted || _widePaused || _selecting) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (_portrait) {
      return window.portraitMode(
        aspectRatio: _portraitFit ? _lastWideInputs.aspect : null,
        clientSize: MediaQuery.sizeOf(context),
        devicePixelRatio: dpr,
        displaySize: View.of(context).display.size / dpr,
      );
    }
    if (!_wideEffective) return;
    return window.sync(
      aspectRatio: _lastWideInputs.aspect!,
      clientSize: MediaQuery.sizeOf(context),
      devicePixelRatio: dpr,
      displaySize: View.of(context).display.size / dpr,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _panelController
      ..duration = Motion.of(context, const Duration(milliseconds: 260))
      ..reverseDuration = Motion.of(context, const Duration(milliseconds: 220));
    final shown = _desktopWindow ? _showPanel : _roomy;
    if (!_panelInitialized) {
      _panelInitialized = true;
      _lastPanelShown = shown;
      _panelController.value = shown ? 1 : 0;
    } else if (shown != _lastPanelShown) {
      _syncPanel(shown);
    }
  }

  void _syncPanel(bool shown) {
    _lastPanelShown = shown;
    if (shown) {
      if (_panelController.duration == Duration.zero) {
        _panelController.value = 1;
      } else {
        unawaited(_panelController.forward());
      }
    } else if (_panelController.reverseDuration == Duration.zero) {
      _panelController.value = 0;
    } else {
      unawaited(_panelController.reverse());
    }
  }

  @override
  void dispose() {
    _panelController.dispose();
    _playback.removeListener(_wideChanged);
    _pip.removeListener(_wideChanged);
    HardwareKeyboard.instance.removeHandler(_key);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      windowManager.removeListener(this);
    }
    _cancelSeekBoost();
    WidgetsBinding.instance.removeObserver(this);
    _hintTimer?.cancel();
    _hint.dispose();
    _focus.dispose();
    if (!_pip.window) {
      if (_windowFullscreen) {
        widget.onWindowFullscreen?.call(false);
        unawaited(_setFullScreen(false));
      }
      if (_desktopWindow) unawaited(WideWindow.instance.restore());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _playback.setForeground(playerVisible(state));
    if (state != AppLifecycleState.resumed) _cancelSeekBoost();
  }

  void _cancelSeekBoost() {
    if (_seekKey == null) return;
    _seekKey = null;
    _seekEpisode = null;
    _playback.endBoost();
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  bool get _roomy => AppScope.playerRoomyOf(context);

  bool get _showPanel => _selecting || (_panelVisible ?? _roomy);
  bool get _overlayOpen => _desktopWindow && !_filled && !_roomy && _showPanel;

  void _togglePanel() {
    _surfaceKey.currentState?.dismissPopup();
    setState(() => _panelVisible = !_showPanel);
    _syncPanel(_desktopWindow ? _showPanel : _roomy);
    _focus.requestFocus();
  }

  Future<void> _setFullScreen(bool value) => WideWindow.instance.transition(
    () => setWindowFullScreen(value, waitForTransition: true),
  );

  Future<void> _toggleFullscreen() async {
    if (_playback.locked) return _say(tr('已锁定，点屏幕显示锁图标'));
    if (widget.padFullscreen case final pad?) {
      pad.value = !pad.value;
      _focus.requestFocus();
      return;
    }
    final next = !_windowFullscreen;
    widget.onWindowFullscreen?.call(next);
    setState(() => _windowFullscreen = next);
    _focus.requestFocus();
    await _setFullScreen(next);
    if (mounted && !next) unawaited(_syncWideWindow());
  }

  void _toggleWide() {
    if (!_wideAllowed) return;
    if (_portrait) {
      setState(() => _portraitFit = !_portraitFit);
    } else {
      setState(() => _wide = !_wide);
      unawaited(widget.store.setPlayerWide(_wide).catchError((Object _) {}));
    }
    _focus.requestFocus();
    unawaited(_syncWideWindow());
  }

  void _back() {
    if (_desktopWindow && (_surfaceKey.currentState?.dismissPopup() ?? false)) {
      _focus.requestFocus();
      return;
    }
    if (_playback.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
    } else if (_fullscreen) {
      unawaited(_toggleFullscreen());
    } else if (_selecting) {
      _endSelection();
    } else if (_overlayOpen) {
      _togglePanel();
    } else if (_wideEffective) {
      _toggleWide();
    } else {
      unawaited(Navigator.maybePop(context));
    }
  }

  void _startSelection() {
    if (_desktopWindow) _surfaceKey.currentState?.dismissPopup();
    setState(() {
      _selecting = true;
      _selected.clear();
    });
    _syncPanel(_desktopWindow ? _showPanel : _roomy);
    unawaited(_syncWideWindow());
    _focus.requestFocus();
  }

  void _endSelection() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
    _syncPanel(_desktopWindow ? _showPanel : _roomy);
    unawaited(_syncWideWindow());
    _focus.requestFocus();
  }

  void _download() {
    final episodes = [
      for (final index in _selected.toList()..sort()) _episodes[index],
    ];
    _endSelection();
    unawaited(
      downloadEpisodes(context, widget.store, _playback.detail, episodes),
    );
  }

  void _say(String text) {
    _hintTimer?.cancel();
    _hint.value = text;
    _hintTimer = Timer(const Duration(milliseconds: 1200), () {
      _hint.value = '';
    });
  }

  void _seek(int seconds) {
    final target = _playback.seekBy(seconds);
    if (target == null) return;
    _say(
      seconds > 0
          ? tr('快进至 {0}', [formatClock(target)])
          : tr('后退至 {0}', [formatClock(target)]),
    );
  }

  void _volume(double volume) =>
      _say(volume == 0 ? tr('已静音') : tr('音量 {0}%', [volume.round()]));

  void _episode(int direction) {
    final target = _playback.index + direction;
    if (target < 0) return _say(tr('已经是第一集'));
    if (target >= _episodes.length) return _say(tr('已经是最后一集'));
    unawaited(_playback.play(target));
    _say(tr('第 {0} 集', [_episodes[target].number]));
  }

  bool _key(KeyEvent event) {
    if (!mounted) return false;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    final repeat = down || event is KeyRepeatEvent;
    if (key == _seekKey && event is KeyUpEvent) {
      _seekKey = null;
      final sameEpisode = _seekEpisode == _playback.index;
      _seekEpisode = null;
      if (!_playback.endBoost() && sameEpisode) _seek(5);
      PlayerKeyClaim.claim(event);
      return true;
    }
    if (PlayerKeyClaim.isClaimed(event) ||
        PictureInPicture.instance.shown ||
        ModalRoute.of(context)?.isCurrent == false ||
        focusedTextField() != null) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.escape &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (down) _back();
      PlayerKeyClaim.claim(event);
      return true;
    }
    if (_desktopWindow &&
        _focus.hasFocus &&
        !_focus.hasPrimaryFocus &&
        (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space)) {
      return false;
    }
    final action = _inputs.bindings.resolveKey(event, PlayerInputScope.video);
    if (_playback.locked) {
      if (action == PlayerInputAction.fullscreen) {
        if (down) unawaited(_toggleFullscreen());
        PlayerKeyClaim.claim(event);
        return true;
      }
      return false;
    }
    switch (action) {
      case PlayerInputAction.fullscreen:
        if (down) unawaited(_toggleFullscreen());
      case PlayerInputAction.playPause:
        if (down) _playback.togglePlayback();
      case PlayerInputAction.seekForward:
        if (down) {
          _seekKey = key;
          _seekEpisode = _playback.index;
          _playback.beginBoost();
        }
      case PlayerInputAction.seekBackward:
        if (down) _seek(-5);
      case PlayerInputAction.volumeUp:
        if (repeat) _volume(_playback.changeVolume(5));
      case PlayerInputAction.volumeDown:
        if (repeat) _volume(_playback.changeVolume(-5));
      case PlayerInputAction.mute:
        if (down) _volume(_playback.toggleMute());
      case PlayerInputAction.nextEpisode:
        if (down) _episode(1);
      case PlayerInputAction.previousEpisode:
        if (down) _episode(-1);
      default:
        return false;
    }
    PlayerKeyClaim.claim(event);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = playerTheme(context);
    final video = ColoredBox(
      color: Colors.black,
      child: PlayerSurface(
        key: _surfaceKey,
        handle: widget.handle,
        hint: _hint,
        touch: _touch,
        fullscreen: _fullscreen,
        wide: _wideEffective,
        onFullscreen: () => unawaited(_toggleFullscreen()),
        onWide: _wideAllowed ? _toggleWide : null,
        onWheel: (event) => _inputs.wheel(event, context),
        onPointerDown: (event) => _inputs.pointerDown(event, context),
        onMiniWindow: widget.onMiniWindow,
        onSurface: _focus.requestFocus,
        onSay: _say,
      ),
    );
    final surface = Theme(
      data: dark,
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(
          _filled ? 0 : (_desktopWindow ? 18 : 16),
        ),
        child: video,
      ),
    );
    return PopScope(
      canPop:
          !_playback.locked &&
          !_fullscreen &&
          !_selecting &&
          !_wideEffective &&
          !_overlayOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: Scaffold(
          backgroundColor: _filled ? Colors.black : theme.colorScheme.surface,
          body: _filled
              ? SafeArea(child: surface)
              : SafeArea(
                  child: ListenableBuilder(
                    listenable: _playback,
                    builder: (context, _) => Column(
                      children: [
                        _header(),
                        Expanded(child: _body(surface)),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  double get _inset =>
      _desktopWindow && MediaQuery.sizeOf(context).width >= 1100
      ? DesktopTokens.pageInset
      : 16;

  Widget _desktopTitle() {
    final theme = Theme.of(context);
    final episode = _playback.episode.label;
    return Tooltip(
      message: '${_drama.title} · $episode',
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          spacing: 10,
          children: [
            Flexible(
              child: Text(
                _drama.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .45),
              child: FadeSwitcher(
                alignment: Alignment.centerLeft,
                duration: Motion.short,
                child: Text(
                  episode,
                  key: ValueKey(episode),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final colors = Theme.of(context).colorScheme;
    final desktop = _desktopWindow;
    final compact = !_roomy || MediaQuery.textScalerOf(context).scale(14) > 19;
    final narrow = desktop && MediaQuery.sizeOf(context).width < 540;
    final toggle = _showPanel ? tr('收起选集') : tr('展开选集');
    final transition = PlaybackTransitionScope.maybeOf(context);
    final routeAnim = transition != null && !transition.instant
        ? transition.animation
        : kAlwaysCompleteAnimation;
    final bar = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Padding(
        padding: desktop
            ? EdgeInsets.symmetric(horizontal: _inset)
            : const EdgeInsets.fromLTRB(12, 0, 16, 0),
        child: Row(
          spacing: DesktopTokens.gap,
          children: [
            if (desktop)
              Tooltip(
                message: tr('返回'),
                child: DesktopToolbarButton(
                  onPressed: _back,
                  horizontalPadding: 8,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      const Icon(Icons.chevron_left_rounded, size: 20),
                      if (!compact)
                        Text(tr('返回'), style: const TextStyle(fontSize: 13.5)),
                    ],
                  ),
                ),
              )
            else
              IconButton(
                onPressed: _back,
                icon: const Icon(Icons.arrow_back_rounded),
                style: IconButton.styleFrom(fixedSize: const Size.square(44)),
              ),
            Expanded(
              child: desktop
                  ? _desktopTitle()
                  : Text(
                      '${_drama.title} · ${_playback.episode.label}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
            FadeSwitcher(
              alignment: Alignment.centerRight,
              duration: Motion.short,
              child: Row(
                key: ValueKey(_selecting),
                mainAxisSize: MainAxisSize.min,
                spacing: DesktopTokens.gap,
                children: [
                  if (_selecting) ...[
                    if (!desktop)
                      Text(
                        tr('已选 {0} 集', [_selected.length]),
                        style: TextStyle(
                          fontSize: 14,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    TextButton(onPressed: _endSelection, child: Text(tr('取消'))),
                    TextButton(
                      onPressed: () => setState(() {
                        _selected.length == _episodes.length
                            ? _selected.clear()
                            : _selected.addAll(
                                List.generate(
                                  _episodes.length,
                                  (index) => index,
                                ),
                              );
                      }),
                      child: Text(
                        _selected.length == _episodes.length
                            ? tr('取消全选')
                            : tr('全选'),
                      ),
                    ),
                    FilledButton.icon(
                      style: desktop
                          ? FilledButton.styleFrom(
                              shape: smoothShape(DesktopTokens.controlRadius),
                              minimumSize: const Size(
                                0,
                                DesktopTokens.controlHeight,
                              ),
                              splashFactory: NoSplash.splashFactory,
                            )
                          : null,
                      onPressed: _selected.isEmpty ? null : _download,
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: Text(tr('下载')),
                    ),
                  ] else ...[
                    if (narrow)
                      ListenableBuilder(
                        listenable: widget.store,
                        builder: (context, _) => Tooltip(
                          message: widget.store.isFavorite(_drama.id)
                              ? tr('已追剧，轻点取消')
                              : tr('追剧'),
                          child: FollowIcon(
                            store: widget.store,
                            drama: _drama,
                            color: colors.onSurface,
                            activeColor: colors.primary,
                            size: 20,
                            extent: DesktopTokens.controlHeight,
                          ),
                        ),
                      )
                    else
                      FollowPill(
                        store: widget.store,
                        drama: _drama,
                        desktopToolbar: desktop,
                        height: desktop ? DesktopTokens.controlHeight : 40,
                        radius: desktop ? DesktopTokens.controlRadius : 10,
                        onToggled: _focus.requestFocus,
                      ),
                    if (desktop) ...[
                      Tooltip(
                        message: tr('下载选集'),
                        child: DesktopToolbarButton(
                          onPressed: _canDownload ? _startSelection : null,
                          horizontalPadding: 8,
                          child: const Icon(Icons.download_rounded, size: 19),
                        ),
                      ),
                      Tooltip(
                        message: toggle,
                        child: DesktopToolbarButton(
                          key: const ValueKey('toggle-episode-panel'),
                          onPressed: _togglePanel,
                          horizontalPadding: 8,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 6,
                            children: [
                              ToggleIconSwitcher(
                                child: Icon(
                                  _showPanel
                                      ? Icons.view_sidebar_rounded
                                      : Icons.view_sidebar_outlined,
                                  key: ValueKey(_showPanel),
                                  size: 18,
                                ),
                              ),
                              if (!narrow) Text(compact ? tr('选集') : toggle),
                            ],
                          ),
                        ),
                      ),
                    ] else
                      Semantics(
                        label: tr('下载选集'),
                        button: true,
                        excludeSemantics: true,
                        child: IconButton(
                          tooltip: tr('下载选集'),
                          onPressed: _canDownload && _roomy
                              ? _startSelection
                              : null,
                          icon: const Icon(Icons.download_rounded),
                          style: IconButton.styleFrom(
                            fixedSize: const Size.square(44),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return AnimatedBuilder(
      animation: routeAnim,
      child: bar,
      builder: (context, child) {
        final raw = routeAnim.value.clamp(0.0, 1.0);
        final closing =
            routeAnim.status == AnimationStatus.reverse ||
            routeAnim.status == AnimationStatus.dismissed;
        final settled = !closing && raw >= 1.0;
        if (settled) {
          return Opacity(
            opacity: 1,
            child: Transform.translate(offset: Offset.zero, child: child),
          );
        }
        final t = PlaybackTransitionScope.progressOf(routeAnim);
        final dy = (closing ? -6.0 : -10.0) * (1.0 - t);
        final opacity = closing
            ? 1.0
            : Curves.easeOut.transform(((t - 0.04) / 0.62).clamp(0.0, 1.0));
        return Opacity(
          opacity: opacity,
          child: Transform.translate(offset: Offset(0, dy), child: child),
        );
      },
    );
  }

  Widget _body(Widget surface) {
    final desktop = _desktopWindow;
    final width = MediaQuery.sizeOf(context).width;
    final inset = _inset;
    final overlayLayout = desktop && !_filled && !_roomy;
    final overlay = _overlayOpen;
    final panel = desktop ? _showPanel : _roomy;
    final panelWidth = desktop
        ? (width * .26).clamp(300.0, 440.0)
        : _panelWidth;
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final transition = PlaybackTransitionScope.maybeOf(context);
    final routeAnim = transition != null && !transition.instant
        ? transition.animation
        : kAlwaysCompleteAnimation;
    final drawerWidth = overlayLayout ? panelWidth + 32 : panelWidth;
    final panelContent = !desktop
        ? ClipRSuperellipse(
            borderRadius: BorderRadius.circular(20),
            child: ColoredBox(
              color: colors.surfaceContainerLow,
              child: _episodeList(),
            ),
          )
        : Material(
            color: colors.surface,
            shape: overlayLayout ? smoothShape(18) : null,
            child: Padding(
              padding: overlayLayout
                  ? const EdgeInsets.all(16)
                  : EdgeInsets.zero,
              child: _episodeList(),
            ),
          );

    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 0, inset, inset),
      child: AnimatedBuilder(
        animation: Listenable.merge([_panelController, routeAnim]),
        child: surface,
        builder: (context, stage) {
          final panelRaw = _panelController.value.clamp(0.0, 1.0);
          final panelT = _panelController.status == AnimationStatus.reverse
              ? 1.0 - _panelCurve.transform(1.0 - panelRaw)
              : _panelCurve.transform(panelRaw);
          final routeRaw = routeAnim.value.clamp(0.0, 1.0);
          final routeClosing =
              routeAnim.status == AnimationStatus.reverse ||
              routeAnim.status == AnimationStatus.dismissed;
          final routeSettled = !routeClosing && routeRaw >= 1.0;
          final routeT = routeSettled
              ? 1.0
              : PlaybackTransitionScope.progressOf(routeAnim);

          final dockedRight = !overlayLayout ? (panelWidth + 16) * panelT : 0.0;
          final stageScale = routeSettled ? 1.0 : 0.986 + 0.014 * routeT;
          final showPanelWidget = panel || panelRaw > 0.001;
          final showScrim = overlayLayout && panelT > 0.001;
          final panelAnimating =
              !routeSettled || (panelRaw > 0.001 && panelRaw < 0.999);

          final entryFade = routeSettled || routeClosing
              ? 1.0
              : Curves.easeOut.transform(
                  ((routeT - 0.10) / 0.76).clamp(0.0, 1.0),
                );
          final entryDx = routeSettled
              ? 0.0
              : (routeClosing ? 16.0 : 24.0) * (1.0 - routeT);
          final slideDistance = overlayLayout
              ? drawerWidth + inset
              : panelWidth + 16;
          final panelDx = slideDistance * (1.0 - panelT) + entryDx;
          final panelOpacity = (Curves.easeOut.transform(panelT) * entryFade)
              .clamp(0.0, 1.0);

          return ClipRect(
            clipBehavior: panelAnimating ? Clip.hardEdge : Clip.none,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Padding(
                  padding: EdgeInsets.only(right: dockedRight),
                  child: Transform.scale(
                    scale: stageScale,
                    child: ExcludeFocus(excluding: overlay, child: stage!),
                  ),
                ),
                if (showScrim)
                  ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(18),
                    child: IgnorePointer(
                      ignoring: !overlay,
                      child: ModalBarrier(
                        color: Colors.black.withValues(alpha: 0.28 * panelT),
                        dismissible: overlay && !_selecting,
                        onDismiss: _togglePanel,
                        semanticsLabel: tr('收起选集'),
                      ),
                    ),
                  ),
                if (showPanelWidget)
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: drawerWidth,
                    child: IgnorePointer(
                      ignoring: !panel,
                      child: ExcludeFocus(
                        excluding: !panel,
                        child: Opacity(
                          opacity: panelOpacity,
                          child: Transform.translate(
                            offset: Offset(panelDx, 0),
                            child: overlayLayout
                                ? DecoratedBox(
                                    decoration: ShapeDecoration(
                                      shape: smoothShape(18),
                                      shadows: [
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha:
                                                (dark ? 0.42 : 0.16) * panelT,
                                          ),
                                          blurRadius: 24,
                                          offset: const Offset(-4, 0),
                                        ),
                                      ],
                                    ),
                                    child: panelContent,
                                  )
                                : panelContent,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _episodeList() => EpisodeGrid(
    desktopPlayer: _desktopWindow,
    inset: _desktopWindow ? 0 : 16,
    minCellWidth: _desktopWindow
        ? 53 *
              (MediaQuery.textScalerOf(context).scale(13.5) / 13.5).clamp(
                1.0,
                2.0,
              )
        : null,
    episodes: _episodes,
    current: _playback.index,
    selecting: _selecting,
    selected: _selected,
    onSelectionChanged: () => setState(() {}),
    onPick: (index) {
      if (index != _playback.index) unawaited(_playback.play(index));
      if (_overlayOpen) {
        setState(() => _panelVisible = false);
        _syncPanel(false);
      }
      _focus.requestFocus();
    },
  );
}
