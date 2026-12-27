import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/theme/app_theme.dart';
import 'package:duanju_app/ui/widgets/drama_grid.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _library = [
  for (var i = 0; i < 2000; i++)
    Drama(
      id: 'demo:$i',
      source: 'demo',
      sourceId: '$i',
      title: '山海之间 · 故事第${i + 1}季',
      category: ['都市', '旅行', '生活'][i % 3],
      episodes: 30 + i % 80,
      cover: 'local:$i',
      tags: const ['旅行', '故事'],
      description: '用于本地复测的虚构剧情简介。' * 10,
    ),
];

class _Covers extends NativeRepository {
  final images = <CoverAsset>[];
  int reads = 0;

  Future<void> generate() async {
    for (var i = 0; i < 6; i++) {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final colors = [
        Colors.teal,
        Colors.indigo,
        Colors.deepOrange,
        Colors.blue,
        Colors.green,
        Colors.purple,
      ];
      canvas.drawColor(colors[i].shade700, BlendMode.src);
      canvas.drawCircle(
        Offset(190, 150.0 + i * 14),
        96,
        Paint()..color = colors[i].shade100,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(380, 570);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      images.add(
        CoverAsset.memory(Uint8List.fromList(bytes!.buffer.asUint8List())),
      );
    }
  }

  @override
  CoverAsset cachedCover(Drama drama) {
    reads++;
    return images[int.parse(drama.sourceId) % images.length];
  }
}

void _result(String name, Map<String, Object> values) {
  debugPrintSynchronously('GUO_PROFILE $name ${jsonEncode(values)}');
}

int _quantile(List<int> samples, double q) {
  final sorted = [...samples]..sort();
  return sorted[(samples.length * q).ceil() - 1];
}

Future<void> _measure(
  String name,
  int count,
  Future<void> Function(int) work,
) async {
  final elapsed = <int>[];
  final stalls = <int>[];
  var first = 0, firstGap = 0;
  for (var i = 0; i <= count; i++) {
    var last = 0, longest = 0;
    final watch = Stopwatch()..start();
    void sample() {
      final now = watch.elapsedMicroseconds;
      if (now - last > longest) longest = now - last;
      last = now;
    }

    final timer = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => sample(),
    );
    try {
      await work(i);
      sample();
    } finally {
      timer.cancel();
      watch.stop();
    }
    if (i == 0) {
      first = last;
      firstGap = longest;
    } else {
      elapsed.add(last);
      stalls.add(longest);
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  _result(name, {
    'firstUs': first,
    'firstLoopGapUs': firstGap,
    'us': elapsed,
    'maxLoopGapUs': stalls,
  });
}

Future<void> _storage() async {
  final tmp = await Directory.systemTemp.createTemp('guo-profile-');
  try {
    final files = LocalFiles(Directory('${tmp.path}/store'));
    WatchEntry watch(int i, int position) => WatchEntry(
      drama: _library[i],
      episode: 1,
      position: position.toDouble(),
      duration: 120,
      updatedAt: DateTime(2026, 1, 1, 0, 0, i + position),
    );
    SharedPreferences.setMockInitialValues({
      'favorites': jsonEncode([for (final d in _library) d.toJson()]),
      'history': jsonEncode([
        for (var i = 0; i < 300; i++) watch(i, 5).toJson(),
      ]),
    });
    final preferences = await SharedPreferences.getInstance();
    final initial = await LocalStore.open(preferences, files);
    initial.dispose();
    await _measure('library', 7, (_) async {
      final next = await LocalStore.open(preferences, files);
      if (next.favorites.length != 2000 || next.history.length != 300) {
        throw StateError('Invalid local library');
      }
      next.dispose();
    });
    final store = await LocalStore.open(preferences, files);
    await _measure(
      'progress',
      11,
      (i) => store.saveWatch(watch(299, 6 + i), quiet: true),
    );
    await _measure('favorite', 7, (_) => store.toggleFavorite(_library[3]));
    await store.waitForPendingWrites();
    store.dispose();
    await _measure('reopen', 7, (_) async {
      final reopened = await LocalStore.open(preferences, files);
      if (reopened.favorites.length != 2000 ||
          reopened.history.length != 300 ||
          reopened.history.first.position != 17 ||
          reopened.following('demo:3')?.knownEpisodes != 33) {
        throw StateError('Data changed after reload');
      }
      reopened.dispose();
    });
  } finally {
    await tmp.delete(recursive: true);
  }
}

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final view = binding.platformDispatcher.views.first;
  final frames = <ui.FrameTiming>[];
  binding.addTimingsCallback(frames.addAll);
  FlutterError.onError = (error) =>
      _result('error', {'error': error.exceptionAsString()});
  PaintingBinding.instance.imageCache.maximumSizeBytes = 128 << 20;
  SourceSite.install(const [SourceSite('demo', '本地测试', '')]);
  final repository = _Covers();
  final scroll = ScrollController();
  final items = ValueNotifier<List<Drama>>(_library);
  final label = ValueNotifier('准备中');
  await repository.generate();
  runApp(
    AppScope(
      repository: repository,
      formFactor: FormFactor.phone,
      child: MaterialApp(
        initialRoute: '/',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(
          Colors.orange,
          Brightness.light,
          television: false,
        ),
        home: Scaffold(
          appBar: AppBar(
            title: ValueListenableBuilder(
              valueListenable: label,
              builder: (_, status, _) => Text('小果 · $status'),
            ),
          ),
          body: CustomScrollView(
            controller: scroll,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: ValueListenableBuilder(
                  valueListenable: items,
                  builder: (_, data, _) => DramaSliverGrid(
                    items: data,
                    onOpen: (drama) => _result('open', {'title': drama.title}),
                    onMore: (drama) => _result('more', {'title': drama.title}),
                    stagger: true,
                    watchedOf: (drama) =>
                        drama.id == 'demo:1' && drama.episodes.isOdd,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await binding.endOfFrame;
  await Future<void>.delayed(const Duration(seconds: 1));
  _result('device', {
    'width': view.physicalSize.width,
    'height': view.physicalSize.height,
    'dpr': view.devicePixelRatio,
    'hz': view.display.refreshRate,
  });
  Future<void> scene(
    String name,
    String title,
    int count,
    void Function(int) step,
  ) async {
    label.value = title;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final finished = Completer<void>();
    final times = <int>[];
    final initialReads = repository.reads;
    void frame(Duration _) {
      times.add(Timeline.now);
      step(times.length);
      if (times.length == count) {
        binding.addPostFrameCallback((_) => finished.complete());
      } else {
        binding.scheduleFrameCallback(frame);
      }
    }

    binding.scheduleFrameCallback(frame);
    await finished.future;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    _result('presented', {
      'scene': name,
      'startUs': times.first,
      'endUs': times.last,
    });
    await Future<void>.delayed(const Duration(milliseconds: 1350));
    final matched = frames
        .where(
          (f) =>
              f.timestampInMicroseconds(ui.FramePhase.buildFinish) >=
                  times.first &&
              f.timestampInMicroseconds(ui.FramePhase.buildStart) <= times.last,
        )
        .toList();
    if (matched.length != count) {
      throw StateError(
        'Incomplete frames ${matched.length}/$count, '
        'range ${times.first}-${times.last}, '
        'last ${frames.last.timestampInMicroseconds(ui.FramePhase.buildStart)}',
      );
    }
    for (var i = 0; i < count; i++) {
      if (matched[i].timestampInMicroseconds(ui.FramePhase.buildStart) >
              times[i] ||
          matched[i].timestampInMicroseconds(ui.FramePhase.buildFinish) <
              times[i]) {
        throw StateError('Unmatched $name frame $i');
      }
    }
    final build = [for (final f in matched) f.buildDuration.inMicroseconds];
    final raster = [for (final f in matched) f.rasterDuration.inMicroseconds];
    final rasterSpan =
        matched.last.timestampInMicroseconds(ui.FramePhase.rasterFinish) -
        matched.first.timestampInMicroseconds(ui.FramePhase.rasterFinish);
    _result(name, {
      'count': build.length,
      'reads': repository.reads - initialReads,
      'build50': _quantile(build, .50),
      'build95': _quantile(build, .95),
      'raster50': _quantile(raster, .50),
      'raster95': _quantile(raster, .95),
      'avgBuild': build.reduce((a, b) => a + b) / count,
      'avgRaster': raster.reduce((a, b) => a + b) / count,
      'slowBuild': build.where((n) => n > 16667).length,
      'slowRaster': raster.where((n) => n > 16667).length,
      'over8333': matched
          .where(
            (f) =>
                f.buildDuration.inMicroseconds > 8333 ||
                f.rasterDuration.inMicroseconds > 8333,
          )
          .length,
      'rasterSpanUs': rasterSpan,
      'uiElapsedUs': times.last - times.first,
    });
  }

  try {
    await scene('scroll', '列表滑动测试', 180, (i) => scroll.jumpTo(i * 75.0));
    await scene('refresh', '资料刷新测试', 100, (i) {
      items.value = [
        ..._library,
        Drama(
          id: 'demo:${i + 2000}',
          source: 'demo',
          sourceId: '0',
          title: '新增 $i',
        ),
      ];
    });
    scroll.jumpTo(0);
    items.value = _library;
    await Future<void>.delayed(const Duration(seconds: 1));
    await scene('visible', '可见海报更新', 100, (i) {
      final copy = _library.toList(growable: false);
      copy[1] = Drama(
        id: 'demo:1',
        source: 'demo',
        sourceId: '1',
        cover: 'local:1',
        title: '故事更新 $i',
        category: '旅行',
        episodes: i,
      );
      items.value = copy;
    });
    label.value = '本地读写测试';
    await _storage();
    label.value = '测试完成';
    _result('done', {'ok': true});
  } catch (error, stack) {
    _result('error', {'error': '$error', 'stack': '$stack'});
  }
}
