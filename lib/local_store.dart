import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'diary_service.dart';
import 'dock_preferences.dart';
import 'download_preferences.dart';
import 'drama_skip_range.dart';
import 'follow_state.dart';
import 'header_preferences.dart';
import 'library_documents.dart';
import 'local_files.dart';
import 'local_profiles.dart';
import 'local_snapshot.dart';
import 'models.dart';
import 'playback_preferences.dart';
import 'source_modules.dart';
import 'theme_color.dart';
import 'webdav_sync_data.dart';

enum SyncChange { deferred, progress, edit }

enum DesktopCardSize {
  small(140),
  standard(164),
  large(196),
  extraLarge(228);

  const DesktopCardSize(this.columnStride);
  final double columnStride;
}

const _usersFile = LocalFiles.marker;
const _settingsFile = 'settings.json';
const _maxModuleEntries = 1024;
const _displayModes = {'auto', 'television', 'phone', 'pad', 'window'};
const _themeModes = {'light', 'dark', 'system'};
const _languages = {'system', 'zh', 'en'};
Map<String, String> get coverBlurLaunchModes => {
  'off': tr('关闭'),
  'adult': tr('仅限制级'),
  'all': tr('全部'),
};
Map<String, String> get incognitoBrowseModes => {
  'off': tr('关闭'),
  'adult': tr('仅限制级'),
  'all': tr('全部'),
};
const _movedFlags = {
  'followSystemColor': 'followSystemColor',
  'checkUpdates': 'checkUpdates',
  'shareUsage': 'shareUsage',
  'autoExport': 'exportAfterDownload',
  'deleteAfterAutoExport': 'deleteAfterAutoExport',
  'deleteAfterManualExport': 'deleteAfterManualExport',
  'televisionKeyboard': 'televisionKeyboard',
};
const _movedTexts = {'themeColor', 'ignoredUpdate'};
const _backupFlagDefaults = {
  'followSystemColor': true,
  'televisionKeyboard': false,
  'historyTab': true,
  'exploreBanner': true,
  'pureBlack': false,
  'translateContent': false,
  'blurCoversButton': true,
  'blurAllCovers': true,
  'checkUpdates': true,
  'exportAfterDownload': false,
  'deleteAfterAutoExport': false,
  'deleteAfterManualExport': false,
  'shareUsage': true,
};
String get _blocked => tr('本地用户配置损坏，已锁定访问。原始记录已保留，请重新读取或从备份恢复。');
String get _unreadable =>
    tr('读写本地记录时系统报错，已锁定访问，原有记录已保留。请稍后重新读取；反复出现时请查看日记里的报错内容。');

String _userFile(String id, String name) => 'users/$id/$name.json';

List<Object?> _list(Object? value) => value is List ? value : const [];
Map<String, Object?> _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : {};
Map<String, dynamic> _record(Map row) =>
    row is Map<String, dynamic> ? row : Map<String, dynamic>.from(row);

Iterable<Map<String, dynamic>> _rows(Object? value) =>
    _list(value).whereType<Map>().map(_record);

FollowState _readFollowState(Drama drama, Object? value) {
  if (value is Map) {
    try {
      return FollowState.fromJson(_record(value));
    } catch (_) {}
  }
  return FollowState.initial(drama);
}

typedef _HistoryRecords = ({
  Map<String, WatchEntry> entries,
  LibraryRowCache<WatchEntry> cache,
});

_HistoryRecords _decodeHistory(Object? data) {
  final history = <String, WatchEntry>{};
  for (final row in _rows(data)) {
    try {
      final entry = WatchEntry.fromJson(row);
      history[entry.drama.id] = entry;
    } catch (_) {}
  }
  return (entries: history, cache: HistoryDocument.prepare(history.values));
}

typedef _FavoriteRecords = ({
  Map<String, Drama> favorites,
  Map<String, FollowState> states,
  List<String> seasonAnchors,
});

_FavoriteRecords _favoriteRecords(Object? rows, Object? rawStates) {
  final items = <String, Drama>{};
  for (final row in _rows(rows)) {
    try {
      final drama = Drama.fromJson(row);
      items[drama.id] = drama;
    } catch (_) {}
  }
  final saved = rawStates is Map ? rawStates : const {};
  final states = <String, FollowState>{};
  final anchors = <String>[];
  for (final drama in items.values) {
    final state = _readFollowState(drama, saved[drama.id]);
    states[drama.id] = state;
    if (state.seriesSeasons.isNotEmpty) anchors.add(drama.id);
  }
  return (favorites: items, states: states, seasonAnchors: anchors);
}

Object? _decodeFavorites(Object? data) => data is Map
    ? _favoriteRecords(data['favorites'], data['followStates'])
    : data;

bool _sameSeriesSeasonNotice(SeriesSeasonNotice a, SeriesSeasonNotice b) =>
    identical(a, b) ||
    a.id == b.id &&
        a.title == b.title &&
        a.season == b.season &&
        a.unit == b.unit &&
        a.read == b.read;

bool _sameSeriesSeasons(
  Map<String, SeriesSeasonNotice> a,
  Map<String, SeriesSeasonNotice> b,
) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null || !_sameSeriesSeasonNotice(entry.value, other)) {
      return false;
    }
  }
  return true;
}

bool _sameFollowState(FollowState a, FollowState b) =>
    identical(a, b) ||
    a.knownEpisodes == b.knownEpisodes &&
        a.readEpisodes == b.readEpisodes &&
        a.seasonsSeeded == b.seasonsSeeded &&
        a.seasonsCataloged == b.seasonsCataloged &&
        _sameSeriesSeasons(a.seriesSeasons, b.seriesSeasons) &&
        sameSeriesCatalog(a.seriesCatalog, b.seriesCatalog);

class _SignalNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}

class LocalStore extends ChangeNotifier {
  LocalStore._(this.preferences, this.files, this._pinHasher, this._television);

  static Future<LocalStore> open(
    SharedPreferences preferences,
    LocalFiles files, {
    Future<String> Function(String, String)? pinHasher,
    bool television = false,
  }) async {
    final store = LocalStore._(
      preferences,
      files,
      pinHasher ?? hashProfilePin,
      television,
    );
    await store._initialize();
    return store;
  }

  final SharedPreferences preferences;
  final LocalFiles files;
  final bool _television;
  final Future<String> Function(String pin, String salt) _pinHasher;
  final _appConfig = _SignalNotifier();
  Object? _appConfigKey;
  final Map<String, WatchEntry> _history = {};
  Map<String, Drama> _favorites = {};
  final _favoriteRows = LibraryRowCache<Drama>();
  var _historyRows = LibraryRowCache<WatchEntry>();
  Map<String, FollowState> _followStates = {};
  List<String>? _seasonAnchors;
  Map<String, FollowCheck> _followChecks = {};
  SyncMeta _syncMeta = const SyncMeta();
  final List<void Function(SyncChange change)> _syncListeners = [];
  Map<String, Object?> _settings = {};
  Map<String, Object?> _userSettings = {};
  Future<void> _writes = Future<void>.value();
  List<LocalProfile> _profiles = [];
  String _current = 'default';
  bool? _forceLogin;
  bool _locked = false;
  bool _disposed = false;
  bool _erased = false;
  String? _configurationError;
  String? _incognitoSource;
  String? _lastNonAdultSource;
  int _epoch = 0;
  int _failures = 0;
  DateTime _retryAfter = DateTime(2000);
  List<WatchEntry>? _cachedHistory;
  List<Drama>? _cachedFavorites;
  PlaybackPreferences? _cachedPlayback;
  DownloadPreferences? _cachedDownload;
  DockPreferences? _cachedDock;
  HeaderPreferences? _cachedHeader;
  List<ModuleSubscription>? _cachedModuleSubscriptions;
  LocalProfile? _cachedProfile;
  List<SourceSite>? _cachedSources;
  List<SourceSite>? _cachedSourceValues;

  Listenable get appConfig => _appConfig;

  var _libraryRevision = 0;
  int get libraryRevision => _libraryRevision;

  void _invalidateCaches({bool libraryChanged = true}) {
    _cachedPlayback = null;
    _cachedDownload = null;
    _cachedDock = null;
    _cachedHeader = null;
    _cachedModuleSubscriptions = null;
    if (!libraryChanged) return;
    _libraryRevision++;
    _cachedHistory = null;
    _cachedFavorites = null;
    _cachedProfile = null;
    _cachedSources = null;
    _cachedSourceValues = SourceSite.values;
  }

  Object _appConfigSignature() => (
    locked,
    _epoch,
    acceptedTerms,
    language,
    displayMode,
    themeMode,
    followSystemColor,
    themeColor,
    pureBlack,
    frameKeepAlive,
    translateContent,
    blurCoversButton,
    blurCoversLaunch,
    blurAllCovers,
    incognitoBrowse,
    canBrowse,
    historyTab,
    desktopCardSize,
    sideBarExpanded,
    dockPreferences,
    headerPreferences,
    source,
    SourceSite.values,
  );

  Future<void> _initialize() async {
    try {
      await _load();
    } on FileSystemException catch (error) {
      DiaryService.add(
        '[存储] 读写本地记录失败，原有记录已保留：${error.runtimeType} errno=${error.osError?.errorCode}',
      );
      _block(_unreadable);
    }
    _invalidateCaches();
    _appConfigKey = _appConfigSignature();
  }

