import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/follow_state.dart';
import 'package:duanju_app/library_documents.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/fakes.dart';

Drama _drama(int i) => Drama(
  id: 'demo:$i',
  source: 'demo',
  title: '剧名 $i {},「引号」"😀\n\\',
  description: '简介' * 100,
  tags: ['家庭', '旅行', '片名,"$i"'],
  episodes: i + 2,
);

void main() {
  test('history preserves JSON including changed tags and insertion order', () {
    final first = watching(_drama(1));
    final other = watching(_drama(2), position: 2.5);
    for (final entries in [
      <WatchEntry>[],
      [first],
      [other, first],
      [first, other],
    ]) {
      first.drama.tags.add('新标签');
      final document = HistoryDocument(entries);
      expect(utf8.decode(document.encode()), jsonEncode(entries));
      expect(jsonEncode(document), jsonEncode(entries));
    }
  });

  test('large history can reuse records after its first encode', () {
    final entries = [for (var i = 0; i < 300; i++) watching(_drama(i))];
    final cache = HistoryDocument.prepare(entries);
    final document = HistoryDocument(entries, cache: cache);
    expect(utf8.decode(document.encode()), jsonEncode(entries));
    entries[0].drama.tags[0] = '已修改';
    entries[5] = watching(_drama(5), position: 90);
    expect(utf8.decode(document.encode()), jsonEncode(entries));
  });

  test(
    'large favorites keep order, new metadata and independent user states',
    () async {
      final cache = LibraryRowCache<Drama>();
      final items = [for (var i = 0; i < 160; i++) _drama(i)];
      final favorites = {for (final drama in items) drama.id: drama};
      final states = {
        for (final drama in items) drama.id: FollowState.initial(drama),
      };
      Future<void> verify({bool useCache = true}) async {
        final document = FavoritesDocument(
          favorites,
          states,
          cache: useCache ? cache : null,
        );
        final expected = jsonEncode({
          'favorites': [for (final item in favorites.values) item.toJson()],
          'followStates': {
            for (final state in states.entries) state.key: state.value.toJson(),
          },
        });
        expect(utf8.decode(await document.encode()), expected);
        expect(jsonEncode(document), expected);
      }

      await verify();
      items.first.tags.add('后加标签');
      final removed = favorites.remove(items[1].id)!;
      favorites[removed.id] = removed;
      favorites[items[2].id] = items[2].merge(
        Drama(id: items[2].id, source: 'demo', title: '用户更新'),
      );
      final seasons = [const SeriesSeasonEntry(id: 'demo:22', season: 1)];
      states[items.first.id] = FollowState(
        knownEpisodes: 9,
        seriesCatalog: seasons,
      );
      await verify();
      seasons.add(const SeriesSeasonEntry(id: 'demo:33', season: 2));
      favorites.remove(items.last.id);
      states.remove(items.last.id);
      await verify();
      cache.clear();
      await verify();
      await verify(useCache: false);
      favorites.clear();
      states.clear();
      await verify();
    },
  );

  test(
    'large documents recover from backup and reject two damaged files',
    () async {
      final files = temporaryFiles();
      final payload = {'标题': '剧集📺' * 12000};
      await files.write('records.json', payload);
      await files.write('records.json', {'标题': '新版' * 20000});
      final file = File(path.join(files.root.path, 'records.json'));
      final broken = '{"bad":${' ' * (110 << 10)}';
      await file.writeAsString(broken);
      expect(await files.read('records.json'), payload);
      await File('${file.path}.bak').writeAsString(broken);
      await expectLater(files.read('records.json'), throwsFormatException);
    },
  );

  test(
    'large favorites keep the correct order across encoding batches',
    () async {
      final items = [for (var i = 0; i < 1200; i++) _drama(i)];
      final favorites = {for (final d in items) d.id: d};
      final states = {for (final d in items) d.id: FollowState.initial(d)};
      final cache = LibraryRowCache<Drama>();
      final document = FavoritesDocument(favorites, states, cache: cache);
      expect(utf8.decode(await document.encode()), jsonEncode(document));
      favorites.remove(items[718].id);
      states.remove(items[718].id);
      items[720].tags.add('新分类');
      expect(utf8.decode(await document.encode()), jsonEncode(document));
    },
  );

  test('a recovered record remains a valid backup on the next save', () async {
    final files = temporaryFiles();
    await files.write('record.json', ['完好']);
    await files.write('record.json', ['后来损坏']);
    final primary = File(path.join(files.root.path, 'record.json'));
    await primary.writeAsString('{');
    expect(await files.read('record.json'), ['完好']);
    await files.write('record.json', ['新记录']);
    expect(await files.read('record.json'), ['新记录']);
    expect(await File('${primary.path}.corrupt').readAsString(), '{');
    await primary.writeAsString('[');
    expect(await files.read('record.json'), ['完好']);
    await files.write('record.json', ['下一条']);
    await files.write('record.json', ['最新']);
    expect(jsonDecode(await File('${primary.path}.bak').readAsString()), [
      '下一条',
    ]);
  });
}
