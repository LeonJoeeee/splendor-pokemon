// Dataset validation and invariant checks for Splendor: Pokémon.
import 'types.dart';

class DeckValidationResult {
  final bool ok;
  final List<String> errors;
  const DeckValidationResult(this.ok, this.errors);
}

DeckValidationResult validateDeck(List<CardDef> cards) {
  final errors = <String>[];
  final ids = <String>{};
  final speciesStage = <String, int>{};

  for (var i = 0; i < cards.length; i++) {
    final c = cards[i];
    if (c.index != i) {
      errors.add('Card ${c.id} has index ${c.index}, expected $i');
    }
    if (!ids.add(c.id)) errors.add('Duplicate card id: ${c.id}');
    if (c.kind == CardKind.normal) {
      final prev = speciesStage[c.speciesId];
      if (prev != null && prev != c.stage) {
        errors.add('Species ${c.speciesId} has conflicting stages');
      }
      speciesStage[c.speciesId] = c.stage;
      if (c.bonusAmount != 1) {
        errors.add('Normal card ${c.id} must have bonusAmount=1');
      }
      if (c.cost.master > 0) {
        errors.add('Normal card ${c.id} must not require master ball');
      }
    } else {
      if (c.bonusAmount != 2) {
        errors.add('Special card ${c.id} must have bonusAmount=2');
      }
      if (c.cost.master < 1) {
        errors.add('Special card ${c.id} must require master ball');
      }
      if (c.canEvolve) {
        errors.add('Special card ${c.id} must not evolve');
      }
    }
  }

  final byPile = <PileKey, int>{for (final k in allPiles) k: 0};
  for (final c in cards) {
    byPile[c.pileKey] = byPile[c.pileKey]! + 1;
  }
  if (cards.length != 90) errors.add('Expected 90 cards, got ${cards.length}');
  if (byPile[PileKey.tier1] != 35) errors.add('Expected 35 tier1 cards');
  if (byPile[PileKey.tier2] != 30) errors.add('Expected 30 tier2 cards');
  if (byPile[PileKey.tier3] != 15) errors.add('Expected 15 tier3 cards');
  if (byPile[PileKey.rare] != 5) errors.add('Expected 5 rare cards');
  if (byPile[PileKey.legendary] != 5) errors.add('Expected 5 legendary cards');

  for (final c in cards) {
    final hasTo = c.evolvesToSpeciesId != null;
    final hasCost = c.evolveCost != null && c.evolveCost!.total > 0;
    if (hasTo != hasCost) {
      errors.add(
        'Card ${c.id} must specify both evolvesToSpeciesId and positive evolveCost together',
      );
    }
    if (hasTo) {
      final targetStage = speciesStage[c.evolvesToSpeciesId!];
      if (targetStage == null || targetStage != c.stage + 1) {
        errors.add(
          'Card ${c.id} evolves to invalid species ${c.evolvesToSpeciesId}',
        );
      }
    }
  }

  return DeckValidationResult(errors.isEmpty, errors);
}

int totalTokensInPlay(GameState state) {
  var total = state.tokenPool.total;
  for (final p in state.players) {
    total += p.tokens.total;
  }
  return total;
}

int totalCardsInPlay(GameState state) {
  var total = 0;
  for (final k in allPiles) {
    final d = state.decks[k]!;
    total += d.drawPile.length;
    for (final c in d.faceUp) {
      if (c != null) total += 1;
    }
  }
  for (final p in state.players) {
    total += p.purchased.length + p.reserved.length + p.evolved.length;
  }
  return total;
}
