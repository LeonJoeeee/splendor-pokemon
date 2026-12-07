// Fair AI dispatcher with background Isolate support so UI never hitches.
import 'dart:isolate';

import '../engine/engine.dart';
import 'master_ai.dart';
import 'pokezero_ffi.dart';
import 'policy.dart';

/// Derives a public-only deterministic seed so hidden state (rngSeed/drawPile)
/// has zero effect on AI decisions while distinct visible boards vary on turn 0.
int publicDecisionSeed(GameState state, [int extraSalt = 0]) {
  var h = (state.turnNumber * 0x9E3779B1) ^ (state.currentPlayerIndex * 31);
  h ^= state.tokenPool.total * 17;
  h ^= extraSalt;
  for (final p in state.players) {
    h = ((h * 31) ^ p.points ^ (p.purchased.length << 4) ^ p.tokens.total) &
        0xFFFFFFFF;
  }
  for (final pile in allPiles) {
    final fu = state.decks[pile]!.faceUp;
    for (final card in fu) {
      final cid = card?.index ?? -1;
      h = (((h * 0x01000193) & 0xFFFFFFFF) ^ (cid + 2)) & 0xFFFFFFFF;
    }
  }
  return h & 0xFFFFFFFF;
}

int _resolvePokeZeroSims(AiDifficulty difficulty, int? timeBudgetMs) {
  final baseSims = difficulty.pokeZeroSims ?? PokeZeroEngine.defaultSims;
  if (timeBudgetMs != null && timeBudgetMs > 0 && timeBudgetMs <= 120) {
    return baseSims < 64 ? baseSims : 64;
  }
  return baseSims;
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
    case AiDifficulty.eliteFour:
    case AiDifficulty.champion:
      final pz = PokeZeroEngine.instance.chooseMoveSync(
        fairState,
        pubSeed: pubSeed,
        numWorlds: difficulty.pokeZeroWorlds ?? PokeZeroEngine.defaultWorlds,
        totalSims: _resolvePokeZeroSims(difficulty, timeBudgetMs),
      );
      if (pz != null) return pz.action;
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
  final pubSeed = publicDecisionSeed(authoritativeState, seedSalt);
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

/// Off-UI-thread AI computation using a background Dart Isolate (or persistent
/// native C++17 NEON PokeZero Isolate for PokeZero-backed tiers).
Future<GameAction?> chooseAiMoveAsync(
  GameState authoritativeState, {
  AiDifficulty difficulty = AiDifficulty.trainer,
  int seedSalt = 0,
  int? timeBudgetMs,
}) async {
  if (authoritativeState.isGameOver) return null;
  final viewer = authoritativeState.currentPlayerIndex;
  final pubSeed = publicDecisionSeed(authoritativeState, seedSalt);
  // Redact ONCE before crossing the Isolate boundary so hidden state never leaves host/UI.
  final fairState = redactForPlayer(
    authoritativeState,
    viewer,
    determinizeSeed: pubSeed ^ 0x5A5A5A5A,
  );
  if (difficulty.usesPokeZero && PokeZeroEngine.instance.isReady) {
    // Elite Four runs pure neural policy (1x0, ~2ms instant); Champion runs
    // 4 parallel worlds x 1024 sims/world (4096 total) on 4-thread INT8 SDOT +
    // DAG + NN cache + exact early stopping (~0.9-1.3s avg on Snapdragon 8,
    // overlapped with the 1.45s turn beat in live play).
    final pz = await PokeZeroEngine.instance.chooseMoveAsync(
      fairState,
      pubSeed: pubSeed,
      numWorlds: difficulty.pokeZeroWorlds!,
      totalSims: _resolvePokeZeroSims(difficulty, timeBudgetMs),
    );
    if (pz != null) return pz.action;
  }
  return Isolate.run(
    () => _chooseFromFairState(
      fairState,
      pubSeed,
      difficulty,
      timeBudgetMs: timeBudgetMs,
    ),
  );
}
