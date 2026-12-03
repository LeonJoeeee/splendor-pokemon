// Fair information-set AI benchmark comparing Casual, Trainer, Master, and
// Legacy 1-ply Heuristic across 2p, 3p, and 4p with paired seat rotation.
// Usage (from app/): dart run tool/benchmark_ai.dart [gamesPerMode=100]

import 'dart:io';

import 'package:splendor_pokemon/ai/ai.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';

typedef _NamedAgent = ({
  String name,
  GameAction? Function(GameState authoritativeState) choose,
});

int _publicSeed(GameState state) {
  var h = (state.turnNumber * 0x9E3779B1) ^ (state.currentPlayerIndex * 31);
  h ^= state.tokenPool.total * 17;
  for (final p in state.players) {
    h = ((h * 31) ^ p.points ^ (p.purchased.length << 4) ^ p.tokens.total) &
        0xFFFFFFFF;
  }
  return h & 0xFFFFFFFF;
}

_NamedAgent _casualAgent() => (
      name: 'Casual',
      choose: (state) => chooseAiMoveSync(state, difficulty: AiDifficulty.casual),
    );

_NamedAgent _legacyHeuristicAgent() {
  final policy = createHeuristicPolicy();
  return (
    name: 'Legacy1Ply',
    choose: (state) {
      final pubSeed = _publicSeed(state);
      final fair = redactForPlayer(
        state,
        state.currentPlayerIndex,
        determinizeSeed: pubSeed ^ 0x5A5A5A5A,
      );
      final moves = legalMoves(fair);
      if (moves.isEmpty) return null;
      return policy(moves, fair, Mulberry32(pubSeed));
    },
  );
}

_NamedAgent _trainerAgent() => (
      name: 'Trainer',
      choose: (state) =>
          chooseAiMoveSync(state, difficulty: AiDifficulty.trainer),
    );

_NamedAgent _masterAgent() => (
      name: 'Master',
      choose: (state) =>
          chooseAiMoveSync(state, difficulty: AiDifficulty.master),
    );

void _runPairedMatchup({
  required String title,
  required int playerCount,
  required int totalGames,
  required _NamedAgent challenger,
  required _NamedAgent baseline,
  int seedOffset = 20000,
}) {
  // Paired seat rotation: every deck seed is played once per seat so seat
  // advantage and deck luck cancel cleanly.
  final seedCount = (totalGames / playerCount).ceil();
  final actualGames = seedCount * playerCount;
  var challengerWins = 0.0;
  var totalTurns = 0;
  var stalemates = 0;
  var totalEvos = 0;
  final latenciesUs = <int>[];

  for (var s = 0; s < seedCount; s++) {
    final deckSeed = seedOffset + s * 97;
    for (var challengerSeat = 0; challengerSeat < playerCount; challengerSeat++) {
      final seeds = List<PlayerSeed>.generate(
        playerCount,
        (i) => PlayerSeed(
          id: 'P$i',
          name: i == challengerSeat ? challenger.name : '${baseline.name}_$i',
          isAI: true,
        ),
      );
      var state = createGame(players: seeds, cards: allCards, seed: deckSeed);

      var guard = 0;
      while (!state.isGameOver && guard++ < 600) {
        final idx = state.currentPlayerIndex;
        final isChallenger = idx == challengerSeat;
        final sw = Stopwatch()..start();
        final action =
            isChallenger ? challenger.choose(state) : baseline.choose(state);
        sw.stop();
        if (isChallenger) latenciesUs.add(sw.elapsedMicroseconds);

        if (action == null) {
          state = passTurn(state);
        } else {
          if (action is EvolveAction) totalEvos++;
          state = applyAction(state, action);
        }
      }

      totalTurns += state.turnNumber;
      if (state.players.every((p) => p.points < winThreshold)) stalemates++;
      final winners = gameWinners(state);
      if (winners.any((w) => w.id == 'P$challengerSeat')) {
        challengerWins += 1.0 / winners.length;
      }
    }
  }

  latenciesUs.sort();
  final p50Ms = latenciesUs[latenciesUs.length ~/ 2] / 1000.0;
  final p95Ms = latenciesUs[(latenciesUs.length * 0.95).floor()] / 1000.0;
  final winPct = (challengerWins / actualGames * 100).toStringAsFixed(1);
  final expectedEqual = (100.0 / playerCount).toStringAsFixed(1);
  final avgTurns = (totalTurns / actualGames).toStringAsFixed(1);
  final avgEvos = (totalEvos / actualGames).toStringAsFixed(1);

  stdout.writeln(
    '$title (${playerCount}p, $actualGames paired): '
    '${challenger.name} win=$winPct% (equal=$expectedEqual%), '
    'avgTurns=$avgTurns, avgEvos=$avgEvos, stalemates=$stalemates, '
    'latency p50=${p50Ms.toStringAsFixed(1)}ms p95=${p95Ms.toStringAsFixed(1)}ms',
  );
}

void main(List<String> args) {
  final n = args.isNotEmpty ? (int.tryParse(args.first) ?? 100) : 100;
  final casual = _casualAgent();
  final legacy = _legacyHeuristicAgent();
  final trainer = _trainerAgent();
  final master = _masterAgent();

  stdout.writeln('=== Fair Information-Set AI Benchmark (~$n paired games/mode) ===');
  _runPairedMatchup(
    title: 'Trainer vs Casual',
    playerCount: 2,
    totalGames: n,
    challenger: trainer,
    baseline: casual,
    seedOffset: 21000,
  );
  _runPairedMatchup(
    title: 'Trainer vs Legacy',
    playerCount: 2,
    totalGames: n,
    challenger: trainer,
    baseline: legacy,
    seedOffset: 22000,
  );
  _runPairedMatchup(
    title: 'Master vs Trainer',
    playerCount: 2,
    totalGames: n,
    challenger: master,
    baseline: trainer,
    seedOffset: 23000,
  );
  _runPairedMatchup(
    title: 'Master vs Legacy',
    playerCount: 2,
    totalGames: n,
    challenger: master,
    baseline: legacy,
    seedOffset: 24000,
  );
  _runPairedMatchup(
    title: 'Master vs Legacy',
    playerCount: 3,
    totalGames: n,
    challenger: master,
    baseline: legacy,
    seedOffset: 25000,
  );
  _runPairedMatchup(
    title: 'Master vs Legacy',
    playerCount: 4,
    totalGames: n,
    challenger: master,
    baseline: legacy,
    seedOffset: 26000,
  );
}
