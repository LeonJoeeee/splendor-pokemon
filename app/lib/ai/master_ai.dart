// Fair Information-Set Monte Carlo (ISMC) AI for Splendor: Pokémon.
// Powers both `Trainer` (light ISMC) and `Master` (full ISMC + CRN) tiers.
//
// Fairness guarantee:
// - Accepts only an already-redacted `fairState` (never real drawPiles or rngSeed).
// - Each rollout re-samples hidden drawPiles & opponents' blind reserves strictly
//   from the publicly deducible unseen card multiset via `redactForPlayer`, using
//   Common Random Numbers (CRN) across root candidates to slash Monte Carlo variance.
//
// Tactical capabilities:
// - Instant sole-win detection (including same-turn Buy -> Free Evolve combos)
// - Smart non-canonical discard preserving target card colors & Master Balls
// - Guaranteed candidate coverage for lethal-blocking board reserves & own evo targets
// - Runs off the UI thread inside a background Dart Isolate within mobile time budgets.
import 'dart:math' as math;

import '../engine/engine.dart';
import 'heuristic.dart';

int _effectiveDeficit(PlayerState p, CardDef c) {
  var freeM = p.tokens.master - c.cost.master;
  var miss = freeM < 0 ? -freeM : 0;
  if (freeM < 0) freeM = 0;

  for (final col in colorOrder) {
    final need = c.cost.ofColor(col) - p.bonuses[col];
    if (need <= 0) continue;
    final short = need - p.tokens.ofColor(col);
    if (short > 0) {
      final cov = short < freeM ? short : freeM;
      freeM -= cov;
      miss += short - cov;
    }
  }
  return miss;
}

/// Computes color demand weights for [player] based on owned Pokémon evolution
/// requirements and near-affordable visible/reserved target cards.
List<double> _colorDemand(
  GameState state,
  PlayerState player,
  Set<String>? knownBoardIds,
) {
  final demand = List<double>.filled(5, 0.05);

  for (final owned in player.purchased) {
    if (!owned.canEvolve) continue;
    final evo = owned.evolveCost!;
    for (var i = 0; i < 5; i++) {
      final c = colorOrder[i];
      final missingBonus = evo[c] - player.bonuses[c];
      if (missingBonus > 0) {
        demand[i] += 1.4 / missingBonus;
      }
    }
  }

  void addCardDemand(CardDef c, bool isRes) {
    final d = _effectiveDeficit(player, c);
    if (d > 4) return;
    final w = (c.points * 1.5 + c.bonusAmount + (isRes ? 0.8 : 0.0)) / (d + 1.0);
    for (var i = 0; i < 5; i++) {
      final col = colorOrder[i];
      final need = c.cost.ofColor(col) - player.bonuses[col];
      final gap = need - player.tokens.ofColor(col);
      if (gap > 0) {
        demand[i] += w * (gap <= 2 ? 0.8 : 0.4);
      } else if (need > 0) {
        // Still protect tokens actively allocated toward a target card!
        demand[i] += w * 0.65;
      }
    }
  }

  for (final pile in allPiles) {
    for (final c in state.decks[pile]!.faceUp) {
      if (c != null && (knownBoardIds == null || knownBoardIds.contains(c.id))) {
        addCardDemand(c, false);
      }
    }
  }
  for (final c in player.reserved) {
    addCardDemand(c, true);
  }
  return demand;
}

