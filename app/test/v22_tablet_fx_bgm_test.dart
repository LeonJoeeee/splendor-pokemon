// Comprehensive v2.2.0 test suite:
// - Xiaomi Pad 9 Pro Max (1363x909 3:2 landscape, 909x1363 portrait) & 1280x800 tablet layouts
// - Inline 3-slot Reserved Hand panel with blind-reserved "暗订" badge
// - Full tabletop animation suite (Take-Ball high-arc + popups, Your Turn ribbon, Catch burst,
//   Reserve Master Ball, Classic Evolution flash, anchor snapshot across Discard phase switch)
// - Custom local BGM override (DeviceFileSource, missing-file fallback, clear/reset)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/audio/game_audio.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_events.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_overlay.dart';
import 'package:splendor_pokemon/ui/layout_metrics.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/screens/home_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';

class _MemFileStore extends AtomicFileStore {
  @override
  Future<void> writeJson(String fileName, Map<String, dynamic> data) async {}
  @override
  Future<Map<String, dynamic>?> readJson(String fileName) async => null;
  @override
  Future<void> delete(String fileName) async {}
}

class _SpyAudioBackend implements AudioBackend {
  String? lastBgmPath;
  bool lastBgmIsDeviceFile = false;
  int bgmPlayCount = 0;
  bool failDeviceFiles = false;

  @override
  Future<void> configureContext() async {}
  @override
  Future<bool> playBgmLoop(
    String path,
    double volume, {
    bool isDeviceFile = false,
  }) async {
    if (isDeviceFile && failDeviceFiles) return false;
    lastBgmPath = path;
    lastBgmIsDeviceFile = isDeviceFile;
    bgmPlayCount++;
    return true;
  }

