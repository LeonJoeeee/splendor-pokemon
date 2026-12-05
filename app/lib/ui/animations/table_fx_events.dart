// Pure-Dart tabletop state-transition diff engine.
// Shared by Slice 4 (TableFxOverlay animations) and Slice 5 (SFX / BGM cues).
import '../../engine/engine.dart';

class BoardSlotRef {
  final PileKey pile;
  final int slotIndex;

  const BoardSlotRef(this.pile, this.slotIndex);

  String get anchorId => 'slot_${pile.wireKey}_$slotIndex';

  @override
  bool operator ==(Object other) =>
      other is BoardSlotRef &&
      pile == other.pile &&
      slotIndex == other.slotIndex;

  @override
  int get hashCode => Object.hash(pile, slotIndex);
}

sealed class TableFxEvent {
  const TableFxEvent();
}

class BuyCardFx extends TableFxEvent {
  final int actorIndex;
  final String actorName;
  final CardDef card;
  final BoardSlotRef? boardSlot; // null when bought from reserved hand
  final CardDef? refillCard;
  final List<PayableToken> paidTokens;
  final int pointsGained;

  const BuyCardFx({
    required this.actorIndex,
    this.actorName = '',
    required this.card,
    required this.boardSlot,
    required this.refillCard,
    required this.paidTokens,
    required this.pointsGained,
  });
}

class ReserveCardFx extends TableFxEvent {
  final int actorIndex;
  final String actorName;
  final CardDef? card; // visible board card (or viewer's blind card); null for opp blind
  final BoardSlotRef? boardSlot; // null for blind deck reserve
  final int? blindDeckStage; // 1..3 when reserved blind from deck
  final CardDef? refillCard;
  final bool gotMasterBall;

  const ReserveCardFx({
    required this.actorIndex,
    this.actorName = '',
    required this.card,
    required this.boardSlot,
    required this.blindDeckStage,
    required this.refillCard,
    required this.gotMasterBall,
  });
}

class EvolveCardFx extends TableFxEvent {
  final int actorIndex;
  final String actorName;
  final CardDef fromCard;
  final CardDef toCard;
  final BoardSlotRef? boardSlot; // null when evolved from reserved
  final CardDef? refillCard;
  final int vpGain;

  const EvolveCardFx({
    required this.actorIndex,
    this.actorName = '',
    required this.fromCard,
    required this.toCard,
    required this.boardSlot,
    required this.refillCard,
    required this.vpGain,
  });
}

class TakeTokensFx extends TableFxEvent {
  final int actorIndex;
  final String actorName;
  final List<PayableToken> tokens;

  const TakeTokensFx({
    required this.actorIndex,
    this.actorName = '',
    required this.tokens,
  });
}

class DiscardTokensFx extends TableFxEvent {
  final int actorIndex;
  final String actorName;
  final List<PayableToken> tokens;

  const DiscardTokensFx({
    required this.actorIndex,
    this.actorName = '',
    required this.tokens,
  });
}

class TurnSwitchFx extends TableFxEvent {
  final int nextPlayerIndex;
  final String nextPlayerName;

  const TurnSwitchFx({
    required this.nextPlayerIndex,
    required this.nextPlayerName,
  });
}

class FinalRoundFx extends TableFxEvent {
  final int triggeredByIndex;
  final String triggeredByName;

  const FinalRoundFx({
    required this.triggeredByIndex,
    required this.triggeredByName,
  });
}

class VictoryFx extends TableFxEvent {
  final List<String> winnerIds;

  const VictoryFx({required this.winnerIds});
}

BoardSlotRef? _findBoardSlotForCard(GameState state, String cardId) {
  for (final pile in allPiles) {
    final fu = state.decks[pile]!.faceUp;
    for (var i = 0; i < fu.length; i++) {
      if (fu[i]?.id == cardId) {
        return BoardSlotRef(pile, i);
      }
    }
  }
  return null;
}

List<PayableToken> _tokenDeltaList(TokenPool before, TokenPool after) {
  final out = <PayableToken>[];
  for (final t in payableOrder) {
    final diff = before[t] - after[t];
    if (diff > 0) {
      for (var k = 0; k < diff; k++) {
        out.add(t);
      }
    }
  }
  return out;
}

