import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

final contentTranslation = ContentTranslation();

final _chinese = RegExp(r'[\u4e00-\u9fff]');

class ContentTranslation {
  ContentTranslation({
    this._supportedOverride,
    this._cacheLimit = _defaultCacheLimit,
    this._announceDelay = const Duration(milliseconds: 120),
    this._checkModel,
    this._downloadModel,
    this._translateText,
    this._closeTranslator,
  });

  final active = ValueNotifier(false);
  final downloadStarted = ValueNotifier<DateTime?>(null);
  final revision = ValueNotifier(0);
  final _cache = <String, String?>{};
  final _pending = <String, Future<String?>>{};
  final bool? _supportedOverride;
  final int _cacheLimit;
  final Duration _announceDelay;
  final Future<bool> Function()? _checkModel;
  final Future<bool> Function()? _downloadModel;
  final Future<String> Function(String source)? _translateText;
  final Future<void> Function()? _closeTranslator;
  OnDeviceTranslatorModelManager? _models;
  OnDeviceTranslator? _translator;
  Timer? _announcement;
  Future<bool>? _download;
  bool _desired = false;
  int _activation = 0;

  static const _defaultCacheLimit = 600;
  static const _model = TranslateLanguage.chinese;
  static const _downloadLimit = Duration(minutes: 10);

  static bool get supported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  bool get _isSupported => _supportedOverride ?? supported;

  Future<bool>? get ongoingDownload => _download;

  OnDeviceTranslatorModelManager get _modelManager =>
      _models ??= OnDeviceTranslatorModelManager();

  String? _readCache(String source) {
    final hit = _cache.remove(source);
    _cache[source] = hit;
    return hit;
  }

  void _writeCache(String source, String? value) {
    _cache.remove(source);
    _cache[source] = value;
    if (_cache.length > _cacheLimit) _cache.remove(_cache.keys.first);
  }

  String? cached(String text) {
    final source = text.trim();
    if (!_cache.containsKey(source)) return null;
    return _readCache(source);
  }

  void _announce() => _announcement ??= Timer(_announceDelay, () {
    _announcement = null;
    revision.value++;
  });

  String? lookup(String text) {
    final source = text.trim();
    if (_cache.containsKey(source)) return _readCache(source);
    unawaited(translate(source));
    return null;
  }

  void sync(bool enabled, {VoidCallback? onMissingModel}) {
    if (enabled == _desired) return;
    _desired = enabled;
    final token = ++_activation;
    if (!enabled) {
      _announcement?.cancel();
      _announcement = null;
      active.value = false;
      _cache.removeWhere((_, value) => value == null);
      _closeWhenIdle();
      return;
    }
    unawaited(
      modelReady().then((ready) {
        if (!_desired || token != _activation) return;
        if (ready) {
          active.value = true;
        } else {
          _desired = false;
          onMissingModel?.call();
        }
      }),
    );
  }

  void _closeWhenIdle() {
    final translator = _translator;
    _translator = null;
    final close = translator != null ? translator.close : _closeTranslator;
    if (close == null) return;
    final inFlight = List<Future<String?>>.of(_pending.values);
    if (inFlight.isEmpty) {
      unawaited(close().catchError((_) {}));
      return;
    }
    unawaited(
      Future.wait(inFlight).whenComplete(() {
        unawaited(close().catchError((_) {}));
      }),
    );
  }

  Future<bool> modelReady() async {
    if (!_isSupported) return false;
    try {
      if (_checkModel != null) return await _checkModel();
      return await _modelManager.isModelDownloaded(_model.bcpCode);
    } catch (_) {
      return false;
    }
  }

  Future<bool> prepare() => _download ??= _fetch().whenComplete(() {
    _download = null;
  });

  Future<bool> _fetch() async {
    if (!_isSupported) return false;
    downloadStarted.value = DateTime.now();
    try {
      if (await modelReady()) return true;
      final task = _downloadModel != null
          ? _downloadModel()
          : _modelManager.downloadModel(_model.bcpCode, isWifiRequired: false);
      return await task.timeout(_downloadLimit);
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
    if (_cache.containsKey(source)) return Future.value(_readCache(source));
    return _pending[source] ??= _run(source).whenComplete(() {
      _pending.remove(source);
    });
  }

  Future<String?> _run(String source) async {
    try {
      final raw = _translateText != null
          ? await _translateText(source)
          : await (_translator ??= OnDeviceTranslator(
              sourceLanguage: TranslateLanguage.chinese,
              targetLanguage: TranslateLanguage.english,
            )).translateText(source);
      final result = raw.trim();
      if (!active.value) return null;
      if (result.isEmpty || result == source) {
        _writeCache(source, null);
        return null;
      }
      _writeCache(source, result);
      _announce();
      return result;
    } catch (_) {
      if (active.value) _writeCache(source, null);
      return null;
    }
  }
}
