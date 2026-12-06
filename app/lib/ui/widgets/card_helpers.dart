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

  /// True when the next evolution target is currently available on the face-up
  /// board or in the viewer's reserved hand (subject to `evolveFromReserved`).
  bool get hasAvailableTarget => boardTarget != null || reservedTarget != null;

  /// True when discounts are met AND the evolution target is currently available
  /// on the face-up board or in the viewer's reserved hand (free evolve ready!).
  bool get readyNow => bonusesMet && hasAvailableTarget;

  /// True when the evolution target is already visible on the board or in the
  /// viewer's reserved hand, and only 1 to 2 permanent discounts are still missing.
  bool get isAlmostReady =>
      hasAvailableTarget && !bonusesMet && missingCount <= 2;

  /// 4-tier strategic priority for the Evolution Tracker:
  /// - 0: Ready right now (`readyNow`: bonuses met + target on board/reserved).
  /// - 1: Actionable soon (`isAlmostReady`: target on board/reserved + missing 1..2).
  /// - 2: Bonuses already met, passively waiting for target to flip from deck.
  /// - 3: Remaining items still collecting discounts (or distant board targets).
  int get priorityTier {
    if (readyNow) return 0;
    if (isAlmostReady) return 1;
    if (bonusesMet) return 2;
    return 3;
  }

  CardDef? get availableTarget => boardTarget ?? reservedTarget;

  bool get availableOnBoard => boardTarget != null;

  int get effectiveTargetPoints => (availableTarget ?? targetSample).points;

  /// Net VP gain from evolving (evolution replaces `ownedCard` with `availableTarget` or `targetSample`).
  int get netVpGain => effectiveTargetPoints - ownedCard.points;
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
    // 1. 4-tier strategic priority:
    //    0 = readyNow (bonuses met + target on board/reserved)
    //    1 = isAlmostReady (target on board/reserved + missing 1..2 discounts)
    //    2 = bonusesMet (waiting for target to flip from deck)
    //    3 = remaining (still collecting discounts / distant board targets)
    final cTier = a.priorityTier.compareTo(b.priorityTier);
    if (cTier != 0) return cTier;

    // 2. Within same tier, fewest missing discounts first (e.g. missing 1 before 2).
    final cMiss = a.missingCount.compareTo(b.missingCount);
    if (cMiss != 0) return cMiss;

    // 3. When tied on missing count (e.g. Tier 3 missing 3), visible target first.
    if (a.hasAvailableTarget != b.hasAvailableTarget) {
      return a.hasAvailableTarget ? -1 : 1;
    }

    // 4. Higher net VP gain first, then higher effective target VP.
    final cNet = b.netVpGain.compareTo(a.netVpGain);
    if (cNet != 0) return cNet;
    final cPts = b.effectiveTargetPoints.compareTo(a.effectiveTargetPoints);
    if (cPts != 0) return cPts;

    // 5. On full tie with available targets, contested board target before reserved.
    if (a.availableOnBoard != b.availableOnBoard) {
      return a.availableOnBoard ? -1 : 1;
    }
    return a.ownedCard.id.compareTo(b.ownedCard.id);
  });

  return items;
}

/// Packs priority-sorted evolution items into vertical columns for the adaptive
/// 1-to-2-row horizontally scrollable Evolution Tracker matrix.
///
/// - In 1-row mode: each item occupies its own column left-to-right (`[0], [1], ...`).
/// - In 2-row mode: the initial visible grid (`visibleCols * 2`, e.g., 2x2 or 2x3)
///   is filled row-major so top priorities read naturally across the top row first
///   (`#0, #1, #2` above `#3, #4, #5`), while any additional overflow items
///   (`#6, #7, ...`) pack cleanly into stacked 2-card columns to the right.
List<List<EvolutionProgressItem?>> packEvolutionColumns(
  List<EvolutionProgressItem> items, {
  required int rows,
  required int visibleCols,
}) {
  if (items.isEmpty) return const [];
  final safeRows = math.max(1, math.min(2, rows));
  if (safeRows == 1) {
    return [for (final item in items) [item]];
  }

  final safeVisibleCols = math.max(1, visibleCols);
  final firstPageCount = math.min(items.length, safeVisibleCols * 2);
  final firstPageCols = math.min(safeVisibleCols, firstPageCount);
  final columns = <List<EvolutionProgressItem?>>[];

  for (var c = 0; c < firstPageCols; c++) {
    final top = items[c];
    final bottomIdx = c + firstPageCols;
    final bottom = bottomIdx < firstPageCount ? items[bottomIdx] : null;
    columns.add([top, bottom]);
  }

  for (var idx = firstPageCount; idx < items.length; idx += 2) {
    final top = items[idx];
    final bottom = (idx + 1) < items.length ? items[idx + 1] : null;
    columns.add([top, bottom]);
  }

  return columns;
}

/// Returns non-zero card costs ordered identically across board tiles, reserved
/// slots, and evolution disambiguation chips (colored descending, master last).
List<(PayableToken, int)> sortedCardCosts(CardDef card) {
  final items = <(PayableToken, int)>[];
  for (final c in colorOrder) {
    final n = card.cost.ofColor(c);
    if (n > 0) items.add((PayableToken.fromBallColor(c), n));
  }
  items.sort((a, b) => b.$2.compareTo(a.$2));
  if (card.cost.master > 0) {
    items.add((PayableToken.master, card.cost.master));
  }
  return items;
}

