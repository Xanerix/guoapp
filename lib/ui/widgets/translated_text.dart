import 'package:flutter/material.dart';

import '../../content_translation.dart';

class TranslatedText extends StatelessWidget {
  const TranslatedText(
    this.text, {
    super.key,
    this.style,
    this.maxLines,
    this.textAlign,
    this.builder,
    this.placeholder = const SizedBox.shrink(),
  });
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextAlign? textAlign;
  final Widget Function(String translation)? builder;
  final Widget placeholder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: contentTranslation.active,
    child: placeholder,
    builder: (context, active, fallback) {
      if (!active) return fallback!;
      return ValueListenableBuilder<int>(
        valueListenable: contentTranslation.revision,
        child: fallback,
        builder: (context, _, fallback) {
          final translation = contentTranslation.lookup(text);
          if (translation == null) return fallback!;
          return builder?.call(translation) ??
              Text(
                translation,
                style: style,
                maxLines: maxLines,
                overflow: maxLines == null ? null : TextOverflow.ellipsis,
                textAlign: textAlign,
              );
        },
      );
    },
  );
}
