import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

Future<void> _toggle(BuildContext context, LocalStore store, Drama drama) =>
    store.toggleFavorite(drama).catchError((Object failure) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    });

Future<void> quickFollow(
  BuildContext context,
  LocalStore store,
  Drama drama,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final followed = store.isFavorite(drama.id);
  try {
    await store.toggleFavorite(drama);
  } catch (failure) {
    messenger.showSnackBar(SnackBar(content: Text('$failure')));
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        persist: false,
        content: Text(
          followed
              ? tr('已取消追剧「{0}」', [drama.title])
              : tr('已追剧「{0}」', [drama.title]),
        ),
        action: SnackBarAction(
          label: tr('撤销'),
          onPressed: () => store
              .toggleFavorite(drama)
              .catchError(
                (Object failure) =>
                    messenger.showSnackBar(SnackBar(content: Text('$failure'))),
              ),
        ),
      ),
    );
}

class FollowPill extends StatelessWidget {
  const FollowPill({
    super.key,
    required this.store,
    required this.drama,
    this.height = 40,
    this.radius,
    this.desktopToolbar = false,
    this.detail = false,
    this.onToggled,
    this.focusNode,
  });
  final LocalStore store;
  final Drama drama;
  final double height;
  final double? radius;
  final bool desktopToolbar;
  final bool detail;
  final VoidCallback? onToggled;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final followed = store.isFavorite(drama.id);
      final corner = radius ?? height / 2;
      final button = FilledButton.tonalIcon(
        key: const ValueKey('follow-toggle'),
        focusNode: focusNode,
        onPressed: () {
          _toggle(context, store, drama);
          onToggled?.call();
        },
        style: FilledButton.styleFrom(
          minimumSize: Size(0, height),
          visualDensity: desktopToolbar || detail
              ? VisualDensity.standard
              : null,
          backgroundColor: detail
              ? Theme.of(context).colorScheme.secondaryContainer
              : null,
          foregroundColor: detail
              ? Theme.of(context).colorScheme.onSecondaryContainer
              : null,
          tapTargetSize: desktopToolbar
              ? MaterialTapTargetSize.shrinkWrap
              : null,
          padding: EdgeInsets.fromLTRB(height / 4, 0, height * 0.35, 0),
          shape: desktopToolbar || detail
              ? smoothShape(corner)
              : RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(corner),
                ),
          splashFactory: desktopToolbar ? NoSplash.splashFactory : null,
          iconSize: height * 0.45,
          textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
            fontSize: height >= 44 ? 15 : 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        icon: ToggleIconSwitcher(
          child: Icon(
            followed ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
            key: ValueKey(followed),
          ),
        ),
        label: Stack(
          alignment: Alignment.center,
          children: [
            Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: Text(tr('已追剧')),
            ),
            FadeSwitcher(
              duration: Motion.short,
              child: Text(
                followed ? tr('已追剧') : tr('追剧'),
                key: ValueKey(followed),
              ),
            ),
          ],
        ),
      );
      return desktopToolbar ? button : FocusRing(radius: corner, child: button);
    },
  );
}

class FollowIcon extends StatelessWidget {
  const FollowIcon({
    super.key,
    required this.store,
    required this.drama,
    required this.color,
    required this.activeColor,
    this.size = 24,
    this.extent = 48,
  });
  final LocalStore store;
  final Drama drama;
  final Color color;
  final Color activeColor;
  final double size;
  final double extent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final followed = store.isFavorite(drama.id);
      return Semantics(
        label: followed ? tr('已追剧，轻点取消') : tr('追剧'),
        button: true,
        excludeSemantics: true,
        child: IconButton(
          key: const ValueKey('follow-toggle'),
          onPressed: () => _toggle(context, store, drama),
          style: IconButton.styleFrom(fixedSize: Size.square(extent)),
          icon: ToggleIconSwitcher(
            child: Icon(
              followed ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
              key: ValueKey(followed),
              size: size,
              color: followed ? activeColor : color,
            ),
          ),
        ),
      );
    },
  );
}
