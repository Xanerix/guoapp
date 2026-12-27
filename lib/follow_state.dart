import 'dart:math';

import 'app_language.dart';
import 'models.dart';

class FollowState {
  const FollowState({
    this.knownEpisodes = 0,
    this.readEpisodes,
    this.seriesSeasons = const {},
    this.seriesCatalog = const [],
    this.seasonsSeeded = false,
    this.seasonsCataloged = false,
  });

  final int knownEpisodes;
  final int? readEpisodes;
  final Map<String, SeriesSeasonNotice> seriesSeasons;
  final List<SeriesSeasonEntry> seriesCatalog;
  final bool seasonsSeeded;
  final bool seasonsCataloged;

  int get newEpisodes =>
      readEpisodes == null ? 0 : max(0, knownEpisodes - readEpisodes!);
  List<SeriesSeasonNotice> get unreadSeasons {
    final list = [
      for (final notice in seriesSeasons.values)
        if (!notice.read) notice,
    ]..sort((a, b) => a.season.compareTo(b.season));
    return list;
  }

  bool get hasUpdates =>
      newEpisodes > 0 || seriesSeasons.values.any((notice) => !notice.read);

  String? get updateBadge => formatUpdateBadge(
    newEpisodes: newEpisodes,
    unreadSeasons: unreadSeasons,
  );

  FollowState copyWith({
    int? knownEpisodes,
    int? readEpisodes,
    Map<String, SeriesSeasonNotice>? seriesSeasons,
    List<SeriesSeasonEntry>? seriesCatalog,
    bool? seasonsSeeded,
    bool? seasonsCataloged,
  }) => FollowState(
    knownEpisodes: knownEpisodes ?? this.knownEpisodes,
    readEpisodes: readEpisodes ?? this.readEpisodes,
    seriesSeasons: seriesSeasons ?? this.seriesSeasons,
    seriesCatalog: seriesCatalog ?? this.seriesCatalog,
    seasonsSeeded: seasonsSeeded ?? this.seasonsSeeded,
    seasonsCataloged: seasonsCataloged ?? this.seasonsCataloged,
  );

  factory FollowState.initial(Drama drama) {
    final count = max(0, drama.episodes);
    return FollowState(
      knownEpisodes: count,
      readEpisodes: count > 0 ? count : null,
    );
  }

  FollowState observe(Drama drama) {
    final count = max(knownEpisodes, drama.episodes);
    return FollowState(
      knownEpisodes: count,
      readEpisodes: readEpisodes ?? (count > 0 ? count : null),
      seriesSeasons: seriesSeasons,
      seriesCatalog: seriesCatalog,
      seasonsSeeded: seasonsSeeded,
      seasonsCataloged: seasonsCataloged,
    );
  }

  FollowState observeSeasons({
    required String anchorId,
    required List<DramaSeason> seasons,
    required Set<String> favoriteIds,
    required Set<String> watchedIds,
    bool? baseline,
  }) {
    final anchor = seasons
        .where((season) => season.drama.id == anchorId)
        .firstOrNull;
    Map<String, SeriesSeasonNotice>? updated;
    if (anchor == null) {
      if (seasonsSeeded && seasonsCataloged && seriesCatalog.isEmpty) {
        return this;
      }
      return copyWith(
        seriesCatalog: const [],
        seasonsSeeded: true,
        seasonsCataloged: true,
      );
    }
    final catalog = catalogFromDramaSeasons(seasons);
    final seed = baseline ?? !seasonsSeeded;
    for (final entry in seriesSeasons.entries) {
      final id = entry.key;
      if (id == anchorId || favoriteIds.contains(id)) {
        (updated ??= Map.of(seriesSeasons)).remove(id);
      } else if (watchedIds.contains(id) && !entry.value.read) {
        (updated ??= Map.of(seriesSeasons))[id] = entry.value.markRead();
      }
    }
    for (final season in seasons) {
      final drama = season.drama;
      if (drama.id == anchorId ||
          season.number <= anchor.number ||
          season.upcoming ||
          favoriteIds.contains(drama.id)) {
        continue;
      }
      final previous = (updated ?? seriesSeasons)[drama.id];
      final title = drama.title.trim().isEmpty ? season.label : drama.title;
      final notice = SeriesSeasonNotice(
        id: drama.id,
        title: title,
        season: season.number,
        unit: '季',
        read: previous?.read ?? (seed || watchedIds.contains(drama.id)),
      );
      if (previous?.title == notice.title &&
          previous?.season == notice.season &&
          previous?.unit == notice.unit &&
          previous?.read == notice.read) {
        continue;
      }
      (updated ??= Map.of(seriesSeasons))[notice.id] = notice;
    }
    final catalogSame = sameSeriesCatalog(seriesCatalog, catalog);
    if (seasonsSeeded && seasonsCataloged && updated == null && catalogSame) {
      return this;
    }
    return copyWith(
      seriesSeasons: updated,
      seriesCatalog: catalogSame ? seriesCatalog : catalog,
      seasonsSeeded: true,
      seasonsCataloged: true,
    );
  }

