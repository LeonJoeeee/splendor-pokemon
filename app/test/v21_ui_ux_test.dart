// Comprehensive v2.1.0 tests covering:
// - Real-card evolution ribbon & first-principles affordability (direct vs master vs evolution target)
// - EvolutionTrackerStrip filtering (excludes Stage 3 / Rare / Legendary / non-evolvable) & priority sort
// - Live AiPacePrefs speed switching (slow / normal / fast)
// - Opponent RPG Action Callout bubbles (spawn, single-slot dedup, non-spawn for viewer, clean dispose)
// - Zero RenderFlex overflow at 360x780 & 412x915 with populated EvolutionTrackerStrip
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/state/ai_pace_prefs.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_events.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_overlay.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';
import 'package:splendor_pokemon/ui/widgets/card_helpers.dart';
import 'package:splendor_pokemon/ui/widgets/card_tile.dart';

class _InMemFileStore extends AtomicFileStore {
  final Map<String, String> _files = {};

  @override
  Future<void> writeJson(String fileName, Map<String, dynamic> data) async {
    _files[fileName] = data.toString();
  }

  @override
  Future<Map<String, dynamic>?> readJson(String fileName) async => null;

  @override
  Future<void> delete(String fileName) async {
    _files.remove(fileName);
  }
}

