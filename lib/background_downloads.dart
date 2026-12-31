import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'diary_service.dart';
import 'app_build.dart';

@pragma('vm:entry-point')
void downloadServiceEntry() {
  DiaryService.installErrorHandlers();
  FlutterForegroundTask.setTaskHandler(DownloadTaskHandler());
}

const _languageDataKey = 'language';

List<NotificationButton> get _downloadButtons => [
  NotificationButton(id: 'pause', text: tr('暂停下载')),
];

class BackgroundDownloads {
  static Future<void> syncLanguage(String setting) async {
    if (!Platform.isAndroid) return;
    try {
      await FlutterForegroundTask.saveData(
        key: _languageDataKey,
        value: setting,
      );
      if (await FlutterForegroundTask.isRunningService) {
        FlutterForegroundTask.sendDataToTask({_languageDataKey: setting});
      }
    } catch (_) {}
  }

  static Future<void> prepare() async {
    if (!Platform.isAndroid) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'zhenguojian_downloads',
        channelName: tr('{0}下载', [appName]),
        channelDescription: tr('后台下载和媒体处理进度'),
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(2000),
        allowWakeLock: true,
        allowWifiLock: true,
        allowAutoRestart: false,
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        stopWithTask: false,
      ),
    );
  }

  static Future<void> ensureStarted() async {
    if (!Platform.isAndroid) return;
    await prepare();
    await syncLanguage(appLocale.languageCode);
    if (await FlutterForegroundTask.isRunningService) return;
    await FlutterForegroundTask.requestNotificationPermission();
    final result = await FlutterForegroundTask.startService(
      serviceId: 2406,
      serviceTypes: [ForegroundServiceTypes.dataSync],
      notificationTitle: appName,
      notificationText: tr('正在准备后台任务'),
      notificationButtons: _downloadButtons,
      callback: downloadServiceEntry,
    );
    if (result is ServiceRequestFailure) {
      DiaryService.add('[Download] 后台下载服务启动失败：${result.error.runtimeType}');
      throw AppFailure(tr('后台下载服务启动失败，请确认已允许通知、系统没有限制本应用后台运行，或保持应用在前台后重试。'));
    }
  }
}

class DownloadTaskHandler extends TaskHandler {
  final repository = NativeRepository(background: true);
  bool _polling = false;
  int _idle = 0;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    final language = await FlutterForegroundTask.getData<String>(
      key: _languageDataKey,
    );
    applyLanguage(language ?? 'zh');
    await repository.initialize();
    repository.attachDiagnostics(clearRun: () async {});
    DiaryService.add(
      '[Download] Background service started',
      event: 'download.start',
    );
    await _update();
  }

  @override
  void onReceiveData(Object data) {
    if (data case {_languageDataKey: final String language}) {
      if (applyLanguage(language)) unawaited(_update());
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    unawaited(_update());
  }

  Future<void> _update() async {
    if (_polling) return;
    _polling = true;
    try {
      final jobs = await repository.downloads();
      final active = jobs.where((job) => job.active).toList();
      final work = await repository.workLease('', '');
      if (active.isEmpty && work == 0) {
        _idle++;
        if (_idle >= 5) {
          await FlutterForegroundTask.stopService();
          return;
        }
      } else {
        _idle = 0;
      }
      final bytes = active.fold<int>(0, (total, job) => total + job.bytes);
      final converting = jobs.where((job) => job.converting).length;
      await FlutterForegroundTask.updateService(
        notificationTitle: appName,
        notificationButtons: _downloadButtons,
        notificationText: active.isNotEmpty
            ? tr('{0} 集下载中 · {1} MB', [
                active.length,
                (bytes / 1048576).toStringAsFixed(1),
              ])
            : work > 0 && converting > 0
            ? tr('待处理和处理中共 {0} 集', [converting])
            : work > 0
            ? tr('正在合并或迁移本地视频')
            : tr('下载已完成或暂停'),
      );
    } catch (error) {
      DiaryService.add('[Download] Poll failed: ${error.runtimeType}');
      await FlutterForegroundTask.updateService(
        notificationTitle: appName,
        notificationButtons: _downloadButtons,
        notificationText: tr('正在等待下载任务'),
      );
    } finally {
      _polling = false;
    }
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'pause') unawaited(repository.controlDownloads('pauseAll'));
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp();
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    await DiaryService.prepareForExit();
    if (isTimeout) {
      await repository.controlDownloads('pauseAll');
      await FFmpegKit.cancel();
    }
  }
}