  Future<void> _load() async {
    try {
      if (!await files.exists()) await _migrate();
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    final loaded = await Future.wait<Object?>([
      _readMap(_settingsFile),
      files.read(_usersFile),
    ]);
    _settings = loaded[0] as Map<String, Object?>;
    final users = loaded[1];
    SourceSite.arrange(sourceOrder);
    try {
      if (users is! Map) throw FormatException(tr('用户配置无效'));
      _profiles = _readProfiles(users['profiles']);
      _current = users['active'] is String
          ? users['active'] as String
          : 'default';
      _forceLogin = users['forceLogin'] is bool
          ? users['forceLogin'] as bool
          : null;
    } on FileSystemException {
      rethrow;
    } catch (_) {
      _block(_blocked);
      return;
    }
    if (!_profiles.any((profile) => profile.id == _current)) {
      _current = _profiles.firstWhere((profile) => profile.admin).id;
    }
    _configurationError = null;
    _locked =
        (forceLogin && profile.protected) ||
        (_forceLogin == true && _profiles.length > 1);
    await _loadUser();
  }

  Future<void> _migrate() async {
    final snapshot = LocalSnapshot(preferences);
    String? text(String key) => snapshot.getString(key);
    T decoded<T>(String? raw, T fallback) {
      try {
        final value = raw == null ? null : jsonDecode(raw);
        return value is T ? value : fallback;
      } catch (_) {
        return fallback;
      }
    }

    String key(String name, String id) =>
        id == 'default' ? name : 'profile.$id.$name';
    final rawProfiles = text('profiles');
    if (rawProfiles == null &&
        (text('activeProfile') != null ||
            snapshot.values.keys.any((key) => key.startsWith('profile.')))) {
      throw FormatException(tr('已有用户配置缺失'));
    }
    final profiles = rawProfiles == null
        ? [const LocalProfile.defaultAdmin()]
        : _readProfiles(jsonDecode(rawProfiles));
    final contents = <String, Object?>{
      _settingsFile: {
        'displayMode': ?text('displayMode'),
        'themeMode': ?text('themeMode'),
        'sourceSwitches': decoded<Map>(text('sourceSwitches'), {}),
        'exportAfterDownload': ?snapshot.getBool('autoExport'),
        for (final entry in _movedFlags.entries)
          if (preferences.get(entry.key) case final bool value)
            entry.value: value,
        for (final name in _movedTexts)
          if (preferences.get(name) case final String value) name: value,
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': text('activeProfile') ?? 'default',
        'forceLogin': ?snapshot.getBool('forceLogin'),
      },
    };
    for (final profile in profiles) {
      final id = profile.id;
      final checks = preferences.get('followChecks.$id');
      contents.addAll({
        _userFile(id, 'history'): readJsonList(text(key('history', id))),
        _userFile(id, 'favorites'): {
          'favorites': readJsonList(text(key('favorites', id))),
          'followStates': decoded<Map>(text(key('followStates', id)), {}),
        },
        _userFile(id, 'followChecks'): decoded<Map>(
          checks is String ? checks : null,
          {},
        ),
        _userFile(id, 'settings'): {
          'source': ?text(key('source', id)),
          'playback': decoded<Map>(text(key('playback', id)), {}),
          'downloadPreferences': decoded<Map>(
            text(key('downloadPreferences', id)),
            {},
          ),
          'recentSearches': decoded<List>(text(key('recentSearches', id)), []),
        },
      });
    }
    await files.replaceAll(contents);
    await _removeLegacy();
  }

  Future<void> _removeLegacy() async {
    for (final key in preferences.getKeys().toList()) {
      if (LocalSnapshot.legacy(key) ||
          _movedFlags.containsKey(key) ||
          _movedTexts.contains(key)) {
        await preferences.remove(key);
      }
    }
  }

  Future<Object?> _readFile(String name, {LocalDecoder? decode}) async {
    try {
      return await files.read(name, decode: decode);
    } on FormatException {
      DiaryService.add('[存储] 文件内容无法解析，已改名保留，按空记录继续');
      await files.quarantine(name).catchError((Object _) {});
      return null;
    }
  }

  Future<Map<String, Object?>> _readMap(String name) async =>
      _map(await _readFile(name));

  Future<_FavoriteRecords> _loadFavorites(String id) async {
    final data = await _readFile(
      _userFile(id, 'favorites'),
      decode: _decodeFavorites,
    );
    if (data is _FavoriteRecords) return data;
    return _favoriteRecords(
      data,
      data is List ? await _readMap(_userFile(id, 'followStates')) : null,
    );
  }

  Future<({List<Object?> favorites, Map<String, Object?> states})>
  _readFavorites(String id) async {
    final data = await _readFile(_userFile(id, 'favorites'));
    if (data is Map) {
      return (
        favorites: _list(data['favorites']),
        states: _map(data['followStates']),
      );
    }
    return (
      favorites: _list(data),
      states: await _readMap(_userFile(id, 'followStates')),
    );
  }

  Future<void> _loadUser() async {
    _favoriteRows.clear();
    _historyRows.clear();
    _history.clear();
    _replaceFavorites({}, {});
    _followChecks = {};
    _syncMeta = const SyncMeta();
    _userSettings = {};
    _incognitoSource = null;
    _lastNonAdultSource = null;
    _invalidateCaches();
    if (_configurationError != null) return;
    final id = _current;
    final loaded = await Future.wait<Object?>([
      _readMap(_userFile(id, 'settings')),
      _readFile(_userFile(id, 'history'), decode: _decodeHistory),
      _loadFavorites(id),
      _readFile(_userFile(id, 'followChecks')),
      _readFile(_userFile(id, 'syncMeta')),
    ]);
    final userSettings = loaded[0] as Map<String, Object?>;
    final history = loaded[1] as _HistoryRecords?;
    final collection = loaded[2] as _FavoriteRecords;
    final rawChecks = loaded[3];
    final rawSyncMeta = loaded[4];
    _userSettings = userSettings;
    final savedSource = _userSettings['source'];
    if (savedSource is String &&
        allowsSource(savedSource) &&
        !SourceSite.isAdult(savedSource)) {
      _lastNonAdultSource = savedSource;
    }
    if (history != null) {
      _history.addAll(history.entries);
      _historyRows = history.cache;
    }
    _replaceFavorites(collection.favorites, collection.states);
    _seasonAnchors = collection.seasonAnchors;
    final checks = _map(rawChecks);
    for (final entry in checks.entries) {
      try {
        _followChecks[entry.key] = FollowCheck.fromJson(entry.value);
      } catch (_) {}
    }
    try {
      _syncMeta = SyncMeta.fromJson(rawSyncMeta);
    } catch (_) {
      _syncMeta = const SyncMeta();
    }
    _invalidateCaches();
  }

  static List<LocalProfile> _readProfiles(dynamic records) {
    final profiles = (records as List)
        .map(
          (row) => LocalProfile.fromJson(Map<String, dynamic>.from(row as Map)),
        )
        .toList();
    if (profiles.isEmpty ||
        profiles.length > 20 ||
        profiles.map((profile) => profile.id).toSet().length !=
            profiles.length ||
        profiles.where((profile) => profile.admin).length != 1) {
      throw FormatException(tr('用户配置无效'));
    }
    return profiles;
  }

  void _block(String message) {
    _favoriteRows.clear();
    _historyRows.clear();
    _configurationError = message;
    _locked = true;
    _profiles = [
      LocalProfile(id: 'default', name: tr('配置待恢复'), download: false),
    ];
    _current = 'default';
    _forceLogin = null;
    _history.clear();
    _replaceFavorites({}, {});
    _followChecks = {};
    _syncMeta = const SyncMeta();
    _userSettings = {};
    _incognitoSource = null;
    _lastNonAdultSource = null;
    _epoch++;
    _invalidateCaches();
  }

  void _notify({bool libraryChanged = true}) {
    _invalidateCaches(libraryChanged: libraryChanged);
    if (_disposed) return;
    final nextConfig = _appConfigSignature();
    final configChanged = nextConfig != _appConfigKey;
    _appConfigKey = nextConfig;
    notifyListeners();
    if (configChanged) _appConfig.emit();
  }

  void addSyncListener(void Function(SyncChange change) listener) {
    _syncListeners.add(listener);
  }

  void removeSyncListener(void Function(SyncChange change) listener) {
    _syncListeners.remove(listener);
  }

  void _notifySync([SyncChange change = SyncChange.edit]) {
    if (_disposed) return;
    for (final listener in List.of(_syncListeners)) {
      listener(change);
    }
  }

  void sourcesChanged() {
    final savedSource = _userSettings['source'];
    if (_lastNonAdultSource == null &&
        savedSource is String &&
        allowsSource(savedSource) &&
        !SourceSite.isAdult(savedSource)) {
      _lastNonAdultSource = savedSource;
    }
    _notify();
  }

  ({Map<String, int> follows, Map<String, int> history})
  missingSourceRecords() {
    Map<String, int> count(Iterable<String> sources) {
      final counts = <String, int>{};
      for (final source in sources) {
        if (!SourceSite.isAvailable(source)) {
          counts[source] = (counts[source] ?? 0) + 1;
        }
      }
      return counts;
    }

    if (locked) return (follows: const {}, history: const {});
    return (
      follows: count(_favorites.values.map((drama) => drama.source)),
      history: count(_history.values.map((entry) => entry.drama.source)),
    );
  }

  Future<void> _write(String name, Object? value, {bool flush = true}) async {
    try {
      await files.write(name, value, flush: flush);
    } catch (_) {
      throw StateError(tr('未能保存，原有记录已保留；请检查存储空间和权限后重试'));
    }
  }

  void _ensureSourceCacheCurrent() {
    final current = SourceSite.values;
    if (!identical(_cachedSourceValues, current)) {
      _cachedSourceValues = current;
      _cachedSources = null;
      _cachedHistory = null;
      _cachedFavorites = null;
      _libraryRevision++;
    }
  }

  String? get configurationError => _configurationError;
  List<LocalProfile> get profiles => List.unmodifiable(_profiles);
  LocalProfile get profile => _cachedProfile ??= _profiles.firstWhere(
    (profile) => profile.id == _current,
  );
  bool get locked => _locked || _configurationError != null;
  int get profileEpoch => _epoch;
  bool get forceLogin {
    if (_configurationError != null) return true;
    final admin = _profiles.firstWhere((profile) => profile.admin);
    return _forceLogin ?? admin.protected;
  }

  bool get canDownload => !locked && (profile.admin || profile.download);
  bool get canBrowse => !locked && (profile.admin || profile.browse);
  bool get canManageOtherFollows =>
      !locked && profile.admin && _profiles.any((profile) => !profile.admin);
  bool get adminProtected =>
      _profiles.firstWhere((profile) => profile.admin).protected;

  Future<void> verifyAdmin(String pin) => _queue(
    () => _checkPin(_profiles.firstWhere((profile) => profile.admin), pin),
  );

  Future<List<String>> eraseAll(Future<List<String>> Function() wipe) async {
    var leftover = const <String>[];
    await _queue(() async {
      _requireAdmin();
      leftover = await wipe();
      _erased = true;
      _favoriteRows.clear();
      _historyRows.clear();
      await preferences.clear();
    });
    return leftover;
  }

  bool allowsSource(String source) =>
      !locked &&
      SourceSite.isAvailable(source) &&
      profile.allows(source) &&
      sourceEnabled(source);
  List<SourceSite> get sources {
    _ensureSourceCacheCurrent();
    return _cachedSources ??= List.unmodifiable(
      SourceSite.values.where((site) => allowsSource(site.id)),
    );
  }

  List<SourceSite> get permittedSources => [
    for (final site in SourceSite.values)
      if (!locked && profile.allows(site.id)) site,
  ];

  bool sourceEnabled(String source) => switch (_settings['sourceSwitches']) {
    final Map switches when switches[source] is bool =>
      switches[source] as bool,
    _ => true,
  };

  Future<void> setSourceEnabled(String source, bool enabled) {
    if (!SourceSite.isAvailable(source)) {
      return Future.error(StateError(tr('站源无效')));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final switches = {..._map(_settings['sourceSwitches']), source: enabled};
      await _saveSettings({..._settings, 'sourceSwitches': switches});
    });
  }