/// Detects the exact semantic tabletop transition between strictly consecutive
/// states `(prev, next)` (`nextVersion == prevVersion + 1`).
List<TableFxEvent> detectTableTransition(
  GameState prev,
  GameState next, {
  int? viewerIndex,
}) {
  if (prev.players.length != next.players.length) return const [];
  final events = <TableFxEvent>[];
  final n = prev.players.length;

  // 1. Evolution (free end-of-turn upgrade): evolved.length increased by 1.
  var handledAction = false;
  for (var p = 0; p < n; p++) {
    final pp = prev.players[p];
    final np = next.players[p];
    if (np.evolved.length == pp.evolved.length + 1) {
      final fromCard = np.evolved.last;
      final prevIds = {for (final c in pp.purchased) c.id};
      CardDef? toCard;
      for (final c in np.purchased) {
        if (!prevIds.contains(c.id)) {
          toCard = c;
          break;
        }
      }
      if (toCard != null) {
        final slot = _findBoardSlotForCard(prev, toCard.id);
        final refill =
            slot != null ? next.decks[slot.pile]!.faceUp[slot.slotIndex] : null;
        events.add(EvolveCardFx(
          actorIndex: p,
          actorName: pp.name,
          fromCard: fromCard,
          toCard: toCard,
          boardSlot: slot,
          refillCard: refill != null && refill.id != toCard.id ? refill : null,
          vpGain: toCard.points - fromCard.points,
        ));
        handledAction = true;
        break;
      }
    }
  }

  // 2. Buy card: purchased.length increased by 1 without evolution.
  if (!handledAction) {
    for (var p = 0; p < n; p++) {
      final pp = prev.players[p];
      final np = next.players[p];
      if (np.purchased.length == pp.purchased.length + 1) {
        final prevIds = {for (final c in pp.purchased) c.id};
        CardDef? bought;
        for (final c in np.purchased) {
          if (!prevIds.contains(c.id)) {
            bought = c;
            break;
          }
        }
        if (bought != null) {
          final slot = _findBoardSlotForCard(prev, bought.id);
          final refill = slot != null
              ? next.decks[slot.pile]!.faceUp[slot.slotIndex]
              : null;
          events.add(BuyCardFx(
            actorIndex: p,
            actorName: pp.name,
            card: bought,
            boardSlot: slot,
            refillCard:
                refill != null && refill.id != bought.id ? refill : null,
            paidTokens: _tokenDeltaList(pp.tokens, np.tokens),
            pointsGained: bought.points,
          ));
          handledAction = true;
          break;
        }
      }
    }
  }

  // 3. Reserve card (board or blind deck): reserved.length increased by 1.
  if (!handledAction) {
    for (var p = 0; p < n; p++) {
      final pp = prev.players[p];
      final np = next.players[p];
      if (np.reserved.length == pp.reserved.length + 1) {
        final prevResIds = {for (final c in pp.reserved) c.id};
        CardDef? added;
        for (final c in np.reserved) {
          if (!prevResIds.contains(c.id)) {
            added = c;
            break;
          }
        }
        // Check if any face-up tier slot changed -> board reserve; otherwise blind deck reserve.
        BoardSlotRef? boardSlot;
        CardDef? boardCard;
        CardDef? refill;
        if (added != null) {
          boardSlot = _findBoardSlotForCard(prev, added.id);
          if (boardSlot != null) {
            boardCard = added;
            final afterCard =
                next.decks[boardSlot.pile]!.faceUp[boardSlot.slotIndex];
            if (afterCard != null && afterCard.id != added.id) {
              refill = afterCard;
            }
          }
        }
        int? blindStage;
        if (boardSlot == null) {
          // Determine deck stage from added card's stage or shrunk drawPile.
          if (added != null && added.stage >= 1 && added.stage <= 3) {
            blindStage = added.stage;
          } else {
            for (final s in const [1, 2, 3]) {
              final pk = PileKey.fromStage(s);
              if (next.decks[pk]!.drawPile.length <
                  prev.decks[pk]!.drawPile.length) {
                blindStage = s;
                break;
              }
            }
            blindStage ??= 1;
          }
        }
        final isOppBlind =
            boardSlot == null && viewerIndex != null && p != viewerIndex;
        events.add(ReserveCardFx(
          actorIndex: p,
          actorName: pp.name,
          card: isOppBlind ? null : (boardCard ?? added),
          boardSlot: boardSlot,
          blindDeckStage: blindStage,
          refillCard: refill,
          gotMasterBall: np.tokens.master > pp.tokens.master,
        ));
        handledAction = true;
        break;
      }
    }
  }

  // 4. Take or Discard tokens (when no buy/reserve/evolve occurred).
  if (!handledAction) {
    for (var p = 0; p < n; p++) {
      final pp = prev.players[p];
      final np = next.players[p];
      final gained = _tokenDeltaList(np.tokens, pp.tokens);
      final lost = _tokenDeltaList(pp.tokens, np.tokens);
      if (gained.isNotEmpty) {
        events.add(TakeTokensFx(
          actorIndex: p,
          actorName: pp.name,
          tokens: gained,
        ));
        break;
      }
      if (lost.isNotEmpty) {
        events.add(DiscardTokensFx(
          actorIndex: p,
          actorName: pp.name,
          tokens: lost,
        ));
        break;
      }
    }
  }

  // 5. Final-round trigger banner (first time crossing 18 points, unless the
  //    last player in the round ended the match on this exact same move).
  if (prev.endTriggeredByPlayerIndex == null &&
      next.endTriggeredByPlayerIndex != null &&
      !next.isGameOver) {
    final trigIdx = next.endTriggeredByPlayerIndex!;
    events.add(FinalRoundFx(
      triggeredByIndex: trigIdx,
      triggeredByName: next.players[trigIdx].name,
    ));
  }

  // 6. Victory trigger.
  if (!prev.isGameOver && next.isGameOver) {
    final winners = gameWinners(next);
    events.add(VictoryFx(winnerIds: [for (final w in winners) w.id]));
  } else if (prev.currentPlayerIndex != next.currentPlayerIndex &&
      !next.isGameOver) {
    // 7. Turn switch glow.
    events.add(TurnSwitchFx(
      nextPlayerIndex: next.currentPlayerIndex,
      nextPlayerName: next.currentPlayer.name,
    ));
  }

  return events;
}
