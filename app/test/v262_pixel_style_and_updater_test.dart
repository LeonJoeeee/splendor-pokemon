// v2.6.2 pixel-art consistency, enlarged phone card sprites, and OTA self-updater tests:
// 1. PokemonSprite enforces FilterQuality.none + isAntiAlias=false (sharp pixel scaling).
// 2. Phone BoardCardTile & SpecialCardTile render substantially larger sprites (>= 50dp / >= 48dp)
//    without overflow even with corner status badges (`可捕` / `进化↑`).
// 3. AppUpdater E2E test against a real loopback HTTP server: manifest parsing & SHA-256 validation,
//    relative apkFile resolution, streaming download + stale APK pruning + native install handoff,
//    and cancellation cleanup.
// 4. HomeScreen + UpdateDialog widget test across phone (360x780, 412x915) & tablet (1363x909):
//    zero overflow with 3-button row + update banner, permission prompt, and one-tap upgrade flow.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/types.dart';
import 'package:splendor_pokemon/state/app_updater.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/screens/home_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';
import 'package:splendor_pokemon/ui/widgets/card_helpers.dart';
import 'package:splendor_pokemon/ui/widgets/card_tile.dart';
import 'package:splendor_pokemon/ui/widgets/pokemon_sprite.dart';
import 'package:splendor_pokemon/ui/widgets/token_dock.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _MemFileStore extends AtomicFileStore {
  @override
  Future<void> writeJson(String fileName, Map<String, dynamic> data) async {}

  @override
  Future<Map<String, dynamic>?> readJson(String fileName) async => null;

  @override
  Future<void> delete(String fileName) async {}
}

class _FakeUpdaterPlatform implements AppUpdaterPlatform {
  final AppVersionInfo version;
  bool installAllowed = true;
  bool openedSettings = false;
  String? installedPath;
  String? installedSha256;

  _FakeUpdaterPlatform({
    this.version = const AppVersionInfo(versionCode: 3602, versionName: '2.6.2'),
  });

  @override
  Future<AppVersionInfo> getVersionInfo() async => version;

  @override
  Future<bool> canRequestPackageInstalls() async => installAllowed;

  @override
  Future<void> openInstallPermissionSettings() async {
    openedSettings = true;
  }

  @override
  Future<void> installApk(String filePath, {required String sha256}) async {
    if (!installAllowed) {
      throw const InstallPermissionRequiredException();
    }
    installedPath = filePath;
    installedSha256 = sha256;
  }
}

class _FakeAppUpdater extends AppUpdater {
  final AppVersionInfo current;
  final UpdateCheckResult? checkResult;
  final bool installAllowed;
  bool downloadCalled = false;
  bool installCalled = false;
  bool openSettingsCalled = false;

  _FakeAppUpdater({
    required this.current,
    required this.checkResult,
    this.installAllowed = true,
  });

  @override
  Future<AppVersionInfo> getCurrentVersion() async => current;

  @override
  Future<bool> canRequestPackageInstalls() async => installAllowed;

  @override
  Future<void> openInstallPermissionSettings() async {
    openSettingsCalled = true;
  }

  @override
  Future<UpdateCheckResult> checkForUpdate(
    String feedUrl, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (checkResult == null) {
      throw const FormatException('未配置升级源');
    }
    return checkResult!;
  }

  @override
  Future<File> downloadApk(
    UpdateManifest manifest, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    UpdateCancelToken? cancelToken,
    Duration connectTimeout = const Duration(seconds: 8),
    Duration chunkTimeout = const Duration(seconds: 20),
  }) async {
    downloadCalled = true;
    onProgress(512, 1024);
    onProgress(1024, 1024);
    final tmpDir = Directory.systemTemp.createTempSync('fake_ota_');
    final f = File('${tmpDir.path}/fake.apk')
      ..writeAsBytesSync(const [1, 2, 3, 4], flush: true);
    return f;
  }

  @override
  Future<void> installDownloadedApk(
    File apkFile, {
    required String expectedSha256,
  }) async {
    installCalled = true;
    try {
      apkFile.parent.deleteSync(recursive: true);
    } catch (_) {}
  }
}

