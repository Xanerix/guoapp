enum HeaderStyle { solid, frostedGradient }

const headerOpacityMin = 0.2;
const headerOpacityMax = 1.0;
const headerDefaultOpacity = 0.78;

class HeaderPreferences {
  const HeaderPreferences({
    this.style = HeaderStyle.frostedGradient,
    this.opacity = headerDefaultOpacity,
  });

  final HeaderStyle style;
  final double opacity;

  static double _clampOpacity(double value) =>
      value.clamp(headerOpacityMin, headerOpacityMax).toDouble();

  static double _readOpacity(Object? raw, double fallback) =>
      raw is num && raw.isFinite ? _clampOpacity(raw.toDouble()) : fallback;

  static bool _isValidOpacity(Object? raw) =>
      raw is num &&
      raw.isFinite &&
      raw >= headerOpacityMin &&
      raw <= headerOpacityMax;

  HeaderPreferences copyWith({HeaderStyle? style, double? opacity}) =>
      HeaderPreferences(
        style: style ?? this.style,
        opacity: opacity == null ? this.opacity : _clampOpacity(opacity),
      );

  factory HeaderPreferences.fromJson(Map<String, dynamic> json) =>
      HeaderPreferences(
        style:
            HeaderStyle.values.asNameMap()[json['style']] ??
            HeaderStyle.frostedGradient,
        opacity: _readOpacity(json['opacity'], headerDefaultOpacity),
      );

  Map<String, Object?> toJson() => {'style': style.name, 'opacity': opacity};

  static bool isValidBackupJson(Object? raw) {
    if (raw is! Map) return false;
    if (raw.containsKey('style') &&
        !HeaderStyle.values.asNameMap().containsKey(raw['style'])) {
      return false;
    }
    if (raw.containsKey('opacity') && !_isValidOpacity(raw['opacity'])) {
      return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HeaderPreferences &&
          style == other.style &&
          opacity == other.opacity;

  @override
  int get hashCode => Object.hash(style, opacity);
}