/// Smart non-canonical discard picker: drops excess tokens with lowest demand
/// for our target cards & evolution requirements, preserving Master Balls.
DiscardAction chooseSmartDiscard(
  GameState state,
  int myIdx,
  Set<String>? knownBoardIds,
) {
  final me = state.players[myIdx];
  final excess = me.tokens.total - handLimit;
  if (excess <= 0) return const DiscardAction(TokenPool.zero);

  final demand = _colorDemand(state, me, knownBoardIds);
  var discard = TokenPool.zero;

  for (var step = 0; step < excess; step++) {
    PayableToken? worstToken;
    var lowestKeep = double.infinity;

    for (var i = 0; i < 5; i++) {
      final c = colorOrder[i];
      final t = PayableToken.fromBallColor(c);
      final rem = me.tokens[t] - discard[t];
      if (rem <= 0) continue;
      final keep = demand[i] - (rem > 2 ? (rem - 2) * 0.35 : 0.0);
      if (keep < lowestKeep) {
        lowestKeep = keep;
        worstToken = t;
      }
    }
    worstToken ??= PayableToken.master;
    discard = discard.addToken(worstToken, 1);
  }
  return DiscardAction(discard);
}

/// Fast, evolution-aware playout policy used inside ISMC rollouts (~0.04ms/move).
/// Evaluates same-turn Buy -> Free Evolve unlocks, smart discards, and exact
/// color-deficit token selection without enumerating all legal moves.
GameAction? _fastPlayoutMove(GameState state, Mulberry32 rng) {
  final idx = state.currentPlayerIndex;
  final me = state.players[idx];
  final maxAny =
      state.players.fold<int>(0, (m, p) => p.points > m ? p.points : m);
  final endgame = maxAny >= winThreshold - 4;
  final decay = math.max(0.22, 1.0 - me.points / winThreshold);

  if (state.awaitingDiscard) {
    return chooseSmartDiscard(state, idx, null);
  }

  if (state.awaitingEvolve) {
    final evos = legalEvolutions(state, me);
    if (evos.isEmpty) return const EndTurnAction();
    var best = evos.first;
    var bestGain = -999;
    for (final e in evos) {
      final from = me.purchased.firstWhere((c) => c.id == e.fromCardId);
      CardDef? to;
      for (final k in tierPiles) {
        for (final c in state.decks[k]!.faceUp) {
          if (c?.id == e.toCardId) to = c;
        }
      }
      to ??= me.reserved.firstWhere((c) => c.id == e.toCardId);
      final gain = (to.points - from.points) * 10 + to.bonusAmount * 2;
      if (gain > bestGain) {
        bestGain = gain;
        best = e;
      }
    }
    return best;
  }

  // Index visible species on board (and reserved) for immediate evolution-unlock detection.
  final visibleSpeciesPoints = <String, int>{};
  for (final k in tierPiles) {
    for (final c in state.decks[k]!.faceUp) {
      if (c != null) {
        final prev = visibleSpeciesPoints[c.speciesId];
        if (prev == null || c.points > prev) {
          visibleSpeciesPoints[c.speciesId] = c.points;
        }
      }
    }
  }
  if (state.config.evolveFromReserved) {
    for (final c in me.reserved) {
      final prev = visibleSpeciesPoints[c.speciesId];
      if (prev == null || c.points > prev) {
        visibleSpeciesPoints[c.speciesId] = c.points;
      }
    }
  }

  // 1. Check all affordable buys (seeing same-turn Buy -> Free Evolve gain!).
  BuyAction? bestBuy;
  var bestBuyScore = double.negativeInfinity;

  void considerBuy(CardDef card, bool fromRes) {
    if (!canAfford(me, card)) return;
    var instantEvoPts = 0;

    if (card.canEvolve) {
      final ev = card.evolveCost!;
      var ok = true;
      for (final col in colorOrder) {
        final b = me.bonuses[col] + (card.bonus == col ? card.bonusAmount : 0);
        if (b < ev[col]) {
          ok = false;
          break;
        }
      }
      if (ok) {
        final tp = visibleSpeciesPoints[card.evolvesToSpeciesId!];
        if (tp != null && tp - card.points > instantEvoPts) {
          instantEvoPts = tp - card.points;
        }
      }
    }

    var evoProgress = 0.0;
    for (final owned in me.purchased) {
      if (!owned.canEvolve) continue;
      final ev = owned.evolveCost!;
      final gap = ev[card.bonus] - me.bonuses[card.bonus];
      if (gap <= 0) continue;
      final visPts = visibleSpeciesPoints[owned.evolvesToSpeciesId!];
      if (gap <= card.bonusAmount) {
        var allMet = true;
        for (final col in colorOrder) {
          final b =
              me.bonuses[col] + (card.bonus == col ? card.bonusAmount : 0);
          if (b < ev[col]) {
            allMet = false;
            break;
          }
        }
        if (allMet && visPts != null) {
          final gain = visPts - owned.points;
          if (gain > instantEvoPts) instantEvoPts = gain;
        } else if (allMet) {
          evoProgress += 3.0 * decay;
        }
      } else {
        evoProgress +=
            (visPts != null ? 1.8 : 0.9) * card.bonusAmount / gap * decay;
      }
    }

    final totalPtsGain = card.points + instantEvoPts;
    var sc = totalPtsGain * (endgame ? 13.0 : 5.4) +
        card.bonusAmount * 3.0 * decay +
        evoProgress -
        card.cost.total * 0.12;
    if (me.points + totalPtsGain >= winThreshold) {
      sc += 200.0 + totalPtsGain * 10.0;
    }
    if (card.canEvolve) sc += 0.65 * decay;
    if (fromRes) sc += 0.35;
    sc += rng.next() * 0.05;

    if (sc > bestBuyScore) {
      bestBuyScore = sc;
      bestBuy = BuyAction(cardId: card.id, fromReserved: fromRes);
    }
  }

  for (final k in allPiles) {
    for (final c in state.decks[k]!.faceUp) {
      if (c != null) considerBuy(c, false);
    }
  }
  for (final c in me.reserved) {
    considerBuy(c, true);
  }
  if (bestBuy != null) return bestBuy;

  // 2. Score exact color deficits across visible & reserved target cards.
  final needScore = List<double>.filled(5, 0.05);
  void scoreTarget(CardDef c, bool isRes) {
    final miss = _effectiveDeficit(me, c);
    if (miss <= 0 || miss > 5) return;
    final w = (c.points * (endgame ? 3.8 : 1.65) +
            c.bonusAmount * 1.55 * decay +
            (isRes ? 0.5 : 0.0)) /
        (miss + 0.45);
    for (var i = 0; i < 5; i++) {
      final col = colorOrder[i];
      final gap = c.cost.ofColor(col) - me.bonuses[col] - me.tokens.ofColor(col);
      if (gap > 0) needScore[i] += w * (gap >= 2 ? 1.28 : 1.0);
    }
  }

  for (final k in allPiles) {
    for (final c in state.decks[k]!.faceUp) {
      if (c != null) scoreTarget(c, false);
    }
  }
  for (final c in me.reserved) {
    scoreTarget(c, true);
  }

  final avail = <int>[];
  for (var i = 0; i < 5; i++) {
    if (state.tokenPool.ofColor(colorOrder[i]) > 0) avail.add(i);
  }
  avail.sort((a, b) => (needScore[b] + rng.next() * 0.02)
      .compareTo(needScore[a] + rng.next() * 0.02));

  GameAction? bestTake;
  var bestTakeScore = -1.0;

  if (avail.isNotEmpty) {
    final takeCount = math.min(3, avail.length);
    final cols = [for (var i = 0; i < takeCount; i++) colorOrder[avail[i]]];
    var sc = 0.0;
    for (var i = 0; i < takeCount; i++) {
      sc += needScore[avail[i]] + 0.45;
    }
    bestTake = TakeThreeAction(cols);
    bestTakeScore = sc;
  }

  for (var i = 0; i < 5; i++) {
    final c = colorOrder[i];
    if (state.tokenPool.ofColor(c) >= takeTwoMinPile) {
      final sc = needScore[i] * 1.9 + 0.75;
      if (sc > bestTakeScore) {
        bestTakeScore = sc;
        bestTake = TakeTwoAction(c);
      }
    }
  }

  if (bestTake != null) return bestTake;
  final moves = legalMoves(state);
  return moves.isEmpty ? null : moves[rng.nextInt(moves.length)];
}

