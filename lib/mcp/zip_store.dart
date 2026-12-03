import 'dart:convert';
import 'dart:typed_data';

final _crcTable = List<int>.generate(256, (index) {
  var value = index;
  for (var bit = 0; bit < 8; bit++) {
    value = (value & 1) != 0 ? 0xEDB88320 ^ (value >> 1) : value >> 1;
  }
  return value & 0xFFFFFFFF;
});

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

class _Writer {
  final _bytes = BytesBuilder(copy: false);

  int get length => _bytes.length;

  void u16(int value) => _bytes.add([value & 0xFF, (value >> 8) & 0xFF]);

  void u32(int value) => _bytes.add([
    value & 0xFF,
    (value >> 8) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 24) & 0xFF,
  ]);

  void raw(List<int> value) => _bytes.add(value);

  Uint8List take() => _bytes.takeBytes();
}

class _Entry {
  const _Entry(this.name, this.crc, this.size, this.offset);
  final List<int> name;
  final int crc;
  final int size;
  final int offset;
}

Uint8List zipStore(Map<String, List<int>> files) {
  final now = DateTime.now();
  final time =
      ((now.hour << 11) | (now.minute << 5) | (now.second ~/ 2)) & 0xFFFF;
  final date = (((now.year - 1980) << 9) | (now.month << 5) | now.day) & 0xFFFF;
  final out = _Writer();
  final entries = <_Entry>[];
  for (final entry in files.entries) {
    final name = utf8.encode(entry.key);
    final data = entry.value;
    final crc = _crc32(data);
    entries.add(_Entry(name, crc, data.length, out.length));
    out
      ..u32(0x04034B50)
      ..u16(20)
      ..u16(0x0800)
      ..u16(0)
      ..u16(time)
      ..u16(date)
      ..u32(crc)
      ..u32(data.length)
      ..u32(data.length)
      ..u16(name.length)
      ..u16(0)
      ..raw(name)
      ..raw(data);
  }
  final directoryStart = out.length;
  for (final entry in entries) {
    out
      ..u32(0x02014B50)
      ..u16(20)
      ..u16(20)
      ..u16(0x0800)
      ..u16(0)
      ..u16(time)
      ..u16(date)
      ..u32(entry.crc)
      ..u32(entry.size)
      ..u32(entry.size)
      ..u16(entry.name.length)
      ..u16(0)
      ..u16(0)
      ..u16(0)
      ..u16(0)
      ..u32(0)
      ..u32(entry.offset)
      ..raw(entry.name);
  }
  final directorySize = out.length - directoryStart;
  out
    ..u32(0x06054B50)
    ..u16(0)
    ..u16(0)
    ..u16(entries.length)
    ..u16(entries.length)
    ..u32(directorySize)
    ..u32(directoryStart)
    ..u16(0);
  return out.take();
}
