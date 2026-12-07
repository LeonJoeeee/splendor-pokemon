import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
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

    test('PokeZero tiers (eliteFour/champion) degrade cleanly to Master ISMC when native model absent', () async {
      await PokeZeroEngine.instance.dispose();
      expect(PokeZeroEngine.instance.isReady, isFalse);

      for (final diff in const [AiDifficulty.eliteFour, AiDifficulty.champion]) {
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
            difficulty: diff,
            timeBudgetMs: 0,
          );
          expect(actSync, isNotNull);
          expect(() => applyAction(g, actSync!), returnsNormally);

          final actAsync = await chooseAiMoveAsync(
            g,
            difficulty: diff,
            timeBudgetMs: 30,
          );
          expect(actAsync, isNotNull);
          expect(() => applyAction(g, actAsync!), returnsNormally);
        }
      }
    });

    test('Real C++ libpokezero_mobile FFI end-to-end 2P/3P/4P search (when host .so + PZ02 bin provided)', () async {
      final libPath = Platform.environment['POKEZERO_TEST_LIB'];
      final modelPath = Platform.environment['POKEZERO_TEST_MODEL'];
      final requireNative =
          Platform.environment['POKEZERO_REQUIRE_NATIVE'] == '1';
      final anySet = (libPath != null && libPath.isNotEmpty) ||
          (modelPath != null && modelPath.isNotEmpty);
      if (!requireNative && !anySet) {
        return;
      }
      if (libPath == null ||
          libPath.isEmpty ||
          modelPath == null ||
          modelPath.isEmpty ||
          !File(libPath).existsSync() ||
          !File(modelPath).existsSync()) {
        fail(
          'Native PokeZero test requested/configured but artifact missing: '
          'POKEZERO_TEST_LIB=$libPath, POKEZERO_TEST_MODEL=$modelPath',
        );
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
          // Also verify exact production default budget (4 worlds x 1024 sims = 4096),
          // multi-threaded bit-exact determinism, D=8 (>4 workers) deadlock freedom,
          // and Champion dispatcher path with native engine active (no silent fallback).
          if (playerCount == 4 && !g.isGameOver) {
            final fairProd = redactForPlayer(g, g.currentPlayerIndex, determinizeSeed: 999);
            final prodDecisionA = await PokeZeroEngine.instance.chooseMoveAsync(
              fairProd,
              pubSeed: 999,
            );
            final prodDecisionB = await PokeZeroEngine.instance.chooseMoveAsync(
              fairProd,
              pubSeed: 999,
            );
            expect(prodDecisionA, isNotNull);
            expect(prodDecisionB, isNotNull);
            expect(prodDecisionA!.action, equals(prodDecisionB!.action));
            expect(prodDecisionA.rootWinProbs, equals(prodDecisionB.rootWinProbs));
            expect(() => applyAction(fairProd, prodDecisionA.action!), returnsNormally);

            final d8Decision = await PokeZeroEngine.instance.chooseMoveAsync(
              fairProd,
              pubSeed: 1001,
              numWorlds: 8,
              totalSims: 256,
            );
            expect(d8Decision, isNotNull);
            expect(d8Decision!.action, isNotNull);

            final eliteSync = chooseAiMoveSync(
              g,
              difficulty: AiDifficulty.eliteFour,
            );
            final eliteAsync = await chooseAiMoveAsync(
              g,
              difficulty: AiDifficulty.eliteFour,
            );
            expect(eliteSync, isNotNull);
            expect(eliteAsync, equals(eliteSync));
            expect(() => applyAction(g, eliteAsync!), returnsNormally);

            final dispatched = await chooseAiMoveAsync(
              g,
              difficulty: AiDifficulty.champion,
            );
            expect(dispatched, isNotNull);
            expect(() => applyAction(g, dispatched!), returnsNormally);

            // Prove eliteFour (1x0) and champion (4x4096) actually dispatch distinct
            // native budgets (catching any regression that collapses the top two tiers).
            var probe = g;
            var foundBudgetSplit = false;
            for (var k = 0; k < 24 && !probe.isGameOver; k++) {
              final ps = publicDecisionSeed(probe);
              final fairP = redactForPlayer(
                probe,
                probe.currentPlayerIndex,
                determinizeSeed: ps ^ 0x5A5A5A5A,
              );
              final raw0 = await PokeZeroEngine.instance.chooseMoveAsync(
                fairP,
                pubSeed: ps,
                numWorlds: 1,
                totalSims: 0,
              );
              final rawDeep = await PokeZeroEngine.instance.chooseMoveAsync(
                fairP,
                pubSeed: ps,
                numWorlds: 4,
                totalSims: 4096,
              );
              if (raw0?.action != null &&
                  rawDeep?.action != null &&
                  raw0!.action != rawDeep!.action) {
                final dispElite = await chooseAiMoveAsync(
                  probe,
                  difficulty: AiDifficulty.eliteFour,
                );
                final dispChamp = await chooseAiMoveAsync(
                  probe,
                  difficulty: AiDifficulty.champion,
                );
                expect(dispElite, equals(raw0.action));
                expect(dispChamp, equals(rawDeep.action));
                expect(dispElite, isNot(equals(dispChamp)));
                foundBudgetSplit = true;
                break;
              }
              probe = applyAction(probe, raw0!.action!);
            }
            expect(
              foundBudgetSplit,
              isTrue,
              reason: 'Expected a 4P position where 1x0 and 4x4096 pick different moves',
            );
          }
        }
        // Verify new Turbo native engine symbols (pz_mobile_get_stats) actually execute
        // >1024 evaluations under 4x1024=4096 default budget (not silently clamped to 1024)
        // and hit the cross-turn/cross-world public NN cache on repeated search!
        final nativeLib = DynamicLibrary.open(libPath);
        final loadFile = nativeLib.lookupFunction<
            Pointer<Void> Function(Pointer<Utf8>),
            Pointer<Void> Function(Pointer<Utf8>)>('pz_mobile_load_file');
        final freeModel = nativeLib.lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)>('pz_mobile_free');
        final chooseNative = nativeLib.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Int32>, Uint64, Int32, Int32,
                Pointer<Int32>, Pointer<Float>),
            int Function(Pointer<Void>, Pointer<Int32>, int, int, int,
                Pointer<Int32>, Pointer<Float>)>('pz_mobile_choose_action');
        final getStats = nativeLib.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint64>),
            int Function(Pointer<Void>, Pointer<Uint64>)>('pz_mobile_get_stats');

        final pathPtr = modelPath.toNativeUtf8();
        final modelPtr = loadFile(pathPtr);
        calloc.free(pathPtr);
        expect(modelPtr, isNot(equals(nullptr)));
        final statePtr = calloc<Int32>(kPublicStateIntCount);
        final outActPtr = calloc<Int32>(8);
        final outWinPtr = calloc<Float>(4);
        final statsPtr = calloc<Uint64>(4);
        try {
          final gStat = createGame(
            cards: allCards,
            players: [
              for (var i = 0; i < 4; i++)
                PlayerSeed(id: 's$i', name: 'S$i', isAI: true),
            ],
            seed: 4242,
          );
          statePtr
              .asTypedList(kPublicStateIntCount)
              .setAll(0, packPublicState(gStat));
          // Verify Elite Four (1x0 pure neural policy) uses strictly 1 eval (zero search tree)!
          final rc0 = chooseNative(
            modelPtr,
            statePtr,
            4242,
            AiDifficulty.eliteFour.pokeZeroWorlds!,
            AiDifficulty.eliteFour.pokeZeroSims!,
            outActPtr,
            outWinPtr,
          );
          expect(rc0, equals(1));
          expect(getStats(modelPtr, statsPtr), equals(0));
          expect(statsPtr[0] + statsPtr[1], equals(1));

          final rc1 = chooseNative(
            modelPtr,
            statePtr,
            4242,
            PokeZeroEngine.defaultWorlds,
            PokeZeroEngine.defaultSims,
            outActPtr,
            outWinPtr,
          );
          expect(rc1, equals(1));
          expect(getStats(modelPtr, statsPtr), equals(0));
          final evals1 = statsPtr[0];
          final hits1 = statsPtr[1];
          // Must exceed the legacy 1024 sim clamp (even with exact early stopping, 4x1024 runs >2048 total).
          expect(evals1 + hits1, greaterThan(1500));

          // Second identical call must hit the persistent public NN cache cleanly!
          final rc2 = chooseNative(
            modelPtr,
            statePtr,
            4242,
            PokeZeroEngine.defaultWorlds,
            PokeZeroEngine.defaultSims,
            outActPtr,
            outWinPtr,
          );
          expect(rc2, equals(1));
          expect(getStats(modelPtr, statsPtr), equals(0));
          expect(statsPtr[1], greaterThan(hits1));
        } finally {
          freeModel(modelPtr);
          calloc.free(statePtr);
          calloc.free(outActPtr);
          calloc.free(outWinPtr);
          calloc.free(statsPtr);
        }

        // Verify clean dispose() ack handshake + re-initialization of native thread pool.
        await PokeZeroEngine.instance.dispose();
        expect(PokeZeroEngine.instance.isReady, isFalse);
        final reinitOk = await PokeZeroEngine.instance.initWithBytes(
          bytes,
          overrideLibPath: libPath,
        );
        expect(reinitOk, isTrue);
        expect(PokeZeroEngine.instance.isReady, isTrue);
        final gAfter = createGame(
          cards: allCards,
          players: [
            for (var i = 0; i < 2; i++)
              PlayerSeed(id: 'r$i', name: 'R$i', isAI: true),
          ],
          seed: 8888,
        );
        final postReinit = await PokeZeroEngine.instance.chooseMoveAsync(
          gAfter,
          pubSeed: 8888,
          numWorlds: 4,
          totalSims: 128,
        );
        expect(postReinit, isNotNull);
        expect(postReinit!.action, isNotNull);
      } finally {
        await PokeZeroEngine.instance.dispose();
        expect(PokeZeroEngine.instance.isReady, isFalse);
      }
    });
  });
}