double _runPlayout(GameState start, int myIdx, int seed, {int maxPlies = 260}) {
  final rng = Mulberry32(seed);
  var st = start;
  var plies = 0;
  while (!st.isGameOver && plies++ < maxPlies) {
    final act = _fastPlayoutMove(st, rng);
    st = act == null ? passTurn(st) : applyAction(st, act);
  }
  if (st.isGameOver) {
    final ws = gameWinners(st);
    if (ws.any((w) => w.id == st.players[myIdx].id)) {
      return (1.0 / ws.length) + math.max(0, 120 - plies) * 0.0002;
    }
    return st.players[myIdx].points / 250.0;
  }
  final myPts = st.players[myIdx].points;
  var maxOpp = 0;
  for (var i = 0; i < st.players.length; i++) {
    if (i != myIdx && st.players[i].points > maxOpp) {
      maxOpp = st.players[i].points;
    }
  }
  return 0.5 + (myPts - maxOpp) * 0.035;
}

/// Checks if reserving a board card blocks an opponent's immediate >=18 win
/// (either via direct purchase or immediate free evolution).
bool _isLethalBlockReserve(GameState state, int myIdx, ReserveAction m) {
  if (!m.isFromBoard) return false;
  CardDef? card;
  for (final k in allPiles) {
    for (final c in state.decks[k]!.faceUp) {
      if (c?.id == m.cardId) card = c;
    }
  }
  if (card == null) return false;
  for (var i = 0; i < state.players.length; i++) {
    if (i == myIdx) continue;
    final opp = state.players[i];
    if (opp.points + card.points >= winThreshold && canAfford(opp, card)) {
      return true;
    }
    for (final owned in opp.purchased) {
      if (owned.canEvolve &&
          owned.evolvesToSpeciesId == card.speciesId &&
          opp.bonuses.meets(owned.evolveCost!) &&
          opp.points + (card.points - owned.points) >= winThreshold) {
        return true;
      }
    }
  }
  return false;
}

