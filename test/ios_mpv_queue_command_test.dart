import 'package:duanju_app/ios_mpv_queue_player.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bundled mpv 0.36 receives options directly after append', () {
    expect(
      IOSMpvQueuePlayer.loadfileCommand('video', 'start=0', 'mpv 0.36.0'),
      ['loadfile', 'video', 'append', 'start=0'],
    );
    expect(
      IOSMpvQueuePlayer.loadfileCommand('video', 'start=0', 'mpv 0.37.0'),
      ['loadfile', 'video', 'append', 'start=0'],
    );
  });

  test('mpv 0.38 and newer receive the insertion index before options', () {
    for (final version in [
      'mpv 0.38.0',
      'mpv 0.41.0-git',
      'mpv v0.42.0',
      'mpv 1.0.0',
    ]) {
      expect(IOSMpvQueuePlayer.loadfileCommand('video', 'start=0', version), [
        'loadfile',
        'video',
        'append',
        '-1',
        'start=0',
      ]);
    }
  });

  test('unknown command syntax fails explicitly', () {
    expect(
      () => IOSMpvQueuePlayer.loadfileCommand('video', 'start=0', ''),
      throwsStateError,
    );
  });

  test('loadfileOptions encodes queued start offset in seconds', () {
    final zero = IOSMpvQueuePlayer.loadfileOptions(headers: const {});
    expect(zero, contains('start=0'));

    final skipped = IOSMpvQueuePlayer.loadfileOptions(
      headers: const {'Referer': 'https://example.test'},
      start: const Duration(seconds: 90),
    );
    expect(skipped, contains('start=90'));
    expect(IOSMpvQueuePlayer.loadfileCommand('video', skipped, 'mpv 0.42.0'), [
      'loadfile',
      'video',
      'append',
      '-1',
      skipped,
    ]);
  });
}
