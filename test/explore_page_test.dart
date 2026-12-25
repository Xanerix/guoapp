import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_hero.dart';
import 'package:duanju_app/ui/explore/explore_page.dart';
import 'package:duanju_app/ui/terms_page.dart';
import 'package:duanju_app/ui/widgets/drama_grid.dart';
import 'package:duanju_app/ui/widgets/drama_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ExploreTestRepository extends FakeRepository {
  final pendingRecommendations = <Completer<CatalogPage>>[];
  final pendingCatalogs = <String, Completer<CatalogPage>>{};
  final pendingCovers = <String, Completer<CoverAsset>>{};

  @override
  Future<bool> sourceDevices(String source, {bool register = false}) async =>
      true;

  @override
  Future<CatalogPage> recommendations(
    String source,
    String genre, {
    bool more = false,
    bool force = false,
  }) {
    final completer = Completer<CatalogPage>();
    pendingRecommendations.add(completer);
    return completer.future;
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    String lane = '',
    bool force = false,
  }) {
    final key = '$source|$category|$page';
    return (pendingCatalogs[key] = Completer<CatalogPage>()).future;
  }

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) =>
      (pendingCovers[drama.id] = Completer<CoverAsset>()).future;
}

Widget _buildExploreApp({
  required _ExploreTestRepository repository,
  required LocalStore store,
  FormFactor formFactor = FormFactor.phone,
  bool disableAnimations = false,
}) => AppScope(
  repository: repository,
  formFactor: formFactor,
  child: MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(disableAnimations: disableAnimations),
      child: child!,
    ),
    home: ExplorePage(store: store),
  ),
);

FadeTransition _revealFadeFor(WidgetTester tester, String keyName) =>
    tester.widget<FadeTransition>(
      find
          .descendant(
            of: find.byKey(ValueKey(keyName)),
            matching: find.byType(FadeTransition),
          )
          .first,
    );

