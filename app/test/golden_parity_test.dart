import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';

String _canonicalAction(GameAction a) => switch (a) {
      TakeThreeAction(:final colors) =>
        'TAKE_THREE:${colors.map((c) => c.key).join(',')}',
      TakeTwoAction(:final color) => 'TAKE_TWO:${color.key}',
      ReserveAction(:final cardId, :final deckStage) =>
        cardId != null ? 'RESERVE:B:$cardId' : 'RESERVE:D:$deckStage',
      BuyAction(:final cardId, :final fromReserved, :final payment) =>
        'BUY:${fromReserved ? 'R' : 'B'}:$cardId:${payment != null ? payableOrder.map((t) => payment[t]).join(',') : ''}',
      DiscardAction(:final tokens) =>
        'DISCARD:${payableOrder.map((t) => tokens[t]).join(',')}',
      EvolveAction(:final fromCardId, :final toCardId) =>
        'EVOLVE:$fromCardId->$toCardId',
      EndTurnAction() => 'END_TURN',
    };

String _stateFingerprint(GameState s) {
  final pool = payableOrder.map((t) => s.tokenPool[t]).join(',');
  final decks = allPiles.map((k) {
    final d = s.decks[k]!;
    final fu = d.faceUp.map((c) => c?.id ?? '_').join(',');
    final dp = d.drawPile.map((c) => c.id).join(',');
    return '${k.wireKey}[$fu|$dp]';
  }).join(';');
  final players = s.players.map((p) {
    final tk = payableOrder.map((t) => p.tokens[t]).join(',');
    final bn = colorOrder.map((c) => p.bonuses[c]).join(',');
    final pur = p.purchased.map((c) => c.id).join(',');
    final res = p.reserved.map((c) => c.id).join(',');
    final evo = p.evolved.map((c) => c.id).join(',');
    return '${p.id}:${p.points}:tk($tk):bn($bn):pur($pur):res($res):evo($evo)';
  }).join('|');
  final winners =
      s.isGameOver ? gameWinners(s).map((w) => w.id).join(',') : '';
  return [
    't=${s.turnNumber}',
    'cur=${s.currentPlayerIndex}',
    'lp=${s.lastProgressTurn}',
    'end=${s.endTriggeredByPlayerIndex ?? 'n'}',
    'over=${s.isGameOver ? 1 : 0}',
    'win=${s.winnerId ?? 'n'}',
    'ws=$winners',
    'disc=${s.awaitingDiscard ? 1 : 0}',
    'evo=${s.awaitingEvolve ? 1 : 0}',
    'pool=$pool',
    'decks=$decks',
    'players=$players',
  ].join('#');
}

void main() {
  final fixtureFile = File('test/fixtures/golden_traces.json.gz');
  late Map<String, dynamic> fixture;

  setUpAll(() {
    expect(
      fixtureFile.existsSync(),
      isTrue,
      reason: 'Missing golden_traces.json.gz fixture',
    );
    final raw = utf8.decode(gzip.decode(fixtureFile.readAsBytesSync()));
    fixture = jsonDecode(raw) as Map<String, dynamic>;
  });

  test('Mulberry32 PRNG matches TypeScript engine bit-for-bit', () {
    final samples = fixture['rngSamples'] as List<dynamic>;
    for (final rawSample in samples) {
      final s = rawSample as Map<String, dynamic>;
      final seed = (s['seed'] as num).toInt();
      final expected = (s['ints1000'] as List<dynamic>)
          .map((e) => (e as num).toInt())
          .toList();
      final rng = Mulberry32(seed);
      final actual = List<int>.generate(expected.length, (_) => rng.nextInt(1000));
      expect(actual, equals(expected), reason: 'PRNG mismatch for seed=$seed');
    }
  });

  test(
    '50 deterministic games (5479 steps) match TS legalMoves and state fingerprints 1:1',
    () {
      final games = fixture['games'] as List<dynamic>;
      expect(games.length, equals(50));

      var checkedSteps = 0;
      for (var gIdx = 0; gIdx < games.length; gIdx++) {
        final g = games[gIdx] as Map<String, dynamic>;
        final seed = (g['seed'] as num).toInt();
        final playerCount = (g['playerCount'] as num).toInt();
        final evolveFromReserved = g['evolveFromReserved'] as bool;
        final players = List<PlayerSeed>.generate(
          playerCount,
          (i) => PlayerSeed(id: 'P$i', name: 'T$i', isAI: true),
        );

        var state = createGame(
          players: players,
          cards: allCards,
          seed: seed,
          config: GameConfig(evolveFromReserved: evolveFromReserved),
        );

        expect(
          _stateFingerprint(state),
          equals(g['initialFp'] as String),
          reason: 'Initial state mismatch in game #$gIdx (seed=$seed)',
        );

        final steps = g['steps'] as List<dynamic>;
        for (var stepIdx = 0; stepIdx < steps.length; stepIdx++) {
          final st = steps[stepIdx] as Map<String, dynamic>;
          final expectedLegal = (st['legal'] as List<dynamic>).cast<String>();
          final actualLegal = legalMoves(state).map(_canonicalAction).toList()
            ..sort();

          expect(
            actualLegal,
            equals(expectedLegal),
            reason:
                'legalMoves mismatch in game #$gIdx (seed=$seed) step $stepIdx',
          );

          final rawAction = st['action'] as Map<String, dynamic>?;
          if (rawAction == null) {
            state = passTurn(state);
          } else {
            state = applyAction(state, GameAction.fromJson(rawAction));
          }

          expect(
            _stateFingerprint(state),
            equals(st['fp'] as String),
            reason:
                'Post-action state mismatch in game #$gIdx (seed=$seed) step $stepIdx',
          );
          checkedSteps++;
        }

        expect(state.isGameOver, isTrue);
      }

      expect(checkedSteps, equals(5479));
    },
  );
}
