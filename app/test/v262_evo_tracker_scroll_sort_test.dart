// Tests for Evolution Tracker horizontal-scroll 2x3 matrix & 4-tier priority sorting:
// 1. Priority order:
//    (0) Ready right now (bonuses met + target on board/reserved)
//    (1) Target already on board/reserved & missing 1..2 permanent discounts (1 before 2)
//    (2) Bonuses met, passively waiting for target to flip from deck
//    (3) Remaining items (missing 1..4 off-board, or missing 3..4 on-board), fewest missing first
// 2. Column packing keeps initial 2x3 viewport in natural reading order (#0,#1,#2 over #3,#4,#5)
//    and packs overflow items (#6,#7,...) into right-side columns.
// 3. Multi-viewport widget tests with 8 simultaneous evolvable Pokémon verify horizontal scroll,
//    scroll-hint tap (no modal sheet!), and ZERO RenderFlex overflow across tablet & phone sizes.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';
import 'package:splendor_pokemon/ui/widgets/card_helpers.dart';

class _MemFileStore extends AtomicFileStore {
  @override
  Future<void> writeJson(String fileName, Map<String, dynamic> data) async {}

  @override
  Future<Map<String, dynamic>?> readJson(String fileName) async => null;

  @override
  Future<void> delete(String fileName) async {}
}

