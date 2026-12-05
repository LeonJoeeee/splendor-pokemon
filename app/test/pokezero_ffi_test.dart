import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/ai/ai.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';

void main() {
  group('PokeZero FFI public-state packing & graceful fallback', () {
    test('packPublicState strips hidden drawPile order and opponent blind card IDs', () {
      for (final playerCount in [2, 3, 4]) {
        var g = createGame(
          cards: allCards,
          players: [
            for (var i = 0; i < playerCount; i++)
              PlayerSeed(id: 'p$i', name: 'P$i', isAI: i > 0),
          ],
          seed: 7000 + playerCount * 31,
        );
        // Player 0 blind-reserves from tier 2 deck -> turn passes to Player 1.
        g = applyAction(g, const ReserveAction.deck(2));
        expect(g.currentPlayerIndex, equals(1));

        final packedA = packPublicState(g);
        expect(packedA.length, equals(kPublicStateIntCount));
        // Opponent (p0) blind slot must be masked as -1, with is_blind=1, pile=1 (tier2)
        expect(packedA[790 + 0 * 3 + 0], equals(-1));
        expect(packedA[802 + 0 * 3 + 0], equals(1));
        expect(packedA[814 + 0 * 3 + 0], equals(1));

        // Mutate hidden drawPile order AND swap p0's blind-reserved card with another tier2 drawPile card
        final t2Deck = g.decks[PileKey.tier2]!;
        final p0 = g.players[0];
        final origBlind = p0.reserved.first;
        final swapCard = t2Deck.drawPile.first;
        final mutatedP0 = p0.copyWith(
          reserved: [swapCard],
          blindReservedIds: {swapCard.id},
        );
        final mutatedDraw = [
          origBlind,
          ...t2Deck.drawPile.skip(1).toList().reversed,
        ];
        final gMut = g.copyWith(
          players: [mutatedP0, ...g.players.skip(1)],
          decks: {
            for (final k in allPiles)
              k: k == PileKey.tier2
                  ? t2Deck.copyWith(drawPile: mutatedDraw)
                  : g.decks[k]!.copyWith(
                      drawPile: g.decks[k]!.drawPile.reversed.toList(),
                    ),
          },
        );

        final packedB = packPublicState(gMut);
        expect(packedB, equals(packedA),
            reason: 'Hidden drawPile/blind mutation leaked into FFI buffer ($playerCount P)');
      }
    });

    test('publicDecisionSeed varies with visible face-up board yet ignores hidden decks and rngSeed', () {
      final g1 = createGame(
        cards: allCards,
        players: [
          for (var i = 0; i < 4; i++)
            PlayerSeed(id: 'p$i', name: 'P$i', isAI: true),
        ],
        seed: 1001,
      );
      // Hold rngSeed identical while changing only visible face-up board order -> seed must differ.
      final t1 = g1.decks[PileKey.tier1]!;
      final swappedFaceUp = List<CardDef?>.of(t1.faceUp);
      final tmp = swappedFaceUp[0];
      swappedFaceUp[0] = swappedFaceUp[1];
      swappedFaceUp[1] = tmp;
      final g1BoardChanged = g1.copyWith(
        decks: {
          ...g1.decks,
          PileKey.tier1: t1.copyWith(faceUp: swappedFaceUp),
        },
      );
      expect(
        publicDecisionSeed(g1BoardChanged),
        isNot(equals(publicDecisionSeed(g1))),
      );

      // Mutating rngSeed AND reversing all hidden draw piles must NOT alter publicDecisionSeed.
      final g1HiddenMut = g1.copyWith(
        rngSeed: g1.rngSeed ^ 0xDEADBEEF,
        decks: {
          for (final k in allPiles)
            k: g1.decks[k]!.copyWith(
              drawPile: g1.decks[k]!.drawPile.reversed.toList(),
            ),
        },
      );
      expect(publicDecisionSeed(g1HiddenMut), equals(publicDecisionSeed(g1)));
    });

    test('decodeMobileAction decodes all action kinds accurately', () {
      Int32List tuple(List<int> vals) {
        final a = Int32List(8);
        for (var i = 0; i < vals.length; i++) {
          a[i] = vals[i];
        }
        return a;
      }

      expect(decodeMobileAction(tuple([0])), isNull);
      expect(
        decodeMobileAction(tuple([1, 0])),
        equals(BuyAction(cardId: allCards[0].id, fromReserved: false)),
      );
      expect(
        decodeMobileAction(tuple([2, 5])),
        equals(BuyAction(cardId: allCards[5].id, fromReserved: true)),
      );
      expect(
        decodeMobileAction(tuple([3, 10])),
        equals(ReserveAction.board(allCards[10].id)),
      );
      expect(
        decodeMobileAction(tuple([4, 2])),
        equals(const ReserveAction.deck(2)),
      );
      expect(
        decodeMobileAction(tuple([5, 3, 0, 2, 4])),
        equals(const TakeThreeAction(
            [BallColor.red, BallColor.black, BallColor.yellow])),
      );
      expect(
        decodeMobileAction(tuple([6, 1])),
        equals(const TakeTwoAction(BallColor.blue)),
      );
      expect(
        decodeMobileAction(tuple([7, 1, 0, 2, 0, 0, 0])),
        equals(const DiscardAction(TokenPool(red: 1, black: 2))),
      );
      expect(
        decodeMobileAction(tuple([8, 0, 40])),
        equals(EvolveAction(fromCardId: allCards[0].id, toCardId: allCards[40].id)),
      );
      expect(
        decodeMobileAction(tuple([9])),
        equals(const EndTurnAction()),
      );
    });

    test('AiDifficulty.champion degrades cleanly to Master ISMC when native model absent', () async {
      await PokeZeroEngine.instance.dispose();
      expect(PokeZeroEngine.instance.isReady, isFalse);

      for (final playerCount in [2, 3, 4]) {
        final g = createGame(
          cards: allCards,
          players: [
            for (var i = 0; i < playerCount; i++)
              PlayerSeed(id: 'p$i', name: 'P$i', isAI: true),
          ],
          seed: 9100 + playerCount,
        );
        final actSync = chooseAiMoveSync(
          g,
          difficulty: AiDifficulty.champion,
          timeBudgetMs: 0,
        );
        expect(actSync, isNotNull);
        expect(() => applyAction(g, actSync!), returnsNormally);

        final actAsync = await chooseAiMoveAsync(
          g,
          difficulty: AiDifficulty.champion,
          timeBudgetMs: 30,
        );
        expect(actAsync, isNotNull);
        expect(() => applyAction(g, actAsync!), returnsNormally);
      }
    });

    test('Real C++ libpokezero_mobile FFI end-to-end 2P/3P/4P search (when host .so + PZ02 bin provided)', () async {
      final libPath = Platform.environment['POKEZERO_TEST_LIB'];
      final modelPath = Platform.environment['POKEZERO_TEST_MODEL'];
      if (libPath == null ||
          modelPath == null ||
          !File(libPath).existsSync() ||
          !File(modelPath).existsSync()) {
        return;
      }

      final bytes = await File(modelPath).readAsBytes();
      final ok = await PokeZeroEngine.instance.initWithBytes(
        bytes,
        overrideLibPath: libPath,
        alsoEnableSyncForTests: true,
      );
      expect(ok, isTrue);
      expect(PokeZeroEngine.instance.isReady, isTrue);

      try {
        for (final playerCount in [2, 3, 4]) {
          var g = createGame(
            cards: allCards,
            players: [
              for (var i = 0; i < playerCount; i++)
                PlayerSeed(id: 'p$i', name: 'P$i', isAI: true),
            ],
            seed: 5500 + playerCount * 17,
          );
          // Play 8 full moves calling PokeZeroEngine directly (NO fallback possible!)
          g = applyAction(g, const ReserveAction.deck(2));
          for (var step = 0; step < 8 && !g.isGameOver; step++) {
            final fair = redactForPlayer(g, g.currentPlayerIndex, determinizeSeed: 100 + step);
            final decision = await PokeZeroEngine.instance.chooseMoveAsync(
              fair,
              pubSeed: 42 + step,
              numWorlds: 2,
              totalSims: 16,
            );
            expect(decision, isNotNull, reason: 'Native C++ search failed at $playerCount P step $step');
            expect(decision!.action, isNotNull);
            final sumWin = decision.rootWinProbs.reduce((a, b) => a + b);
            expect(sumWin, closeTo(1.0, 1e-3));
            for (var s = playerCount; s < 4; s++) {
              expect(decision.rootWinProbs[s], closeTo(0.0, 1e-5));
            }
            g = applyAction(g, decision.action!);
          }
          expect(g.turnNumber, greaterThan(1));
          // Also verify exact production default budget (2 worlds x 128 sims) and
          // Champion dispatcher path with native engine active (no silent fallback).
          if (playerCount == 4 && !g.isGameOver) {
            final fairProd = redactForPlayer(g, g.currentPlayerIndex, determinizeSeed: 999);
            final prodDecision = await PokeZeroEngine.instance.chooseMoveAsync(
              fairProd,
              pubSeed: 999,
            );
            expect(prodDecision, isNotNull);
            expect(prodDecision!.action, isNotNull);
            expect(() => applyAction(fairProd, prodDecision.action!), returnsNormally);

            final dispatched = await chooseAiMoveAsync(
              g,
              difficulty: AiDifficulty.champion,
            );
            expect(dispatched, isNotNull);
            expect(() => applyAction(g, dispatched!), returnsNormally);
          }
        }
      } finally {
        await PokeZeroEngine.instance.dispose();
        expect(PokeZeroEngine.instance.isReady, isFalse);
      }
    });
  });
}
