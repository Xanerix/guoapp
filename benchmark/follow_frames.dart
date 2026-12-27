import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_files.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/follow/follow_page.dart';
import 'package:duanju_app/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _size = int.fromEnvironment('FOLLOW_COUNT', defaultValue: 2000);
const _queries = ['s', 'sx', 'sxz', 'sx', 's', '山', '山下', '山下之', '山下', '山'];

Future<void> main() async {
  final output = File('follow-frames.json');
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final errors = <String>[];
  FlutterError.onError = (details) => errors.add(details.exceptionAsString());
  final directory = await Directory.systemTemp.createTemp('guo-follow-');
  try {
    if (!const bool.fromEnvironment('DISABLE_REMOTE_IMAGES')) {
      throw StateError('Use --dart-define=DISABLE_REMOTE_IMAGES=true');
    }
    const titles = ['山下之约', '长夜未央', '云端来信', '此刻正好', '月光小镇'];
    SourceSite.install(const [SourceSite('demo', '演示', '')]);
    SharedPreferences.setMockInitialValues({
      'favorites': jsonEncode([
        for (var i = 0; i < _size; i++)
          Drama(
            id: 'demo:$i',
            source: 'demo',
            title: '${titles[i % titles.length]}：故事第${i + 1}季',
            episodes: 40,
          ).toJson(),
      ]),
    });
    final store = await LocalStore.open(
      await SharedPreferences.getInstance(),
      LocalFiles(Directory('${directory.path}/store')),
    );
    if (store.favorites.length != _size) throw StateError('Invalid fixture');
    final focus = FocusNode();
    final samples = <ui.FrameTiming>[];
    binding.addTimingsCallback(samples.addAll);
    runApp(
      AppScope(
        repository: NativeRepository(),
        formFactor: FormFactor.window,
        child: MaterialApp(
          theme: AppTheme.build(
            Colors.orange,
            Brightness.light,
            television: false,
          ),
          home: FollowPage(store: store, entryFocus: focus, onExitUp: () {}),
        ),
      ),
    );
    await binding.endOfFrame;
    await Future<void>.delayed(const Duration(seconds: 1));
    TextEditingController? input;
    void locate(Element node) {
      final widget = node.widget;
      if (widget is TextField) input = widget.controller;
      node.visitChildren(locate);
    }

    locate(binding.rootElement!);
    if (input == null) throw StateError('Search field missing');

    final ids = <int>{};
    final done = Completer<void>();
    final dispatcher = binding.platformDispatcher;
    final view = dispatcher.views.first;
    const warmup = 20;
    const count = 120;
    var index = 0;
    int? first;
    void step(Duration _) {
      final completed = dispatcher.frameData.frameNumber;
      if (index == 1) first = completed;
      if (index > warmup) ids.add(completed);
      if (index == warmup + count) {
        done.complete();
        return;
      }
      input!.text = _queries[index % _queries.length];
      index++;
      binding.scheduleFrameCallback(step);
    }

    binding.scheduleFrameCallback(step);
    await done.future.timeout(const Duration(minutes: 1));
    await Future<void>.delayed(const Duration(seconds: 2));
    final frames = samples.where((f) => ids.contains(f.frameNumber)).toList();
    if (frames.length != count) {
      throw StateError('Got ${frames.length} of $count frames');
    }
    output.writeAsStringSync(
      jsonEncode({
        'favorites': _size,
        'view': [view.physicalSize.width, view.physicalSize.height],
        'dpr': view.devicePixelRatio,
        'hz': view.display.refreshRate,
        'errors': errors,
        'firstBuildUs': samples
            .firstWhere((f) => f.frameNumber == first)
            .buildDuration
            .inMicroseconds,
        'buildUs': [
          for (final frame in frames) frame.buildDuration.inMicroseconds,
        ],
        'rasterUs': [
          for (final frame in frames) frame.rasterDuration.inMicroseconds,
        ],
        'rasterFinishUs': [
          for (final frame in frames)
            frame.timestampInMicroseconds(ui.FramePhase.rasterFinish),
        ],
      }),
    );
  } catch (error, stack) {
    errors.add('$error\n$stack');
    output.writeAsStringSync(jsonEncode({'errors': errors}));
  } finally {
    await directory.delete(recursive: true);
  }
  exit(errors.isEmpty ? 0 : 1);
}
