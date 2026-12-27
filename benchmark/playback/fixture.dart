import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;

final samples = <String>[];
SendPort? _forward;

void stamp(String event) {
  final line = 'GUO_VIDEO ${Timeline.now} $event';
  if (_forward case final port?) {
    port.send(line);
  } else {
    samples.add(line);
    debugPrintSynchronously(line);
  }
}

Future<void> serveFixture((String, SendPort) input) async {
  final (directory, ready) = input;
  _forward = ready;
  final files = <String, Uint8List>{};
  await for (final file in Directory(directory).list()) {
    if (file is! File) continue;
    final name = file.uri.pathSegments.last;
    if (!RegExp(
      r'^(full|short|a|b|c)\.mp4$|^story\.m3u8$|^part\d+\.ts$',
    ).hasMatch(name)) {
      continue;
    }
    files[name] = await file.readAsBytes();
  }
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  ready.send(server.port);
  await for (final request in server) {
    unawaited(_send(request, files));
  }
}

Future<void> _send(HttpRequest request, Map<String, Uint8List> files) async {
  final response = request.response;
  try {
    final path = request.uri.pathSegments;
    final data = path.length == 2 ? files[path.last] : null;
    if (data == null) {
      response.statusCode = 404;
      return;
    }
    final name = path.last;
    final profile = path.first;
    final speed = switch (profile) {
      'fast' || 'plain' => 1050000,
      'auto' || 'proxy' => 560000,
      'outage' || 'bursts' => 640000,
      'slow' => 375000,
      'limited' => 365000,
      'tight' => 350000,
      'early' => 385000,
      'double' => 395000,
      'speed' => 540000,
      'hls' => 760000,
      _ => 610000,
    };
    var start = 0, end = data.length;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null) {
      final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
      if (match == null || int.parse(match[1]!) >= data.length) {
        response.statusCode = 416;
        return;
      }
      start = int.parse(match[1]!);
      if (match[2]!.isNotEmpty) {
        end = (int.parse(match[2]!) + 1).clamp(start, end);
      }
      response.statusCode = 206;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-${end - 1}/${data.length}',
      );
    }
    response.headers
      ..set(
        HttpHeaders.contentTypeHeader,
        name.endsWith('.mp4')
            ? 'video/mp4'
            : name.endsWith('.ts')
            ? 'video/mp2t'
            : 'application/vnd.apple.mpegurl',
      )
      ..set('Accept-Ranges', 'bytes')
      ..set('ETag', '"$name"');
    response.contentLength = end - start;
    response.bufferOutput = false;
    stamp(
      'request $profile $name $start ${request.headers.value('X-Fixture') ?? '-'}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 90));
    if (request.method == 'HEAD') return;
    final clock = Stopwatch()..start();
    var off = start;
    while (off < end) {
      final next = (off + 16384).clamp(0, end);
      var target = (next - start) * 1000000 ~/ speed;
      if ((profile == 'outage' || profile == 'bursts') &&
          start <= 1048576 &&
          next > 1048576) {
        target += 3000000;
      }
      if (profile == 'bursts' && start <= 2621440 && next > 2621440) {
        target += 4000000;
      }
      if (profile == 'limited' && start <= 1048576 && next > 1048576) {
        target += 2000000;
      }
      if (profile == 'slow' && start <= 720896 && next > 720896) {
        target += 450000;
      }
      if (profile == 'tight' && start <= 786432 && next > 786432) {
        target += 460000;
      }
      if (profile == 'early' && start <= 524288 && next > 524288) {
        target += 550000;
      }
      if (profile == 'double' && start <= 655360 && next > 655360) {
        target += 440000;
      }
      if (profile == 'double' && start <= 1376256 && next > 1376256) {
        target += 420000;
      }
      if (profile == 'speed' && start <= 917504 && next > 917504) {
        target += 450000;
      }
      final wait = target - clock.elapsedMicroseconds;
      if (wait > 0) await Future<void>.delayed(Duration(microseconds: wait));
      if (profile == 'outage' && off == 1048576) stamp('resumed');
      response.add(Uint8List.sublistView(data, off, next));
      await response.flush();
      off = next;
    }
  } on IOException {
    return;
  } finally {
    try {
      await response.close();
    } on IOException {
      stamp('connection_closed');
    }
  }
}
