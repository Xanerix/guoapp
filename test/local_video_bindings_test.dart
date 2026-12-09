import 'dart:io';

import 'package:duanju_app/local_video_bindings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'support/fakes.dart';

void main() {
  test('binding a local video survives a reopen and can be removed', () async {
    final files = temporaryFiles();
    final videos = Directory.systemTemp.createTempSync('local-video-');
    addTearDown(() => videos.delete(recursive: true).catchError((_) => videos));
    final video = File(path.join(videos.path, '第3集.mp4'))
      ..writeAsBytesSync(const [1, 2, 3]);

    var store = await openStore(const {}, null, files);
    await store.bindLocalVideo('hongguo:100', 3, video.path);
    expect(store.localVideo('hongguo:100', 3)?.path, video.path);
    expect(store.localVideosOf('hongguo:100').single.exists, isTrue);
    expect(store.localVideo('hongguo:100', 4), isNull);

    await store.bindLocalVideo('hongguo:100', 3, '${video.path}.new');
    expect(store.localVideo('hongguo:100', 3)?.path, '${video.path}.new');
    expect(store.localVideosOf('hongguo:100'), hasLength(1));

    store = await openStore(const {}, null, files);
    expect(store.localVideo('hongguo:100', 3)?.path, '${video.path}.new');

    await store.unbindLocalVideo('hongguo:100', 3);
    expect(store.localVideo('hongguo:100', 3), isNull);

    store = await openStore(const {}, null, files);
    expect(store.localVideoBindings, isEmpty);
  });

  test('bindings are capped and a missing file is not usable', () async {
    final store = await openStore();
    for (var episode = 1; episode <= localVideoBoundLimit + 20; episode++) {
      await store.bindLocalVideo('hongguo:1', episode, '/tmp/剧-$episode.mp4');
    }
    expect(store.localVideoBindings, hasLength(localVideoBoundLimit));
    expect(
      store.localVideo('hongguo:1', 1),
      isNull,
      reason: 'the oldest binding is dropped',
    );
    expect(store.localVideo('hongguo:1', localVideoBoundLimit + 20), isNotNull);
    expect(
      store.localVideo('hongguo:1', localVideoBoundLimit + 20)!.exists,
      isFalse,
    );
  });
}
