import 'dart:math';

import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/return_code.dart';

import 'app_language.dart';
import 'core_bridge.dart';

class MediaProbe {
  MediaProbe(this.raw);
  final Map<String, dynamic> raw;
  List<Map<String, dynamic>> get streams => (raw['streams'] as List? ?? [])
      .whereType<Map>()
      .map((s) => Map<String, dynamic>.from(s))
      .toList();
  Map<String, dynamic> get video =>
      streams.firstWhere((s) => s['codec_type'] == 'video', orElse: () => {});
  double get duration =>
      double.tryParse('${(raw['format'] as Map?)?['duration']}') ?? 0;
  String get videoCodec => video['codec_name'] as String? ?? '';
  String get audioCodec =>
      streams.firstWhere(
            (s) => s['codec_type'] == 'audio',
            orElse: () => {},
          )['codec_name']
          as String? ??
      '';
}

abstract class MediaExecutor {
  Future<MediaProbe> probe(String file);
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  });
  Future<void> cancel();
}

class FFmpegExecutor implements MediaExecutor {
  static final _configured = _configureHistory();

  static Future<void> _configureHistory() async {
    try {
      if ((await FFmpegKitConfig.getSessionHistorySize() ?? 0) < 100) {
        await FFmpegKitConfig.setSessionHistorySize(100);
      }
    } catch (_) {}
  }

  int? _session;
  bool _cancelled = false;

  @override
  Future<MediaProbe> probe(String file) async {
    await _configured;
    final session = await FFprobeKit.getMediaInformationFromCommandArguments([
      '-v',
      'error',
      '-hide_banner',
      '-print_format',
      'json',
      '-show_format',
      '-show_streams',
      '-protocol_whitelist',
      'file,crypto,data',
      '-i',
      file,
    ]);
    final data = session.getMediaInformation()?.getAllProperties();
    if (data == null) throw AppFailure(tr('无法读取本地视频信息，请检查文件完整性。'));
    return MediaProbe(Map<String, dynamic>.from(data));
  }

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {
    _cancelled = false;
    await _configured;
    final session = await FFmpegSession.create(
      [
        '-hide_banner',
        '-loglevel',
        'error',
        '-nostdin',
        '-y',
        '-protocol_whitelist',
        'file,crypto,data',
        ...arguments,
      ],
      null,
      null,
      duration > 0 && progress != null
          ? (statistics) =>
                progress((statistics.getTime() / 1000 / duration).clamp(0, 1))
          : null,
    );
    if (_cancelled) throw AppFailure(tr('已取消本地媒体处理'));
    _session = session.getSessionId();
    try {
      await FFmpegKitConfig.ffmpegExecute(session);
      final ReturnCode? code;
      try {
        code = await session.getReturnCode();
      } catch (_) {
        throw AppFailure(tr('无法读取媒体处理结果，原分集已保留。'));
      }
      if (_cancelled || ReturnCode.isCancel(code)) {
        throw AppFailure(tr('已取消本地媒体处理'));
      }
      if (!ReturnCode.isSuccess(code)) {
        throw AppFailure(tr('本地媒体处理失败（{0}），原分集已保留。', [code?.getValue() ?? -1]));
      }
    } finally {
      _session = null;
    }
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    if (_session != null) await FFmpegKit.cancel(_session);
  }
}

void verifyMediaDuration(MediaProbe probe, double expected) {
  if (probe.videoCodec.isEmpty && probe.audioCodec.isEmpty ||
      !probe.duration.isFinite ||
      probe.duration <= 0 ||
      expected > 0 &&
          (probe.duration - expected).abs() > max(2, expected * .02)) {
    throw AppFailure(tr('生成的文件时长或音视频轨不完整，原分集已保留。'));
  }
}
