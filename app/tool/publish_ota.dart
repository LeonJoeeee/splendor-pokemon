// Atomically stages a release APK + `latest.json` manifest into a local OTA
// directory (e.g. served over LAN / private VPN HTTP(S)) and prunes older APKs.
// Zero hardcoded IPs or secrets — safe to keep in public repo.
//
// Usage (from app/):
//   dart run tool/publish_ota.dart \
//     --apk build/app/outputs/flutter-apk/app-release.apk \
//     --out-dir /path/to/ota \
//     --version-name 2.6.2 \
//     --version-code 3602 \
//     --note "Feature A" --note "Fix B"
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  String? apkPath;
  String? outDirPath;
  String? versionName;
  int? versionCode;
  final notes = <String>[];

  for (var i = 0; i < args.length; i++) {
    final flag = args[i];
    if (flag == '--apk' && i + 1 < args.length) {
      apkPath = args[++i];
    } else if (flag == '--out-dir' && i + 1 < args.length) {
      outDirPath = args[++i];
    } else if (flag == '--version-name' && i + 1 < args.length) {
      versionName = args[++i];
    } else if (flag == '--version-code' && i + 1 < args.length) {
      versionCode = int.tryParse(args[++i]);
    } else if (flag == '--note' && i + 1 < args.length) {
      notes.add(args[++i]);
    }
  }

  if (apkPath == null ||
      outDirPath == null ||
      versionName == null ||
      versionCode == null ||
      versionCode <= 0) {
    stderr.writeln(
      'Usage: dart run tool/publish_ota.dart --apk <file> --out-dir <dir> '
      '--version-name <x.y.z> --version-code <int> [--note <line>]...',
    );
    exitCode = 2;
    return;
  }

  final srcApk = File(apkPath);
  if (!srcApk.existsSync()) {
    stderr.writeln('Error: APK not found at $apkPath');
    exitCode = 1;
    return;
  }

  final shaProc = await Process.run('sha256sum', [srcApk.path]);
  if (shaProc.exitCode != 0) {
    stderr.writeln('Error: sha256sum failed: ${shaProc.stderr}');
    exitCode = 1;
    return;
  }
  final sha256 =
      (shaProc.stdout as String).trim().split(RegExp(r'\s+')).first.toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
    stderr.writeln('Error: unexpected sha256sum output: ${shaProc.stdout}');
    exitCode = 1;
    return;
  }

  final outDir = Directory(outDirPath);
  await outDir.create(recursive: true);

  final apkFileName = 'splendor-pokemon-v$versionName-arm64-v8a.apk';
  final dstApk = File('${outDir.path}/$apkFileName');
  final tmpApk = File('${dstApk.path}.tmp');
  await srcApk.copy(tmpApk.path);
  await tmpApk.rename(dstApk.path);

  final sizeBytes = await dstApk.length();
  final manifest = {
    'versionCode': versionCode,
    'versionName': versionName,
    'apkFile': apkFileName,
    'sha256': sha256,
    'sizeBytes': sizeBytes,
    'publishedAt': DateTime.now().toUtc().toIso8601String(),
    'notes': notes,
  };

  final manifestFile = File('${outDir.path}/latest.json');
  final tmpManifest = File('${manifestFile.path}.tmp');
  await tmpManifest.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
    flush: true,
  );
  await tmpManifest.rename(manifestFile.path);

  // Prune only older APKs produced by this publisher after latest.json points
  // atomically to the new file, never deleting unrelated APKs or the source file.
  final srcCanonical = srcApk.resolveSymbolicLinksSync();
  for (final ent in outDir.listSync()) {
    if (ent is File) {
      final name = ent.uri.pathSegments.last;
      if (name != apkFileName &&
          name.startsWith('splendor-pokemon-v') &&
          name.endsWith('-arm64-v8a.apk') &&
          ent.resolveSymbolicLinksSync() != srcCanonical) {
        try {
          await ent.delete();
        } catch (_) {}
      }
    }
  }

  stdout.writeln(
    'Published OTA v$versionName ($versionCode): $apkFileName '
    '(${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB, sha256=$sha256)',
  );
}
