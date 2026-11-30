import 'app_language.dart';

class DownloadPreferences {
  const DownloadPreferences({
    this.quality = 0,
    this.includeVip = false,
    this.downloadDanmaku = true,
  });
  static const qualities = [0, 1080, 720, 480];
  final int quality;
  final bool includeVip;
  final bool downloadDanmaku;
  String get qualityLabel => quality == 0 ? tr('自动 · 优先高清') : '${quality}P';

  DownloadPreferences copyWith({
    int? quality,
    bool? includeVip,
    bool? downloadDanmaku,
  }) => DownloadPreferences(
    quality: quality ?? this.quality,
    includeVip: includeVip ?? this.includeVip,
    downloadDanmaku: downloadDanmaku ?? this.downloadDanmaku,
  );

  factory DownloadPreferences.fromJson(Map<String, dynamic> json) {
    final quality = json['quality'] ?? 0;
    final includeVip = json['includeVip'] ?? false;
    final downloadDanmaku = json['downloadDanmaku'] ?? true;
    if (quality is! int ||
        !qualities.contains(quality) ||
        includeVip is! bool ||
        downloadDanmaku is! bool) {
      throw FormatException(tr('下载偏好无效'));
    }
    return DownloadPreferences(
      quality: quality,
      includeVip: includeVip,
      downloadDanmaku: downloadDanmaku,
    );
  }

  Map<String, dynamic> toJson() => {
    'quality': quality,
    'includeVip': includeVip,
    'downloadDanmaku': downloadDanmaku,
  };
}
