import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/cover_loader.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CoverRepository extends FakeRepository {
  final started = <String>[];
  final pending = <String, Completer<CoverAsset>>{};

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) {
    started.add(drama.id);
    return (pending[drama.id] = Completer<CoverAsset>()).future;
  }
}

String _id(int index) => 'hongguo:$index';

class _ThrowingCoverRepository extends FakeRepository {
  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) =>
      throw StateError('synchronous failure');
}

void main() {
  testWidgets(
    'first cover starts at once, burst waits briefly, six at a time',
    (tester) async {
      final repository = _CoverRepository();
      CoverRequest request(int index) =>
          CoverLoader.request(repository, drama('$index'));
      final requests = {
        for (var index = 0; index < 8; index++) index: request(index),
      };

      expect(repository.started, [_id(0)]);
      await tester.pump(const Duration(milliseconds: 100));
      expect(repository.started, [_id(0)]);
      requests[7]!.cancel();
      await tester.pump(const Duration(milliseconds: 60));
      expect(repository.started, [
        for (var index = 0; index < 6; index++) _id(index),
      ]);

      requests[8] = request(8);
      requests[9] = request(9);
      await tester.pump(const Duration(milliseconds: 160));
      expect(repository.started, hasLength(6));

      repository.pending[_id(0)]!.complete(
        const CoverAsset.file('/covers/0.jpg'),
      );
      expect((await requests[0]!.asset).path, '/covers/0.jpg');
      await tester.pump();
      expect(repository.started.last, _id(9));

      requests[8]!.cancel();
      repository.pending[_id(1)]!.completeError(StateError('失败'));
      await expectLater(requests[1]!.asset, throwsStateError);
      await tester.pump();
      expect(repository.started.last, _id(6));

      repository.pending[_id(2)]!.complete(
        const CoverAsset.file('/covers/2.jpg'),
      );
      await tester.pump();
      expect(repository.started, hasLength(8));
      expect(repository.started, isNot(contains(_id(7))));
      expect(repository.started, isNot(contains(_id(8))));

      for (final completer in repository.pending.values) {
        if (!completer.isCompleted) {
          completer.complete(const CoverAsset.file(''));
        }
      }
      await tester.pump();
    },
  );

  test('synchronous cover failures release their request slots', () async {
    final data = _ThrowingCoverRepository();
    await Future.wait([
      for (var i = 0; i < 8; i++)
        expectLater(
          CoverLoader.request(data, drama('bad$i')).asset,
          throwsStateError,
        ),
    ]).timeout(const Duration(seconds: 3));
  });
}
