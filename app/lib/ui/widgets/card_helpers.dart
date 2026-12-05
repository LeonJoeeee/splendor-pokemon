// Pure-Dart card & evolution lookup helpers shared across board tiles,
// evolution tracker strip, card detail sheet, and player drawers.
import 'dart:math' as math;

import '../../data/cards.dart';
import '../../engine/engine.dart';

/// Instant first-principles affordability classification for any card.
enum CardBuyStatus {
  /// Cannot be purchased right now with viewer's bonuses + tokens.
  unavailable,

  /// Purchasable right now, requiring >= 1 Master Ball to cover shortfall.
  viaMaster,

  /// Purchasable right now using ONLY permanent discounts + colored Pokéballs (no Master Ball).
  direct,
}

CardBuyStatus evaluateCardBuyStatus(PlayerState? viewer, CardDef card) {
  if (viewer == null) return CardBuyStatus.unavailable;
  final pay = computePayment(viewer, card);
  if (pay == null) return CardBuyStatus.unavailable;
  return pay.payment.master == 0
      ? CardBuyStatus.direct
      : CardBuyStatus.viaMaster;
}

final Map<String, CardDef> _speciesSampleById = () {
  final map = <String, CardDef>{};
  for (final c in allCards) {
    map.putIfAbsent(c.speciesId, () => c);
  }
  return map;
}();

/// Returns a representative CardDef (dexId, nameZh, bonus, points) for a speciesId.
CardDef? speciesRepresentative(String? speciesId) {
  if (speciesId == null) return null;
  return _speciesSampleById[speciesId];
}

/// Extracts the single (or primary) required bonus color & count from `card.evolveCost`.
/// All 65 evolvable cards in Splendor: Pokémon have a single-color evolveCost (2, 3, or 4).
(BallColor, int)? primaryEvolveRequirement(CardDef card) {
  final req = card.evolveCost;
  if (!card.canEvolve || req == null) return null;
  for (final c in colorOrder) {
    final n = req[c];
    if (n > 0) return (c, n);
  }
  return null;
}

/// Live evolution progress record for an owned evolvable Pokémon in `viewer.purchased`.
class EvolutionProgressItem {
  final CardDef ownedCard;
  final CardDef targetSample;
  final BallColor requiredColor;
  final int requiredCount;
  final int currentCount;
  final int missingCount;
  final bool bonusesMet;
  final CardDef? boardTarget;
  final CardDef? reservedTarget;

  const EvolutionProgressItem({
    required this.ownedCard,
    required this.targetSample,
    required this.requiredColor,
    required this.requiredCount,
    required this.currentCount,
    required this.missingCount,
    required this.bonusesMet,
    required this.boardTarget,
    required this.reservedTarget,
  });

  /// True when discounts are met AND the evolution target is currently available
  /// on the face-up board or in the viewer's reserved hand (free evolve ready!).
  bool get readyNow => bonusesMet && (boardTarget != null || reservedTarget != null);

  CardDef? get availableTarget => boardTarget ?? reservedTarget;

  bool get availableOnBoard => boardTarget != null;

  /// Net VP gain from evolving (evolution replaces `ownedCard` with `availableTarget` or `targetSample`).
  int get netVpGain => (availableTarget ?? targetSample).points - ownedCard.points;
}

/// Builds the filtered, priority-sorted list of ONLY evolvable Pokémon currently
/// owned by [viewer]. Maxed-out final forms and non-evolvable cards are excluded.
List<EvolutionProgressItem> buildEvolutionProgress(
  GameState game,
  PlayerState viewer,
) {
  final items = <EvolutionProgressItem>[];
  for (final card in viewer.purchased) {
    if (!card.canEvolve) continue;
    final req = primaryEvolveRequirement(card);
    final targetSample = speciesRepresentative(card.evolvesToSpeciesId);
    if (req == null || targetSample == null) continue;

    final reqColor = req.$1;
    final reqCount = req.$2;
    final current = viewer.bonuses[reqColor];
    final missing = math.max(0, reqCount - current);
    final met = viewer.bonuses.meets(card.evolveCost!);

    CardDef? boardTarget;
    for (final pile in const [PileKey.tier2, PileKey.tier3, PileKey.tier1]) {
      for (final slot in game.decks[pile]!.faceUp) {
        if (slot != null && slot.speciesId == card.evolvesToSpeciesId) {
          if (boardTarget == null || slot.points > boardTarget.points) {
            boardTarget = slot;
          }
        }
      }
    }

    CardDef? reservedTarget;
    if (game.config.evolveFromReserved) {
      for (final res in viewer.reserved) {
        if (res.speciesId == card.evolvesToSpeciesId) {
          if (reservedTarget == null || res.points > reservedTarget.points) {
            reservedTarget = res;
          }
        }
      }
    }

    items.add(EvolutionProgressItem(
      ownedCard: card,
      targetSample: targetSample,
      requiredColor: reqColor,
      requiredCount: reqCount,
      currentCount: current,
      missingCount: missing,
      bonusesMet: met,
      boardTarget: boardTarget,
      reservedTarget: reservedTarget,
    ));
  }

  items.sort((a, b) {
    // 1. Immediately evolvable (bonuses met + target on board/reserved) first.
    if (a.readyNow != b.readyNow) return a.readyNow ? -1 : 1;
    // 2. Bonuses met (waiting for target to appear) second.
    if (a.bonusesMet != b.bonusesMet) return a.bonusesMet ? -1 : 1;
    // 3. Closest to completion (fewest missing permanent bonuses) third.
    final cMiss = a.missingCount.compareTo(b.missingCount);
    if (cMiss != 0) return cMiss;
    // 4. Higher net VP gain first, then higher target VP.
    final cNet = b.netVpGain.compareTo(a.netVpGain);
    if (cNet != 0) return cNet;
    return b.targetSample.points.compareTo(a.targetSample.points);
  });

  return items;
}
