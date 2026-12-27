import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'models.dart';

class ResourceSettings {
  const ResourceSettings({
    this.proxyMode = 'auto',
    this.proxyUrl = '',
    this.catalogConcurrency = 3,
    this.downloadConcurrency = 2,
    this.downloadBySource = false,
    this.filterHlsAds = true,
    this.warning = '',
    this.systemProxyStatus = '',
    this.sourceProxies = const {},
  });
  final String proxyMode, proxyUrl, warning, systemProxyStatus;
  final int catalogConcurrency, downloadConcurrency;
  final bool downloadBySource, filterHlsAds;
  final Map<String, SourceProxy> sourceProxies;

  factory ResourceSettings.fromJson(Map<String, dynamic> data) =>
      ResourceSettings(
        proxyMode: data['proxyMode'] as String? ?? 'auto',
        proxyUrl: data['proxyUrl'] as String? ?? '',
        catalogConcurrency: intValue(data['catalogConcurrency']),
        downloadConcurrency: intValue(data['downloadConcurrency']),
        downloadBySource: data['downloadBySource'] == true,
        filterHlsAds: data['filterHlsAds'] != false,
        warning: data['warning'] as String? ?? '',
        systemProxyStatus: data['systemProxyStatus'] as String? ?? '',
        sourceProxies: {
          for (final MapEntry(:key, :value)
              in (data['sourceProxies'] as Map? ?? const {}).entries)
            if (key is String && value is Map)
              key: SourceProxy(
                value['mode'] as String? ?? 'auto',
                value['url'] as String? ?? '',
              ),
        },
      );

  ResourceSettings copyWith({
    String? proxyMode,
    String? proxyUrl,
    int? catalogConcurrency,
    int? downloadConcurrency,
    bool? downloadBySource,
    bool? filterHlsAds,
    Map<String, SourceProxy>? sourceProxies,
  }) => ResourceSettings(
    proxyMode: proxyMode ?? this.proxyMode,
    proxyUrl: proxyUrl ?? this.proxyUrl,
    catalogConcurrency: catalogConcurrency ?? this.catalogConcurrency,
    downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
    downloadBySource: downloadBySource ?? this.downloadBySource,
    filterHlsAds: filterHlsAds ?? this.filterHlsAds,
    warning: warning,
    systemProxyStatus: systemProxyStatus,
    sourceProxies: sourceProxies ?? this.sourceProxies,
  );

  ResourceSettings withSourceProxy(String group, SourceProxy? proxy) =>
      copyWith(
        sourceProxies: {
          for (final entry in sourceProxies.entries)
            if (entry.key != group) entry.key: entry.value,
          group: ?proxy,
        },
      );

  Map<String, dynamic> toJson() => {
    'proxyMode': proxyMode,
    'proxyUrl': proxyUrl,
    'catalogConcurrency': catalogConcurrency,
    'downloadConcurrency': downloadConcurrency,
    'downloadBySource': downloadBySource,
    'filterHlsAds': filterHlsAds,
    'sourceProxies': {
      for (final MapEntry(:key, :value) in sourceProxies.entries)
        key: {'mode': value.mode, if (value.mode == 'manual') 'url': value.url},
    },
  };
}

class SourceProxy {
  const SourceProxy(this.mode, [this.url = '']);
  final String mode, url;
}

class SystemProxyMonitor with WidgetsBindingObserver {
  SystemProxyMonitor._(
    this.update, {
    this.interval = _defaultInterval,
    Future<Map<String, dynamic>?> Function()? readProxy,
  }) : _readProxy = readProxy ?? _defaultReadProxy;

  static const _defaultInterval = Duration(seconds: 60);
  final Future<void> Function(Map<String, dynamic>) update;
  final Duration interval;
  final Future<Map<String, dynamic>?> Function() _readProxy;
  static SystemProxyMonitor? _current;
  Timer? _timer;
  static const _changes = MethodChannel('duanju/system_proxy');
  static const _initialWait = Duration(seconds: 1);
  late final Future<void> _initialRefresh;
  bool _reading = false;
  bool _pending = false;

  static Future<Map<String, dynamic>?> _defaultReadProxy() =>
      const MethodChannel(
        'duanju/device',
      ).invokeMapMethod<String, dynamic>('systemProxy');

  static Future<void> start(
    Future<void> Function(Map<String, dynamic>) update,
  ) async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) return;
    final monitor = _start(update);
    if (Platform.isAndroid) {
      _changes.setMethodCallHandler((call) async {
        if (call.method == 'changed') await monitor.refresh();
      });
      await monitor._initialRefresh.timeout(_initialWait, onTimeout: () {});
    }
  }

  @visibleForTesting
  static SystemProxyMonitor startForTesting(
    Future<void> Function(Map<String, dynamic>) update, {
    Duration interval = _defaultInterval,
    Future<Map<String, dynamic>?> Function()? readProxy,
  }) => _start(update, interval: interval, readProxy: readProxy);

  static SystemProxyMonitor _start(
    Future<void> Function(Map<String, dynamic>) update, {
    Duration interval = _defaultInterval,
    Future<Map<String, dynamic>?> Function()? readProxy,
  }) {
    stop();
    final monitor = SystemProxyMonitor._(
      update,
      interval: interval,
      readProxy: readProxy,
    );
    _current = monitor;
    WidgetsBinding.instance.addObserver(monitor);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) {
      monitor._startTimer();
    }
    monitor._initialRefresh = monitor.refresh();
    return monitor;
  }

  static void stop() {
    final current = _current;
    if (current == null) return;
    _current = null;
    if (Platform.isAndroid) _changes.setMethodCallHandler(null);
    current._stopTimer();
    WidgetsBinding.instance.removeObserver(current);
  }

  @visibleForTesting
  bool get polling => _timer?.isActive ?? false;

  void _startTimer() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(refresh()));
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> refresh() async {
    if (_current != this) return;
    if (_reading) {
      _pending = true;
      return;
    }
    _reading = true;
    try {
      do {
        _pending = false;
        try {
          final result = await _readProxy().timeout(const Duration(seconds: 3));
          if (_current != this) return;
          if (!_pending && result != null) await update(result);
        } catch (_) {}
      } while (_pending && _current == this);
    } finally {
      _reading = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _startTimer();
        unawaited(refresh());
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _stopTimer();
    }
  }
}
