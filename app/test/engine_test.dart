import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/ai/ai.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';

List<PlayerSeed> _players(int n) => List<PlayerSeed>.generate(
      n,
      (i) => PlayerSeed(id: 'P$i', name: '训练家${i + 1}', isAI: i > 0),
    );

void main() {
  group('Card dataset validation', () {
    test('90 cards pass structural validation and stay synced with src/data/cards.ts', () {
      final res = validateDeck(allCards);
      expect(res.ok, isTrue, reason: res.errors.join('\n'));
      expect(allCards.length, equals(90));
      expect(cardById.length, equals(90));
      expect(cardByIndex(0).id, equals('bulbasaur-0'));

      // Verify validateDeck rejects mismatched evolution metadata.
      final broken = CardDef(
        index: 0,
        id: allCards[0].id,
        speciesId: allCards[0].speciesId,
        name: allCards[0].name,
        nameZh: allCards[0].nameZh,
        dexId: allCards[0].dexId,
        kind: allCards[0].kind,
        stage: allCards[0].stage,
        cost: allCards[0].cost,
        bonus: allCards[0].bonus,
        bonusAmount: allCards[0].bonusAmount,
        points: allCards[0].points,
        evolveCost: null,
        evolvesToSpeciesId: allCards[0].evolvesToSpeciesId,
      );
      expect(validateDeck([broken, ...allCards.skip(1)]).ok, isFalse);

      // Verify lib/data/cards.dart has not drifted from ../src/data/cards.ts.
      final tsFile = File('../src/data/cards.ts');
      expect(tsFile.existsSync(), isTrue);
      final tsMatch = RegExp(
        r'export const CARDS: Card\[\] = (\[[\s\S]*\]);',
      ).firstMatch(tsFile.readAsStringSync());
      expect(tsMatch, isNotNull);
      final raw = jsonDecode(tsMatch!.group(1)!) as List<dynamic>;
      expect(raw.length, equals(allCards.length));
      for (var i = 0; i < raw.length; i++) {
        final j = raw[i] as Map<String, dynamic>;
        final c = allCards[i];
        expect(c.id, equals(j['id']));
        expect(c.points, equals((j['points'] as num).toInt()));
        expect(c.bonus.key, equals(j['bonus']));
        expect(c.bonusAmount, equals((j['bonusAmount'] as num).toInt()));
        expect(c.evolvesToSpeciesId, equals(j['evolvesToSpeciesId']));
        final cost = j['cost'] as Map<String, dynamic>;
        for (final t in payableOrder) {
          expect(c.cost[t], equals((cost[t.key] as num?)?.toInt() ?? 0));
        }
      }
    });
  });

  group('Human discard and rule invariants', () {
    test('applyAction accepts non-canonical human discard choices', () {
      var g = createGame(players: _players(2), cards: allCards, seed: 42);
      // Give P0 10 tokens (3 red, 3 blue, 2 black, 1 pink, 1 master) and enter discard after taking 2 more.
      final p0 = g.players[0].copyWith(
        tokens: const TokenPool(red: 3, blue: 3, black: 2, pink: 1, master: 1),
      );
      g = g.copyWith(players: [p0, g.players[1]]);

      // Take yellow + pink -> 12 tokens -> awaitingDiscard == true (excess = 2).
      g = applyAction(g, const TakeThreeAction([BallColor.yellow, BallColor.pink]));
      expect(g.awaitingDiscard, isTrue);
      expect(g.players[0].tokens.total, equals(12));

      // Canonical discard would discard red/blue (largest piles).
      final canon = canonicalDiscard(g.players[0]);
      expect(canon.tokens.master, equals(0));

      // Human chooses a non-canonical valid discard: 1 master + 1 yellow.
      const customDiscard = DiscardAction(TokenPool(yellow: 1, master: 1));
      expect(customDiscard, isNot(equals(canon)));
      expect(isValidAction(g, customDiscard), isTrue);

      final g2 = applyAction(g, customDiscard);
      expect(g2.awaitingDiscard, isFalse);
      expect(g2.players[0].tokens.total, equals(10));
      expect(g2.players[0].tokens.master, equals(0));
      expect(g2.players[0].tokens.yellow, equals(0));
    });

    test('applyAction rejects invalid discards', () {
      var g = createGame(players: _players(2), cards: allCards, seed: 42);
      final p0 = g.players[0].copyWith(
        tokens: const TokenPool(red: 4, blue: 4, black: 3),
      );
      g = g.copyWith(players: [p0, g.players[1]], awaitingDiscard: true);

      // Too many discarded.
      expect(isValidAction(g, const DiscardAction(TokenPool(red: 2))), isFalse);
      // Negative discard.
      expect(
        isValidAction(g, const DiscardAction(TokenPool(red: 2, blue: -1))),
        isFalse,
      );
      // Exceeds held tokens of pink (0).
      expect(isValidAction(g, const DiscardAction(TokenPool(pink: 1))), isFalse);
    });

    test('rare/legendary require master ball and cannot be reserved', () {
      var g = createGame(players: _players(2), cards: allCards, seed: 9);
      final rare = g.decks[PileKey.rare]!.faceUp.first!;
      expect(rare.cost.master, greaterThanOrEqualTo(1));
      expect(isValidAction(g, ReserveAction.board(rare.id)), isFalse);

      // Even with huge bonuses, rare still requires actual master ball.
      final richNoMaster = g.players[0].copyWith(
        tokens: const TokenPool(red: 7, blue: 7, black: 7, pink: 7, yellow: 7),
      );
      expect(computePayment(richNoMaster, rare), isNull);

      final richWithMaster = richNoMaster.copyWith(
        tokens: richNoMaster.tokens.copyWith(master: 1),
      );
      final pay = computePayment(richWithMaster, rare);
      expect(pay, isNotNull);
      expect(pay!.masterSpent, greaterThanOrEqualTo(1));
    });

    test('tiebreak checks points -> evolved count -> total owned -> shared win', () {
      final base = createGame(players: _players(3), cards: allCards, seed: 1);
      final ptCard = allCards.firstWhere((c) => c.points == 5);
      final zeroCard = allCards.firstWhere((c) => c.points == 0 && c.stage == 1);

      // P0 and P1 both have 18+ points; P1 has more evolutions -> P1 wins.
      final p0 = refreshPlayerDerived(base.players[0].copyWith(
        purchased: [ptCard, ptCard, ptCard, ptCard],
        evolved: [zeroCard],
      ));
      final p1 = refreshPlayerDerived(base.players[1].copyWith(
        purchased: [ptCard, ptCard, ptCard, ptCard],
        evolved: [zeroCard, zeroCard],
      ));
      final p2 = base.players[2];
      final tied = base.copyWith(players: [p0, p1, p2], isGameOver: true);
      expect(gameWinners(tied).map((p) => p.id).toList(), equals(['P1']));

      // Equal evolutions and equal total owned -> shared win.
      final p0Tie = p0.copyWith(evolved: [zeroCard, zeroCard]);
      final shared = base.copyWith(players: [p0Tie, p1, p2], isGameOver: true);
      expect(gameWinners(shared).map((p) => p.id).toList(), equals(['P0', 'P1']));
    });
  });

  group('Fair information-set AI & self-play invariance', () {
    test('AI decisions are 100% invariant to hidden drawPile order and rngSeed', () async {
      // Advance a 4-player game 24 plies so decks and hands are non-trivial.
      var g = createGame(players: _players(4), cards: allCards, seed: 777);
      final rng = Mulberry32(777);
      for (var i = 0; i < 24 && !g.isGameOver; i++) {
        final m = greedyPolicy(legalMoves(g), g, rng);
        g = applyAction(g, m);
      }
      expect(g.isGameOver, isFalse);

      // Permute ALL hidden drawPiles and mutate rngSeed drastically.
      final permRng = Mulberry32(999999);
      final permutedDecks = <PileKey, DeckState>{};
      for (final k in allPiles) {
        final d = g.decks[k]!;
        final shuffled = permRng.shuffleInPlace(List<CardDef>.of(d.drawPile));
        permutedDecks[k] = d.copyWith(drawPile: shuffled);
      }
      final mutated = g.copyWith(decks: permutedDecks, rngSeed: 123456789);

      for (final diff in AiDifficulty.values) {
        final a1 = chooseAiMoveSync(g, difficulty: diff, timeBudgetMs: 0);
        final a2 = chooseAiMoveSync(mutated, difficulty: diff, timeBudgetMs: 0);
        expect(
          a1,
          equals(a2),
          reason: 'AI ($diff) peeked at hidden drawPile or rngSeed!',
        );
      }

      // Async Isolate path also matches identically (including with swapped opponent blind reserves).
      final asyncA1 = await chooseAiMoveAsync(
        g,
        difficulty: AiDifficulty.trainer,
        timeBudgetMs: 0,
      );
      final asyncA2 = await chooseAiMoveAsync(
        mutated,
        difficulty: AiDifficulty.trainer,
        timeBudgetMs: 0,
      );
      expect(asyncA1, equals(asyncA2));
      expect(
        asyncA1,
        equals(chooseAiMoveSync(g, difficulty: AiDifficulty.trainer, timeBudgetMs: 0)),
      );
    });

    test('redactForPlayer and Isolate AI are invariant when swapping opponent blind reserves', () async {
      var g = createGame(players: _players(2), cards: allCards, seed: 15);
      // P0 blind-reserves two tier-1 cards; P1 takes tokens between turns.
      g = applyAction(g, const ReserveAction.deck(1));
      g = applyAction(g, const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.black]));
      g = applyAction(g, const ReserveAction.deck(1));
      // Now it is P1's turn; P0 holds 2 blind-reserved tier-1 cards.
      expect(g.currentPlayerIndex, equals(1));
      expect(g.players[0].blindReservedIds.length, equals(2));

      // Swap P0's two blind-reserved cards in hand and reverse tier-1 drawPile.
      final p0 = g.players[0];
      final swappedP0 = p0.copyWith(reserved: [p0.reserved[1], p0.reserved[0]]);
      final reversedT1 = g.decks[PileKey.tier1]!.drawPile.reversed.toList();
      final swapped = g.copyWith(
        players: [swappedP0, g.players[1]],
        decks: {
          ...g.decks,
          PileKey.tier1: g.decks[PileKey.tier1]!.copyWith(drawPile: reversedT1),
        },
      );

      final r1 = redactForPlayer(g, 1, determinizeSeed: 12345);
      final r2 = redactForPlayer(swapped, 1, determinizeSeed: 12345);
      expect(r1.players[0].blindReservedIds.length, equals(2));
      expect(r2.players[0].blindReservedIds.length, equals(2));
      expect(r1.players[0].reserved.map((c) => c.id),
          equals(r2.players[0].reserved.map((c) => c.id)));

      final m1 = await chooseAiMoveAsync(
        g,
        difficulty: AiDifficulty.trainer,
        timeBudgetMs: 0,
      );
      final m2 = await chooseAiMoveAsync(
        swapped,
        difficulty: AiDifficulty.trainer,
        timeBudgetMs: 0,
      );
      expect(m1, equals(m2));
      expect(
        m1,
        equals(chooseAiMoveSync(g, difficulty: AiDifficulty.trainer, timeBudgetMs: 0)),
      );
    });

    test('100 fair heuristic self-play games hold token & card conservation with 0 stalemates', () {
      final policy = createHeuristicPolicy();
      var stalemates = 0;
      var evolutions = 0;
      for (var i = 0; i < 100; i++) {
        final n = 2 + (i % 3);
        var g = createGame(players: _players(n), cards: allCards, seed: 500 + i);
        final expectedTokens = colorSupplyForPlayers(n) * 5 + masterSupply;

        var guard = 0;
        while (!g.isGameOver && guard++ < 600) {
          final pubSeed = (g.turnNumber * 0x9E3779B1 ^ i) & 0xFFFFFFFF;
          final fair = redactForPlayer(
            g,
            g.currentPlayerIndex,
            determinizeSeed: pubSeed ^ 0x5A5A5A5A,
          );
          final moves = legalMoves(fair);
          final action = moves.isEmpty
              ? null
              : policy(moves, fair, Mulberry32(pubSeed));
          if (action == null) {
            g = passTurn(g);
          } else {
            if (action is EvolveAction) evolutions++;
            g = applyAction(g, action);
          }
          expect(totalTokensInPlay(g), equals(expectedTokens));
          expect(totalCardsInPlay(g), equals(90));
        }
        expect(g.isGameOver, isTrue);
        expect(g.winnerId, isNotNull);
        if (g.players.every((p) => p.points < winThreshold)) {
          stalemates++;
        }
      }
      expect(stalemates, equals(0));
      expect(evolutions, greaterThan(50));
    });
  });
}
