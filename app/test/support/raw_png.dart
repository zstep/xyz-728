import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef PngPixel = ({int r, int g, int b, int a});

class RawPng {
  RawPng(this.width, this.height, this._rgba);

  final int width;
  final int height;
  final Uint8List _rgba;

  PngPixel pixel(int x, int y) {
    final i = (y * width + x) * 4;
    return (r: _rgba[i], g: _rgba[i + 1], b: _rgba[i + 2], a: _rgba[i + 3]);
  }
}

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  return crc ^ 0xFFFFFFFF;
}

void _writeChunk(BytesBuilder out, String type, List<int> data) {
  final header = ByteData(4)..setUint32(0, data.length);
  out.add(header.buffer.asUint8List());
  final name = ascii.encode(type);
  out.add(name);
  out.add(data);
  final crc = ByteData(4)..setUint32(0, _crc32([...name, ...data]));
  out.add(crc.buffer.asUint8List());
}

/// A transparent RGBA PNG, with optional pixels painted in 8-bit values.
Uint8List testPng(int width, int height, {PngPixel Function(int x, int y)? pixel}) {
  final stride = width * 4;
  final raw = Uint8List((stride + 1) * height);
  for (var y = 0; y < height; y++) {
    final row = y * (stride + 1);
    raw[row] = 0;
    for (var x = 0; x < width; x++) {
      final p = pixel?.call(x, y);
      if (p == null) continue;
      final i = row + 1 + x * 4;
      raw[i] = p.r;
      raw[i + 1] = p.g;
      raw[i + 2] = p.b;
      raw[i + 3] = p.a;
    }
  }
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8)
    ..setUint8(9, 6)
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  final out = BytesBuilder(copy: false)..add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  _writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _writeChunk(out, 'IDAT', ZLibEncoder().convert(raw));
  _writeChunk(out, 'IEND', const []);
  return out.takeBytes();
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = p - a < 0 ? a - p : p - a;
  final pb = p - b < 0 ? b - p : p - b;
  final pc = p - c < 0 ? c - p : p - c;
  if (pa <= pb && pa <= pc) return a;
  if (pb <= pc) return b;
  return c;
}

/// Reads an 8-bit, non-interlaced PNG (RGBA, RGB, gray or gray+alpha).
RawPng decodeTestPng(Uint8List bytes) {
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (bytes.length < 8 || !Iterable<int>.generate(8).every((i) => bytes[i] == signature[i])) {
    throw const FormatException('Not a PNG');
  }
  final view = ByteData.sublistView(bytes);
  var position = 8;
  int? width;
  int? height;
  int? colorType;
  var compressed = <int>[];
  var done = false;
  while (!done && position + 12 <= bytes.length) {
    final length = view.getUint32(position);
    final type = ascii.decode(bytes.sublist(position + 4, position + 8));
    final data = bytes.sublist(position + 8, position + 8 + length);
    position += 12 + length;
    switch (type) {
      case 'IHDR':
        final header = ByteData.sublistView(data);
        width = header.getUint32(0);
        height = header.getUint32(4);
        final bitDepth = data[8];
        colorType = data[9];
        if (bitDepth != 8 || data[10] != 0 || data[11] != 0 || data[12] != 0) {
          throw const FormatException('Unsupported PNG layout');
        }
      case 'IDAT':
        compressed = [...compressed, ...data];
      case 'IEND':
        done = true;
    }
  }
  final w = width;
  final h = height;
  final channels = switch (colorType) {
    6 => 4,
    2 => 3,
    0 => 1,
    4 => 2,
    _ => throw const FormatException('Unsupported PNG color type'),
  };
  if (w == null || h == null) throw const FormatException('Missing PNG header');
  final inflated = ZLibDecoder().convert(compressed);
  final stride = w * channels;
  final out = Uint8List(w * h * 4);
  var previous = Uint8List(stride);
  var offset = 0;
  for (var y = 0; y < h; y++) {
    final filter = inflated[offset++];
    final row = Uint8List(stride);
    for (var x = 0; x < stride; x++) {
      final value = inflated[offset++];
      final a = x >= channels ? row[x - channels] : 0;
      final b = previous[x];
      final c = x >= channels ? previous[x - channels] : 0;
      final decoded = switch (filter) {
        0 => value,
        1 => value + a,
        2 => value + b,
        3 => value + ((a + b) >> 1),
        4 => value + _paeth(a, b, c),
        _ => throw FormatException('Unknown PNG filter $filter'),
      };
      row[x] = decoded & 0xFF;
    }
    for (var x = 0; x < w; x++) {
      final (int r, int g, int b, int a) = switch (channels) {
        4 => (row[x * 4], row[x * 4 + 1], row[x * 4 + 2], row[x * 4 + 3]),
        3 => (row[x * 3], row[x * 3 + 1], row[x * 3 + 2], 255),
        2 => (row[x * 2], row[x * 2], row[x * 2], row[x * 2 + 1]),
        _ => (row[x], row[x], row[x], 255),
      };
      final i = (y * w + x) * 4;
      out[i] = r;
      out[i + 1] = g;
      out[i + 2] = b;
      out[i + 3] = a;
    }
    previous = row;
  }
  return RawPng(w, h, out);
}