void main() {
  group('v2.1.0 First-Principles Card Helpers & Evolution Tracker', () {
    test('evaluateCardBuyStatus distinguishes unavailable, viaMaster, and direct', () {
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');
      // Bulbasaur-0 costs red:3, black:2.
      final poor = SoloGameController.createNewSoloGame(
        playerCount: 2,
        playerName: '小智',
        seed: 1,
      ).players.first;
      expect(evaluateCardBuyStatus(poor, bulba), CardBuyStatus.unavailable);

      final withMaster = poor.copyWith(
        tokens: const TokenPool(red: 2, black: 2, master: 1),
      );
      expect(evaluateCardBuyStatus(withMaster, bulba), CardBuyStatus.viaMaster);

      final directByTokens = poor.copyWith(
        tokens: const TokenPool(red: 3, black: 2, master: 1),
      );
      expect(evaluateCardBuyStatus(directByTokens, bulba), CardBuyStatus.direct);

      final directByBonuses = poor.copyWith(
        bonuses: const ColorVector(red: 3, black: 2),
      );
      expect(evaluateCardBuyStatus(directByBonuses, bulba), CardBuyStatus.direct);
    });

    test('buildEvolutionProgress excludes maxed Stage 3 & Rare/Legendary and sorts by priority', () {
      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 77,
      );
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR'); // needs pink:3 -> IVYSAUR
      final charm = allCards.firstWhere((c) => c.speciesId == 'CHARMANDER'); // needs yellow:3 -> CHARMELEON
      final squirt = allCards.firstWhere((c) => c.speciesId == 'SQUIRTLE'); // needs black:3 -> WARTORTLE
      final charizard = allCards.firstWhere((c) => c.speciesId == 'CHARIZARD'); // Stage 3, NOT evolvable
      final eevee = allCards.firstWhere((c) => c.kind == CardKind.rare); // Rare, NOT evolvable
      final mewtwo = allCards.firstWhere((c) => c.kind == CardKind.legendary); // Legendary, NOT evolvable
      final ivysaur = allCards.firstWhere((c) => c.speciesId == 'IVYSAUR');

      // Put Ivysaur on board Tier 2 slot 0, and clear Charmeleon/Wartortle from faceUp.
      final nextDecks = Map<PileKey, DeckState>.from(game.decks);
      final t2 = nextDecks[PileKey.tier2]!;
      final face = List<CardDef?>.from(t2.faceUp);
      face[0] = ivysaur;
      for (var i = 1; i < face.length; i++) {
        if (face[i]?.speciesId == 'CHARMELEON' || face[i]?.speciesId == 'WARTORTLE') {
          face[i] = null;
        }
      }
      nextDecks[PileKey.tier2] = t2.copyWith(faceUp: face);

      final viewer = game.players[0].copyWith(
        purchased: [squirt, charizard, eevee, mewtwo, charm, bulba],
        // Bulba met + on board (readyNow), Charm met (waiting), Squirt missing 2 black
        bonuses: const ColorVector(pink: 3, yellow: 3, black: 1),
      );
      final players = List<PlayerState>.from(game.players);
      players[0] = viewer;
      game = game.copyWith(decks: nextDecks, players: players);

      final items = buildEvolutionProgress(game, viewer);
      // Maxed Stage 3 (Charizard), Rare (Eevee), and Legendary (Mewtwo) MUST be excluded!
      expect(items.length, 3);
      expect(items.map((e) => e.ownedCard.speciesId).toList(), [
        'BULBASAUR', // #1 readyNow (bonuses met + on board)
        'CHARMANDER', // #2 bonusesMet (waiting for flip)
        'SQUIRTLE', // #3 missing 2 black
      ]);
      expect(items[0].readyNow, isTrue);
      expect(items[0].availableOnBoard, isTrue);
      expect(items[1].bonusesMet, isTrue);
      expect(items[1].readyNow, isFalse);
      expect(items[2].missingCount, 2);
      expect(items[2].requiredColor, BallColor.black);

      // When evolveFromReserved == false, a reserved-only target MUST NOT be marked ready!
      final reservedOnlyGame = game.copyWith(
        config: const GameConfig(evolveFromReserved: false),
        decks: {
          ...game.decks,
          PileKey.tier2: game.decks[PileKey.tier2]!.copyWith(
            faceUp: const [null, null, null, null],
          ),
        },
        players: [
          viewer.copyWith(reserved: [ivysaur]),
          ...game.players.skip(1),
        ],
      );
      final noResEvo = buildEvolutionProgress(
        reservedOnlyGame,
        reservedOnlyGame.players[0],
      );
      final bulbaItem =
          noResEvo.firstWhere((e) => e.ownedCard.speciesId == 'BULBASAUR');
      expect(bulbaItem.reservedTarget, isNull);
      expect(bulbaItem.readyNow, isFalse);
    });
  });

  group('v2.1.0 Real-Card Anatomy, Evolution Tracker & Opponent Callout UI', () {
    testWidgets('BoardCardTile renders evolution badge on evolvable card and omits on Stage 3', (tester) async {
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');
      final charizard = allCards.firstWhere((c) => c.speciesId == 'CHARIZARD');

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: 90,
                  height: 126,
                  child: BoardCardTile(
                    card: bulba,
                    affordable: true,
                    buyStatus: CardBuyStatus.direct,
                    isEvolutionTarget: false,
                    viewerBonuses: const ColorVector(pink: 3),
                  ),
                ),
                SizedBox(
                  width: 90,
                  height: 126,
                  child: BoardCardTile(
                    card: charizard,
                    affordable: false,
                    buyStatus: CardBuyStatus.unavailable,
                    isEvolutionTarget: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('evo_badge_IVYSAUR')), findsOneWidget);
      expect(find.text('可捕'), findsOneWidget);
      expect(find.text('妙蛙种子'), findsOneWidget);
      expect(find.text('喷火龙'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GameScreen with populated EvolutionTrackerStrip has zero overflow at 360x780 & 412x915', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = _InMemFileStore();
      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 19,
      );
      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR');
      final charm = allCards.firstWhere((c) => c.speciesId == 'CHARMANDER');
      final squirt = allCards.firstWhere((c) => c.speciesId == 'SQUIRTLE');
      final charizard = allCards.firstWhere((c) => c.speciesId == 'CHARIZARD');
      final ivysaur = allCards.firstWhere((c) => c.speciesId == 'IVYSAUR');

      final nextDecks = Map<PileKey, DeckState>.from(game.decks);
      final t2 = nextDecks[PileKey.tier2]!;
      final face = List<CardDef?>.from(t2.faceUp);
      face[0] = ivysaur;
      nextDecks[PileKey.tier2] = t2.copyWith(faceUp: face);

      final players = List<PlayerState>.from(game.players);
      players[0] = players[0].copyWith(
        purchased: [bulba, charm, squirt, charizard],
        bonuses: const ColorVector(pink: 3, yellow: 1, black: 2),
        tokens: const TokenPool(red: 2, blue: 2, yellow: 1, master: 1),
      );
      game = game.copyWith(decks: nextDecks, players: players);

      final ctrl = SoloGameController(
        initialGame: game,
        difficulty: AiDifficulty.casual,
        saveRepo: SoloSaveRepository(store),
        aiPaceDelay: const Duration(milliseconds: 20),
      );
      addTearDown(ctrl.dispose);

      for (final vp in const [Size(360, 780), Size(412, 915)]) {
        tester.view.physicalSize = vp;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrl, onExit: () {}),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'Overflow at $vp');
        expect(find.byKey(const Key('evo_tracker_strip')), findsOneWidget);
        expect(find.byKey(Key('evo_track_${bulba.id}')), findsOneWidget);
        // Stage 3 maxed-out Charizard must NOT appear in EvolutionTrackerStrip!
        expect(find.byKey(Key('evo_track_${charizard.id}')), findsNothing);
      }
    });

    testWidgets('Opponent RPG action callout spawns for opponents, deduplicates per seat, and skips viewer', (tester) async {
      await TableFxPrefs.setEnabled(true);
      final fxCtrl = TableFxController();
      final anchors = TableAnchorRegistry();
      final charm = allCards.firstWhere((c) => c.speciesId == 'CHARMANDER');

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

      // 1. Viewer's own move (actorIndex == viewerIndex == 0) must NOT spawn opponent callout.
      fxCtrl.emit(
        [
          const TakeTokensFx(
            actorIndex: 0,
            actorName: '小智',
            tokens: [PayableToken.red, PayableToken.blue],
          ),
        ],
        viewerIndex: 0,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const Key('opp_callout_0')), findsNothing);

      // 2. Opponent 1 takes tokens -> spawns opp_callout_1 with actorName.
      fxCtrl.emit(
        [
          const TakeTokensFx(
            actorIndex: 1,
            actorName: '电脑1',
            tokens: [PayableToken.red, PayableToken.yellow, PayableToken.pink],
          ),
        ],
        viewerIndex: 0,
      );
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byKey(const Key('opp_callout_1')), findsOneWidget);
      expect(find.textContaining('电脑1 拿取'), findsOneWidget);

      // 3. Opponent 1 immediately buys a card -> replaces previous callout cleanly (still exactly 1).
      fxCtrl.emit(
        [
          BuyCardFx(
            actorIndex: 1,
            actorName: '电脑1',
            card: charm,
            boardSlot: const BoardSlotRef(PileKey.tier1, 0),
            refillCard: null,
            paidTokens: const [PayableToken.blue],
            pointsGained: charm.points,
          ),
        ],
        viewerIndex: 0,
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const Key('opp_callout_1')), findsOneWidget);
      expect(find.textContaining('电脑1 捕捉 小火龙'), findsOneWidget);

      // 4. Finishes cleanly with zero leaked controllers.
      await tester.pumpAndSettle();
      expect(fxCtrl.activeCountForTest, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Compact 72dp 4-color card & 360dp affordable Legendary have zero overflow or clipping', (tester) async {
      final fourColor = allCards.firstWhere(
        (c) =>
            colorOrder.where((col) => c.cost.ofColor(col) > 0).length == 4,
      );
      final legendary =
          allCards.firstWhere((c) => c.kind == CardKind.legendary);

      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: Column(
              children: [
                // 360dp half-width affordable Legendary card (matches GameScreen SpecialCardTile width).
                SizedBox(
                  width: 169,
                  height: 56,
                  child: SpecialCardTile(
                    card: legendary,
                    deckRemaining: 4,
                    isLegendary: true,
                    affordable: true,
                  ),
                ),
                const SizedBox(height: 8),
                // Compact 72dp tall 4-color normal card: all 4 cost chips must fit cleanly via scaleDown.
                SizedBox(
                  width: 78,
                  height: 72,
                  child: BoardCardTile(
                    card: fourColor,
                    affordable: false,
                    buyStatus: CardBuyStatus.unavailable,
                    isEvolutionTarget: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('可捕'), findsOneWidget);
      expect(find.text(fourColor.nameZh), findsOneWidget);
    });

    test('AiPacePrefs persists to SharedPreferences, reloads cleanly, and exposes subStepDelay', () async {
      SharedPreferences.setMockInitialValues({});
      await AiPacePrefs.setSpeed(AiPaceSpeed.slow);
      expect(AiPacePrefs.speed.value, AiPaceSpeed.slow);
      expect(AiPacePrefs.speed.value.turnDelay, const Duration(milliseconds: 2050));
      expect(AiPacePrefs.speed.value.subStepDelay, const Duration(milliseconds: 1350));

      // Verify persistence write & cold reload into AiPacePrefs.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('pref_ai_pace_speed'), 'slow');
      AiPacePrefs.speed.value = AiPaceSpeed.fast;
      await AiPacePrefs.load(force: true);
      expect(AiPacePrefs.speed.value, AiPaceSpeed.slow);

      await AiPacePrefs.setSpeed(AiPaceSpeed.fast);
      expect(AiPacePrefs.speed.value.turnDelay, const Duration(milliseconds: 700));
      expect(AiPacePrefs.speed.value.subStepDelay, const Duration(milliseconds: 480));

      await AiPacePrefs.setSpeed(AiPaceSpeed.normal);
      expect(AiPacePrefs.speed.value, AiPaceSpeed.normal);
      expect(AiPacePrefs.speed.value.turnDelay, const Duration(milliseconds: 1450));
      expect(AiPacePrefs.speed.value.subStepDelay, const Duration(milliseconds: 1000));
    });
  });
}
