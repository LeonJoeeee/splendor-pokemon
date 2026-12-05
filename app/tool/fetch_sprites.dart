// Fetch the 55 unique Pokémon official-artwork sprites referenced by ../src/data/cards.ts
// into app/assets/sprites/<dexId>.png for offline APK bundling.
// Artwork belongs to original rights holders; assets/sprites/*.png is gitignored.
// Usage (from app/): dart run tool/fetch_sprites.dart

import 'dart:async';
import 'dart:io';

Future<void> main(List<String> args) async {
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

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  var ok = 0;
  var skipped = 0;
  final failed = <int>[];

  const concurrency = 6;
  var cursor = 0;

  Future<void> worker() async {
    while (true) {
      if (cursor >= dexIds.length) return;
      final id = dexIds[cursor++];
      final outFile = File('${outDir.path}/$id.png');
      if (outFile.existsSync() && outFile.lengthSync() > 1024) {
        skipped++;
        ok++;
        continue;
      }

      final urls = [
        Uri.parse(
          'https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/other/official-artwork/$id.png',
        ),
        Uri.parse(
          'https://cdn.jsdelivr.net/gh/PokeAPI/sprites@master/sprites/pokemon/other/official-artwork/$id.png',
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
            if (chunks.length > 1024) {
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
        final tmp = File('${outFile.path}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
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

  stdout.writeln(
    'sprites: $ok/${dexIds.length} ready (cached=$skipped, failed=${failed.length}) -> ${outDir.path}',
  );
  if (failed.isNotEmpty) {
    exitCode = 1;
  }
}
