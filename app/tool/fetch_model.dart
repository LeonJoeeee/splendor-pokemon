// Fetches the original self-play trained PokeZero-Uni v3 FP16 neural weights
// (`pokezero_uni_v3.fp16.bin`, 4.14 MB, PZ02 format) from GitHub Releases into
// gitignored `app/assets/models/`, verifies the `PZ02` magic header & SHA-256,
// atomically installs the binary, and prunes legacy v1/v2 weights on install.
//
// Usage (from app/):
//   dart run tool/fetch_model.dart [--url <url>] [--sha256 <hex|skip>] [--force] [--check]
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

const String kModelFileName = 'pokezero_uni_v3.fp16.bin';
const String kDefaultReleaseUrl =
    'https://github.com/LeonJoeeee/splendor-pokemon/releases/download/v2.8.0/$kModelFileName';
const String kExpectedSha256 =
    '96ea148fecd8ed5d209931f949fdb39bf186e1e2e42c8574b34259f2f8d3f5f0';
const Set<String> kLegacyModelFileNames = <String>{
  'pokezero_uni_v1.fp16.bin',
  'pokezero_uni_v2.fp16.bin',
};
const int kMaxModelBytes = 64 * 1024 * 1024; // 64 MiB safety ceiling

Future<void> main(List<String> args) async {
  var url = kDefaultReleaseUrl;
  var expectedSha256 = kExpectedSha256;
  var customUrl = false;
  var customSha = false;
  var force = false;
  var checkOnly = false;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--help' || arg == '-h') {
      _printUsage();
      return;
    } else if (arg == '--force') {
      force = true;
    } else if (arg == '--check') {
      checkOnly = true;
    } else if (arg == '--url' && i + 1 < args.length) {
      url = args[++i].trim();
      customUrl = true;
    } else if (arg == '--sha256' && i + 1 < args.length) {
      expectedSha256 = args[++i].trim().toLowerCase();
      customSha = true;
    } else {
      stderr.writeln('Unknown or incomplete argument: $arg');
      _printUsage();
      exitCode = 2;
      return;
    }
  }

  if (customUrl && !customSha) {
    stderr.writeln(
      'Note: custom --url specified; using default v3 SHA-256 unless '
      '--sha256 <64-hex|skip> is passed.',
    );
  }
  final verifySha = expectedSha256 != 'skip';
  if (verifySha && !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha256)) {
    stderr.writeln('Error: --sha256 must be a 64-char hex digest or "skip".');
    exitCode = 2;
    return;
  }

  final scriptDir = File.fromUri(Platform.script).parent;
  final appDir = scriptDir.parent;
  final modelsDir = Directory('${appDir.path}/assets/models');
  await modelsDir.create(recursive: true);
  final outFile = File('${modelsDir.path}/$kModelFileName');

  if (outFile.existsSync() && (!force || checkOnly)) {
    final existing = await outFile.readAsBytes();
    final magicOk = _hasPz02Magic(existing);
    final actualSha = sha256Hex(existing);
    final shaOk = !verifySha || actualSha == expectedSha256;
    if (magicOk && shaOk) {
      stdout.writeln(
        'model OK: ${outFile.path} '
        '(${(existing.length / (1024 * 1024)).toStringAsFixed(2)} MiB, '
        'sha256=${actualSha.substring(0, 12)}...)',
      );
      return;
    }
    if (checkOnly) {
      stderr.writeln(
        'model INVALID: magicOk=$magicOk, sha256=$actualSha '
        '(expected ${verifySha ? expectedSha256 : "any"})',
      );
      exitCode = 1;
      return;
    }
    stderr.writeln(
      'Existing ${outFile.path} failed validation (magicOk=$magicOk, '
      'sha256=${actualSha.substring(0, 12)}...); re-downloading...',
    );
  } else if (checkOnly) {
    stderr.writeln('model MISSING: ${outFile.path}');
    exitCode = 1;
    return;
  }

  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    stderr.writeln('Error: invalid HTTP(S) URL: $url');
    exitCode = 2;
    return;
  }

  stdout.writeln('Downloading $kModelFileName from $uri ...');
  final bytes = await _downloadBytes(uri);
  if (bytes == null) {
    exitCode = 1;
    return;
  }

  if (!_hasPz02Magic(bytes)) {
    stderr.writeln('Error: downloaded file is not a valid PZ02 binary.');
    exitCode = 1;
    return;
  }

  final actualSha = sha256Hex(bytes);
  if (verifySha && actualSha != expectedSha256) {
    stderr.writeln(
      'Error: SHA-256 mismatch!\n'
      '  expected: $expectedSha256\n'
      '  actual:   $actualSha',
    );
    exitCode = 1;
    return;
  }

  final tmpFile = File('${outFile.path}.tmp');
  await tmpFile.writeAsBytes(bytes, flush: true);
  await tmpFile.rename(outFile.path);
  await _pruneStaleModels(modelsDir, keepFileName: kModelFileName);

  stdout.writeln(
    'Installed $kModelFileName -> ${outFile.path} '
    '(${(bytes.length / (1024 * 1024)).toStringAsFixed(2)} MiB, '
    'sha256=${actualSha.substring(0, 12)}...)',
  );
}

