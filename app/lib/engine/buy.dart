// Purchase (capture) cost & canonical master-ball payment calculation.
import 'types.dart';

ColorVector resolveColorCostAfterBonuses(PlayerState player, CardDef card) {
  int need(BallColor c) {
    final v = card.cost.ofColor(c) - player.bonuses[c];
    return v > 0 ? v : 0;
  }

  return ColorVector(
    red: need(BallColor.red),
    blue: need(BallColor.blue),
    black: need(BallColor.black),
    pink: need(BallColor.pink),
    yellow: need(BallColor.yellow),
  );
}

/// Computes canonical payment (color tokens first, master balls cover shortfalls +
/// explicit master cost on rare/legendary). Returns null if unaffordable.
BuyResolution? computePayment(PlayerState player, CardDef card) {
  final afterBonuses = resolveColorCostAfterBonuses(player, card);
  var shortfall = 0;

  int payColor(BallColor c) {
    final need = afterBonuses[c];
    final held = player.tokens.ofColor(c);
    final paid = need < held ? need : held;
    shortfall += need - paid;
    return paid;
  }

  final pr = payColor(BallColor.red);
  final pb = payColor(BallColor.blue);
  final pk = payColor(BallColor.black);
  final pp = payColor(BallColor.pink);
  final py = payColor(BallColor.yellow);

  final masterRequired = card.cost.master;
  final masterNeeded = shortfall + masterRequired;
  if (player.tokens.master < masterNeeded) return null;

  final payment = TokenPool(
    red: pr,
    blue: pb,
    black: pk,
    pink: pp,
    yellow: py,
    master: masterNeeded,
  );

  return BuyResolution(
    baseCost: card.cost,
    afterBonuses: afterBonuses,
    masterRequired: masterRequired,
    colorShortfallToMaster: shortfall,
    masterSpent: masterNeeded,
    payment: payment,
  );
}

bool canAfford(PlayerState player, CardDef card) =>
    computePayment(player, card) != null;

/// Computes exact per-token shortfall for UI hints ("still missing 1 red ball").
/// Returns zero if affordable.
TokenPool computeMissingTokens(PlayerState player, CardDef card) {
  final afterBonuses = resolveColorCostAfterBonuses(player, card);
  var freeMaster = player.tokens.master - card.cost.master;
  final missingMaster = freeMaster < 0 ? -freeMaster : 0;
  if (freeMaster < 0) freeMaster = 0;

  var rMiss = 0, bMiss = 0, kMiss = 0, pMiss = 0, yMiss = 0;
  for (final c in colorOrder) {
    var gap = afterBonuses[c] - player.tokens.ofColor(c);
    if (gap <= 0) continue;
    final cover = gap < freeMaster ? gap : freeMaster;
    freeMaster -= cover;
    gap -= cover;
    if (gap > 0) {
      switch (c) {
        case BallColor.red:
          rMiss = gap;
        case BallColor.blue:
          bMiss = gap;
        case BallColor.black:
          kMiss = gap;
        case BallColor.pink:
          pMiss = gap;
        case BallColor.yellow:
          yMiss = gap;
      }
    }
  }
  return TokenPool(
    red: rMiss,
    blue: bMiss,
    black: kMiss,
    pink: pMiss,
    yellow: yMiss,
    master: missingMaster,
  );
}

BuyAction? buildBuyAction(
  PlayerState player,
  CardDef card, {
  required bool fromReserved,
}) {
  final res = computePayment(player, card);
  if (res == null) return null;
  return BuyAction(
    cardId: card.id,
    fromReserved: fromReserved,
    payment: res.payment,
  );
}
