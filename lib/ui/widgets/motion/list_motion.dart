import 'package:flutter/material.dart';

import '../../app_scope.dart';
import '../../theme/motion.dart';
import '../focus_ring.dart';

class ListMotion extends StatefulWidget {
  const ListMotion({
    super.key,
    required this.ids,
    this.filter,
    this.focusOwner,
    required this.builder,
  });

  final Iterable<Object> ids;
  final Object? filter;
  final Object? focusOwner;
  final Widget Function(ListChanges changes) builder;

  @override
  State<ListMotion> createState() => _ListMotionState();
}

class _ListMotionState extends State<ListMotion>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(vsync: this, value: 1);
  late Map<Object, int> _indices = _index();
  Map<Object, int>? _previous;

  Map<Object, int> _index() => {
    for (final (index, id) in widget.ids.indexed) id: index,
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) _reset();
  }

  void _reset() {
    _previous = null;
    if (_progress.isAnimating) _progress.value = 1;
  }

  @override
  void didUpdateWidget(ListMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = _indices;
    final sameFilter = widget.filter == oldWidget.filter;
    if (sameFilter &&
        widget.ids.length == old.length &&
        widget.ids.indexed.every((entry) => old[entry.$2] == entry.$1)) {
      return;
    }
    final next = _index();
    _indices = next;
    if (!sameFilter || next.isEmpty || old.isEmpty) {
      _reset();
      return;
    }
    if (next.length == old.length && next.keys.every(old.containsKey)) {
      _reset();
      return;
    }
    final duration = Motion.of(context, Motion.medium);
    if (duration == Duration.zero || !next.keys.any(old.containsKey)) {
      _reset();
      return;
    }
    _previous = old;
    _progress.duration = duration;
    _progress.forward(from: 0);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    ListChanges._(
      _indices,
      _previous,
      _progress,
      Directionality.of(context),
      widget.focusOwner,
    ),
  );
}

class ListChanges {
  const ListChanges._(
    this._indices,
    this._previous,
    this._progress,
    this._direction,
    this._focusOwner,
  );

  final Map<Object, int> _indices;
  final Map<Object, int>? _previous;
  final Animation<double> _progress;
  final TextDirection _direction;
  final Object? _focusOwner;

  int? indexOf(Key key) => key is ValueKey<Object> ? _indices[key.value] : null;

  Widget item(Widget child, {Offset Function(int index)? position}) {
    final key = child.key;
    if (key is! ValueKey<Object>) return child;
    final index = _indices[key.value];
    if (index == null) return child;
    final previous = _previous?[key.value];
    final changed =
        _previous != null && previous != index && !_progress.isCompleted;
    final inserted = changed && previous == null;
    var offset = Offset.zero;
    if (changed && previous != null) {
      if (position == null) {
        offset = Offset(0, (previous - index).sign * 12.0);
      } else {
        final delta = position(previous) - position(index);
        if (delta.dx.abs() <= 480 && delta.dy.abs() <= 480) {
          offset = _direction == TextDirection.rtl
              ? Offset(-delta.dx, delta.dy)
              : delta;
        }
      }
    }
    final progress = changed ? _progress : kAlwaysCompleteAnimation;
    return AnimatedBuilder(
      key: key,
      animation: progress,
      child: _focusOwner == null
          ? child
          : _ListSlot(owner: _focusOwner, id: key.value, child: child),
      builder: (context, content) {
        final t = Motion.enter.transform(progress.value);
        return Transform.translate(
          offset: offset * (1 - t),
          child: Opacity(opacity: inserted ? t : 1, child: content),
        );
      },
    );
  }
}

class _ListSlot extends StatelessWidget {
  const _ListSlot({required this.owner, required this.id, required this.child});

  final Object owner;
  final Object id;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

void restoreListFocus(
  BuildContext context,
  Object owner,
  Iterable<String> order,
  Set<String> removed, {
  List<FocusNode> fallback = const [],
  VoidCallback? onEmpty,
}) {
  if (!AppScope.of(context).television) return;
  final ids = order.toList();
  final start = ids.indexWhere(removed.contains);
  if (start < 0) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
    final focused = FocusManager.instance.primaryFocus;
    if (focused != null &&
        focused is! FocusScopeNode &&
        focused.context?.mounted == true &&
        focused.canRequestFocus) {
      return;
    }
    final targets = <Object, FocusNode>{};
    for (final node in FocusScope.of(context).traversalDescendants) {
      if (!node.canRequestFocus || node.skipTraversal) continue;
      final slot = node.context?.findAncestorWidgetOfExactType<_ListSlot>();
      if (slot != null && identical(slot.owner, owner)) {
        targets.putIfAbsent(slot.id, () => node);
      }
    }
    for (var i = start; i < ids.length; i++) {
      if (targets[ids[i]] case final target?) return revealFocus(target);
    }
    for (var i = start - 1; i >= 0; i--) {
      if (targets[ids[i]] case final target?) return revealFocus(target);
    }
    for (final node in fallback) {
      if (node.context?.mounted == true && node.canRequestFocus) {
        return revealFocus(node);
      }
    }
    onEmpty?.call();
  });
}
