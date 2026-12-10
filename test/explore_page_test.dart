import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_page.dart';
import 'package:duanju_app/ui/widgets/drama_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ExploreTestRepository extends FakeRepository {
  final pendingRecommendations = <Completer<CatalogPage>>[];
  final pendingCatalogs = <String, Completer<CatalogPage>>{};
  final pendingCovers = <String, Completer<CoverAsset>>{};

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
    'desktop mode switches tabs and back without key or controller conflicts',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repository = _ExploreTestRepository();
      final store = await openStore();
      await store.setExploreBanner(false);

      await tester.pumpWidget(
        _buildExploreApp(
          repository: repository,
          store: store,
          formFactor: FormFactor.window,
        ),
      );
      await tester.pump();

      repository.pendingRecommendations.single.complete(
        CatalogPage([drama('e1', title: '推荐剧一')]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('推荐剧一'), findsOneWidget);

      await tester.tap(find.text('真人剧'));
      await tester.pump();
      expect(find.byType(DramaGridSkeleton), findsOneWidget);

      await tester.tap(find.text('推荐'));
      await tester.pump();
      expect(find.text('推荐剧一'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.byType(DramaGridSkeleton), findsNothing);

      await tester.tap(find.text('真人剧'));
      await tester.pump();
      repository.pendingCatalogs['hongguo|short_play|1']!.complete(
        CatalogPage([drama('s1', title: '真人剧一')]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('真人剧一'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 250));
    },
  );
}
