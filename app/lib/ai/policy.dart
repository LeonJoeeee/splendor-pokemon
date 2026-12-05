// AI difficulty tiers and baseline fair information-set policies.
import '../engine/engine.dart';

enum AiDifficulty {
  casual('休闲', '轻松上手，偏向直觉拿牌'),
  trainer('进阶', '均衡运营，善用永久加成与进化'),
  master('大师', '深度推演，精准规划进化链与阻断'),
  champion('冠军 PokeZero', '自博弈神经网络 + 蒙特卡洛树搜索（2–4 人统一最强）');

  final String labelZh;
  final String descZh;
  const AiDifficulty(this.labelZh, this.descZh);

  static AiDifficulty fromName(String? name) {
    for (final d in values) {
      if (d.name == name) return d;
    }
    return AiDifficulty.trainer;
  }
}

typedef AiPolicy = GameAction Function(
  List<GameAction> moves,
  GameState visibleState,
  Mulberry32 rng,
);

CardDef? findVisibleCard(GameState state, PlayerState me, String cardId) {
  for (final c in me.reserved) {
    if (c.id == cardId) return c;
  }
  for (final pile in allPiles) {
    for (final c in state.decks[pile]!.faceUp) {
      if (c != null && c.id == cardId) return c;
    }
  }
  return null;
}

GameAction randomPolicy(
  List<GameAction> moves,
  GameState visibleState,
  Mulberry32 rng,
) =>
    moves[rng.nextInt(moves.length)];

/// Greedy baseline: always evolve highest-point target, buy highest-point card,
/// otherwise take max distinct colors.
GameAction greedyPolicy(
  List<GameAction> moves,
  GameState visibleState,
  Mulberry32 rng,
) {
  final me = visibleState.currentPlayer;

  if (visibleState.awaitingDiscard) return moves.first;

  if (visibleState.awaitingEvolve) {
    final evolves = moves.whereType<EvolveAction>().toList();
    if (evolves.isNotEmpty) {
      var best = evolves.first;
      var bestP = -1;
      for (final m in evolves) {
        final t = findVisibleCard(visibleState, me, m.toCardId);
        final p = t?.points ?? 0;
        if (p > bestP) {
          bestP = p;
          best = m;
        }
      }
      return best;
    }
    return const EndTurnAction();
  }

  final buys = moves.whereType<BuyAction>().toList();
  if (buys.isNotEmpty) {
    var best = buys.first;
    var bestP = -1;
    for (final b in buys) {
      final card = findVisibleCard(visibleState, me, b.cardId);
      final p = card?.points ?? 0;
      if (p > bestP) {
        bestP = p;
        best = b;
      }
    }
    return best;
  }

  final take3 = moves.whereType<TakeThreeAction>().toList();
  if (take3.isNotEmpty) {
    var maxLen = 0;
    for (final m in take3) {
      if (m.colors.length > maxLen) maxLen = m.colors.length;
    }
    final best = take3.where((m) => m.colors.length == maxLen).toList();
    return best[rng.nextInt(best.length)];
  }

  final take2 = moves.whereType<TakeTwoAction>().toList();
  if (take2.isNotEmpty) return take2[rng.nextInt(take2.length)];

  return moves[rng.nextInt(moves.length)];
}
