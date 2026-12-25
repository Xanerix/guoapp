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

bool _usesMobileTransitions(BuildContext context) =>
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone || FormFactor.pad => true,
      FormFactor.window || FormFactor.television => false,
    };

class SecondaryPageRoute<T> extends MaterialPageRoute<T> {
  SecondaryPageRoute({required super.builder});

  bool skipExit = false;

  Duration _duration(Duration duration) {
    final context = navigator!.context;
    return _usesMobileTransitions(context)
        ? Motion.of(context, duration)
        : Duration.zero;
  }

  @override
  Duration get transitionDuration => _duration(Motion.long);

  @override
  Duration get reverseTransitionDuration =>
      skipExit ? Duration.zero : _duration(Motion.medium);
}

const pageTransitions = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: _InstantAndroidTransitions(),
    TargetPlatform.iOS: _InstantCupertinoTransitions(),
    TargetPlatform.macOS: _InstantCupertinoTransitions(),
    TargetPlatform.windows: _AdaptiveTransitions(),
    TargetPlatform.linux: _AdaptiveTransitions(),
    TargetPlatform.fuchsia: _AdaptiveTransitions(),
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

class _AdaptiveTransitions extends PageTransitionsBuilder {
  const _AdaptiveTransitions();

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (!_usesMobileTransitions(context)) return child;
    return const FadeForwardsPageTransitionsBuilder().buildTransitions<T>(
      route,
      context,
      animation,
      secondaryAnimation,
      child,
    );
  }
}
