import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_device.dart';
import 'app_update.dart';
import 'boss_key.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'local_files.dart';
import 'local_store.dart';
import 'mini_edge_snap.dart';
import 'picture_in_picture.dart';
import 'playback_session.dart';
import 'portable_data.dart';
import 'runtime_diagnostics.dart';
import 'ui/app.dart';
import 'ui/player/playback_handle.dart';
import 'ui/theme/app_theme.dart';
import 'webdav_sync.dart';
import 'window_frame.dart';
import 'window_on_top.dart';
import 'windows_data_migration.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  DiaryService.installErrorHandlers();
  PaintingBinding.instance.imageCache.maximumSizeBytes = 128 << 20;
  if (Platform.isMacOS || Platform.isLinux) {
    AppLifecycleListener(
      onExitRequested: () async {
        await Future.wait([
          WebDavSyncController.prepareForExit(),
          PlaybackSession.disposeForAppExit(),
        ]);
        await RuntimeDiagnostics.instance.close();
        return AppExitResponse.exit;
      },
    );
  }
  final Future<void>? edgeToEdge = Platform.isAndroid
      ? SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
      : null;
  if (Platform.isAndroid) {
    SystemChrome.setSystemUIOverlayStyle(AppTheme.systemBars(Brightness.dark));
  }
  if (Platform.isWindows) {
    enablePortableData();
    if (portableDataPath == null) await migrateWindowsData();
    await windowManager.ensureInitialized();
    try {
      await setDesktopMinimumSize(desktopMinimumSize);
    } catch (_) {}
    await rememberWindowFrame(rememberMaximized: true);
  }
  if (Platform.isMacOS || Platform.isLinux) {
    await windowManager.ensureInitialized();
    try {
      await windowManager.waitUntilReadyToShow(
        const WindowOptions(
          size: Size(1280, 800),
          minimumSize: desktopMinimumSize,
          center: true,
        ),
        () async {
          if (Platform.isMacOS) await rememberWindowFrame();
          await windowManager.show();
        },
      );
    } catch (_) {}
    if (Platform.isLinux) {
      await _installLinuxExitGuard();
    }
  }
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    await restoreWindowOnTop();
    if (Platform.isWindows || Platform.isMacOS) await restoreBossKey();
    if (Platform.isWindows) {
      await AppDevice.refreshWindowsAnimations();
      await restoreMiniEdgeSnap();
    }
  }
  if (!Platform.isAndroid) {
    ensureMediaKitInitialized();
  }
  final deviceFuture = AppDevice.detect();
  if (edgeToEdge != null) await edgeToEdge;
  final device = await deviceFuture;
  final rendering = Platform.isAndroid
      ? ', 渲染: ${device.usesCompatibleRendering ? 'skia' : 'impeller'}'
      : '';
  DiaryService.add(
    '[App] 应用启动，版本: ${formatDisplayVersion(device.version)}, '
    '平台: ${Platform.operatingSystem}$rendering',
    event: 'app.start',
  );
  runApp(AppBootstrap(device: device));
}

Future<void> _installLinuxExitGuard() async {
  try {
    await windowManager.setPreventClose(true);
    windowManager.addListener(_LinuxExitGuard());
  } catch (_) {}
}

class _LinuxExitGuard with WindowListener {
  bool _closing = false;

  @override
  Future<void> onWindowClose() async {
    if (_closing) return;
    _closing = true;
    try {
      await Future.wait([
        WebDavSyncController.prepareForExit(),
        PlaybackSession.disposeForAppExit(),
      ]);
    } finally {
      await RuntimeDiagnostics.instance.close();
      windowManager.removeListener(this);
      await windowManager.destroy();
    }
  }
}

