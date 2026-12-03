// Complete local GameState JSON serialization for crash-safe saves & host checkpoints.
// Note: Network snapshots use CompactStateCodec (which strips drawPile & rngSeed).
import '../ai/policy.dart';
import '../data/cards.dart';
import '../engine/engine.dart';

Map<String, dynamic> encodeFullGameState(GameState state) => {
      'v': 1,
      'currentPlayerIndex': state.currentPlayerIndex,
      'tokenPool': state.tokenPool.toList(),
      'turnNumber': state.turnNumber,
      'roundStartIndex': state.roundStartIndex,
      'lastProgressTurn': state.lastProgressTurn,
      'evolveFromReserved': state.config.evolveFromReserved,
      'endTriggeredByPlayerIndex': state.endTriggeredByPlayerIndex,
      'isGameOver': state.isGameOver,
      'winnerId': state.winnerId,
      'awaitingDiscard': state.awaitingDiscard,
      'awaitingEvolve': state.awaitingEvolve,
      'rngSeed': state.rngSeed,
      'log': state.log.length > 60
          ? state.log.sublist(state.log.length - 60)
          : state.log,
      'decks': {
        for (final k in allPiles)
          k.wireKey: {
            'draw': [for (final c in state.decks[k]!.drawPile) c.index],
            'faceUp': [for (final c in state.decks[k]!.faceUp) c?.index],
          },
      },
      'players': [
        for (final p in state.players)
          {
            'id': p.id,
            'name': p.name,
            'isAI': p.isAI,
            'tokens': p.tokens.toList(),
            'purchased': [for (final c in p.purchased) c.index],
            'reserved': [for (final c in p.reserved) c.index],
            'evolved': [for (final c in p.evolved) c.index],
            'blind': p.blindReservedIds.toList(),
          },
      ],
    };

GameState decodeFullGameState(Map<String, dynamic> j) {
  List<int> toInts(dynamic raw) =>
      (raw as List<dynamic>).map((e) => (e as num).toInt()).toList();

  final rawDecks = j['decks'] as Map<String, dynamic>;
  final decks = <PileKey, DeckState>{};
  for (final k in allPiles) {
    final d = rawDecks[k.wireKey] as Map<String, dynamic>;
    final draw = [for (final idx in toInts(d['draw'])) cardByIndex(idx)];
    final faceUp = [
      for (final raw in d['faceUp'] as List<dynamic>)
        raw == null ? null : cardByIndex((raw as num).toInt()),
    ];
    decks[k] = DeckState(key: k, drawPile: draw, faceUp: faceUp);
  }

  final players = <PlayerState>[];
  for (final rawP in j['players'] as List<dynamic>) {
    final pj = rawP as Map<String, dynamic>;
    final purchased = [
      for (final idx in toInts(pj['purchased'])) cardByIndex(idx),
    ];
    final reserved = [
      for (final idx in toInts(pj['reserved'])) cardByIndex(idx),
    ];
    final evolved = [
      for (final idx in toInts(pj['evolved'])) cardByIndex(idx),
    ];
    final blind = ((pj['blind'] as List<dynamic>?) ?? const [])
        .map((e) => e as String)
        .toSet();
    players.add(
      refreshPlayerDerived(
        PlayerState(
          id: pj['id'] as String,
          name: pj['name'] as String,
          isAI: pj['isAI'] as bool,
          tokens: TokenPool.fromList(toInts(pj['tokens'])),
          purchased: purchased,
          reserved: reserved,
          evolved: evolved,
          blindReservedIds: blind,
          bonuses: ColorVector.zero,
          ownedSpecies: const {},
          points: 0,
        ),
      ),
    );
  }

  return GameState(
    players: players,
    currentPlayerIndex: (j['currentPlayerIndex'] as num).toInt(),
    tokenPool: TokenPool.fromList(toInts(j['tokenPool'])),
    decks: decks,
    turnNumber: (j['turnNumber'] as num).toInt(),
    roundStartIndex: (j['roundStartIndex'] as num).toInt(),
    lastProgressTurn: (j['lastProgressTurn'] as num).toInt(),
    config: GameConfig(
      evolveFromReserved: (j['evolveFromReserved'] as bool?) ?? true,
    ),
    endTriggeredByPlayerIndex: (j['endTriggeredByPlayerIndex'] as num?)?.toInt(),
    isGameOver: j['isGameOver'] as bool,
    winnerId: j['winnerId'] as String?,
    awaitingDiscard: j['awaitingDiscard'] as bool,
    awaitingEvolve: j['awaitingEvolve'] as bool,
    rngSeed: (j['rngSeed'] as num).toInt(),
    log: ((j['log'] as List<dynamic>?) ?? const []).cast<String>(),
  );
}

class SoloSaveData {
  final GameState game;
  final AiDifficulty difficulty;
  final DateTime savedAt;

  const SoloSaveData({
    required this.game,
    required this.difficulty,
    required this.savedAt,
  });

  Map<String, dynamic> toJson() => {
        'v': 1,
        'difficulty': difficulty.name,
        'savedAt': savedAt.toIso8601String(),
        'game': encodeFullGameState(game),
      };

  static SoloSaveData? tryFromJson(Map<String, dynamic> j) {
    try {
      final game = decodeFullGameState(j['game'] as Map<String, dynamic>);
      final difficulty = AiDifficulty.fromName(j['difficulty'] as String?);
      final savedAt =
          DateTime.tryParse((j['savedAt'] as String?) ?? '') ?? DateTime.now();
      return SoloSaveData(game: game, difficulty: difficulty, savedAt: savedAt);
    } catch (_) {
      return null;
    }
  }
}
