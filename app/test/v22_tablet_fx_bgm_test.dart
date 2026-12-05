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

  String? lastSfxPath;
  bool lastSfxIsDeviceFile = false;
  bool lastSfxIsFanfare = false;
  double bgmVolume = 0.0;
  int stopFanfareCount = 0;
  VoidCallback? onFanfareComplete;

  @override
  Future<void> configureContext() async {}
  @override
  void setOnFanfareComplete(VoidCallback? callback) {
    onFanfareComplete = callback;
  }
  @override
  Future<bool> playBgmLoop(
    String path,
    double volume, {
    bool isDeviceFile = false,
  }) async {
    if (isDeviceFile && failDeviceFiles) return false;
    lastBgmPath = path;
    lastBgmIsDeviceFile = isDeviceFile;
    bgmVolume = volume;
    bgmPlayCount++;
    return true;
  }

  @override
  Future<void> setBgmVolume(double volume) async {
    bgmVolume = volume;
  }

  @override
  Future<void> pauseBgm() async {}
  @override
  Future<void> resumeBgm() async {}
  @override
  Future<void> stopBgm() async {}
  @override
  Future<bool> playSfx(
    String path,
    double volume, {
    bool isDeviceFile = false,
    bool isFanfare = false,
  }) async {
    if (isDeviceFile && failDeviceFiles) return false;
    lastSfxPath = path;
    lastSfxIsDeviceFile = isDeviceFile;
    lastSfxIsFanfare = isFanfare;
    return true;
  }
  @override
  Future<void> stopFanfare() async {
    stopFanfareCount++;
  }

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

      // Portrait aspect never triggers dual-pane landscape layout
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

      // 3. Reserve with Master Ball + Evolve Theater + Catch Snap all finish cleanly with 0 leaked controllers!
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');
      final ivysaur = allCards.firstWhere((c) => c.speciesId == 'IVYSAUR');
      fxCtrl.emit(
        [
          BuyCardFx(
            actorIndex: 0,
            actorName: '小智',
            card: bulba,
            boardSlot: const BoardSlotRef(PileKey.tier1, 0),
            refillCard: null,
            paidTokens: const [PayableToken.red],
            pointsGained: bulba.points,
          ),
          ReserveCardFx(
            actorIndex: 0,
            actorName: '小智',
            card: bulba,
            boardSlot: const BoardSlotRef(PileKey.tier1, 1),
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
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('+1 大师球'), findsOneWidget);
      expect(find.byKey(const Key('classic_catch_snap')), findsOneWidget);
      expect(find.byKey(const Key('classic_evo_theater')), findsOneWidget);
      expect(find.textContaining('什么！？妙蛙种子'), findsOneWidget);

      // Advance past evolution burst climax -> shows evolved congrats dialogue!
      await tester.pump(const Duration(milliseconds: 1450));
      expect(find.textContaining('恭喜！妙蛙种子 进化成了 妙蛙草'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(fxCtrl.activeCountForTest, 0);

      // 4. Disabling TableFxPrefs.fancyEffectsEnabled suppresses classic Catch Snap &
      //    GBA Evolution Theater while keeping basic tabletop flights & popups active,
      //    and persists across SharedPreferences reload!
      SharedPreferences.setMockInitialValues({});
      await TableFxPrefs.setFancyEnabled(false);
      addTearDown(() async {
        TableFxPrefs.resetForTest();
        await TableFxPrefs.setFancyEnabled(true);
      });
      // Verify real persistence round-trip via load()
      TableFxPrefs.fancyEffectsEnabled.value = true;
      TableFxPrefs.resetForTest();
      await TableFxPrefs.load();
      expect(TableFxPrefs.fancyEffectsEnabled.value, isFalse);

      fxCtrl.emit(
        [
          BuyCardFx(
            actorIndex: 0,
            actorName: '小智',
            card: bulba,
            boardSlot: const BoardSlotRef(PileKey.tier1, 0),
            refillCard: null,
            paidTokens: const [PayableToken.red],
            pointsGained: bulba.points,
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
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byKey(const Key('classic_catch_snap')), findsNothing);
      expect(find.byKey(const Key('classic_evo_theater')), findsNothing);
      // Basic flying card + paid Pokéball + popup still render!
      expect(find.text(bulba.nameZh), findsWidgets);
      expect(find.textContaining('进化!'), findsOneWidget);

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

    test('v2.5.0 switches 3-stage BGM (0-6 / 7-11 / 12+ VP), ducks BGM on Catch/Evolve fanfares, and supports custom SFX fallback', () async {
      SharedPreferences.setMockInitialValues({});
      final spy = _SpyAudioBackend();
      final audio = GameAudioManager.instance;
      await audio.resetForTest(spy);

      await audio.setBgmTrack(BgmTrack.tableEarly);
      expect(spy.lastBgmPath, BgmTrack.tableEarly.assetPath);
      expect(spy.bgmVolume, closeTo(GameAudioManager.normalBgmVolume, 1e-6));

      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 99,
      );
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');

      // Stage 1: 0–6 VP stays on tableEarly.
      final p6 = List<PlayerState>.from(game.players);
      p6[1] = p6[1].copyWith(points: 6);
      final game6 = game.copyWith(players: p6);
      expect(GameAudioManager.battleTrackForState(game6), BgmTrack.tableEarly);
      expect(GameAudioManager.isClimaxPhase(game6), isFalse);
      await audio.playEvents(
        [
          BuyCardFx(
            actorIndex: 1,
            actorName: '电脑1',
            card: bulba,
            boardSlot: null,
            refillCard: null,
            paidTokens: const [],
            pointsGained: bulba.points,
          ),
        ],
        viewerIndex: 0,
        nextGame: game6,
      );
      expect(audio.currentTrack, BgmTrack.tableEarly);

      // Fanfare SFX ducks BGM volume cleanly!
      expect(audio.fanfareDuckActive, isTrue);
      expect(
        spy.bgmVolume,
        closeTo(
          GameAudioManager.normalBgmVolume * GameAudioManager.fanfareDuckFactor,
          1e-6,
        ),
      );

      // Stage 2: 7–11 VP shifts cleanly into tableMid!
      final p7 = List<PlayerState>.from(game.players);
      p7[1] = p7[1].copyWith(points: 7);
      final game7 = game.copyWith(players: p7);
      expect(GameAudioManager.battleTrackForState(game7), BgmTrack.tableMid);
      expect(GameAudioManager.isClimaxPhase(game7), isFalse);
      await audio.playEvents(
        [
          BuyCardFx(
            actorIndex: 1,
            actorName: '电脑1',
            card: bulba,
            boardSlot: null,
            refillCard: null,
            paidTokens: const [],
            pointsGained: bulba.points,
          ),
        ],
        viewerIndex: 0,
        nextGame: game7,
      );
      expect(audio.currentTrack, BgmTrack.tableMid);
      expect(spy.lastBgmPath, BgmTrack.tableMid.assetPath);

      final p11 = List<PlayerState>.from(game.players);
      p11[1] = p11[1].copyWith(points: 11);
      final game11 = game.copyWith(players: p11);
      expect(GameAudioManager.battleTrackForState(game11), BgmTrack.tableMid);
      expect(GameAudioManager.isClimaxPhase(game11), isFalse);

      // Stage 3: 12+ VP triggers Champion Battle climax switch!
      final p12 = List<PlayerState>.from(game.players);
      p12[1] = p12[1].copyWith(points: 12);
      final game12 = game.copyWith(players: p12);
      expect(GameAudioManager.battleTrackForState(game12), BgmTrack.finalRound);
      expect(GameAudioManager.isClimaxPhase(game12), isTrue);
      await audio.playEvents(
        [
          BuyCardFx(
            actorIndex: 1,
            actorName: '电脑1',
            card: bulba,
            boardSlot: null,
            refillCard: null,
            paidTokens: const [],
            pointsGained: bulba.points,
          ),
        ],
        viewerIndex: 0,
        nextGame: game12,
      );
      expect(audio.currentTrack, BgmTrack.finalRound);
      expect(spy.lastBgmPath, BgmTrack.finalRound.assetPath);

      // Custom local SFX (e.g. classic Evolution BGM / Catch SFX) + corrupt-file fallback
      final tmpDir = Directory.systemTemp.createTempSync('spkm_sfx_test_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final evoMp3 = File('${tmpDir.path}/classic_evolve.mp3')
        ..writeAsBytesSync(const [0x49, 0x44, 0x33]);

      await audio.setCustomSfxFile(
        SfxCue.evolve,
        path: evoMp3.path,
        displayName: 'classic_evolve.mp3',
      );
      await audio.playSfx(SfxCue.evolve);
      expect(spy.lastSfxPath, evoMp3.path);
      expect(spy.lastSfxIsDeviceFile, isTrue);
      expect(spy.lastSfxIsFanfare, isTrue);

      // Corrupt custom SFX falls back automatically to built-in 8-bit WAV!
      spy.failDeviceFiles = true;
      await audio.playSfx(SfxCue.evolve);
      expect(spy.lastSfxPath, SfxCue.evolve.assetPath);
      expect(spy.lastSfxIsDeviceFile, isFalse);
      spy.failDeviceFiles = false;

      await audio.clearCustomSfx(SfxCue.evolve);
      expect(audio.customSfxNames.value.containsKey(SfxCue.evolve), isFalse);

      // Fanfare completion immediately restores BGM volume!
      await audio.playSfx(SfxCue.evolve);
      expect(audio.fanfareDuckActive, isTrue);
      spy.onFanfareComplete?.call();
      expect(audio.fanfareDuckActive, isFalse);
      expect(spy.bgmVolume, closeTo(GameAudioManager.normalBgmVolume, 1e-6));

      // Custom Catch SFX (buyCard) also applies to Rare/Legendary captures (buySpecial)!
      final catchMp3 = File('${tmpDir.path}/classic_gotcha.mp3')
        ..writeAsBytesSync(const [0x49, 0x44, 0x33]);
      await audio.setCustomSfxFile(
        SfxCue.buyCard,
        path: catchMp3.path,
        displayName: 'classic_gotcha.mp3',
      );
      await audio.playSfx(SfxCue.buySpecial);
      expect(spy.lastSfxPath, catchMp3.path);
      expect(spy.lastSfxIsDeviceFile, isTrue);

      // Backgrounding stops active fanfare & restores full BGM volume on resume!
      final stopsBefore = spy.stopFanfareCount;
      audio.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(spy.stopFanfareCount, greaterThan(stopsBefore));
      expect(audio.fanfareDuckActive, isFalse);
      audio.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(spy.bgmVolume, closeTo(GameAudioManager.normalBgmVolume, 1e-6));

      // Disabling SFX stops any playing long fanfare immediately!
      await audio.playSfx(SfxCue.evolve);
      final stopsBeforeMute = spy.stopFanfareCount;
      await audio.setSfxEnabled(false);
      expect(spy.stopFanfareCount, greaterThan(stopsBeforeMute));
      expect(audio.fanfareDuckActive, isFalse);
    });

    testWidgets('v2.3.0 PublicSupplyBank sits cleanly ABOVE BottomTrainerDock on phones & tablets with explicit 手球/折扣 rows', (tester) async {
      SharedPreferences.setMockInitialValues({});
      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 23,
      );
      final players = List<PlayerState>.from(game.players);
      players[0] = players[0].copyWith(
        tokens: const TokenPool(red: 2, blue: 2, black: 1, pink: 1, yellow: 1, master: 1),
        bonuses: const ColorVector(red: 1, black: 1, pink: 3, yellow: 2),
        points: 9,
      );
      game = game.copyWith(players: players);

      final ctrl = SoloGameController(
        initialGame: game,
        difficulty: AiDifficulty.casual,
        saveRepo: SoloSaveRepository(_MemFileStore()),
        aiPaceDelay: const Duration(milliseconds: 20),
      );
      addTearDown(ctrl.dispose);

      for (final vp in const [
        Size(360, 640),
        Size(360, 780),
        Size(412, 915),
        Size(1363, 909),
      ]) {
        tester.view.physicalSize = vp;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final prevOnError = FlutterError.onError;
        final captured = <String>[];
        FlutterError.onError = (d) => captured.add(d.toString());
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: GameScreen(controller: ctrl, onExit: () {}),
            ),
          );
          await tester.pump();
          // Also tap a ball so the draft bar expands and verify zero overflow!
          ctrl.toggleSupplyBall(BallColor.red);
          await tester.pump();
          ctrl.clearDraftTake();
          await tester.pump();
        } finally {
          FlutterError.onError = prevOnError;
        }
        expect(captured, isEmpty, reason: 'Overflow at $vp:\n${captured.join("\n")}');

        final bankRect = tester.getRect(find.byKey(const Key('public_supply_bank')));
        final personalRect = tester.getRect(find.byKey(const Key('personal_trainer_dock')));
        expect(
          bankRect.bottom,
          lessThan(personalRect.top - 100),
          reason: 'PublicSupplyBank must be separated cleanly ABOVE personal dock at $vp',
        );
        expect(find.text('手球'), findsOneWidget);
        expect(find.text('折扣'), findsOneWidget);
        expect(find.text('手球 8/10'), findsOneWidget);
      }

      // Stress-test compact 360x640 phone specifically during `awaitingEvolve` phase!
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');
      final ivysaur = allCards.firstWhere((c) => c.speciesId == 'IVYSAUR');
      final evoPlayers = List<PlayerState>.from(game.players);
      evoPlayers[0] = evoPlayers[0].copyWith(
        purchased: [bulba],
        bonuses: const ColorVector(pink: 4),
      );
      final evoDecks = Map<PileKey, DeckState>.from(game.decks);
      final t2 = evoDecks[PileKey.tier2]!;
      final faceUp = List<CardDef?>.from(t2.faceUp);
      faceUp[0] = ivysaur;
      evoDecks[PileKey.tier2] = t2.copyWith(faceUp: faceUp);
      final evoGame = game.copyWith(
        players: evoPlayers,
        decks: evoDecks,
        awaitingEvolve: true,
      );
      final evoCtrl = SoloGameController(
        initialGame: evoGame,
        difficulty: AiDifficulty.casual,
        saveRepo: SoloSaveRepository(_MemFileStore()),
        aiPaceDelay: const Duration(milliseconds: 20),
      );
      addTearDown(evoCtrl.dispose);

      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      final prevOnError = FlutterError.onError;
      final captured = <String>[];
      FlutterError.onError = (d) => captured.add(d.toString());
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: evoCtrl, onExit: () {}),
          ),
        );
        await tester.pump();
      } finally {
        FlutterError.onError = prevOnError;
      }
      expect(captured, isEmpty, reason: 'Overflow at 360x640 awaitingEvolve:\n${captured.join("\n")}');
      expect(find.byKey(const Key('evolve_btn_0')), findsOneWidget);
    });
  });
}
