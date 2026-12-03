// Fair AI dispatcher with background Isolate support so UI never hitches.
import 'dart:isolate';

import '../engine/engine.dart';
import 'master_ai.dart';
import 'policy.dart';

/// Derives a public-only deterministic seed so hidden state (rngSeed/drawPile)
/// has zero effect on AI decisions.
int _publicDecisionSeed(GameState state, int extraSalt) {
  var h = (state.turnNumber * 0x9E3779B1) ^ (state.currentPlayerIndex * 31);
  h ^= state.tokenPool.total * 17;
  h ^= extraSalt;
  for (final p in state.players) {
    h = ((h * 31) ^ p.points ^ (p.purchased.length << 4) ^ p.tokens.total) &
        0xFFFFFFFF;
  }
  return h & 0xFFFFFFFF;
}

GameAction? _chooseFromFairState(
  GameState fairState,
  int pubSeed,
  AiDifficulty difficulty, {
  int? timeBudgetMs,
}) {
  final moves = legalMoves(fairState);
  if (moves.isEmpty) return null;

  switch (difficulty) {
    case AiDifficulty.casual:
      final rng = Mulberry32(pubSeed);
      if (!fairState.awaitingDiscard &&
          !fairState.awaitingEvolve &&
          rng.next() < 0.22) {
        return randomPolicy(moves, fairState, rng);
      }
      return greedyPolicy(moves, fairState, rng);
    case AiDifficulty.trainer:
      return timeBudgetMs == null
          ? chooseTrainerMove(moves, fairState, pubSeed)
          : chooseTrainerMove(
              moves,
              fairState,
              pubSeed,
              timeBudgetMs: timeBudgetMs,
            );
    case AiDifficulty.master:
      return timeBudgetMs == null
          ? chooseMasterMove(moves, fairState, pubSeed)
          : chooseMasterMove(
              moves,
              fairState,
              pubSeed,
              timeBudgetMs: timeBudgetMs,
            );
  }
}

/// Synchronous fair AI choice strictly from the acting player's visible state.
/// Set [timeBudgetMs] to `0` in deterministic tests to run exact rollout counts
/// without wall-clock jitter.
GameAction? chooseAiMoveSync(
  GameState authoritativeState, {
  AiDifficulty difficulty = AiDifficulty.trainer,
  int seedSalt = 0,
  int? timeBudgetMs,
}) {
  if (authoritativeState.isGameOver) return null;
  final viewer = authoritativeState.currentPlayerIndex;
  final pubSeed = _publicDecisionSeed(authoritativeState, seedSalt);
  final fairState = redactForPlayer(
    authoritativeState,
    viewer,
    determinizeSeed: pubSeed ^ 0x5A5A5A5A,
  );
  return _chooseFromFairState(
    fairState,
    pubSeed,
    difficulty,
    timeBudgetMs: timeBudgetMs,
  );
}

/// Off-UI-thread AI computation using a background Dart Isolate.
Future<GameAction?> chooseAiMoveAsync(
  GameState authoritativeState, {
  AiDifficulty difficulty = AiDifficulty.trainer,
  int seedSalt = 0,
  int? timeBudgetMs,
}) {
  if (authoritativeState.isGameOver) return Future.value(null);
  final viewer = authoritativeState.currentPlayerIndex;
  final pubSeed = _publicDecisionSeed(authoritativeState, seedSalt);
  // Redact ONCE before crossing the Isolate boundary so hidden state never leaves host/UI.
  final fairState = redactForPlayer(
    authoritativeState,
    viewer,
    determinizeSeed: pubSeed ^ 0x5A5A5A5A,
  );
  return Isolate.run(
    () => _chooseFromFairState(
      fairState,
      pubSeed,
      difficulty,
      timeBudgetMs: timeBudgetMs,
    ),
  );
}
