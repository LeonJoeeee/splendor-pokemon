// Fetch the 56 unique Gen-1 Pokémon pixel-art sprites (Gen 5 Black/White 96x96)
// referenced by ../src/data/cards.ts (+ Pikachu #25) into app/assets/sprites/<dexId>.png
// for offline APK bundling, losslessly trimming excess transparent margins into a tight
// centered square so every sprite renders crisp and legible on both phones and tablets.
// Artwork belongs to original rights holders; assets/sprites/*.png is gitignored.
// Usage (from app/): dart run tool/fetch_sprites.dart [--force]

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const String _spriteStyleMarker = 'gen5-bw-pixel-trimmed-v1';
const int _minSquareCanvasPx = 44;
const int _trimMarginPx = 2;

Future<void> main(List<String> args) async {
  final forceRefetch = args.contains('--force');
  final scriptDir = File.fromUri(Platform.script).parent;
  final appDir = scriptDir.parent;
  final repoDir = appDir.parent;
  final cardsFile = File('${repoDir.path}/src/data/cards.ts');
  if (!cardsFile.existsSync()) {
    stderr.writeln('Error: ${cardsFile.path} not found.');
    exitCode = 1;
    return;
  }

  final text = await cardsFile.readAsString();
  final matches = RegExp(r'"dexId"\s*:\s*(\d+)').allMatches(text);
  final dexIds = <int>{
    25, // Pikachu home screen cover emblem
    for (final m in matches) int.parse(m.group(1)!),
  }.toList()
    ..sort();

  final outDir = Directory('${appDir.path}/assets/sprites');
  await outDir.create(recursive: true);

  final markerFile = File('${outDir.path}/.sprite_style');
  final styleMatches = !forceRefetch &&
      markerFile.existsSync() &&
      markerFile.readAsStringSync().trim() == _spriteStyleMarker;

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  var ok = 0;
  var skipped = 0;
  var trimmed = 0;
  final failed = <int>[];

  const concurrency = 6;
  var cursor = 0;

  Future<void> worker() async {
    while (true) {
      if (cursor >= dexIds.length) return;
      final id = dexIds[cursor++];
      final outFile = File('${outDir.path}/$id.png');
      if (styleMatches && outFile.existsSync() && outFile.lengthSync() > 128) {
        skipped++;
        ok++;
        continue;
      }

      final urls = [
        Uri.parse(
          'https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/versions/generation-v/black-white/$id.png',
        ),
        Uri.parse(
          'https://cdn.jsdelivr.net/gh/PokeAPI/sprites@master/sprites/pokemon/versions/generation-v/black-white/$id.png',
        ),
        Uri.parse(
          'https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/versions/generation-iii/firered-leafgreen/$id.png',
        ),
      ];

      List<int>? bytes;
      for (final uri in urls) {
        try {
          final req = await client.getUrl(uri).timeout(const Duration(seconds: 15));
          final res = await req.close().timeout(const Duration(seconds: 15));
          if (res.statusCode == 200) {
            final chunks = await res
                .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
                .timeout(const Duration(seconds: 25));
            if (chunks.length > 128 && _hasPngSignature(chunks)) {
              bytes = chunks;
              break;
            }
          } else {
            await res.drain<void>().timeout(const Duration(seconds: 5));
          }
        } catch (_) {
          // Try next fallback mirror.
        }
      }

      if (bytes != null) {
        final raw = Uint8List.fromList(bytes);
        final processed = _trimPixelPngToSquare(
          raw,
          margin: _trimMarginPx,
          minSide: _minSquareCanvasPx,
        );
        if (processed != null) {
          trimmed++;
        }
        final tmp = File('${outFile.path}.tmp');
        await tmp.writeAsBytes(processed ?? raw, flush: true);
        await tmp.rename(outFile.path);
        ok++;
      } else {
        failed.add(id);
        stderr.writeln('FAIL dexId=$id');
      }
    }
  }

  await Future.wait(List.generate(concurrency, (_) => worker()));
  client.close(force: true);

  if (failed.isEmpty) {
    await markerFile.writeAsString('$_spriteStyleMarker\n', flush: true);
  }

  stdout.writeln(
    'sprites ($_spriteStyleMarker): $ok/${dexIds.length} ready '
    '(cached=$skipped, trimmed=$trimmed, failed=${failed.length}) -> ${outDir.path}',
  );
  if (failed.isNotEmpty) {
    exitCode = 1;
  }
}

