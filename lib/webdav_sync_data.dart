import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'app_build.dart';
import 'app_language.dart';
import 'catalog_sort.dart';
import 'follow_state.dart';
import 'models.dart';

const webDavMaxSyncBytes = 8 * 1024 * 1024;
const webDavMaxHistory = 300;
const webDavMaxFavorites = 20000;
const webDavMaxRecentSearches = 100;
const webDavMaxSearchRunes = 80;
const _maxTombstones = 2000;
const _tombstoneMaxAgeMs = 90 * 24 * 60 * 60 * 1000;
const _syncSchema = 1;
const _syncApp = 'zhenguojian';

String recentSearchKey(String query) {
  final normalized = normalizedSearchText(query);
  return normalized.isNotEmpty ? normalized : query.trim();
}

class WebDavConfig {
  const WebDavConfig({
    this.url = '',
    this.directory = appSlug,
    this.username = '',
    this.password = '',
    this.autoSync = true,
  });

  final String url;
  final String directory;
  final String username;
  final String password;
  final bool autoSync;

  bool get configured => url.trim().isNotEmpty;

  WebDavConfig copyWith({
    String? url,
    String? directory,
    String? username,
    String? password,
    bool? autoSync,
  }) => WebDavConfig(
    url: url ?? this.url,
    directory: directory ?? this.directory,
    username: username ?? this.username,
    password: password ?? this.password,
    autoSync: autoSync ?? this.autoSync,
  );

  Uri baseUri() {
    final raw = url.trim();
    final parsed = Uri.tryParse(raw);
    if (raw.isEmpty ||
        raw.length > 2048 ||
        parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      throw FormatException(tr('请填写以 http:// 或 https:// 开头的 WebDAV 地址'));
    }
    var cleanPath = parsed.path;
    if (cleanPath.isEmpty) {
      cleanPath = '/';
    } else if (!cleanPath.endsWith('/')) {
      cleanPath = '$cleanPath/';
    }
    return Uri(
      scheme: parsed.scheme,
      host: parsed.host,
      port: parsed.hasPort ? parsed.port : null,
      path: cleanPath,
    );
  }

  List<String> directorySegments() {
    final trimmed = directory.trim().replaceAll(r'\', '/');
    if (trimmed.isEmpty) return const [];
    final segments = <String>[];
    for (final part in trimmed.split('/')) {
      final clean = part.trim();
      if (clean.isEmpty) continue;
      if (clean == '.' ||
          clean == '..' ||
          clean.length > 128 ||
          clean.codeUnits.any((c) => c < 0x20 || c == 0x7f)) {
        throw FormatException(tr('远程目录格式无效'));
      }
      segments.add(clean);
    }
    if (segments.length > 16) throw FormatException(tr('远程目录层级过深'));
    return segments;
  }

  List<Uri> directoryUris() {
    final base = baseUri();
    final baseSegments = base.pathSegments.where((s) => s.isNotEmpty).toList();
    final sub = directorySegments();
    final uris = <Uri>[];
    for (var i = 0; i < sub.length; i++) {
      uris.add(
        base.replace(
          pathSegments: [...baseSegments, ...sub.sublist(0, i + 1), ''],
        ),
      );
    }
    return uris;
  }

  Uri targetDirectoryUri() {
    final dirs = directoryUris();
    return dirs.isEmpty ? baseUri() : dirs.last;
  }

  Uri fileUri(String fileName) {
    final dir = targetDirectoryUri();
    final segments = dir.pathSegments.where((s) => s.isNotEmpty).toList();
    return dir.replace(pathSegments: [...segments, fileName]);
  }

  String get displayLocation {
    if (!configured) return tr('未配置');
    try {
      final uri = targetDirectoryUri();
      final text = uri.toString();
      return text.endsWith('/') && uri.path.length > 1
          ? text.substring(0, text.length - 1)
          : text;
    } catch (_) {
      return url.trim();
    }
  }

  void validate() {
    baseUri();
    directorySegments();
    if (username.length > 256 || password.length > 512) {
      throw FormatException(tr('账号或密码过长'));
    }
  }

  Map<String, dynamic> toJson() => {
    'url': url.trim(),
    'directory': directory.trim(),
    'username': username,
    'password': password,
    'autoSync': autoSync,
  };

  factory WebDavConfig.fromJson(Map<String, dynamic> json) => WebDavConfig(
    url: json['url'] is String ? json['url'] as String : '',
    directory: json['directory'] is String
        ? json['directory'] as String
        : appSlug,
    username: json['username'] is String ? json['username'] as String : '',
    password: json['password'] is String ? json['password'] as String : '',
    autoSync: json['autoSync'] is bool ? json['autoSync'] as bool : true,
  );

  @override
  bool operator ==(Object other) =>
      other is WebDavConfig &&
      url == other.url &&
      directory == other.directory &&
      username == other.username &&
      password == other.password &&
      autoSync == other.autoSync;

  @override
  int get hashCode => Object.hash(url, directory, username, password, autoSync);
}

class SyncMeta {
  const SyncMeta({
    this.favoriteUpdatedAt = const {},
    this.favoriteDeletedAt = const {},
    this.historyDeletedAt = const {},
    this.historyClearedAt = 0,
    this.searchUpdatedAt = const {},
    this.searchDeletedAt = const {},
    this.searchClearedAt = 0,
  });

