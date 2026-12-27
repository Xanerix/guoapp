import 'dart:async';

import 'package:duanju_app/catalog_sort.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lpinyin/lpinyin.dart';

import 'support/fakes.dart';

class _CatalogReads extends FakeRepository {
  final requests = <Completer<CatalogPage>>[];

  @override
  Future<CatalogPage> cached(String source, {String category = ''}) {
    final request = Completer<CatalogPage>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  test('title index agrees with normalized text and pinyin across edits', () {
    final index = TitleSearchIndex<String>((items) => items);
    const titles = ['长安·风云 第２季', '总裁 Love', '你好ＡＢＣ', 'AI 漫剧', '清风🌙', '重庆之夜'];
    for (final query in [
      '',
      'abc',
      'ＬＯＶＥ',
      '长安 风云',
      'ZCLOVE',
      '第2季',
      '🌙',
      'CQ',
      '·',
      '无',
    ]) {
      final term = normalizedSearchText(query);
      final matches = index.matcher(titles, query);
      for (final title in titles) {
        final text = normalizedSearchText(title);
        final expected =
            text.contains(term) ||
            PinyinHelper.getShortPinyin(text).toLowerCase().contains(term);
        expect(matches(title), expected, reason: '$title / $query');
      }
    }
    final next = [titles.first, '海上明月'];
    expect(next.where(index.matcher(next, 'HSMY')), ['海上明月']);
    expect(next.where(index.matcher(next, '总裁')), isEmpty);
  });

  test(
    'category and initial feed share only the in-flight base read',
    () async {
      final data = _CatalogReads();
      final catalog = SourceCatalog(data, SourceSite.byId('hongguo'));
      final loading = catalog.loadCategories();
      final feed = catalog.cached(CatalogCategory.all);
      expect(data.requests, hasLength(1));
      data.requests.single.complete(CatalogPage([drama('a', category: '都市')]));
      await loading;
      expect((await feed).items.single.id, 'hongguo:a');
      final categories = catalog.categories;
      expect(catalog.categories, same(categories));
      catalog.remember([drama('a', title: '新标题')]);
      expect(catalog.categories, same(categories));
      final next = catalog.cached(CatalogCategory.all);
      expect(data.requests, hasLength(2));
      data.requests.last.complete(CatalogPage([drama('a', category: '奇幻')]));
      await next;
      expect(catalog.categories.last.name, '奇幻');
      expect(categories.last.name, '都市');
    },
  );

  test('failed shared read releases the next attempt', () async {
    final data = _CatalogReads();
    final catalog = SourceCatalog(data, SourceSite.byId('hongguo'));
    final loading = catalog.loadCategories();
    final feed = catalog.cached(CatalogCategory.all);
    data.requests.single.completeError(StateError('offline'));
    await expectLater(feed, throwsStateError);
    await loading;
    final retry = catalog.cached(CatalogCategory.all);
    data.requests.last.complete(CatalogPage([drama('retry')]));
    expect((await retry).items.single.id, 'hongguo:retry');
    expect(data.requests, hasLength(2));
  });
}
