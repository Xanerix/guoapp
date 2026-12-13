const dramaSkipMaxSeconds = 3600;
const dramaSkipMinContentSeconds = 10;
const dramaSkipIntroTailGuardSeconds = 5;
const dramaSkipMaxEntries = 500;

int _readSkipSeconds(Object? value) {
  if (value is num && value.isFinite) {
    return value.round().clamp(0, dramaSkipMaxSeconds);
  }
  return 0;
}

class DramaSkipRange {
  const DramaSkipRange({this.introSeconds = 0, this.outroSeconds = 0});

  static const none = DramaSkipRange();

  final int introSeconds;
  final int outroSeconds;

  bool get isEmpty => introSeconds <= 0 && outroSeconds <= 0;
  bool get enabled => !isEmpty;

  Duration get intro => Duration(seconds: introSeconds);
  Duration get outro => Duration(seconds: outroSeconds);

  DramaSkipRange normalized() => DramaSkipRange(
    introSeconds: introSeconds.clamp(0, dramaSkipMaxSeconds),
    outroSeconds: outroSeconds.clamp(0, dramaSkipMaxSeconds),
  );

  DramaSkipRange copyWith({int? introSeconds, int? outroSeconds}) =>
      DramaSkipRange(
        introSeconds: (introSeconds ?? this.introSeconds).clamp(
          0,
          dramaSkipMaxSeconds,
        ),
        outroSeconds: (outroSeconds ?? this.outroSeconds).clamp(
          0,
          dramaSkipMaxSeconds,
        ),
      );

  Map<String, int> toJson() => {'intro': introSeconds, 'outro': outroSeconds};

  factory DramaSkipRange.fromJson(Map<String, dynamic> json) => DramaSkipRange(
    introSeconds: _readSkipSeconds(json['intro']),
    outroSeconds: _readSkipSeconds(json['outro']),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DramaSkipRange &&
          other.introSeconds == introSeconds &&
          other.outroSeconds == outroSeconds;

  @override
  int get hashCode => Object.hash(introSeconds, outroSeconds);
}

int effectiveIntroSeconds({
  required int introSeconds,
  required int durationSeconds,
}) {
  if (introSeconds <= 0) return 0;
  if (durationSeconds > 0 &&
      introSeconds >= durationSeconds - dramaSkipIntroTailGuardSeconds) {
    return 0;
  }
  return introSeconds.clamp(0, dramaSkipMaxSeconds);
}

int? outroTriggerSeconds({
  required int introSeconds,
  required int outroSeconds,
  required int durationSeconds,
}) {
  if (outroSeconds <= 0 || durationSeconds <= 0) return null;
  final intro = effectiveIntroSeconds(
    introSeconds: introSeconds,
    durationSeconds: durationSeconds,
  );
  final trigger = durationSeconds - outroSeconds;
  if (trigger <= intro + dramaSkipMinContentSeconds ||
      trigger <= dramaSkipIntroTailGuardSeconds) {
    return null;
  }
  return trigger;
}

String formatSkipClock(int seconds) {
  if (seconds <= 0) return '00:00';
  String two(int value) => value.toString().padLeft(2, '0');
  final clock = '${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  return seconds >= 3600 ? '${seconds ~/ 3600}:$clock' : clock;
}
