// Legal move enumeration (matches src/engine/moves.ts 1:1).
import 'buy.dart';
import 'types.dart';

List<List<BallColor>> _takeDifferentCombos(List<BallColor> available) {
  final out = <List<BallColor>>[];
  final n = available.length;
  for (var i = 0; i < n; i++) {
    out.add([available[i]]);
    for (var j = i + 1; j < n; j++) {
      out.add([available[i], available[j]]);
      for (var k = j + 1; k < n; k++) {
        out.add([available[i], available[j], available[k]]);
      }
    }
  }
  return out;
}

/// Canonical discard for AI/golden parity: discards from largest color pile first,
/// keeping master balls as last resort. Note: applyAction accepts ANY valid human discard.
DiscardAction canonicalDiscard(PlayerState player) {
  var excess = player.tokens.total - handLimit;
  var discard = TokenPool.zero;
  while (excess > 0) {
    var pick = PayableToken.master;
    var pickN = -1;
    for (final c in colorOrder) {
      final avail = player.tokens.ofColor(c) - discard.ofColor(c);
      if (avail > pickN) {
        pickN = avail;
        pick = PayableToken.fromBallColor(c);
      }
    }
    if (pickN <= 0) pick = PayableToken.master;
    discard = discard.addToken(pick, 1);
    excess -= 1;
  }
  return DiscardAction(discard);
}

List<EvolveAction> legalEvolutions(GameState state, PlayerState player) {
  final out = <EvolveAction>[];
  for (final x in player.purchased) {
    if (!x.canEvolve) continue;
    if (!player.bonuses.meets(x.evolveCost!)) continue;
    final targetSpecies = x.evolvesToSpeciesId!;

    for (final pile in allPiles) {
      for (final c in state.decks[pile]!.faceUp) {
        if (c != null &&
            c.kind == CardKind.normal &&
            c.speciesId == targetSpecies) {
          out.add(EvolveAction(fromCardId: x.id, toCardId: c.id));
        }
      }
    }

    if (state.config.evolveFromReserved) {
      for (final c in player.reserved) {
        if (c.kind == CardKind.normal && c.speciesId == targetSpecies) {
          out.add(EvolveAction(fromCardId: x.id, toCardId: c.id));
        }
      }
    }
  }
  return out;
}

List<GameAction> legalMoves(GameState state) {
  if (state.isGameOver) return const [];
  final me = state.currentPlayer;

  if (state.awaitingDiscard) return [canonicalDiscard(me)];
  if (state.awaitingEvolve) {
    return [...legalEvolutions(state, me), const EndTurnAction()];
  }

  final moves = <GameAction>[];

  // (D) Buy: face-up board (including rare/legendary) + reserved.
  for (final pile in allPiles) {
    for (final card in state.decks[pile]!.faceUp) {
      if (card == null) continue;
      final buy = buildBuyAction(me, card, fromReserved: false);
      if (buy != null) moves.add(buy);
    }
  }
  for (final card in me.reserved) {
    final buy = buildBuyAction(me, card, fromReserved: true);
    if (buy != null) moves.add(buy);
  }

  // (B) Take 2 same color (supply >= 4).
  for (final c in colorOrder) {
    if (state.tokenPool.ofColor(c) >= takeTwoMinPile) {
      moves.add(TakeTwoAction(c));
    }
  }

  // (A) Take 1-3 distinct colors.
  final available = [
    for (final c in colorOrder)
      if (state.tokenPool.ofColor(c) > 0) c,
  ];
  for (final combo in _takeDifferentCombos(available)) {
    moves.add(TakeThreeAction(combo));
  }

  // (C) Reserve: normal tiers only (rare/legendary cannot be reserved), max 3.
  if (me.reserved.length < maxReserved) {
    for (final pile in tierPiles) {
      final deck = state.decks[pile]!;
      for (final card in deck.faceUp) {
        if (card != null) moves.add(ReserveAction.board(card.id));
      }
      if (deck.drawPile.isNotEmpty) {
        moves.add(ReserveAction.deck(pile.stageNumber!));
      }
    }
  }

  return moves;
}

bool hasNoMoves(GameState state) =>
    !state.awaitingDiscard && !state.awaitingEvolve && legalMoves(state).isEmpty;
