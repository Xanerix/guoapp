import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

final contentTranslation = ContentTranslation();

final _chinese = RegExp(r'[\u4e00-\u9fff]');

class ContentTranslation {
  final active = ValueNotifier(false);
  final downloadStarted = ValueNotifier<DateTime?>(null);
  final revision = ValueNotifier(0);
  final _cache = <String, String>{};
  final _pending = <String, Future<String?>>{};
  final _models = OnDeviceTranslatorModelManager();
  OnDeviceTranslator? _translator;
  Timer? _announcement;
  Future<bool>? _download;

  static const _cacheLimit = 600;

  static bool get supported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  String? cached(String text) => _cache[text.trim()];

  void _announce() =>
      _announcement ??= Timer(const Duration(milliseconds: 120), () {
        _announcement = null;
        revision.value++;
      });

  String? lookup(String text) {
    final hit = cached(text);
    if (hit == null) unawaited(translate(text));
    return hit;
  }

  static const _model = TranslateLanguage.chinese;
  static const _downloadLimit = Duration(minutes: 10);

  Future<bool> modelReady() async {
    if (!supported) return false;
    try {
      return await _models.isModelDownloaded(_model.bcpCode);
    } catch (_) {
      return false;
    }
  }

  Future<bool> prepare() =>
      _download ??= _fetch().whenComplete(() => _download = null);

  Future<bool> _fetch() async {
    if (!supported) return false;
    downloadStarted.value = DateTime.now();
    try {
      if (await _models.isModelDownloaded(_model.bcpCode)) return true;
      return await _models
          .downloadModel(_model.bcpCode, isWifiRequired: false)
          .timeout(_downloadLimit);
    } catch (_) {
      return false;
    } finally {
      downloadStarted.value = null;
    }
  }

  Future<String?> translate(String text) {
    final source = text.trim();
    if (!active.value || !_chinese.hasMatch(source)) {
      return Future.value(null);
    }
    if (_cache[source] case final hit?) return Future.value(hit);
    return _pending[source] ??= _run(
      source,
    ).whenComplete(() => _pending.remove(source));
  }

  Future<String?> _run(String source) async {
    try {
      final translator = _translator ??= OnDeviceTranslator(
        sourceLanguage: TranslateLanguage.chinese,
        targetLanguage: TranslateLanguage.english,
      );
      final result = (await translator.translateText(source)).trim();
      if (result.isEmpty || result == source) return null;
      _cache[source] = result;
      if (_cache.length > _cacheLimit) _cache.remove(_cache.keys.first);
      _announce();
      return result;
    } catch (_) {
      return null;
    }
  }
}
