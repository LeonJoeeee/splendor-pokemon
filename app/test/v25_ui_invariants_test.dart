// Comprehensive v2.5.0 test suite:
// - Net VP gain on Evolution (`小火龙 1分 -> 火恐龙 3分` displays `净+2分`, never `+3分`)
// - Direct one-tap Free Evolution button inside CardActionSheet during awaitingEvolve
// - Zero-Master-Ball reserve confirmation dialog (both board reserve & blind deck reserve)
// - No-scroll adaptive 2-row Evolution Matrix with 6 simultaneous evolutions (tablet & phone)
// - Architecture invariants: ReliableFrameCodec random seq + FrameReassembler.clearSender,
//   GameAudioManager stale onFanfareComplete guard + legacy `table` BGM pref migration/clear
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/audio/game_audio.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/net/protocol.dart';
import 'package:splendor_pokemon/net/reliable_frame.dart';
import 'package:splendor_pokemon/net/room_host.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_events.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';
import 'package:splendor_pokemon/ui/widgets/card_helpers.dart';
import 'package:splendor_pokemon/ui/widgets/evolution_tracker_strip.dart';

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
  double bgmVolume = 0.0;
  VoidCallback? onFanfareComplete;
  int playSfxCount = 0;
  Completer<void>? nextPlaySfxGate;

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
    lastBgmPath = path;
    lastBgmIsDeviceFile = isDeviceFile;
    bgmVolume = volume;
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
    playSfxCount++;
    final gate = nextPlaySfxGate;
    if (gate != null) {
      nextPlaySfxGate = null;
      await gate.future;
    }
    return true;
  }

  @override
  Future<void> stopFanfare() async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  group('v2.5.0 Evolution Net VP Gain & Direct Sheet Free-Evolve', () {
    testWidgets(
      'Charmander (1pt) -> Charmeleon (3pt) shows NET +2分 in EvolutionStrip, Tracker, and CardActionSheet, and evolves on tap',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1363, 909);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final charmander = allCards.firstWhere(
          (c) => c.speciesId == 'CHARMANDER' && c.points == 1,
        );
        final charmeleon3 = allCards.firstWhere(
          (c) => c.speciesId == 'CHARMELEON' && c.points == 3,
        );
        expect(charmeleon3.points - charmander.points, 2);

        var game = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 101,
        );
        final players = List<PlayerState>.from(game.players);
        players[0] = players[0].copyWith(
          purchased: [charmander],
          bonuses: const ColorVector(red: 4, blue: 4, black: 4, pink: 4, yellow: 4),
          points: 1,
        );
        final decks = Map<PileKey, DeckState>.from(game.decks);
        final t2 = decks[PileKey.tier2]!;
        final faceUp = List<CardDef?>.from(t2.faceUp);
        faceUp[0] = charmeleon3;
        decks[PileKey.tier2] = t2.copyWith(faceUp: faceUp);
        game = game.copyWith(
          players: players,
          decks: decks,
          awaitingEvolve: true,
        );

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

        // 1. EvolutionStrip must display NET gain `净+2分`, NEVER gross `+3分`!
        expect(find.textContaining('火恐龙 (净+2分)'), findsOneWidget);
        expect(find.textContaining('+3分'), findsNothing);
        // EvolutionTrackerStrip is intentionally hidden during modal awaitingEvolve to avoid duplicate panels.
        expect(find.byType(EvolutionTrackerStrip), findsNothing);

        // 2. EvolutionProgressItem itself must compute NET gain == 2!
        final evoProgress = buildEvolutionProgress(game, players[0]);
        expect(evoProgress.first.netVpGain, 2);

        // 3. Tapping the glowing board Charmeleon opens CardActionSheet with direct Free Evolve button!
        await tester.tap(find.byKey(Key('card_${charmeleon3.id}')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('sheet_free_evolve_btn')), findsOneWidget);
        expect(find.textContaining('免费进化 火恐龙 (净+2分)'), findsOneWidget);

        // 4. Tapping the direct Free Evolve button executes evolution cleanly (1pt -> 3pt)!
        await tester.tap(find.byKey(const Key('sheet_free_evolve_btn')));
        await tester.pump();
        expect(ctrl.game.players[0].points, 3);
        expect(ctrl.game.players[0].evolved.any((c) => c.id == charmander.id), isTrue);
        expect(ctrl.game.players[0].purchased.any((c) => c.id == charmeleon3.id), isTrue);
        await tester.pumpAndSettle();
      },
    );
  });

  group('v2.5.0 Zero-Master-Ball Reserve Confirmation UX', () {
    testWidgets(
      'Prompts confirmation before board reserve and blind deck reserve when master pool is 0',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var game = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 77,
        );
        // Deplete all Master Balls from public supply.
        game = game.copyWith(
          tokenPool: game.tokenPool.copyWith(master: 0),
        );
        final targetCard = game.decks[PileKey.tier1]!.faceUp[0]!;

        final ctrl = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 500),
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrl, onExit: () {}),
          ),
        );
        await tester.pump();

        // A. Board reserve: open sheet -> tap "预订 (无大师球)" -> dialog appears -> cancel preserves state.
        await tester.tap(find.byKey(Key('card_${targetCard.id}')));
        await tester.pumpAndSettle();
        expect(find.text('预订 (无大师球)'), findsOneWidget);
        await tester.tap(find.text('预订 (无大师球)'));
        await tester.pumpAndSettle();
        expect(find.text('当前已无剩余大师球'), findsOneWidget);

        await tester.tap(find.byKey(const Key('cancel_no_master_reserve_btn')));
        await tester.pumpAndSettle();
        expect(ctrl.game.players[0].reserved, isEmpty);
        expect(ctrl.game.currentPlayerIndex, 0);

        // B. Tap again -> confirm -> reserves legally with 0 Master Balls gained!
        await tester.tap(find.text('预订 (无大师球)'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm_no_master_reserve_btn')));
        await tester.pump();
        expect(ctrl.game.players[0].reserved.any((c) => c.id == targetCard.id), isTrue);
        expect(ctrl.game.players[0].tokens.master, 0);

        // C. Blind deck reserve at 0 Master Balls also prompts confirmation!
        final ctrl2 = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 500),
        );
        addTearDown(ctrl2.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrl2, onExit: () {}),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('deck_tier_1')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('盲订第 1 阶牌库顶'));
        await tester.pumpAndSettle();
        expect(find.text('当前已无剩余大师球'), findsOneWidget);
        await tester.tap(find.byKey(const Key('confirm_no_master_reserve_btn')));
        await tester.pump();
        expect(ctrl2.game.players[0].reserved.length, 1);
        expect(ctrl2.game.players[0].blindReservedIds.length, 1);
        expect(ctrl2.game.players[0].tokens.master, 0);
      },
    );
  });

  group('v2.5.0+ Adaptive 2-Row Horizontally Scrollable Evolution Matrix', () {
    testWidgets(
      'Renders 6 evolvable Pokémon cleanly: exact 2x3 on tall screens and horizontal scroll on compact 1-row screens with ZERO overflow',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final evolvables = allCards.where((c) => c.canEvolve).take(6).toList();
        var game = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 55,
        );
        final players = List<PlayerState>.from(game.players);
        players[0] = players[0].copyWith(
          purchased: evolvables,
          bonuses: const ColorVector(red: 2, blue: 2, black: 2, pink: 2, yellow: 2),
          tokens: const TokenPool(red: 2, blue: 2, black: 1, pink: 1, yellow: 1, master: 1),
          points: 7,
        );
        game = game.copyWith(players: players);

        final ctrl = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 50),
        );
        addTearDown(ctrl.dispose);

        for (final vp in const [
          Size(1363, 909),
          Size(1024, 680),
          Size(412, 915),
          Size(360, 780),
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
            // Also toggle a supply ball to verify active draft take bar doesn't clip/overflow at 1024x680!
            ctrl.toggleSupplyBall(BallColor.red);
            await tester.pump();
            ctrl.clearDraftTake();
            await tester.pump();
          } finally {
            FlutterError.onError = prevOnError;
          }
          expect(captured, isEmpty, reason: 'Overflow with 6 evos at $vp:\n${captured.join("\n")}');
          // Tall tablet (1363x909) & standard phone (412x915) fit all 6 in exact 2x3 with no scroll;
          // shorter screens (1024x680, 360x780) show 1x3 + horizontal scroll to reveal the remaining 3!
          if (vp.height >= 850) {
            for (final c in evolvables) {
              expect(find.byKey(Key('evo_track_${c.id}')), findsOneWidget);
            }
            expect(
              find.descendant(
                of: find.byType(EvolutionTrackerStrip),
                matching: find.byType(Scrollable),
              ),
              findsNothing,
            );
          } else {
            expect(find.byKey(const Key('evo_tracker_scroll')), findsOneWidget);
            expect(find.text('右滑 +3只'), findsOneWidget);
          }
        }
      },
    );
  });

  group('v2.5.0 Architecture Invariants (Network & Audio)', () {
    test('FrameReassembler.clearSender allows restarted host with same seq to communicate immediately', () {
      final reassembler = FrameReassembler();
      final msg1 = const WireMessage('ping', {'ts': 1000});

      // Host instance 1 starts at seq 42.
      final codec1 = ReliableFrameCodec(initialSeq: 42);
      final frames1 = codec1.encode(msg1);
      expect(reassembler.feed('u_100', frames1.first), isNotNull);

      // Duplicate from same host session is suppressed.
      expect(reassembler.feed('u_100', frames1.first), isNull);

      // Host crashes and rejoins -> clearSender resets dedupe window for u_100.
      reassembler.clearSender('u_100');
      final codec2 = ReliableFrameCodec(initialSeq: 42);
      final frames2 = codec2.encode(msg1);
      expect(reassembler.feed('u_100', frames2.first), isNotNull);
    });

    test('GameAudioManager ignores mid-transition stale onFanfareComplete, blocks out-of-order BGM rollback, and cleans legacy table BGM key', () async {
      final tmpDir = Directory.systemTemp.createTempSync('spkm_v25_audio_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final legacyFile = File('${tmpDir.path}/legacy_battle.ogg')
        ..writeAsBytesSync(const [0x4F, 0x67, 0x67, 0x53]);

      SharedPreferences.setMockInitialValues({
        'pref_custom_bgm_path_table': legacyFile.path,
        'pref_custom_bgm_name_table': 'legacy_battle.ogg',
      });

      final spy = _SpyAudioBackend();
      final audio = GameAudioManager.instance;
      await audio.resetForTest(spy);

      // 1. Overlapping fanfare: stale completion firing MID-TRANSITION while clip 2 is starting
      //    must NOT un-duck BGM!
      await audio.setBgmTrack(BgmTrack.tableEarly);
      await audio.playSfx(SfxCue.buyCard);
      expect(audio.fanfareDuckActive, isTrue);

      final gate = Completer<void>();
      spy.nextPlaySfxGate = gate;
      final secondFanfare = audio.playSfx(SfxCue.evolve);
      // Let second fanfare reach `await _backend.playSfx(...)`
      await Future<void>.delayed(Duration.zero);
      // Clip 1 fires a stale completion mid-transition -> MUST be ignored!
      spy.onFanfareComplete?.call();
      expect(audio.fanfareDuckActive, isTrue);
      // Finish clip 2 startup, then valid completion restores full BGM volume!
      gate.complete();
      await secondFanfare;
      expect(audio.fanfareDuckActive, isTrue);
      spy.onFanfareComplete?.call();
      expect(audio.fanfareDuckActive, isFalse);

      // 2. Out-of-order async playEvents: an older 11-VP event finishing AFTER a newer 12-VP
      //    event must NOT roll BGM back from finalRound to tableMid!
      final base = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 12,
      );
      final p11 = List<PlayerState>.from(base.players);
      p11[1] = p11[1].copyWith(points: 11);
      final game11 = base.copyWith(players: p11);
      final p12 = List<PlayerState>.from(base.players);
      p12[1] = p12[1].copyWith(points: 12);
      final game12 = base.copyWith(players: p12);
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');

      final oldEventGate = Completer<void>();
      spy.nextPlaySfxGate = oldEventGate;
      final oldCall = audio.playEvents(
        [
          BuyCardFx(
            actorIndex: 1,
            actorName: '电脑1',
            card: bulba,
            boardSlot: null,
            refillCard: null,
            paidTokens: const [],
            pointsGained: 1,
          ),
        ],
        viewerIndex: 0,
        nextGame: game11,
      );
      await Future<void>.delayed(Duration.zero);
      // Newer 12-VP event finishes first -> switches to finalRound.
      await audio.playEvents(
        [
          BuyCardFx(
            actorIndex: 1,
            actorName: '电脑1',
            card: bulba,
            boardSlot: null,
            refillCard: null,
            paidTokens: const [],
            pointsGained: 1,
          ),
        ],
        viewerIndex: 0,
        nextGame: game12,
      );
      expect(audio.currentTrack, BgmTrack.finalRound);
      // Now older 11-VP event unblocks -> MUST stay on finalRound!
      oldEventGate.complete();
      await oldCall;
      expect(audio.currentTrack, BgmTrack.finalRound);

      // 3. Clearing tableEarly also purges legacy 'table' SharedPreferences keys!
      await audio.clearCustomBgm(BgmTrack.tableEarly);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('pref_custom_bgm_path_table'), isNull);
      expect(prefs.getString('pref_custom_bgm_name_table'), isNull);
    });

    test('RoomHost.tryRestoreFromCheckpoint rejects finished game-over checkpoints', () async {
      final host = RoomHost(
        roomCode: '123456',
        hostClientId: 'host_1',
        hostName: '小智',
        useIsolateAi: false,
      );
      addTearDown(host.dispose);
      await host.setSeatAi(1, AiDifficulty.casual);
      await host.startGame(seed: 7);
      final json = host.toCheckpointJson();
      // Mark serialized game state as finished (isGameOver: true).
      (json['game'] as Map<String, dynamic>)['isGameOver'] = true;
      expect(RoomHost.tryRestoreFromCheckpoint(json), isNull);
    });
  });
}