  FollowState markRead() => FollowState(
    knownEpisodes: knownEpisodes,
    readEpisodes: knownEpisodes > 0 ? knownEpisodes : null,
    seriesSeasons: {
      for (final entry in seriesSeasons.entries)
        entry.key: entry.value.markRead(),
    },
    seriesCatalog: seriesCatalog,
    seasonsSeeded: seasonsSeeded,
    seasonsCataloged: seasonsCataloged,
  );

  FollowState markSeriesSeasonRead(String id) =>
      seriesSeasons[id]?.read != false
      ? this
      : copyWith(
          seriesSeasons: Map.of(seriesSeasons)
            ..[id] = seriesSeasons[id]!.markRead(),
        );

  FollowState removeSeriesSeason(String id) => !seriesSeasons.containsKey(id)
      ? this
      : copyWith(seriesSeasons: Map.of(seriesSeasons)..remove(id));

  Map<String, dynamic> toJson() {
    final value = <String, dynamic>{
      'knownEpisodes': knownEpisodes,
      'readEpisodes': readEpisodes,
    };
    if (seasonsSeeded) value['seasonsSeeded'] = true;
    if (seasonsCataloged) value['seasonsCataloged'] = true;
    if (seriesSeasons.isNotEmpty) {
      value['seriesSeasons'] = {
        for (final entry in seriesSeasons.entries)
          entry.key: entry.value.toJson(),
      };
    }
    if (seriesCatalog.isNotEmpty) {
      value['seriesCatalog'] = [
        for (final entry in seriesCatalog) entry.toJson(),
      ];
    }
    return value;
  }

  factory FollowState.fromJson(Map<String, dynamic> json) {
    final known = json['knownEpisodes'];
    final read = json['readEpisodes'];
    final seeded = json['seasonsSeeded'];
    final cataloged = json['seasonsCataloged'];
    final rawSeasons = json['seriesSeasons'];
    final rawCatalog = json['seriesCatalog'];
    final seasons = rawSeasons == null
        ? const <String, SeriesSeasonNotice>{}
        : <String, SeriesSeasonNotice>{};
    if (rawSeasons != null) {
      if (rawSeasons is! Map || rawSeasons.length > 200) {
        throw FormatException(tr('系列剧提醒无效'));
      }
      for (final entry in rawSeasons.entries) {
        if (entry.key is! String) throw FormatException(tr('系列剧提醒无效'));
        if (entry.value is! Map) throw FormatException(tr('系列剧提醒无效'));
        final notice = SeriesSeasonNotice.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
        if (entry.key != notice.id || seasons.containsKey(notice.id)) {
          throw FormatException(tr('系列剧提醒无效'));
        }
        seasons[notice.id] = notice;
      }
    }
    final catalogEntries =
        rawCatalog == null ? const <SeriesSeasonEntry>[] : <SeriesSeasonEntry>[];
    if (rawCatalog != null) {
      if (rawCatalog is! List || rawCatalog.length > 200) {
        throw FormatException(tr('系列目录无效'));
      }
      final seen = <String>{};
      for (final item in rawCatalog) {
        if (item is! Map) throw FormatException(tr('系列目录无效'));
        final entry = SeriesSeasonEntry.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (!seen.add(entry.id)) throw FormatException(tr('系列目录无效'));
        catalogEntries.add(entry);
      }
    }
    if (known is! int ||
        known < 0 ||
        known > 1000000 ||
        read != null && (read is! int || read < 0 || read > known) ||
        seeded != null && seeded is! bool ||
        cataloged != null && cataloged is! bool) {
      throw FormatException(tr('追剧状态无效'));
    }
    final catalog = catalogEntries.length < 2
        ? const <SeriesSeasonEntry>[]
        : normalizeSeriesCatalog(catalogEntries);
    return FollowState(
      knownEpisodes: known,
      readEpisodes: read as int?,
      seriesSeasons: seasons,
      seriesCatalog: catalog.length >= 2 ? catalog : const [],
      seasonsSeeded: seeded == true,
      seasonsCataloged: cataloged == true || catalog.length >= 2,
    );
  }
}

