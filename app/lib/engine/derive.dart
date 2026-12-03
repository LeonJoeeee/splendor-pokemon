// Derived player stats: permanent bonuses, owned species, points.
import 'types.dart';

ColorVector computeBonuses(List<CardDef> purchased) {
  var r = 0, b = 0, k = 0, p = 0, y = 0;
  for (final card in purchased) {
    switch (card.bonus) {
      case BallColor.red:
        r += card.bonusAmount;
      case BallColor.blue:
        b += card.bonusAmount;
      case BallColor.black:
        k += card.bonusAmount;
      case BallColor.pink:
        p += card.bonusAmount;
      case BallColor.yellow:
        y += card.bonusAmount;
    }
  }
  return ColorVector(red: r, blue: b, black: k, pink: p, yellow: y);
}

Set<String> computeOwnedSpecies(List<CardDef> purchased) =>
    {for (final card in purchased) card.speciesId};

int computePoints(List<CardDef> purchased) {
  var sum = 0;
  for (final card in purchased) {
    sum += card.points;
  }
  return sum;
}

PlayerState refreshPlayerDerived(PlayerState player) => player.copyWith(
      bonuses: computeBonuses(player.purchased),
      ownedSpecies: computeOwnedSpecies(player.purchased),
      points: computePoints(player.purchased),
    );