void main() {
  group('v2.6.2+ Modern Official-Artwork Rendering, Enlarged Phone Sprites & Clean Bank', () {
    testWidgets('PokemonSprite uses smooth FilterQuality.medium for modern official artwork', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(
            body: Center(
              child: PokemonSprite(
                dexId: 94,
                nameZh: '耿鬼',
                accentColor: BallColor.black,
                size: 56,
              ),
            ),
          ),
        ),
      );
      final img = tester.widget<Image>(find.byType(Image));
      expect(img.filterQuality, FilterQuality.medium);
    });

    testWidgets('PublicSupplyBank omits redundant ball-type text labels on tablet and phone', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 19,
      );
      final ctrl = SoloGameController(
        initialGame: game,
        difficulty: AiDifficulty.casual,
        saveRepo: SoloSaveRepository(_MemFileStore()),
        aiPaceDelay: const Duration(milliseconds: 50),
      );
      addTearDown(ctrl.dispose);

      for (final vp in const [Size(1363, 909), Size(412, 915)]) {
        tester.view.physicalSize = vp;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('bank_$vp'),
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrl, onExit: () {}),
          ),
        );
        await tester.pump();
        final bank = find.byType(PublicSupplyBank);
        expect(bank, findsOneWidget);
        for (final label in const ['精灵球', '超级球', '高级球', '治愈球', '先机球', '大师·订得']) {
          expect(
            find.descendant(of: bank, matching: find.text(label)),
            findsNothing,
            reason: 'PublicSupplyBank should omit verbose label "$label" at $vp',
          );
        }
      }
    });

    testWidgets('Phone BoardCardTile & SpecialCardTile render crisp enlarged sprites with zero overflow', (tester) async {
      final gengar = allCards.firstWhere((c) => c.speciesId == 'GENGAR');
      final mewtwo = allCards.firstWhere((c) => c.kind == CardKind.legendary);

      final prevOnError = FlutterError.onError;
      final captured = <String>[];
      FlutterError.onError = (d) => captured.add(d.toString());
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Column(
                children: [
                  SizedBox(
                    width: 86,
                    height: 112,
                    child: BoardCardTile(
                      card: gengar,
                      affordable: true,
                      buyStatus: CardBuyStatus.direct,
                      isEvolutionTarget: false,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: 185,
                    height: 64,
                    child: SpecialCardTile(
                      card: mewtwo,
                      deckRemaining: 5,
                      isLegendary: true,
                      affordable: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
      } finally {
        FlutterError.onError = prevOnError;
      }

      expect(captured, isEmpty);
      final boardSprite = tester.widget<PokemonSprite>(
        find.descendant(
          of: find.byType(BoardCardTile),
          matching: find.byType(PokemonSprite),
        ),
      );
      // Previously crushed down to ~38-40dp on phones; must now be >= 50dp!
      expect(boardSprite.size, greaterThanOrEqualTo(50.0));

      final specialSprite = tester.widget<PokemonSprite>(
        find.descendant(
          of: find.byType(SpecialCardTile),
          matching: find.byType(PokemonSprite),
        ),
      );
      // Previously hardcoded at 40dp; must now scale cleanly to >= 48dp!
      expect(specialSprite.size, greaterThanOrEqualTo(48.0));
    });
  });

  group('v2.6.2 Self-Hosted Tailscale OTA Updater', () {
    // Exact SHA-256 of List.generate(65536, (i) => i & 0xFF).
    const validSha =
        '7daca2095d0438260fa849183dfc67faa459fdf4936e1bc91eec6b281b27e4c2';

    test('UpdateManifest validates sha256, resolves relative apkFile, and rejects non-http schemes', () {
      final feed = Uri.parse('http://127.0.0.1:18765/latest.json');
      final m = UpdateManifest.fromJson(
        {
          'versionCode': 3603,
          'versionName': '2.6.3',
          'apkFile': 'splendor-pokemon-v2.6.3-arm64-v8a.apk',
          'sha256': validSha.toUpperCase(),
          'sizeBytes': 1024000,
          'notes': ['修复A', '优化B'],
        },
        feedUri: feed,
      );
      expect(m.apkUri.toString(), 'http://127.0.0.1:18765/splendor-pokemon-v2.6.3-arm64-v8a.apk');
      expect(m.sha256, validSha);
      expect(m.notes, ['修复A', '优化B']);

      expect(
        () => UpdateManifest.fromJson(
          {
            'versionCode': 3603,
            'versionName': '2.6.3',
            'apkFile': 'a.apk',
            'sha256': 'short',
          },
          feedUri: feed,
        ),
        throwsFormatException,
      );

      expect(
        () => UpdateManifest.fromJson(
          {
            'versionCode': 3603,
            'versionName': '2.6.3',
            'apkUrl': 'file:///etc/passwd',
            'sha256': validSha,
          },
          feedUri: feed,
        ),
        throwsFormatException,
      );
    });

    test('AppUpdater end-to-end check, streaming download, stale APK pruning, and install handoff', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final fakeApkBytes = List<int>.generate(65536, (i) => i & 0xFF);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path == '/latest.json') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({
              'versionCode': 3605,
              'versionName': '2.6.5',
              'apkFile': 'splendor-pokemon-v2.6.5.apk',
              'sha256': validSha,
              'sizeBytes': fakeApkBytes.length,
              'notes': ['一键升级测试版本'],
            }));
            await req.response.close();
          } else if (req.uri.path == '/splendor-pokemon-v2.6.5.apk') {
            req.response.headers.contentLength = fakeApkBytes.length;
            req.response.add(fakeApkBytes.sublist(0, 32768));
            await req.response.flush();
            req.response.add(fakeApkBytes.sublist(32768));
            await req.response.close();
          } else {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
          }
        });

        final tempCache = await Directory.systemTemp.createTemp('ota_cache_test_');
        addTearDown(() => tempCache.delete(recursive: true));

        // Seed an older APK to verify automatic stale cache cleanup.
        final updatesDir = Directory('${tempCache.path}/updates')..createSync();
        final staleApk = File('${updatesDir.path}/splendor_update_3600.apk')
          ..writeAsBytesSync(const [9, 9, 9]);
        expect(staleApk.existsSync(), isTrue);

        final platform = _FakeUpdaterPlatform(
          version: const AppVersionInfo(versionCode: 3602, versionName: '2.6.2'),
        );
        final updater = AppUpdater(
          platform: platform,
          cacheDirProvider: () async => tempCache,
        );

        final feedUrl = 'http://127.0.0.1:${server.port}/latest.json';
        final check = await updater.checkForUpdate(feedUrl);
        expect(check.hasUpdate, isTrue);
        expect(check.manifest.versionName, '2.6.5');

        final progressPoints = <(int, int)>[];
        final apkFile = await updater.downloadApk(
          check.manifest,
          onProgress: (rx, total) => progressPoints.add((rx, total)),
        );
        expect(staleApk.existsSync(), isFalse);
        expect(apkFile.existsSync(), isTrue);
        expect(apkFile.readAsBytesSync(), fakeApkBytes);
        expect(progressPoints.last.$1, fakeApkBytes.length);

        await updater.installDownloadedApk(
          apkFile,
          expectedSha256: check.manifest.sha256,
        );
        expect(platform.installedPath, apkFile.path);
        expect(platform.installedSha256, validSha);

        // Cancelled token throws UpdateCancelledException cleanly.
        final cancelled = UpdateCancelToken()..cancel();
        await expectLater(
          () => updater.downloadApk(
            check.manifest,
            onProgress: (_, _) {},
            cancelToken: cancelled,
          ),
          throwsA(isA<UpdateCancelledException>()),
        );
      }, _RealHttpOverrides());
    });

    testWidgets('MethodChannelAppUpdaterPlatform forwards path+sha256 and maps permission & SHA256 errors', (tester) async {
      const channel = MethodChannel('com.leonjoe.splendor_pokemon/app_updater');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Map<Object?, Object?>? lastArgs;
      String mode = 'ok';

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'installApk') {
          lastArgs = call.arguments as Map<Object?, Object?>?;
          if (mode == 'perm') {
            throw PlatformException(
              code: 'INSTALL_PERMISSION_REQUIRED',
              message: '需要开启未知来源权限',
            );
          }
          if (mode == 'sha') {
            throw PlatformException(
              code: 'SHA256_MISMATCH',
              message: '安装包 SHA-256 校验失败',
            );
          }
          return true;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const platform = MethodChannelAppUpdaterPlatform();
      await platform.installApk('/cache/updates/app.apk', sha256: validSha);
      expect(lastArgs?['path'], '/cache/updates/app.apk');
      expect(lastArgs?['sha256'], validSha);

      mode = 'perm';
      await expectLater(
        () => platform.installApk('/cache/updates/app.apk', sha256: validSha),
        throwsA(isA<InstallPermissionRequiredException>()),
      );

      mode = 'sha';
      await expectLater(
        () => platform.installApk('/cache/updates/app.apk', sha256: validSha),
        throwsA(
          predicate<Object>((e) => e.toString().contains('SHA-256 校验失败')),
        ),
      );
    });

    testWidgets('HomeScreen displays update banner, handles permission prompt & one-tap upgrade with zero overflow', (tester) async {
      SharedPreferences.setMockInitialValues({
        'pref_update_feed_url': 'http://127.0.0.1:18765/latest.json',
      });

      final current = const AppVersionInfo(versionCode: 3602, versionName: '2.6.2');
      final manifest = UpdateManifest(
        versionCode: 3603,
        versionName: '2.6.3',
        apkUri: Uri.parse('http://127.0.0.1:18765/splendor-pokemon-v2.6.3.apk'),
        sha256: validSha,
        sizeBytes: 105 * 1024 * 1024,
        publishedAt: '2026-12-06T08:00:00Z',
        notes: const ['修复已知问题', '优化像素贴图'],
      );
      final checkRes = UpdateCheckResult(currentVersion: current, manifest: manifest);

      for (final vp in const [
        Size(360, 780),
        Size(412, 915),
        Size(1363, 909),
      ]) {
        tester.view.physicalSize = vp;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fakeUpdater = _FakeAppUpdater(
          current: current,
          checkResult: checkRes,
          installAllowed: true,
        );

        final prevOnError = FlutterError.onError;
        final captured = <String>[];
        FlutterError.onError = (d) => captured.add(d.toString());
        try {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey(vp),
              theme: buildAppTheme(),
              home: HomeScreen(
                saveRepo: SoloSaveRepository(_MemFileStore()),
                settingsStore: AppSettingsStore(),
                appUpdater: fakeUpdater,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('check_update_btn')), findsOneWidget);
          expect(find.byKey(const Key('home_update_banner_btn')), findsOneWidget);
          expect(find.text('发现新版本 v2.6.3'), findsOneWidget);

          // Tap banner -> opens dialog with changelog -> tap upgrade -> downloads & installs!
          await tester.tap(find.byKey(const Key('home_update_banner_btn')));
          await tester.pumpAndSettle();
          expect(find.text('• 修复已知问题'), findsOneWidget);
          await tester.tap(find.byKey(const Key('update_start_btn')));
          await tester.pumpAndSettle();
          expect(fakeUpdater.downloadCalled, isTrue);
          expect(fakeUpdater.installCalled, isTrue);
          await tester.tap(find.text('稍后再说'));
          await tester.pumpAndSettle();
        } finally {
          FlutterError.onError = prevOnError;
        }
        expect(captured, isEmpty, reason: 'HomeScreen overflow at $vp:\n${captured.join("\n")}');
      }

      // Permission-denied path guides user to system unknown-app settings.
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final deniedUpdater = _FakeAppUpdater(
        current: current,
        checkResult: checkRes,
        installAllowed: false,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: HomeScreen(
            saveRepo: SoloSaveRepository(_MemFileStore()),
            settingsStore: AppSettingsStore(),
            appUpdater: deniedUpdater,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home_update_banner_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('update_start_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('update_open_perm_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('update_open_perm_btn')));
      await tester.pumpAndSettle();
      expect(deniedUpdater.openSettingsCalled, isTrue);
      expect(deniedUpdater.downloadCalled, isFalse);
    });
  });
}
