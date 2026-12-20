import 'app_language.dart';
import 'catalog_sort.dart';
import 'models.dart';

enum WatchPeriod {
  today('今天'),
  yesterday('昨天'),
  earlier('更早');

  const WatchPeriod(this._label);
  final String _label;
  String get label => tr(_label);

  static WatchPeriod Function(DateTime) classifier(DateTime now) {
    final todayStart = DateTime(now.year, now.month, now.day);
    final yesterdayStart = DateTime(now.year, now.month, now.day - 1);
    return (watched) {
      if (!watched.isBefore(todayStart)) return today;
      if (!watched.isBefore(yesterdayStart)) return yesterday;
      return earlier;
    };
  }

  static WatchPeriod of(DateTime watched, DateTime now) =>
      classifier(now)(watched);
}

List<SourceSite> watchedSources(List<WatchEntry> history) => [
  for (final site in SourceSite.values)
    if (history.any((entry) => entry.drama.source == site.id)) site,
];

bool matchesWatchTitle(WatchEntry entry, String query) =>
    matchesTitle(entry.drama.title, query);
