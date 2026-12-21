import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/app_theme.dart';
import 'motion/motion_widgets.dart';

class DesktopPageHeader extends StatelessWidget {
  const DesktopPageHeader({
    super.key,
    required this.title,
    required this.actions,
    this.leading,
    this.search,
  });

  final String title;
  final List<Widget> actions;
  final Widget? leading;
  final Widget? search;

  static const inset = DesktopTokens.pageInset;
  static double contentGap({required bool hasFilters}) => hasFilters ? 16 : 9;

  static EdgeInsets sectionPadding({
    required bool first,
    required bool hasFilters,
  }) => EdgeInsets.fromLTRB(
    inset,
    first ? contentGap(hasFilters: hasFilters) - 3 : 12,
    inset,
    13,
  );

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      inset,
      DesktopTokens.headerTop,
      inset,
      0,
    ),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: DesktopTokens.headerHeight),
      child: FadeSwitcher(
        child: LayoutBuilder(
          key: ValueKey(search != null),
          builder: (context, constraints) => Row(
            spacing: DesktopTokens.gap,
            children: [
              ?leading,
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                ),
              ),
              if (search != null)
                SizedBox(
                  width: (constraints.maxWidth - 412).clamp(140.0, 280.0),
                  child: search,
                ),
              ...actions,
            ],
          ),
        ),
      ),
    ),
  );
}

class DesktopSearchField extends StatelessWidget {
  const DesktopSearchField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hint,
    this.hintWidget,
    this.autofocus = false,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final Widget? hintWidget;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final focusSide = DesktopTokens.focusSide(colors);
    final border = SmoothInputBorder(
      radius: DesktopTokens.controlRadius,
      borderSide: focusSide.copyWith(color: Colors.transparent),
    );
    final hasQuery = controller.text.isNotEmpty;
    final hintStyle = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: DesktopTokens.controlHeight),
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        onChanged: onChanged,
        onEditingComplete: onSubmitted == null
            ? null
            : () {
                final value = controller.value;
                if (value.composing.isCollapsed) onSubmitted!(value.text);
              },
        textInputAction: TextInputAction.search,
        textAlignVertical: TextAlignVertical.center,
        style: Theme.of(context).textTheme.bodyMedium,
        decoration: InputDecoration(
          hintText: hintWidget == null ? hint : null,
          hint: hintWidget == null
              ? null
              : IgnorePointer(
                  child: DefaultTextStyle.merge(
                    style: hintStyle,
                    child: hintWidget!,
                  ),
                ),
          hintStyle: hintStyle,
          isDense: true,
          filled: true,
          fillColor: DesktopTokens.controlFill(colors),
          hoverColor: DesktopTokens.controlHover(colors),
          enabledBorder: border,
          focusedBorder: border.copyWith(borderSide: focusSide),
          contentPadding: EdgeInsetsDirectional.only(
            top: 4,
            bottom: 4,
            end: hasQuery ? 0 : 10,
          ),
          prefixIconConstraints: const BoxConstraints.tightFor(
            width: DesktopTokens.iconTarget,
            height: DesktopTokens.controlHeight,
          ),
          prefixIcon: Padding(
            padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
            child: Icon(
              Icons.search,
              size: DesktopTokens.iconSize,
              color: colors.onSurfaceVariant,
            ),
          ),
          suffixIconConstraints: const BoxConstraints.tightFor(
            width: DesktopTokens.iconTarget,
            height: DesktopTokens.iconTarget,
          ),
          suffixIcon: hasQuery
              ? IconButton(
                  tooltip: tr('清除'),
                  style: ButtonStyle(
                    side: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.focused)
                          ? focusSide
                          : BorderSide.none,
                    ),
                  ),
                  padding: EdgeInsets.zero,
                  icon: const Icon(
                    Icons.cancel_rounded,
                    size: DesktopTokens.iconSize,
                  ),
                  color: colors.onSurfaceVariant,
                  onPressed: () {
                    controller.clear();
                    onChanged?.call('');
                    focusNode.requestFocus();
                  },
                )
              : null,
        ),
      ),
    );
  }
}

