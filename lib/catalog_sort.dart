import 'dart:async';
import 'dart:isolate';

import 'package:lpinyin/lpinyin.dart';

final _fullWidth = RegExp(r'[\uff01-\uff5e]');
final _tagSpaces = RegExp(r'\s+');
final _separators = RegExp(
  r'[\s\u3000，。！？、：；·「」『』（）【】《》“”‘’.,!?:;\-_/()\[\]{}]+',
);

String _foldSearchText(String text) {
  if (!_fullWidth.hasMatch(text)) return text.toLowerCase();
  return String.fromCharCodes(
    text.runes.map(
      (rune) => rune >= 0xff01 && rune <= 0xff5e ? rune - 0xfee0 : rune,
    ),
  ).toLowerCase();
}

String normalizedTagText(String text) {
  final value = _foldSearchText(text).replaceAll(_tagSpaces, '');
  return value.isEmpty || _separators.matchAsPrefix(value)?.end == value.length
      ? ''
      : value;
}

String normalizedSearchText(String text) =>
    _foldSearchText(text).replaceAll(_separators, '');

class _Title {
  _Title(String title) : text = normalizedSearchText(title);

  final String text;
  late final String initials = _initials();

  String _initials() {
    try {
      return PinyinHelper.getShortPinyin(text).toLowerCase();
    } on PinyinException {
      return '';
    }
  }

  bool matches(String term, bool checkInitials) =>
      text.contains(term) || checkInitials && initials.contains(term);
}

Future<Map<String, _Title>> _prepareTitles(List<String> titles) => Isolate.run(
  () => {for (final title in titles) title: _Title(title)..initials},
);

class TitleSearchIndex<T> {
  TitleSearchIndex(this._names);
  final Iterable<String> Function(List<T>) _names;
  List<T>? _library;
  var _titles = <String, _Title>{};

  void _replace(List<T> library) {
    final previous = _titles;
    _library = library;
    final current = _titles = <String, _Title>{};
    if (library.length < 256 && previous.isEmpty) return;
    final missing = <String>[];
    for (final title in _names(library)) {
      final cached = previous[title];
      if (cached != null) {
        current[title] = cached;
      } else {
        missing.add(title);
      }
    }
    if (missing.length >= 256) {
      unawaited(_warm(current, missing));
    }
  }

  Future<void> _warm(Map<String, _Title> index, List<String> titles) async {
    await Future<void>.delayed(Duration.zero);
    if (!identical(index, _titles)) return;
    try {
      final prepared = await _prepareTitles(titles);
      if (identical(index, _titles)) index.addAll(prepared);
    } catch (_) {}
  }

  bool Function(String) matcher(List<T> library, String query) {
    if (!identical(library, _library)) _replace(library);
    final term = normalizedSearchText(query);
    if (term.isEmpty) return (_) => true;
    final checkInitials = !ChineseHelper.containsChinese(term);
    final index = _titles;
    return (title) =>
        (index[title] ??= _Title(title)).matches(term, checkInitials);
  }
}

bool matchesTitle(String title, String query) {
  final term = normalizedSearchText(query);
  return term.isEmpty ||
      _Title(title).matches(term, !ChineseHelper.containsChinese(term));
}

int _seasonNumber(String label) {
  final numeric = int.tryParse(label);
  if (numeric != null) return numeric;
  const digits = {
    '零': 0,
    '〇': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '兩': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  var number = 0;
  var digit = 0;
  for (final rune in label.runes) {
    final character = String.fromCharCode(rune);
    if (digits.containsKey(character)) {
      digit = digit * 10 + digits[character]!;
    } else {
      final multiplier = character == '百' ? 100 : 10;
      number += (digit == 0 ? 1 : digit) * multiplier;
      digit = 0;
    }
  }
  return number + digit;
}

String _naturalTitle(String title) =>
    normalizedSearchText(title).replaceAllMapped(
      RegExp(r'第([0-9零〇一二两兩三四五六七八九十百]+)([季部])'),
      (match) => '第${_seasonNumber(match[1]!)}${match[2]}',
    );

int naturalTitleCompare(String left, String right) {
  final pattern = RegExp(r'\d+|\D+');
  final a = pattern
      .allMatches(_naturalTitle(left))
      .map((match) => match[0]!)
      .toList();
  final b = pattern
      .allMatches(_naturalTitle(right))
      .map((match) => match[0]!)
      .toList();
  for (var index = 0; index < a.length && index < b.length; index++) {
    final numberA = int.tryParse(a[index]);
    final numberB = int.tryParse(b[index]);
    final comparison = numberA != null && numberB != null
        ? numberA.compareTo(numberB)
        : a[index].compareTo(b[index]);
    if (comparison != 0) return comparison;
  }
  return a.length.compareTo(b.length);
}