  List<String> get sourceOrder =>
      _list(_settings['sourceOrder']).whereType<String>().toList();

  Future<void> setSourceOrder(List<String> order) {
    if (order.any((id) => !validSourceId(id))) {
      return Future.error(StateError(tr('站源无效')));
    }
    final epoch = _epoch;
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final merged = {
        ...order,
        ...sourceOrder,
      }.take(_maxModuleEntries).toList();
      await _saveSettings({..._settings, 'sourceOrder': merged});
    });
  }

  static List<ModuleSubscription> _readModuleSubscriptions(Object? rows) {
    if (rows is! List) throw FormatException(tr('仓库信息无效'));
    if (rows.length > maxModuleSubscriptions) {
      throw FormatException(tr('最多可订阅 {0} 个仓库', [maxModuleSubscriptions]));
    }
    final urls = <String>{};
    final subscriptions = <ModuleSubscription>[];
    for (final row in rows) {
      if (row is! Map) throw FormatException(tr('仓库信息无效'));
      final subscription = ModuleSubscription.fromJson(_record(row));
      if (!urls.add(subscription.url)) {
        throw FormatException(tr('仓库地址重复'));
      }
      subscriptions.add(subscription);
    }
    return subscriptions;
  }

  List<ModuleSubscription> get moduleSubscriptions {
    final rows = _settings['moduleSubscriptions'];
    if (rows == null) return const [];
    try {
      return _cachedModuleSubscriptions ??= List.unmodifiable(
        _readModuleSubscriptions(rows),
      );
    } on FormatException {
      return const [];
    }
  }

  String get selectedModuleIndexUrl {
    final selected = _settings['selectedModuleIndexUrl'];
    if (selected is! String || selected.isEmpty) return '';
    return moduleSubscriptions.any((item) => item.url == selected)
        ? selected
        : '';
  }

  Future<void> setModuleSubscriptions(
    List<ModuleSubscription> subscriptions, {
    required String selectedUrl,
  }) {
    final epoch = _epoch;
    final rows = [for (final item in subscriptions) item.toJson()];
    return _queue(() async {
      _requireAdmin();
      if (epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final normalized = _readModuleSubscriptions(rows);
      final selected = selectedUrl.isEmpty
          ? ''
          : normalizeModuleIndexUrl(selectedUrl);
      if (selected.isNotEmpty &&
          !normalized.any((item) => item.url == selected)) {
        throw FormatException(tr('所选仓库未订阅'));
      }
      await _saveSettings({
        ..._settings,
        'moduleSubscriptions': [for (final item in normalized) item.toJson()],
        'selectedModuleIndexUrl': selected,
      });
    });
  }

  List<String> _restoredModules = const [];
  Map<String, String> _restoredModuleOrigins = const {};
  List<ModuleSubscription> _restoredSubscriptions = const [];

  List<String> takeRestoredModules() {
    if (locked || !profile.admin) return const [];
    final modules = _restoredModules;
    _restoredModules = const [];
    return modules;
  }

  Map<String, String> takeRestoredModuleOrigins() {
    if (locked || !profile.admin) return const {};
    final origins = _restoredModuleOrigins;
    _restoredModuleOrigins = const {};
    return origins;
  }

  List<ModuleSubscription> takeRestoredSubscriptions() {
    if (locked || !profile.admin) return const [];
    final existing = {for (final item in moduleSubscriptions) item.url};
    final pending = _restoredSubscriptions;
    _restoredSubscriptions = const [];
    return pending.where((item) => !existing.contains(item.url)).toList();
  }

  Map<String, FollowCheck> get followChecks => Map.of(_followChecks);

  Future<void> saveFollowChecks(
    Map<String, FollowCheck> checks, {
    required int epoch,
  }) => _queue(() async {
    if (locked || epoch != _epoch) return;
    final kept = {
      for (final entry in _followChecks.entries)
        if (_favorites[entry.key] case final drama?
            when isIncognito(drama.source))
          entry.key: entry.value,
      for (final entry in checks.entries)
        if (_favorites[entry.key] case final drama?
            when !isIncognito(drama.source))
          entry.key: entry.value,
    };
    await _write(_userFile(_current, 'followChecks'), {
      for (final entry in kept.entries) entry.key: entry.value.toJson(),
    });
    _followChecks = kept;
  });

  List<WatchEntry> get history {
    _ensureSourceCacheCurrent();
    return _cachedHistory ??= List.unmodifiable(
      _history.values
          .where((entry) => allowsSource(entry.drama.source))
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)),
    );
  }

  List<Drama> get favorites {
    _ensureSourceCacheCurrent();
    return _cachedFavorites ??= List.unmodifiable(
      _favorites.values
          .where((drama) => allowsSource(drama.source))
          .toList()
          .reversed,
    );
  }

  WatchEntry? watched(String id) {
    final entry = _history[id];
    return entry != null && allowsSource(entry.drama.source) ? entry : null;
  }

  bool isFavorite(String id) =>
      _favorites[id] != null && allowsSource(_favorites[id]!.source);
  FollowState? following(String id) =>
      isFavorite(id) ? _followStates[id] : null;

  bool _backupFlag(String key) => switch (_settings[key]) {
    final bool value => value,
    _ => _backupFlagDefaults[key]!,
  };

  String get displayMode {
    final value = _settings['displayMode'];
    return _displayModes.contains(value) ? value as String : 'auto';
  }

  String get themeMode {
    final value = _settings['themeMode'];
    return _themeModes.contains(value) ? value as String : 'system';
  }

  String get language {
    final value = _settings['language'];
    return _languages.contains(value) ? value as String : 'zh';
  }

  bool get followSystemColor => _backupFlag('followSystemColor');
  ThemeColor get themeColor =>
      ThemeColor.byName(_settings['themeColor']) ?? ThemeColor.orange;
  DesktopCardSize get desktopCardSize => DesktopCardSize.values.firstWhere(
    (size) => size.name == _settings['desktopCardSize'],
    orElse: () => DesktopCardSize.standard,
  );
  bool get sideBarExpanded => preferences.getBool('sideBarExpanded') ?? true;
  bool get playerWide => preferences.getBool('playerWide') ?? false;
  double get playerVolume => preferences.getDouble('playerVolume') ?? 100;
  ({double left, double top, double extent})? get miniWindow {
    final values = preferences
        .getString('miniWindow')
        ?.split(',')
        .map(double.tryParse)
        .toList();
    if (values == null || values.length != 3 || values.contains(null)) {
      return null;
    }
    return (left: values[0]!, top: values[1]!, extent: values[2]!);
  }

  bool get televisionKeyboard => _backupFlag('televisionKeyboard');
  bool get historyTab => _backupFlag('historyTab');
  bool get exploreBanner => _backupFlag('exploreBanner');
  bool get pureBlack => _backupFlag('pureBlack');
  AndroidVideoOutput get androidVideoOutput =>
      AndroidVideoOutput.values.asNameMap()[_settings['androidVideoOutput']] ??
      AndroidVideoOutput.auto;
  bool get frameKeepAlive => _settings['frameKeepAlive'] == true;
  DockPreferences get dockPreferences =>
      _cachedDock ??= DockPreferences.fromJson(_map(_settings['dock']));
  HeaderPreferences get headerPreferences =>
      _cachedHeader ??= HeaderPreferences.fromJson(_map(_settings['header']));
  bool get translateContent => _backupFlag('translateContent');
  bool get blurCoversButton => _backupFlag('blurCoversButton');
  String get blurCoversLaunch => switch (_settings['blurCoversLaunch']) {
    final String mode when coverBlurLaunchModes.containsKey(mode) => mode,
    _ => switch (_settings['blurCoversOnLaunch']) {
      true => 'all',
      false => 'off',
      _ => 'adult',
    },
  };
  bool get blurAllCovers => _backupFlag('blurAllCovers');
  bool get checkUpdates => _backupFlag('checkUpdates');

  bool get _desktop => switch (defaultTargetPlatform) {
    TargetPlatform.windows ||
    TargetPlatform.macOS ||
    TargetPlatform.linux => true,
    _ => false,
  };
  int get maxConversionConcurrency => _desktop ? 8 : 4;

  int get conversionConcurrency {
    final value = _settings['conversionConcurrency'];
    if (value is int) return value.clamp(1, maxConversionConcurrency);
    if (_television) return 1;
    return _desktop ? 3 : 2;
  }

  Future<void> setConversionConcurrency(int value) => _queue(() async {
    _requireAdmin();
    await _saveSettings({
      ..._settings,
      'conversionConcurrency': value.clamp(1, maxConversionConcurrency),
    });
  });

  bool get autoExport => _backupFlag('exportAfterDownload');
  bool get deleteAfterAutoExport => _backupFlag('deleteAfterAutoExport');
  bool get deleteAfterManualExport => _backupFlag('deleteAfterManualExport');
  bool get shareUsage => _backupFlag('shareUsage');
  int get acceptedTerms => switch (_settings['acceptedTerms']) {
    final int version => version,
    _ => 0,
  };
  String get ignoredUpdate => switch (_settings['ignoredUpdate']) {
    final String version => version,
    _ => '',
  };

  String get incognitoBrowse {
    if (locked) return 'off';
    final value = _userSettings['incognitoBrowse'];
    return value is String && incognitoBrowseModes.containsKey(value)
        ? value
        : 'off';
  }

  bool isIncognito(String source) => switch (incognitoBrowse) {
    'all' => true,
    'adult' => SourceSite.isAdult(source),
    _ => false,
  };

  String get source {
    if (locked) return '';
    final transient = _incognitoSource;
    if (transient != null && allowsSource(transient)) return transient;
    final value = _userSettings['source'];
    final saved = value is String && allowsSource(value) ? value : null;
    if (saved != null &&
        !(incognitoBrowse == 'adult' && SourceSite.isAdult(saved))) {
      return saved;
    }
    if (incognitoBrowse == 'adult') {
      final safe = sources.where((site) => !site.adult).firstOrNull?.id;
      if (safe != null) return safe;
    }
    return sources.firstOrNull?.id ?? '';
  }

  DownloadPreferences get downloadPreferences {
    if (locked) return const DownloadPreferences();
    if (_cachedDownload case final cached?) return cached;
    try {
      return _cachedDownload = DownloadPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['downloadPreferences'] as Map),
      );
    } catch (_) {
      return _cachedDownload = const DownloadPreferences();
    }
  }

  PlaybackPreferences get playbackPreferences {
    if (locked) return const PlaybackPreferences();
    if (_cachedPlayback case final cached?) return cached;
    try {
      return _cachedPlayback = PlaybackPreferences.fromJson(
        Map<String, dynamic>.from(_userSettings['playback'] as Map),
      );
    } catch (_) {
      return _cachedPlayback = const PlaybackPreferences();
    }
  }

  List<String> get recentSearches {
    if (locked) return const [];
    return _list(
      _userSettings['recentSearches'],
    ).whereType<String>().take(webDavMaxRecentSearches).toList();
  }

  Map<String, Map<String, int>> _cleanDramaSkips(Object? raw) {
    final cleaned = <String, Map<String, int>>{};
    if (raw is! Map) return cleaned;
    for (final entry in raw.entries) {
      if (cleaned.length >= dramaSkipMaxEntries) break;
      final key = entry.key;
      final value = entry.value;
      if (key is! String || key.isEmpty || value is! Map) continue;
      final range = DramaSkipRange.fromJson(Map<String, dynamic>.from(value));
      if (!range.isEmpty) cleaned[key] = range.toJson();
    }
    return cleaned;
  }

  DramaSkipRange dramaSkip(String dramaId) {
    if (locked || dramaId.isEmpty) return DramaSkipRange.none;
    final raw = _userSettings['dramaSkips'];
    if (raw is! Map) return DramaSkipRange.none;
    final entry = raw[dramaId];
    if (entry is! Map) return DramaSkipRange.none;
    try {
      return DramaSkipRange.fromJson(Map<String, dynamic>.from(entry));
    } catch (_) {
      return DramaSkipRange.none;
    }
  }

  Future<void> setDramaSkip(
    String dramaId,
    DramaSkipRange range, {
    String source = '',
  }) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      if (dramaId.isEmpty) return;
      if (source.isNotEmpty && isIncognito(source)) return;
      final clean = range.normalized();
      final next = <String, Map<String, int>>{};
      if (!clean.isEmpty) next[dramaId] = clean.toJson();
      final existing = _cleanDramaSkips(_userSettings['dramaSkips']);
      for (final entry in existing.entries) {
        if (entry.key == dramaId) continue;
        if (next.length >= dramaSkipMaxEntries) break;
        next[entry.key] = entry.value;
      }
      final settings = {..._userSettings, 'dramaSkips': next};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify(libraryChanged: false);
    });
  }

  Future<void> _saveSettings(Map<String, Object?> settings) async {
    await _write(_settingsFile, settings);
    final reorder = !identical(
      _settings['sourceOrder'],
      settings['sourceOrder'],
    );
    final libraryChanged =
        reorder ||
        !identical(_settings['sourceSwitches'], settings['sourceSwitches']) ||
        _settings['language'] != settings['language'];
    _settings = settings;
    if (reorder) SourceSite.arrange(sourceOrder);
    _notify(libraryChanged: libraryChanged);
  }

  Future<void> _setting(String key, Object value) =>
      _queue(() => _saveSettings({..._settings, key: value}));

  Future<void> _userSetting(String key, Object value) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final settings = {..._userSettings, key: value};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _notify(libraryChanged: false);
    });
  }

  Future<void> rememberSearch(String text, {String source = ''}) {
    final query = text.trim();
    if (query.isEmpty || query.runes.length > webDavMaxSearchRunes) {
      return Future.value();
    }
    final epoch = _epoch;
    return _queue(() async {
      final incognito = source.isNotEmpty
          ? isIncognito(source)
          : incognitoBrowse == 'all';
      if (locked || incognito || epoch != _epoch) return;
      final key = recentSearchKey(query);
      final entries = [
        query,
        ...recentSearches.where((entry) => recentSearchKey(entry) != key),
      ].take(webDavMaxRecentSearches).toList();
      final settings = {..._userSettings, 'recentSearches': entries};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final maxUpdated = _syncMeta.searchUpdatedAt.values.fold(
        _syncMeta.searchClearedAt,
        (prev, value) => value > prev ? value : prev,
      );
      final updatedAt = nowMs > maxUpdated ? nowMs : maxUpdated + 1;
      final searchUpdated = Map<String, int>.of(_syncMeta.searchUpdatedAt);
      final searchDeleted = Map<String, int>.of(_syncMeta.searchDeletedAt);
      searchUpdated[key] = updatedAt;
      searchDeleted.remove(key);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          searchUpdatedAt: searchUpdated,
          searchDeletedAt: searchDeleted,
        ),
      );
      _notify(libraryChanged: false);
      _notifySync();
    });
  }

  Future<void> clearRecentSearches() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final settings = {..._userSettings, 'recentSearches': const <String>[]};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final maxExisting = _syncMeta.searchUpdatedAt.values.fold(
        _syncMeta.searchClearedAt,
        (prev, value) => value > prev ? value : prev,
      );
      final clearedAt = nowMs > maxExisting ? nowMs : maxExisting + 1;
      await _saveSyncMeta(
        _syncMeta.copyWith(
          searchUpdatedAt: const {},
          searchDeletedAt: const {},
          searchClearedAt: clearedAt,
        ),
      );
      _notify(libraryChanged: false);
      _notifySync();
    });
  }

  Future<void> forgetSearch(String query) {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final current = recentSearches;
      final entries = [
        for (final entry in current)
          if (entry != query) entry,
      ];
      if (entries.length == current.length) return;
      final settings = {..._userSettings, 'recentSearches': entries};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      final trimmed = query.trim();
      if (trimmed.isNotEmpty) {
        final key = recentSearchKey(trimmed);
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final searchUpdated = Map<String, int>.of(_syncMeta.searchUpdatedAt);
        final searchDeleted = Map<String, int>.of(_syncMeta.searchDeletedAt);
        final prevAt = searchUpdated.remove(key) ?? 0;
        searchDeleted[key] = nowMs > prevAt ? nowMs : prevAt + 1;
        await _saveSyncMeta(
          _syncMeta.copyWith(
            searchUpdatedAt: searchUpdated,
            searchDeletedAt: searchDeleted,
          ),
        );
      }
      _notify(libraryChanged: false);
      _notifySync();
    });
  }

  Future<void> setForceLogin(bool value) => _queue(() async {
    _requireAdmin();
    await _saveUsers(_profiles, _current, value);
    _forceLogin = value;
    _notify();
  });

  Future<void> setSource(String value) {
    if (!allowsSource(value)) {
      return Future.error(StateError(tr('当前用户没有此站源权限')));
    }
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      if (!allowsSource(value)) throw StateError(tr('当前用户没有此站源权限'));
      if (isIncognito(value)) {
        _incognitoSource = value;
        _notify();
        return;
      }
      final settings = {..._userSettings, 'source': value};
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _incognitoSource = null;
      if (!SourceSite.isAdult(value)) _lastNonAdultSource = value;
      _notify();
    });
  }

  Future<void> setIncognitoBrowse(String value) {
    if (!incognitoBrowseModes.containsKey(value)) return Future.value();
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) throw StateError(tr('当前用户已变更，请重试'));
      final settings = {..._userSettings, 'incognitoBrowse': value};
      var nextTransient = _incognitoSource;
      if (value == 'adult') {
        final saved = _userSettings['source'];
        if (saved is String && SourceSite.isAdult(saved)) {
          final fallback =
              _lastNonAdultSource != null &&
                  allowsSource(_lastNonAdultSource!) &&
                  !SourceSite.isAdult(_lastNonAdultSource!)
              ? _lastNonAdultSource
              : sources.where((site) => !site.adult).firstOrNull?.id;
          if (fallback != null) {
            settings['source'] = fallback;
            if (nextTransient == null && allowsSource(saved)) {
              nextTransient = saved;
            }
          }
        }
      }
      await _write(_userFile(_current, 'settings'), settings);
      _userSettings = settings;
      _incognitoSource =
          nextTransient != null &&
              allowsSource(nextTransient) &&
              isIncognito(nextTransient)
          ? nextTransient
          : null;
      _notify();
    });
  }

  Future<void> setDisplayMode(String value) => _displayModes.contains(value)
      ? _setting('displayMode', value)
      : Future.value();
  Future<void> setThemeMode(String value) => _themeModes.contains(value)
      ? _setting('themeMode', value)
      : Future.value();
  Future<void> setLanguage(String value) =>
      _languages.contains(value) ? _setting('language', value) : Future.value();
  Future<void> setFollowSystemColor(bool value) =>
      _setting('followSystemColor', value);
  Future<void> setThemeColor(ThemeColor value, {bool usePreset = false}) =>
      _queue(
        () => _saveSettings({
          ..._settings,
          'themeColor': value.name,
          if (usePreset) 'followSystemColor': false,
        }),
      );
  Future<void> setSideBarExpanded(bool value) => _queue(() async {
    await preferences.setBool('sideBarExpanded', value);
    _notify(libraryChanged: false);
  });
  Future<void> setPlayerWide(bool value) => _queue(() async {
    await preferences.setBool('playerWide', value);
    _notify(libraryChanged: false);
  });
  Future<void> setPlayerVolume(double value) =>
      _queue(() => preferences.setDouble('playerVolume', value));
  Future<void> setMiniWindow(
    ({double left, double top, double extent}) value,
  ) => _queue(
    () => preferences.setString(
      'miniWindow',
      '${value.left},${value.top},${value.extent}',
    ),
  );
  Future<void> setTelevisionKeyboard(bool value) =>
      _setting('televisionKeyboard', value);
  Future<void> setDesktopCardSize(DesktopCardSize size) =>
      _setting('desktopCardSize', size.name);
  Future<void> setHistoryTab(bool value) => _setting('historyTab', value);
  Future<void> setExploreBanner(bool value) => _setting('exploreBanner', value);
  Future<void> setPureBlack(bool value) => _setting('pureBlack', value);
  Future<void> setAndroidVideoOutput(AndroidVideoOutput value) =>
      _setting('androidVideoOutput', value.name);
  Future<void> setFrameKeepAlive(bool value) =>
      _setting('frameKeepAlive', value);
  Future<void> setDockPreferences(DockPreferences value) =>
      _setting('dock', value.toJson());
  Future<void> setHeaderPreferences(HeaderPreferences value) =>
      _setting('header', value.toJson());
  Future<void> setTranslateContent(bool value) =>
      _setting('translateContent', value);
  Future<void> setBlurCoversButton(bool value) =>
      _setting('blurCoversButton', value);
  Future<void> setBlurCoversLaunch(String value) =>
      coverBlurLaunchModes.containsKey(value)
      ? _setting('blurCoversLaunch', value)
      : Future.value();
  Future<void> setBlurAllCovers(bool value) => _setting('blurAllCovers', value);
  Future<void> setCheckUpdates(bool value) => _setting('checkUpdates', value);
  Future<void> setAutoExport(bool value) =>
      _setting('exportAfterDownload', value);
  Future<void> setDeleteAfterAutoExport(bool value) =>
      _setting('deleteAfterAutoExport', value);
  Future<void> setDeleteAfterManualExport(bool value) =>
      _setting('deleteAfterManualExport', value);
  Future<void> setShareUsage(bool value) => _setting('shareUsage', value);
  Future<void> setAcceptedTerms(int version) =>
      _setting('acceptedTerms', version);
  Future<void> setIgnoredUpdate(String version) =>
      _setting('ignoredUpdate', version);
  Future<void> setPlaybackPreferences(PlaybackPreferences value) {
    PlaybackPreferences.fromJson(value.toJson());
    return _userSetting('playback', value.toJson());
  }

  Future<void> setDownloadPreferences(DownloadPreferences value) {
    DownloadPreferences.fromJson(value.toJson());
    return _userSetting('downloadPreferences', value.toJson());
  }

  List<String> get _seriesWithNotices => _seasonAnchors ??= [
    for (final entry in _followStates.entries)
      if (entry.value.seriesSeasons.isNotEmpty) entry.key,
  ];

  void _replaceFavorites(
    Map<String, Drama> favorites,
    Map<String, FollowState> states,
  ) {
    _favorites = favorites;
    if (!identical(_followStates, states)) _seasonAnchors = null;
    _followStates = states;
    _cachedFavorites = null;
  }

  Future<void> _saveFavorites(
    Map<String, Drama> favorites,
    Map<String, FollowState> states,
  ) async {
    await _write(
      _userFile(_current, 'favorites'),
      FavoritesDocument(favorites, states, cache: _favoriteRows),
    );
    _replaceFavorites(favorites, states);
    _libraryRevision++;
  }

  Future<void> _saveHistory(
    Iterable<WatchEntry> entries, {
    bool flush = true,
  }) async {
    final rows = entries.toList();
    await _write(
      _userFile(_current, 'history'),
      HistoryDocument(rows, cache: _historyRows),
      flush: flush,
    );
    _history
      ..clear()
      ..addEntries(rows.map((entry) => MapEntry(entry.drama.id, entry)));
    _cachedHistory = null;
    _libraryRevision++;
  }

  Set<String> get _activeSearchKeys => {
    for (final entry in recentSearches)
      if (entry.trim().isNotEmpty) recentSearchKey(entry),
  };

  Future<void> _saveSyncMeta(SyncMeta meta) async {
    final pruned = meta.prune(
      activeFavoriteIds: _favorites.keys,
      activeSearchKeys: _activeSearchKeys,
    );
    await _write(_userFile(_current, 'syncMeta'), pruned.toJson());
    _syncMeta = pruned;
  }

  Future<void> toggleFavorite(Drama drama) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsSource(drama.source) || epoch != _epoch) return;
      final entries = Map.of(_favorites);
      final states = Map.of(_followStates);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt);
      final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
      if (entries.containsKey(drama.id)) {
        entries.remove(drama.id);
        states.remove(drama.id);
        favUpdated.remove(drama.id);
        favDeleted[drama.id] = nowMs;
      } else {
        if (entries.length >= 20000) throw StateError(tr('追剧数量已达上限，请先整理追剧'));
        entries[drama.id] = drama;
        states[drama.id] = FollowState.initial(drama);
        favUpdated[drama.id] = nowMs;
        favDeleted.remove(drama.id);
        for (final anchor in _seriesWithNotices) {
          final previous = _followStates[anchor]!;
          final pruned = previous.removeSeriesSeason(drama.id);
          if (!identical(pruned, previous)) states[anchor] = pruned;
        }
      }
      await _saveFavorites(entries, states);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          favoriteUpdatedAt: favUpdated,
          favoriteDeletedAt: favDeleted,
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<Set<String>> profilesFollowing(String dramaId) async {
    await _writes.catchError((Object _) {});
    _requireAdmin();
    final followed = <String>{};
    for (final profile in _profiles) {
      if (profile.admin) continue;
      for (final row in _rows((await _readFavorites(profile.id)).favorites)) {
        if (row['id'] != dramaId) continue;
        try {
          if (Drama.fromJson(row).id == dramaId) {
            followed.add(profile.id);
            break;
          }
        } catch (_) {}
      }
    }
    return followed;
  }

  Future<void> setFavoriteForProfile(
    String profileId,
    Drama drama, {
    required bool following,
  }) => _queue(() async {
    _requireAdmin();
    final target = _profiles
        .where((profile) => !profile.admin && profile.id == profileId)
        .firstOrNull;
    if (target == null) throw StateError(tr('用户不存在'));
    if (following &&
        (!SourceSite.isAvailable(drama.source) ||
            !sourceEnabled(drama.source) ||
            !target.allows(drama.source))) {
      throw StateError(tr('该用户未开放此站源'));
    }
    final collection = await _loadFavorites(target.id);
    final entries = collection.favorites;
    final states = collection.states;
    SyncMeta meta;
    try {
      meta = SyncMeta.fromJson(
        await _readFile(_userFile(target.id, 'syncMeta')),
      );
    } catch (_) {
      meta = const SyncMeta();
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final favUpdated = Map<String, int>.of(meta.favoriteUpdatedAt);
    final favDeleted = Map<String, int>.of(meta.favoriteDeletedAt);
    if (following) {
      if (!entries.containsKey(drama.id) && entries.length >= 20000) {
        throw StateError(tr('追剧数量已达上限，请先整理追剧'));
      }
      entries[drama.id] = drama;
      states.putIfAbsent(drama.id, () => FollowState.initial(drama));
      favUpdated[drama.id] = nowMs;
      favDeleted.remove(drama.id);
      for (final entry in states.entries) {
        if (entry.key == drama.id) continue;
        final pruned = entry.value.removeSeriesSeason(drama.id);
        if (!identical(pruned, entry.value)) states[entry.key] = pruned;
      }
    } else {
      entries.remove(drama.id);
      states.remove(drama.id);
      favUpdated.remove(drama.id);
      favDeleted[drama.id] = nowMs;
    }
    final pruned = meta
        .copyWith(favoriteUpdatedAt: favUpdated, favoriteDeletedAt: favDeleted)
        .prune(activeFavoriteIds: entries.keys);
    await _write(
      _userFile(target.id, 'favorites'),
      FavoritesDocument(entries, states),
    );
    await _write(_userFile(target.id, 'syncMeta'), pruned.toJson());
  });

  Future<void> removeFavorites(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_favorites[id] case final drama? when allowsSource(drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final favUpdated = Map<String, int>.of(_syncMeta.favoriteUpdatedAt)
        ..removeWhere((id, _) => removed.contains(id));
      final favDeleted = Map<String, int>.of(_syncMeta.favoriteDeletedAt);
      for (final id in removed) {
        favDeleted[id] = nowMs;
      }
      await _saveFavorites(
        Map.of(_favorites)..removeWhere((id, _) => removed.contains(id)),
        Map.of(_followStates)..removeWhere((id, _) => removed.contains(id)),
      );
      await _saveSyncMeta(
        _syncMeta.copyWith(
          favoriteUpdatedAt: favUpdated,
          favoriteDeletedAt: favDeleted,
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> markUpdatesRead(String id) => markUpdatesReadBatch([id]);

  Future<void> markUpdatesReadBatch(Iterable<String> ids) {
    final epoch = _epoch;
    final targets = ids.toSet();
    return _queue(() async {
      if (locked || epoch != _epoch || targets.isEmpty) return;
      final states = Map.of(_followStates);
      var changed = false;
      for (final id in targets) {
        if (!isFavorite(id)) continue;
        final favorite = _favorites[id];
        final current = states[id];
        if (favorite == null ||
            current == null ||
            isIncognito(favorite.source)) {
          continue;
        }
        final marked = current.markRead();
        if (!_sameFollowState(marked, current)) {
          states[id] = marked;
          changed = true;
        }
      }
      if (!changed) return;
      await _saveFavorites(_favorites, states);
      _notify();
      _notifySync();
    });
  }

  Future<void> observeFollowSeasons(
    String id,
    List<DramaSeason> seasons, {
    bool? baseline,
  }) => observeFollowSeasonsBatch({id: seasons}, baseline: baseline);

  Future<void> observeFollowSeasonsBatch(
    Map<String, List<DramaSeason>> batches, {
    bool? baseline,
  }) {
    final epoch = _epoch;
    final copied = Map<String, List<DramaSeason>>.of(batches);
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final expanded = Map<String, List<DramaSeason>>.of(copied);
      for (final list in copied.values) {
        if (list.length < 2) continue;
        for (final season in list) {
          final id = season.drama.id;
          if (_favorites.containsKey(id) && !expanded.containsKey(id)) {
            expanded[id] = list;
          }
        }
      }
      final states = Map.of(_followStates);
      final favoriteIds = _favorites.keys.toSet();
      final watchedIds = _history.keys.toSet();
      var changed = false;
      for (final entry in expanded.entries) {
        final favorite = _favorites[entry.key];
        final current = states[entry.key];
        if (favorite == null ||
            current == null ||
            !allowsSource(favorite.source) ||
            isIncognito(favorite.source)) {
          continue;
        }
        final updated = current.observeSeasons(
          anchorId: entry.key,
          seasons: entry.value,
          favoriteIds: favoriteIds,
          watchedIds: watchedIds,
          baseline: baseline,
        );
        if (!identical(updated, current)) {
          states[entry.key] = updated;
          changed = true;
        }
      }
      if (!changed) return;
      await _saveFavorites(_favorites, states);
      _notify();
      _notifySync(SyncChange.deferred);
    });
  }

  Future<void> saveWatch(WatchEntry entry, {bool quiet = false}) {
    final epoch = _epoch;
    return _queue(() async {
      if (!allowsSource(entry.drama.source) ||
          isIncognito(entry.drama.source) ||
          epoch != _epoch) {
        return;
      }
      final id = entry.drama.id;
      final latest = _history.values.firstOrNull;
      final previous = _history[id]?.drama;
      final current = previous == null
          ? entry
          : WatchEntry(
              drama: previous.merge(entry.drama),
              episode: entry.episode,
              position: entry.position,
              duration: entry.duration,
              updatedAt: entry.updatedAt,
            );
      final sorted = [
        for (final other in _history.values)
          if (other.drama.id != id) other,
        current,
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      await _saveHistory(sorted.take(300), flush: !quiet);
      if (_syncMeta.historyDeletedAt.containsKey(id)) {
        final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt)
          ..remove(id);
        await _saveSyncMeta(
          _syncMeta.copyWith(historyDeletedAt: historyDeleted),
        );
      }
      var changed =
          !quiet ||
          latest == null ||
          latest.drama.id != id ||
          latest.episode != current.episode ||
          !sameDrama(latest.drama, current.drama);
      var favorites = _favorites;
      var states = _followStates;
      if (states[id] case final following?) {
        final state = following.observe(current.drama);
        if (!_sameFollowState(state, following)) {
          states = Map.of(states)..[id] = state;
        }
        final favorite = _favorites[id]!;
        final merged = favorite.merge(current.drama);
        if (!sameDrama(merged, favorite)) {
          favorites = Map.of(_favorites)..[id] = merged;
        }
      }
      for (final anchor in _seriesWithNotices) {
        if (anchor == id) continue;
        final previousState = _followStates[anchor]!;
        final marked = previousState.markSeriesSeasonRead(id);
        if (!identical(marked, previousState)) {
          if (identical(states, _followStates)) states = Map.of(states);
          states[anchor] = marked;
        }
      }
      if (!identical(states, _followStates) ||
          !identical(favorites, _favorites)) {
        await _saveFavorites(favorites, states);
        changed = true;
      }
      if (changed) _notify();
      _notifySync(SyncChange.progress);
    });
  }

  Future<void> clearHistory() {
    final epoch = _epoch;
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final clearedAt = nowMs > _syncMeta.historyClearedAt
          ? nowMs
          : _syncMeta.historyClearedAt;
      await _saveHistory(const []);
      await _saveSyncMeta(
        _syncMeta.copyWith(
          historyClearedAt: clearedAt,
          historyDeletedAt: const {},
        ),
      );
      _notify();
      _notifySync();
    });
  }

  Future<void> removeHistory(Set<String> ids) {
    final epoch = _epoch;
    return _queue(() async {
      if (epoch != _epoch) return;
      final removed = {
        for (final id in ids)
          if (_history[id] case final entry?
              when allowsSource(entry.drama.source))
            id,
      };
      if (removed.isEmpty) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final historyDeleted = Map<String, int>.of(_syncMeta.historyDeletedAt);
      for (final id in removed) {
        historyDeleted[id] = nowMs;
      }
      await _saveHistory(
        _history.values.where((entry) => !removed.contains(entry.drama.id)),
      );
      await _saveSyncMeta(_syncMeta.copyWith(historyDeletedAt: historyDeleted));
      _notify();
      _notifySync();
    });
  }

  Future<void> refreshDrama(Drama drama) => refreshDramas([drama]);

  Future<void> refreshDramas(Iterable<Drama> dramas) {
    final epoch = _epoch;
    final updates = dramas.toList();
    return _queue(() async {
      if (locked || epoch != _epoch) return;
      Map<String, Drama>? favorites;
      Map<String, WatchEntry>? history;
      Map<String, FollowState>? states;
      for (final drama in updates) {
        if (!allowsSource(drama.source) || isIncognito(drama.source)) continue;
        if ((favorites?[drama.id] ?? _favorites[drama.id])
            case final favorite?) {
          final merged = favorite.merge(drama);
          if (!sameDrama(merged, favorite)) {
            (favorites ??= Map.of(_favorites))[drama.id] = merged;
          }
          final previousState = states?[drama.id] ?? _followStates[drama.id]!;
          final nextState = previousState.observe(merged);
          if (!_sameFollowState(nextState, previousState)) {
            (states ??= Map.of(_followStates))[drama.id] = nextState;
          }
        }
        if ((history?[drama.id] ?? _history[drama.id]) case final watched?) {
          final merged = watched.drama.merge(drama);
          if (!sameDrama(merged, watched.drama)) {
            (history ??= Map.of(_history))[drama.id] = WatchEntry(
              drama: merged,
              episode: watched.episode,
              position: watched.position,
              duration: watched.duration,
              updatedAt: watched.updatedAt,
            );
          }
        }
      }
      if (favorites == null && history == null && states == null) return;
      if (favorites != null || states != null) {
        await _saveFavorites(favorites ?? _favorites, states ?? _followStates);
      }
      if (history != null) await _saveHistory(history.values);
      _notify();
      _notifySync(SyncChange.deferred);
    });
  }

  Future<void> waitForPendingWrites() => _writes.catchError((Object _) {});

  Future<SyncSnapshot> exportSyncSnapshot() async {
    await waitForPendingWrites();
    if (locked) throw StateError(tr('当前用户已锁定，无法同步'));
    final history = _history.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return SyncSnapshot(
      history: history,
      favorites: _favorites.values.toList(),
      followStates: Map<String, FollowState>.of(_followStates),
      recentSearches: recentSearches,
      meta: _syncMeta,
      updatedAt: DateTime.now(),
    );
  }

  Future<bool> applySyncSnapshot(
    SyncSnapshot snapshot, {
    required int epoch,
    bool Function()? stillCurrent,
  }) async {
    var applied = false;
    await _queue(() async {
      if (locked || epoch != _epoch || stillCurrent?.call() == false) return;
      final favorites = {
        for (final drama in snapshot.favorites) drama.id: drama,
      };
      final states = <String, FollowState>{
        for (final drama in snapshot.favorites)
          drama.id:
              snapshot.followStates[drama.id] ?? FollowState.initial(drama),
      };
      final history = snapshot.history.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final searches = snapshot.recentSearches
          .take(webDavMaxRecentSearches)
          .toList();
      final activeSearchKeys = {
        for (final entry in searches)
          if (entry.trim().isNotEmpty) recentSearchKey(entry),
      };
      final prunedMeta = snapshot.meta.prune(
        activeFavoriteIds: favorites.keys,
        activeSearchKeys: activeSearchKeys,
      );
      final nextUserSettings = {..._userSettings, 'recentSearches': searches};
      await _write(
        _userFile(_current, 'favorites'),
        FavoritesDocument(favorites, states, cache: _favoriteRows),
      );
      await _write(
        _userFile(_current, 'history'),
        HistoryDocument(
          history.take(webDavMaxHistory).toList(),
          cache: _historyRows,
        ),
      );
      await _write(_userFile(_current, 'settings'), nextUserSettings);
      await _write(_userFile(_current, 'syncMeta'), prunedMeta.toJson());
      _replaceFavorites(favorites, states);
      _history
        ..clear()
        ..addEntries(
          history
              .take(webDavMaxHistory)
              .map((entry) => MapEntry(entry.drama.id, entry)),
        );
      _userSettings = nextUserSettings;
      _syncMeta = prunedMeta;
      applied = true;
      _notify();
    });
    return applied;
  }

  void _requireAdmin() {
    if (locked || !profile.admin) throw StateError(tr('仅管理员可以修改此设置'));
  }

  Future<void> _checkPin(LocalProfile target, String pin) async {
    if (DateTime.now().isBefore(_retryAfter)) {
      throw StateError(tr('密码输入过于频繁，请稍后再试'));
    }
    if (!await checkProfilePin(target, pin)) {
      _failures++;
      if (_failures >= 3) {
        _retryAfter = DateTime.now().add(
          Duration(seconds: (_failures * 2).clamp(0, 30)),
        );
      }
      throw StateError(tr('密码不正确'));
    }
    _failures = 0;
  }

  Future<void> _saveUsers(
    List<LocalProfile> profiles,
    String active,
    bool? forceLogin,
  ) => _write(_usersFile, {
    'profiles': [for (final profile in profiles) profile.toJson()],
    'active': active,
    'forceLogin': ?forceLogin,
  });

  Future<void> switchProfile(String id, {String pin = ''}) => _queue(() async {
    if (_configurationError != null) throw StateError(_configurationError!);
    final target = _profiles.firstWhere((profile) => profile.id == id);
    await _checkPin(target, pin);
    await _saveUsers(_profiles, id, _forceLogin);
    _current = id;
    _locked = false;
    try {
      await _loadUser();
    } on FileSystemException catch (error) {
      DiaryService.add(
        '[存储] 读写本地记录失败，原有记录已保留：${error.runtimeType} errno=${error.osError?.errorCode}',
      );
      _block(_unreadable);
    }
    _epoch++;
    _notify();
  });
  void lock() {
    if (!profile.protected) return;
    _locked = true;
    _incognitoSource = null;
    _lastNonAdultSource = null;
    _epoch++;
    _notify();
  }

  Future<void> saveProfile({
    String? id,
    required String name,
    required List<String> sources,
    required bool download,
    bool browse = true,
    String? pin,
  }) => _queue(() async {
    _requireAdmin();
    final old = _profiles.where((profile) => profile.id == id).firstOrNull;
    final targetId = old?.id ?? randomProfileToken();
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanName.length > 40) {
      throw StateError(tr('用户名需要 1 至 40 个字符'));
    }
    if (sources.any((source) => !validSourceId(source))) {
      throw StateError(tr('站源无效'));
    }
    if (old == null && _profiles.length >= 20) {
      throw StateError(tr('最多支持 20 个本地用户'));
    }
    var salt = old?.salt ?? '', hash = old?.pinHash ?? '';
    if (pin != null) {
      if (pin.isEmpty) {
        salt = '';
        hash = '';
      } else {
        if (pin.length < 6 || pin.length > 128) {
          throw StateError(tr('密码需要 6 至 128 个字符'));
        }
        salt = randomProfileToken();
        hash = await _pinHasher(pin, salt);
      }
    }
    _requireAdmin();
    final updated = LocalProfile(
      id: targetId,
      name: cleanName,
      useDefaultName: old?.useDefaultName == true && old?.name == cleanName,
      admin: targetId == 'default',
      sources: sources.toSet().toList(),
      download: download,
      browse: targetId == 'default' ? true : browse,
      salt: salt,
      pinHash: hash,
    );
    final profiles =
        [
          for (final profile in _profiles)
            if (profile.id != targetId) profile,
          updated,
        ]..sort(
          (a, b) => a.admin
              ? -1
              : b.admin
              ? 1
              : a.name.compareTo(b.name),
        );
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    _notify();
  });
  Future<void> deleteProfile(String id) => _queue(() async {
    _requireAdmin();
    if (id == 'default') throw StateError(tr('不能删除管理员'));
    final profiles = _profiles.where((profile) => profile.id != id).toList();
    await _saveUsers(profiles, _current, _forceLogin);
    _profiles = profiles;
    await files.remove('users/$id').catchError((Object _) {});
    _notify();
  });

  Future<String> exportBackup({
    Iterable<String> modules = const [],
    Map<String, String> moduleOrigins = const {},
  }) async {
    await _writes.catchError((Object _) {});
    _requireAdmin();
    final moduleIds = modules.where(validSourceId).toSet();
    final subscriptions = moduleSubscriptions;
    final libraries = <String, Object?>{};
    for (final profile in _profiles) {
      Future<Object?> read(String name) =>
          _readFile(_userFile(profile.id, name));
      final settings = _map(await read('settings'));
      final collection = await _readFavorites(profile.id);
      final favorites = collection.favorites;
      final ids = {
        for (final row in favorites)
          if (row is Map) row['id'],
      };
      libraries[profile.id] = {
        'history': _list(await read('history')),
        'favorites': favorites,
        'followStates': collection.states
          ..removeWhere((id, _) => !ids.contains(id)),
        'source': settings['source'] is String ? settings['source'] : '',
        if (settings['incognitoBrowse'] case final String mode
            when incognitoBrowseModes.containsKey(mode))
          'incognitoBrowse': mode,
        'playback': _map(settings['playback']),
        'downloadPreferences': _map(settings['downloadPreferences']),
        'recentSearches': _list(settings['recentSearches']),
        'dramaSkips': _cleanDramaSkips(settings['dramaSkips']),
      };
    }
    final content = jsonEncode({
      'schema': 1,
      'app': 'zhenguojian',
      'profiles': _profiles.map((profile) => profile.toJson()).toList(),
      for (final key in _backupFlagDefaults.keys) key: _backupFlag(key),
      'displayMode': displayMode,
      'themeMode': themeMode,
      'language': language,
      'themeColor': themeColor.name,
      'blurCoversLaunch': blurCoversLaunch,
      'dock': dockPreferences.toJson(),
      'header': headerPreferences.toJson(),
      'forceLogin': forceLogin,
      'sourceSwitches': _map(_settings['sourceSwitches']),
      'sourceOrder': sourceOrder,
      'modules': moduleIds.toList(),
      'moduleOrigins': {
        for (final id in moduleIds)
          if (moduleOrigins[id] case final url?
              when url.isNotEmpty && id != hongguoSourceId)
            id: normalizeModuleIndexUrl(url),
      },
      if (subscriptions.isNotEmpty)
        'moduleSubscriptions': [
          for (final item in subscriptions) item.toJson(),
        ],
      'libraries': libraries,
    });
    if (utf8.encode(content).length > 8 * 1024 * 1024) {
      throw StateError(tr('备份超过 8 MiB 保存上限，请先整理记录；尚未写出备份文件'));
    }
    validateBackup(content);
    return content;
  }

  Map<String, dynamic> validateBackup(String content) {
    if (utf8.encode(content).length > 8 * 1024 * 1024) {
      throw FormatException(tr('备份文件过大'));
    }
    final data = jsonDecode(content) as Map<String, dynamic>;
    if (data['schema'] != 1 || data['app'] != 'zhenguojian') {
      throw FormatException(tr('不支持的备份格式'));
    }
    final profiles = _readProfiles(data['profiles']);
    if (data.containsKey('themeMode') &&
        !_themeModes.contains(data['themeMode'])) {
      throw FormatException(tr('备份主题设置无效'));
    }
    if (data.containsKey('language') &&
        !_languages.contains(data['language'])) {
      throw FormatException(tr('备份语言设置无效'));
    }
    if (data.containsKey('followSystemColor') &&
            data['followSystemColor'] is! bool ||
        data.containsKey('themeColor') &&
            ThemeColor.byName(data['themeColor']) == null) {
      throw FormatException(tr('备份主题色设置无效'));
    }
    if (data.containsKey('blurCoversLaunch') &&
        !coverBlurLaunchModes.containsKey(data['blurCoversLaunch'])) {
      throw FormatException(tr('备份封面模糊设置无效'));
    }
    if (data.containsKey('dock') &&
        !DockPreferences.isValidBackupJson(data['dock'])) {
      throw FormatException(tr('备份底栏设置无效'));
    }
    if (data.containsKey('header') &&
        !HeaderPreferences.isValidBackupJson(data['header'])) {
      throw FormatException(tr('备份顶栏设置无效'));
    }
    if (data.containsKey('forceLogin') && data['forceLogin'] is! bool) {
      throw FormatException(tr('备份登录设置无效'));
    }
    if ({
      ..._backupFlagDefaults.keys,
      'blurCoversOnLaunch',
    }.any((key) => data.containsKey(key) && data[key] is! bool)) {
      throw FormatException(tr('备份设置无效'));
    }
    if (data['sourceSwitches'] case final Object switches) {
      if (switches is! Map ||
          switches.length > _maxModuleEntries ||
          switches.entries.any(
            (entry) =>
                entry.key is! String ||
                !validSourceId(entry.key as String) ||
                entry.value is! bool,
          )) {
        throw FormatException(tr('备份站源设置无效'));
      }
    }
    if (data['sourceOrder'] case final Object order) {
      if (order is! List ||
          order.length > _maxModuleEntries ||
          order.any((id) => id is! String || !validSourceId(id))) {
        throw FormatException(tr('备份站源顺序无效'));
      }
    }
    if (data['modules'] case final Object modules) {
      if (modules is! List ||
          modules.length > _maxModuleEntries ||
          modules.any((id) => id is! String || !validSourceId(id))) {
        throw FormatException(tr('备份模块列表无效'));
      }
    }
    if (data.containsKey('moduleOrigins')) {
      final origins = data['moduleOrigins'];
      if (origins is! Map || origins.length > _maxModuleEntries) {
        throw FormatException(tr('备份模块来源无效'));
      }
      final ids = _list(data['modules']).toSet();
      final normalized = <String, String>{};
      for (final entry in origins.entries) {
        final id = entry.key;
        final url = entry.value;
        if (id == hongguoSourceId || !ids.contains(id) || url is! String) {
          throw FormatException(tr('备份模块来源无效'));
        }
        normalized[id] = normalizeModuleIndexUrl(url);
      }
      data['moduleOrigins'] = normalized;
    }
    if (data.containsKey('moduleSubscriptions')) {
      _readModuleSubscriptions(data['moduleSubscriptions']);
    }
    final libraries = data['libraries'] as Map;
    for (final profile in profiles) {
      final library = libraries[profile.id] as Map;
      final history = library['history'] as List,
          favorites = library['favorites'] as List;
      if (history.length > 300 || favorites.length > 20000) {
        throw FormatException(tr('备份记录过多'));
      }
      for (final row in history) {
        WatchEntry.fromJson(Map<String, dynamic>.from(row as Map));
      }
      for (final row in favorites) {
        Drama.fromJson(Map<String, dynamic>.from(row as Map));
      }
      final states = library['followStates'] as Map? ?? {};
      final favoriteIds = favorites.map((row) => (row as Map)['id']).toSet();
      if (states.length > 20000 ||
          states.keys.any((id) => id is! String || !favoriteIds.contains(id))) {
        throw FormatException(tr('备份追剧状态无效'));
      }
      for (final row in states.values) {
        FollowState.fromJson(Map<String, dynamic>.from(row as Map));
      }
      if (library['source'] is! String) {
        throw FormatException(tr('备份设置无效'));
      }
      if (library.containsKey('incognitoBrowse') &&
          !incognitoBrowseModes.containsKey(library['incognitoBrowse'])) {
        throw FormatException(tr('备份无痕浏览设置无效'));
      }
      PlaybackPreferences.fromJson(
        Map<String, dynamic>.from(library['playback'] as Map? ?? {}),
      );
      DownloadPreferences.fromJson(
        Map<String, dynamic>.from(library['downloadPreferences'] as Map? ?? {}),
      );
      final searches = library['recentSearches'] as List? ?? [];
      if (searches.length > webDavMaxRecentSearches ||
          searches.any(
            (value) =>
                value is! String || value.runes.length > webDavMaxSearchRunes,
          )) {
        throw FormatException(tr('备份搜索记录无效'));
      }
      if (library.containsKey('dramaSkips')) {
        final skips = library['dramaSkips'];
        if (skips is! Map || skips.length > dramaSkipMaxEntries) {
          throw FormatException(tr('备份跳过片头片尾设置无效'));
        }
        for (final entry in skips.entries) {
          if (entry.key is! String ||
              (entry.key as String).isEmpty ||
              entry.value is! Map) {
            throw FormatException(tr('备份跳过片头片尾设置无效'));
          }
          final item = entry.value as Map;
          for (final field in const ['intro', 'outro']) {
            if (!item.containsKey(field)) continue;
            final value = item[field];
            if (value is! num ||
                !value.isFinite ||
                value < 0 ||
                value > dramaSkipMaxSeconds) {
              throw FormatException(tr('备份跳过片头片尾设置无效'));
            }
          }
        }
      }
    }
    return data;
  }

  Future<void> _installBackup(Map<String, dynamic> data) async {
    final profiles = _readProfiles(data['profiles']);
    final libraries = data['libraries'] as Map;
    final subscriptions = _readModuleSubscriptions(
      data['moduleSubscriptions'] ?? const [],
    );
    final settings = _configurationError == null
        ? _settings
        : await _readMap(_settingsFile);
    final contents = <String, Object?>{
      _settingsFile: {
        ...settings,
        'displayMode': _displayModes.contains(data['displayMode'])
            ? data['displayMode']
            : 'auto',
        if (data['themeMode'] case final String mode) 'themeMode': mode,
        if (data['language'] case final String language) 'language': language,
        if (ThemeColor.byName(data['themeColor']) case final color?)
          'themeColor': color.name,
        for (final key in _backupFlagDefaults.keys)
          if (data[key] case final bool value) key: value,
        if (data['sourceSwitches'] case final Map switches)
          'sourceSwitches': switches,
        if (data['sourceOrder'] case final List order) 'sourceOrder': order,
        if (data['blurCoversLaunch'] case final String mode)
          'blurCoversLaunch': mode
        else if (data['blurCoversOnLaunch'] case final bool launch)
          'blurCoversLaunch': launch ? 'all' : 'off',
        if (data['dock'] case final Map dock)
          'dock': DockPreferences.fromJson(
            Map<String, dynamic>.from(dock),
          ).toJson(),
        if (data['header'] case final Map header)
          'header': HeaderPreferences.fromJson(
            Map<String, dynamic>.from(header),
          ).toJson(),
      },
      _usersFile: {
        'profiles': [for (final profile in profiles) profile.toJson()],
        'active': profiles.firstWhere((profile) => profile.admin).id,
        if (data['forceLogin'] case final bool force) 'forceLogin': force,
      },
    };
    for (final profile in profiles) {
      final library = libraries[profile.id] as Map;
      contents.addAll({
        _userFile(profile.id, 'history'): library['history'],
        _userFile(profile.id, 'favorites'): {
          'favorites': library['favorites'],
          'followStates': library['followStates'] ?? {},
        },
        _userFile(profile.id, 'followChecks'): const {},
        _userFile(profile.id, 'settings'): {
          'source': library['source'],
          if (library['incognitoBrowse'] case final String mode
              when incognitoBrowseModes.containsKey(mode))
            'incognitoBrowse': mode,
          'playback': library['playback'] ?? {},
          'downloadPreferences': library['downloadPreferences'] ?? {},
          'recentSearches': library['recentSearches'] ?? [],
          'dramaSkips': _cleanDramaSkips(library['dramaSkips']),
        },
      });
    }
    try {
      await files.replaceAll(contents);
    } catch (_) {
      throw StateError(tr('未能保存，原有记录已保留；请检查存储空间和权限后重试'));
    }
    await _removeLegacy();
    await _initialize();
    _restoredModules = [
      if (data['modules'] case final List modules) ...modules.cast<String>(),
    ];
    _restoredModuleOrigins =
        data['moduleOrigins'] as Map<String, String>? ?? const {};
    _restoredSubscriptions = subscriptions;
    _epoch++;
    _notify();
  }

  Future<void> importBackup(String content) => _queue(() async {
    _requireAdmin();
    await _installBackup(validateBackup(content));
  });

  Future<LocalProfile?> _originalAdmin() async {
    Object? records;
    try {
      final users = await files.read(_usersFile);
      if (users is Map) records = users['profiles'];
    } catch (_) {}
    if (records == null) {
      try {
        final raw = preferences.getString(LocalSnapshot.storageKey);
        final values = raw == null
            ? null
            : (jsonDecode(raw) as Map)['values'] as Map;
        records = jsonDecode(
          (values?['profiles'] as String?) ??
              preferences.getString('profiles') ??
              '[]',
        );
      } catch (_) {}
    }
    for (final row in _list(records)) {
      if (row is Map && row['admin'] == true) {
        try {
          return LocalProfile.fromJson(Map<String, dynamic>.from(row));
        } catch (_) {}
      }
    }
    return null;
  }

  Future<void> recoverBackup(String content, {required String pin}) =>
      _queue(() async {
        if (_configurationError == null) throw StateError(tr('请从设置中恢复备份'));
        final data = validateBackup(content);
        final originalAdmin = await _originalAdmin();
        final backupAdmin = _readProfiles(
          data['profiles'],
        ).firstWhere((profile) => profile.admin);
        final verifier = originalAdmin?.protected == true
            ? originalAdmin!
            : backupAdmin;
        if (!verifier.protected) {
          throw StateError(tr('无法验证管理员身份，请使用包含管理员密码的备份恢复'));
        }
        await _checkPin(verifier, pin);
        await _installBackup(data);
      });

  Future<String> exportRecoveryData() async {
    if (_configurationError == null) throw StateError(tr('请从设置中导出备份'));
    return jsonEncode({
      'app': 'zhenguojian',
      'recovery': true,
      'values': {
        for (final key in preferences.getKeys())
          if (LocalSnapshot.legacy(key)) key: preferences.get(key),
      },
      'files': await files.dump(),
    });
  }

  Future<void> reload() => _queue(() async {
    final previousProfiles = _configurationError == null
        ? jsonEncode(_profiles)
        : null;
    final previousId = _current;
    final previousLocked = locked;
    await preferences.reload();
    await _initialize();
    if (_configurationError == null &&
        previousProfiles == jsonEncode(_profiles) &&
        previousId == _current) {
      _locked = previousLocked;
    } else {
      _epoch++;
    }
    _notify();
  });

  Future<void> _queue(Future<void> Function() action) {
    _writes = _writes
        .catchError((Object _) {})
        .then((_) => _erased ? null : action());
    return _writes;
  }

  @override
  void dispose() {
    _disposed = true;
    _favoriteRows.clear();
    _historyRows.clear();
    _syncListeners.clear();
    _appConfig.dispose();
    super.dispose();
  }
}
