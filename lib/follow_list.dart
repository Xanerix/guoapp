import 'catalog_sort.dart';
import 'follow_state.dart';
import 'models.dart';

class FollowEntry {
  const FollowEntry({
    required this.key,
    required this.displayDrama,
    required this.followedDramas,
    required this.seasonCount,
    required this.watchingSeason,
    required this.hasUpdates,
    required this.updateBadge,
    required this.searchableTitles,
  });

  final String key;
  final Drama displayDrama;
  final List<Drama> followedDramas;
  final int seasonCount;
  final int? watchingSeason;
  final bool hasUpdates;
  final String? updateBadge;
  final List<String> searchableTitles;

  String get source => followedDramas.first.source;
  bool get isSeries => seasonCount >= 2;
  Set<String> get followedIds => {for (final drama in followedDramas) drama.id};
}

List<SourceSite> followedSources(List<Drama> dramas) => [
  for (final site in SourceSite.values)
    if (dramas.any((drama) => drama.source == site.id)) site,
];

bool matchesFollowTitle(Drama drama, String query) =>
    matchesTitle(drama.title, query);

bool matchesFollowEntry(FollowEntry entry, String query) =>
    query.trim().isEmpty ||
    entry.searchableTitles.any((title) => matchesTitle(title, query));

class FollowSeriesIndex {
  FollowSeriesIndex(
    Iterable<Drama> follows,
    FollowState? Function(String id) stateOf,
  ) {
    for (final drama in follows) {
      final raw = stateOf(drama.id)?.seriesCatalog ?? const [];
      if (raw.length < 2) continue;
      final prefix = '${drama.source}:';
      final catalog = [
        for (final item in raw)
          if (item.id.startsWith(prefix)) item,
      ];
      if (catalog.length < 2 || !catalog.any((item) => item.id == drama.id)) {
        continue;
      }
      _catalogs[drama.id] = catalog;
      final root = rootOf(drama.id);
      for (final item in catalog) {
        final other = rootOf(item.id);
        if (other != root) _parents[other] = root;
      }
    }
  }

  final _parents = <String, String>{};
  final _catalogs = <String, List<SeriesSeasonEntry>>{};

  String rootOf(String id) {
    while (true) {
      final parent = _parents[id];
      if (parent == null) return id;
      final next = _parents[parent];
      if (next == null) return parent;
      _parents[id] = next;
      id = next;
    }
  }

  List<SeriesSeasonEntry> _merged(List<Drama> dramas) {
    if (dramas.length == 1 && !_catalogs.containsKey(dramas.first.id)) {
      return const [];
    }
    return normalizeSeriesCatalog(
      dramas.expand(
        (drama) => _catalogs[drama.id] ?? const <SeriesSeasonEntry>[],
      ),
    );
  }
}

List<FollowEntry> groupFollowedDramas(
  List<Drama> follows, {
  required FollowState? Function(String id) stateOf,
  required WatchEntry? Function(String id) watchOf,
}) {
  if (follows.isEmpty) return const [];

  final index = FollowSeriesIndex(follows, stateOf);
  final grouped = <String, List<Drama>>{};
  for (final drama in follows) {
    (grouped[index.rootOf(drama.id)] ??= []).add(drama);
  }

  final entries = <FollowEntry>[];
  for (final groupDramas in grouped.values) {
    final mergedCatalog = index._merged(groupDramas);

    if (mergedCatalog.length < 2) {
      final drama = groupDramas.first;
      final state = stateOf(drama.id);
      entries.add(
        FollowEntry(
          key: drama.id,
          displayDrama: drama,
          followedDramas: List.unmodifiable(groupDramas),
          seasonCount: 0,
          watchingSeason: null,
          hasUpdates: state?.hasUpdates ?? false,
          updateBadge: state?.updateBadge,
          searchableTitles: [if (drama.title.trim().isNotEmpty) drama.title],
        ),
      );
      continue;
    }

    final followedById = {for (final drama in groupDramas) drama.id: drama};
    final followedIds = followedById.keys.toSet();

    SeriesSeasonEntry? latestEntry;
    WatchEntry? latestWatch;
    for (final item in mergedCatalog) {
      final watch = watchOf(item.id);
      if (watch == null) continue;
      if (latestWatch == null ||
          watch.updatedAt.isAfter(latestWatch.updatedAt) ||
          (watch.updatedAt.isAtSameMomentAs(latestWatch.updatedAt) &&
              item.season > latestEntry!.season)) {
        latestEntry = item;
        latestWatch = watch;
      }
    }

    final int? watchingSeason;
    final Drama displayDrama;
    if (latestEntry != null && latestWatch != null) {
      watchingSeason = latestEntry.season;
      final followed = followedById[latestEntry.id];
      displayDrama = followed != null
          ? latestWatch.drama.merge(followed)
          : latestWatch.drama;
    } else {
      watchingSeason = null;
      final seasonById = {
        for (final item in mergedCatalog) item.id: item.season,
      };
      var primary = groupDramas.first;
      var bestSeason = seasonById[primary.id] ?? 1 << 20;
      for (final candidate in groupDramas.skip(1)) {
        final number = seasonById[candidate.id] ?? 1 << 20;
        if (number < bestSeason) {
          primary = candidate;
          bestSeason = number;
        }
      }
      displayDrama = primary;
    }

    var totalNewEpisodes = 0;
    final unreadById = <String, SeriesSeasonNotice>{};
    for (final drama in groupDramas) {
      final state = stateOf(drama.id);
      if (state == null) continue;
      totalNewEpisodes += state.newEpisodes;
      for (final notice in state.unreadSeasons) {
        if (followedIds.contains(notice.id) || watchOf(notice.id) != null) {
          continue;
        }
        final previous = unreadById[notice.id];
        if (previous == null || notice.season > previous.season) {
          unreadById[notice.id] = notice;
        }
      }
    }
    final unreadSeasons = unreadById.values.toList()
      ..sort((a, b) => a.season.compareTo(b.season));
    final hasUpdates = totalNewEpisodes > 0 || unreadSeasons.isNotEmpty;
    final updateBadge = formatUpdateBadge(
      newEpisodes: totalNewEpisodes,
      unreadSeasons: unreadSeasons,
    );

    final titles = <String>{
      if (displayDrama.title.trim().isNotEmpty) displayDrama.title,
      for (final drama in groupDramas)
        if (drama.title.trim().isNotEmpty) drama.title,
      for (final item in mergedCatalog)
        if (item.title.trim().isNotEmpty) item.title,
    };

    entries.add(
      FollowEntry(
        key: 'series:${mergedCatalog.first.id}',
        displayDrama: displayDrama,
        followedDramas: List.unmodifiable(groupDramas),
        seasonCount: mergedCatalog.length,
        watchingSeason: watchingSeason,
        hasUpdates: hasUpdates,
        updateBadge: updateBadge,
        searchableTitles: List.unmodifiable(titles),
      ),
    );
  }

  return entries;
}
