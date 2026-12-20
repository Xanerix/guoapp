import 'package:flutter/material.dart';

abstract final class AppBreakpoints {
  static const expanded = 600.0;
  static const roomy = 840.0;
  static const wideSearch = 900.0;
}

abstract final class DesktopTokens {
  static const gap = 8.0;
  static const pageInset = 32.0;
  static const headerTop = 18.0;
  static const headerHeight = 48.0;
  static const searchMaxWidth = 560.0;
  static const controlHeight = 34.0;
  static const controlRadius = 9.0;
  static const iconSize = 16.0;
  static const iconTarget = 32.0;
  static const focusWidth = 2.0;

  static Color controlFill(ColorScheme colors) => colors.onSurface.withValues(
    alpha: colors.brightness == Brightness.dark ? .09 : .07,
  );

  static Color controlHover(ColorScheme colors) =>
      colors.onSurface.withValues(alpha: .03);

  static BorderSide focusSide(ColorScheme colors) =>
      BorderSide(color: colors.primary, width: focusWidth);
}

extension StatusColors on ColorScheme {
  Color get success => brightness == Brightness.dark
      ? const Color(0xFF63DBAE)
      : const Color(0xFF13845F);
}

abstract final class AppElevation {
  static const flat = 0.0;
  static const snackBar = 1.5;
  static const menu = 3.0;
  static const dialog = 6.0;
}

enum AppLayer { base, sticky, dropdown, modal, toast }
