// Standalone cross-language Dart Arena opponent bridge.
// Lives strictly under train/ (zero edits to app/).
// Usage (from repo root):
//   dart run --packages=app/.dart_tool/package_config.json train/scripts/dart_opponent_bridge.dart
//
// Protocol (newline-delimited JSON on stdin/stdout):
//   {"cmd":"new","seed":12345,"evolveFromReserved":true}
//   {"cmd":"apply","action":"TAKE_THREE:red,blue,black"}
//   {"cmd":"choose_and_apply","agent":"master"|"trainer"|"legacy"|"casual"}
//   {"cmd":"quit"}

import 'dart:convert';
import 'dart:io';

import 'package:splendor_pokemon/ai/ai.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';

String _canonicalAction(GameAction a) {
  switch (a) {
    case TakeThreeAction(:final colors):
      return 'TAKE_THREE:${colors.map((c) => c.key).join(',')}';
    case TakeTwoAction(:final color):
      return 'TAKE_TWO:${color.key}';
    case ReserveAction(:final cardId, :final deckStage):
      return cardId != null ? 'RESERVE:B:$cardId' : 'RESERVE:D:$deckStage';
    case BuyAction(:final cardId, :final fromReserved, :final payment):
      final p = payment == null
          ? ''
          : payableOrder.map((t) => payment[t]).join(',');
      return 'BUY:${fromReserved ? 'R' : 'B'}:$cardId:$p';
    case DiscardAction(:final tokens):
      return 'DISCARD:${payableOrder.map((t) => tokens[t]).join(',')}';
    case EvolveAction(:final fromCardId, :final toCardId):
      return 'EVOLVE:$fromCardId->$toCardId';
    case EndTurnAction():
      return 'END_TURN';
  }
}

GameAction? _parseAction(String spec) {
  if (spec == 'PASS') return null;
  if (spec == 'END_TURN') return const EndTurnAction();
  final parts = spec.split(':');
  switch (parts[0]) {
    case 'TAKE_THREE':
      final cols = parts[1].split(',').map(BallColor.fromKey).toList();
      return TakeThreeAction(cols);
    case 'TAKE_TWO':
      return TakeTwoAction(BallColor.fromKey(parts[1]));
    case 'RESERVE':
      if (parts[1] == 'B') return ReserveAction.board(parts[2]);
      return ReserveAction.deck(int.parse(parts[2]));
    case 'BUY':
      return BuyAction(cardId: parts[2], fromReserved: parts[1] == 'R');
    case 'DISCARD':
      final vals = parts[1].split(',').map(int.parse).toList();
      return DiscardAction(TokenPool(
        red: vals[0],
        blue: vals[1],
        black: vals[2],
        pink: vals[3],
        yellow: vals[4],
        master: vals[5],
      ));
    case 'EVOLVE':
      final ab = parts[1].split('->');
      return EvolveAction(fromCardId: ab[0], toCardId: ab[1]);
    default:
      throw FormatException('Unknown action spec: $spec');
  }
}

String _fingerprint(GameState s) {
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

int _publicSeed(GameState state) {
  var h = (state.turnNumber * 0x9E3779B1) ^ (state.currentPlayerIndex * 31);
  h ^= state.tokenPool.total * 17;
  for (final p in state.players) {
    h = ((h * 31) ^ p.points ^ (p.purchased.length << 4) ^ p.tokens.total) &
        0xFFFFFFFF;
  }
  return h & 0xFFFFFFFF;
}

List<double> _scores(GameState s) {
  final n = s.players.length;
  if (!s.isGameOver) return List<double>.filled(n, 1.0 / n);
  final ws = gameWinners(s);
  return List<double>.generate(
    n,
    (i) => ws.any((w) => w.id == 'P$i') ? (1.0 / ws.length) : 0.0,
  );
}

Map<String, dynamic> _stateReply(GameState s, {String? action}) => {
      'ok': true,
      if (action != null) 'action': action,
      'isGameOver': s.isGameOver,
      'currentPlayer': s.currentPlayerIndex,
      'turn': s.turnNumber,
      'points': s.players.map((p) => p.points).toList(),
      'scores': _scores(s),
      'stalemate': s.isGameOver && s.players.every((p) => p.points < winThreshold),
      'fp': _fingerprint(s),
    };

Future<void> main() async {
  final legacyPolicy = createHeuristicPolicy();
  GameState? state;

  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    try {
      final msg = jsonDecode(line) as Map<String, dynamic>;
      final cmd = msg['cmd'] as String;
      if (cmd == 'quit') {
        stdout.writeln(jsonEncode({'ok': true}));
        break;
      } else if (cmd == 'new') {
        final seed = (msg['seed'] as num).toInt();
        final numPlayers = ((msg['numPlayers'] as num?)?.toInt() ?? 2).clamp(2, 4);
        final evoRes = (msg['evolveFromReserved'] as bool?) ?? true;
        final playerSeeds = List<PlayerSeed>.generate(
          numPlayers,
          (i) => PlayerSeed(id: 'P$i', name: 'P$i', isAI: true),
        );
        state = createGame(
          players: playerSeeds,
          cards: allCards,
          seed: seed,
          config: GameConfig(evolveFromReserved: evoRes),
        );
        stdout.writeln(jsonEncode(_stateReply(state)));
      } else if (cmd == 'apply') {
        final s = state!;
        final spec = msg['action'] as String;
        final act = _parseAction(spec);
        if (act == null) {
          if (legalMoves(s).isNotEmpty) {
            throw const GameRuleException('PASS is illegal while legal moves exist');
          }
          state = passTurn(s);
        } else {
          state = applyAction(s, act);
        }
        stdout.writeln(jsonEncode(_stateReply(state)));
      } else if (cmd == 'choose_and_apply') {
        final s = state!;
        final agent = msg['agent'] as String;
        GameAction? chosen;
        if (agent == 'legacy') {
          final ps = _publicSeed(s);
          final fair = redactForPlayer(
            s,
            s.currentPlayerIndex,
            determinizeSeed: ps ^ 0x5A5A5A5A,
          );
          final ms = legalMoves(fair);
          chosen = ms.isEmpty ? null : legacyPolicy(ms, fair, Mulberry32(ps));
        } else if (agent == 'master') {
          // Fixed full 320-rollout budget regardless of machine load (timeBudgetMs: 0).
          chosen = chooseAiMoveSync(
            s,
            difficulty: AiDifficulty.master,
            timeBudgetMs: 0,
          );
        } else if (agent == 'trainer') {
          chosen = chooseAiMoveSync(
            s,
            difficulty: AiDifficulty.trainer,
            timeBudgetMs: 0,
          );
        } else if (agent == 'casual') {
          chosen = chooseAiMoveSync(
            s,
            difficulty: AiDifficulty.casual,
            timeBudgetMs: 0,
          );
        } else {
          throw ArgumentError('Unknown agent: $agent');
        }
        final spec = chosen == null ? 'PASS' : _canonicalAction(chosen);
        state = chosen == null ? passTurn(s) : applyAction(s, chosen);
        stdout.writeln(jsonEncode(_stateReply(state, action: spec)));
      } else {
        stdout.writeln(jsonEncode({'ok': false, 'error': 'Unknown cmd: $cmd'}));
      }
    } catch (e) {
      stdout.writeln(jsonEncode({'ok': false, 'error': e.toString()}));
    }
  }
}
