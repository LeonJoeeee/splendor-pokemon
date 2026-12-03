import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/ai/ai.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';

List<PlayerSeed> _seeds(int n) => List<PlayerSeed>.generate(
      n,
      (i) => PlayerSeed(id: 'P$i', name: 'AI_$i', isAI: true),
    );

void main() {
  group('Upgraded Trainer & Master AI tactical behavior', () {
    test('finds 1-turn lethal Buy + Free Evolve combo (16 -> 18) to win immediately', () {
      var state = createGame(players: _seeds(2), cards: allCards, seed: 42);

      // Pick a 0-pt Stage-1 Pokémon that evolves into a >=2-pt Stage-2 Pokémon,
      // requiring e.g. 3 bonuses of one color `reqColor`!
      CardDef? basePoke;
      CardDef? evoTarget;
      BallColor? reqColor;
      for (final c in allCards) {
        if (c.stage != 1 || c.points != 0 || !c.canEvolve) continue;
        final evo = allCards.where(
          (e) =>
              e.kind == CardKind.normal &&
              e.speciesId == c.evolvesToSpeciesId &&
              e.points >= 2,
        );
        if (evo.isEmpty) continue;
        final col = colorOrder.firstWhere((k) => c.evolveCost![k] > 0);
        if (c.evolveCost![col] == c.evolveCost!.total) {
          basePoke = c;
          evoTarget = evo.first;
          reqColor = col;
          break;
        }
      }
      expect(basePoke, isNotNull);
      expect(evoTarget, isNotNull);
      final needColor = reqColor!;
      final evoGain = evoTarget!.points - basePoke!.points; // >= 2!
      expect(evoGain, greaterThanOrEqualTo(2));

      // Cheap 0-pt card providing +1 `needColor` bonus (unlocks evolution!).
      final unlocker = allCards.firstWhere(
        (c) =>
            c.stage == 1 &&
            c.points == 0 &&
            c.bonus == needColor &&
            c.id != basePoke!.id,
      );
      // Tempting 1-pt distractor card (wrong bonus color -> only reaches 17pt and loses!).
      final distractor = allCards.firstWhere(
        (c) =>
            c.stage == 1 &&
            c.points == 1 &&
            c.bonus != needColor &&
            c.id != basePoke!.id,
      );

      // Give P1 `basePoke` + (evoReq - 1) cards of `needColor` bonus + high-point non-`needColor` fillers
      // so P1 sits at `18 - evoGain` (e.g., 16 pts) with `evoReq - 1` bonuses of `needColor`.
      final evoReq = basePoke.evolveCost![needColor];
      final owned = <CardDef>[basePoke];
      final usedIds = <String>{
        basePoke.id,
        evoTarget.id,
        unlocker.id,
        distractor.id,
      };
      var curNeedBonuses = basePoke.bonus == needColor ? basePoke.bonusAmount : 0;
      for (final c in allCards) {
        if (curNeedBonuses >= evoReq - 1) break;
        if (usedIds.contains(c.id)) continue;
        if (c.bonus == needColor && c.bonusAmount == 1 && c.points <= 2) {
          owned.add(c);
          usedIds.add(c.id);
          curNeedBonuses += 1;
        }
      }
      expect(curNeedBonuses, equals(evoReq - 1));

      final targetStartPts = winThreshold - evoGain; // 16 pts
      var remPts = targetStartPts - owned.fold<int>(0, (s, c) => s + c.points);
      for (final c in allCards) {
        if (remPts <= 0) break;
        if (usedIds.contains(c.id) || c.bonus == needColor) continue;
        if (c.points > 0 && c.points <= remPts) {
          owned.add(c);
          usedIds.add(c.id);
          remPts -= c.points;
        }
      }
      expect(remPts, equals(0));

      // Compute exact minimum tokens so P1 can afford `unlocker` AND `distractor`,
      // but CANNOT afford `evoTarget` directly!
      final baseP1 = refreshPlayerDerived(state.players[1].copyWith(purchased: owned));
      int needTok(CardDef c, BallColor col) {
        final d = c.cost.ofColor(col) - baseP1.bonuses[col];
        return d > 0 ? d : 0;
      }

      final p1Tokens = TokenPool(
        red: needTok(unlocker, BallColor.red) > needTok(distractor, BallColor.red)
            ? needTok(unlocker, BallColor.red)
            : needTok(distractor, BallColor.red),
        blue: needTok(unlocker, BallColor.blue) > needTok(distractor, BallColor.blue)
            ? needTok(unlocker, BallColor.blue)
            : needTok(distractor, BallColor.blue),
        black: needTok(unlocker, BallColor.black) > needTok(distractor, BallColor.black)
            ? needTok(unlocker, BallColor.black)
            : needTok(distractor, BallColor.black),
        pink: needTok(unlocker, BallColor.pink) > needTok(distractor, BallColor.pink)
            ? needTok(unlocker, BallColor.pink)
            : needTok(distractor, BallColor.pink),
        yellow: needTok(unlocker, BallColor.yellow) > needTok(distractor, BallColor.yellow)
            ? needTok(unlocker, BallColor.yellow)
            : needTok(distractor, BallColor.yellow),
      );
      final p1 = baseP1.copyWith(tokens: p1Tokens);
      expect(p1.points, equals(targetStartPts));
      expect(p1.bonuses[needColor], equals(evoReq - 1));
      expect(canAfford(p1, unlocker), isTrue);
      expect(canAfford(p1, distractor), isTrue);
      expect(
        canAfford(p1, evoTarget),
        isFalse,
        reason: 'P1 must NOT be able to buy evoTarget directly; only Buy+Evolve wins!',
      );

      // P0 sits at 17 points with 1 evolved card (wins tiebreak if P1 only buys distractor -> 17pt!).
      final p0Owned = <CardDef>[];
      var p0Rem = winThreshold - 1;
      CardDef? evoBadge;
      for (final c in allCards.reversed) {
        if (usedIds.contains(c.id)) continue;
        if (evoBadge == null) {
          evoBadge = c;
          usedIds.add(c.id);
          continue;
        }
        if (p0Rem <= 0) break;
        if (c.points > 0 && c.points <= p0Rem) {
          p0Owned.add(c);
          usedIds.add(c.id);
          p0Rem -= c.points;
        }
      }
      final p0 = refreshPlayerDerived(
        state.players[0].copyWith(
          purchased: p0Owned,
          evolved: [evoBadge!],
        ),
      );
      expect(p0.points, equals(winThreshold - 1));

      final decks = Map<PileKey, DeckState>.of(state.decks);
      decks[PileKey.tier1] = DeckState(
        key: PileKey.tier1,
        faceUp: [unlocker, distractor, null, null],
        drawPile: const [],
      );
      decks[PileKey.tier2] = DeckState(
        key: PileKey.tier2,
        faceUp: [evoTarget, null, null, null],
        drawPile: const [],
      );
      decks[PileKey.tier3] = const DeckState(
        key: PileKey.tier3,
        faceUp: [null, null, null, null],
        drawPile: [],
      );
      decks[PileKey.rare] = const DeckState(
        key: PileKey.rare,
        faceUp: [null],
        drawPile: [],
      );
      decks[PileKey.legendary] = const DeckState(
        key: PileKey.legendary,
        faceUp: [null],
        drawPile: [],
      );

      state = state.copyWith(
        players: [p0, p1],
        decks: decks,
        currentPlayerIndex: 1,
        roundStartIndex: 0,
        endTriggeredByPlayerIndex: null,
      );

      for (final diff in [AiDifficulty.trainer, AiDifficulty.master]) {
        final act = chooseAiMoveSync(state, difficulty: diff, timeBudgetMs: 0);
        expect(act, isA<BuyAction>());
        final buy = act as BuyAction;
        expect(
          buy.cardId,
          equals(unlocker.id),
          reason: '$diff must buy the 0-pt unlocker to trigger lethal free evolution!',
        );
        expect(buy.fromReserved, isFalse);
        final afterBuy = applyAction(state, buy);
        expect(afterBuy.awaitingEvolve, isTrue);

        final evo = chooseAiMoveSync(afterBuy, difficulty: diff, timeBudgetMs: 0);
        expect(
          evo,
          equals(EvolveAction(fromCardId: basePoke.id, toCardId: evoTarget.id)),
        );
        final finished = applyAction(afterBuy, evo!);
        expect(finished.isGameOver, isTrue);
        expect(gameWinners(finished).map((w) => w.id).toList(), equals(['P1']));
      }
    });

    test('Master reserves board card to block opponent immediate 18-point win in 2p', () {
      var state = createGame(players: _seeds(2), cards: allCards, seed: 101);

      final lethalCard = allCards.firstWhere(
        (c) => c.kind == CardKind.normal && c.points == 5,
      );
      final cheapZero = allCards.firstWhere(
        (c) => c.kind == CardKind.normal && c.points == 0 && c.stage == 1,
      );

      // P1 has 14 pts and exact tokens to buy lethalCard (5pt -> 19pt win!) on next turn!
      final p1Owned = <CardDef>[];
      var rem = 14;
      for (final c in allCards) {
        if (rem <= 0) break;
        if (c.id == lethalCard.id || c.id == cheapZero.id) continue;
        if (c.points > 0 && c.points <= rem) {
          p1Owned.add(c);
          rem -= c.points;
        }
      }
      final p1 = refreshPlayerDerived(
        state.players[1].copyWith(
          purchased: p1Owned,
          tokens: lethalCard.cost,
        ),
      );
      expect(canAfford(p1, lethalCard), isTrue);
      expect(p1.points + lethalCard.points, greaterThanOrEqualTo(winThreshold));

      // P0 has 13 pts and cannot afford lethalCard, only cheapZero (0pt).
      // If P0 buys cheapZero or takes tokens, P1 immediately buys lethalCard and wins on turn end!
      // If P0 reserves lethalCard, P1 cannot win and P0 stays alive!
      final usedIds = {lethalCard.id, cheapZero.id, ...p1Owned.map((c) => c.id)};
      final p0Owned = <CardDef>[];
      var rem0 = 13;
      for (final c in allCards.reversed) {
        if (rem0 <= 0) break;
        if (usedIds.contains(c.id)) continue;
        if (c.points > 0 && c.points <= rem0) {
          p0Owned.add(c);
          usedIds.add(c.id);
          rem0 -= c.points;
        }
      }
      final p0 = refreshPlayerDerived(
        state.players[0].copyWith(
          purchased: p0Owned,
          tokens: cheapZero.cost,
        ),
      );
      expect(canAfford(p0, lethalCard), isFalse);
      expect(canAfford(p0, cheapZero), isTrue);

      final decks = Map<PileKey, DeckState>.of(state.decks);
      decks[PileKey.tier1] = DeckState(
        key: PileKey.tier1,
        faceUp: [cheapZero, null, null, null],
        drawPile: const [],
      );
      decks[PileKey.tier2] = const DeckState(
        key: PileKey.tier2,
        faceUp: [null, null, null, null],
        drawPile: [],
      );
      decks[PileKey.tier3] = DeckState(
        key: PileKey.tier3,
        faceUp: [lethalCard, null, null, null],
        drawPile: const [],
      );
      decks[PileKey.rare] = const DeckState(
        key: PileKey.rare,
        faceUp: [null],
        drawPile: [],
      );
      decks[PileKey.legendary] = const DeckState(
        key: PileKey.legendary,
        faceUp: [null],
        drawPile: [],
      );

      state = state.copyWith(
        players: [p0, p1],
        decks: decks,
        currentPlayerIndex: 0,
        roundStartIndex: 0,
      );

      final act = chooseAiMoveSync(
        state,
        difficulty: AiDifficulty.master,
        timeBudgetMs: 0,
      );
      expect(
        act,
        equals(ReserveAction.board(lethalCard.id)),
        reason: 'Master must reserve the opponent\'s 5-pt winning card to block lethal!',
      );
    });

    test('chooseSmartDiscard preserves needed target colors and Master Balls', () {
      var state = createGame(players: _seeds(2), cards: allCards, seed: 55);
      // Reserve a card that needs heavy red (cost red:5..7) and zero yellow.
      final redHeavy = allCards.firstWhere(
        (c) => c.cost.red >= 5 && c.cost.yellow == 0 && c.points >= 3,
      );
      final p0 = state.players[0].copyWith(
        reserved: [redHeavy],
        // 12 tokens total -> must discard 2.
        // Red (4) is critically needed for redHeavy; master (2) must be preserved;
        // yellow (2) is unused for redHeavy!
        tokens: const TokenPool(
          red: 4,
          blue: 2,
          black: 2,
          pink: 0,
          yellow: 2,
          master: 2,
        ),
      );
      // Clear board so only reserved redHeavy drives color demand cleanly.
      final emptyDecks = <PileKey, DeckState>{
        for (final k in allPiles)
          k: DeckState(
            key: k,
            faceUp: List<CardDef?>.filled(k == PileKey.rare || k == PileKey.legendary ? 1 : 4, null),
            drawPile: const [],
          ),
      };
      state = state.copyWith(
        players: [p0, state.players[1]],
        decks: emptyDecks,
        awaitingDiscard: true,
        currentPlayerIndex: 0,
      );

      final disc = chooseAiMoveSync(
        state,
        difficulty: AiDifficulty.master,
        timeBudgetMs: 0,
      );
      expect(disc, isA<DiscardAction>());
      final pool = (disc as DiscardAction).tokens;
      expect(pool.total, equals(2));
      expect(pool.master, equals(0), reason: 'Never discard Master Balls when colored balls exist');
      expect(pool.red, equals(0), reason: 'Protect critically needed Red tokens');
      expect(isValidAction(state, disc), isTrue);
    });

    test('all tiers (casual/trainer/master) are strictly invariant to hidden drawPile, rngSeed & blind reserves', () async {
      var g = createGame(players: _seeds(3), cards: allCards, seed: 888);
      // Advance 12 plies including an opponent blind reserve.
      g = applyAction(g, const ReserveAction.deck(2));
      final rng = Mulberry32(888);
      for (var i = 0; i < 11 && !g.isGameOver; i++) {
        g = applyAction(g, greedyPolicy(legalMoves(g), g, rng));
      }
      // Ensure acting player is NOT P0 (who holds the blind reserve).
      while (g.currentPlayerIndex == 0 && !g.isGameOver) {
        g = applyAction(g, greedyPolicy(legalMoves(g), g, rng));
      }
      expect(g.players[0].blindReservedIds, isNotEmpty);

      // Build heavily mutated hidden-state twin: swap P0's blind reserve with top of stage2 drawPile,
      // reverse all 5 drawPiles, and replace rngSeed.
      final p0 = g.players[0];
      final blindId = p0.blindReservedIds.first;
      final blindSlot = p0.reserved.indexWhere((c) => c.id == blindId);
      final origBlind = p0.reserved[blindSlot];
      final pile = origBlind.pileKey;
      final dPile = List<CardDef>.of(g.decks[pile]!.drawPile);
      final swapCard = dPile.removeLast();
      dPile.add(origBlind);

      final mutDecks = <PileKey, DeckState>{};
      for (final k in allPiles) {
        final list = k == pile ? dPile : List<CardDef>.of(g.decks[k]!.drawPile);
        mutDecks[k] = g.decks[k]!.copyWith(drawPile: list.reversed.toList());
      }
      final mutRes = List<CardDef>.of(p0.reserved)..[blindSlot] = swapCard;
      final mutBlind = (Set<String>.of(p0.blindReservedIds)..remove(blindId))
        ..add(swapCard.id);
      final mutPlayers = List<PlayerState>.of(g.players)
        ..[0] = p0.copyWith(reserved: mutRes, blindReservedIds: mutBlind);
      final mutated = g.copyWith(
        players: mutPlayers,
        decks: mutDecks,
        rngSeed: 0xDEADBEEF,
      );

      for (final diff in AiDifficulty.values) {
        final sync1 = chooseAiMoveSync(g, difficulty: diff, timeBudgetMs: 0);
        final sync2 =
            chooseAiMoveSync(mutated, difficulty: diff, timeBudgetMs: 0);
        expect(sync1, isNotNull);
        expect(
          sync1,
          equals(sync2),
          reason: '$diff sync AI leaked hidden state!',
        );

        final async1 =
            await chooseAiMoveAsync(g, difficulty: diff, timeBudgetMs: 0);
        final async2 =
            await chooseAiMoveAsync(mutated, difficulty: diff, timeBudgetMs: 0);
        expect(async1, equals(sync1));
        expect(async2, equals(sync2));
      }
    });

    test('instant-win shortcut never trusts phantom refilled cards (seed 220 turn 56 regression)', () {
      var s = createGame(players: _seeds(2), cards: allCards, seed: 220);
      final rng = Mulberry32(220);
      while (!s.isGameOver && s.turnNumber < 56) {
        s = applyAction(s, greedyPolicy(legalMoves(s), s, rng));
      }
      expect(s.isGameOver, isFalse);

      // On seed 220 turn 56, buying poliwrath-73 wins cleanly on known board cards,
      // whereas pidgeotto-45 only looked winning via a phantom determinized refill!
      for (final diff in [AiDifficulty.trainer, AiDifficulty.master]) {
        final act = chooseAiMoveSync(s, difficulty: diff, timeBudgetMs: 0);
        expect(act, isA<BuyAction>());
        final afterBuy = applyAction(s, act!);
        var end = afterBuy;
        if (!end.isGameOver && end.awaitingEvolve) {
          final evo = chooseAiMoveSync(end, difficulty: diff, timeBudgetMs: 0);
          end = applyAction(end, evo!);
        }
        expect(end.isGameOver, isTrue);
        expect(
          gameWinners(end).map((w) => w.id).toList(),
          equals([s.currentPlayer.id]),
          reason: '$diff must pick the real winning line instead of a phantom refill!',
        );
      }
    });

    test('multi-player multi-seed self-play across Casual, Trainer, and Master finishes cleanly with conservation', () {
      final diffs = [
        AiDifficulty.trainer,
        AiDifficulty.master,
        AiDifficulty.casual,
      ];
      // 12 diverse games spanning 2p/3p/4p exercising production Trainer & Master entrypoints.
      for (var gIdx = 0; gIdx < 12; gIdx++) {
        final n = 2 + (gIdx % 3);
        var g = createGame(players: _seeds(n), cards: allCards, seed: 300 + gIdx * 17);
        final initTokens = g.tokenPool.total;
        var guard = 0;
        while (!g.isGameOver && guard++ < 500) {
          final diff = gIdx < 6
              ? AiDifficulty.trainer
              : diffs[(g.currentPlayerIndex + gIdx) % diffs.length];
          final act = chooseAiMoveSync(
            g,
            difficulty: diff,
            timeBudgetMs: diff == AiDifficulty.master ? 60 : 25,
          );
          expect(act, isNotNull);
          expect(isValidAction(g, act!), isTrue);
          g = applyAction(g, act);

          expect(totalTokensInPlay(g), equals(initTokens));
          expect(totalCardsInPlay(g), equals(90));
        }
        expect(g.isGameOver, isTrue);
        expect(
          g.players.any((p) => p.points >= winThreshold),
          isTrue,
          reason: 'game #$gIdx (${n}p) ended in stalemate',
        );
      }
    });
  });
}
