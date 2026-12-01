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
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      contentTranslation.active,
      contentTranslation.revision,
    ]),
    builder: (context, _) {
      final translation = contentTranslation.active.value
          ? contentTranslation.lookup(text)
          : null;
      if (translation == null) return placeholder;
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
}