void _printUsage() {
  stdout.writeln(
    'Usage: dart run tool/fetch_model.dart '
    '[--url <https-url>] [--sha256 <64-hex|skip>] [--force] [--check]',
  );
}

bool _hasPz02Magic(Uint8List bytes) {
  return bytes.length >= 64 &&
      bytes[0] == 0x50 && // 'P'
      bytes[1] == 0x5A && // 'Z'
      bytes[2] == 0x30 && // '0'
      bytes[3] == 0x32; // '2'
}

Future<Uint8List?> _downloadBytes(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 20));
    req.followRedirects = true;
    req.maxRedirects = 8;
    req.headers.set(HttpHeaders.userAgentHeader, 'splendor-pokemon-fetch-model/2.8.0');
    final res = await req.close().timeout(const Duration(seconds: 30));
    if (res.statusCode != HttpStatus.ok) {
      await res.drain<void>().timeout(const Duration(seconds: 5));
      stderr.writeln('Error: HTTP ${res.statusCode} downloading $uri');
      return null;
    }

    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in res.timeout(const Duration(seconds: 30))) {
      total += chunk.length;
      if (total > kMaxModelBytes) {
        stderr.writeln('Error: download exceeded safety limit ($kMaxModelBytes bytes).');
        return null;
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  } catch (e) {
    stderr.writeln('Error downloading model: $e');
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<void> _pruneStaleModels(
  Directory modelsDir, {
  required String keepFileName,
}) async {
  for (final name in kLegacyModelFileNames) {
    if (name == keepFileName) continue;
    final legacyFile = File('${modelsDir.path}/$name');
    if (legacyFile.existsSync()) {
      try {
        await legacyFile.delete();
        stdout.writeln('Pruned legacy model: $name');
      } catch (_) {}
    }
  }
}

/// Pure-Dart FIPS 180-4 SHA-256 implementation (zero external package or shell deps).
String sha256Hex(Uint8List data) {
  const k = <int>[
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  var h0 = 0x6a09e667;
  var h1 = 0xbb67ae85;
  var h2 = 0x3c6ef372;
  var h3 = 0xa54ff53a;
  var h4 = 0x510e527f;
  var h5 = 0x9b05688c;
  var h6 = 0x1f83d9ab;
  var h7 = 0x5be0cd19;

  final len = data.length;
  final bitLen = len * 8;
  final paddedLen = ((len + 9 + 63) ~/ 64) * 64;
  final buf = Uint8List(paddedLen);
  buf.setRange(0, len, data);
  buf[len] = 0x80;
  final bd = ByteData.sublistView(buf);
  bd.setUint32(paddedLen - 8, (bitLen ~/ 0x100000000) & 0xffffffff, Endian.big);
  bd.setUint32(paddedLen - 4, bitLen & 0xffffffff, Endian.big);

  final w = Uint32List(64);
  int rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xffffffff;

  for (var offset = 0; offset < paddedLen; offset += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getUint32(offset + i * 4, Endian.big);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }

    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var h = h7;

    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final temp1 = (h + s1 + ch + k[i] + w[i]) & 0xffffffff;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }

    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + h) & 0xffffffff;
  }

  final out = StringBuffer();
  for (final word in [h0, h1, h2, h3, h4, h5, h6, h7]) {
    out.write(word.toRadixString(16).padLeft(8, '0'));
  }
  return out.toString();
}