/// Enriched legal evolution option for UI rendering:
/// - Deduplicates redundant same-species source cards targeting the same `toCardId`.
/// - Records exact board column (`场上·左1..4`) or reserved slot (`预订 #1..3`).
/// - Assigns matching `A` / `B` tags when 2+ cards of the same target species
///   (e.g., two Lv2 cards of the same Pokémon with different purchase costs)
///   are simultaneously available for evolution.
class EvolutionOptionDisplay {
  final EvolveAction action;
  final CardDef fromCard;
  final CardDef toCard;
  final bool fromReserved;

  /// 1-based column on the board (1..4) when `!fromReserved`,
  /// or 1-based slot in `viewer.reserved` (1..3) when `fromReserved`.
  final int slotNumber;

  /// `'A'`, `'B'`, ... when 2+ legal options target the same `toCard.speciesId`;
  /// `null` when this target species is unique.
  final String? duplicateTag;

  const EvolutionOptionDisplay({
    required this.action,
    required this.fromCard,
    required this.toCard,
    required this.fromReserved,
    required this.slotNumber,
    this.duplicateTag,
  });

  int get netVpGain => toCard.points - fromCard.points;

  String get locationLabel =>
      fromReserved ? '预订 #$slotNumber' : '场上·左$slotNumber';

  String get cardBadgeLabel =>
      duplicateTag != null ? '进化 $duplicateTag' : '进化↑';
}

({bool fromReserved, int pileOrder, int slotIndex})? _locateEvolutionTarget(
  GameState game,
  PlayerState viewer,
  String toCardId,
) {
  for (var pIdx = 0; pIdx < allPiles.length; pIdx++) {
    final faceUp = game.decks[allPiles[pIdx]]!.faceUp;
    for (var sIdx = 0; sIdx < faceUp.length; sIdx++) {
      final card = faceUp[sIdx];
      if (card != null && card.id == toCardId) {
        return (fromReserved: false, pileOrder: pIdx, slotIndex: sIdx);
      }
    }
  }
  for (var rIdx = 0; rIdx < viewer.reserved.length; rIdx++) {
    if (viewer.reserved[rIdx].id == toCardId) {
      return (fromReserved: true, pileOrder: allPiles.length, slotIndex: rIdx);
    }
  }
  return null;
}

/// Builds deterministic, deduplicated evolution choices with location metadata
/// and `A`/`B` disambiguation tags whenever duplicate same-species targets exist.
List<EvolutionOptionDisplay> buildEvolutionOptionDisplays(
  GameState game,
  PlayerState viewer,
) {
  final raw = legalEvolutions(game, viewer);
  if (raw.isEmpty) return const [];

  // Deduplicate identical (fromCard.speciesId, toCardId) pairs — owning two
  // copies of the same pre-evolution species yields identical game states when
  // evolving into the same target card.
  final bestByKey = <String, (EvolveAction, CardDef, CardDef)>{};
  final keyOrder = <String>[];
  for (final evo in raw) {
    final fromCard = cardById[evo.fromCardId];
    final toCard = cardById[evo.toCardId];
    if (fromCard == null || toCard == null) continue;
    final key = '${fromCard.speciesId}::${toCard.id}';
    final existing = bestByKey[key];
    if (existing == null) {
      keyOrder.add(key);
      bestByKey[key] = (evo, fromCard, toCard);
    } else if (fromCard.points < existing.$2.points) {
      bestByKey[key] = (evo, fromCard, toCard);
    }
  }

  // Group by target species so duplicate choices (A / B) always sit adjacent.
  final speciesOrder = <String>[];
  final bySpecies = <String,
      List<({
        EvolveAction action,
        CardDef fromCard,
        CardDef toCard,
        bool fromReserved,
        int pileOrder,
        int slotIndex,
      })>>{};

  for (final key in keyOrder) {
    final (action, fromCard, toCard) = bestByKey[key]!;
    final loc = _locateEvolutionTarget(game, viewer, toCard.id);
    if (loc == null) continue;
    final sp = toCard.speciesId;
    final list = bySpecies.putIfAbsent(sp, () {
      speciesOrder.add(sp);
      return [];
    });
    list.add((
      action: action,
      fromCard: fromCard,
      toCard: toCard,
      fromReserved: loc.fromReserved,
      pileOrder: loc.pileOrder,
      slotIndex: loc.slotIndex,
    ));
  }

  final result = <EvolutionOptionDisplay>[];
  for (final sp in speciesOrder) {
    final group = bySpecies[sp]!;
    group.sort((a, b) {
      final cRes = (a.fromReserved ? 1 : 0).compareTo(b.fromReserved ? 1 : 0);
      if (cRes != 0) return cRes;
      final cPile = a.pileOrder.compareTo(b.pileOrder);
      if (cPile != 0) return cPile;
      return a.slotIndex.compareTo(b.slotIndex);
    });
    final hasDuplicate = group.length > 1;
    for (var i = 0; i < group.length; i++) {
      final entry = group[i];
      result.add(EvolutionOptionDisplay(
        action: entry.action,
        fromCard: entry.fromCard,
        toCard: entry.toCard,
        fromReserved: entry.fromReserved,
        slotNumber: entry.slotIndex + 1,
        duplicateTag: hasDuplicate ? String.fromCharCode(65 + i) : null,
      ));
    }
  }
  return result;
}

/// Maps each currently evolvable `toCardId` to its corner badge label
/// (`'进化↑'` when unique, or `'进化 A'` / `'进化 B'` when duplicate species exist).
Map<String, String> buildEvolutionTargetBadges(
  GameState game,
  PlayerState? viewer,
) {
  if (viewer == null) return const {};
  final options = buildEvolutionOptionDisplays(game, viewer);
  if (options.isEmpty) return const {};
  return {for (final opt in options) opt.toCard.id: opt.cardBadgeLabel};
}