  final Map<String, int> favoriteUpdatedAt;
  final Map<String, int> favoriteDeletedAt;
  final Map<String, int> historyDeletedAt;
  final int historyClearedAt;
  final Map<String, int> searchUpdatedAt;
  final Map<String, int> searchDeletedAt;
  final int searchClearedAt;

  bool get isEmpty =>
      favoriteUpdatedAt.isEmpty &&
      favoriteDeletedAt.isEmpty &&
      historyDeletedAt.isEmpty &&
      historyClearedAt == 0 &&
      searchUpdatedAt.isEmpty &&
      searchDeletedAt.isEmpty &&
      searchClearedAt == 0;

  SyncMeta copyWith({
    Map<String, int>? favoriteUpdatedAt,
    Map<String, int>? favoriteDeletedAt,
    Map<String, int>? historyDeletedAt,
    int? historyClearedAt,
    Map<String, int>? searchUpdatedAt,
    Map<String, int>? searchDeletedAt,
    int? searchClearedAt,
  }) => SyncMeta(
    favoriteUpdatedAt: favoriteUpdatedAt ?? this.favoriteUpdatedAt,
    favoriteDeletedAt: favoriteDeletedAt ?? this.favoriteDeletedAt,
    historyDeletedAt: historyDeletedAt ?? this.historyDeletedAt,
    historyClearedAt: historyClearedAt ?? this.historyClearedAt,
    searchUpdatedAt: searchUpdatedAt ?? this.searchUpdatedAt,
    searchDeletedAt: searchDeletedAt ?? this.searchDeletedAt,
    searchClearedAt: searchClearedAt ?? this.searchClearedAt,
  );

  SyncMeta prune({
    DateTime? now,
    Iterable<String>? activeFavoriteIds,
    Set<String>? activeSearchKeys,
  }) {
    final cutoff =
        (now ?? DateTime.now()).millisecondsSinceEpoch - _tombstoneMaxAgeMs;
    final keptFavUpdated = activeFavoriteIds == null
        ? Map<String, int>.of(favoriteUpdatedAt)
        : {
            for (final entry in favoriteUpdatedAt.entries)
              if (activeFavoriteIds.contains(entry.key)) entry.key: entry.value,
          };
    final keptSearchUpdated = activeSearchKeys == null
        ? Map<String, int>.of(searchUpdatedAt)
        : {
            for (final entry in searchUpdatedAt.entries)
              if (activeSearchKeys.contains(entry.key)) entry.key: entry.value,
          };
    return SyncMeta(
      favoriteUpdatedAt: keptFavUpdated,
      favoriteDeletedAt: _trimTombstones(favoriteDeletedAt, cutoff),
      historyDeletedAt: _trimTombstones(
        historyDeletedAt,
        max(cutoff, historyClearedAt),
      ),
      historyClearedAt: max(0, historyClearedAt),
      searchUpdatedAt: keptSearchUpdated,
      searchDeletedAt: _trimTombstones(
        searchDeletedAt,
        max(cutoff, searchClearedAt),
      ),
      searchClearedAt: max(0, searchClearedAt),
    );
  }

