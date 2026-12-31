import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import '../settings/settings_rows.dart';
import 'focus_ring.dart';

class TelevisionGroupPage extends StatefulWidget {
  const TelevisionGroupPage({
    super.key,
    required this.title,
    required this.labels,
    required this.index,
    required this.onSelected,
    required this.child,
    this.actions,
    this.belowHeader,
    this.detailTitle,
    this.editing = false,
    this.preferContent = false,
  });

  final String title;
  final List<String> labels;
  final int index;
  final ValueChanged<int> onSelected;
  final Widget child;
  final Widget? actions;
  final Widget? belowHeader;
  final String? detailTitle;
  final bool editing;
  final bool preferContent;

  @override
  State<TelevisionGroupPage> createState() => _TelevisionGroupPageState();
}

class _TelevisionGroupPageState extends State<TelevisionGroupPage> {
  final _groupsScope = FocusScopeNode(
    debugLabel: 'tv-groups',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  final _detailScope = FocusScopeNode(
    debugLabel: 'tv-detail',
    traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );
  late final _groupFocus = [for (final _ in widget.labels) FocusNode()];
  final _content = FocusNode(canRequestFocus: false, skipTraversal: true);
  var _detailFocused = false;

  @override
  void didUpdateWidget(TelevisionGroupPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editing != widget.editing && _detailFocused) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_detailScope.hasFocus || _content.hasFocus) return;
        revealFocus(
          _content.traversalDescendants.firstOrNull ??
              _groupFocus[widget.index],
        );
      });
    }
  }

  @override
  void dispose() {
    _content.dispose();
    _groupsScope.dispose();
    _detailScope.dispose();
    for (final node in _groupFocus) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode? _detailTarget() {
    final last = _detailScope.focusedChild;
    if (last != null && last.canRequestFocus) return last;
    if (widget.preferContent) {
      final target = _content.traversalDescendants.firstOrNull;
      if (target != null) return target;
    }
    final first = FocusTraversalGroup.of(
      context,
    ).findFirstFocus(_detailScope, ignoreCurrentFocus: true);
    return first == _detailScope ? null : first;
  }

  KeyEventResult _onGroupsKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final target = _detailTarget();
    if (target == null) return KeyEventResult.ignored;
    revealFocus(target);
    return KeyEventResult.handled;
  }

  KeyEventResult _onDetailKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null && focus.focusInDirection(TraversalDirection.left)) {
      return KeyEventResult.handled;
    }
    revealFocus(_groupFocus[widget.index]);
    return KeyEventResult.handled;
  }

  Widget _groupList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(televisionInset + 8, 27, 12, 0),
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              widget.title,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
      Expanded(
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(televisionInset, 4, 16, 27),
            children: [
              for (final (index, label) in widget.labels.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SettingsGroupItem(
                    label: label,
                    selected: index == widget.index,
                    focusNode: _groupFocus[index],
                    autofocus: index == widget.index,
                    onTap: () => widget.onSelected(index),
                    onFocus: () => widget.onSelected(index),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _detail() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 27, televisionInset, 0),
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    widget.detailTitle ?? widget.labels[widget.index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              ?widget.actions,
            ],
          ),
        ),
      ),
      ?widget.belowHeader,
      Expanded(
        child: Focus(
          focusNode: _content,
          child: KeyedSubtree(key: ValueKey(widget.index), child: widget.child),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_detailFocused,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !widget.editing) revealFocus(_groupFocus[widget.index]);
    },
    child: Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 280,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) => _onGroupsKey(event),
                child: FocusScope(node: _groupsScope, child: _groupList()),
              ),
            ),
            Expanded(
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) =>
                    setState(() => _detailFocused = focused),
                onKeyEvent: (_, event) => _onDetailKey(event),
                child: FocusScope(node: _detailScope, child: _detail()),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