  @override
  Future<void> setBgmVolume(double volume) async {}
  @override
  Future<void> pauseBgm() async {}
  @override
  Future<void> resumeBgm() async {}
  @override
  Future<void> stopBgm() async {}
  @override
  Future<void> playSfx(String assetPath, double volume) async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  group('v2.2.0 Tablet Layout Metrics & Xiaomi Pad 9 Pro Max Dual-Pane UI', () {
    test('layout_metrics classifies phone, split-screen, portrait tablet, and landscape tablet accurately', () {
      expect(isTabletViewport(const Size(412, 915)), isFalse);
      expect(isLandscapeTabletLayout(const Size(412, 915)), isFalse);
      expect(isLandscapeTabletLayout(const Size(420, 909)), isFalse); // split-screen

      // Xiaomi Pad 9 Pro Max 13.3" 3:2 landscape (3408x2272 @ 2.5x -> 1363x909)
      expect(isTabletViewport(const Size(1363, 909)), isTrue);
      expect(isLandscapeTabletLayout(const Size(1363, 909)), isTrue);
      expect(isPortraitTabletLayout(const Size(1363, 909)), isFalse);

      // Xiaomi Pad 9 Pro Max portrait
      expect(isPortraitTabletLayout(const Size(909, 1363)), isTrue);
      expect(isLandscapeTabletLayout(const Size(909, 1363)), isFalse);

      // Standard 16:10 Android tablet landscape
      expect(isLandscapeTabletLayout(const Size(1280, 800)), isTrue);
    });

    testWidgets('GameScreen renders dual-pane landscape with inline Reserved & 暗订 badge at 1363x909 & 1280x800, and portrait at 909x1363', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 42,
      );
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');
      final charm = allCards.firstWhere((c) => c.speciesId == 'CHARMANDER');
      final charmeleon = allCards.firstWhere((c) => c.speciesId == 'CHARMELEON');
      final dragonite = allCards.firstWhere((c) => c.speciesId == 'DRAGONITE');

      final players = List<PlayerState>.from(game.players);
      players[0] = players[0].copyWith(
        purchased: [bulba, charm],
        reserved: [charmeleon, dragonite],
        blindReservedIds: {dragonite.id},
        bonuses: const ColorVector(pink: 3, yellow: 2),
        tokens: const TokenPool(red: 2, blue: 2, yellow: 1, master: 1),
        points: 8,
      );
      game = game.copyWith(players: players, turnNumber: 12);

      final ctrl = SoloGameController(
        initialGame: game,
        difficulty: AiDifficulty.casual,
        saveRepo: SoloSaveRepository(_MemFileStore()),
        aiPaceDelay: const Duration(milliseconds: 20),
      );
      addTearDown(ctrl.dispose);

      // Landscape 3:2 (Xiaomi Pad 9 Pro Max), 16:10, and compact HyperOS floating windows (960x540 & 840x540)
      for (final vp in const [
        Size(1363, 909),
        Size(1280, 800),
        Size(960, 540),
        Size(840, 540),
      ]) {
        tester.view.physicalSize = vp;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final prevOnError = FlutterError.onError;
        final captured = <String>[];
        FlutterError.onError = (details) {
          captured.add(details.toString());
        };
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: GameScreen(controller: ctrl, onExit: () {}),
            ),
          );
          await tester.pump();
        } finally {
          FlutterError.onError = prevOnError;
        }
        expect(
          captured,
          isEmpty,
          reason: 'Overflow/crash at $vp:\n${captured.join("\n")}',
        );
        expect(tester.takeException(), isNull, reason: 'Uncaught error at $vp');
        expect(find.byKey(const Key('landscape_tablet_layout')), findsOneWidget);
        expect(find.byKey(const Key('inline_reserved_panel')), findsOneWidget);
        expect(find.byKey(Key('inline_res_${charmeleon.id}')), findsOneWidget);
        expect(find.byKey(Key('inline_res_${dragonite.id}')), findsOneWidget);
        expect(find.text('暗订'), findsOneWidget);
        // Redundant bottom Reserved button is hidden when inline Reserved is displayed!
        expect(find.byKey(const Key('open_reserved_btn')), findsNothing);
      }

      // Portrait tablet (909x1363) falls back cleanly to centered portrait layout.
      tester.view.physicalSize = const Size(909, 1363);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: ctrl, onExit: () {}),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('landscape_tablet_layout')), findsNothing);
      expect(find.byKey(const Key('open_reserved_btn')), findsOneWidget);
    });

    testWidgets('HomeScreen renders 2-column landscape layout at 1363x909 without overflow', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1363, 909);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: HomeScreen(
            saveRepo: SoloSaveRepository(_MemFileStore()),
            settingsStore: AppSettingsStore(),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('璀璨宝石：宝可梦'), findsOneWidget);
      expect(find.byKey(const Key('new_solo_btn')), findsOneWidget);
    });
  });

  group('v2.2.0 Complete Tabletop Animations (Take Balls, Your Turn Ribbon, Catch & Evo)', () {
    testWidgets('Viewer TakeTokens spawns high-arc ball + colored gain popup; TurnSwitch spawns Your Turn ribbon', (tester) async {
      await TableFxPrefs.setEnabled(true);
      final fxCtrl = TableFxController();
      final anchors = TableAnchorRegistry();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Stack(
              children: [
                const SizedBox.expand(),
                TableFxOverlay(controller: fxCtrl, anchors: anchors),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      // 1. Viewer takes 2 Red Pokéballs -> high-arc twin balls + "+2 红" popup!
      fxCtrl.emit(
        [
          const TakeTokensFx(
            actorIndex: 0,
            actorName: '小智',
            tokens: [PayableToken.red, PayableToken.red],
          ),
        ],
        viewerIndex: 0,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 220));
      expect(fxCtrl.activeCountForTest, greaterThanOrEqualTo(3));
      expect(find.text('+2 红'), findsOneWidget);

      // 2. Turn switches back to viewer -> spawns non-blocking Your Turn ribbon!
      fxCtrl.emit(
        [
          const TurnSwitchFx(nextPlayerIndex: 0, nextPlayerName: '小智'),
        ],
        viewerIndex: 0,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 180));
      expect(find.byKey(const Key('your_turn_ribbon')), findsOneWidget);
      expect(find.text('▶ 轮到你的回合!'), findsOneWidget);

      // 3. Reserve with Master Ball + Evolve + Buy all finish cleanly with 0 leaked controllers!
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');
      final ivysaur = allCards.firstWhere((c) => c.speciesId == 'IVYSAUR');
      fxCtrl.emit(
        [
          ReserveCardFx(
            actorIndex: 0,
            actorName: '小智',
            card: bulba,
            boardSlot: const BoardSlotRef(PileKey.tier1, 0),
            blindDeckStage: null,
            refillCard: null,
            gotMasterBall: true,
          ),
          EvolveCardFx(
            actorIndex: 0,
            actorName: '小智',
            fromCard: bulba,
            toCard: ivysaur,
            boardSlot: const BoardSlotRef(PileKey.tier2, 0),
            refillCard: null,
            vpGain: ivysaur.points - bulba.points,
          ),
        ],
        viewerIndex: 0,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('+1 大师球'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(fxCtrl.activeCountForTest, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GameScreen TakeTokens -> DiscardStrip swap snapshots bank anchors cleanly at 1363x909', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await TableFxPrefs.setEnabled(true);
      tester.view.physicalSize = const Size(1363, 909);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 7,
      );
      final players = List<PlayerState>.from(game.players);
      // Give viewer 8 tokens so taking 3 immediately swaps `_SupplyBallTray` -> `_DiscardStrip`!
      players[0] = players[0].copyWith(
        tokens: const TokenPool(red: 2, blue: 2, black: 2, pink: 2),
      );
      game = game.copyWith(players: players);

      final ctrl = SoloGameController(
        initialGame: game,
        difficulty: AiDifficulty.casual,
        saveRepo: SoloSaveRepository(_MemFileStore()),
        aiPaceDelay: const Duration(milliseconds: 20),
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: ctrl, onExit: () {}),
        ),
      );
      await tester.pump();

      ctrl.toggleSupplyBall(BallColor.red);
      ctrl.toggleSupplyBall(BallColor.blue);
      ctrl.toggleSupplyBall(BallColor.yellow);
      await ctrl.confirmDraftTake();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 220));
      expect(ctrl.game.awaitingDiscard, isTrue);
      expect(find.text('+1 红'), findsOneWidget);
      expect(find.byKey(const Key('confirm_discard_btn')), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('v2.2.0 Custom Local BGM Override', () {
    test('uses DeviceFileSource when custom audio file exists and falls back cleanly on missing/corrupt/clear', () async {
      SharedPreferences.setMockInitialValues({});
      final spy = _SpyAudioBackend();
      final audio = GameAudioManager.instance;
      await audio.resetForTest(spy);

      // Default bundled asset
      await audio.setBgmTrack(BgmTrack.table);
      expect(spy.lastBgmPath, BgmTrack.table.assetPath);
      expect(spy.lastBgmIsDeviceFile, isFalse);

      // Create a real temp file to simulate an imported classic MP3/OGG
      final tmpDir = Directory.systemTemp.createTempSync('spkm_bgm_test_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final customFile = File('${tmpDir.path}/classic_route1.ogg')
        ..writeAsBytesSync(const [0x4F, 0x67, 0x67, 0x53]);

      await audio.setCustomBgmFile(
        BgmTrack.table,
        path: customFile.path,
        displayName: 'classic_route1.ogg',
      );
      expect(audio.customBgmNames.value[BgmTrack.table], 'classic_route1.ogg');
      expect(spy.lastBgmPath, customFile.path);
      expect(spy.lastBgmIsDeviceFile, isTrue);

      // Corrupt/unreadable device file fails backend preparation -> falls back to bundled asset!
      final badFile = File('${tmpDir.path}/corrupt.mp3')
        ..writeAsBytesSync(const [0x00, 0x01, 0x02]);
      spy.failDeviceFiles = true;
      await audio.setCustomBgmFile(
        BgmTrack.table,
        path: badFile.path,
        displayName: 'corrupt.mp3',
      );
      expect(spy.lastBgmPath, BgmTrack.table.assetPath);
      expect(spy.lastBgmIsDeviceFile, isFalse);
      spy.failDeviceFiles = false;

      // Clearing restores built-in 8-bit asset immediately
      await audio.clearCustomBgm(BgmTrack.table);
      expect(audio.customBgmNames.value.containsKey(BgmTrack.table), isFalse);
      expect(spy.lastBgmPath, BgmTrack.table.assetPath);
      expect(spy.lastBgmIsDeviceFile, isFalse);

      // Missing/deleted file path falls back gracefully to bundled asset
      await audio.setCustomBgmFile(
        BgmTrack.table,
        path: '${tmpDir.path}/does_not_exist.mp3',
        displayName: 'deleted.mp3',
      );
      expect(spy.lastBgmPath, BgmTrack.table.assetPath);
      expect(spy.lastBgmIsDeviceFile, isFalse);
    });
  });
}
