// Explicit public-field allowlist codec for multiplayer state snapshots.
// NEVER encodes drawPile contents or rngSeed; cards use 0..89 integer indices
// so a full 4-player midgame snapshot stays compact (< 650 bytes raw, < 350 bytes gzipped).
import '../data/cards.dart';
import '../engine/engine.dart';

class DecodedNetworkState {
  final GameState state;
  final Map<PileKey, int> drawPileCounts;

  const DecodedNetworkState({
    required this.state,
    required this.drawPileCounts,
  });
}

class CompactStateCodec {
  /// Encodes ONLY publicly allowed fields of [state].
  /// - [drawPile] contents and [rngSeed] are NEVER emitted.
  /// - When [forPlayerIndex] is provided (e.g. unicast LAN WebSocket), opponents'
  ///   blind-reserved cards are masked on the wire as negative stage codes (-1..-3).
  /// - When [redactAllBlind] is true (e.g. spectator), every blind reserve is masked.
  static Map<String, dynamic> encodePublicSnapshot(
    GameState state, {
    int? forPlayerIndex,
    bool redactAllBlind = false,
  }) {
    var flags = 0;
    if (state.isGameOver) flags |= 1;
    if (state.awaitingDiscard) flags |= 2;
    if (state.awaitingEvolve) flags |= 4;
    if (state.config.evolveFromReserved) flags |= 8;

    final faceUp = <int>[];
    final drawCounts = <int>[];
    for (final pile in allPiles) {
      final d = state.decks[pile]!;
      drawCounts.add(d.drawPile.length);
      for (final card in d.faceUp) {
        faceUp.add(card == null ? -1 : card.index);
      }
    }

    final players = <Map<String, dynamic>>[];
    for (var i = 0; i < state.players.length; i++) {
      final p = state.players[i];
      final resEncoded = <int>[];
      final blindSlots = <int>[];
      for (var slot = 0; slot < p.reserved.length; slot++) {
        final card = p.reserved[slot];
        final isBlind = p.blindReservedIds.contains(card.id);
        if (isBlind) blindSlots.add(slot);
        if (isBlind &&
            (redactAllBlind ||
                (forPlayerIndex != null && forPlayerIndex != i))) {
          // Negative stage marker (-1, -2, -3) hides exact card identity on wire.
          resEncoded.add(-card.stage);
        } else {
          resEncoded.add(card.index);
        }
      }
      players.add({
        'id': p.id,
        'n': p.name,
        if (p.isAI) 'ai': 1,
        'tk': p.tokens.toList(),
        'pu': [for (final c in p.purchased) c.index],
        if (resEncoded.isNotEmpty) 're': resEncoded,
        if (p.evolved.isNotEmpty) 'ev': [for (final c in p.evolved) c.index],
        if (blindSlots.isNotEmpty) 'bl': blindSlots,
      });
    }

    final recentLog = state.log.length > 6
        ? state.log.sublist(state.log.length - 6)
        : state.log;

    return {
      't': state.turnNumber,
      'c': state.currentPlayerIndex,
      'rs': state.roundStartIndex,
      'lp': state.lastProgressTurn,
      if (state.endTriggeredByPlayerIndex != null)
        'et': state.endTriggeredByPlayerIndex,
      'f': flags,
      if (state.winnerId != null) 'w': state.winnerId,
      'tp': state.tokenPool.toList(),
      'dp': drawCounts,
      'fu': faceUp,
      'p': players,
      if (recentLog.isNotEmpty) 'lg': recentLog,
    };
  }

