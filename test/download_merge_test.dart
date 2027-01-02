import 'dart:io';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/download_merge.dart';
import 'package:duanju_app/media_pipeline.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _LocalRepository extends FakeRepository {
  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      PlaybackPlan(url: '/videos/${episode.number}.mp4', local: true);
}

class _Executor implements MediaExecutor {
  final heights = <String, int>{};
  final sars = <String, String?>{};
  final audios = <String, Map<String, dynamic>?>{};
  final runs = <List<String>>[];
  final concatFiles = <String>[];

  @override
  Future<MediaProbe> probe(String file) async {
    final hasCustomAudio = audios.containsKey(file);
    final audio = hasCustomAudio
        ? audios[file]
        : {
            'codec_type': 'audio',
            'codec_name': 'aac',
            'profile': 'LC',
            'sample_rate': '44100',
            'channels': 2,
          };
    return MediaProbe({
      'format': {'duration': '12'},
      'streams': [
        {
          'codec_type': 'video',
          'codec_name': 'h264',
          'height': heights[file] ?? 1080,
          if (sars.containsKey(file)) 'sample_aspect_ratio': sars[file],
        },
        ?audio,
      ],
    });
  }

  @override
  Future<void> run(
    List<String> arguments, {
    double duration = 0,
    void Function(double)? progress,
  }) async {
    runs.add(arguments);
    final listIndex = arguments.indexOf('concat');
    if (listIndex >= 0) {
      final inputIndex = arguments.indexOf('-i');
      if (inputIndex >= 0 && inputIndex + 1 < arguments.length) {
        concatFiles.add(await File(arguments[inputIndex + 1]).readAsString());
      }
    }
  }

  @override
  Future<void> cancel() async {}
}

void main() {
  final show = drama('a', title: '剧甲');

  test('episode numbers collapse into ranges', () {
    expect(episodeRanges([1, 2, 3, 5, 7, 8, 9]), '1-3、5、7-9');
    expect(episodeRanges([4]), '4');
  });

  test('file names keep short ranges and summarize long ones', () {
    expect(mergeFileName('剧/甲', [1, 2, 3, 5]), '剧_甲 第1-3、5集.mp4');
    expect(
      mergeFileName('剧甲', [for (var i = 1; i <= 40; i += 2) i]),
      '剧甲 第1-39集等20集.mp4',
    );
  });

  test('episodes with a different video format are refused', () async {
    final executor = _Executor()
      ..heights.addAll({
        '/videos/1.mp4': 1080,
        '/videos/2.mp4': 720,
        '/videos/3.mp4': 1080,
        '/videos/5.mp4': 720,
      });
    final merge = DownloadMerge(_LocalRepository(), executor: executor);
    addTearDown(merge.dispose);

    await expectLater(
      merge.prepare([
        downloadJob(show, 5),
        downloadJob(show, 1),
        downloadJob(show, 2),
        downloadJob(show, 3),
      ]),
      throwsA(
        isA<AppFailure>().having(
          (failure) => failure.message,
          'message',
          startsWith('第 2、5 集的画面格式和其余集不同'),
        ),
      ),
    );
  });

  test('episodes mixing audio and silent tracks are refused', () async {
    final executor = _Executor()..audios['/videos/2.mp4'] = null;
    final merge = DownloadMerge(_LocalRepository(), executor: executor);
    addTearDown(merge.dispose);

    await expectLater(
      merge.prepare([
        downloadJob(show, 1),
        downloadJob(show, 2),
        downloadJob(show, 3),
      ]),
      throwsA(
        isA<AppFailure>().having(
          (failure) => failure.message,
          'message',
          startsWith('第 2 集的音轨有无状态和其余集不同'),
        ),
      ),
    );
  });

  test(
    'missing or 0:1 sample aspect ratio matches 1:1 without re-encoding',
    () async {
      final executor = _Executor()
        ..sars.addAll({
          '/videos/1.mp4': '1:1',
          '/videos/2.mp4': null,
          '/videos/3.mp4': '0:1',
        });
      final merge = DownloadMerge(_LocalRepository(), executor: executor);
      addTearDown(merge.dispose);

      await merge.prepare([
        downloadJob(show, 1),
        downloadJob(show, 2),
        downloadJob(show, 3),
      ]);
      await merge.write('saf:1.mp4');

      expect(executor.runs, hasLength(1));
      expect(executor.runs.single.take(4), ['-f', 'concat', '-safe', '0']);
    },
  );

  test(
    'only episodes with different audio profile are normalized before concat',
    () async {
      final executor = _Executor()
        ..audios['/videos/2.mp4'] = {
          'codec_type': 'audio',
          'codec_name': 'aac',
          'profile': 'HE-AACv2',
          'sample_rate': '44100',
          'channels': 2,
        };
      final merge = DownloadMerge(_LocalRepository(), executor: executor);
      addTearDown(merge.dispose);

      await merge.prepare([
        downloadJob(show, 1),
        downloadJob(show, 2),
        downloadJob(show, 3),
      ]);
      await merge.write('saf:1.mp4');

      expect(executor.runs, hasLength(2));
      final normalize = executor.runs.first;
      expect(normalize.sublist(0, 2), ['-i', '/videos/2.mp4']);
      expect(normalize, containsAllInOrder(['-c:v', 'copy', '-c:a', 'aac']));
      expect(normalize, containsAllInOrder(['-profile:a', 'aac_low']));
      expect(normalize, containsAllInOrder(['-ar', '44100', '-ac', '2']));
      final normalizedPath = normalize.last;
      expect(executor.runs.last.take(4), ['-f', 'concat', '-safe', '0']);
      expect(executor.concatFiles.single, contains("file '/videos/1.mp4'"));
      expect(executor.concatFiles.single, contains("file '$normalizedPath'"));
      expect(executor.concatFiles.single, contains("file '/videos/3.mp4'"));
    },
  );

  test('non-LC audio formats normalize all episodes to AAC-LC', () async {
    final executor = _Executor()
      ..audios['/videos/1.mp4'] = {
        'codec_type': 'audio',
        'codec_name': 'aac',
        'profile': 'HE-AACv2',
        'sample_rate': '44100',
        'channels': 2,
      }
      ..audios['/videos/2.mp4'] = {
        'codec_type': 'audio',
        'codec_name': 'aac',
        'profile': 'HE-AAC',
        'sample_rate': '48000',
        'channels': 2,
      };
    final merge = DownloadMerge(_LocalRepository(), executor: executor);
    addTearDown(merge.dispose);

    await merge.prepare([downloadJob(show, 1), downloadJob(show, 2)]);
    await merge.write('saf:1.mp4');

    expect(executor.runs, hasLength(3));
    expect(executor.runs[0].sublist(0, 2), ['-i', '/videos/1.mp4']);
    expect(executor.runs[1].sublist(0, 2), ['-i', '/videos/2.mp4']);
    expect(executor.runs[2].take(4), ['-f', 'concat', '-safe', '0']);
  });

  test('selected episodes are concatenated in episode order', () async {
    final executor = _Executor();
    final merge = DownloadMerge(_LocalRepository(), executor: executor);
    addTearDown(merge.dispose);

    await merge.prepare([downloadJob(show, 3), downloadJob(show, 1)]);
    expect(merge.fileName, '剧甲 第1、3集.mp4');
    await merge.write('saf:1.mp4');

    final arguments = executor.runs.single;
    expect(arguments.take(4), ['-f', 'concat', '-safe', '0']);
    expect(arguments, isNot(contains('+faststart')));
    expect(arguments.last, 'saf:1.mp4');
  });
}
