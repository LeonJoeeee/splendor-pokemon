// Fair information-set heuristic AI (never peeks at hidden drawPile top).
import 'dart:math' as math;

import '../engine/engine.dart';
import 'policy.dart';

class HeuristicWeights {
  final double points;
  final double bonus;
  final double pp;
  final double afford;
  final double evoReady;
  final double evoSetup;
  final double reserve;
  final double endgame;
  final double bestAfford;
  final double tempo;

  const HeuristicWeights({
    required this.points,
    required this.bonus,
    required this.pp,
    required this.afford,
    required this.evoReady,
    required this.evoSetup,
    required this.reserve,
    required this.endgame,
    required this.bestAfford,
    required this.tempo,
  });

  /// Self-play CEM-tuned baseline weights ported from src/ai/heuristic.ts.
  static const HeuristicWeights defaultWeights = HeuristicWeights(
    points: 4.505,
    bonus: 1.162,
    pp: 2.015,
    afford: 1.028,
    evoReady: 2.302,
    evoSetup: 0.217,
    reserve: 0.908,
    endgame: 9.315,
    bestAfford: 0.526,
    tempo: 0.329,
  );
}

Set<String> collectFaceUpCardIds(GameState state) {
  final ids = <String>{};
  for (final pile in allPiles) {
    for (final card in state.decks[pile]!.faceUp) {
      if (card != null) ids.add(card.id);
    }
  }
  return ids;
}

/// Evaluates [state] for player [idx]. When [knownBoardIds] is provided,
/// any newly-revealed replacement card not in [knownBoardIds] is excluded so
/// 1-ply lookahead neither peeks at real drawPiles nor gets biased by phantom draws.
double evaluateState(
  GameState state,
  int idx,
  HeuristicWeights w, {
  Set<String>? knownBoardIds,
}) {
  final me = state.players[idx];
  var score = w.points * me.points;

  final totalBonus = me.bonuses.total;
  final decay = math.max(0.3, 1.0 - me.points / winThreshold);
  score += w.bonus * totalBonus * decay;

  var pp = me.tokens.master.toDouble();
  for (final c in colorOrder) {
    pp += math.min(6, me.tokens.ofColor(c) + me.bonuses[c]);
  }
  score += w.pp * pp;

  var afford = 0.0;
  var bestAfford = 0.0;
  var tempo = 0.0;
  final myTok = me.tokens.total;

  void scoreCandidate(CardDef card) {
    if (canAfford(me, card)) {
      afford += 1.0 + card.points * 0.3;
      if (card.points > bestAfford) bestAfford = card.points.toDouble();
    } else if (card.points > 0) {
      var need = card.cost.master;
      for (final c in colorOrder) {
        final diff = card.cost.ofColor(c) - me.bonuses[c];
        if (diff > 0) need += diff;
      }
      final gap = math.max(0, need - myTok);
      tempo += card.points * math.max(0.0, 1.0 - gap / 3.0);
    }
  }

  for (final pile in allPiles) {
    for (final card in state.decks[pile]!.faceUp) {
      if (card == null) continue;
      if (knownBoardIds != null && !knownBoardIds.contains(card.id)) continue;
      scoreCandidate(card);
    }
  }
  for (final card in me.reserved) {
    scoreCandidate(card);
  }

  var evoReady = 0;
  var evoSetup = 0;
  for (final x in me.purchased) {
    if (x.canEvolve) {
      if (me.bonuses.meets(x.evolveCost!)) {
        evoReady += 1;
      } else {
        evoSetup += 1;
      }
    }
  }

  score += w.afford * afford +
      w.evoReady * evoReady +
      w.evoSetup * evoSetup +
      w.reserve * me.reserved.length +
      w.bestAfford * bestAfford +
      w.tempo * tempo;

  var maxAny = 0;
  for (final p in state.players) {
    if (p.points > maxAny) maxAny = p.points;
  }
  if (maxAny >= winThreshold - 3) {
    score += w.endgame * me.points;
  }

  return score;
}

/// Fair 1-ply heuristic policy operating strictly on redacted public information.
AiPolicy createHeuristicPolicy([
  HeuristicWeights w = HeuristicWeights.defaultWeights,
]) {
  return (List<GameAction> moves, GameState visibleState, Mulberry32 rng) {
    final idx = visibleState.currentPlayerIndex;
    final knownBoardIds = collectFaceUpCardIds(visibleState);

    final buys = moves.whereType<BuyAction>().toList();
    final pool = visibleState.awaitingDiscard || visibleState.awaitingEvolve
        ? moves
        : (buys.isNotEmpty ? buys : moves);

    var best = pool.first;
    var bestScore = double.negativeInfinity;
    for (final m in pool) {
      GameState ns;
      try {
        ns = applyAction(visibleState, m);
      } on GameRuleException {
        continue;
      }
      final sc = evaluateState(ns, idx, w, knownBoardIds: knownBoardIds) +
          rng.next() * 0.001;
      if (sc > bestScore) {
        bestScore = sc;
        best = m;
      }
    }
    return best;
  };
}