class DesktopToolbarButton extends StatelessWidget {
  const DesktopToolbarButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.focusNode,
    this.color,
    this.horizontalPadding = 10,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final FocusNode? focusNode;
  final Color? color;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final foreground = color ?? Theme.of(context).colorScheme.onSurface;
    return DesktopFocusBorder(
      child: TextButton(
        focusNode: focusNode,
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: foreground,
          iconColor: foreground,
          minimumSize: const Size.square(DesktopTokens.controlHeight),
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          shape: smoothShape(DesktopTokens.controlRadius),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          splashFactory: NoSplash.splashFactory,
          overlayColor: foreground,
        ),
        child: child,
      ),
    );
  }
}

class DesktopFocusBorder extends StatefulWidget {
  const DesktopFocusBorder({
    super.key,
    required this.child,
    this.radius = DesktopTokens.controlRadius,
  });
  final Widget child;
  final double radius;

  @override
  State<DesktopFocusBorder> createState() => _DesktopFocusBorderState();
}

class _DesktopFocusBorderState extends State<DesktopFocusBorder> {
  final _focus = FocusNode(skipTraversal: true);
  bool _visible = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    focusNode: _focus,
    includeFocusSemantics: false,
    onShowFocusHighlight: (visible) => setState(() => _visible = visible),
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: smoothShape(
          widget.radius,
          side: _visible
              ? DesktopTokens.focusSide(Theme.of(context).colorScheme)
              : BorderSide.none,
        ),
      ),
      child: widget.child,
    ),
  );
}

class DesktopSegmentedControl extends StatelessWidget {
  const DesktopSegmentedControl({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    required this.keyPrefix,
    this.inset = DesktopPageHeader.inset,
    this.top = 9,
  });

  final Map<String, String> options;
  final String selected;
  final ValueChanged<String> onSelected;
  final String keyPrefix;
  final double inset;
  final double top;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: EdgeInsets.fromLTRB(inset, top, inset, 0),
    child: segments<String>(
      context,
      options: options,
      selected: selected,
      onSelected: onSelected,
      keyPrefix: keyPrefix,
    ),
  );

  static Widget segments<T extends Object>(
    BuildContext context, {
    required Map<T, String> options,
    required T selected,
    required ValueChanged<T> onSelected,
    required String keyPrefix,
    ValueChanged<BuildContext>? onSelectedBuilt,
  }) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final labelStyle = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500);
    Widget segment(T id, String label, Key fontKey) => Padding(
      key: ValueKey('$keyPrefix-$id'),
      padding: const EdgeInsets.symmetric(horizontal: DesktopTokens.gap),
      child: Text(
        label,
        key: fontKey,
        maxLines: 1,
        softWrap: false,
        textAlign: TextAlign.center,
        style: labelStyle?.copyWith(
          color: selected == id ? colors.onSurface : colors.onSurfaceVariant,
        ),
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: DesktopFocusBorder(
        child: _SegmentLabels(
          builder: (fontKey) => CupertinoSlidingSegmentedControl<T>(
            groupValue: selected,
            proportionalWidth: true,
            padding: const EdgeInsets.all(3),
            backgroundColor: DesktopTokens.controlFill(colors),
            thumbColor: dark ? colors.outlineVariant : colors.surfaceContainer,
            onValueChanged: (id) {
              if (id != null) onSelected(id);
            },
            children: {
              for (final entry in options.entries)
                entry.key: entry.key == selected && onSelectedBuilt != null
                    ? Builder(
                        builder: (context) {
                          onSelectedBuilt(context);
                          return segment(entry.key, entry.value, fontKey);
                        },
                      )
                    : segment(entry.key, entry.value, fontKey),
            },
          ),
        ),
      ),
    );
  }
}

class _SegmentLabels extends StatefulWidget {
  const _SegmentLabels({required this.builder});
  final Widget Function(Key fontKey) builder;

  @override
  State<_SegmentLabels> createState() => _SegmentLabelsState();
}

class _SegmentLabelsState extends State<_SegmentLabels> {
  Key _fontKey = UniqueKey();

  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  void _fontsChanged() => setState(() => _fontKey = UniqueKey());

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_fontKey);
}
