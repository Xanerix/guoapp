import 'dart:typed_data';

import 'app_language.dart';
import 'models.dart';

bool sourceAccountAvailable(String source) {
  final site = SourceSite.byId(source);
  return site.available && site.account;
}

bool validAccountRegisterUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

class SourceAccountField {
  const SourceAccountField({
    required this.key,
    required this.label,
    this.type = 'text',
    this.required = true,
    this.hint = '',
    this.maxLength,
  });

  factory SourceAccountField.fromJson(Map<String, dynamic> json) {
    final key = (json['key'] as String? ?? json['name'] as String? ?? '')
        .trim();
    final label = (json['label'] as String? ?? '').trim();
    final rawType = (json['type'] as String? ?? 'text').trim().toLowerCase();
    final type = switch (rawType) {
      'password' || 'url' || 'multiline' => rawType,
      _ => 'text',
    };
    final maxLength = json['maxLength'];
    return SourceAccountField(
      key: key,
      label: label.isEmpty ? key : label,
      type: type,
      required: json['required'] != false,
      hint: (json['hint'] as String? ?? '').trim(),
      maxLength: maxLength is int && maxLength > 0 ? maxLength : null,
    );
  }

  static List<SourceAccountField> defaults() => [
    SourceAccountField(key: 'identifier', label: tr('用户名或邮箱')),
    SourceAccountField(key: 'password', label: tr('密码'), type: 'password'),
  ];

  final String key;
  final String label;
  final String type;
  final bool required;
  final String hint;
  final int? maxLength;

  bool get obscure => type == 'password';
  bool get url => type == 'url';
  bool get multiline => type == 'multiline';
  int get effectiveMaxLength => maxLength ?? (multiline ? 4096 : 128);
}

class SourceAccount {
  const SourceAccount({
    this.loggedIn = false,
    this.name = '',
    this.hint = '',
    this.registerUrl = '',
    this.captcha = '',
    this.guest = false,
    this.fields = const [],
  });

  factory SourceAccount.fromJson(Map<String, dynamic> json) {
    final parsedFields = <SourceAccountField>[];
    final rawFields = json['fields'];
    if (rawFields is List) {
      for (final item in rawFields) {
        if (item is Map) {
          final field = SourceAccountField.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (field.key.isNotEmpty) parsedFields.add(field);
        }
      }
    }
    return SourceAccount(
      loggedIn: json['loggedIn'] == true,
      name: (json['name'] as String? ?? '').trim(),
      hint: (json['hint'] as String? ?? '').trim(),
      registerUrl: (json['registerUrl'] as String? ?? '').trim(),
      captcha: (json['captcha'] as String? ?? '').trim().toLowerCase(),
      guest: json['guest'] == true,
      fields: List.unmodifiable(parsedFields),
    );
  }

  final bool loggedIn;
  final String name;
  final String hint;
  final String registerUrl;
  final String captcha;
  final bool guest;
  final List<SourceAccountField> fields;

  List<SourceAccountField> get effectiveFields =>
      fields.isEmpty ? SourceAccountField.defaults() : fields;

  bool get usesSliderCaptcha => captcha == 'slider';
}

class SliderCaptcha {
  const SliderCaptcha({
    required this.id,
    required this.background,
    required this.template,
    required this.backgroundWidth,
    required this.backgroundHeight,
    required this.templateWidth,
    required this.templateHeight,
  });

  factory SliderCaptcha.fromJson(Map<String, dynamic> json) => SliderCaptcha(
    id: json['id'] as String,
    background: UriData.parse(
      json['backgroundImage'] as String,
    ).contentAsBytes(),
    template: UriData.parse(json['templateImage'] as String).contentAsBytes(),
    backgroundWidth: json['backgroundWidth'] as int,
    backgroundHeight: json['backgroundHeight'] as int,
    templateWidth: json['templateWidth'] as int,
    templateHeight: json['templateHeight'] as int,
  );

  final String id;
  final Uint8List background;
  final Uint8List template;
  final int backgroundWidth;
  final int backgroundHeight;
  final int templateWidth;
  final int templateHeight;
}

class SliderCaptchaPoint {
  const SliderCaptchaPoint(this.x, this.y, this.type, this.t);
  final int x;
  final int y;
  final String type;
  final int t;
  Map<String, Object> toJson() => {'x': x, 'y': y, 'type': type, 't': t};
}

class SliderCaptchaTrack {
  const SliderCaptchaTrack({
    required this.backgroundWidth,
    required this.backgroundHeight,
    required this.templateWidth,
    required this.templateHeight,
    required this.startTime,
    required this.stopTime,
    required this.points,
  });

  final int backgroundWidth;
  final int backgroundHeight;
  final int templateWidth;
  final int templateHeight;
  final int startTime;
  final int stopTime;
  final List<SliderCaptchaPoint> points;

  Map<String, Object> toJson() => {
    'bgImageWidth': backgroundWidth,
    'bgImageHeight': backgroundHeight,
    'templateImageWidth': templateWidth,
    'templateImageHeight': templateHeight,
    'startTime': startTime,
    'stopTime': stopTime,
    'trackList': [for (final point in points) point.toJson()],
  };
}
