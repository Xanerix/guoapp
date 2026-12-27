import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'fixture.dart';

String _invoke(String request) {
  final lib = DynamicLibrary.open('libguo_player_probe.so');
  final call = lib
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Utf8>),
        Pointer<Utf8> Function(Pointer<Utf8>)
      >('DuanjuRequest');
  final release = lib
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('DuanjuFree');
  final input = request.toNativeUtf8();
  Pointer<Utf8> output = nullptr;
  try {
    output = call(input);
    if (output == nullptr) throw StateError('Probe response is missing');
    return output.toDartString();
  } finally {
    malloc.free(input);
    if (output != nullptr) release(output);
  }
}

Future<Map<String, dynamic>> requestFixture(String raw, int port) async {
  final input = jsonDecode(raw) as Map<String, dynamic>;
  final action = input['action'];
  if (action == 'resolve' || action == 'preload') {
    final id = input['chapter']['id'] as String;
    input['url'] = 'http://127.0.0.1:$port/proxy/$id';
    stamp('$action ${input['index']} ${input['queueManaged'] == true}');
  } else if (!const {
    'cancelRead',
    'release',
    'cancelPlayback',
  }.contains(action)) {
    return {'ok': true, 'data': <String, dynamic>{}};
  }
  final payload = jsonEncode(input);
  final encoded = await Isolate.run(() => _invoke(payload));
  final result = jsonDecode(encoded) as Map<String, dynamic>;
  if (action == 'preload' && result['ok'] == true) {
    stamp('prepared ${result['data']['prefetchedBytes'] ?? 0}');
  }
  return result;
}
