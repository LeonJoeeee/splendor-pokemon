import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/main.dart';
import 'package:splendor_pokemon/net/room_host.dart';
import 'package:splendor_pokemon/state/game_serialization.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';

class _MemorySettingsStore extends AppSettingsStore {
  AppSettings _current = const AppSettings();

  @override
  Future<AppSettings> load() async => _current;

  @override
  Future<void> save(AppSettings s) async {
    _current = s;
  }
}

class _MemorySoloSaveRepository extends SoloSaveRepository {
  SoloSaveData? _data;

  _MemorySoloSaveRepository([this._data]) : super(AtomicFileStore());

  @override
  Future<void> save(SoloSaveData data) async {
    _data = data;
  }

  @override
  Future<SoloSaveData?> load() async => _data;

  @override
  Future<void> clear() async {
    _data = null;
  }
}

class _MemoryHostCheckpointStore extends HostCheckpointStore {
  Map<String, dynamic>? _data;

  _MemoryHostCheckpointStore() : super(AtomicFileStore());

  @override
  Future<void> save(Map<String, dynamic> data) async => _data = data;

  @override
  Future<Map<String, dynamic>?> load() async => _data;

  @override
  Future<void> clear() async => _data = null;
}

Future<void> _setSurfaceSize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  group('Crash-safe atomic save persistence', () {
    test('SoloSaveRepository persists and restores full game state atomically',
        () async {
      final tmpDir = Directory.systemTemp.createTempSync('spkm_save_test_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));

      final repo = SoloSaveRepository(AtomicFileStore(directory: tmpDir));
      var g = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '阿渡',
        seed: 2026,
      );
      g = applyAction(g, const ReserveAction.deck(1));
      g = applyAction(
        g,
        const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.pink]),
      );

      final envelope = SoloSaveData(
        game: g,
        difficulty: AiDifficulty.master,
        savedAt: DateTime.utc(2026, 12, 3),
      );
      await repo.save(envelope);

      // Verify no stale .tmp file remains.
      expect(File('${tmpDir.path}/solo_save.json').existsSync(), isTrue);
      expect(File('${tmpDir.path}/solo_save.json.tmp').existsSync(), isFalse);

      final loaded = await repo.load();
      expect(loaded, isNotNull);
      expect(loaded!.difficulty, equals(AiDifficulty.master));
      expect(loaded.game.turnNumber, equals(g.turnNumber));
      expect(loaded.game.rngSeed, equals(2026));
      expect(loaded.game.players[0].name, equals('阿渡'));
      expect(loaded.game.players[0].blindReservedIds,
          equals(g.players[0].blindReservedIds));
      expect(loaded.game.tokenPool, equals(g.tokenPool));
      expect(loaded.game.decks[PileKey.tier1]!.drawPile.length,
          equals(g.decks[PileKey.tier1]!.drawPile.length));

      await repo.clear();
      expect(await repo.load(), isNull);
    });

    test('AtomicFileStore serializes overlapping writes without corruption or stale tmp files',
        () async {
      final tmpDir = Directory.systemTemp.createTempSync('spkm_conc_test_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));

      final store = AtomicFileStore(directory: tmpDir);
      await Future.wait([
        for (var i = 1; i <= 20; i++) store.writeJson('solo_save.json', {'seq': i}),
      ]);

      final finalData = await store.readJson('solo_save.json');
      expect(finalData?['seq'], equals(20));
      final leftovers = tmpDir
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);
    });
  });

  group('Portrait tabletop layout & interaction flows', () {
    for (final size in const [Size(360, 780), Size(412, 915)]) {
      testWidgets(
          '4-player board has zero overflow at ${size.width.toInt()}x${size.height.toInt()} across all phases',
          (tester) async {
        await _setSurfaceSize(tester, size);

        final base = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '超级训练家小智',
          seed: 77,
        );
        final ctrl = SoloGameController(
          initialGame: base,
          difficulty: AiDifficulty.trainer,
          hapticsEnabled: false,
          aiPaceDelay: const Duration(milliseconds: 20),
          useIsolateAi: false,
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(
              controller: ctrl,
              onExit: () {},
              onRematch: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Select 3 distinct colors -> confirm bar appears without overflow.
        await tester.tap(find.byKey(const Key('supply_red')));
        await tester.tap(find.byKey(const Key('supply_blue')));
        await tester.tap(find.byKey(const Key('supply_yellow')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('confirm_take_btn')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Switch to discard phase and verify zero overflow.
        final p0Discard = base.players[0].copyWith(
          tokens: const TokenPool(
            red: 3,
            blue: 3,
            black: 2,
            pink: 2,
            yellow: 1,
            master: 1,
          ),
        );
        await ctrl.restartWithNewGame(
          base.copyWith(
            players: [p0Discard, ...base.players.skip(1)],
            awaitingDiscard: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('confirm_discard_btn')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Perform a non-canonical discard (master + yellow).
        await tester.tap(find.byKey(const Key('discard_master')));
        await tester.tap(find.byKey(const Key('discard_yellow')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm_discard_btn')));
        await tester.pump(const Duration(milliseconds: 10));
        expect(ctrl.game.players[0].tokens.total, equals(10));
        expect(ctrl.game.players[0].tokens.master, equals(0));

        // Switch to evolution phase and verify banner renders cleanly.
        final baseCard = allCards.firstWhere(
          (c) => c.kind == CardKind.normal && c.stage == 1 && c.canEvolve,
        );
        final evoColor =
            colorOrder.firstWhere((c) => baseCard.evolveCost![c] > 0);
        final evoNeed = baseCard.evolveCost![evoColor];
        final targetCard = allCards.firstWhere(
          (c) =>
              c.kind == CardKind.normal &&
              c.speciesId == baseCard.evolvesToSpeciesId,
        );
        final bonusPack = allCards
            .where((c) => c.kind == CardKind.normal && c.bonus == evoColor)
            .take(evoNeed + 1)
            .toList();
        final p0Evo = refreshPlayerDerived(
          base.players[0].copyWith(purchased: [baseCard, ...bonusPack]),
        );
        final tDeck = base.decks[targetCard.pileKey]!.copyWith();
        tDeck.faceUp[0] = targetCard;
        await ctrl.restartWithNewGame(
          base.copyWith(
            players: [p0Evo, ...base.players.skip(1)],
            decks: {...base.decks, targetCard.pileKey: tDeck},
            awaitingEvolve: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('evolve_btn_0')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Tap free evolve -> upgrades card and advances turn.
        await tester.tap(find.byKey(const Key('evolve_btn_0')));
        await tester.pump(const Duration(milliseconds: 10));
        expect(
          ctrl.game.players[0].purchased.any((c) => c.id == targetCard.id),
          isTrue,
        );
        expect(
          ctrl.game.players[0].evolved.any((c) => c.id == baseCard.id),
          isTrue,
        );

        // Victory overlay renders cleanly.
        await ctrl.restartWithNewGame(
          base.copyWith(isGameOver: true, winnerId: 'P0'),
        );
        await tester.pumpAndSettle();
        expect(find.text('再来一局'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Take 2 same color, reserve card, and home resume flow',
        (tester) async {
      await _setSurfaceSize(tester, const Size(412, 915));

      // Seed an existing solo save so HomeScreen displays Resume card.
      final savedGame = SoloGameController.createNewSoloGame(
        playerCount: 2,
        playerName: '小霞',
        seed: 123,
      );
      final repo = _MemorySoloSaveRepository(
        SoloSaveData(
          game: savedGame,
          difficulty: AiDifficulty.casual,
          savedAt: DateTime.now(),
        ),
      );

      await tester.pumpWidget(
        SplendorPokemonApp(
          saveRepo: repo,
          settingsStore: _MemorySettingsStore(),
          hostCheckpointStore: _MemoryHostCheckpointStore(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('resume_solo_btn')), findsOneWidget);
      expect(find.textContaining('小霞'), findsOneWidget);

      // Test taking 2 same color & reserving a card via controller directly on screen.
      final ctrl = SoloGameController(
        initialGame: savedGame,
        difficulty: AiDifficulty.casual,
        saveRepo: repo,
        hapticsEnabled: false,
        aiPaceDelay: const Duration(milliseconds: 5),
        useIsolateAi: false,
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: ctrl, onExit: () {}),
        ),
      );
      await tester.pumpAndSettle();

      // Double-tap red supply ball to take 2 same color.
      await tester.tap(find.byKey(const Key('supply_red')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('supply_red')));
      await tester.pump();
      expect(ctrl.draftTakeTwo, isTrue);

      await tester.tap(find.byKey(const Key('confirm_take_btn')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(ctrl.game.players[0].tokens.red, equals(2));

      // Wait for AI opponent turn to complete so it's P0's turn again.
      await tester.pumpAndSettle();
      expect(ctrl.isMyTurn, isTrue);

      // Tap a tier-1 face-up card -> open action sheet -> tap reserve.
      final t1Card = ctrl.game.decks[PileKey.tier1]!.faceUp.first!;
      await tester.tap(find.byKey(Key('card_${t1Card.id}')));
      await tester.pumpAndSettle();
      expect(find.textContaining('预订 (+1大师球)'), findsOneWidget);

      await tester.tap(find.textContaining('预订 (+1大师球)'));
      await tester.pumpAndSettle();
      expect(ctrl.game.players[0].reserved.any((c) => c.id == t1Card.id), isTrue);
      expect(ctrl.game.players[0].tokens.master, equals(1));
    });

    testWidgets('Card action sheet live-unlocks when AI turn finishes',
        (tester) async {
      await _setSurfaceSize(tester, const Size(412, 915));
      // Start on AI's turn (P1) with a short AI delay.
      final g = SoloGameController.createNewSoloGame(
        playerCount: 2,
        playerName: '小智',
        seed: 88,
      ).copyWith(currentPlayerIndex: 1);
      final ctrl = SoloGameController(
        initialGame: g,
        difficulty: AiDifficulty.casual,
        hapticsEnabled: false,
        aiPaceDelay: const Duration(milliseconds: 60),
        useIsolateAi: false,
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: ctrl, onExit: () {}),
        ),
      );
      await tester.pump();

      // Open a tier-3 card sheet while it is still AI's turn.
      final t3Card = ctrl.game.decks[PileKey.tier3]!.faceUp.first!;
      await tester.tap(find.byKey(Key('card_${t3Card.id}')));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('等待你的回合'), findsOneWidget);

      // Let AI complete its turn; sheet updates live to show player's actions!
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(ctrl.isMyTurn, isTrue);
      expect(find.text('等待你的回合'), findsNothing);
    });
  });
}