class AppBootstrap extends StatefulWidget {
  const AppBootstrap({super.key, this.device = const AppDevice()});
  final AppDevice device;
  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap>
    with WidgetsBindingObserver {
  final repository = NativeRepository();
  LocalStore? store;
  Object? error;
  late AppDevice device = widget.device;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    store?.removeListener(_privacyChanged);
    store?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    RuntimeDiagnostics.instance.lifecycle(state);
    DiaryService.add('[App] 生命周期：${state.name}');
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(DiaryService.flush());
    }
    if (state == AppLifecycleState.resumed) {
      if (Platform.isWindows) unawaited(AppDevice.refreshWindowsAnimations());
      if (Platform.isAndroid) {
        unawaited(_refreshDevice());
      }
      if (Platform.isAndroid || Platform.isIOS) {
        unawaited(repository.resetNetwork().catchError((Object _) {}));
      }
    }
    if (!Platform.isIOS) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(
        NativeRepository(
          background: true,
        ).controlDownloads('pauseAll').catchError((Object _) {}),
      );
    }
  }

  Future<void> _refreshDevice() async {
    final detected = await AppDevice.detect(fallback: device);
    if (!mounted ||
        (device.television == detected.television &&
            device.version == detected.version)) {
      return;
    }
    setState(() => device = detected);
  }

  (int, bool, String, bool)? _privacy;

  void _privacyChanged() {
    final local = store!;
    final state = (
      local.profileEpoch,
      local.locked,
      local.incognitoBrowse,
      !local.locked && local.profile.admin,
    );
    if (state == _privacy) return;
    final initial = _privacy == null;
    _privacy = state;
    DiaryService.privacyChanged(discard: !initial);
    final allowed = !state.$2 && state.$3 == 'off';
    RuntimeDiagnostics.instance.setPrivacy(allowed: allowed, admin: state.$4);
    if (allowed && !initial) {
      DiaryService.add(
        '[App] version=${formatDisplayVersion(device.version)} platform=${Platform.operatingSystem}',
        event: 'app.resume',
      );
    }
  }

  void _attachDiagnostics(SharedPreferences prefs, LocalStore local) {
    final diagnostics = RuntimeDiagnostics.instance;
    diagnostics.initialize(
      prefs,
      device,
      playback: () {
        final preferences = local.playbackPreferences;
        return {
          'preferredPlayer': Platform.isAndroid
              ? preferences.androidEngine.name
              : 'mpv',
          'decoderMode': preferences.televisionDecoder.name,
          if (Platform.isAndroid)
            'renderMode': device.usesCompatibleRendering
                ? 'compatible'
                : 'default',
        };
      },
    );
    repository.attachDiagnostics(clearRun: diagnostics.clear);
    local.addListener(_privacyChanged);
    _privacyChanged();
  }

  Future<void> _initialize() async {
    setState(() => error = null);
    try {
      final (preferences, support, cache, external) = await (
        SharedPreferences.getInstance(),
        getApplicationSupportDirectory(),
        getApplicationCacheDirectory(),
        Platform.isAndroid
            ? getExternalStorageDirectory()
            : Future<Directory?>.value(null),
      ).wait;
      final (_, local) = await (
        repository.initialize(
          supportDirectory: support,
          cacheDirectory: cache,
          externalDirectory: external,
        ),
        LocalStore.open(
          preferences,
          LocalFiles(Directory(path.join(support.path, 'store'))),
        ),
      ).wait;
      local.sourcesChanged();
      if (!mounted) return;
      setState(() {
        store = local;
        repository.access = local;
      });
      _attachDiagnostics(preferences, local);
    } catch (failure, stack) {
      DiaryService.report('app.bootstrap', failure, stack);
      if (mounted) setState(() => error = failure);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = DuanjuApp(
      repository: repository,
      store: store,
      bootstrapError: error?.toString(),
      onRetry: _initialize,
      television: device.television,
      version: device.version,
    );
    if (!Platform.isWindows) return app;
    return ValueListenableBuilder<bool>(
      valueListenable: AppDevice.windowsDisableAnimations,
      child: app,
      builder: (context, disabled, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            disableAnimations: media.disableAnimations || disabled,
          ),
          child: child!,
        );
      },
    );
  }
}
