import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/widgets.dart';

import '../background_playback.dart';
import '../core_bridge.dart';
import '../local_store.dart' show DesktopCardSize;
import '../webdav_sync.dart';
import 'theme/app_tokens.dart';

enum FormFactor { phone, pad, window, television }

const televisionInset = 58.0;

bool get desktopPlatform => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => true,
  _ => false,
};

enum _Breakpoint { formFactor, roomy, wideSearch, playerRoomy, desktopSideBar }

FormFactor _autoFormFactor(Size size) {
  if (desktopPlatform) {
    return size.width >= AppBreakpoints.expanded
        ? FormFactor.window
        : FormFactor.phone;
  }
  return size.shortestSide >= AppBreakpoints.expanded
      ? FormFactor.pad
      : FormFactor.phone;
}

class WindowBreakpoints extends StatelessWidget {
  const WindowBreakpoints({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return _WindowBreakpointsModel(
      formFactor: _autoFormFactor(size),
      roomy: size.width >= AppBreakpoints.roomy,
      wideSearch: size.width >= AppBreakpoints.wideSearch,
      playerRoomy: size.width - 32 >= AppBreakpoints.roomy,
      desktopSideBar: size.width >= AppBreakpoints.desktopSideBar,
      child: child,
    );
  }
}

class _WindowBreakpointsModel extends InheritedModel<_Breakpoint> {
  const _WindowBreakpointsModel({
    required this.formFactor,
    required this.roomy,
    required this.wideSearch,
    required this.playerRoomy,
    required this.desktopSideBar,
    required super.child,
  });

  final FormFactor formFactor;
  final bool roomy;
  final bool wideSearch;
  final bool playerRoomy;
  final bool desktopSideBar;

  static _WindowBreakpointsModel? maybeOf(
    BuildContext context,
    _Breakpoint aspect,
  ) => InheritedModel.inheritFrom<_WindowBreakpointsModel>(
    context,
    aspect: aspect,
  );

  @override
  bool updateShouldNotify(_WindowBreakpointsModel oldWidget) =>
      formFactor != oldWidget.formFactor ||
      roomy != oldWidget.roomy ||
      wideSearch != oldWidget.wideSearch ||
      playerRoomy != oldWidget.playerRoomy ||
      desktopSideBar != oldWidget.desktopSideBar;

  @override
  bool updateShouldNotifyDependent(
    _WindowBreakpointsModel oldWidget,
    Set<_Breakpoint> dependencies,
  ) {
    for (final aspect in dependencies) {
      final changed = switch (aspect) {
        _Breakpoint.formFactor => formFactor != oldWidget.formFactor,
        _Breakpoint.roomy => roomy != oldWidget.roomy,
        _Breakpoint.wideSearch => wideSearch != oldWidget.wideSearch,
        _Breakpoint.playerRoomy => playerRoomy != oldWidget.playerRoomy,
        _Breakpoint.desktopSideBar =>
          desktopSideBar != oldWidget.desktopSideBar,
      };
      if (changed) return true;
    }
    return false;
  }
}

class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.repository,
    this.webDavSync,
    this.backgroundPlayback,
    this.formFactor,
    this.desktopCardSize = DesktopCardSize.standard,
    this.systemColorAvailable = false,
    this.version = '',
    required super.child,
  });
  final AppRepository repository;
  final WebDavSyncController? webDavSync;
  final BackgroundPlaybackController? backgroundPlayback;
  final FormFactor? formFactor;
  final DesktopCardSize desktopCardSize;
  final bool systemColorAvailable;
  final String version;

  bool get television => formFactor == FormFactor.television;

  static AppScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!;

  static FormFactor formFactorOf(BuildContext context) {
    if (of(context).formFactor case final form?) return form;
    if (_WindowBreakpointsModel.maybeOf(context, _Breakpoint.formFactor)
        case final model?) {
      return model.formFactor;
    }
    return _autoFormFactor(MediaQuery.sizeOf(context));
  }

  static DragStartBehavior dragStartOf(BuildContext context) =>
      formFactorOf(context) == FormFactor.phone
      ? DragStartBehavior.down
      : DragStartBehavior.start;

  static bool roomyOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(context, _Breakpoint.roomy)?.roomy ??
      MediaQuery.sizeOf(context).width >= AppBreakpoints.roomy;

  static bool wideSearchOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(
        context,
        _Breakpoint.wideSearch,
      )?.wideSearch ??
      MediaQuery.sizeOf(context).width >= AppBreakpoints.wideSearch;

  static bool playerRoomyOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(
        context,
        _Breakpoint.playerRoomy,
      )?.playerRoomy ??
      MediaQuery.sizeOf(context).width - 32 >= AppBreakpoints.roomy;

  static bool desktopSideBarOf(BuildContext context) =>
      _WindowBreakpointsModel.maybeOf(
        context,
        _Breakpoint.desktopSideBar,
      )?.desktopSideBar ??
      MediaQuery.sizeOf(context).width >= AppBreakpoints.desktopSideBar;

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      repository != oldWidget.repository ||
      webDavSync != oldWidget.webDavSync ||
      backgroundPlayback != oldWidget.backgroundPlayback ||
      formFactor != oldWidget.formFactor ||
      desktopCardSize != oldWidget.desktopCardSize ||
      systemColorAvailable != oldWidget.systemColorAvailable ||
      version != oldWidget.version;
}