  static DecodedNetworkState decodePublicSnapshot(Map<String, dynamic> j) {
    List<int> ints(dynamic raw) =>
        raw == null ? const [] : [for (final e in raw as List<dynamic>) (e as num).toInt()];

    final flags = (j['f'] as num).toInt();
    final isGameOver = (flags & 1) != 0;
    final awaitingDiscard = (flags & 2) != 0;
    final awaitingEvolve = (flags & 4) != 0;
    final evolveFromReserved = (flags & 8) != 0;

    final dpList = ints(j['dp']);
    final fuList = ints(j['fu']);
    final drawPileCounts = <PileKey, int>{};
    final decks = <PileKey, DeckState>{};

    var fuCursor = 0;
    for (var pi = 0; pi < allPiles.length; pi++) {
      final pile = allPiles[pi];
      drawPileCounts[pile] = dpList[pi];
      final slotCount = pile.isNormalTier ? tierSlots : specialSlots;
      final faceUp = <CardDef?>[];
      for (var s = 0; s < slotCount; s++) {
        final idx = fuList[fuCursor++];
        faceUp.add(idx < 0 ? null : cardByIndex(idx));
      }
      // Hidden drawPile is intentionally empty on guest clients; counts live in drawPileCounts.
      decks[pile] = DeckState(key: pile, drawPile: const [], faceUp: faceUp);
    }

    final rawPlayers = j['p'] as List<dynamic>;
    final players = <PlayerState>[];
    for (var pi = 0; pi < rawPlayers.length; pi++) {
      final pj = rawPlayers[pi] as Map<String, dynamic>;
      final purchased = [for (final idx in ints(pj['pu'])) cardByIndex(idx)];
      final evolved = [for (final idx in ints(pj['ev'])) cardByIndex(idx)];
      final rawRes = ints(pj['re']);
      final blindSlots = ints(pj['bl']).toSet();
      final reserved = <CardDef>[];
      final blindIds = <String>{};

      for (var slot = 0; slot < rawRes.length; slot++) {
        final code = rawRes[slot];
        late final CardDef card;
        if (code < 0) {
          final stage = (-code).clamp(1, 3);
          card = CardDef(
            index: -stage,
            id: '__blind_p${pi}_$slot',
            speciesId: '__BLIND',
            name: 'Hidden',
            nameZh: '第 $stage 阶暗牌',
            dexId: 0,
            kind: CardKind.normal,
            stage: stage,
            cost: TokenPool.zero,
            bonus: BallColor.red,
            bonusAmount: 1,
            points: 0,
          );
          blindIds.add(card.id);
        } else {
          card = cardByIndex(code);
          if (blindSlots.contains(slot)) {
            blindIds.add(card.id);
          }
        }
        reserved.add(card);
      }

      players.add(
        refreshPlayerDerived(
          PlayerState(
            id: pj['id'] as String,
            name: pj['n'] as String,
            isAI: ((pj['ai'] as num?)?.toInt() ?? 0) != 0,
            tokens: TokenPool.fromList(ints(pj['tk'])),
            purchased: purchased,
            reserved: reserved,
            evolved: evolved,
            blindReservedIds: blindIds,
            bonuses: ColorVector.zero,
            ownedSpecies: const {},
            points: 0,
          ),
        ),
      );
    }

    final state = GameState(
      players: players,
      currentPlayerIndex: (j['c'] as num).toInt(),
      tokenPool: TokenPool.fromList(ints(j['tp'])),
      decks: decks,
      turnNumber: (j['t'] as num).toInt(),
      roundStartIndex: (j['rs'] as num).toInt(),
      lastProgressTurn: (j['lp'] as num).toInt(),
      config: GameConfig(evolveFromReserved: evolveFromReserved),
      endTriggeredByPlayerIndex: (j['et'] as num?)?.toInt(),
      isGameOver: isGameOver,
      winnerId: j['w'] as String?,
      awaitingDiscard: awaitingDiscard,
      awaitingEvolve: awaitingEvolve,
      rngSeed: 0, // Never transmitted over network.
      log: ((j['lg'] as List<dynamic>?) ?? const []).cast<String>(),
    );

    return DecodedNetworkState(state: state, drawPileCounts: drawPileCounts);
  }
}
