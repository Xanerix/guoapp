import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'android_exo_player.dart';
import 'app_language.dart';
import 'core_bridge.dart';
import 'danmaku_controller.dart';
import 'danmaku_style.dart';
import 'diary_service.dart';
import 'runtime_diagnostics.dart';
import 'drama_skip_range.dart';
import 'follow_state.dart';
import 'ios_mpv_queue_player.dart';
import 'local_store.dart';
import 'media_controls.dart';
import 'models.dart';
import 'playback_loader.dart';
import 'playback_preferences.dart';
import 'playback_preloader.dart';
import 'playback_recovery.dart';
import 'resource_settings.dart';

final _mpvHardwareLog = RegExp(
  r'hwdec|videotoolbox|hardware decod|software decoding|CVOpenGLESTexture',
  caseSensitive: false,
);

Size? videoDisplaySize(VideoParams parameters) {
  final width = (parameters.dw ?? 0) > 0 ? parameters.dw! : parameters.w ?? 0;
  final height = (parameters.dh ?? 0) > 0 ? parameters.dh! : parameters.h ?? 0;
  if (width <= 0 || height <= 0) return null;
  final rotation = (parameters.rotate ?? 0) % 180;
  return rotation == 90
      ? Size(height.toDouble(), width.toDouble())
      : Size(width.toDouble(), height.toDouble());
}

bool _hasVideoTrack(Tracks tracks) => tracks.video.any(
  (track) =>
      track.id != 'auto' &&
      track.id != 'no' &&
      track.albumart != true &&
      track.image != true,
);

bool audioOnly(Tracks tracks) {
  bool real(String id) => id != 'auto' && id != 'no';
  return tracks.audio.any((track) => real(track.id)) && !_hasVideoTrack(tracks);
}

final _diagnosticAddress = RegExp(r'[a-z]+://\S+', caseSensitive: false);

String _diagnosticPlaybackTarget(String? address) {
  if (address == null || address.isEmpty) return 'unknown';
  final uri = Uri.tryParse(address);
  if (uri == null) return 'unknown';
  if (uri.scheme == 'file') return 'local_file';
  if (!const {'http', 'https', 'tcp', 'tls'}.contains(uri.scheme)) {
    return 'unknown';
  }
  final host = uri.host;
  if (host.isEmpty) return 'unknown';
  if (host.toLowerCase() == 'localhost' ||
      InternetAddress.tryParse(host)?.isLoopback == true) {
    return 'loopback port=${uri.port}';
  }
  return 'remote';
}

