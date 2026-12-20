import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';

import '../app_scope.dart';

abstract final class Motion {
  static const short = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 250);
  static const long = Duration(milliseconds: 300);

  static const enter = Easing.emphasizedDecelerate;
  static const exit = Easing.emphasizedAccelerate;
  static const standard = Curves.easeInOutCubic;

  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration of(BuildContext context, Duration duration) {
    if (reduced(context)) return Duration.zero;
    final scope = context.getInheritedWidgetOfExactType<AppScope>();
    if (scope?.television ?? false) {
      return duration > short ? short : duration;
    }
    return duration;
  }
}

const pageTransitions = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: _InstantAndroidTransitions(),
    TargetPlatform.iOS: _InstantCupertinoTransitions(),
    TargetPlatform.macOS: _InstantCupertinoTransitions(),
    TargetPlatform.windows: _InstantTransitions(),
    TargetPlatform.linux: _InstantTransitions(),
    TargetPlatform.fuchsia: _InstantTransitions(),
  },
);

class _InstantAndroidTransitions extends PredictiveBackPageTransitionsBuilder {
  const _InstantAndroidTransitions();

  @override
  Duration get transitionDuration => Duration.zero;
}

class _InstantCupertinoTransitions extends CupertinoPageTransitionsBuilder {
  const _InstantCupertinoTransitions();

  @override
  Duration get transitionDuration => Duration.zero;
}

class _InstantTransitions extends PageTransitionsBuilder {
  const _InstantTransitions();

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