void main() {
  testWidgets(
    'skeleton cross-fades cleanly into loading-cover grid without blank flash',
    (tester) async {
      final repository = _ExploreTestRepository();
      final store = await openStore();
      await store.setExploreBanner(false);

      await tester.pumpWidget(
        _buildExploreApp(repository: repository, store: store),
      );
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsOneWidget);
      expect(find.byKey(const ValueKey('grid')), findsNothing);
      final skeletonState = tester.state(find.byType(DramaGridSkeleton));

      repository.pendingRecommendations.single.complete(
        CatalogPage([
          drama('e1', title: '剧一'),
          drama('e2', title: '剧二'),
        ]),
      );
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsOneWidget);
      expect(
        identical(tester.state(find.byType(DramaGridSkeleton)), skeletonState),
        isTrue,
      );
      expect(find.byType(DramaSliverGrid), findsOneWidget);
      final gridElement = tester.element(find.byType(DramaSliverGrid));

      final statusStart = _revealFadeFor(tester, 'status');
      final gridStart = _revealFadeFor(tester, 'grid');
      expect(statusStart.opacity.value, 1.0);
      expect(gridStart.opacity.value, 0.0);

      await tester.pump(const Duration(milliseconds: 125));
      final statusMid = _revealFadeFor(tester, 'status');
      final gridMid = _revealFadeFor(tester, 'grid');
      expect(statusMid.opacity.value, greaterThan(0.5));
      expect(statusMid.opacity.value, lessThan(1.0));
      expect(gridMid.opacity.value, greaterThan(0.5));
      expect(gridMid.opacity.value, lessThan(1.0));

      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsNothing);
      expect(find.byKey(const ValueKey('status')), findsNothing);
      expect(find.byType(DramaSliverGrid), findsOneWidget);
      expect(
        identical(tester.element(find.byType(DramaSliverGrid)), gridElement),
        isTrue,
      );
      expect(_revealFadeFor(tester, 'grid').opacity.value, 1.0);

      await tester.pump(const Duration(milliseconds: 250));
    },
  );

  testWidgets(
    'disableAnimations replaces skeleton with grid immediately on first frame',
    (tester) async {
      final repository = _ExploreTestRepository();
      final store = await openStore();
      await store.setExploreBanner(false);

      await tester.pumpWidget(
        _buildExploreApp(
          repository: repository,
          store: store,
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(find.byType(DramaGridSkeleton), findsOneWidget);

      repository.pendingRecommendations.single.complete(
        CatalogPage([drama('e1', title: '剧一')]),
      );
      await tester.pump();

      expect(find.byType(DramaGridSkeleton), findsNothing);
      expect(find.byType(DramaSliverGrid), findsOneWidget);
      expect(_revealFadeFor(tester, 'grid').opacity.value, 1.0);

      await tester.pump(const Duration(milliseconds: 250));
    },
  );

  testWidgets(
    'desktop sidebar preserves recommendations and the pending category on return',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repository = _ExploreTestRepository();
      final store = await openStore();
      await store.setExploreBanner(false);

      await store.setAcceptedTerms(termsVersion);
      await tester.pumpWidget(DuanjuApp(repository: repository, store: store));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      Future<void> selectTab(String name) async {
        await tester.tap(find.byKey(ValueKey('nav-$name')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }

      repository.pendingRecommendations.single.complete(
        CatalogPage([drama('e1', title: '推荐剧一')]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('推荐剧一'), findsOneWidget);

      await selectTab('categories');
      await tester.tap(find.byKey(const ValueKey('category-short_play')));
      await tester.pump();
      expect(find.byType(DramaGridSkeleton), findsOneWidget);
      final pending = repository.pendingCatalogs['hongguo|short_play|1']!;

      await selectTab('explore');
      expect(find.text('推荐剧一'), findsOneWidget);
      expect(find.byType(DramaGridSkeleton), findsNothing);
      expect(repository.pendingRecommendations, hasLength(1));

      await selectTab('categories');
      expect(repository.pendingCatalogs['hongguo|short_play|1'], same(pending));
      pending.complete(CatalogPage([drama('s1', title: '真人剧一')]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('真人剧一'), findsOneWidget);
      expect(find.byType(DramaGridSkeleton), findsNothing);
    },
  );

  testWidgets(
    'television 960x540 shows compact hero and complete 6-column first row',
    (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repository = _ExploreTestRepository();
      final store = await openStore();
      final resumed = drama(
        'r1',
        title: '八五养娃兴家两相宜',
        category: '年代',
        episodes: 486,
      );
      await store.saveWatch(watching(resumed, episode: 1));

      await tester.pumpWidget(
        AppScope(
          repository: repository,
          formFactor: FormFactor.television,
          child: MaterialApp(
            home: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(
                    televisionInset,
                    27,
                    televisionInset,
                    8,
                  ),
                  child: SizedBox(height: 48),
                ),
                Expanded(child: ExplorePage(store: store)),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      repository.pendingRecommendations.single.complete(
        CatalogPage([
          for (var i = 1; i <= 8; i++)
            drama(
              't$i',
              title: '测试长标题短剧第$i部两行显示验证',
              category: '年代',
              episodes: 100 * i,
            ),
        ]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();

      final heroRect = tester.getRect(find.byType(ExploreHero));
      expect(heroRect.height, 116);
      expect(heroRect.width, 844);

      final playRect = tester.getRect(find.text('继续第 1 集'));
      final detailRect = tester.getRect(find.text('详情'));
      final titleRect = tester.getRect(find.text('八五养娃兴家两相宜'));
      expect(playRect.left, greaterThan(titleRect.left));
      expect(detailRect.left, greaterThan(playRect.right));
      expect((playRect.center.dy - detailRect.center.dy).abs(), lessThan(1));

      final tiles = find.byType(DramaTile);
      expect(tiles, findsNWidgets(6));
      final firstRowTop = tester.getRect(tiles.at(0)).top;
      for (var i = 0; i < 6; i++) {
        final rect = tester.getRect(tiles.at(i));
        expect(rect.top, firstRowTop);
        expect(rect.bottom, lessThanOrEqualTo(540));
      }

      final allTiles = find.byType(DramaTile, skipOffstage: false);
      expect(allTiles, findsNWidgets(8));
      expect(tester.getRect(allTiles.at(6)).top, greaterThan(540));

      // Moving focus from Hero to the grid softens the unfocused primary CTA.
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      addTearDown(
        () => FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic,
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();

      final playButton = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('继续第 1 集'),
          matching: find.byType(FilledButton),
        ),
      );
      final bg = playButton.style?.backgroundColor?.resolve(const {});
      expect(bg?.a, lessThan(0.5));

      await tester.pump(const Duration(milliseconds: 250));
    },
  );
}
