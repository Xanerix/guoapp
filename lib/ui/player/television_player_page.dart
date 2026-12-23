import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../drama_skip_range.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../widgets/motion/motion_widgets.dart';
import 'danmaku_overlay.dart';
import 'fade_presence.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_status.dart';
import 'player_surface.dart';
import 'player_video.dart';
import 'skip_settings.dart';

enum _Menu { speed, quality, fit, skip }

enum _SkipItem { intro, outro, clear }

final _arrows = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
};

final _confirms = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
};

class TelevisionPlayerPage extends StatefulWidget {
  const TelevisionPlayerPage({super.key, required this.handle});
  final PlaybackHandle handle;

  @override
  State<TelevisionPlayerPage> createState() => _TelevisionPlayerPageState();
}

class _TelevisionPlayerPageState extends State<TelevisionPlayerPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _surface = FocusNode(debugLabel: 'tv-player');
  final _bar = FocusNode(debugLabel: 'tv-player-bar');
  final _previous = FocusNode();
  final _play = FocusNode();
  final _next = FocusNode();
  final _danmaku = FocusNode();
  final _speed = FocusNode();
  final _quality = FocusNode();
  final _fit = FocusNode();
  final _skip = FocusNode();
  final _retry = FocusNode();
  final _options = <FocusNode>[];
  final _links = {for (final menu in _Menu.values) menu: LayerLink()};
  StreamSubscription<bool>? _playing;
  Player? _bound;
  Timer? _hideTimer;
  Timer? _seekCommit;
  Timer? _seekDisplay;
  Timer? _noticeTimer;
  String _notice = '';
  bool _visible = true;
  bool _failed = false;
  _Menu? _menu;
  _Menu? _displayedMenu;
  late final AnimationController _menuController;
  late final CurvedAnimation _menuAnimation;
  int _menuGeneration = 0;
  Duration? _seekTarget;
  Duration _seekFrom = Duration.zero;
  int _seekOffset = 0;
  bool _seekShown = false;

  PlaybackSession get _session => widget.handle.session;

  @override
  void initState() {
    super.initState();
    _menuController = AnimationController(vsync: this);
    _menuAnimation = CurvedAnimation(
      parent: _menuController,
      curve: Motion.enter,
      reverseCurve: Motion.exit,
    );
    _menuController.addStatusListener(_menuAnimationStatusChanged);
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_changed);
    _session.skipNotice.addListener(_onSkipNotice);
    _changed();
    _scheduleHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _play.requestFocus();
      _onSkipNotice();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final duration = Motion.of(context, Motion.short);
    _menuController
      ..duration = duration
      ..reverseDuration = duration;
  }

  void _menuAnimationStatusChanged(AnimationStatus status) {
    if (status != AnimationStatus.dismissed ||
        _menu != null ||
        _displayedMenu == null ||
        !mounted) {
      return;
    }
    setState(() => _displayedMenu = null);
  }

  @override
  void didUpdateWidget(TelevisionPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.handle.session, _session)) {
      oldWidget.handle.session.removeListener(_changed);
      oldWidget.handle.session.skipNotice.removeListener(_onSkipNotice);
      _session.addListener(_changed);
      _session.skipNotice.addListener(_onSkipNotice);
      _changed();
      WidgetsBinding.instance.addPostFrameCallback((_) => _onSkipNotice());
    }
  }

  void _onSkipNotice() {
    if (!mounted) return;
    final message = _session.takePendingSkipNotice();
    if (message != null) _sayNotice(message);
  }

  void _sayNotice(String text) {
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _notice = '');
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_changed);
    _session.skipNotice.removeListener(_onSkipNotice);
    unawaited(_playing?.cancel());
    _hideTimer?.cancel();
    _seekCommit?.cancel();
    _seekDisplay?.cancel();
    _noticeTimer?.cancel();
    _menuController.removeStatusListener(_menuAnimationStatusChanged);
    _menuAnimation.dispose();
    _menuController.dispose();
    for (final node in [
      _surface,
      _bar,
      _previous,
      _play,
      _next,
      _danmaku,
      _speed,
      _quality,
      _fit,
      _skip,
      _retry,
      ..._options,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _session.setForeground(state == AppLifecycleState.resumed);
  }

  void _changed() {
    final player = _session.player;
    if (!identical(player, _bound)) {
      _bound = player;
      unawaited(_playing?.cancel());
      _playing = player.stream.playing.listen((playing) {
        if (!mounted) return;
        if (playing) {
          _scheduleHide();
        } else if (_session.paused || !_session.hasNext) {
          _reveal();
        }
        setState(() {});
      });
    }
    final failed = _session.error != null;
    if (failed == _failed) return;
    _failed = failed;
    _closeMenu(refocus: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (failed) {
        _retry.requestFocus();
      } else {
        _reveal(force: true);
      }
    });
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted ||
          !_visible ||
          _menu != null ||
          !_session.player.state.playing ||
          _session.error != null) {
        return;
      }
      _hide();
    });
  }

  void _hide() {
    _hideTimer?.cancel();
    _surface.requestFocus();
    setState(() => _visible = false);
  }

  void _reveal({bool force = false}) {
    if (_visible && !force) return _scheduleHide();
    setState(() => _visible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _visible && _menu == null) _play.requestFocus();
    });
    _scheduleHide();
  }

  void _back() {
    if (_menu != null) {
      _closeMenu();
    } else if (_visible) {
      _hide();
    }
  }

  void _tapSurface() {
    if (_menu != null) {
      _closeMenu();
    } else if (_visible) {
      _hide();
    } else {
      _reveal();
    }
  }

  void _doubleTapSurface() {
    if (_menu != null) _closeMenu();
    _session.togglePlayback();
  }

  Duration? _seekFraction(double dx, double width) {
    final duration = _session.player.state.duration;
    if (!_session.ready || duration <= Duration.zero || width <= 0) return null;
    final fraction = (dx / width).clamp(0.0, 1.0);
    return Duration(milliseconds: (duration.inMilliseconds * fraction).round());
  }

  void _previewSeekAt(double dx, double width) {
    final target = _seekFraction(dx, width);
    if (target == null) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    setState(() {
      _seekTarget = target;
      _seekShown = true;
    });
  }

  void _commitPointerSeek([Duration? target]) {
    final resolved = target ?? _seekTarget;
    if (resolved == null) return;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _scheduleHide();
    setState(() {
      _seekTarget = resolved;
      _seekShown = false;
    });
    unawaited(_session.seekTo(resolved));
    _seekDisplay = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _seekTarget = null);
    });
  }

  void _step(int seconds) {
    final state = _session.player.state;
    final duration = state.duration;
    if (!_session.ready || duration <= Duration.zero) return;
    if (!(_seekCommit?.isActive ?? false)) {
      _seekFrom = _seekTarget ?? state.position;
      _seekOffset = 0;
    }
    _seekOffset += seconds;
    final target = _seekFrom.inMilliseconds + _seekOffset * 1000;
    _seekDisplay?.cancel();
    _seekCommit?.cancel();
    _seekCommit = Timer(const Duration(milliseconds: 500), _commitSeek);
    setState(() {
      _seekTarget = Duration(
        milliseconds: target.clamp(0, duration.inMilliseconds),
      );
      _seekShown = true;
    });
    if (_visible) _scheduleHide();
  }

  void _commitSeek() {
    final target = _seekTarget;
    if (target == null) return;
    unawaited(_session.seekTo(target));
    _seekDisplay = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      setState(() {
        _seekShown = false;
        _seekTarget = null;
      });
    });
  }

  void _episode(int direction) {
    if (direction < 0) {
      unawaited(_session.previous());
    } else {
      unawaited(_session.next());
    }
    _reveal();
  }

  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('播放偏好未能保存，请重试'))));
    }
  }

  List<FocusNode> get _row => [
    _previous,
    _play,
    _next,
    if (_session.danmakuSupported) _danmaku,
    _skip,
    _speed,
    _quality,
    if (!_session.audio) _fit,
  ];

  bool _enabled(FocusNode node) =>
      node == _previous && _session.hasPrevious ||
      node == _next && _session.hasNext ||
      node == _speed && _session.ready ||
      node == _quality && _session.ready && !_session.local ||
      node == _play ||
      node == _fit ||
      node == _skip ||
      node == _danmaku;

  void _moveInRow(FocusNode from, int direction) {
    final row = _row;
    for (
      var index = row.indexOf(from) + direction;
      index >= 0 && index < row.length;
      index += direction
    ) {
      if (_enabled(row[index])) return row[index].requestFocus();
    }
  }

  List<Object> _values(_Menu menu) => switch (menu) {
    _Menu.speed => playbackSpeedOptions(_session.speed).reversed.toList(),
    _Menu.quality => [..._session.qualities, 0],
    _Menu.fit => VideoFit.values,
    _Menu.skip => [
      _SkipItem.intro,
      _SkipItem.outro,
      if (_session.skipRange.enabled) _SkipItem.clear,
    ],
  };

  Object? _selected(_Menu menu) => switch (menu) {
    _Menu.speed => _session.speed,
    _Menu.quality => _session.quality,
    _Menu.fit => _session.videoFit,
    _Menu.skip => null,
  };

  FocusNode _button(_Menu menu) => switch (menu) {
    _Menu.speed => _speed,
    _Menu.quality => _quality,
    _Menu.fit => _fit,
    _Menu.skip => _skip,
  };

  void _openMenu(_Menu menu) {
    final values = _values(menu);
    final needed = menu == _Menu.skip ? _SkipItem.values.length : values.length;
    while (_options.length < needed) {
      _options.add(FocusNode());
    }
    _hideTimer?.cancel();
    final generation = ++_menuGeneration;
    setState(() {
      _menu = menu;
      _displayedMenu = menu;
    });
    _menuController.forward();
    final selected = _selected(menu);
    final index = selected == null ? 0 : values.indexOf(selected);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _menu == menu &&
          _displayedMenu == menu &&
          _menuGeneration == generation) {
        _options[index < 0 ? 0 : index].requestFocus();
      }
    });
  }

  void _closeMenu({bool refocus = true}) {
    final menu = _menu;
    if (menu == null) return;
    _menuGeneration++;
    setState(() => _menu = null);
    if (refocus) _button(menu).requestFocus();
    _menuController.reverse();
    _scheduleHide();
  }

  void _pick(_Menu menu, Object value) {
    if (menu == _Menu.skip) {
      unawaited(_applySkipItem(value as _SkipItem));
      return;
    }
    _closeMenu();
    unawaited(
      _change(
        () => switch (menu) {
          _Menu.speed => _session.setSpeed(value as double),
          _Menu.quality => _session.setQuality(value as int),
          _Menu.fit => _session.setVideoFit(value as VideoFit),
          _Menu.skip => Future<void>.value(),
        },
      ),
    );
  }

  Future<void> _stepSkip({required bool intro, required int delta}) async {
    final range = _session.skipRange;
    final current = intro ? range.introSeconds : range.outroSeconds;
    final next = (current + delta).clamp(0, dramaSkipMaxSeconds);
    if (next == current) return;
    await _change(() async {
      if (intro) {
        await _session.setIntroSeconds(next);
        _sayNotice(
          next > 0 ? tr('已设片头 {0}', [formatSkipClock(next)]) : tr('已关闭跳过片头'),
        );
      } else {
        await _session.setOutroSeconds(next);
        _sayNotice(
          next > 0 ? tr('已设片尾 {0}', [formatSkipClock(next)]) : tr('已关闭跳过片尾'),
        );
      }
    });
  }

  Future<void> _applySkipItem(_SkipItem item) async {
    switch (item) {
      case _SkipItem.intro:
        final seconds = _session.captureIntroSeconds();
        await _change(() async {
          await _session.setIntroSeconds(seconds);
          _sayNotice(
            seconds > 0
                ? tr('已设片头 {0}', [formatSkipClock(seconds)])
                : tr('已关闭跳过片头'),
          );
        });
      case _SkipItem.outro:
        final seconds = _session.captureOutroSeconds();
        if (seconds == null) {
          _sayNotice(tr('暂未获取到视频时长'));
          return;
        }
        await _change(() async {
          await _session.setOutroSeconds(seconds);
          _sayNotice(
            seconds > 0
                ? tr('已设片尾 {0}', [formatSkipClock(seconds)])
                : tr('已关闭跳过片尾'),
          );
        });
      case _SkipItem.clear:
        _closeMenu();
        await _change(() async {
          await _session.clearSkipRange();
          _sayNotice(tr('已关闭跳过片头片尾'));
        });
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || _session.error != null) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    switch (key) {
      case LogicalKeyboardKey.mediaPlayPause || LogicalKeyboardKey.space:
        if (down) _session.togglePlayback();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaPlay || LogicalKeyboardKey.mediaPause:
        if (down &&
            _session.player.state.playing !=
                (key == LogicalKeyboardKey.mediaPlay)) {
          _session.togglePlayback();
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackNext:
        if (down) _episode(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaTrackPrevious:
        if (down) _episode(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaFastForward:
        _step(10);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.mediaRewind:
        _step(-10);
        return KeyEventResult.handled;
    }
    if (_menu case final menu?) return _menuKey(menu, key);
    final horizontal = key == LogicalKeyboardKey.arrowLeft
        ? -1
        : key == LogicalKeyboardKey.arrowRight
        ? 1
        : 0;
    if (!_visible) {
      if (horizontal != 0) {
        _step(horizontal * 10);
        return KeyEventResult.handled;
      }
      if (_arrows.contains(key) || _confirms.contains(key)) {
        if (down) _reveal();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    _scheduleHide();
    final node = FocusManager.instance.primaryFocus;
    if (node == _bar) {
      if (horizontal != 0) {
        _step(horizontal * 10);
      } else if (key == LogicalKeyboardKey.arrowDown) {
        _play.requestFocus();
      } else if (_confirms.contains(key)) {
        if (down) _session.togglePlayback();
      } else if (key != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    if (node != null && _row.contains(node)) {
      if (horizontal != 0) {
        _moveInRow(node, horizontal);
      } else if (key == LogicalKeyboardKey.arrowUp) {
        _bar.requestFocus();
      }
    } else {
      _play.requestFocus();
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _menuKey(_Menu menu, LogicalKeyboardKey key) {
    if (!_arrows.contains(key)) return KeyEventResult.ignored;
    final values = _values(menu);
    final count = values.length;
    final index = _options.indexWhere((node) => node.hasPrimaryFocus);
    if (menu == _Menu.skip &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      if (index >= 0 && index < count) {
        final item = values[index] as _SkipItem;
        if (item == _SkipItem.intro || item == _SkipItem.outro) {
          unawaited(
            _stepSkip(
              intro: item == _SkipItem.intro,
              delta: key == LogicalKeyboardKey.arrowLeft ? -5 : 5,
            ),
          );
        }
      }
      return KeyEventResult.handled;
    }
    final step = key == LogicalKeyboardKey.arrowUp
        ? -1
        : key == LogicalKeyboardKey.arrowDown
        ? 1
        : 0;
    final target = index < 0 ? 0 : (index + step).clamp(0, count - 1);
    _options[target].requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final dark = playerTheme(context, television: true);
    return Theme(
      data: dark,
      child: ListenableBuilder(
        listenable: _session,
        builder: (context, _) {
          final failed = _session.error != null;
          return PopScope(
            canPop: failed || !_visible && _menu == null,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _back();
            },
            child: Focus(
              focusNode: _surface,
              autofocus: true,
              onKeyEvent: _key,
              child: Scaffold(
                backgroundColor: Colors.black,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    PlayerVideo(
                      key: ValueKey(_session.player),
                      handle: widget.handle,
                      player: _session.player,
                      fit: _session.videoFit,
                    ),
                    DanmakuOverlay(
                      controller: _session.danmaku,
                      video: _session.videoSize,
                      fit: _session.videoFit,
                      style: _session.danmakuStyle,
                    ),
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: failed ? null : _tapSurface,
                        onDoubleTap: failed ? null : _doubleTapSurface,
                      ),
                    ),
                    FadePresence(
                      duration: Motion.medium,
                      child: _session.loading
                          ? PlaybackLoading(session: _session)
                          : null,
                    ),
                    FadePresence(
                      duration: Motion.medium,
                      child: _session.ready && _session.stalled
                          ? const Center(child: CircularProgressIndicator())
                          : null,
                    ),
                    FadePresence(
                      child: !_visible && _seekShown
                          ? const _Shade(top: false)
                          : null,
                    ),
                    FadePresence(
                      child: !_visible && _seekShown ? _bubble() : null,
                    ),
                    FadePresence(
                      child: _notice.isNotEmpty ? _noticeBubble() : null,
                    ),
                    if (!_visible && _seekShown)
                      _progress(bottom: 27, focusable: false),
                    IgnorePointer(
                      ignoring: !_visible || failed,
                      child: ExcludeFocus(
                        excluding: !_visible || failed,
                        child: AnimatedOpacity(
                          opacity: _visible ? 1 : 0,
                          duration: Motion.of(context, Motion.short),
                          curve: _visible ? Motion.enter : Motion.exit,
                          child: _controls(context),
                        ),
                      ),
                    ),
                    if (_session.saveWarning case final warning?)
                      _saveWarning(warning),
                    if (_session.error case final error?)
                      PlaybackFailure(
                        session: _session,
                        error: error,
                        retryFocus: _retry,
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final playing = _session.player.state.playing;
    final menu = _displayedMenu;
    final menuOpen = _menu != null;
    final preferences = _session.preferences;
    return Stack(
      fit: StackFit.expand,
      children: [
        const _Shade(top: true),
        const _Shade(top: false),
        Positioned(
          left: televisionInset,
          right: televisionInset,
          top: 27,
          child: Row(
            spacing: 24,
            children: [
              Expanded(
                child: Text(
                  '${_session.detail.drama.title} ${_session.episode.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    shadows: [Shadow(color: Color(0x66000000), blurRadius: 3)],
                  ),
                ),
              ),
              if (_visible &&
                  (preferences.showNetworkSpeed || preferences.showClock)) ...[
                Row(
                  spacing: 16,
                  children: [
                    if (preferences.showNetworkSpeed)
                      NetworkSpeedText(session: _session, style: _statusStyle),
                    if (preferences.showClock)
                      const ClockText(style: _statusStyle),
                  ],
                ),
              ],
            ],
          ),
        ),
        _progress(bottom: 103, focusable: true),
        Positioned(
          left: televisionInset,
          right: televisionInset,
          bottom: 27,
          height: 60,
          child: Row(
            spacing: 12,
            children: [
              _round(
                _previous,
                Icons.skip_previous_rounded,
                tr('上一集'),
                () => _episode(-1),
              ),
              _round(
                _play,
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                playing ? tr('暂停') : tr('播放'),
                _session.togglePlayback,
                strong: true,
              ),
              _round(
                _next,
                Icons.skip_next_rounded,
                tr('下一集'),
                () => _episode(1),
              ),
              const Spacer(),
              if (_session.danmakuSupported)
                _pill(
                  _danmaku,
                  _session.danmakuEnabled ? tr('弹幕 开') : tr('弹幕 关'),
                  _session.danmakuEnabled ? tr('关闭弹幕') : tr('打开弹幕'),
                  () => unawaited(_change(_session.toggleDanmaku)),
                  color: _session.danmakuEnabled ? colors.primary : null,
                ),
              CompositedTransformTarget(
                link: _links[_Menu.skip]!,
                child: _pill(
                  _skip,
                  _session.skipRange.enabled ? tr('跳过 开') : tr('片头尾'),
                  tr('跳过片头片尾'),
                  () => _openMenu(_Menu.skip),
                  color: _session.skipRange.enabled ? colors.primary : null,
                ),
              ),
              CompositedTransformTarget(
                link: _links[_Menu.speed]!,
                child: _pill(
                  _speed,
                  '${_session.speed}x',
                  tr('倍速'),
                  () => _openMenu(_Menu.speed),
                ),
              ),
              CompositedTransformTarget(
                link: _links[_Menu.quality]!,
                child: _pill(
                  _quality,
                  _session.qualityLabel,
                  tr('清晰度'),
                  () => _openMenu(_Menu.quality),
                ),
              ),
              if (!_session.audio)
                CompositedTransformTarget(
                  link: _links[_Menu.fit]!,
                  child: _pill(
                    _fit,
                    tr('比例 {0}', [_session.videoFit.label]),
                    tr('画面比例'),
                    () => _openMenu(_Menu.fit),
                  ),
                ),
            ],
          ),
        ),
        Positioned.fill(
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              if (menu case final displayed?)
                Align(
                  alignment: Alignment.topLeft,
                  child: CompositedTransformFollower(
                    link: _links[displayed]!,
                    showWhenUnlinked: false,
                    targetAnchor: Alignment.topRight,
                    followerAnchor: Alignment.bottomRight,
                    offset: const Offset(0, -20),
                    child: IgnorePointer(
                      ignoring: !menuOpen,
                      child: ExcludeFocus(
                        excluding: !menuOpen,
                        child: ExcludeSemantics(
                          excluding: !menuOpen,
                          child: FadeTransition(
                            opacity: _menuAnimation,
                            child: SlideTransition(
                              position: Tween<Offset>(
                                begin: const Offset(.04, 0),
                                end: Offset.zero,
                              ).animate(_menuAnimation),
                              child: _menuBody(displayed),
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
      ],
    );
  }

  static const _statusStyle = TextStyle(
    color: Colors.white,
    fontSize: 24,
    fontWeight: FontWeight.w600,
    height: 1.3,
    fontFeatures: [FontFeature.tabularFigures()],
    shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );

  Widget _noticeBubble() => IgnorePointer(
    child: Align(
      alignment: const Alignment(0, -.45),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .68),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _notice,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _bubble() {
    final forward = _seekOffset >= 0;
    return Align(
      alignment: const Alignment(0, -.07),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(
              forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
              size: 24,
              color: Colors.white,
            ),
            Text(
              tr('{0} {1} 秒', [
                forward ? tr('快进') : tr('快退'),
                _seekOffset.abs(),
              ]),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _progress({required double bottom, required bool focusable}) =>
      Positioned(
        left: televisionInset,
        right: televisionInset,
        bottom: bottom,
        height: 28,
        child: PlaybackProgressBuilder(
          player: _session.player,
          active: !focusable || _visible,
          builder: (context) => ListenableBuilder(
            listenable: _bar,
            builder: (context, _) => _progressRow(
              focused: focusable && _bar.hasPrimaryFocus,
              focusable: focusable,
            ),
          ),
        ),
      );

  Widget _progressRow({required bool focused, required bool focusable}) {
    final colors = Theme.of(context).colorScheme;
    final state = _session.player.state;
    final duration = state.duration;
    final total = duration.inMilliseconds;
    final position = _seekTarget ?? state.position;
    double fraction(Duration value) =>
        total > 0 ? (value.inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
    final played = fraction(position);
    final thickness = focused
        ? 8.0
        : _seekShown
        ? 6.0
        : 4.0;
    final knob = focused
        ? 20.0
        : _seekShown
        ? 14.0
        : 0.0;
    const clock = TextStyle(
      color: Colors.white,
      fontSize: 16,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final track = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final x = width * played;
        final skip = skipTrackFractions(_session.skipRange, duration);
        final marker = colors.primaryFixedDim.withValues(alpha: .72);
        final bar = Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            Container(
              height: thickness,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .22),
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            Container(
              width: width * fraction(state.buffer),
              height: thickness,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .38),
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            Container(
              width: x,
              height: thickness,
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(thickness / 2),
              ),
            ),
            if (skip.intro > 0)
              Positioned(
                left: 0,
                width: width * skip.intro,
                child: Container(
                  height: thickness,
                  decoration: BoxDecoration(
                    color: marker,
                    borderRadius: BorderRadius.circular(thickness / 2),
                  ),
                ),
              ),
            if (skip.outro > 0)
              Positioned(
                right: 0,
                width: width * skip.outro,
                child: Container(
                  height: thickness,
                  decoration: BoxDecoration(
                    color: marker,
                    borderRadius: BorderRadius.circular(thickness / 2),
                  ),
                ),
              ),
            if (knob > 0)
              Positioned(
                left: x - knob / 2,
                child: Container(
                  width: knob,
                  height: knob,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: focused
                        ? [
                            BoxShadow(
                              color: colors.primary.withValues(alpha: .45),
                              spreadRadius: 5,
                            ),
                          ]
                        : null,
                  ),
                ),
              ),
            if (focused)
              Positioned(
                left: x,
                bottom: 24,
                child: FractionalTranslation(
                  translation: const Offset(-.5, 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    decoration: ShapeDecoration(
                      color: Colors.white,
                      shape: smoothShape(8),
                      shadows: const [
                        BoxShadow(
                          color: Color(0x59000000),
                          blurRadius: 14,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Text(
                      formatClock(position),
                      style: const TextStyle(
                        color: Color(0xFF111111),
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
        if (!focusable) return bar;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => _commitPointerSeek(
            _seekFraction(details.localPosition.dx, width),
          ),
          onHorizontalDragStart: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragUpdate: (details) =>
              _previewSeekAt(details.localPosition.dx, width),
          onHorizontalDragEnd: (_) => _commitPointerSeek(),
          onHorizontalDragCancel: () => setState(() {
            _seekTarget = null;
            _seekShown = false;
          }),
          child: bar,
        );
      },
    );
    return Row(
      spacing: 16,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(position),
            style: clock.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(
          child: focusable
              ? Semantics(
                  label: tr('播放进度'),
                  value: formatClock(position),
                  child: Focus(focusNode: _bar, child: track),
                )
              : track,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Text(
            formatClock(duration),
            textAlign: TextAlign.right,
            style: clock.copyWith(color: Colors.white.withValues(alpha: .72)),
          ),
        ),
      ],
    );
  }

  Widget _control(
    FocusNode node,
    String label,
    VoidCallback onPressed, {
    required ShapeBorder shape,
    required Widget Function(bool focused, bool enabled) builder,
  }) {
    final enabled = _enabled(node);
    return Semantics(
      label: label,
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      child: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final focused = enabled && node.hasPrimaryFocus;
          return AnimatedScale(
            scale: focused ? 1.08 : 1,
            duration: Motion.of(context, const Duration(milliseconds: 120)),
            curve: Motion.enter,
            child: InkWell(
              focusNode: node,
              canRequestFocus: enabled,
              onTap: enabled
                  ? () {
                      onPressed();
                      if (_menu == null && _visible) _scheduleHide();
                    }
                  : null,
              customBorder: shape,
              focusColor: Colors.transparent,
              hoverColor: Colors.transparent,
              highlightColor: Colors.transparent,
              splashColor: Colors.transparent,
              child: builder(focused, enabled),
            ),
          );
        },
      ),
    );
  }

  Decoration _look(bool focused, bool enabled, ShapeBorder shape, double rest) {
    final colors = Theme.of(context).colorScheme;
    return ShapeDecoration(
      shape: shape,
      color: focused
          ? colors.primary
          : Colors.white.withValues(alpha: enabled ? rest : .06),
      shadows: focused
          ? const [
              BoxShadow(
                color: Color(0x73000000),
                blurRadius: 20,
                offset: Offset(0, 6),
              ),
            ]
          : null,
    );
  }

  Color _ink(bool focused, bool enabled, [Color? color]) {
    if (focused) return Theme.of(context).colorScheme.onPrimary;
    if (!enabled) return Colors.white.withValues(alpha: .3);
    return color ?? Colors.white;
  }

  Widget _round(
    FocusNode node,
    IconData icon,
    String label,
    VoidCallback onPressed, {
    bool strong = false,
  }) {
    const shape = CircleBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        width: 52,
        height: 52,
        decoration: _look(focused, enabled, shape, strong ? .22 : .14),
        child: ToggleIconSwitcher(
          child: Icon(
            icon,
            key: ValueKey(icon),
            size: strong ? 24 : 22,
            color: _ink(focused, enabled),
          ),
        ),
      ),
    );
  }

  Widget _pill(
    FocusNode node,
    String text,
    String label,
    VoidCallback onPressed, {
    Color? color,
  }) {
    const shape = StadiumBorder();
    return _control(
      node,
      label,
      onPressed,
      shape: shape,
      builder: (focused, enabled) => AnimatedContainer(
        duration: Motion.of(context, const Duration(milliseconds: 120)),
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        alignment: Alignment.center,
        decoration: _look(focused, enabled, shape, .14),
        child: Text(
          text,
          style: TextStyle(
            color: _ink(focused, enabled, color),
            fontSize: 17,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }

  Widget _menuBody(_Menu menu) {
    if (menu == _Menu.skip) return _skipMenuBody();
    final colors = Theme.of(context).colorScheme;
    final values = _values(menu);
    final selected = _selected(menu);
    String label(Object value) => switch (menu) {
      _Menu.speed => '${value}x',
      _Menu.quality => value == 0 ? tr('自动') : '${value}P',
      _Menu.fit => (value as VideoFit).label,
      _Menu.skip => '',
    };
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: ShapeDecoration(
        color: const Color(0xF018181A),
        shape: smoothShape(16),
        shadows: const [
          BoxShadow(
            color: Color(0x80000000),
            blurRadius: 32,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 2,
          children: [
            for (final (index, value) in values.indexed)
              ListenableBuilder(
                listenable: _options[index],
                builder: (context, _) {
                  final focused = _options[index].hasPrimaryFocus;
                  final current = value == selected;
                  final color = focused
                      ? colors.onPrimary
                      : current
                      ? colors.primary
                      : Colors.white.withValues(alpha: .88);
                  return Semantics(
                    label: label(value),
                    selected: current,
                    button: true,
                    excludeSemantics: true,
                    child: InkWell(
                      focusNode: _options[index],
                      onTap: () => _pick(menu, value),
                      customBorder: smoothShape(10),
                      focusColor: Colors.transparent,
                      hoverColor: Colors.transparent,
                      highlightColor: Colors.transparent,
                      splashColor: Colors.transparent,
                      child: Container(
                        height: 44,
                        padding: const EdgeInsets.fromLTRB(12, 0, 18, 0),
                        decoration: ShapeDecoration(
                          color: focused ? colors.primary : null,
                          shape: smoothShape(10),
                        ),
                        child: Row(
                          spacing: 8,
                          children: [
                            SizedBox(
                              width: 18,
                              child: current
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 18,
                                      color: color,
                                    )
                                  : null,
                            ),
                            Text(
                              label(value),
                              style: TextStyle(
                                color: color,
                                fontSize: 17,
                                fontWeight: current || focused
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _skipMenuBody() {
    final colors = Theme.of(context).colorScheme;
    final items = _values(_Menu.skip).cast<_SkipItem>();
    return PlaybackProgressBuilder(
      player: _session.player,
      listenBuffer: false,
      minInterval: const Duration(milliseconds: 500),
      builder: (context) {
        final range = _session.skipRange;
        final state = _session.player.state;
        final duration = state.duration;
        final currentIntro = _session.captureIntroSeconds();
        final currentOutro = _session.captureOutroSeconds();
        final trigger = outroTriggerSeconds(
          introSeconds: range.introSeconds,
          outroSeconds: range.outroSeconds,
          durationSeconds: duration.inSeconds,
        );
        return Container(
          width: 396,
          padding: const EdgeInsets.all(12),
          decoration: ShapeDecoration(
            color: const Color(0xF018181A),
            shape: smoothShape(16),
            shadows: const [
              BoxShadow(
                color: Color(0x80000000),
                blurRadius: 32,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 6,
                  children: [
                    Row(
                      children: [
                        Text(
                          tr('跳过片头片尾'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          tr('仅对当前剧集生效'),
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: .56),
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    SkipTimelineBar(
                      range: range,
                      position: state.position,
                      duration: duration,
                    ),
                  ],
                ),
              ),
              for (final (index, item) in items.indexed)
                ListenableBuilder(
                  listenable: _options[index],
                  builder: (context, _) {
                    final focused = _options[index].hasPrimaryFocus;
                    final ink = focused
                        ? colors.onPrimary
                        : Colors.white.withValues(alpha: .92);
                    final subInk = focused
                        ? colors.onPrimary.withValues(alpha: .82)
                        : Colors.white.withValues(alpha: .56);
                    if (item == _SkipItem.clear) {
                      return Semantics(
                        label: tr('重置全部'),
                        button: true,
                        excludeSemantics: true,
                        child: InkWell(
                          focusNode: _options[index],
                          onTap: () => _pick(_Menu.skip, item),
                          customBorder: smoothShape(10),
                          focusColor: Colors.transparent,
                          hoverColor: Colors.transparent,
                          highlightColor: Colors.transparent,
                          splashColor: Colors.transparent,
                          child: Container(
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: ShapeDecoration(
                              color: focused
                                  ? colors.primary
                                  : Colors.white.withValues(alpha: .06),
                              shape: smoothShape(10),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              spacing: 6,
                              children: [
                                Icon(
                                  Icons.restart_alt_rounded,
                                  size: 18,
                                  color: ink,
                                ),
                                Text(
                                  tr('重置全部'),
                                  style: TextStyle(
                                    color: ink,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }
                    final isIntro = item == _SkipItem.intro;
                    final seconds = isIntro
                        ? range.introSeconds
                        : range.outroSeconds;
                    final active = seconds > 0;
                    final title = isIntro ? tr('跳过片头') : tr('跳过片尾');
                    final subtitle = isIntro
                        ? tr('确认设为 {0} · 左右微调', [formatSkipClock(currentIntro)])
                        : currentOutro == null
                        ? tr('左右微调')
                        : trigger != null
                        ? tr('确认设为 {0} · 播至 {1}', [
                            formatSkipClock(currentOutro),
                            formatSkipClock(trigger),
                          ])
                        : tr('确认设为 {0} · 左右微调', [
                            formatSkipClock(currentOutro),
                          ]);
                    final accent = isIntro ? colors.primary : colors.tertiary;
                    final valueColor = focused
                        ? colors.onPrimary
                        : active
                        ? accent
                        : Colors.white.withValues(alpha: .56);
                    return Semantics(
                      label:
                          '$title ${active ? formatSkipClock(seconds) : tr('关闭')}',
                      button: true,
                      excludeSemantics: true,
                      child: InkWell(
                        focusNode: _options[index],
                        onTap: () => _pick(_Menu.skip, item),
                        customBorder: smoothShape(10),
                        focusColor: Colors.transparent,
                        hoverColor: Colors.transparent,
                        highlightColor: Colors.transparent,
                        splashColor: Colors.transparent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: ShapeDecoration(
                            color: focused
                                ? colors.primary
                                : Colors.white.withValues(alpha: .06),
                            shape: smoothShape(10),
                          ),
                          child: Row(
                            spacing: 10,
                            children: [
                              Icon(
                                isIntro
                                    ? Icons.first_page_rounded
                                    : Icons.last_page_rounded,
                                size: 22,
                                color: focused
                                    ? colors.onPrimary
                                    : active
                                    ? accent
                                    : Colors.white.withValues(alpha: .6),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 2,
                                  children: [
                                    Text(
                                      title,
                                      style: TextStyle(
                                        color: ink,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: subInk,
                                        fontSize: 12,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 2,
                                children: [
                                  Icon(
                                    Icons.chevron_left_rounded,
                                    size: 18,
                                    color: seconds > 0
                                        ? valueColor
                                        : valueColor.withValues(alpha: .28),
                                  ),
                                  Text(
                                    active
                                        ? formatSkipClock(seconds)
                                        : tr('关闭'),
                                    style: TextStyle(
                                      color: valueColor,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                    color: seconds < dramaSkipMaxSeconds
                                        ? valueColor
                                        : valueColor.withValues(alpha: .28),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _saveWarning(String warning) => Positioned(
    top: 27,
    left: televisionInset,
    right: televisionInset,
    child: Align(
      alignment: Alignment.topCenter,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: ShapeDecoration(
          color: const Color(0xE6322424),
          shape: smoothShape(AppRadius.control),
        ),
        child: Text(
          warning,
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
      ),
    ),
  );
}

class _Shade extends StatelessWidget {
  const _Shade({required this.top});
  final bool top;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Align(
      alignment: top ? Alignment.topCenter : Alignment.bottomCenter,
      child: SizedBox(
        width: double.infinity,
        height: top ? 130 : 190,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: top
                  ? const [Color(0xA6000000), Color(0x00000000)]
                  : const [Color(0x00000000), Color(0xB3000000)],
            ),
          ),
        ),
      ),
    ),
  );
}