void main() {
  group('Evolution Tracker 4-Tier Priority Sorting', () {
    test('Sorts readyNow > on-board/reserved missing 1..2 > bonusesMet waiting > remaining', () {
      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 91,
      );

      final bulba = allCards.firstWhere((c) => c.speciesId == 'BULBASAUR'); // pink:3 -> IVYSAUR
      final charm = allCards.firstWhere((c) => c.speciesId == 'CHARMANDER'); // yellow:3 -> CHARMELEON
      final squirt = allCards.firstWhere((c) => c.speciesId == 'SQUIRTLE'); // black:3 -> WARTORTLE
      final weedle = allCards.firstWhere((c) => c.speciesId == 'WEEDLE'); // red:3 -> KAKUNA
      final caterpie = allCards.firstWhere((c) => c.speciesId == 'CATERPIE'); // blue:3 -> METAPOD
      final pidgey = allCards.firstWhere((c) => c.speciesId == 'PIDGEY'); // red:2 -> PIDGEOTTO
      final ivysaurOwned = allCards.firstWhere((c) => c.speciesId == 'IVYSAUR'); // blue:4 -> VENUSAUR

      final ivysaur = allCards.firstWhere((c) => c.speciesId == 'IVYSAUR');
      final wartortle = allCards.firstWhere((c) => c.speciesId == 'WARTORTLE');
      final kakuna = allCards.firstWhere((c) => c.speciesId == 'KAKUNA');
      final venusaur = allCards.firstWhere((c) => c.speciesId == 'VENUSAUR');

      // Put IVYSAUR, KAKUNA on Tier 2 face-up; VENUSAUR on Tier 3 face-up;
      // WARTORTLE in viewer's reserved hand. Clear CHARMELEON, METAPOD, PIDGEOTTO from board.
      final nextDecks = Map<PileKey, DeckState>.from(game.decks);
      nextDecks[PileKey.tier2] = nextDecks[PileKey.tier2]!.copyWith(
        faceUp: [ivysaur, kakuna, null, null],
      );
      nextDecks[PileKey.tier3] = nextDecks[PileKey.tier3]!.copyWith(
        faceUp: [venusaur, null, null, null],
      );

      // Viewer bonuses:
      // - pink: 3  -> BULBASAUR met + IVYSAUR on board       => Tier 0 (readyNow)
      // - red: 2   -> WEEDLE missing 1 + KAKUNA on board     => Tier 1 (almostReady, miss 1)
      //               PIDGEY met + PIDGEOTTO NOT on board    => Tier 2 (bonusesMet waiting)
      // - black: 1 -> SQUIRTLE missing 2 + WARTORTLE reserved=> Tier 1 (almostReady, miss 2)
      // - yellow:3 -> CHARMANDER met + CHARMELEON NOT board  => Tier 2 (bonusesMet waiting)
      // - blue: 1  -> CATERPIE missing 2 + METAPOD NOT board => Tier 3 (off-board, miss 2)
      //               IVYSAUR missing 3 + VENUSAUR on board  => Tier 3 (on-board, miss 3)
      final viewer = game.players[0].copyWith(
        purchased: [ivysaurOwned, caterpie, charm, pidgey, squirt, weedle, bulba],
        reserved: [wartortle],
        bonuses: const ColorVector(pink: 3, red: 2, black: 1, yellow: 3, blue: 1),
      );
      final players = List<PlayerState>.from(game.players);
      players[0] = viewer;
      game = game.copyWith(decks: nextDecks, players: players);

      final items = buildEvolutionProgress(game, viewer);
      expect(
        items.map((e) => e.ownedCard.speciesId).toList(),
        [
          'BULBASAUR', // Tier 0: readyNow (bonuses met + on board)
          'WEEDLE', // Tier 1: on board, missing 1
          'SQUIRTLE', // Tier 1: in reserved, missing 2
          'CHARMANDER', // Tier 2: bonusesMet waiting (net +2 > PIDGEY net +1)
          'PIDGEY', // Tier 2: bonusesMet waiting (net +1)
          'CATERPIE', // Tier 3: off-board, missing 2
          'IVYSAUR', // Tier 3: on-board, missing 3 (too far for Tier 1)
        ],
      );
      expect(items[0].priorityTier, 0);
      expect(items[1].priorityTier, 1);
      expect(items[1].isAlmostReady, isTrue);
      expect(items[2].priorityTier, 1);
      expect(items[2].isAlmostReady, isTrue);
      expect(items[3].priorityTier, 2);
      expect(items[4].priorityTier, 2);
      expect(items[5].priorityTier, 3);
      expect(items[6].priorityTier, 3);
      expect(items[6].hasAvailableTarget, isTrue);

      // When evolveFromReserved == false, SQUIRTLE's reserved WARTORTLE must drop out of Tier 1!
      final noResGame = game.copyWith(
        config: const GameConfig(evolveFromReserved: false),
      );
      final noResItems = buildEvolutionProgress(noResGame, noResGame.players[0]);
      final squirtItem =
          noResItems.firstWhere((e) => e.ownedCard.speciesId == 'SQUIRTLE');
      expect(squirtItem.reservedTarget, isNull);
      expect(squirtItem.isAlmostReady, isFalse);
      expect(squirtItem.priorityTier, 3);
    });

    test('packEvolutionColumns preserves top-row reading order for first 6 and stacks overflow on right', () {
      var game = SoloGameController.createNewSoloGame(
        playerCount: 2,
        playerName: '小智',
        seed: 7,
      );
      final eightCards = allCards.where((c) => c.canEvolve).take(8).toList();
      final players = List<PlayerState>.from(game.players);
      players[0] = players[0].copyWith(purchased: eightCards);
      game = game.copyWith(players: players);
      final items = buildEvolutionProgress(game, players[0]);

      // 2-row mode with 8 items -> 4 columns: [0,3], [1,4], [2,5], [6,7].
      final cols2 = packEvolutionColumns(items, rows: 2, visibleCols: 3);
      expect(cols2.length, 4);
      expect(cols2[0], [items[0], items[3]]);
      expect(cols2[1], [items[1], items[4]]);
      expect(cols2[2], [items[2], items[5]]);
      expect(cols2[3], [items[6], items[7]]);

      // 2-row mode with 7 items -> 4 columns: last column has [6, null].
      final cols7 = packEvolutionColumns(items.take(7).toList(), rows: 2, visibleCols: 3);
      expect(cols7.length, 4);
      expect(cols7[3], [items[6], null]);

      // 2-row mode with 4 items (2x2) -> [0,2], [1,3].
      final cols4 = packEvolutionColumns(items.take(4).toList(), rows: 2, visibleCols: 2);
      expect(cols4.length, 2);
      expect(cols4[0], [items[0], items[2]]);
      expect(cols4[1], [items[1], items[3]]);

      // 1-row mode with 6 items -> 6 single-item columns.
      final cols1 = packEvolutionColumns(items.take(6).toList(), rows: 1, visibleCols: 3);
      expect(cols1.length, 6);
      expect(cols1[5], [items[5]]);
    });
  });

  group('Evolution Tracker Horizontal Scroll Widget Behavior', () {
    testWidgets(
      '8 evolvable Pokémon scroll horizontally across all 4 viewports with zero overflow and no modal sheet',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final evolvables = allCards.where((c) => c.canEvolve).take(8).toList();
        var game = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 42,
        );
        final players = List<PlayerState>.from(game.players);
        players[0] = players[0].copyWith(
          purchased: evolvables,
          bonuses: const ColorVector(red: 2, blue: 1, black: 2, pink: 2, yellow: 1),
          tokens: const TokenPool(red: 1, blue: 1, black: 1, pink: 1, yellow: 1, master: 1),
          points: 6,
        );
        game = game.copyWith(players: players);

        final sorted = buildEvolutionProgress(game, players[0]);
        final lastItem = sorted.last;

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
            await tester.pump();

            // Must have horizontal ListView and swipe-hint pill (never modal expansion!).
            final scrollFinder = find.byKey(const Key('evo_tracker_scroll'));
            expect(scrollFinder, findsOneWidget, reason: 'Missing horizontal scroll at $vp');
            expect(find.byKey(const Key('evo_tracker_scroll_hint')), findsOneWidget);

            // Tapping the scroll hint scrolls horizontally in place without opening any modal sheet.
            await tester.tap(find.byKey(const Key('evo_tracker_scroll_hint')));
            await tester.pumpAndSettle();
            expect(find.textContaining('全部可进化宝可梦'), findsNothing);

            // Drag further right until the 8th (lowest-priority) item is scrolled into view!
            for (var i = 0; i < 4; i++) {
              await tester.drag(scrollFinder, const Offset(-260, 0));
              await tester.pumpAndSettle();
            }
            expect(
              find.byKey(Key('evo_track_${lastItem.ownedCard.id}')),
              findsOneWidget,
              reason: '8th item should be reachable by horizontal swipe at $vp',
            );
            // At the right end, hint pill switches to return-left cue.
            expect(find.text('回左侧'), findsOneWidget);
          } finally {
            FlutterError.onError = prevOnError;
          }
          expect(captured, isEmpty, reason: 'Overflow with 8 evos at $vp:\n${captured.join("\n")}');
        }
      },
    );
  });
}
