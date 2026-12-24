import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../media_controls.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../theme/motion.dart';
import '../widgets/motion/motion_widgets.dart';
import 'playback_sheets.dart';
import 'player_surface.dart' show formatClock;

bool get castSupported => !Platform.isIOS;

Future<void> startCast(BuildContext context, PlaybackSession session) async {
  session.pause();
  final navigator = Navigator.of(context);
  CastDevice? picked;
  await showPlayerSheet(
    context,
    (context) => _CastDevices(
      repository: session.repository,
      onPick: (device) {
        picked = device;
        Navigator.pop(context);
      },
    ),
  );
  final device = picked;
  if (device == null || !navigator.mounted) return;
  final result = await navigator.push<(int, double)>(
    MaterialPageRoute(
      builder: (_) => CastPage(session: session, device: device),
    ),
  );
  if (result == null) return;
  final (index, position) = result;
  if (index != session.index ||
      (position - session.currentPosition).abs() > 2) {
    unawaited(session.play(index, position: position, playWhenReady: false));
  }
}

class _CastDevices extends StatefulWidget {
  const _CastDevices({required this.repository, required this.onPick});
  final AppRepository repository;
  final ValueChanged<CastDevice> onPick;

  @override
  State<_CastDevices> createState() => _CastDevicesState();
}

class _CastDevicesState extends State<_CastDevices> {
  List<CastDevice> _devices = const [];
  bool _searching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  Future<void> _search() async {
    if (_searching) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final devices = await widget.repository.castDevices();
      if (mounted) setState(() => _devices = devices);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
    if (mounted) setState(() => _searching = false);
  }

  Widget _message(String text) => Center(
    key: ValueKey(text),
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SheetHeader(
        children: [
          Expanded(child: Text(tr('选择投屏设备'), style: sheetTitle)),
          IconButton(
            onPressed: _searching ? null : _search,
            icon: SpinningIcon(
              spinning: _searching,
              icon: Icons.refresh_rounded,
            ),
            tooltip: tr('重新搜索'),
          ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
            tooltip: tr('关闭'),
          ),
        ],
      ),
      Expanded(
        child: FadeSwitcher(
          child: _searching
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? _message(_error!)
              : _devices.isEmpty
              ? _message(
                  tr('没有找到可投屏的设备。\n请确认电视或盒子已开机，并且和本机连着同一个 Wi-Fi，然后重新搜索。'),
                )
              : ListView(
                  children: [
                    for (final device in _devices)
                      ListTile(
                        leading: const Icon(Icons.tv_rounded),
                        title: Text(device.name),
                        onTap: () => widget.onPick(device),
                      ),
                  ],
                ),
        ),
      ),
    ],
  );
}

class CastPage extends StatefulWidget {
  const CastPage({super.key, required this.session, required this.device});
  final PlaybackSession session;
  final CastDevice device;

  @override
  State<CastPage> createState() => _CastPageState();
}

class _CastPageState extends State<CastPage> {
  late int _index = widget.session.index;
  Timer? _timer;
  Future<void> _pending = Future.value();
  String _state = 'loading';
  String? _error;
  double? _drag;
  double _position = 0;
  double _duration = 0;
  int _ticks = 0;
  int _failures = 0;
  bool _busy = false;
  bool _started = false;
  bool _played = false;
  bool _polling = false;
  bool _leaving = false;
  bool _intent = true;

