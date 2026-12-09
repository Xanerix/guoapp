import 'dart:io';

import 'package:path/path.dart' as p;

class LocalVideoBinding {
  const LocalVideoBinding({
    required this.dramaId,
    required this.number,
    required this.path,
    required this.boundAt,
  });

  factory LocalVideoBinding.fromJson(Map<Object?, Object?> json) =>
      LocalVideoBinding(
        dramaId: json['drama'] as String? ?? '',
        number: switch (json['index']) {
          final int value => value,
          _ => int.tryParse('${json['index']}') ?? 0,
        },
        path: json['path'] as String? ?? '',
        boundAt: switch (json['at']) {
          final int value => value,
          _ => int.tryParse('${json['at']}') ?? 0,
        },
      );

  final String dramaId;
  final int number;
  final String path;
  final int boundAt;

  bool get usable => path.isNotEmpty && number > 0 && dramaId.isNotEmpty;

  bool get exists {
    if (!usable) return false;
    final file = File(path);
    return file.existsSync() && file.lengthSync() > 0;
  }

  String get fileName => p.basename(path);

  Map<String, Object?> toJson() => {
    'drama': dramaId,
    'index': number,
    'path': path,
    'at': boundAt,
  };
}

const localVideoBoundLimit = 400;