/// Checks if a board card is the evolution target of one of [myIdx]'s owned Pokémon.
bool _isOwnEvoTargetReserve(GameState state, int myIdx, ReserveAction m) {
  if (!m.isFromBoard || !state.config.evolveFromReserved) return false;
  final me = state.players[myIdx];
  CardDef? card;
  for (final k in tierPiles) {
    for (final c in state.decks[k]!.faceUp) {
      if (c?.id == m.cardId) card = c;
    }
  }
  if (card == null) return false;
  return me.purchased.any(
    (owned) => owned.canEvolve && owned.evolvesToSpeciesId == card!.speciesId,
  );
}

/// Fair Information-Set Monte Carlo search with Common Random Numbers (CRN).
/// When [timeBudgetMs] is `null` or `<= 0`, runs exact deterministic rollout count
/// (useful for CI fairness invariance tests without wall-clock jitter).
GameAction _chooseIsmcMove(
  List<GameAction> moves,
  GameState fairState,
  int pubSeed, {
  required int maxRollouts,
  required int? timeBudgetMs,
  required int maxBuys,
  required int maxTakes,
  required int maxReserves,
}) {
  final myIdx = fairState.currentPlayerIndex;
  final known = collectFaceUpCardIds(fairState);
  final knownOwnReservedIds = <String>{
    for (final c in fairState.players[myIdx].reserved) c.id,
  };
  bool isGuaranteedVisibleCard(String cardId) =>
      known.contains(cardId) || knownOwnReservedIds.contains(cardId);

  if (fairState.awaitingDiscard) {
    return chooseSmartDiscard(fairState, myIdx, known);
  }
  if (moves.length == 1) return moves.first;

  // 1. Instant sole-win shortcut (including same-turn Buy -> Free Evolve ONLY on
  //    already-known face-up / own-reserved targets — never phantom refilled cards!).
  for (final m in moves) {
    GameState ns;
    try {
      ns = applyAction(fairState, m);
    } on GameRuleException {
      continue;
    }
    if (!ns.isGameOver && ns.awaitingDiscard && ns.currentPlayerIndex == myIdx) {
      ns = applyAction(ns, chooseSmartDiscard(ns, myIdx, known));
    }
    if (!ns.isGameOver && ns.awaitingEvolve && ns.currentPlayerIndex == myIdx) {
      for (final e in legalEvolutions(ns, ns.players[myIdx])) {
        if (!isGuaranteedVisibleCard(e.toCardId)) continue;
        final after = applyAction(ns, e);
        if (after.isGameOver) {
          final ws = gameWinners(after);
          if (ws.length == 1 && ws.first.id == fairState.players[myIdx].id) {
            return m;
          }
        }
      }
    }
    if (ns.isGameOver) {
      final ws = gameWinners(ns);
      if (ws.length == 1 && ws.first.id == fairState.players[myIdx].id) {
        return m;
      }
    }
  }

  // 2. Partition legal moves, prune strictly dominated ones, and preserve key
  //    tactical reserves (lethal blocks & own evolution targets).
  final me = fairState.currentPlayer;
  final freeSlots = handLimit - me.tokens.total;
  final hasFull3 = moves.any((m) => m is TakeThreeAction && m.colors.length == 3);
  final hasBoardRes = moves.any((m) => m is ReserveAction && m.isFromBoard);

  final buys = <GameAction>[];
  final takes = <GameAction>[];
  final reserves = <GameAction>[];
  final lethalReserves = <GameAction>[];
  final evoReserves = <GameAction>[];

  for (final m in moves) {
    if (m is BuyAction) {
      buys.add(m);
    } else if (m is TakeThreeAction) {
      if (hasFull3 && freeSlots >= 3 && m.colors.length < 3) continue;
      takes.add(m);
    } else if (m is TakeTwoAction) {
      takes.add(m);
    } else if (m is ReserveAction) {
      if (!m.isFromBoard && hasBoardRes) continue;
      if (_isLethalBlockReserve(fairState, myIdx, m)) {
        lethalReserves.add(m);
      } else if (_isOwnEvoTargetReserve(fairState, myIdx, m)) {
        evoReserves.add(m);
      } else {
        reserves.add(m);
      }
    } else {
      // EvolveAction / EndTurnAction
      buys.add(m);
    }
  }

  const w = HeuristicWeights.defaultWeights;
  List<GameAction> topK(List<GameAction> list, int k) {
    if (list.length <= k) return list;
    final scored = <(GameAction, double)>[];
    for (final m in list) {
      GameState ns;
      try {
        ns = applyAction(fairState, m);
      } on GameRuleException {
        continue;
      }
      if (!ns.isGameOver &&
          ns.awaitingDiscard &&
          ns.currentPlayerIndex == myIdx) {
        ns = applyAction(ns, chooseSmartDiscard(ns, myIdx, known));
      }
      var sc = evaluateState(ns, myIdx, w, knownBoardIds: known);
      if (!ns.isGameOver &&
          ns.awaitingEvolve &&
          ns.currentPlayerIndex == myIdx) {
        for (final e in legalEvolutions(ns, ns.players[myIdx])) {
          if (!isGuaranteedVisibleCard(e.toCardId)) continue;
          final after = applyAction(ns, e);
          final es = evaluateState(after, myIdx, w, knownBoardIds: known);
          if (es > sc) sc = es;
        }
      }
      scored.add((m, sc));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (var i = 0; i < math.min(k, scored.length); i++) scored[i].$1];
  }

  final priorityReserves = <GameAction>[...lethalReserves, ...evoReserves];
  final cands = <GameAction>[
    ...topK(buys, maxBuys),
    ...topK(takes, maxTakes),
    ...priorityReserves.take(3),
    ...topK(reserves, maxReserves),
  ];
  if (cands.isEmpty) return moves.first;
  if (cands.length == 1) return cands.first;

  // 3. UCB1 over candidate moves using Common Random Numbers (CRN):
  //    visit `v` of EVERY candidate evaluates on the exact same determinized
  //    deck shuffle `detCache[v]`, slashing deck-luck variance at zero CPU cost.
  final k = cands.length;
  final effectiveRollouts = fairState.awaitingEvolve
      ? math.min(maxRollouts, math.max(k * 24, 48))
      : maxRollouts;
  final visits = List<int>.filled(k, 0);
  final sumVal = List<double>.filled(k, 0.0);
  final detCache = <GameState>[];
  final rolloutSeeds = <int>[];
  final useBudget = timeBudgetMs != null && timeBudgetMs > 0;
  final sw = useBudget ? (Stopwatch()..start()) : null;

  GameState getDet(int v) {
    while (detCache.length <= v) {
      final idxV = detCache.length;
      final ds = (pubSeed ^ ((idxV + 1) * 0x9E3779B1)) & 0xFFFFFFFF;
      detCache.add(redactForPlayer(fairState, myIdx, determinizeSeed: ds));
      rolloutSeeds.add((ds ^ 0x1234567) & 0xFFFFFFFF);
    }
    return detCache[v];
  }

  var total = 0;
  while (total < effectiveRollouts &&
      (total < k * 2 || !useBudget || sw!.elapsedMilliseconds < timeBudgetMs)) {
    int pick;
    if (total < k * 2) {
      pick = total % k;
    } else {
      final logN = math.log(total);
      var bestUcb = double.negativeInfinity;
      pick = 0;
      for (var i = 0; i < k; i++) {
        final mean = sumVal[i] / visits[i];
        final ucb = mean + 0.55 * math.sqrt(logN / visits[i]);
        if (ucb > bestUcb) {
          bestUcb = ucb;
          pick = i;
        }
      }
    }

    final v = visits[pick];
    final det = getDet(v);
    var afterRoot = applyAction(det, cands[pick]);
    if (!afterRoot.isGameOver &&
        afterRoot.awaitingDiscard &&
        afterRoot.currentPlayerIndex == myIdx) {
      afterRoot = applyAction(
        afterRoot,
        chooseSmartDiscard(afterRoot, myIdx, known),
      );
    }
    final val = _runPlayout(afterRoot, myIdx, rolloutSeeds[v]);
    visits[pick]++;
    sumVal[pick] += val;
    total++;
  }

  var bestIdx = 0;
  var bestMean = double.negativeInfinity;
  for (var i = 0; i < k; i++) {
    if (visits[i] == 0) continue;
    final mean = sumVal[i] / visits[i];
    if (mean > bestMean || (mean == bestMean && visits[i] > visits[bestIdx])) {
      bestMean = mean;
      bestIdx = i;
    }
  }
  return cands[bestIdx];
}

/// Upgraded Trainer AI: light Fair ISMC (~15–25ms, solidly beats Legacy 1-ply).
GameAction chooseTrainerMove(
  List<GameAction> moves,
  GameState fairState,
  int pubSeed, {
  int? timeBudgetMs = 180,
  int maxRollouts = 72,
}) =>
    _chooseIsmcMove(
      moves,
      fairState,
      pubSeed,
      maxRollouts: maxRollouts,
      timeBudgetMs: timeBudgetMs,
      maxBuys: 5,
      maxTakes: 4,
      maxReserves: 2,
    );

/// Master AI: full Fair ISMC with Common Random Numbers (~50–150ms, decisively
/// beats Legacy 1-ply across 2p, 3p, and 4p and strongly beats Trainer).
GameAction chooseMasterMove(
  List<GameAction> moves,
  GameState fairState,
  int pubSeed, {
  int? timeBudgetMs = 450,
  int maxRollouts = 320,
}) =>
    _chooseIsmcMove(
      moves,
      fairState,
      pubSeed,
      maxRollouts: maxRollouts,
      timeBudgetMs: timeBudgetMs,
      maxBuys: 7,
      maxTakes: 5,
      maxReserves: 3,
    );