  PlaybackSession get _session => widget.session;
  List<Episode> get _episodes => _session.detail.episodes;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    _play(_index, position: _session.currentPosition);
  }

  @override
  void dispose() {
    _timer?.cancel();
    MediaControls.instance.release(this);
    if (!_leaving) {
      unawaited(
        _session.repository.castControl('stop').catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  void _play(int index, {double position = 0}) {
    if (_busy || _leaving) return;
    setState(() {
      _busy = true;
      _started = false;
      _played = false;
      _error = null;
      _index = index;
      _position = position;
      _duration = 0;
      _state = 'loading';
      _intent = true;
    });
    _syncMedia();
    _pending = () async {
      try {
        await _session.repository.castPlay(
          widget.device,
          _session.detail.drama,
          _episodes[index],
          quality: _session.quality,
          position: position,
        );
        _started = true;
      } catch (error) {
        _error = '$error';
      }
      _busy = false;
      if (mounted) {
        setState(() {});
        _syncMedia();
      }
    }();
  }

  void _syncMedia() {
    final episode = _episodes[_index];
    MediaControls.instance.update(
      this,
      MediaState(
        title: _session.detail.drama.title,
        subtitle: '${episode.title} · ${widget.device.name}',
        artwork: _session.repository.knownCover(_session.detail.drama) ?? '',
        active: _intent && !_leaving && (_busy || _started),
        playing: !_busy && _state == 'playing',
        position: Duration(milliseconds: (_position * 1000).round()),
        duration: Duration(milliseconds: (_duration * 1000).round()),
        rate: 1,
        hasPrevious: _index > 0,
        hasNext: _index + 1 < _episodes.length,
        remote: true,
      ),
      _mediaCommand,
    );
  }

  void _mediaCommand(MediaCommand command, Duration? position) {
    if (!mounted || !_started || _busy || _leaving) return;
    switch (command) {
      case MediaCommand.play:
        _setPlaying(true);
      case MediaCommand.pause:
        _setPlaying(false);
      case MediaCommand.toggle:
        _setPlaying(_state != 'playing');
      case MediaCommand.next:
        if (_index + 1 < _episodes.length) _play(_index + 1);
      case MediaCommand.previous:
        if (_index > 0) _play(_index - 1);
      case MediaCommand.seek:
        if (position == null || _duration <= 0) return;
        setState(() => _position = position.inMilliseconds / 1000);
        unawaited(_control('seek', position: _position));
    }
  }

  void _setPlaying(bool playing) {
    _intent = playing;
    _syncMedia();
    unawaited(_control(playing ? 'resume' : 'pause'));
  }

  Future<void> _poll() async {
    if (!_started || _busy || _polling || _leaving) return;
    _polling = true;
    try {
      final status = await _session.repository.castStatus();
      if (!mounted || _busy || _leaving) return;
      _failures = 0;
      var ended = false;
      if (status.state == 'playing' || status.state == 'paused') {
        _played = true;
        if (status.state == 'playing' && _state != 'playing') _intent = true;
        _position = status.position;
        if (status.duration > 0) _duration = status.duration;
        if (++_ticks % 5 == 0) _save();
      } else if (status.state == 'stopped' && _played) {
        _played = false;
        ended = _duration > 0 && _position >= _duration - 5;
        if (ended) _position = _duration;
        _save();
      }
      setState(() {
        _state = status.state;
        _error = null;
      });
      if (ended && _index + 1 < _episodes.length) {
        _play(_index + 1);
      } else {
        if (ended) _intent = false;
        _syncMedia();
      }
    } catch (error) {
      if (mounted && !_busy && ++_failures >= 3) {
        setState(() => _error = '$error');
      }
    } finally {
      _polling = false;
    }
  }

  void _save() {
    if (_position < .1) return;
    unawaited(
      _session.store
          .saveWatch(
            WatchEntry(
              drama: _session.repository.catalogUpdates.current(
                _session.detail.drama,
              ),
              episode: _episodes[_index].number,
              position: _position,
              duration: _duration,
              updatedAt: DateTime.now(),
            ),
            quiet: true,
          )
          .catchError((Object _) {}),
    );
  }

  Future<void> _control(String command, {double position = 0}) async {
    try {
      await _session.repository.castControl(command, position: position);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _exit() async {
    if (_leaving) return;
    setState(() => _leaving = true);
    _timer?.cancel();
    _save();
    final navigator = Navigator.of(context);
    await _pending;
    try {
      await _session.repository.castControl('stop');
    } catch (_) {}
    if (mounted) navigator.pop((_index, _position));
  }

  String get _label {
    if (_leaving) return tr('正在结束投屏…');
    if (_busy) return tr('正在连接「{0}」…', [widget.device.name]);
    if (!_started) return tr('投屏没有成功');
    return switch (_state) {
      'playing' => tr('正在播放'),
      'paused' => tr('已暂停'),
      'loading' => tr('电视正在加载…'),
      _ => tr('已停止'),
    };
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: playerTheme(context),
    child: Builder(
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        final active = _started && !_busy && !_leaving;
        final retry = !_started && !_busy;
        final playing = _state == 'playing';
        final label = _label;
        final castIcon = active
            ? Icons.cast_connected_rounded
            : Icons.cast_rounded;
        final controlIcon = retry
            ? Icons.refresh_rounded
            : playing
            ? Icons.pause_rounded
            : Icons.play_arrow_rounded;
        final seekable = active && _duration > 0;
        final max = _duration > 0 ? _duration : 1.0;
        final shown = (_drag ?? _position).clamp(0.0, max);
        final muted = TextStyle(fontSize: 13, color: colors.onSurfaceVariant);
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_exit());
          },
          child: Scaffold(
            appBar: AppBar(
              leading: BackButton(onPressed: _exit),
              title: Text(tr('投屏')),
            ),
            body: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(
                      spacing: 12,
                      children: [
                        ToggleIconSwitcher(
                          child: Icon(
                            castIcon,
                            key: ValueKey(castIcon),
                            size: 56,
                            color: colors.primary,
                          ),
                        ),
                        Text(
                          widget.device.name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '${_session.detail.drama.title} · ${_episodes[_index].title}',
                          textAlign: TextAlign.center,
                        ),
                        FadeSwitcher(
                          duration: Motion.short,
                          alignment: Alignment.topCenter,
                          child: Column(
                            key: ValueKey((label, _error)),
                            mainAxisSize: MainAxisSize.min,
                            spacing: 12,
                            children: [
                              Text(label, style: muted),
                              if (_error case final error?)
                                Text(
                                  error,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: colors.error),
                                ),
                            ],
                          ),
                        ),
                        Slider(
                          value: shown,
                          max: max,
                          onChanged: seekable
                              ? (value) => setState(() => _drag = value)
                              : null,
                          onChangeEnd: (value) {
                            setState(() {
                              _drag = null;
                              _position = value;
                            });
                            unawaited(_control('seek', position: value));
                          },
                        ),
                        Text(
                          '${formatClock(Duration(milliseconds: (shown * 1000).round()))} / ${formatClock(Duration(milliseconds: (_duration * 1000).round()))}',
                          style: muted.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 16,
                          children: [
                            IconButton(
                              onPressed: !_busy && !_leaving && _index > 0
                                  ? () => _play(_index - 1)
                                  : null,
                              icon: const Icon(Icons.skip_previous_rounded),
                              iconSize: 32,
                              tooltip: tr('上一集'),
                            ),
                            IconButton.filled(
                              onPressed: active
                                  ? () => _setPlaying(!playing)
                                  : retry && !_leaving
                                  ? () => _play(_index, position: _position)
                                  : null,
                              icon: ToggleIconSwitcher(
                                child: Icon(
                                  controlIcon,
                                  key: ValueKey(controlIcon),
                                ),
                              ),
                              iconSize: 40,
                              tooltip: retry
                                  ? tr('重试')
                                  : playing
                                  ? tr('暂停')
                                  : tr('播放'),
                            ),
                            IconButton(
                              onPressed:
                                  !_busy &&
                                      !_leaving &&
                                      _index + 1 < _episodes.length
                                  ? () => _play(_index + 1)
                                  : null,
                              icon: const Icon(Icons.skip_next_rounded),
                              iconSize: 32,
                              tooltip: tr('下一集'),
                            ),
                          ],
                        ),
                        FilledButton.tonal(
                          onPressed: _leaving ? null : _exit,
                          child: Text(tr('结束投屏')),
                        ),
                        Text(
                          Platform.isAndroid
                              ? tr(
                                  '投屏期间可以切到后台或熄屏，但不要从最近任务里划掉应用：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。',
                                )
                              : tr('投屏期间请保持应用运行：视频要经本机转给电视，自动下一集和观看进度也靠应用运行。'),
                          textAlign: TextAlign.center,
                          style: muted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
