import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../background_playback.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/motion/playback_route.dart';
import 'playback_page.dart';
import 'player_surface.dart';

class DockedPlaybackBar extends StatefulWidget {
  const DockedPlaybackBar({
    super.key,
    required this.store,
    this.bottomInset = false,
  });

  final LocalStore store;
  final bool bottomInset;

  @override
  State<DockedPlaybackBar> createState() => _DockedPlaybackBarState();
}

class _DockedPlaybackBarState extends State<DockedPlaybackBar>
    with SingleTickerProviderStateMixin {
  static const _curve = Cubic(0.22, 1.0, 0.36, 1.0);

  late final _controller = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.dismissed && !_active && mounted) {
        setState(() => _snapshot = null);
      }
    });
  BackgroundPlaybackController? _background;
  _BarSnapshot? _snapshot;
  bool _initialized = false;
  bool _television = false;

  PlaybackSession? get _liveSession {
    if (_television) return null;
    final session = _background?.session;
    return session != null && session.usable ? session : null;
  }

  bool get _active => _liveSession != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _television = AppScope.formFactorOf(context) == FormFactor.television;
    final next = _television ? null : AppScope.of(context).backgroundPlayback;
    if (!identical(next, _background)) {
      _background?.removeListener(_onBackgroundChanged);
      _background = next;
      _background?.addListener(_onBackgroundChanged);
    }
    final openDuration = Motion.of(context, const Duration(milliseconds: 220));
    final closeDuration = Motion.of(context, const Duration(milliseconds: 180));
    _controller
      ..duration = openDuration
      ..reverseDuration = closeDuration;
    if (!_initialized) {
      _initialized = true;
      final session = _liveSession;
      if (session != null) {
        _snapshot = _BarSnapshot.from(session);
        _controller.value = 1;
      } else {
        _controller.value = 0;
      }
    } else {
      _syncVisibility();
    }
  }

  @override
  void dispose() {
    _background?.removeListener(_onBackgroundChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onBackgroundChanged() {
    if (!mounted) return;
    setState(_syncVisibility);
  }

  void _syncVisibility() {
    final session = _liveSession;
    if (session != null) {
      _snapshot = _BarSnapshot.from(session);
      if (_controller.duration == Duration.zero) {
        _controller.value = 1;
      } else if (_controller.status != AnimationStatus.forward &&
          _controller.status != AnimationStatus.completed) {
        unawaited(_controller.forward());
      }
    } else if (_controller.reverseDuration == Duration.zero) {
      _controller.value = 0;
      _snapshot = null;
    } else if (_controller.status != AnimationStatus.reverse &&
        _controller.status != AnimationStatus.dismissed) {
      unawaited(_controller.reverse());
    }
  }

  void _restore(BuildContext context, BackgroundPlaybackController background) {
    final handle = background.take();
    if (handle == null) return;
    unawaited(
      Navigator.of(context, rootNavigator: true).push(
        buildPlaybackRoute<void>(
          context,
          style: PlaybackTransitionStyle.dock,
          builder: (_) => PlaybackPage(store: widget.store, handle: handle),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final background = _background;
    if (_television || background == null) return const SizedBox.shrink();
    final session = _liveSession;
    if (session != null) {
      _snapshot = _BarSnapshot.from(session);
    }
    final snapshot = _snapshot;
    if (snapshot == null && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    final content = session != null
        ? _BarContent(
            session: session,
            bottomInset: widget.bottomInset,
            onRestore: () => _restore(context, background),
            onClose: background.stop,
          )
        : snapshot != null
        ? _FrozenBarContent(snapshot: snapshot, bottomInset: widget.bottomInset)
        : const SizedBox.shrink();
    return AnimatedBuilder(
      animation: _controller,
      child: content,
      builder: (context, child) {
        final raw = _controller.value.clamp(0.0, 1.0);
        if (raw <= 0 && session == null) return const SizedBox.shrink();
        final t = _controller.status == AnimationStatus.reverse
            ? 1.0 - _curve.transform(1.0 - raw)
            : _curve.transform(raw);
        final settled = session != null && raw >= 1.0;
        return IgnorePointer(
          ignoring: session == null,
          child: ExcludeFocus(
            excluding: session == null,
            child: ClipRect(
              clipBehavior: settled ? Clip.none : Clip.hardEdge,
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: settled ? null : t.clamp(0.0, 1.0),
                child: Opacity(
                  opacity: settled ? 1.0 : Curves.easeOut.transform(raw),
                  child: Transform.translate(
                    offset: settled ? Offset.zero : Offset(0, 12 * (1 - t)),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BarSnapshot {
  const _BarSnapshot({
    required this.drama,
    required this.subtitle,
    required this.hasError,
    required this.active,
    required this.hasNext,
    required this.progress,
  });

  factory _BarSnapshot.from(PlaybackSession session) {
    final state = session.player.state;
    final duration = state.duration.inMilliseconds;
    final progress = duration > 0
        ? (state.position.inMilliseconds / duration).clamp(0.0, 1.0)
        : 0.0;
    return _BarSnapshot(
      drama: session.detail.drama,
      subtitle: _subtitleFor(session),
      hasError: session.error != null,
      active: !session.paused && (session.loading || state.playing),
      hasNext: session.hasNext,
      progress: progress,
    );
  }

  final Drama drama;
  final String subtitle;
  final bool hasError;
  final bool active;
  final bool hasNext;
  final double progress;
}

String _subtitleFor(PlaybackSession session) {
  final episode = session.episode.label;
  if (session.error != null) return tr('播放失败');
  if (session.loading) return tr('正在加载 · {0}', [episode]);
  if (session.paused) return tr('已暂停 · {0}', [episode]);
  return episode;
}

class _BarContent extends StatelessWidget {
  const _BarContent({
    required this.session,
    required this.bottomInset,
    required this.onRestore,
    required this.onClose,
  });

  final PlaybackSession session;
  final bool bottomInset;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final drama = session.detail.drama;
    return Material(
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        bottom: bottomInset,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ProgressStripe(session: session),
            InkWell(
              onTap: onRestore,
              child: SizedBox(
                height: 60,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 34,
                        height: 46,
                        child: DramaCover(
                          drama: drama,
                          radius: 6,
                          details: false,
                          decodeWidth: 120,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 2,
                          children: [
                            Text(
                              drama.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              _subtitleFor(session),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall?.copyWith(
                                color: session.error != null
                                    ? colors.error
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      StreamBuilder<bool>(
                        stream: session.player.stream.playing,
                        initialData: session.player.state.playing,
                        builder: (context, snapshot) {
                          final active =
                              !session.paused &&
                              (session.loading ||
                                  (snapshot.data ??
                                      session.player.state.playing));
                          final icon = session.error != null
                              ? Icons.refresh_rounded
                              : active
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded;
                          return IconButton(
                            tooltip: session.error != null
                                ? tr('重试')
                                : active
                                ? tr('暂停')
                                : tr('播放'),
                            onPressed: session.error != null
                                ? () => unawaited(session.retry())
                                : active
                                ? session.pause
                                : () => session.setPlaying(true),
                            icon: ToggleIconSwitcher(
                              child: Icon(icon, key: ValueKey(icon)),
                            ),
                          );
                        },
                      ),
                      if (session.hasNext)
                        IconButton(
                          tooltip: tr('下一集'),
                          onPressed: () => unawaited(session.next()),
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                      IconButton(
                        tooltip: tr('停止播放'),
                        onPressed: onClose,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FrozenBarContent extends StatelessWidget {
  const _FrozenBarContent({required this.snapshot, required this.bottomInset});

  final _BarSnapshot snapshot;
  final bool bottomInset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final icon = snapshot.hasError
        ? Icons.refresh_rounded
        : snapshot.active
        ? Icons.pause_rounded
        : Icons.play_arrow_rounded;
    return Material(
      color: colors.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        bottom: bottomInset,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 2,
              child: LinearProgressIndicator(
                value: snapshot.progress,
                minHeight: 2,
                backgroundColor: colors.outlineVariant.withValues(alpha: 0.35),
                valueColor: AlwaysStoppedAnimation(colors.primary),
              ),
            ),
            SizedBox(
              height: 60,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                child: Row(
                  children: [
                    SizedBox(
                      width: 34,
                      height: 46,
                      child: DramaCover(
                        drama: snapshot.drama,
                        radius: 6,
                        details: false,
                        decodeWidth: 120,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            snapshot.drama.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            snapshot.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              color: snapshot.hasError
                                  ? colors.error
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(onPressed: null, icon: Icon(icon)),
                    if (snapshot.hasNext)
                      const IconButton(
                        onPressed: null,
                        icon: Icon(Icons.skip_next_rounded),
                      ),
                    const IconButton(
                      onPressed: null,
                      icon: Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressStripe extends StatelessWidget {
  const _ProgressStripe({required this.session});

  final PlaybackSession session;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return RepaintBoundary(
      child: SizedBox(
        height: 2,
        child: PlaybackProgressBuilder(
          player: session.player,
          listenBuffer: false,
          minInterval: const Duration(seconds: 1),
          builder: (context) {
            final state = session.player.state;
            final duration = state.duration.inMilliseconds;
            final value = duration > 0
                ? (state.position.inMilliseconds / duration).clamp(0.0, 1.0)
                : 0.0;
            return LinearProgressIndicator(
              value: value,
              minHeight: 2,
              backgroundColor: colors.outlineVariant.withValues(alpha: 0.35),
              valueColor: AlwaysStoppedAnimation(colors.primary),
            );
          },
        ),
      ),
    );
  }
}