class PlaybackSession extends ChangeNotifier {
  PlaybackSession({
    required this.repository,
    required this.store,
    required this.detail,
    required this._player,
    this._standby,
    this._hasVideoTexture,
    this._androidVideoOutput,
    this._mpvSurface,
    this._nativeFallback,
    required int index,
    double position = 0,
    bool autoplay = true,
    Stopwatch? preloadClock,
  }) : _preloadClock = preloadClock ?? Stopwatch(),
       _engaged = autoplay,
       _index = index,
       _epoch = store.profileEpoch {
    final preferences = store.playbackPreferences;
    _initialDecoder = preferences.televisionDecoder;
    _speed = preferences.speed;
    _quality = preferences.quality;
    _danmakuEnabled = preferences.danmaku;
    _videoFit = preferences.videoFit;
    _skipRange = store.dramaSkip(detail.drama.id);
    _unmutedVolume = store.playerVolume.clamp(1.0, 100.0);
    unawaited(_player.setVolume(_unmutedVolume));
    if (repository is PlaybackScopeRepository &&
        detail.drama.source == 'hongguo') {
      final random = Random.secure();
      _playbackScope = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
    }
    _loader = PlaybackLoader(repository, playbackScope: _playbackScope);
    _preloader = PlaybackPreloader(
      repository,
      playbackScope: _playbackScope,
      isIncognito: store.isIncognito,
    )..addListener(_prime);
    danmaku = DanmakuController(repository)
      ..setEnabled(_danmakuEnabled)
      ..setMergeWindow(preferences.danmakuMerge)
      ..setBlockedWords(preferences.danmakuWords)
      ..setBlockEnabled(preferences.danmakuBlockEnabled);
    store.addListener(_accessChanged);
    store.addListener(_syncDanmakuOptions);
    store.addListener(_syncMedia);
    if (Platform.isIOS && !kReleaseMode) {
      for (final target in [_player, ?_standby]) {
        _mpvLogSubscriptions.add(
          target.stream.log.listen((log) => _logMpvHardware(target, log)),
        );
      }
    }
    _bind();
    _saveTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(saveProgress(quiet: true));
      if (_shouldMonitorHealth &&
          (player.state.playing || player.state.buffering)) {
        _diary('[Play] 播放状态 $_playbackSummary', event: 'play.progress');
        if (_usable &&
            !store.locked &&
            !incognito &&
            RuntimeDiagnostics.instance.enabled) {
          _sampleResources().ignore();
        }
      }
    });
    if (Platform.isMacOS || Platform.isLinux) _exitTrackedSessions.add(this);
    unawaited(play(index, position: position, playWhenReady: autoplay));
  }

  static final _exitTrackedSessions = <PlaybackSession>{};
  Future<void>? _disposal;

  static Future<void> disposeForAppExit() async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (_exitTrackedSessions.isNotEmpty) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) break;
      try {
        await Future.wait([
          for (final session in _exitTrackedSessions.toList())
            session._disposeForAppExit().catchError((Object _) {}),
        ]).timeout(remaining);
      } on TimeoutException {
        break;
      }
    }
  }

  void _bind() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    final size = videoDisplaySize(player.state.videoParams);
    if (size != null) _videoSize = size;
    _audioDetected = audioOnly(player.state.tracks);
    _buffering(player.state.buffering);
    final stream = player.stream;
    final queue = _queuePlayer;
    _subscriptions.addAll([
      if (queue != null) queue.onQueueTransition.listen(_handleQueueTransition),
      stream.error.listen(_playerError),
      stream.completed.listen((completed) {
        _syncHealthTimer();
        _completed(completed);
      }),
      stream.position.listen((position) {
        if (!_closed && _openedIndex == _index && position > Duration.zero) {
          if (_canReplayCache &&
              position.inMilliseconds > _requestedStart * 1000 + 300 &&
              !player.state.buffering) {
            _canReplayCache = false;
          }
          final clock = _switchClock;
          if (clock != null &&
              position > Duration(seconds: _appliedIntroSeconds)) {
            _diary(
              '[Play] 切集进度开始 index=$_index elapsed_ms=${clock.elapsedMilliseconds}',
              event: 'play.switch_progress',
            );
            _queueStartup = null;
            _switchClock = null;
          }
          if (!player.state.completed && !_isUnexpectedPositionDrop(position)) {
            _resumePosition = position.inMilliseconds / 1000;
          }
          final session = _plan?.session;
          if (session != null &&
              session.isNotEmpty &&
              session != _videoOutputSession &&
              position >= const Duration(seconds: 2)) {
            unawaited(_logVideoOutput(player.state.videoParams));
          }
        }
        _releaseQueuedDurationIfChanged();
        _guardAppliedIntro();
        _checkOutroSkip(position);
        _sync();
      }),
      stream.playing.listen((playing) {
        if (playing) _logPlaybackStart();
        if (!playing) {
          endBoost();
          _networkSpeed = 0;
        }
        _sync();
      }),
      stream.buffering.listen((buffering) {
        _buffering(buffering);
        _sync();
      }),
      stream.buffer.listen((_) => _syncPreload()),
      stream.duration.listen((duration) {
        if (_awaitingQueuedDuration &&
            duration > Duration.zero &&
            !_awaitingIosQueuedPosition) {
          _awaitingQueuedDuration = false;
        }
        _guardAppliedIntro();
        _sync();
      }),
      stream.rate.listen((_) => _sync()),
      stream.tracks.listen((tracks) {
        final next = _hasVideoTrack(tracks)
            ? false
            : audioOnly(tracks)
            ? true
            : _audioDetected;
        if (next == _audioDetected) return;
        _audioDetected = next;
        _notify();
      }),
      stream.videoParams.listen((parameters) {
        final size = videoDisplaySize(parameters);
        if (size == null || _closed) return;
        _videoSize = size;
        _audioDetected = false;
        _notify();
        unawaited(_logVideoOutput(parameters));
      }),
    ]);
  }

  int? _networkSpeed;
  bool _speedReading = false;
  Duration? _speedResumeAt;
  DateTime? _speedResumeDeadline;

  void _holdNetworkSpeed() {
    _speedResumeAt = player.state.position;
    _speedResumeDeadline = DateTime.now().add(const Duration(seconds: 15));
  }

  final _mpvLogSubscriptions = <StreamSubscription<PlayerLog>>[];
  String _videoOutputSession = '';

  bool get incognito => store.isIncognito(detail.drama.source);

  void _diary(String message, {String? event, String? level}) {
    if (!_usable || store.locked || incognito) return;
    DiaryService.add(
      message,
      source: detail.drama.source,
      event: event,
      level: level,
    );
  }

  String _diagnostic(Object error, {PlaybackPlan? plan, int limit = 300}) {
    var text = DiaryService.sanitize(
      error is FileSystemException
          ? '${error.message} ${error.osError ?? ''}'.trim()
          : rawFailureMessage(error),
    );
    for (final value in [
      detail.drama.title,
      if (_index >= 0 && _index < detail.episodes.length) episode.title,
      if (plan != null) ...[
        plan.decryptionKey,
        plan.session,
        ...plan.headers.values,
      ],
    ]) {
      if (value.isNotEmpty) text = text.replaceAll(value, '[已隐藏]');
    }
    return text.length > limit ? text.substring(0, limit) : text;
  }

  String get _engineSummary {
    final platform = player.platform;
    if (platform is AndroidExoPlayer) {
      return 'backend=exoplayer software=${platform.software} low_memory=${platform.lowMemory}';
    }
    final backend = platform is NativePlayer ? 'mpv' : platform.runtimeType;
    return 'backend=$backend decoder=${_decoder.name}';
  }

  String get _playbackSummary {
    final state = player.state;
    return 'index=$_index position_ms=${state.position.inMilliseconds} '
        'duration_ms=${state.duration.inMilliseconds} buffer_ms=${state.buffer.inMilliseconds} '
        'ahead_ms=${(state.buffer - state.position).inMilliseconds} '
        'playing=${state.playing} buffering=${state.buffering} foreground=$_foreground '
        'engaged=$_engaged local=${_plan?.local}';
  }

  int _startedGeneration = -1;

  void _logPlaybackStart() {
    if (_startedGeneration == _generation ||
        !_shouldMonitorHealth ||
        _openedIndex != _index ||
        !player.state.playing) {
      return;
    }
    _startedGeneration = _generation;
    _diary(
      '[Play] 开始播放 $_engineSummary $_playbackSummary',
      event: 'play.start',
    );
  }

  void _logOpenFailure(
    String stage,
    Object error,
    StackTrace stack,
    PlaybackPlan? plan,
  ) {
    if (incognito) return;
    final platform = player.platform;
    final target = plan?.local == true
        ? 'local_file'
        : _diagnosticPlaybackTarget(
            plan == null ? null : _mediaUrl(player, plan),
          );
    final frames = stack.toString().split('\n').take(10).join('\n');
    final context = [
      'stage=$stage',
      'target=$target',
      if (plan != null) '线路=${plan.routeIndex + 1}/${plan.routeCount}',
      _engineSummary,
      if (platform is NativePlayer) ...[
        'player_init_done=${platform.completer.isCompleted}',
        'video_attached=${platform.isVideoControllerAttached}',
        'video_init_done=${platform.videoControllerCompleter.isCompleted}',
        'texture=${_hasVideoTexture?.call(player) ?? 'unknown'}',
      ],
    ];
    _diary(
      '[Play] 无法播放：${context.join(' ')} '
      '${error.runtimeType}: ${_diagnostic(error, plan: plan)}\n'
      '${_diagnostic(frames, plan: plan, limit: 1500)}',
      event: 'play.open_failed',
      level: 'error',
    );
    if (Platform.isWindows && stage == 'player.open' && !_tempChecked) {
      _tempChecked = true;
      unawaited(_checkTempDirectory());
    }
  }

  Future<void> _checkTempDirectory() async {
    var step = 'create';
    try {
      final directory = await Directory.systemTemp.createTemp('guoapp-');
      try {
        final file = File.fromUri(directory.uri.resolve('probe'));
        step = 'write';
        await file.writeAsString('ok');
        step = 'read';
        if (await file.readAsString() != 'ok') throw StateError('mismatch');
        step = 'delete';
      } finally {
        await directory.delete(recursive: true);
      }
      if (_usable) _diary('[Play] Windows 临时目录读写正常');
    } catch (error) {
      if (_usable) {
        _diary(
          '[Play] Windows 临时目录检查失败 step=$step '
          '${error.runtimeType}: ${_diagnostic(error)}',
        );
      }
    }
  }

  Future<void> _recordVideoDiagnostic(String message) {
    if (!_usable || store.locked || incognito) return Future<void>.value();
    return repository
        .recordVideoDiagnostic(
          DiaryService.sanitize(message),
          source: detail.drama.source,
        )
        .catchError((Object _) {});
  }

  void _logMpvHardware(Player target, PlayerLog log) {
    final message = log.text.trim();
    if (_closed ||
        (!_mpvHardwareLog.hasMatch(log.prefix) &&
            !_mpvHardwareLog.hasMatch(message))) {
      return;
    }
    final active = identical(target, _player);
    final role = active ? 'active' : 'standby';
    final line = _diagnostic(
      '[${log.prefix}/${log.level}] $message',
      plan: active ? _plan : _standbyPlan,
    );
    unawaited(_recordVideoDiagnostic('mpv player=$role $line'));
  }

  String _outputSummary(Object? surface) => _androidVideoOutput == null
      ? ''
      : 'output=${_androidVideoOutput.name} surface=${surface ?? 'unknown'} ';

  Future<void> _logVideoOutput(VideoParams parameters) async {
    final platform = player.platform;
    if (!player.state.playing ||
        player.state.buffering ||
        player.state.position < const Duration(seconds: 2)) {
      return;
    }
    final session = _plan?.session ?? '';
    if (session.isEmpty || session == _videoOutputSession) return;
    if (platform is SeamlessQueuePlayer && platform is! NativePlayer) {
      final queue = platform as SeamlessQueuePlayer;
      _videoOutputSession = session;
      final info = await queue.videoDiagnostics().catchError(
        (Object _) => null,
      );
      if (_closed || _plan?.session != session || player.platform != platform) {
        return;
      }
      if (info != null) {
        final plan = _plan;
        final output = _outputSummary(info['surface']);
        await _recordVideoDiagnostic(
          'backend=${info['backend']} ${output}software=${info['software']} '
          'low_memory=${info['lowMemory']} index=$_index '
          'decrypt=${plan?.decryptedUrl.isNotEmpty ?? false} '
          'local=${plan?.local ?? false} '
          'video=${info['videoCodec']} audio=${info['audioCodec']} '
          'fps=${info['fps']} size=${info['width']}x${info['height']} '
          'rendered=${info['renderedFrames']} '
          'dropped=${info['droppedFrames']}',
        );
      }
      return;
    }
    if (platform is! NativePlayer) return;
    _videoOutputSession = session;
    final decoder = _decoder.name;
    final values = <String, String>{};
    for (final name in [
      'hwdec',
      'hwdec-current',
      'current-vo',
      'video-codec',
      'container-fps',
    ]) {
      try {
        final value = await platform.getProperty(name);
        values[name] = value.isEmpty ? 'unavailable' : value;
      } catch (error) {
        values[name] = tr('读取失败({0})', [error.runtimeType]);
      }
      if (_closed || _plan?.session != session || player.platform != platform) {
        return;
      }
    }
    final output = Platform.isAndroid
        ? 'backend=mpv ${_outputSummary(_mpvSurface?.call(player))}'
        : '';
    await _recordVideoDiagnostic(
      '${output}decoder=$decoder index=$_index hwdec=${values['hwdec-current']} '
      'hwdec_option=${values['hwdec']} '
      'vo=${values['current-vo']} codec=${values['video-codec']} '
      'fps=${values['container-fps']} format=${parameters.pixelformat} '
      'hw_format=${parameters.hwPixelformat} size=${parameters.w}x${parameters.h}',
    );
  }

  final AppRepository repository;
  final LocalStore store;
  DramaDetail detail;
  Player _player;
  Player? _standby;
  final Player Function()? _nativeFallback;
  final bool Function(Player)? _hasVideoTexture;
  late final TelevisionDecoder _initialDecoder;
  TelevisionDecoder get _decoder => Platform.isAndroid
      ? _initialDecoder
      : store.playbackPreferences.televisionDecoder;
  final AndroidVideoOutput? _androidVideoOutput;
  final String? Function(Player)? _mpvSurface;
  bool _tempChecked = false;
  bool _engineFellBack = false;
  late final DanmakuController danmaku;
  late final PlaybackLoader _loader;
  late final PlaybackPreloader _preloader;
  final Stopwatch _preloadClock;
  String _playbackScope = '';
  bool _canReplayCache = false;
  final _recovery = PlaybackRecovery();
  final _health = PlaybackHealth();
  final int _epoch;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  Timer? _saveTimer;
  Timer? _healthTimer;
  Timer? _errorTimer;
  Timer? _boostTimer;
  Timer? _stallTimer;
  Timer? _volumeTimer;
  Timer? _sleepTimer;
  Timer? _standbyIdleTimer;
  Timer? _resumeTimer;
  Timer? _seekWatchdog;
  DateTime? _pausedSince;
  DateTime? _sleepAt;
  int _sleepMinutes = 0;
  bool _sleepAtEpisodeEnd = false;
  bool _advancingSeason = false;
  Future<void> _operations = Future<void>.value();
  Future<void> _rates = Future<void>.value();
  int _index;
  int _openedIndex = -1;
  int _generation = 0;
  int? _openingVideoGeneration;
  String _preloadDecision = '';
  DateTime _queueRetryAt = DateTime(2000);
  int _seekSequence = 0;
  bool _loading = true;
  bool _online = false;
  bool _localFailure = false;
  bool _loginRequired = false;
  bool _closed = false;
  bool _acceptErrors = false;
  bool _foreground = true;
  bool _visible = true;
  bool _docked = false;
  bool _playIntent = true;
  bool _pendingError = false;
  bool _boosting = false;
  bool _boostLocked = false;
  bool _locked = false;
  bool _engaged;
  bool _staleAudio = false;
  bool _audioDetected = false;
  bool _stalled = false;
  String _loadingMessage = tr('正在准备播放');
  String? _error;
  String? _saveWarning;
  String? _savedProgressKey;
  bool _savedQuietly = false;
  ({String key, bool quiet, Future<void> write})? _pendingProgress;
  PlaybackPlan? _plan;
  PlaybackPlan? _standbyPlan;
  StreamSubscription<String>? _standbyErrors;
  ({Duration position, DateTime deadline})? _swapStartup;
  int _standbyIndex = -1;
  int _standbyIntroSeconds = 0;
  bool _standbyOpen = false;
  DateTime _standbyDeadline = DateTime(2000);
  PlaybackPlan? _queuedPlan;
  Duration _queuedSourceDuration = Duration.zero;
  int _queuedIndex = -1;
  int _queuedIntroSeconds = 0;
  String _queuedTag = '';
  DateTime _queuedDeadline = DateTime(2000);
  bool get _exoQueue =>
      _queuePlayer != null && player.platform is! IOSMpvQueuePlayer;
  bool get _queuedExpired =>
      _queuedPlan != null && !DateTime.now().isBefore(_queuedDeadline);
  Stopwatch? _queuedAdvanceClock;
  Stopwatch? _switchClock;
  QueueStartup? _queueStartup;
  int _queueSequence = 0;
  DramaSkipRange _skipRange = DramaSkipRange.none;
  final ValueNotifier<({int id, String message})?> skipNotice = ValueNotifier(
    null,
  );
  int _skipNoticeId = 0;
  int _consumedSkipNoticeId = 0;
  double _requestedStart = 0;
  int _appliedIntroSeconds = 0;
  bool _awaitingQueuedDuration = false;
  Duration _queuedPreviousDuration = Duration.zero;
  bool _outroArmed = false;
  bool _outroSkipped = false;
  bool _outroSuppressedBySeek = false;
  bool _outroAdvancing = false;

  SeamlessQueuePlayer? get _queuePlayer => switch (_player.platform) {
    final SeamlessQueuePlayer queue => queue,
    _ => null,
  };

  bool get _canFallbackEngine =>
      !_engineFellBack && _nativeFallback != null && _queuePlayer != null;

  String _mediaUrl(Player target, PlaybackPlan plan) =>
      target.platform is SeamlessQueuePlayer && target.platform is! NativePlayer
      ? plan.decryptedOrRawUrl
      : plan.url;
  double _speed = 1;
  int _quality = 0;
  bool _danmakuEnabled = true;
  Size? _videoSize;
  VideoFit _videoFit = VideoFit.auto;
  double _resumePosition = 0;
  DateTime? _seekAllowDropUntil;
  double _unmutedVolume = 100;

  Player get player => _player;

  Player? get standby => _standbyOpen ? _standby : null;
  int get standbyIndex => _standbyOpen ? _standbyIndex : -1;
  int get index => _index;
  Episode get episode => detail.episodes[_index];
  bool get loading => _loading;
  String get loadingMessage => _loadingMessage;
  String? get error => _error;
  bool get localFailure => _localFailure;
  bool get loginRequired => _loginRequired;
  String? get saveWarning => _saveWarning;
  bool get ready => !_loading && _error == null;
  @visibleForTesting
  bool get healthTimerActive => _healthTimer?.isActive ?? false;
  int get videoGeneration => _generation;
  bool get openingVideo => _openingVideoGeneration == _generation;
  bool get videoOpened {
    final platform = player.platform;
    return ready &&
        _openedIndex == _index &&
        !(platform is IOSMpvQueuePlayer &&
            (platform.awaitingQueuedPosition ||
                platform.hasQueuedNext &&
                    _isUnexpectedPositionDrop(player.state.position)));
  }

  bool get stalled => _stalled;

  bool get paused => !_playIntent;
  bool get boosting => _boosting;
  bool get boostLocked => _boostLocked;
  bool get locked => _locked;
  Size? get videoSize => _videoSize;
  double get aspectRatio => switch (_videoSize) {
    final size? => size.width / size.height,
    null => 9 / 16,
  };
  bool get aspectKnown => _videoSize != null;
  bool get audio => episode.audio || _audioDetected;
  VideoFit get videoFit => _videoFit;
  DramaSkipRange get skipRange => _skipRange;
  double get speed => _speed;
  DateTime? get sleepAt => _sleepAt;
  int get sleepMinutes => _sleepMinutes;
  bool get sleepAtEpisodeEnd => _sleepAtEpisodeEnd;
  int get quality => _quality;
  bool get local => _plan?.local == true;
  List<int> get qualities => _plan?.qualities ?? const [];
  bool get danmakuSupported =>
      _plan?.hasDanmaku == true || SourceSite.byId(detail.drama.source).danmaku;
  bool get danmakuEnabled => _danmakuEnabled;
  bool get backgroundPlayback => _backgroundPlayback;
  bool get keepPlayingOnExit => store.playbackPreferences.keepPlayingOnExit;
  bool get docked => _docked;
  bool get usable => _usable;
  PlaybackPreferences get preferences => _preferences;
  DanmakuStyle get danmakuStyle => DanmakuStyle.of(store.playbackPreferences);
  bool get hasPrevious => _index > 0;
  bool get hasNext => _index + 1 < detail.episodes.length;
  String get qualityLabel => formatQualityLabel();

  String formatQualityLabel({bool compact = false}) {
    final plan = _plan;
    if (plan != null && plan.local) {
      return plan.quality > 0 ? tr('本地 {0}P', [plan.quality]) : tr('本地');
    }
    if (_quality > 0) return '${_quality}P';
    if (plan == null || plan.quality <= 0) return tr('自动');
    return compact
        ? tr('自动 {0}P', [plan.quality])
        : tr('自动（{0}P）', [plan.quality]);
  }

  bool _isUnexpectedPositionDrop(Duration position) {
    if (_openedIndex != _index || _resumePosition < 15) return false;
    final allowUntil = _seekAllowDropUntil;
    if (allowUntil != null && DateTime.now().isBefore(allowUntil)) {
      return false;
    }
    return position.inMilliseconds / 1000 < _resumePosition - 10;
  }

  Duration _effectivePosition(Duration position) =>
      _isUnexpectedPositionDrop(position)
      ? Duration(milliseconds: (_resumePosition * 1000).round())
      : position;

  double get currentPosition =>
      _openedIndex == _index &&
          player.state.position > Duration.zero &&
          !_isUnexpectedPositionDrop(player.state.position)
      ? player.state.position.inMilliseconds / 1000
      : _resumePosition;

  bool get _usable => !_closed && store.profileEpoch == _epoch;
  bool _current(int ticket) => _usable && ticket == _generation;

  PlaybackPreferences get _preferences => store.playbackPreferences.copyWith(
    speed: _speed,
    quality: _quality,
    danmaku: _danmakuEnabled,
    videoFit: _videoFit,
  );

  double get _rate => _boosting ? store.playbackPreferences.boostSpeed : _speed;

  void _buffering(bool buffering) {
    _stallTimer?.cancel();
    if (buffering) {
      _stallTimer = Timer(const Duration(milliseconds: 500), () {
        if (_closed || !player.state.buffering) return;
        if (!_stalled && _shouldMonitorHealth) {
          _diary('[Play] 持续缓冲 $_playbackSummary', event: 'play.buffering');
        }
        _stalled = true;
        _notify();
      });
    } else if (_stalled) {
      _stalled = false;
      if (_shouldMonitorHealth) {
        _diary('[Play] 缓冲结束 $_playbackSummary', event: 'play.buffered');
      }
      _notify();
    }
  }

  bool get _shouldMonitorHealth =>
      !_closed &&
      _acceptErrors &&
      _playIntent &&
      _foreground &&
      !_loading &&
      _error == null &&
      !player.state.completed;

  void _syncHealthTimer() {
    if (_shouldMonitorHealth) {
      _logPlaybackStart();
      _healthTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _checkHealth(),
      );
    } else {
      _healthTimer?.cancel();
      _healthTimer = null;
      _queueStartup = null;
      _switchClock = null;
      _swapStartup = null;
      _health.reset();
    }
  }

  void _checkHealth() {
    if (!_shouldMonitorHealth) {
      _syncHealthTimer();
      return;
    }
    final state = player.state;
    final now = DateTime.now();
    final queued = _queueStartup;
    if (queued != null &&
        _visible &&
        queued.timedOut(
          now: now,
          buffer: state.buffer,
          playing: state.playing,
          buffering: state.buffering,
        )) {
      _diary('[Play] 队列切集起播超时 $_playbackSummary', event: 'play.queue_timeout');
      unawaited(_recover('queue_start_timeout'));
      return;
    }
    final startup = _swapStartup;
    if (startup != null) {
      if (state.position > startup.position) {
        _swapStartup = null;
      } else if (_visible &&
          !state.playing &&
          !state.buffering &&
          !now.isBefore(startup.deadline)) {
        _diary('[Play] 切集起播超时 episode=${detail.episodes[_index].number}');
        unawaited(_recover('standby_start_timeout'));
        return;
      }
    }
    if (_health.stalled(
      position: state.position,
      playing: state.playing || state.buffering,
      foreground: _foreground,
      now: now,
    )) {
      _diary(
        '[Play] 停滞检测 位置=${player.state.position.inSeconds}s '
        '播放=${player.state.playing} 缓冲=${player.state.buffering}',
      );
      unawaited(_recover('position_stalled_20s'));
    }
  }

  void _notify() {
    if (_closed) return;
    _syncHealthTimer();
    notifyListeners();
    _syncMedia();
  }

  void _accessChanged() {
    if (_closed) return;
    if (store.profileEpoch != _epoch ||
        store.locked ||
        !store.allowsSource(detail.drama.source)) {
      _releasePlaybackScope();
      _preloader.clear();
      _dropStandby();
      _dropQueuedNext();
      _playIntent = false;
      endBoost();
      unawaited(player.pause());
      _notify();
      danmaku.setPlan(null);
    }
  }

  void _syncDanmakuOptions() {
    if (_closed) return;
    final preferences = store.playbackPreferences;
    danmaku.setMergeWindow(preferences.danmakuMerge);
    danmaku.setBlockedWords(preferences.danmakuWords);
    danmaku.setBlockEnabled(preferences.danmakuBlockEnabled);
    if (!preferences.preload) {
      _preloader.clear();
      _dropStandby();
      _dropQueuedNext();
    } else if (!preferences.autoAdvance) {
      _dropQueuedNext();
    }
  }

  void _sync() {
    _syncDanmaku();
    _syncPreload();
    _syncMedia();
  }

  bool get _backgroundPlayback => store.playbackPreferences.backgroundPlayback;

  bool get _videoHidden =>
      Platform.isIOS && (_docked || !_visible && _backgroundPlayback);

  void _syncMedia() {
    if (_closed) return;
    final controls = MediaControls.instance;
    if (!_engaged || !_usable || store.locked) {
      controls.release(this);
      return;
    }
    if (!_playIntent && !controls.owns(this)) return;
    final state = player.state;
    final playing = _playIntent && state.playing;
    if (!_backgroundPlayback) {
      controls.track(this, playing, _mediaCommand);
      return;
    }
    final opened = ready && _openedIndex == _index;
    controls.update(
      this,
      MediaState(
        title: detail.drama.title,
        subtitle: episode.title,
        artwork: repository.knownCover(detail.drama) ?? '',
        active: _playIntent && _error == null,
        playing: playing,
        position: opened ? state.position : Duration.zero,
        duration: opened ? state.duration : Duration.zero,
        rate: state.rate,
        hasPrevious: hasPrevious,
        hasNext: hasNext,
      ),
      _mediaCommand,
    );
  }

  void _mediaCommand(MediaCommand command, Duration? position) {
    if (_closed) return;
    switch (command) {
      case MediaCommand.play:
        if (paused) togglePlayback();
      case MediaCommand.pause:
        _pause();
      case MediaCommand.toggle:
        if (paused) {
          togglePlayback();
        } else {
          _pause();
        }
      case MediaCommand.next:
        unawaited(next());
      case MediaCommand.previous:
        unawaited(previous());
      case MediaCommand.seek:
        if (position != null) unawaited(seekTo(position));
    }
  }

  void pause() => _pause();

  void _pause() {
    if (!_usable || !_playIntent) return;
    if (ready && player.state.playing) {
      togglePlayback();
      return;
    }
    _stop();
    _cancelResumeWatchdog();
    _pausedSince = DateTime.now();
    _scheduleStandbyIdle();
    _notify();
  }

  void _syncDanmaku() {
    if (_closed) return;
    final state = player.state;
    danmaku.update(
      position: state.position,
      duration: state.duration,
      speed: state.rate,
      playing: state.playing && _playIntent && !state.completed,
      buffering: state.buffering,
      foreground: _foreground && !_docked,
      available:
          ready &&
          _openedIndex == _index &&
          _usable &&
          !store.locked &&
          store.allowsSource(detail.drama.source),
    );
  }

  int _effectiveEndMs(int durationMs) {
    if (durationMs <= 0 || _skipRange.outroSeconds <= 0) return durationMs;
    final trigger = outroTriggerSeconds(
      introSeconds: _skipRange.introSeconds,
      outroSeconds: _skipRange.outroSeconds,
      durationSeconds: durationMs ~/ 1000,
    );
    return trigger != null ? trigger * 1000 : durationMs;
  }

  void _emitSkipNotice(String message) {
    if (_closed) return;
    skipNotice.value = (id: ++_skipNoticeId, message: message);
  }

  String? takePendingSkipNotice() {
    if (_closed) return null;
    final notice = skipNotice.value;
    if (notice == null || notice.id <= _consumedSkipNoticeId) return null;
    _consumedSkipNoticeId = notice.id;
    return notice.message;
  }

  bool get _awaitingIosQueuedPosition {
    final platform = player.platform;
    return platform is IOSMpvQueuePlayer && platform.awaitingQueuedPosition;
  }

  void _releaseQueuedDurationIfChanged() {
    if (!_awaitingQueuedDuration || _awaitingIosQueuedPosition) return;
    final duration = player.state.duration;
    if (duration > Duration.zero && duration != _queuedPreviousDuration) {
      _awaitingQueuedDuration = false;
    }
  }

  void _applyIntroNotice(int introSeconds, {bool deferGuard = false}) {
    final fromOutro = _outroAdvancing;
    _outroAdvancing = false;
    if (introSeconds <= 0) return;
    _appliedIntroSeconds = introSeconds;
    if (!deferGuard) _guardAppliedIntro();
    if (_appliedIntroSeconds > 0 && _engaged) {
      _emitSkipNotice(fromOutro ? tr('已跳过片尾并跳过片头') : tr('已跳过片头'));
    }
  }

  void _resetEpisodeState({bool offline = false}) {
    _canReplayCache = _playbackScope.isNotEmpty && !offline;
    _preloadClock
      ..stop()
      ..reset();
    _appliedIntroSeconds = 0;
    _awaitingQueuedDuration = false;
    _queuedPreviousDuration = Duration.zero;
    _outroArmed = false;
    _outroSkipped = false;
    _outroSuppressedBySeek = false;
  }

  void _syncOutroStateAfterRangeChange() {
    _outroSuppressedBySeek = false;
    final trigger = outroTriggerSeconds(
      introSeconds: _skipRange.introSeconds,
      outroSeconds: _skipRange.outroSeconds,
      durationSeconds: player.state.duration.inSeconds,
    );
    if (trigger == null) {
      _outroArmed = false;
      _outroSkipped = false;
    } else if (currentPosition < trigger - 1) {
      _outroArmed = true;
      _outroSkipped = false;
    } else {
      _outroArmed = false;
    }
  }

  void _guardAppliedIntro() {
    if (_closed ||
        !ready ||
        _openedIndex != _index ||
        _appliedIntroSeconds <= 0 ||
        _awaitingQueuedDuration) {
      return;
    }
    final duration = player.state.duration;
    if (duration <= Duration.zero) return;
    if (duration.inSeconds <=
        _appliedIntroSeconds + dramaSkipIntroTailGuardSeconds) {
      _appliedIntroSeconds = 0;
      unawaited(seekTo(Duration.zero));
    }
  }

  void _checkOutroSkip(Duration position) {
    if (_closed ||
        !ready ||
        _openedIndex != _index ||
        !_playIntent ||
        player.state.buffering ||
        player.state.completed ||
        _outroSkipped ||
        _outroSuppressedBySeek ||
        _skipRange.outroSeconds <= 0) {
      return;
    }
    final trigger = outroTriggerSeconds(
      introSeconds: _skipRange.introSeconds,
      outroSeconds: _skipRange.outroSeconds,
      durationSeconds: player.state.duration.inSeconds,
    );
    if (trigger == null) return;
    final posSec = _effectivePosition(position).inMilliseconds / 1000.0;
    if (posSec < trigger - 1) {
      _outroArmed = true;
      return;
    }
    if (!_outroArmed || posSec < trigger) return;
    _outroSkipped = true;
    final canAdvance =
        _foreground &&
        store.playbackPreferences.autoAdvance &&
        !_sleepAtEpisodeEnd &&
        (hasNext || detail.nextSeason != null);
    if (!canAdvance) return;
    _outroAdvancing = true;
    _emitSkipNotice(tr('已跳过片尾'));
    if (hasNext) {
      unawaited(play(_index + 1));
    } else {
      unawaited(_playNextSeason());
    }
  }

  int captureIntroSeconds() => _effectivePosition(
    player.state.position,
  ).inSeconds.clamp(0, dramaSkipMaxSeconds);

  int? captureOutroSeconds() {
    final duration = player.state.duration;
    if (duration <= Duration.zero) return null;
    return (duration - _effectivePosition(player.state.position)).inSeconds
        .clamp(0, dramaSkipMaxSeconds);
  }

  Future<void> setSkipRange(DramaSkipRange next) async {
    if (!_usable) throw StateError(tr('当前用户已变更'));
    final normalized = next.normalized();
    if (normalized == _skipRange) return;
    final previous = _skipRange;
    final introChanged = normalized.introSeconds != previous.introSeconds;
    _skipRange = normalized;
    _syncOutroStateAfterRangeChange();
    if (introChanged) {
      _dropStandby();
      _dropQueuedNext();
    }
    _syncPreload();
    _notify();
    try {
      await store.setDramaSkip(
        detail.drama.id,
        normalized,
        source: detail.drama.source,
      );
      if (!_usable) throw StateError(tr('当前用户已变更'));
    } catch (_) {
      if (_usable && _skipRange == normalized) {
        _skipRange = previous;
        _syncOutroStateAfterRangeChange();
        if (introChanged) {
          _dropStandby();
          _dropQueuedNext();
        }
        _syncPreload();
        _notify();
      }
      rethrow;
    }
  }

  Future<void> setIntroSeconds(int seconds) =>
      setSkipRange(_skipRange.copyWith(introSeconds: seconds));

  Future<void> setOutroSeconds(int seconds) =>
      setSkipRange(_skipRange.copyWith(outroSeconds: seconds));

  Future<void> clearSkipRange() => setSkipRange(DramaSkipRange.none);

  void _syncPreload() {
    if (_closed) return;
    final preferences = store.playbackPreferences;
    if (!preferences.preload || _plan?.offline == true) {
      _preloadClock.stop();
      _tracePreload('ineligible');
      _preloader.clear();
      _dropStandby();
      _dropQueuedNext();
      return;
    }
    if (_loading && _preloader.handingOff) return;
    if (!_foreground ||
        !ready ||
        _openedIndex != _index ||
        !_usable ||
        !_engaged ||
        store.locked ||
        !hasNext) {
      _preloadClock.stop();
      _tracePreload('ineligible');
      _preloader.clear();
      return;
    }
    final state = player.state;
    if (!_playIntent || !state.playing || state.buffering || state.completed) {
      _preloadClock.stop();
      _preloader.pause();
      return;
    }
    _preloadClock.start();
    final duration = state.duration.inMilliseconds;
    final effectiveEnd = _effectiveEndMs(duration);
    final position = state.position.inMilliseconds;
    final remaining = effectiveEnd - position;
    final shortEpisodeReady =
        state.duration <= const Duration(minutes: 5) &&
        _preloadClock.elapsed >= const Duration(seconds: 15);
    final inWindow = duration > 0 && (remaining <= 45000 || shortEpisodeReady);
    final ahead = state.buffer.inMilliseconds - position;
    var preloadDelay = const Duration(milliseconds: 600);
    var queueManaged = false;
    if (_standby != null) {
      if (_standbyOpen && !DateTime.now().isBefore(_standbyDeadline)) {
        _failStandby('expired');
      }
      if (_standbyIndex >= 0 ||
          DateTime.now().isBefore(_queueRetryAt) ||
          !inWindow ||
          (!local && ahead < 3000)) {
        return;
      }
    } else if (_queuePlayer != null) {
      if (DateTime.now().isBefore(_queueRetryAt)) {
        _tracePreload('queue_retry_wait');
        return;
      }
      if (_sleepAtEpisodeEnd || !preferences.autoAdvance) {
        _preloader.clear();
        _dropQueuedNext();
        return;
      }
      if (_queuedExpired && (duration > 0 || !_exoQueue)) {
        _dropQueuedNext();
      }
      final iosQueue = player.platform is IOSMpvQueuePlayer;
      final bufferedToEnd =
          duration > 0 && state.buffer.inMilliseconds >= effectiveEnd - 100;
      final canPrepare = iosQueue
          ? position >= 2000
          : local || bufferedToEnd || ahead >= 3000;
      if (_queuedIndex >= 0 || !inWindow || !canPrepare) {
        _tracePreload(_queuedIndex >= 0 ? 'queued' : 'wait');
        return;
      }
      if (!iosQueue && remaining <= 12000) {
        queueManaged =
            effectiveEnd == duration ||
            state.buffer.inMilliseconds >= duration - 100;
        preloadDelay = bufferedToEnd
            ? Duration.zero
            : const Duration(milliseconds: 120);
      }
    } else if (!inWindow || position < 2000 || (!local && ahead < 5000)) {
      return;
    }
    _tracePreload('schedule');
    _preloader.prepare(
      detail.drama,
      detail.episodes[_index + 1],
      quality: _quality,
      online: _online,
      delay: preloadDelay,
      queueManaged: queueManaged,
    );
  }

  void _tracePreload(String decision) {
    if (player.platform is! IOSMpvQueuePlayer) return;
    final key = '$_generation:$_index:$decision';
    if (_preloadDecision == key) return;
    _preloadDecision = key;
    unawaited(_recordVideoDiagnostic('preload $decision $_playbackSummary'));
  }

  void _playerError(String error) {
    if (_closed || !_acceptErrors || error.trim().isEmpty) return;
    final target = _diagnosticAddress.firstMatch(error)?.group(0);
    final plan = _plan;
    final planned = plan?.local == true
        ? 'local_file'
        : _diagnosticPlaybackTarget(plan?.url);
    _diary(
      '[Play] 播放器报错：${_diagnostic(error, plan: plan)} '
      'error_target=${_diagnosticPlaybackTarget(target)} plan_target=$planned $_playbackSummary',
      event: 'play.player_error',
      level: 'error',
    );
    if (_canFallbackEngine && !_canCheckStream) {
      unawaited(_fallbackEngine('player_error'));
      return;
    }
    _queueRecovery('player_error');
  }

  void _completed(bool completed) async {
    if (!completed || _loading || _closed || !_acceptErrors || _error != null) {
      return;
    }
    final platform = player.platform;
    if (platform is IOSMpvQueuePlayer && platform.hasQueuedNext) return;
    final duration = player.state.duration;
    final position = player.state.position;
    if (_canCheckStream) {
      final ticket = _generation;
      final blocked = await _networkBlocked(_plan!);
      if (!_current(ticket) ||
          !_acceptErrors ||
          !player.state.completed ||
          !_playIntent ||
          !store.allowsSource(detail.drama.source)) {
        return;
      }
      if (blocked) {
        await _handleNetworkFailure();
        return;
      }
    }
    if (_appliedIntroSeconds > 0 &&
        duration > Duration.zero &&
        duration.inSeconds <=
            _appliedIntroSeconds + dramaSkipIntroTailGuardSeconds) {
      _appliedIntroSeconds = 0;
      unawaited(play(_index, position: 0, applyIntro: false));
      return;
    }
    final autoAdvance = store.playbackPreferences.autoAdvance;
    if (duration <= Duration.zero
        ? position <= Duration.zero
        : position < duration - const Duration(seconds: 2)) {
      _queueRecovery('early_completion');
    } else if (_foreground && autoAdvance && hasNext && !_sleepAtEpisodeEnd) {
      unawaited(play(_index + 1));
    } else if (_foreground &&
        autoAdvance &&
        !_sleepAtEpisodeEnd &&
        detail.nextSeason != null) {
      unawaited(_playNextSeason());
    } else {
      if (_sleepAtEpisodeEnd) _clearSleep();
      _stop();
      _notify();
    }
  }

  void _stop() {
    _playIntent = false;
    _syncHealthTimer();
    endBoost();
    unawaited(player.pause());
    unawaited(saveProgress());
  }

  void syncSeasons(List<DramaSeason> seasons) {
    if (_closed ||
        seasons.isEmpty ||
        identical(seasons, detail.seasons) ||
        !seasons.any((season) => season.drama.id == detail.drama.id)) {
      return;
    }
    detail = DramaDetail(
      detail.drama,
      detail.episodes,
      warning: detail.warning,
      seasons: seasons,
    );
  }

  bool get switchingSeason => _advancingSeason;

  Future<void> _playNextSeason() async {
    final season = detail.nextSeason;
    if (season == null) return;
    _diary('[Play] 自动切季 season=${season.number}', event: 'play.season');
    await _switchSeason(season, resume: false);
  }

  Future<bool> playSeason(DramaSeason season) async {
    if (season.drama.id == detail.drama.id) return true;
    _diary('[Play] 手动切季 season=${season.number}', event: 'play.season');
    return _switchSeason(season, resume: true);
  }

  Future<bool> _switchSeason(DramaSeason season, {required bool resume}) async {
    if (_advancingSeason || !_usable) return false;
    _advancingSeason = true;
    final ticket = _generation;
    _dropStandby();
    _preloader.clear();
    _notify();
    try {
      await saveProgress();
      final next = await repository.detail(season.drama);
      if (!_current(ticket) || !_foreground) return false;
      if (next.episodes.isEmpty) {
        throw AppFailure(tr('{0}暂时没有可播放的分集', [season.label]));
      }
      final watch = resume ? store.watched(season.drama.id) : null;
      final index = resumeEpisodeIndex(next.episodes, watch);
      final position =
          watch != null &&
              !watch.finished &&
              watch.episode == next.episodes[index].number
          ? watch.position
          : 0.0;
      detail = DramaDetail(
        repository.catalogUpdates.current(season.drama).merge(next.drama),
        next.episodes,
        warning: next.warning,
        seasons: detail.seasons,
      );
      _skipRange = store.dramaSkip(detail.drama.id);
      _resetEpisodeState();
      _dropQueuedNext();
      _openedIndex = -1;
      _index = index;
      _online = false;
      _notify();
      await play(index, position: position);
      return true;
    } catch (error) {
      _outroAdvancing = false;
      _diary(
        '[Play] 切季失败 season=${season.number} error=${error.runtimeType}',
        event: 'play.season_failed',
        level: 'error',
      );
      if (_current(ticket)) _stop();
      _notify();
      return false;
    } finally {
      _advancingSeason = false;
    }
  }

  void _clearSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _sleepMinutes = 0;
    _sleepAtEpisodeEnd = false;
  }

  void setSleepTimer({int minutes = 0, bool episodeEnd = false}) {
    if (_closed) return;
    _clearSleep();
    if (episodeEnd) {
      _sleepAtEpisodeEnd = true;
      _dropQueuedNext();
    } else if (minutes > 0) {
      final after = Duration(minutes: minutes);
      _sleepMinutes = minutes;
      _sleepAt = DateTime.now().add(after);
      _sleepTimer = Timer(after, () {
        _clearSleep();
        if (!_closed) _stop();
        _notify();
      });
    }
    _notify();
  }

  void _queueRecovery(String reason) {
    if (_closed || !_acceptErrors || _error != null) return;
    _pendingError = true;
    if (!_foreground || (_errorTimer?.isActive ?? false)) return;
    final ticket = _generation;
    final position = player.state.position;
    _errorTimer = Timer(const Duration(milliseconds: 900), () {
      if (!_current(ticket) || !_foreground || !_acceptErrors) return;
      _pendingError = false;
      final state = player.state;
      if (state.playing &&
          !state.buffering &&
          (state.width ?? 0) > 0 &&
          state.position > position + const Duration(milliseconds: 300)) {
        return;
      }
      unawaited(_recover(reason));
    });
  }

  bool get _canCheckStream =>
      _playbackScope.isNotEmpty &&
      _plan != null &&
      !local &&
      _plan!.session.isNotEmpty;

  Future<bool> _networkBlocked(PlaybackPlan plan) async {
    try {
      return await (repository as PlaybackScopeRepository)
          .playbackNetworkBlocked(plan.session)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      return false;
    }
  }

  void _releasePlaybackScope() {
    if (_playbackScope.isEmpty) return;
    (repository as PlaybackScopeRepository)
        .releasePlaybackScope(_playbackScope)
        .ignore();
  }

  Future<void> _handleNetworkFailure() async {
    if (!_acceptErrors || store.locked) return;
    _acceptErrors = false;
    final position = player.state.completed ? _resumePosition : currentPosition;
    if (_canReplayCache &&
        !_online &&
        _plan?.offline == false &&
        _playIntent &&
        _foreground) {
      await play(_index, position: position, offline: true);
      return;
    }
    _failUnavailablePlayback(position);
  }

  void _failUnavailablePlayback(double position) {
    final ticket = _generation;
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    _seekWatchdog?.cancel();
    _cancelResumeWatchdog();
    _preloader.clear();
    _dropStandby();
    _dropQueuedNext();
    _preloadClock.stop();
    danmaku.setPlan(null);
    _resumePosition = position;
    _error = tr('网络不可用，请联网后重试。');
    _loading = false;
    _outroAdvancing = false;
    if (_openedIndex == _index) {
      unawaited(_saveProgress(interruptedAt: position));
    }
    _openedIndex = -1;
    final plan = _plan;
    _plan = null;
    if (plan != null) {
      unawaited(
        _serialize(() async {
          if (_current(ticket)) await player.stop().catchError((Object _) {});
          await _release(plan.session);
        }),
      );
    }
    _diary('[Play] 网络不可用，缓存不足 index=$_index', event: 'play.cache_miss');
    _notify();
  }

  Future<void> _recover(String reason) async {
    final current = _plan;
    if (_closed ||
        !_acceptErrors ||
        !_foreground ||
        current == null ||
        _error != null) {
      return;
    }
    if (_canCheckStream) {
      final ticket = _generation;
      final position = player.state.position;
      final blocked = await _networkBlocked(current);
      if (!_current(ticket) ||
          !_acceptErrors ||
          !_foreground ||
          !store.allowsSource(detail.drama.source)) {
        return;
      }
      if (player.state.playing &&
          player.state.position >
              position + const Duration(milliseconds: 300)) {
        return;
      }
      if (blocked) {
        await _handleNetworkFailure();
        return;
      }
    }
    _acceptErrors = false;
    _syncHealthTimer();
    danmaku.setPlan(null);
    _errorTimer?.cancel();
    _pendingError = false;
    final queueTimeout = reason == 'queue_start_timeout';
    if (_canFallbackEngine && !queueTimeout) {
      await _fallbackEngine(reason);
      return;
    }
    final position = currentPosition;
    final action = current.local
        ? PlaybackRecoveryAction.stop
        : _recovery.next(
            current,
            preferRefresh: queueTimeout || reason == 'standby_start_timeout',
          );
    _diary(
      '[Play] 自动恢复 原因=$reason 处理=${action.name} 线路=${current.routeIndex + 1}/${current.routeCount}',
      event: 'play.recovery',
      level: action == PlaybackRecoveryAction.stop ? 'error' : 'warning',
    );
    if (action != PlaybackRecoveryAction.stop) {
      await play(_index, position: position, recovery: action);
      return;
    }
    _resumePosition = position;
    final ticket = _generation;
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        try {
          await saveProgress();
          _openedIndex = -1;
          await player.stop();
        } finally {
          await _release(current.session);
        }
      });
    } catch (_) {}
    if (!_current(ticket)) return;
    _loading = false;
    _localFailure = current.local;
    _loginRequired = false;
    final symptom = switch (reason) {
      'position_stalled_20s' => tr('画面长时间没有进度'),
      'early_completion' => tr('视频提前结束'),
      'open_exception' => tr('视频打开失败'),
      _ => tr('播放器报错'),
    };
    _error = current.local
        ? tr('{0}，本地视频没能播放。可重试或重新下载，也可以改为在线播放。', [symptom])
        : tr('{0}，自动恢复未成功。可重试、换一集或选择其他清晰度。', [symptom]);
    _notify();
  }

  Future<void> _release(String session) async {
    if (session.isEmpty) return;
    await repository.release(session).catchError((Object _) {});
  }

  Future<void> _serialize(Future<void> Function() operation) {
    final next = _operations.catchError((Object _) {}).then((_) => operation());
    _operations = next;
    return next;
  }

  Future<void> _configure(Player target, PlaybackPlan plan) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    final decoder = _decoder;
    final hwdec = switch (decoder) {
      TelevisionDecoder.software => 'no',
      TelevisionDecoder.hardwareDirect when Platform.isAndroid => 'mediacodec',
      TelevisionDecoder.hardware when Platform.isAndroid => 'mediacodec-copy',
      TelevisionDecoder.hardware when Platform.isIOS || Platform.isMacOS =>
        'videotoolbox-copy',
      TelevisionDecoder.hardware when Platform.isLinux => 'auto-copy',
      TelevisionDecoder.optimized || TelevisionDecoder.hardwareDirect
          when Platform.isIOS =>
        'videotoolbox,videotoolbox-copy',
      _ when Platform.isIOS => 'videotoolbox-copy',
      _ when Platform.isWindows => 'd3d11va',
      _ when Platform.isAndroid => 'auto-safe',
      _ when Platform.isMacOS => 'auto-safe',
      _ when Platform.isLinux => 'auto-safe',
      _ => null,
    };
    if (hwdec != null) {
      await platform.setProperty('hwdec', hwdec);
      if (Platform.isIOS) {
        String configured;
        try {
          configured = await platform.getProperty('hwdec');
          if (configured.isEmpty) configured = 'unavailable';
        } catch (error) {
          configured = tr('读取失败({0})', [error.runtimeType]);
        }
        final role = identical(target, _player) ? 'active' : 'standby';
        unawaited(
          _recordVideoDiagnostic(
            'configure player=$role '
            'decoder=${decoder.name} hwdec_requested=$hwdec '
            'hwdec_option=$configured',
          ),
        );
      }
    }
    if (Platform.isAndroid) {
      await platform.setProperty('hwdec-codecs', 'all');
      await platform.setProperty('vd-lavc-skiploopfilter', 'nonkey');
      await platform.setProperty('vd-lavc-threads', '4');
      await platform.setProperty('vd-lavc-fast', 'yes');
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('framedrop', 'vo');
    }
    await platform.setProperty(
      'demuxer-lavf-o',
      [
        'seg_max_retry=3',
        'strict=experimental',
        'allowed_extensions=ALL',
        plan.local
            ? 'protocol_whitelist=[file,crypto,data]'
            : 'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
        if (plan.decryptionKey.isNotEmpty)
          'decryption_key=${plan.decryptionKey}',
      ].join(','),
    );
    await platform.setProperty('network-timeout', '20');
    if (Platform.isLinux) {
      await platform.setProperty('audio-stream-silence', 'yes');
    }
    if (Platform.isIOS) {
      await platform.setProperty('vid', _videoHidden ? 'no' : 'auto');
    }
  }

  Future<void> play(
    int index, {
    double position = 0,
    PlaybackRecoveryAction? recovery,
    bool playWhenReady = true,
    bool applyIntro = true,
    bool offline = false,
  }) async {
    if (!_usable || index < 0 || index >= detail.episodes.length) return;
    _queueRetryAt = DateTime(2000);
    _swapStartup = null;
    _queueStartup = null;
    final switching = index != _index;
    _switchClock = null;
    final clock = switching && _exoQueue ? (Stopwatch()..start()) : null;
    if (_exoQueue && _queuedExpired) _dropQueuedNext();
    endBoost();
    _staleAudio = false;
    _cancelResumeWatchdog();
    if (index != _index) _online = false;
    final skipIntro =
        applyIntro &&
        recovery == null &&
        position <= 0 &&
        _skipRange.introSeconds > 0;
    final introSeconds = skipIntro ? _skipRange.introSeconds : 0;
    final effectivePosition = skipIntro ? introSeconds.toDouble() : position;
    if (recovery == null &&
        position == 0 &&
        _standbyOpen &&
        _standbyIndex == index &&
        _standbyIntroSeconds == introSeconds &&
        !_online) {
      if (!_standby!.state.completed &&
          DateTime.now().isBefore(_standbyDeadline)) {
        return _swap(index, playWhenReady);
      }
      _diary('[Play] 丢弃已结束或过期的预开结果 episode=${detail.episodes[index].number}');
    }
    if (recovery == null &&
        position == 0 &&
        _queuedPlan != null &&
        _queuedIndex == index &&
        _queuedIntroSeconds == introSeconds &&
        !_online) {
      final queue = _queuePlayer;
      if (queue != null) {
        unawaited(saveProgress());
        final selectedTag = _queuedTag;
        final generation = _generation;
        _playIntent = playWhenReady;
        _queuedAdvanceClock = clock;
        final advanced = await queue
            .advanceNextItem(play: _foreground && playWhenReady)
            .catchError((Object _) => false);
        if (!_current(generation)) return;
        playWhenReady = _playIntent;
        if (advanced && _queuedTag == selectedTag) {
          _commitQueuedTransition(
            index: index,
            playWhenReady: playWhenReady,
            auto: false,
          );
          return;
        }
      }
    }
    _dropStandby();
    _dropQueuedNext();
    final handoff = switching && _exoQueue && recovery == null
        ? _preloader.beginHandoff(
            detail.drama,
            detail.episodes[index],
            quality: _quality,
            online: _online,
          )
        : null;
    PlaybackPlan? takePreload() => _preloader.take(
      detail.drama,
      detail.episodes[index],
      quality: _quality,
      online: _online,
    );
    var warmed = recovery == null && handoff == null ? takePreload() : null;
    if (recovery != null) _preloader.clear();
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    danmaku.setPlan(null);
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _resetEpisodeState(offline: offline);
    if (recovery == null) {
      _recovery.reset();
      _playIntent = playWhenReady;
    }
    _diary(
      '[Play] ${switching ? '切集' : '准备播放'} from=$_index index=$index '
      'preloaded=${warmed != null} autoplay=$_playIntent $_engineSummary',
      event: switching ? 'play.switch' : 'play.open',
    );
    _requestedStart = position;
    _resumePosition = effectivePosition;
    _seekAllowDropUntil = null;
    _index = index;
    _audioDetected = false;
    _loading = true;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loadingMessage = switch (recovery) {
      PlaybackRecoveryAction.alternative => tr('正在切换备用线路'),
      PlaybackRecoveryAction.refresh => tr('正在重新获取播放地址'),
      _ => tr('正在准备播放'),
    };
    _notify();
    PlaybackPlan? prepared;
    PlaybackPlan? retained;
    var installed = false;
    var stage = 'player.stop';
    try {
      await _serialize(() async {
        if (!_current(ticket)) return;
        unawaited(saveProgress());
        final previousIndex = _openedIndex;
        _openedIndex = -1;
        final platform = player.platform;
        if (platform is AndroidExoPlayer) {
          if (previousIndex >= 0 || _plan != null) {
            await platform.stop(
              replacing:
                  previousIndex >= 0 &&
                  previousIndex != index &&
                  recovery == null &&
                  _visible,
            );
          }
        } else {
          await player.stop();
        }
        final previous = _plan;
        _plan = null;
        if (recovery == PlaybackRecoveryAction.alternative) {
          retained = previous;
        } else if (previous != null) {
          unawaited(_release(previous.session));
        }
      });
      if (!_current(ticket)) return;
      if (handoff != null) {
        await handoff;
        if (!_current(ticket)) return;
        warmed = takePreload();
        _diary(
          '[Play] 切集接管预加载 index=$index hit=${warmed != null} elapsed_ms=${clock?.elapsedMilliseconds}',
          event: 'play.preload',
        );
      }
      stage = 'prepare';
      final prepareAt = clock?.elapsedMilliseconds;
      if (retained != null) {
        prepared = await _loader.fallback(retained!);
      } else if (warmed != null) {
        final plan = warmed;
        warmed = null;
        prepared = await _loader.use(plan);
      } else {
        final useCache =
            offline ||
            (_playbackScope.isNotEmpty &&
                await SystemProxyMonitor.hasDefaultNetwork() == false);
        if (!_current(ticket)) return;
        prepared = await _loader.load(
          detail.drama,
          detail.episodes[index],
          quality: _quality,
          online: _online,
          offline: useCache,
        );
      }
      if (prepared == null) return;
      final plan = prepared;
      final preparedAt = clock?.elapsedMilliseconds;
      await _serialize(() async {
        if (!_current(ticket)) {
          await _release(plan.session);
          return;
        }
        if (plan.url.isEmpty) throw AppFailure(tr('站源未返回播放地址，请重试'));
        stage = 'configure';
        await _configure(player, plan);
        stage = 'cache';
        await _limitCache(player, !_engaged);
        stage = 'audio';
        await _selectAudio(player, true);
        if (!_current(ticket)) {
          await _release(plan.session);
          return;
        }
        _plan = plan;
        installed = true;
        _acceptErrors = true;
        if (Platform.isIOS) {
          _openingVideoGeneration = ticket;
          _notify();
        }
        final startPlaying = _foreground && _playIntent;
        stage = 'media';
        final media = Media(
          _mediaUrl(player, plan),
          httpHeaders: plan.headers,
          start: effectivePosition > 0
              ? Duration(milliseconds: (effectivePosition * 1000).round())
              : null,
          extras: {'tag': 'ep:$index:${++_queueSequence}'},
        );
        stage = 'player.open';
        await player.open(media, play: startPlaying);
        if (!_current(ticket) || !identical(_plan, plan)) return;
        stage = 'after_open';
        if (clock != null && preparedAt != null && prepareAt != null) {
          _diary(
            '[Play] 切集打开 index=$index prepare_ms=${preparedAt - prepareAt} open_ms=${clock.elapsedMilliseconds - preparedAt}',
            event: 'play.open',
          );
        }
        _openedIndex = index;
        _health.reset();
        await _setRate(_rate);
        if (!_current(ticket) || !identical(_plan, plan)) return;
        _loading = false;
        _switchClock = _visible && _playIntent ? clock : null;
        _applyIntroNotice(skipIntro ? introSeconds : 0);
        final keepPlaying = _foreground && _playIntent;
        if (startPlaying != keepPlaying) {
          await (keepPlaying ? player.play() : player.pause());
          if (!_current(ticket)) return;
        }
        _notify();
        danmaku.setPlan(plan);
        _syncDanmaku();
      });
    } catch (error, stack) {
      if (_current(ticket)) {
        if (handoff != null && _preloader.handingOff) _preloader.clear();
        if (prepared == null &&
            error is AppFailure &&
            error.code == 'network_unavailable' &&
            _playbackScope.isNotEmpty) {
          _failUnavailablePlayback(effectivePosition);
          return;
        }
        _logOpenFailure(stage, error, stack, prepared);
        if (prepared != null && identical(_plan, prepared)) {
          _acceptErrors = true;
          if (_canCheckStream) {
            await _recover('open_exception');
          } else if (_canFallbackEngine) {
            await _fallbackEngine('open_exception');
          } else {
            _queueRecovery('open_exception');
          }
        } else {
          if (prepared != null) await _release(prepared.session);
          if (_current(ticket)) {
            _outroAdvancing = false;
            _loading = false;
            _localFailure = error is AppFailure && error.code == 'local_media';
            _loginRequired =
                error is AppFailure && error.code == 'source_login';
            _error = error is AppFailure
                ? error.message
                : tr('无法播放这一集，请重试或换一集。');
            _notify();
          }
        }
      } else if (prepared != null && !installed) {
        await _release(prepared.session);
      }
    } finally {
      if (_openingVideoGeneration == ticket) _openingVideoGeneration = null;
      if (warmed != null) await _release(warmed.session);
      if (retained != null) await _release(retained!.session);
    }
  }

  Future<void> _swap(int index, bool playWhenReady) async {
    final plan = _standbyPlan!;
    _diary('[Play] 预开切集 from=$_index index=$index', event: 'play.switch');
    final next = _standby!;
    final introSeconds = _standbyIntroSeconds;
    final previous = _player;
    final previousPlan = _plan;
    final volume = previous.state.volume;
    unawaited(saveProgress());
    _preloader.clear();
    final ticket = ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _recovery.reset();
    _resetEpisodeState();
    _playIntent = playWhenReady;
    _requestedStart = 0;
    _resumePosition = introSeconds.toDouble();
    _seekAllowDropUntil = null;
    _index = index;
    _audioDetected = false;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loading = false;
    _detachStandby();
    _player = next;
    _standby = previous;
    _plan = plan;
    _bind();
    _openedIndex = index;
    _acceptErrors = true;
    if (!plan.local && _foreground && _playIntent) {
      _swapStartup = (
        position: next.state.position,
        deadline: DateTime.now().add(const Duration(seconds: 5)),
      );
    }
    _applyIntroNotice(introSeconds);
    final stopping = previous.stop().catchError((Object _) {});
    if (previousPlan != null) unawaited(_release(previousPlan.session));
    danmaku.setPlan(plan);
    _notify();
    _syncDanmaku();
    try {
      await _limitCache(next, false);
      await next.setVolume(volume);
      await _setRate(_rate);
      await stopping;
      await _selectAudio(next, true);
      if (_current(ticket) && _foreground && _playIntent) await next.play();
    } catch (error, stack) {
      if (_current(ticket)) {
        _logOpenFailure('swap', error, stack, plan);
        _queueRecovery('open_exception');
      }
    }
  }

  void _prime() {
    final next = _index + 1;
    if (_closed || !_preloader.ready || next >= detail.episodes.length) {
      return;
    }
    final queue = _queuePlayer;
    if (queue != null) {
      if (_queuedIndex >= 0 ||
          _sleepAtEpisodeEnd ||
          !store.playbackPreferences.autoAdvance ||
          !ready ||
          _openedIndex != _index) {
        return;
      }
      final plan = _preloader.take(
        detail.drama,
        detail.episodes[next],
        quality: _quality,
        online: _online,
      );
      if (plan == null) return;
      final tag = 'ep:$next:${++_queueSequence}';
      final intro = _skipRange.intro;
      _queuedIndex = next;
      _queuedIntroSeconds = _skipRange.introSeconds;
      _queuedPlan = plan;
      _queuedSourceDuration = player.state.duration;
      _queuedTag = tag;
      final limit = DateTime.now().add(const Duration(minutes: 8));
      _queuedDeadline = _exoQueue
          ? PlaybackPreloader.deadlineFor(plan, limit)
          : limit;
      unawaited(
        (queue is IOSMpvQueuePlayer
                ? queue.setNextPlan(plan, tag: tag, start: intro)
                : queue.setNextItem(
                    _mediaUrl(player, plan),
                    headers: plan.headers,
                    tag: tag,
                    start: intro,
                  ))
            .then((_) {
              if (_queuedTag != tag) return;
              final version = queue is IOSMpvQueuePlayer
                  ? ' mpv=${queue.runtimeVersion}'
                  : '';
              _diary(
                '[Play] 下一集已入队 index=$next prefetched_bytes=${plan.prefetchedBytes}$version',
                event: 'play.preload',
              );
            })
            .catchError((Object error) {
              if (_queuedTag == tag) {
                _diary(
                  '[Play] 下一集入队失败 index=$next error=${error.runtimeType}',
                  event: 'play.preload_failed',
                  level: 'warning',
                );
                _queueRetryAt = DateTime.now().add(const Duration(seconds: 30));
                _dropQueuedNext();
              }
            }),
      );
      return;
    }
    final standby = _standby;
    if (standby == null || _standbyIndex >= 0) {
      return;
    }
    _standbyIndex = next;
    final plan = _preloader.take(
      detail.drama,
      detail.episodes[next],
      quality: _quality,
      online: _online,
    );
    if (plan == null) {
      _standbyIndex = -1;
      return;
    }
    _standbyPlan = plan;
    final intro = _skipRange.intro;
    _standbyIntroSeconds = _skipRange.introSeconds;
    unawaited(_open(standby, plan, start: intro));
  }

  void _handleQueueTransition(({String tag, bool auto}) event) {
    if (_closed || _queuedPlan == null || event.tag != _queuedTag) return;
    _commitQueuedTransition(
      index: _queuedIndex,
      playWhenReady: _playIntent,
      auto: event.auto,
    );
  }

  void _commitQueuedTransition({
    required int index,
    required bool playWhenReady,
    required bool auto,
  }) {
    final plan = _queuedPlan;
    if (plan == null || _closed) return;
    if (_exoQueue && _queuedExpired) {
      if (auto) {
        unawaited(_saveProgress(completedDuration: _queuedSourceDuration));
        _openedIndex = -1;
      }
      _dropQueuedNext();
      _diary('[Play] 队列地址过期，重新获取 index=$index', event: 'play.switch');
      unawaited(play(index, playWhenReady: playWhenReady));
      return;
    }
    _diary(
      '[Play] 队列切集 from=$_index index=$index auto=$auto',
      event: 'play.switch',
    );
    final introSeconds = _queuedIntroSeconds;
    _queueRetryAt = DateTime(2000);
    final previousPlan = _plan;
    if (auto) {
      unawaited(_saveProgress(completedDuration: _queuedSourceDuration));
    }
    _queuedPlan = null;
    _queuedIndex = -1;
    _queuedIntroSeconds = 0;
    _queuedTag = '';
    _preloader.clear();
    ++_generation;
    _seekSequence++;
    _seekWatchdog?.cancel();
    _pendingError = false;
    _errorTimer?.cancel();
    _health.reset();
    _recovery.reset();
    _resetEpisodeState();
    _playIntent = playWhenReady;
    _requestedStart = 0;
    _resumePosition = introSeconds.toDouble();
    _seekAllowDropUntil = null;
    _index = index;
    _openedIndex = index;
    _audioDetected = false;
    _error = null;
    _localFailure = false;
    _loginRequired = false;
    _loading = false;
    _plan = plan;
    _acceptErrors = true;
    if (introSeconds > 0) {
      _awaitingQueuedDuration = true;
      _queuedPreviousDuration = _queuedSourceDuration;
    }
    if (_exoQueue && !plan.local && playWhenReady && _visible && _foreground) {
      _switchClock = _queuedAdvanceClock ?? (Stopwatch()..start());
      _queueStartup = QueueStartup(DateTime.now());
    } else {
      _queueStartup = null;
      _switchClock = null;
    }
    _queuedAdvanceClock = null;
    _applyIntroNotice(introSeconds, deferGuard: true);
    if (previousPlan != null) unawaited(_release(previousPlan.session));
    danmaku.setPlan(plan);
    _notify();
    _syncDanmaku();
  }

  void _dropQueuedNext() {
    _queuedAdvanceClock = null;
    final plan = _queuedPlan;
    final hadQueued =
        _queuedIndex >= 0 || plan != null || _queuedTag.isNotEmpty;
    _queuedPlan = null;
    _queuedSourceDuration = Duration.zero;
    _queuedIndex = -1;
    _queuedIntroSeconds = 0;
    _queuedTag = '';
    if (hadQueued) {
      unawaited(_queuePlayer?.clearNextItem().catchError((Object _) {}));
    }
    if (plan != null) unawaited(_release(plan.session));
  }

  Future<void> _open(
    Player standby,
    PlaybackPlan plan, {
    Duration start = Duration.zero,
  }) async {
    bool current() =>
        _usable &&
        identical(_standbyPlan, plan) &&
        identical(_standby, standby);
    _standbyErrors = standby.stream.error.listen((message) {
      if (current() && message.trim().isNotEmpty) _failStandby('player_error');
    });
    try {
      await _configure(standby, plan);
      if (!current()) return;
      await _limitCache(standby, true);
      if (!current()) return;
      await _selectAudio(standby, false);
      if (!current()) return;
      await standby.open(
        Media(
          plan.url,
          httpHeaders: plan.headers,
          start: start > Duration.zero ? start : null,
        ),
        play: false,
      );
    } catch (_) {
      if (current()) _failStandby('open_exception');
      return;
    }
    if (!current()) return;
    final now = DateTime.now();
    _standbyDeadline = PlaybackPreloader.deadlineFor(
      plan,
      now.add(const Duration(minutes: 8)),
    );
    if (!now.isBefore(_standbyDeadline) || standby.state.completed) {
      _failStandby(standby.state.completed ? 'completed' : 'expired');
      return;
    }
    _standbyOpen = true;
    _diary('[Play] 下一集已预开 index=$_standbyIndex', event: 'play.preload');
    _notify();
  }

  void _failStandby(String reason) {
    _diary(
      '[Play] 丢弃下一集预开结果 index=$_standbyIndex reason=$reason',
      event: 'play.preload_failed',
      level: 'warning',
    );
    _queueRetryAt = DateTime.now().add(const Duration(seconds: 30));
    _dropStandby();
    _notify();
  }

  void _detachStandby() {
    _cancelStandbyIdle();
    unawaited(_standbyErrors?.cancel());
    _standbyErrors = null;
    _standbyPlan = null;
    _standbyIndex = -1;
    _standbyIntroSeconds = 0;
    _standbyOpen = false;
  }

  void _dropStandby() {
    final plan = _standbyPlan;
    _detachStandby();
    if (plan == null) return;
    unawaited(_standby?.stop().catchError((Object _) {}));
    unawaited(_release(plan.session));
  }

  Future<void> _limitCache(Player target, bool limited) async {
    final platform = target.platform;
    if (platform is! NativePlayer) return;
    await platform.setProperty(
      'demuxer-max-bytes',
      '${(limited ? 4 : 32) * 1024 * 1024}',
    );
  }

  Future<void> _sampleResources() async {
    final generation = _generation;
    final speed = await networkSpeed().timeout(
      const Duration(seconds: 2),
      onTimeout: () => null,
    );
    if (!_current(generation) ||
        store.locked ||
        incognito ||
        !_shouldMonitorHealth) {
      return;
    }
    final backend = player.platform;
    int? dropped;
    try {
      if (backend is NativePlayer) {
        dropped = int.tryParse(
          await backend
              .getProperty('frame-drop-count')
              .timeout(const Duration(seconds: 1)),
        );
      } else if (backend is AndroidExoPlayer) {
        final info = await backend.videoDiagnostics().timeout(
          const Duration(seconds: 1),
        );
        dropped = (info?['droppedFrames'] as num?)?.toInt();
      }
    } catch (_) {
      dropped = null;
    }
    if (!_current(generation) ||
        store.locked ||
        incognito ||
        !_shouldMonitorHealth) {
      return;
    }
    await RuntimeDiagnostics.instance.sample(
      speed: speed,
      droppedFrames: dropped,
    );
  }

  Future<int?> networkSpeed() async {
    final platform = player.platform;
    if (_closed || local) return null;
    if (platform is! NativePlayer && platform is! SeamlessQueuePlayer) {
      return null;
    }
    if (_speedReading || _loading || !_foreground || !player.state.playing) {
      return _networkSpeed;
    }
    final resumeAt = _speedResumeAt;
    if (resumeAt != null) {
      final progressed =
          player.state.position > resumeAt + const Duration(milliseconds: 500);
      if (!progressed && DateTime.now().isBefore(_speedResumeDeadline!)) {
        return _networkSpeed;
      }
      _speedResumeAt = null;
      _speedResumeDeadline = null;
    }
    if (player.state.buffering) return _networkSpeed;
    _speedReading = true;
    try {
      final int? speed;
      if (platform is SeamlessQueuePlayer) {
        speed = await (platform as SeamlessQueuePlayer)
            .networkSpeedBytesPerSecond();
      } else {
        final value = await (platform as NativePlayer).getProperty(
          'cache-speed',
        );
        speed = double.tryParse(value)?.round();
      }
      if (speed != null) _networkSpeed = speed;
      return _networkSpeed;
    } catch (_) {
      return _networkSpeed;
    } finally {
      _speedReading = false;
    }
  }

  Future<void> _selectAudio(Player target, bool enabled) async {
    final platform = target.platform;
    if (platform is! NativePlayer || (!Platform.isIOS && !Platform.isLinux)) {
      return;
    }
    await platform.setProperty('aid', enabled ? 'auto' : 'no');
  }

  Future<void> _fallbackEngine(String reason) async {
    final create = _nativeFallback;
    if (_closed || _engineFellBack || create == null || _queuePlayer == null) {
      return;
    }
    final ticket = ++_generation;
    _engineFellBack = true;
    _acceptErrors = false;
    _pendingError = false;
    _errorTimer?.cancel();
    final position = currentPosition;
    final plan = _plan;
    final previous = _player;
    _diary('[Play] ExoPlayer 播放失败（$reason），改用 mpv 继续播放');
    _dropQueuedNext();
    _dropStandby();
    final next = create();
    _player = next;
    _bind();
    _notify();
    var failed = false;
    try {
      await next.setVolume(_unmutedVolume);
      if (!_current(ticket)) return;
      if (plan != null) {
        await _configure(next, plan);
        if (!_current(ticket)) return;
        await _limitCache(next, !_engaged);
        if (!_current(ticket)) return;
        await next.open(
          Media(
            _mediaUrl(next, plan),
            httpHeaders: plan.headers,
            start: position > 0
                ? Duration(milliseconds: (position * 1000).round())
                : null,
          ),
          play: _foreground && _playIntent,
        );
        if (!_current(ticket)) return;
        _openedIndex = _index;
        _health.reset();
        await _setRate(_rate);
        if (!_current(ticket)) return;
        _loading = false;
        danmaku.setPlan(plan);
        _syncDanmaku();
      }
    } catch (error, stack) {
      failed = true;
      if (_current(ticket)) {
        _logOpenFailure('engine_fallback', error, stack, plan);
        _acceptErrors = true;
        _syncHealthTimer();
        _queueRecovery('engine_fallback');
      }
    } finally {
      unawaited(previous.dispose().catchError((Object _) {}));
    }
    if (failed || !_current(ticket)) return;
    _acceptErrors = true;
    _notify();
  }

  void start(int index, {double position = 0}) {
    if (!_usable) return;
    final wasEngaged = _engaged;
    _engaged = true;
    if (index != _index ||
        (position - _requestedStart).abs() > .5 ||
        _error != null) {
      unawaited(play(index, position: position));
      return;
    }
    _playIntent = true;
    if (!wasEngaged) unawaited(_limitCache(player, false));
    if (ready) {
      unawaited(player.play());
      if (!wasEngaged && _appliedIntroSeconds > 0) {
        _emitSkipNotice(tr('已跳过片头'));
      }
    }
    _notify();
  }

  Future<void> retry() =>
      play(_index, position: currentPosition, playWhenReady: true);

  Future<void> retryFromStart() => play(_index, applyIntro: false);

  Future<void> switchOnline() {
    _online = true;
    return retry();
  }

  Future<bool> next() async {
    if (!hasNext) return false;
    await play(_index + 1);
    return true;
  }

  Future<bool> previous() async {
    if (!hasPrevious) return false;
    await play(_index - 1);
    return true;
  }

  void togglePlayback() => _setPlaying(!player.state.playing, toggle: true);

  void setPlaying(bool playing) => _setPlaying(playing);

  void _setPlaying(bool playing, {bool toggle = false}) {
    if (!_usable) return;
    if (!ready) {
      if (!toggle && _loading && _error == null && _playIntent != playing) {
        _playIntent = playing;
        _notify();
      }
      return;
    }
    endBoost();
    _playIntent = playing;
    _health.reset();
    if (_playIntent) {
      _cancelStandbyIdle();
      final paused = _takePausedSeconds();
      if (paused >= 5) _diary('[Play] 恢复播放，已暂停 $paused 秒');
      if (!local && paused >= 5) _armResumeWatchdog();
      _holdNetworkSpeed();
    } else {
      _cancelResumeWatchdog();
      _pausedSince = DateTime.now();
      _scheduleStandbyIdle();
    }
    if (_playIntent && player.state.completed) {
      unawaited(play(_index));
      return;
    }
    if (_playIntent && _staleAudio) {
      _staleAudio = false;
      final position = _effectivePosition(player.state.position);
      if (player.state.duration > Duration.zero && position > Duration.zero) {
        final target = player;
        final generation = _generation;
        unawaited(
          target
              .seek(position)
              .then((_) async {
                if (_current(generation) &&
                    _playIntent &&
                    !target.state.playing) {
                  await target.play();
                }
              })
              .catchError((Object _) {}),
        );
      } else {
        unawaited(player.play());
      }
    } else if (toggle) {
      unawaited(player.playOrPause());
    } else {
      unawaited(playing ? player.play() : player.pause());
    }
    if (!_playIntent) unawaited(saveProgress());
    _syncDanmaku();
    _notify();
  }

  int _takePausedSeconds() {
    final since = _pausedSince;
    _pausedSince = null;
    if (since == null) return 0;
    return DateTime.now().difference(since).inSeconds;
  }

  void _armResumeWatchdog() {
    _cancelResumeWatchdog();
    final position = player.state.position;
    _resumeTimer = Timer(const Duration(seconds: 5), () {
      _resumeTimer = null;
      if (_closed || !_playIntent) return;
      final current = player.state.position;
      if (current > position) return;
      if (current != position &&
          _isUnexpectedPositionDrop(current) &&
          current > const Duration(seconds: 1)) {
        return;
      }
      _diary('[Play] 恢复后 5 秒没有进展，重新加载当前集');
      unawaited(_reviveCurrent());
    });
  }

  void _cancelResumeWatchdog() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
  }

  Future<void> _reviveCurrent() =>
      _reopen(Duration(milliseconds: (_resumePosition * 1000).round()));

  Future<void> _reopen(Duration target) async {
    final position = target.inMilliseconds / 1000;
    _resumePosition = position;
    _seekAllowDropUntil = null;
    final plan = _plan;
    if (plan == null || plan.local || plan.url.isEmpty) {
      if (!local) await play(_index, position: position);
      return;
    }
    try {
      _health.reset();
      _staleAudio = false;
      await player.open(
        Media(
          _mediaUrl(player, plan),
          httpHeaders: plan.headers,
          start: position > 0
              ? Duration(milliseconds: (position * 1000).round())
              : null,
          extras: {'tag': 'ep:$_index:${++_queueSequence}'},
        ),
        play: _foreground && _playIntent,
      );
      _dropQueuedNext();
      _openedIndex = _index;
    } catch (_) {
      if (_closed) return;
      await play(_index, position: position);
    }
  }

  void _scheduleStandbyIdle() {
    _cancelStandbyIdle();
    if (_standby == null) return;
    _standbyIdleTimer = Timer(const Duration(minutes: 1), () {
      _standbyIdleTimer = null;
      if (_closed || _playIntent || _standbyIndex < 0) return;
      _dropStandby();
    });
  }

  void _cancelStandbyIdle() {
    _standbyIdleTimer?.cancel();
    _standbyIdleTimer = null;
  }

  Future<bool> seekTo(Duration target) async {
    if (!_usable || !ready) return false;
    _appliedIntroSeconds = 0;
    _awaitingQueuedDuration = false;
    final trigger = outroTriggerSeconds(
      introSeconds: _skipRange.introSeconds,
      outroSeconds: _skipRange.outroSeconds,
      durationSeconds: player.state.duration.inSeconds,
    );
    if (trigger != null) {
      final targetSec = target.inMilliseconds / 1000.0;
      if (targetSec >= trigger) {
        _outroArmed = false;
        _outroSuppressedBySeek = true;
      } else if (targetSec < trigger - 1) {
        _outroSuppressedBySeek = false;
        _outroArmed = true;
        _outroSkipped = false;
      }
    }
    _cancelResumeWatchdog();
    _swapStartup = null;
    _queueStartup = null;
    _switchClock = null;
    final ticket = ++_seekSequence;
    final generation = _generation;
    final previousResume = _resumePosition;
    _resumePosition = target.inMilliseconds / 1000;
    _seekAllowDropUntil = DateTime.now().add(const Duration(seconds: 3));
    danmaku.beginSeek();
    var succeeded = false;
    try {
      await player.seek(target);
      succeeded = true;
    } catch (error) {
      if (!_closed && ticket == _seekSequence && generation == _generation) {
        _resumePosition = previousResume;
        _seekAllowDropUntil = null;
      }
      _diary(
        '[Play] 跳转失败 目标=${target.inSeconds}s error=${error.runtimeType}',
        event: 'play.seek_failed',
        level: 'error',
      );
    } finally {
      if (!_closed && ticket == _seekSequence && generation == _generation) {
        danmaku.endSeek(succeeded ? target : player.state.position);
      }
    }
    if (succeeded && ticket == _seekSequence) _watchSeek(target);
    return succeeded;
  }

  void _watchSeek(Duration target) {
    _seekWatchdog?.cancel();
    final ticket = _seekSequence;
    Duration? settled;
    _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
      if (!_seekWatchStillValid(ticket)) return;
      settled = player.state.position;
      _seekWatchdog = Timer(const Duration(milliseconds: 2500), () {
        _seekWatchdog = null;
        if (!_seekWatchStillValid(ticket)) return;
        final position = player.state.position;
        if ((position - target).abs() <= const Duration(seconds: 2)) return;
        if (position > settled! + const Duration(milliseconds: 800)) return;
        _diary(
          '[Play] 跳转未生效 目标=${target.inSeconds}s '
          '位置=${position.inSeconds}s，重新打开当前线路',
        );
        unawaited(_reopen(target));
      });
    });
  }

  bool _seekWatchStillValid(int ticket) =>
      !_closed &&
      ticket == _seekSequence &&
      _playIntent &&
      _foreground &&
      !_loading &&
      _error == null;

  Duration? seekBy(int seconds) {
    final duration = player.state.duration;
    if (!ready || duration <= Duration.zero) return null;
    final base = _effectivePosition(player.state.position);
    final target = Duration(
      milliseconds: (base.inMilliseconds + seconds * 1000).clamp(
        0,
        duration.inMilliseconds,
      ),
    );
    unawaited(seekTo(target));
    return target;
  }

  Future<void> _setRate(double value) {
    _rates = _rates
        .catchError((Object _) {})
        .then((_) => player.setRate(value));
    return _rates.catchError((Object _) {});
  }

  void beginBoost() {
    if (!ready || _boostTimer != null || _boosting) return;
    _boostTimer = Timer(const Duration(milliseconds: 350), () {
      _boostTimer = null;
      if (_closed ||
          !ready ||
          !player.state.playing ||
          player.state.completed) {
        return;
      }
      _boosting = true;
      unawaited(_setRate(_rate));
      _notify();
    });
  }

  void holdBoost() {
    if (!_usable || _boosting) return;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = true;
    unawaited(_setRate(_rate));
    _notify();
  }

  void setBoostLocked(bool locked) {
    if (_boostLocked == locked) return;
    if (locked) {
      holdBoost();
      _boostLocked = true;
      _notify();
    } else {
      _boostLocked = false;
      endBoost();
      _notify();
    }
  }

  void setLocked(bool locked) {
    if (_locked == locked) return;
    _locked = locked;
    _notify();
  }

  bool endBoost() {
    if (_boostLocked) return false;
    final boosted = _boosting;
    _boostTimer?.cancel();
    _boostTimer = null;
    _boosting = false;
    if (boosted) {
      unawaited(_setRate(_speed));
      _notify();
    }
    return boosted;
  }

  void setVolume(double value) {
    final volume = value.clamp(0.0, 100.0);
    if (volume > 0) {
      _unmutedVolume = volume;
      _volumeTimer?.cancel();
      _volumeTimer = Timer(const Duration(milliseconds: 500), _saveVolume);
    }
    _applyVolume(volume);
  }

  void _saveVolume() {
    _volumeTimer = null;
    unawaited(store.setPlayerVolume(_unmutedVolume).catchError((Object _) {}));
  }

  void _applyVolume(double volume) {
    if (!player.state.playing) _staleAudio = true;
    unawaited(player.setVolume(volume));
  }

  double changeVolume(double delta) {
    final volume = (player.state.volume + delta).clamp(0.0, 100.0);
    setVolume(volume);
    return volume;
  }

  double toggleMute() {
    final current = player.state.volume;
    if (current > 0) _unmutedVolume = current;
    final target = current > 0 ? 0.0 : _unmutedVolume;
    _applyVolume(target);
    return target;
  }

  Future<void> _savePreferences(PlaybackPreferences preferences) async {
    if (!_usable) throw StateError(tr('当前用户已变更'));
    await store.setPlaybackPreferences(preferences);
    if (!_usable) throw StateError(tr('当前用户已变更'));
  }

  Future<void> setSpeed(double value) async {
    if (value == _speed) return;
    await _savePreferences(_preferences.copyWith(speed: value));
    _speed = value;
    _notify();
    if (!_boosting) await _setRate(value);
  }

  Future<void> setVideoFit(VideoFit value) async {
    if (value == _videoFit) return;
    final previous = _videoFit;
    _videoFit = value;
    _notify();
    try {
      await _savePreferences(_preferences);
    } catch (_) {
      if (_videoFit == value) {
        _videoFit = previous;
        _notify();
      }
      rethrow;
    }
  }

  Future<void> setQuality(int value) async {
    if (value == _quality) return;
    await _savePreferences(_preferences.copyWith(quality: value));
    _quality = value;
    _preloader.clear();
    if (_plan?.local == true) {
      _dropStandby();
      _dropQueuedNext();
      _notify();
      return;
    }
    _notify();
    await play(
      _index,
      position: currentPosition,
      playWhenReady: _error != null || player.state.playing,
    );
  }

  Future<void> toggleDanmaku() async {
    if (!danmakuSupported) return;
    final enabled = !_danmakuEnabled;
    await _savePreferences(_preferences.copyWith(danmaku: enabled));
    _danmakuEnabled = enabled;
    danmaku.setEnabled(enabled);
    _syncDanmaku();
    _notify();
  }

  Future<void> setDanmakuScale(double value) async {
    final scale = value.clamp(danmakuScaleMin, danmakuScaleMax);
    await _savePreferences(_preferences.copyWith(danmakuScale: scale));
    _notify();
  }

  Future<void> setDanmakuColor(int value) async {
    await _savePreferences(_preferences.copyWith(danmakuColor: value));
    _notify();
  }

  Future<void> setDanmakuOpacity(double value) async {
    final opacity = value.clamp(.1, 1.0);
    await _savePreferences(_preferences.copyWith(danmakuOpacity: opacity));
    _notify();
  }

  Future<void> setDanmakuBold(bool value) async {
    await _savePreferences(_preferences.copyWith(danmakuBold: value));
    _notify();
  }

  Future<void> setDanmakuStroke(double value) async {
    final stroke = value.clamp(danmakuStrokeMin, danmakuStrokeMax);
    await _savePreferences(_preferences.copyWith(danmakuStroke: stroke));
    _notify();
  }

  Future<void> setDanmakuShadow(double value) async {
    final shadow = value.clamp(danmakuShadowMin, danmakuShadowMax);
    await _savePreferences(_preferences.copyWith(danmakuShadow: shadow));
    _notify();
  }

  Future<void> setDanmakuSpeed(double value) async {
    final speed = value.clamp(danmakuSpeedMin, danmakuSpeedMax);
    await _savePreferences(_preferences.copyWith(danmakuSpeed: speed));
    _notify();
  }

  Future<void> setDanmakuCoverage(DanmakuCoverage value) async {
    await _savePreferences(_preferences.copyWith(danmakuCoverage: value));
    _notify();
  }

  Future<void> setDanmakuMerge(DanmakuMerge value) async {
    await _savePreferences(_preferences.copyWith(danmakuMerge: value));
    _notify();
  }

  Future<void> setDanmakuWords(List<String> words) async {
    final normalized = normalizeDanmakuWords(words);
    await _savePreferences(_preferences.copyWith(danmakuWords: normalized));
    _notify();
  }

  Future<void> setDanmakuBlockEnabled(bool enabled) async {
    await _savePreferences(_preferences.copyWith(danmakuBlockEnabled: enabled));
    _notify();
  }

  Future<void> setBackgroundPlayback(bool value) async {
    if (value == _backgroundPlayback) return;
    await _savePreferences(_preferences.copyWith(backgroundPlayback: value));
    _notify();
  }

  Future<void> setKeepPlayingOnExit(bool value) async {
    if (value == keepPlayingOnExit) return;
    await _savePreferences(_preferences.copyWith(keepPlayingOnExit: value));
    _notify();
  }

  void setDocked(bool docked) {
    if (_closed || _docked == docked) return;
    _docked = docked;
    _syncVideoVisibility();
    _sync();
  }

  void setForeground(bool visible) {
    if (_closed) return;
    _setVisible(visible);
    final foreground = visible || _backgroundPlayback;
    if (_foreground == foreground) return;
    _diary(foreground ? '[Play] 应用回到前台' : '[Play] 应用不可见，暂停播放');
    _foreground = foreground;
    _health.reset();
    _sync();
    if (!foreground) {
      endBoost();
      _playIntent = false;
      _pausedSince = DateTime.now();
      _cancelResumeWatchdog();
      _cancelStandbyIdle();
      _dropStandby();
      _dropQueuedNext();
      _preloader.clear();
      unawaited(player.pause());
      unawaited(saveProgress());
      _notify();
    } else {
      _syncHealthTimer();
      _holdNetworkSpeed();
      if (_pendingError) _queueRecovery('foreground_pending_error');
    }
  }

  void _setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) {
      _queueStartup = null;
      _switchClock = null;
    }
    if (!visible && _backgroundPlayback) {
      _diary('[Play] 应用不可见，后台继续播放');
    }
    if (!Platform.isIOS) return;
    if (visible) {
      _dropStandby();
      _preloader.clear();
    }
    _syncVideoVisibility();
  }

  void _syncVideoVisibility() {
    if (!Platform.isIOS) return;
    for (final target in [_player, ?_standby]) {
      final platform = target.platform;
      if (platform is! NativePlayer) continue;
      unawaited(
        platform
            .setProperty('vid', _videoHidden ? 'no' : 'auto')
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> saveProgress({bool quiet = false}) =>
      _saveProgress(quiet: quiet);

  Future<void> _saveProgress({
    bool quiet = false,
    Duration? completedDuration,
    double? interruptedAt,
  }) async {
    if (!_engaged ||
        _openedIndex < 0 ||
        incognito ||
        store.profileEpoch != _epoch) {
      return;
    }
    final progress =
        completedDuration ?? _effectivePosition(player.state.position);
    final total = completedDuration ?? player.state.duration;
    final position = interruptedAt ?? progress.inMilliseconds / 1000;
    final duration = total.inMilliseconds / 1000;
    if (position < .1) return;
    final key = '${detail.drama.id}:$_openedIndex:$position:$duration';
    final pending = _pendingProgress;
    if (pending != null && pending.key == key && (quiet || !pending.quiet)) {
      return pending.write;
    }
    if (pending == null &&
        _savedProgressKey == key &&
        _saveWarning == null &&
        (quiet || !_savedQuietly)) {
      return;
    }
    final entry = WatchEntry(
      drama: repository.catalogUpdates.current(detail.drama),
      episode: detail.episodes[_openedIndex].number,
      position: position,
      duration: duration,
      updatedAt: DateTime.now(),
    );
    final write = _writeProgress(entry, key, quiet);
    _pendingProgress = (key: key, quiet: quiet, write: write);
    try {
      await write;
    } finally {
      if (identical(_pendingProgress?.write, write)) _pendingProgress = null;
    }
  }

  Future<void> _writeProgress(WatchEntry entry, String key, bool quiet) async {
    try {
      await store.saveWatch(entry, quiet: quiet);
      _savedProgressKey = key;
      _savedQuietly = quiet;
      if (_saveWarning != null) {
        _saveWarning = null;
        _notify();
      }
    } catch (_) {
      if (_saveWarning == null) {
        _saveWarning = tr('观看进度尚未保存，请检查存储空间后重试。');
        _notify();
      }
    }
  }

  @override
  void dispose() {
    if (_disposal != null) return;
    _disposal = _disposeSession();
    unawaited(_disposal);
    super.dispose();
  }

  Future<void> _disposeForAppExit() {
    dispose();
    return _disposal!;
  }

  Future<void> _disposeSession() async {
    final progress = saveProgress();
    _closed = true;
    _releasePlaybackScope();
    skipNotice.dispose();
    _generation++;
    store.removeListener(_accessChanged);
    store.removeListener(_syncDanmakuOptions);
    store.removeListener(_syncMedia);
    MediaControls.instance.release(this);
    _saveTimer?.cancel();
    _saveTimer = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _errorTimer?.cancel();
    _boostTimer?.cancel();
    _stallTimer?.cancel();
    _seekWatchdog?.cancel();
    _volumeTimer?.cancel();
    _sleepTimer?.cancel();
    _resumeTimer?.cancel();
    if (_volumeTimer != null) _saveVolume();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    for (final subscription in _mpvLogSubscriptions) {
      unawaited(subscription.cancel());
    }
    danmaku.dispose();
    _preloader.dispose();
    final session = _plan?.session ?? '';
    unawaited(_release(session));
    final standbyPlan = _standbyPlan;
    _detachStandby();
    if (standbyPlan != null) unawaited(_release(standbyPlan.session));
    final queuedPlan = _queuedPlan;
    if (queuedPlan != null) unawaited(_release(queuedPlan.session));
    final standby = _standby;
    unawaited(_loader.close().catchError((Object _) {}));
    try {
      await _operations.catchError((Object _) {});
      await _rates.catchError((Object _) {});
      try {
        await player.dispose().catchError((Object _) {});
      } finally {
        await standby?.dispose().catchError((Object _) {});
      }
      await progress.catchError((Object _) {});
    } finally {
      if (Platform.isMacOS || Platform.isLinux) {
        _exitTrackedSessions.remove(this);
      }
    }
  }
}
