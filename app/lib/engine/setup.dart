// Game initialization: seeded shuffle of 5 decks, supply pool, players.
import 'rng.dart';
import 'types.dart';

DeckState _makeDeck(PileKey key, List<CardDef> cards, int slots) {
  final pile = List<CardDef>.of(cards);
  final faceUp = <CardDef?>[];
  for (var i = 0; i < slots; i++) {
    faceUp.add(pile.isNotEmpty ? pile.removeAt(0) : null);
  }
  return DeckState(key: key, drawPile: pile, faceUp: faceUp);
}

TokenPool _makeTokenPool(int playerCount) {
  final s = colorSupplyForPlayers(playerCount);
  return TokenPool(
    red: s,
    blue: s,
    black: s,
    pink: s,
    yellow: s,
    master: masterSupply,
  );
}

PlayerState _makePlayer(PlayerSeed seed) => PlayerState(
      id: seed.id,
      name: seed.name,
      isAI: seed.isAI,
      tokens: TokenPool.zero,
      purchased: const [],
      reserved: const [],
      evolved: const [],
      blindReservedIds: const {},
      bonuses: ColorVector.zero,
      ownedSpecies: const {},
      points: 0,
    );

GameState createGame({
  required List<PlayerSeed> players,
  required List<CardDef> cards,
  required int seed,
  GameConfig config = const GameConfig(),
}) {
  final n = players.length;
  if (n < 2 || n > 4) {
    throw GameRuleException('玩家数必须为 2–4，收到 $n');
  }

  final rng = Mulberry32(seed);
  final byPile = <PileKey, List<CardDef>>{
    for (final k in allPiles) k: <CardDef>[],
  };
  for (final card in cards) {
    byPile[card.pileKey]!.add(card);
  }

  final decks = <PileKey, DeckState>{
    PileKey.tier1: _makeDeck(
      PileKey.tier1,
      rng.shuffleInPlace(byPile[PileKey.tier1]!),
      tierSlots,
    ),
    PileKey.tier2: _makeDeck(
      PileKey.tier2,
      rng.shuffleInPlace(byPile[PileKey.tier2]!),
      tierSlots,
    ),
    PileKey.tier3: _makeDeck(
      PileKey.tier3,
      rng.shuffleInPlace(byPile[PileKey.tier3]!),
      tierSlots,
    ),
    PileKey.rare: _makeDeck(
      PileKey.rare,
      rng.shuffleInPlace(byPile[PileKey.rare]!),
      specialSlots,
    ),
    PileKey.legendary: _makeDeck(
      PileKey.legendary,
      rng.shuffleInPlace(byPile[PileKey.legendary]!),
      specialSlots,
    ),
  };

  return GameState(
    players: players.map(_makePlayer).toList(),
    currentPlayerIndex: 0,
    tokenPool: _makeTokenPool(n),
    decks: decks,
    turnNumber: 1,
    roundStartIndex: 0,
    lastProgressTurn: 1,
    config: config,
    endTriggeredByPlayerIndex: null,
    isGameOver: false,
    winnerId: null,
    awaitingDiscard: false,
    awaitingEvolve: false,
    rngSeed: seed & 0xFFFFFFFF,
    log: const [],
  );
}