  static Map<String, int> _trimTombstones(Map<String, int> source, int cutoff) {
    final entries = [
      for (final entry in source.entries)
        if (entry.value > cutoff) entry,
    ];
    if (entries.length > _maxTombstones) {
      entries.sort((a, b) => b.value.compareTo(a.value));
      entries.removeRange(_maxTombstones, entries.length);
    }
    entries.sort((a, b) => a.key.compareTo(b.key));
    return {for (final entry in entries) entry.key: entry.value};
  }

  Map<String, dynamic> toJson() => {
    'favoriteUpdatedAt': _sortedIntMap(favoriteUpdatedAt),
    'favoriteDeletedAt': _sortedIntMap(favoriteDeletedAt),
    'historyDeletedAt': _sortedIntMap(historyDeletedAt),
    'historyClearedAt': historyClearedAt,
    'searchUpdatedAt': _sortedIntMap(searchUpdatedAt),
    'searchDeletedAt': _sortedIntMap(searchDeletedAt),
    'searchClearedAt': searchClearedAt,
  };

  factory SyncMeta.fromJson(Object? raw) {
    if (raw == null) return const SyncMeta();
    if (raw is! Map) throw FormatException(tr('同步元数据无效'));
    return SyncMeta(
      favoriteUpdatedAt: _parseIntMap(raw['favoriteUpdatedAt'], 25000),
      favoriteDeletedAt: _parseIntMap(raw['favoriteDeletedAt'], 10000),
      historyDeletedAt: _parseIntMap(raw['historyDeletedAt'], 10000),
      historyClearedAt: _parseTimestamp(raw['historyClearedAt']),
      searchUpdatedAt: _parseIntMap(raw['searchUpdatedAt'], 1000),
      searchDeletedAt: _parseIntMap(raw['searchDeletedAt'], 10000),
      searchClearedAt: _parseTimestamp(raw['searchClearedAt']),
    );
  }
}

Map<String, int> _sortedIntMap(Map<String, int> source) {
  final keys = source.keys.toList()..sort();
  return {for (final key in keys) key: source[key]!};
}

Map<String, int> _parseIntMap(Object? raw, int limit) {
  if (raw == null) return const {};
  if (raw is! Map || raw.length > limit) {
    throw FormatException(tr('同步时间戳记录无效'));
  }
  final result = <String, int>{};
  for (final entry in raw.entries) {
    if (entry.key is! String || (entry.key as String).isEmpty) {
      throw FormatException(tr('同步时间戳键无效'));
    }
    final value = entry.value;
    if (value is! int || value < 0) {
      throw FormatException(tr('同步时间戳值无效'));
    }
    result[entry.key as String] = value;
  }
  return result;
}

int _parseTimestamp(Object? raw) {
  if (raw == null) return 0;
  if (raw is int && raw >= 0) return raw;
  throw FormatException(tr('同步清除时间无效'));
}

class SyncSnapshot {
  const SyncSnapshot({
    required this.history,
    required this.favorites,
    required this.followStates,
    this.recentSearches = const [],
    this.meta = const SyncMeta(),
    this.updatedAt,
  });

  final List<WatchEntry> history;
  final List<Drama> favorites;
  final Map<String, FollowState> followStates;
  final List<String> recentSearches;
  final SyncMeta meta;
  final DateTime? updatedAt;

  static SyncSnapshot empty() =>
      const SyncSnapshot(history: [], favorites: [], followStates: {});

  String get fingerprint =>
      sha256.convert(utf8.encode(_canonicalPayload(this))).toString();

  String encode() {
    final favoriteIds = {for (final drama in favorites) drama.id};
    final sortedStateKeys = [
      for (final key in followStates.keys)
        if (favoriteIds.contains(key)) key,
    ]..sort();
    final content = jsonEncode({
      'schema': _syncSchema,
      'app': _syncApp,
      'updatedAt': (updatedAt ?? DateTime.now()).toUtc().toIso8601String(),
      'history': [for (final entry in history) entry.toJson()],
      'favorites': [for (final drama in favorites) drama.toJson()],
      'followStates': {
        for (final key in sortedStateKeys) key: followStates[key]!.toJson(),
      },
      'recentSearches': recentSearches,
      'meta': meta.toJson(),
    });
    if (utf8.encode(content).length > webDavMaxSyncBytes) {
      throw StateError(tr('同步数据超过 8 MiB 上限，请先整理记录'));
    }
    return content;
  }