bool _hasPngSignature(List<int> bytes) {
  if (bytes.length < 8) return false;
  const sig = [137, 80, 78, 71, 13, 10, 26, 10];
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != sig[i]) return false;
  }
  return true;
}

/// Losslessly decodes a non-interlaced 8-bit PNG (color types 2, 3+tRNS, or 6),
/// trims transparent margins to a tight centered square (at least [minSide] px),
/// and re-encodes as crisp 32-bit RGBA PNG without any pixel resampling.
Uint8List? _trimPixelPngToSquare(
  Uint8List pngBytes, {
  required int margin,
  required int minSide,
}) {
  if (pngBytes.length < 33) return null;
  const sig = [137, 80, 78, 71, 13, 10, 26, 10];
  for (var i = 0; i < 8; i++) {
    if (pngBytes[i] != sig[i]) return null;
  }

  final bd = ByteData.sublistView(pngBytes);
  var offset = 8;
  int? width;
  int? height;
  int? bitDepth;
  int? colorType;
  int? interlace;
  Uint8List? palette;
  Uint8List? trns;
  final idat = BytesBuilder(copy: false);

  while (offset + 12 <= pngBytes.length) {
    final len = bd.getUint32(offset, Endian.big);
    final type = String.fromCharCodes(pngBytes.sublist(offset + 4, offset + 8));
    final dataStart = offset + 8;
    final dataEnd = dataStart + len;
    if (dataEnd + 4 > pngBytes.length) return null;

    if (type == 'IHDR' && len == 13) {
      width = bd.getUint32(dataStart, Endian.big);
      height = bd.getUint32(dataStart + 4, Endian.big);
      bitDepth = pngBytes[dataStart + 8];
      colorType = pngBytes[dataStart + 9];
      final compression = pngBytes[dataStart + 10];
      final filter = pngBytes[dataStart + 11];
      interlace = pngBytes[dataStart + 12];
      if (compression != 0 || filter != 0 || interlace != 0) return null;
    } else if (type == 'PLTE') {
      palette = Uint8List.sublistView(pngBytes, dataStart, dataEnd);
    } else if (type == 'tRNS') {
      trns = Uint8List.sublistView(pngBytes, dataStart, dataEnd);
    } else if (type == 'IDAT') {
      idat.add(Uint8List.sublistView(pngBytes, dataStart, dataEnd));
    } else if (type == 'IEND') {
      break;
    }
    offset = dataEnd + 4;
  }

  if (width == null || height == null || width <= 0 || height <= 0) return null;
  if (bitDepth != 8 && !(colorType == 3 && (bitDepth == 4 || bitDepth == 2 || bitDepth == 1))) {
    return null;
  }
  if (colorType != 2 && colorType != 3 && colorType != 6) return null;
  if (colorType == 3 && palette == null) return null;

  final inflated = Uint8List.fromList(zlib.decode(idat.takeBytes()));
  final channels = colorType == 6 ? 4 : (colorType == 2 ? 3 : 1);
  final bitsPerPixel = channels * bitDepth!;
  final bytesPerPixel = math.max(1, (bitsPerPixel + 7) ~/ 8);
  final stride = (width * bitsPerPixel + 7) ~/ 8;
  if (inflated.length < height * (stride + 1)) return null;

  final recon = Uint8List(height * stride);
  for (var y = 0; y < height; y++) {
    final filterType = inflated[y * (stride + 1)];
    final srcRow = y * (stride + 1) + 1;
    final dstRow = y * stride;
    for (var x = 0; x < stride; x++) {
      final rawByte = inflated[srcRow + x];
      final a = x >= bytesPerPixel ? recon[dstRow + x - bytesPerPixel] : 0;
      final b = y > 0 ? recon[dstRow - stride + x] : 0;
      final c = (x >= bytesPerPixel && y > 0)
          ? recon[dstRow - stride + x - bytesPerPixel]
          : 0;
      final val = switch (filterType) {
        0 => rawByte,
        1 => (rawByte + a) & 0xFF,
        2 => (rawByte + b) & 0xFF,
        3 => (rawByte + ((a + b) >> 1)) & 0xFF,
        4 => (rawByte + _paeth(a, b, c)) & 0xFF,
        _ => rawByte,
      };
      recon[dstRow + x] = val;
    }
  }

  // Convert reconstructed scanlines into 32-bit RGBA buffer.
  final rgba = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    final rowOff = y * stride;
    for (var x = 0; x < width; x++) {
      final dst = (y * width + x) * 4;
      if (colorType == 6) {
        final src = rowOff + x * 4;
        rgba[dst] = recon[src];
        rgba[dst + 1] = recon[src + 1];
        rgba[dst + 2] = recon[src + 2];
        rgba[dst + 3] = recon[src + 3];
      } else if (colorType == 2) {
        final src = rowOff + x * 3;
        rgba[dst] = recon[src];
        rgba[dst + 1] = recon[src + 1];
        rgba[dst + 2] = recon[src + 2];
        rgba[dst + 3] = 255;
      } else {
        final idx = _readPaletteIndex(recon, rowOff, x, bitDepth);
        final pOff = idx * 3;
        if (pOff + 2 < palette!.length) {
          rgba[dst] = palette[pOff];
          rgba[dst + 1] = palette[pOff + 1];
          rgba[dst + 2] = palette[pOff + 2];
          rgba[dst + 3] = (trns != null && idx < trns.length) ? trns[idx] : 255;
        }
      }
    }
  }

  // Locate tight non-transparent bounding box.
  var minX = width;
  var minY = height;
  var maxX = -1;
  var maxY = -1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (rgba[(y * width + x) * 4 + 3] > 0) {
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < minX || maxY < minY) return null;

  final contentW = maxX - minX + 1;
  final contentH = maxY - minY + 1;
  final outSide = math.max(minSide, math.max(contentW, contentH) + margin * 2);
  final padX = (outSide - contentW) ~/ 2;
  final padY = (outSide - contentH) ~/ 2;

  final outRgba = Uint8List(outSide * outSide * 4);
  for (var y = 0; y < contentH; y++) {
    final srcRowStart = ((minY + y) * width + minX) * 4;
    final dstRowStart = ((padY + y) * outSide + padX) * 4;
    outRgba.setRange(
      dstRowStart,
      dstRowStart + contentW * 4,
      rgba,
      srcRowStart,
    );
  }

  return _encodeRgbaPng(outRgba, outSide, outSide);
}

