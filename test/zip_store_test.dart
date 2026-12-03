import 'dart:convert';
import 'dart:typed_data';

import 'package:duanju_app/mcp/zip_store.dart';
import 'package:flutter_test/flutter_test.dart';

int _u16(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _u32(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

void main() {
  test('store 模式 zip 的结构与内容正确', () {
    final manifest = utf8.encode('{"id":"demo"}');
    final script = utf8.encode('module.exports = {};');
    final zip = zipStore({'manifest.json': manifest, 'main.js': script});

    expect(_u32(zip, 0), 0x04034B50);
    final end = zip.length - 22;
    expect(_u32(zip, end), 0x06054B50);
    expect(_u16(zip, end + 10), 2);
    final directorySize = _u32(zip, end + 12);
    final directoryStart = _u32(zip, end + 16);
    expect(directoryStart + directorySize, end);

    final names = <String, int>{};
    var cursor = directoryStart;
    for (var index = 0; index < 2; index++) {
      expect(_u32(zip, cursor), 0x02014B50);
      final size = _u32(zip, cursor + 20);
      final nameLength = _u16(zip, cursor + 28);
      final offset = _u32(zip, cursor + 42);
      final name = utf8.decode(
        zip.sublist(cursor + 46, cursor + 46 + nameLength),
      );
      final data = zip.sublist(
        offset + 30 + nameLength,
        offset + 30 + nameLength + size,
      );
      names[name] = size;
      expect(data, name == 'manifest.json' ? manifest : script);
      cursor += 46 + nameLength;
    }
    expect(names, {'manifest.json': manifest.length, 'main.js': script.length});
  });

  test('空文件与中文文件名可用', () {
    final zip = zipStore({'空.txt': <int>[], 'a/b.txt': utf8.encode('x')});
    expect(_u32(zip, zip.length - 22), 0x06054B50);
    expect(_u16(zip, zip.length - 22 + 10), 2);
  });
}