  static SyncSnapshot decode(String content) {
    if (utf8.encode(content).length > webDavMaxSyncBytes) {
      throw FormatException(tr('云端同步文件过大'));
    }
    final decoded = jsonDecode(content);
    if (decoded is! Map) throw FormatException(tr('云端同步文件格式无效'));
    final data = Map<String, dynamic>.from(decoded);
    if (data['schema'] != _syncSchema || data['app'] != _syncApp) {
      throw FormatException(tr('不支持的云端同步文件格式'));
    }
    final rawHistory = data['history'];
    final rawFavorites = data['favorites'];
    if (rawHistory is! List || rawFavorites is! List) {
      throw FormatException(tr('云端同步记录无效'));
    }
    if (rawHistory.length > webDavMaxHistory ||
        rawFavorites.length > webDavMaxFavorites) {
      throw FormatException(tr('云端同步记录数量超出上限'));
    }
    final history = <WatchEntry>[
      for (final row in rawHistory)
        WatchEntry.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
    final favorites = <Drama>[
      for (final row in rawFavorites)
        Drama.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
    final favoriteIds = {for (final drama in favorites) drama.id};
    final rawStates = data['followStates'];
    final followStates = <String, FollowState>{};
    if (rawStates != null) {
      if (rawStates is! Map || rawStates.length > webDavMaxFavorites) {
        throw FormatException(tr('云端追剧状态无效'));
      }
      for (final entry in rawStates.entries) {
        if (entry.key is! String || !favoriteIds.contains(entry.key)) continue;
        followStates[entry.key as String] = FollowState.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
    }
    final rawSearches = data['recentSearches'];
    final recentSearches = <String>[];
    if (rawSearches != null) {
      if (rawSearches is! List ||
          rawSearches.length > webDavMaxRecentSearches) {
        throw FormatException(tr('云端搜索记录无效'));
      }
      for (final row in rawSearches) {
        if (row is! String) throw FormatException(tr('云端搜索记录无效'));
        final query = row.trim();
        if (query.isEmpty || query.runes.length > webDavMaxSearchRunes) {
          throw FormatException(tr('云端搜索记录无效'));
        }
        recentSearches.add(query);
      }
    }
    final meta = SyncMeta.fromJson(data['meta']);
    final updatedAt = data['updatedAt'] is String
        ? DateTime.tryParse(data['updatedAt'] as String)
        : null;
    return SyncSnapshot(
      history: history,
      favorites: favorites,
      followStates: followStates,
      recentSearches: recentSearches,
      meta: meta,
      updatedAt: updatedAt,
    );
  }
}

class SyncMergeResult {
  const SyncMergeResult({
    required this.merged,
    required this.localChanged,
    required this.remoteChanged,
  });

  final SyncSnapshot merged;
  final bool localChanged;
  final bool remoteChanged;
}

SyncMergeResult mergeSyncSnapshots(
  SyncSnapshot local,
  SyncSnapshot remote, {
  DateTime? now,
}) {
  final timestamp = now ?? DateTime.now();

  final clearedAt = max(
    local.meta.historyClearedAt,
    remote.meta.historyClearedAt,
  );
  final historyDeletedAt = _maxMap(
    local.meta.historyDeletedAt,
    remote.meta.historyDeletedAt,
  );
  final localHistory = {for (final e in local.history) e.drama.id: e};
  final remoteHistory = {for (final e in remote.history) e.drama.id: e};
  final historyIds = {...localHistory.keys, ...remoteHistory.keys};
  final mergedHistoryList = <WatchEntry>[];
  for (final id in historyIds) {
    final a = localHistory[id];
    final b = remoteHistory[id];
    final candidate = _pickWatchEntry(a, b);
    final entryMs = candidate.updatedAt.millisecondsSinceEpoch;
    final cutoff = max(clearedAt, historyDeletedAt[id] ?? 0);
    if (entryMs <= cutoff) continue;
    historyDeletedAt.remove(id);
    mergedHistoryList.add(candidate);
  }
  mergedHistoryList.sort((a, b) {
    final cmp = b.updatedAt.compareTo(a.updatedAt);
    return cmp != 0 ? cmp : a.drama.id.compareTo(b.drama.id);
  });
  if (mergedHistoryList.length > webDavMaxHistory) {
    mergedHistoryList.removeRange(webDavMaxHistory, mergedHistoryList.length);
  }
  final watchedIds = {for (final entry in mergedHistoryList) entry.drama.id};

  final localFavMap = <String, Drama>{};
  final localAddAt = <String, int>{};
  for (var i = 0; i < local.favorites.length; i++) {
    final drama = local.favorites[i];
    localFavMap[drama.id] = drama;
    localAddAt[drama.id] = local.meta.favoriteUpdatedAt[drama.id] ?? (i + 1);
  }
  final remoteFavMap = <String, Drama>{};
  final remoteAddAt = <String, int>{};
  for (var i = 0; i < remote.favorites.length; i++) {
    final drama = remote.favorites[i];
    remoteFavMap[drama.id] = drama;
    remoteAddAt[drama.id] = remote.meta.favoriteUpdatedAt[drama.id] ?? (i + 1);
  }
  final mergedFavDeleted = _maxMap(
    local.meta.favoriteDeletedAt,
    remote.meta.favoriteDeletedAt,
  );
  final favIds = {
    ...localFavMap.keys,
    ...remoteFavMap.keys,
    ...mergedFavDeleted.keys,
  };
  final mergedFavEntries = <({Drama drama, int addedAt})>[];
  final mergedFavUpdated = <String, int>{};
  for (final id in favIds) {
    final lDrama = localFavMap[id];
    final rDrama = remoteFavMap[id];
    final lAt = localAddAt[id] ?? 0;
    final rAt = remoteAddAt[id] ?? 0;
    final addAt = max(lAt, rAt);
    final delAt = mergedFavDeleted[id] ?? 0;
    if ((lDrama != null || rDrama != null) && addAt > delAt) {
      final Drama drama;
      if (lDrama != null && rDrama != null) {
        drama = rAt >= lAt ? lDrama.merge(rDrama) : rDrama.merge(lDrama);
      } else {
        drama = (lDrama ?? rDrama)!;
      }
      mergedFavEntries.add((drama: drama, addedAt: addAt));
      mergedFavUpdated[id] = addAt;
      mergedFavDeleted.remove(id);
    }
  }
  mergedFavEntries.sort((a, b) {
    final cmp = a.addedAt.compareTo(b.addedAt);
    return cmp != 0 ? cmp : a.drama.id.compareTo(b.drama.id);
  });
  if (mergedFavEntries.length > webDavMaxFavorites) {
    final dropped = mergedFavEntries.sublist(
      0,
      mergedFavEntries.length - webDavMaxFavorites,
    );
    for (final item in dropped) {
      mergedFavUpdated.remove(item.drama.id);
    }
    mergedFavEntries.removeRange(
      0,
      mergedFavEntries.length - webDavMaxFavorites,
    );
  }
  final mergedFavorites = [for (final item in mergedFavEntries) item.drama];
  final mergedFavoriteIds = {for (final drama in mergedFavorites) drama.id};

  final mergedStates = <String, FollowState>{};
  for (final drama in mergedFavorites) {
    final a = local.followStates[drama.id];
    final b = remote.followStates[drama.id];
    var state = switch ((a, b)) {
      (null, null) => FollowState.initial(drama),
      (final only?, null) || (null, final only?) => only,
      (final left?, final right?) => _mergeFollowState(left, right),
    };
    state = _normalizeFollowState(
      state,
      anchorId: drama.id,
      favoriteIds: mergedFavoriteIds,
      watchedIds: watchedIds,
    );
    mergedStates[drama.id] = state;
  }

  final searchClearedAt = max(
    local.meta.searchClearedAt,
    remote.meta.searchClearedAt,
  );
  final searchDeletedAt = _maxMap(
    local.meta.searchDeletedAt,
    remote.meta.searchDeletedAt,
  );
  final localSearches = <String, ({String query, int updatedAt})>{};
  for (var i = 0; i < local.recentSearches.length; i++) {
    final query = local.recentSearches[i].trim();
    if (query.isEmpty || query.runes.length > webDavMaxSearchRunes) continue;
    final key = recentSearchKey(query);
    localSearches.putIfAbsent(
      key,
      () => (
        query: query,
        updatedAt:
            local.meta.searchUpdatedAt[key] ??
            (local.recentSearches.length - i),
      ),
    );
  }
  final remoteSearches = <String, ({String query, int updatedAt})>{};
  for (var i = 0; i < remote.recentSearches.length; i++) {
    final query = remote.recentSearches[i].trim();
    if (query.isEmpty || query.runes.length > webDavMaxSearchRunes) continue;
    final key = recentSearchKey(query);
    remoteSearches.putIfAbsent(
      key,
      () => (
        query: query,
        updatedAt:
            remote.meta.searchUpdatedAt[key] ??
            (remote.recentSearches.length - i),
      ),
    );
  }
  final searchKeys = {...localSearches.keys, ...remoteSearches.keys};
  final mergedSearchEntries = <({String key, String query, int updatedAt})>[];
  final mergedSearchUpdated = <String, int>{};
  for (final key in searchKeys) {
    final l = localSearches[key];
    final r = remoteSearches[key];
    final ({String query, int updatedAt}) picked;
    if (l != null && r != null) {
      if (l.updatedAt != r.updatedAt) {
        picked = l.updatedAt > r.updatedAt ? l : r;
      } else {
        picked = l.query.compareTo(r.query) <= 0 ? l : r;
      }
    } else {
      picked = (l ?? r)!;
    }
    final cutoff = max(searchClearedAt, searchDeletedAt[key] ?? 0);
    if (picked.updatedAt <= cutoff) continue;
    searchDeletedAt.remove(key);
    mergedSearchEntries.add((
      key: key,
      query: picked.query,
      updatedAt: picked.updatedAt,
    ));
    mergedSearchUpdated[key] = picked.updatedAt;
  }
  mergedSearchEntries.sort((a, b) {
    final cmp = b.updatedAt.compareTo(a.updatedAt);
    return cmp != 0 ? cmp : a.query.compareTo(b.query);
  });
  if (mergedSearchEntries.length > webDavMaxRecentSearches) {
    for (final dropped in mergedSearchEntries.sublist(
      webDavMaxRecentSearches,
    )) {
      mergedSearchUpdated.remove(dropped.key);
    }
    mergedSearchEntries.removeRange(
      webDavMaxRecentSearches,
      mergedSearchEntries.length,
    );
  }
  final mergedRecentSearches = [
    for (final item in mergedSearchEntries) item.query,
  ];
  final mergedSearchKeys = {for (final item in mergedSearchEntries) item.key};

  final mergedMeta =
      SyncMeta(
        favoriteUpdatedAt: mergedFavUpdated,
        favoriteDeletedAt: mergedFavDeleted,
        historyDeletedAt: historyDeletedAt,
        historyClearedAt: clearedAt,
        searchUpdatedAt: mergedSearchUpdated,
        searchDeletedAt: searchDeletedAt,
        searchClearedAt: searchClearedAt,
      ).prune(
        now: timestamp,
        activeFavoriteIds: mergedFavoriteIds,
        activeSearchKeys: mergedSearchKeys,
      );

  final merged = SyncSnapshot(
    history: mergedHistoryList,
    favorites: mergedFavorites,
    followStates: mergedStates,
    recentSearches: mergedRecentSearches,
    meta: mergedMeta,
    updatedAt: timestamp,
  );

  final mergedCanonical = _canonicalPayload(merged);
  return SyncMergeResult(
    merged: merged,
    localChanged: _canonicalPayload(local) != mergedCanonical,
    remoteChanged: _canonicalPayload(remote) != mergedCanonical,
  );
}

WatchEntry _pickWatchEntry(WatchEntry? a, WatchEntry? b) {
  if (a == null) return b!;
  if (b == null) return a;
  final cmp = a.updatedAt.compareTo(b.updatedAt);
  final bool pickA;
  if (cmp != 0) {
    pickA = cmp > 0;
  } else if (a.episode != b.episode) {
    pickA = a.episode > b.episode;
  } else {
    pickA = a.position >= b.position;
  }
  final newer = pickA ? a : b;
  final older = pickA ? b : a;
  return WatchEntry(
    drama: older.drama.merge(newer.drama),
    episode: newer.episode,
    position: newer.position,
    duration: newer.duration,
    updatedAt: newer.updatedAt,
  );
}

FollowState _mergeFollowState(FollowState a, FollowState b) {
  final known = max(a.knownEpisodes, b.knownEpisodes);
  int? read;
  if (a.readEpisodes != null && b.readEpisodes != null) {
    read = max(a.readEpisodes!, b.readEpisodes!);
  } else {
    read = a.readEpisodes ?? b.readEpisodes;
  }
  if (read != null && read > known) read = known;

  final seasons = <String, SeriesSeasonNotice>{};
  for (final id in {...a.seriesSeasons.keys, ...b.seriesSeasons.keys}) {
    final left = a.seriesSeasons[id];
    final right = b.seriesSeasons[id];
    if (left == null) {
      seasons[id] = right!;
    } else if (right == null) {
      seasons[id] = left;
    } else {
      seasons[id] = SeriesSeasonNotice(
        id: id,
        title: right.title.trim().isNotEmpty ? right.title : left.title,
        season: max(left.season, right.season),
        unit: right.unit,
        read: left.read || right.read,
      );
    }
  }
  final catalog = normalizeSeriesCatalog([
    ...a.seriesCatalog,
    ...b.seriesCatalog,
  ]);
  return FollowState(
    knownEpisodes: known,
    readEpisodes: read,
    seriesSeasons: seasons,
    seriesCatalog: catalog.length >= 2 ? catalog : const [],
    seasonsSeeded: a.seasonsSeeded || b.seasonsSeeded,
    seasonsCataloged:
        a.seasonsCataloged || b.seasonsCataloged || catalog.length >= 2,
  );
}

FollowState _normalizeFollowState(
  FollowState state, {
  required String anchorId,
  required Set<String> favoriteIds,
  required Set<String> watchedIds,
}) {
  if (state.seriesSeasons.isEmpty) return state;
  var updated = state.seriesSeasons;
  for (final entry in state.seriesSeasons.entries) {
    final id = entry.key;
    if (id == anchorId || favoriteIds.contains(id)) {
      if (identical(updated, state.seriesSeasons)) {
        updated = Map.of(state.seriesSeasons);
      }
      updated.remove(id);
    } else if (watchedIds.contains(id) && !entry.value.read) {
      if (identical(updated, state.seriesSeasons)) {
        updated = Map.of(state.seriesSeasons);
      }
      updated[id] = entry.value.markRead();
    }
  }
  return identical(updated, state.seriesSeasons)
      ? state
      : state.copyWith(seriesSeasons: updated);
}

Map<String, int> _maxMap(Map<String, int> a, Map<String, int> b) {
  final result = <String, int>{...a};
  for (final entry in b.entries) {
    final current = result[entry.key];
    if (current == null || entry.value > current) {
      result[entry.key] = entry.value;
    }
  }
  return result;
}

String _canonicalPayload(SyncSnapshot snapshot) {
  final history = [...snapshot.history]
    ..sort((a, b) {
      final cmp = b.updatedAt.compareTo(a.updatedAt);
      return cmp != 0 ? cmp : a.drama.id.compareTo(b.drama.id);
    });
  final favoriteIds = {for (final drama in snapshot.favorites) drama.id};
  final stateKeys = [
    for (final key in snapshot.followStates.keys)
      if (favoriteIds.contains(key)) key,
  ]..sort();
  return jsonEncode({
    'history': [for (final entry in history) entry.toJson()],
    'favorites': [for (final drama in snapshot.favorites) drama.toJson()],
    'followStates': {
      for (final key in stateKeys) key: snapshot.followStates[key]!.toJson(),
    },
    'recentSearches': snapshot.recentSearches,
    'meta': snapshot.meta.toJson(),
  });
}
