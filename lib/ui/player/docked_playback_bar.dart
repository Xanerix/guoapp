import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../background_playback.dart';
import '../../local_store.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../widgets/cover_image.dart';
import 'playback_page.dart';
import 'player_surface.dart';

class DockedPlaybackBar extends StatelessWidget {
  const DockedPlaybackBar({
    super.key,
    required this.store,
    this.bottomInset = false,
  });

  final LocalStore store;
  final bool bottomInset;

  void _restore(BuildContext context, BackgroundPlaybackController background) {
    final handle = background.take();
    if (handle == null) return;
    unawaited(
      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaybackPage(store: store, handle: handle),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (AppScope.formFactorOf(context) == FormFactor.television) {
      return const SizedBox.shrink();
    }
    final background = AppScope.of(context).backgroundPlayback;
    if (background == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: background,
      builder: (context, _) {
        final session = background.session;
        if (session == null || !session.usable) {
          return const SizedBox.shrink();
        }
        return _BarContent(
          session: session,
          bottomInset: bottomInset,
          onRestore: () => _restore(context, background),
          onClose: background.stop,
        );
      },
    );
  }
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

  String _subtitle() {
    final episode = session.episode.label;
    if (session.error != null) return tr('播放失败');
    if (session.loading) return tr('正在加载 · {0}', [episode]);
    if (session.paused) return tr('已暂停 · {0}', [episode]);
    return episode;
  }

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
                              _subtitle(),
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
                            icon: Icon(
                              session.error != null
                                  ? Icons.refresh_rounded
                                  : active
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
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