int _readPaletteIndex(Uint8List recon, int rowOff, int x, int bitDepth) {
  if (bitDepth == 8) return recon[rowOff + x];
  final perByte = 8 ~/ bitDepth;
  final byte = recon[rowOff + (x ~/ perByte)];
  final shift = 8 - bitDepth - (x % perByte) * bitDepth;
  final mask = (1 << bitDepth) - 1;
  return (byte >> shift) & mask;
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs();
  final pb = (p - b).abs();
  final pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  if (pb <= pc) return b;
  return c;
}

Uint8List _encodeRgbaPng(Uint8List rgba, int width, int height) {
  final rawScanlines = Uint8List(height * (width * 4 + 1));
  for (var y = 0; y < height; y++) {
    final dst = y * (width * 4 + 1);
    rawScanlines[dst] = 0; // Filter None
    rawScanlines.setRange(
      dst + 1,
      dst + 1 + width * 4,
      rgba,
      y * width * 4,
    );
  }
  final compressed = Uint8List.fromList(zlib.encode(rawScanlines));

  final ihdr = ByteData(13)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);

  final out = BytesBuilder(copy: false)
    ..add(const [137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', ihdr.buffer.asUint8List()))
    ..add(_pngChunk('IDAT', compressed))
    ..add(_pngChunk('IEND', Uint8List(0)));
  return out.takeBytes();
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = Uint8List.fromList(type.codeUnits);
  final lenBytes = ByteData(4)..setUint32(0, data.length, Endian.big);
  final crcInput = Uint8List(4 + data.length)
    ..setRange(0, 4, typeBytes)
    ..setRange(4, 4 + data.length, data);
  final crcBytes = ByteData(4)..setUint32(0, _crc32(crcInput), Endian.big);

  final out = BytesBuilder(copy: false)
    ..add(lenBytes.buffer.asUint8List())
    ..add(typeBytes)
    ..add(data)
    ..add(crcBytes.buffer.asUint8List());
  return out.takeBytes();
}

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
  }
  return c;
});

int _crc32(Uint8List bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
