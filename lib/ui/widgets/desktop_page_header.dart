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

  static const inset = 32.0;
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
    padding: const EdgeInsets.fromLTRB(inset, 18, inset, 0),
    child: SizedBox(
      height: 48,
      child: FadeSwitcher(
        child: LayoutBuilder(
          key: ValueKey(search != null),
          builder: (context, constraints) => Row(
            spacing: 8,
            children: [
              ?leading,
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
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

Color _desktopControlFill(ColorScheme colors) => colors.onSurface.withValues(
  alpha: colors.brightness == Brightness.dark ? .09 : .07,
);

class DesktopSearchField extends StatelessWidget {
  const DesktopSearchField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hint,
    this.autofocus = false,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const border = SmoothInputBorder(radius: 9, borderSide: BorderSide.none);
    final hasQuery = controller.text.isNotEmpty;
    return SizedBox(
      height: 34,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        autofocus: autofocus,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        textInputAction: TextInputAction.search,
        textAlignVertical: TextAlignVertical.center,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
          isDense: true,
          filled: true,
          fillColor: _desktopControlFill(colors),
          hoverColor: colors.onSurface.withValues(alpha: .04),
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(color: colors.primary.withValues(alpha: .7)),
          ),
          contentPadding: EdgeInsetsDirectional.only(end: hasQuery ? 0 : 10),
          prefixIconConstraints: const BoxConstraints.tightFor(
            width: 32,
            height: 34,
          ),
          prefixIcon: Padding(
            padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
            child: Icon(Icons.search, size: 16, color: colors.onSurfaceVariant),
          ),
          suffixIconConstraints: const BoxConstraints.tightFor(
            width: 32,
            height: 32,
          ),
          suffixIcon: hasQuery
              ? IconButton(
                  tooltip: tr('清除'),
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.cancel_rounded, size: 16),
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
    return TextButton(
      focusNode: focusNode,
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: foreground,
        iconColor: foreground,
        minimumSize: const Size.square(34),
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        shape: smoothShape(9),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        splashFactory: NoSplash.splashFactory,
        overlayColor: foreground,
      ),
      child: child,
    );
  }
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
    Widget segment(T id, String label) => Padding(
      key: ValueKey('$keyPrefix-$id'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Text(
        label,
        maxLines: 1,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: selected == id ? colors.onSurface : colors.onSurfaceVariant,
        ),
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: CupertinoSlidingSegmentedControl<T>(
        groupValue: selected,
        proportionalWidth: true,
        padding: const EdgeInsets.all(3),
        backgroundColor: _desktopControlFill(colors),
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
                      return segment(entry.key, entry.value);
                    },
                  )
                : segment(entry.key, entry.value),
        },
      ),
    );
  }
}