String? formatUpdateBadge({
  required int newEpisodes,
  required List<SeriesSeasonNotice> unreadSeasons,
}) {
  final parts = [
    if (newEpisodes > 0) tr('{0} 集更新', [newEpisodes]),
    if (unreadSeasons.isNotEmpty)
      unreadSeasons.length == 1
          ? tr('第{0}{1}已上线', [
              unreadSeasons.first.season,
              unreadSeasons.first.unit,
            ])
          : tr('更新{0}季', [unreadSeasons.length]),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

class SeriesSeasonEntry {
  const SeriesSeasonEntry({
    required this.id,
    required this.season,
    this.title = '',
  });

  final String id;
  final int season;
  final String title;

  Map<String, dynamic> toJson() => {
    'id': id,
    'season': season,
    if (title.isNotEmpty) 'title': title,
  };

  factory SeriesSeasonEntry.fromJson(Map<String, dynamic> json) {
    final id = json['id'], season = json['season'], title = json['title'];
    if (id is! String ||
        !_validSeasonEntryId(id) ||
        season is! int ||
        season < 1 ||
        season > 200 ||
        title != null && (title is! String || title.length > 300)) {
      throw FormatException(tr('系列目录无效'));
    }
    return SeriesSeasonEntry(
      id: id,
      season: season,
      title: (title as String? ?? '').trim(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SeriesSeasonEntry &&
      other.id == id &&
      other.season == season &&
      other.title == title;

  @override
  int get hashCode => Object.hash(id, season, title);
}

bool _validSeasonEntryId(String id) {
  final colon = id.indexOf(':');
  return colon > 0 &&
      colon < id.length - 1 &&
      id.length <= 512 &&
      validSourceId(id.substring(0, colon));
}

String _truncateCatalogTitle(String title) {
  final trimmed = title.trim();
  if (trimmed.length <= 300) return trimmed;
  var end = 300;
  final last = trimmed.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) end -= 1;
  return trimmed.substring(0, end).trimRight();
}

List<SeriesSeasonEntry> normalizeSeriesCatalog(
  Iterable<SeriesSeasonEntry> entries,
) {
  final byId = <String, SeriesSeasonEntry>{};
  for (final entry in entries) {
    if (!_validSeasonEntryId(entry.id) ||
        entry.season < 1 ||
        entry.season > 200) {
      continue;
    }
    final trimmed = _truncateCatalogTitle(entry.title);
    final previous = byId[entry.id];
    if (previous == null) {
      byId[entry.id] = SeriesSeasonEntry(
        id: entry.id,
        season: entry.season,
        title: trimmed,
      );
    } else {
      byId[entry.id] = SeriesSeasonEntry(
        id: entry.id,
        season: max(previous.season, entry.season),
        title: trimmed.isNotEmpty ? trimmed : previous.title,
      );
    }
  }
  final list = byId.values.toList()
    ..sort((a, b) {
      final bySeason = a.season.compareTo(b.season);
      return bySeason != 0 ? bySeason : a.id.compareTo(b.id);
    });
  return List.unmodifiable(list.length > 200 ? list.sublist(0, 200) : list);
}

List<SeriesSeasonEntry> catalogFromDramaSeasons(List<DramaSeason> seasons) {
  final normalized = normalizeSeriesCatalog([
    for (final season in seasons)
      if (season.drama.id.isNotEmpty && season.number >= 1)
        SeriesSeasonEntry(
          id: season.drama.id,
          season: season.number,
          title: season.drama.title.trim(),
        ),
  ]);
  return normalized.length >= 2 ? normalized : const [];
}

bool sameSeriesCatalog(
  List<SeriesSeasonEntry> a,
  List<SeriesSeasonEntry> b,
) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class SeriesSeasonNotice {
  const SeriesSeasonNotice({
    required this.id,
    required this.title,
    required this.season,
    required this.unit,
    this.read = false,
  });

  final String id;
  final String title;
  final int season;
  final String unit;
  final bool read;

  SeriesSeasonNotice markRead() => read
      ? this
      : SeriesSeasonNotice(
          id: id,
          title: title,
          season: season,
          unit: unit,
          read: true,
        );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'season': season,
    'unit': unit,
    'read': read,
  };

  factory SeriesSeasonNotice.fromJson(Map<String, dynamic> json) {
    final id = json['id'], title = json['title'], season = json['season'];
    final unit = json['unit'], read = json['read'];
    final colon = id is String ? id.indexOf(':') : -1;
    if (id is! String ||
        colon <= 0 ||
        colon == id.length - 1 ||
        !validSourceId(id.substring(0, colon)) ||
        id.length > 512 ||
        title is! String ||
        title.trim().isEmpty ||
        title.length > 300 ||
        season is! int ||
        season < 1 ||
        season > 200 ||
        unit is! String ||
        !{'季', '部'}.contains(unit) ||
        read is! bool) {
      throw FormatException(tr('系列剧提醒无效'));
    }
    return SeriesSeasonNotice(
      id: id,
      title: title,
      season: season,
      unit: unit,
      read: read,
    );
  }
}

class FollowCheck {
  const FollowCheck(
    this.checkedAt, {
    this.failures = 0,
    this.seasonsCheckedAt,
    this.seasonFailures = 0,
  });

  final DateTime checkedAt;
  final int failures;
  final DateTime? seasonsCheckedAt;
  final int seasonFailures;

  FollowCheck withDetail(DateTime at, {int failures = 0}) => FollowCheck(
    at,
    failures: failures,
    seasonsCheckedAt: seasonsCheckedAt,
    seasonFailures: seasonFailures,
  );

  FollowCheck withSeasons(DateTime at, {int failures = 0}) => FollowCheck(
    checkedAt,
    failures: this.failures,
    seasonsCheckedAt: at,
    seasonFailures: failures,
  );

  List<int> toJson() => [
    checkedAt.millisecondsSinceEpoch,
    failures,
    if (seasonsCheckedAt != null || seasonFailures > 0) ...[
      seasonsCheckedAt?.millisecondsSinceEpoch ?? 0,
      seasonFailures,
    ],
  ];

  factory FollowCheck.fromJson(Object? json) {
    if (json is! List ||
        (json.length != 2 && json.length != 4) ||
        json[0] is! int ||
        json[1] is! int ||
        (json[1] as int) < 0) {
      throw FormatException(tr('追剧检查记录无效'));
    }
    DateTime? seasonsCheckedAt;
    var seasonFailures = 0;
    if (json.length == 4) {
      if (json[2] is! int || json[3] is! int || (json[3] as int) < 0) {
        throw FormatException(tr('追剧检查记录无效'));
      }
      final timestamp = json[2] as int;
      if (timestamp > 0) {
        seasonsCheckedAt = DateTime.fromMillisecondsSinceEpoch(timestamp);
      }
      seasonFailures = json[3] as int;
    }
    return FollowCheck(
      DateTime.fromMillisecondsSinceEpoch(json[0] as int),
      failures: json[1] as int,
      seasonsCheckedAt: seasonsCheckedAt,
      seasonFailures: seasonFailures,
    );
  }
}

int resumeEpisodeIndex(List<Episode> episodes, WatchEntry? watch) {
  if (episodes.isEmpty || watch == null) return 0;
  final current = episodes.indexWhere((item) => item.number == watch.episode);
  if (current >= 0 && !watch.finished) return current;
  final next = episodes.indexWhere((item) => item.number > watch.episode);
  if (next >= 0) return next;
  return current >= 0 ? current : episodes.length - 1;
}
