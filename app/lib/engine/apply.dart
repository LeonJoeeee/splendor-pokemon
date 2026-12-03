// Pure reducer: applyAction(state, action) -> new GameState (matches src/engine/apply.ts).
import 'buy.dart';
import 'derive.dart';
import 'moves.dart';
import 'rng.dart';
import 'types.dart';

class _FaceUpLocation {
  final PileKey pile;
  final int slot;
  final CardDef card;
  const _FaceUpLocation(this.pile, this.slot, this.card);
}

_FaceUpLocation? _findFaceUp(Map<PileKey, DeckState> decks, String cardId) {
  for (final pile in allPiles) {
    final faceUp = decks[pile]!.faceUp;
    for (var i = 0; i < faceUp.length; i++) {
      final c = faceUp[i];
      if (c != null && c.id == cardId) {
        return _FaceUpLocation(pile, i, c);
      }
    }
  }
  return null;
}

void _refill(Map<PileKey, DeckState> decks, PileKey pile, int slot) {
  final d = decks[pile]!;
  d.faceUp[slot] = d.drawPile.isNotEmpty ? d.drawPile.removeAt(0) : null;
}

/// Players still tied after points, evolved count, and total owned-card count.
List<PlayerState> gameWinners(GameState state) {
  var maxP = -1;
  for (final p in state.players) {
    if (p.points > maxP) maxP = p.points;
  }
  var contenders = state.players.where((p) => p.points == maxP).toList();

  var maxEvo = -1;
  for (final p in contenders) {
    if (p.evolved.length > maxEvo) maxEvo = p.evolved.length;
  }
  contenders = contenders.where((p) => p.evolved.length == maxEvo).toList();

  var maxOwned = -1;
  for (final p in contenders) {
    if (p.totalOwnedCount > maxOwned) maxOwned = p.totalOwnedCount;
  }
  return contenders.where((p) => p.totalOwnedCount == maxOwned).toList();
}

GameState _finishGame(GameState state, {bool stalemate = false}) {
  final log = List<String>.of(state.log);
  if (stalemate) {
    log.add('僵局:连续 $stalemateLimit 回合无人推进,按当前分数判定。');
  }
  final winners = gameWinners(state);
  final maxP = winners.first.points;
  log.add(
    winners.length > 1
        ? '平局共享胜利:${winners.map((w) => w.name).join('、')}($maxP 分)'
        : '${winners.first.name} 获胜!($maxP 分)',
  );
  return state.copyWith(
    isGameOver: true,
    winnerId: winners.first.id,
    log: log,
  );
}

GameState _advanceTurn(GameState state) {
  var nextState = state.copyWith(awaitingEvolve: false);
  final n = nextState.players.length;
  var endTriggered = nextState.endTriggeredByPlayerIndex;
  final log = List<String>.of(nextState.log);

  if (endTriggered == null) {
    final reacher = nextState.players.indexWhere((p) => p.points >= winThreshold);
    if (reacher >= 0) {
      endTriggered = reacher;
      log.add('${nextState.players[reacher].name} 达到 $winThreshold 分,进入最终回合!');
    }
  }

  final nextIdx = (nextState.currentPlayerIndex + 1) % n;
  final nextTurn = nextState.turnNumber + 1;
  nextState = nextState.copyWith(
    endTriggeredByPlayerIndex: endTriggered,
    turnNumber: nextTurn,
    log: log,
  );

  if (nextIdx == nextState.roundStartIndex &&
      nextState.players.any((p) => p.points >= winThreshold)) {
    return _finishGame(nextState);
  }
  if (nextState.turnNumber - nextState.lastProgressTurn > stalemateLimit) {
    return _finishGame(nextState, stalemate: true);
  }
  return nextState.copyWith(currentPlayerIndex: nextIdx);
}

GameState _enterEvolveOrAdvance(GameState state) {
  final me = state.currentPlayer;
  if (legalEvolutions(state, me).isNotEmpty) {
    return state.copyWith(awaitingEvolve: true);
  }
  return _advanceTurn(state);
}

/// Validates and applies any legal GameAction (including arbitrary valid human discards).
GameState applyAction(GameState prev, GameAction action) {
  if (prev.isGameOver) throw const GameRuleException('对局已结束');

  if (prev.awaitingDiscard && action is! DiscardAction) {
    throw const GameRuleException('需先弃牌至 10');
  }
  if (prev.awaitingEvolve &&
      action is! EvolveAction &&
      action is! EndTurnAction) {
    throw const GameRuleException('回合末:只能进化或结束回合');
  }
  if ((action is EvolveAction || action is EndTurnAction) &&
      !prev.awaitingEvolve) {
    throw const GameRuleException('当前不在回合末进化阶段');
  }

  final players = List<PlayerState>.of(prev.players);
  final decks = <PileKey, DeckState>{
    for (final k in allPiles) k: prev.decks[k]!.copyWith(),
  };
  final log = List<String>.of(prev.log);
  final idx = prev.currentPlayerIndex;
  var me = players[idx];
  var pool = prev.tokenPool;
  var lastProgress = prev.lastProgressTurn;
  var awaitingDiscard = prev.awaitingDiscard;

  switch (action) {
    case TakeThreeAction(:final colors):
      if (colors.toSet().length != colors.length) {
        throw const GameRuleException('取不同色:颜色须互异');
      }
      if (colors.isEmpty || colors.length > 3) {
        throw GameRuleException('取不同色:应取 1~3 种,收到 ${colors.length}');
      }
      for (final c in colors) {
        if (pool.ofColor(c) <= 0) {
          throw GameRuleException('供给区无 ${c.key}');
        }
        pool = pool.addColor(c, -1);
        me = me.copyWith(tokens: me.tokens.addColor(c, 1));
      }

    case TakeTwoAction(:final color):
      if (pool.ofColor(color) < takeTwoMinPile) {
        throw const GameRuleException('取 2 同色要求该堆 ≥$takeTwoMinPile');
      }
      pool = pool.addColor(color, -2);
      me = me.copyWith(tokens: me.tokens.addColor(color, 2));

    case ReserveAction(:final cardId, :final deckStage):
      if (me.reserved.length >= maxReserved) {
        throw const GameRuleException('预订区已满($maxReserved)');
      }
      late final CardDef card;
      var isBlind = false;
      if (cardId != null) {
        final found = _findFaceUp(decks, cardId);
        if (found == null) throw const GameRuleException('预订目标不在展示区');
        if (found.card.kind != CardKind.normal) {
          throw const GameRuleException('稀有/传说卡不可预订');
        }
        card = found.card;
        _refill(decks, found.pile, found.slot);
      } else {
        if (deckStage != 1 && deckStage != 2 && deckStage != 3) {
          throw const GameRuleException('只能盲抽普通阶');
        }
        final deck = decks[PileKey.fromStage(deckStage!)]!;
        if (deck.drawPile.isEmpty) throw const GameRuleException('该层牌库已空');
        card = deck.drawPile.removeAt(0);
        isBlind = true;
      }
      final newReserved = List<CardDef>.of(me.reserved)..add(card);
      final newBlind = Set<String>.of(me.blindReservedIds);
      if (isBlind) newBlind.add(card.id);
      var newTokens = me.tokens;
      if (pool.master > 0) {
        pool = pool.addToken(PayableToken.master, -1);
        newTokens = newTokens.addToken(PayableToken.master, 1);
      }
      me = me.copyWith(
        reserved: newReserved,
        blindReservedIds: newBlind,
        tokens: newTokens,
      );

    case BuyAction(:final cardId, :final fromReserved):
      late final CardDef card;
      _FaceUpLocation? from;
      var reserved = List<CardDef>.of(me.reserved);
      var blindIds = Set<String>.of(me.blindReservedIds);

      if (!fromReserved) {
        final found = _findFaceUp(decks, cardId);
        if (found == null) throw const GameRuleException('购买目标不在展示区');
        card = found.card;
        from = found;
      } else {
        final i = reserved.indexWhere((c) => c.id == cardId);
        if (i < 0) throw const GameRuleException('购买目标不在预订区');
        card = reserved.removeAt(i);
        blindIds.remove(card.id);
      }

      final pay = computePayment(me, card);
      if (pay == null) {
        throw GameRuleException('${me.name} 无法负担 ${card.nameZh}');
      }

      final newTokens = me.tokens - pay.payment;
      pool = pool + pay.payment;
      if (from != null) _refill(decks, from.pile, from.slot);

      final purchased = List<CardDef>.of(me.purchased)..add(card);
      me = refreshPlayerDerived(
        me.copyWith(
          tokens: newTokens,
          purchased: purchased,
          reserved: reserved,
          blindReservedIds: blindIds,
        ),
      );
      lastProgress = prev.turnNumber;
      log.add(
        '${me.name} 捕捉 ${card.nameZh}(${card.points}分${pay.masterSpent > 0 ? ',大师球-${pay.masterSpent}' : ''})',
      );

    case DiscardAction(:final tokens):
      if (!awaitingDiscard) throw const GameRuleException('当前无需弃牌');
      final excess = me.tokens.total - handLimit;
      var sum = 0;
      for (final t in payableOrder) {
        final v = tokens[t];
        if (v < 0) throw GameRuleException('弃牌不可为负:${t.key}');
        if (v > me.tokens[t]) throw GameRuleException('弃牌超出持有:${t.key}');
        sum += v;
      }
      if (sum != excess) {
        throw GameRuleException('需弃 $excess 个,收到 $sum');
      }
      me = me.copyWith(tokens: me.tokens - tokens);
      pool = pool + tokens;
      awaitingDiscard = false;

    case EvolveAction(:final fromCardId, :final toCardId):
      final fromIdx = me.purchased.indexWhere((c) => c.id == fromCardId);
      if (fromIdx < 0) throw const GameRuleException('进化来源不在你的桌面');
      final x = me.purchased[fromIdx];
      if (!x.canEvolve) throw const GameRuleException('该卡不可进化');
      if (!me.bonuses.meets(x.evolveCost!)) {
        throw const GameRuleException('永久加成不满足进化需求');
      }

      CardDef? target;
      _FaceUpLocation? from;
      var reserved = List<CardDef>.of(me.reserved);
      var blindIds = Set<String>.of(me.blindReservedIds);

      final found = _findFaceUp(decks, toCardId);
      if (found != null) {
        target = found.card;
        from = found;
      } else if (prev.config.evolveFromReserved) {
        final i = reserved.indexWhere((c) => c.id == toCardId);
        if (i >= 0) {
          target = reserved.removeAt(i);
          blindIds.remove(target.id);
        }
      }
      if (target == null) throw const GameRuleException('进化目标不可用');
      if (target.kind != CardKind.normal ||
          target.speciesId != x.evolvesToSpeciesId) {
        throw const GameRuleException('进化目标物种不符');
      }

      final purchased = List<CardDef>.of(me.purchased)..removeAt(fromIdx);
      final evolved = List<CardDef>.of(me.evolved)..add(x);
      if (from != null) _refill(decks, from.pile, from.slot);
      purchased.add(target);

      me = refreshPlayerDerived(
        me.copyWith(
          purchased: purchased,
          reserved: reserved,
          blindReservedIds: blindIds,
          evolved: evolved,
        ),
      );
      lastProgress = prev.turnNumber;
      log.add('${me.name} 进化 ${x.nameZh} → ${target.nameZh}(免费)');

    case EndTurnAction():
      break;
  }

  players[idx] = me;
  final updated = prev.copyWith(
    players: players,
    tokenPool: pool,
    decks: decks,
    lastProgressTurn: lastProgress,
    awaitingDiscard: awaitingDiscard,
    log: log,
  );

  if (action is DiscardAction) {
    return _enterEvolveOrAdvance(updated);
  }
  if (action is EvolveAction || action is EndTurnAction) {
    return _advanceTurn(updated);
  }
  if (me.tokens.total > handLimit) {
    return updated.copyWith(awaitingDiscard: true);
  }
  return _enterEvolveOrAdvance(updated);
}

/// Validates whether [action] is legal in [state] without mutating state.
bool isValidAction(GameState state, GameAction action) {
  try {
    applyAction(state, action);
    return true;
  } on GameRuleException {
    return false;
  }
}

/// Safety net: skips the current player's turn when no legal action exists.
GameState passTurn(GameState prev) {
  if (prev.isGameOver) return prev;
  final log = List<String>.of(prev.log)
    ..add('${prev.currentPlayer.name} 无合法动作,跳过');
  return _advanceTurn(prev.copyWith(log: log));
}

/// Produces a fair information-set view for [viewerIndex]:
/// - Never exposes real hidden drawPile order or rngSeed.
/// - When [determinizeSeed] is provided, deterministically resamples unknown
///   hidden drawPile cards (and opponents' blind-reserved cards within their
///   known tier pile) so AI search cannot peek at the real next card.
GameState redactForPlayer(
  GameState state,
  int viewerIndex, {
  int? determinizeSeed,
}) {
  final rng = determinizeSeed != null ? Mulberry32(determinizeSeed) : null;

  // Group hidden cards per pile: drawPile + opponents' blind-reserved cards in that pile.
  final hiddenByPile = <PileKey, List<CardDef>>{
    for (final k in allPiles) k: List<CardDef>.of(state.decks[k]!.drawPile),
  };

  final opponentBlindSlots = <int, List<int>>{};
  for (var i = 0; i < state.players.length; i++) {
    if (i == viewerIndex) continue;
    final p = state.players[i];
    if (p.blindReservedIds.isEmpty) continue;
    final slots = <int>[];
    for (var j = 0; j < p.reserved.length; j++) {
      final card = p.reserved[j];
      if (p.blindReservedIds.contains(card.id)) {
        slots.add(j);
        hiddenByPile[card.pileKey]!.add(card);
      }
    }
    if (slots.isNotEmpty) opponentBlindSlots[i] = slots;
  }

  // Sort deterministically by card index before shuffling so real drawPile order
  // has ZERO influence on the determinized order!
  for (final k in allPiles) {
    hiddenByPile[k]!.sort((a, b) => a.index.compareTo(b.index));
    if (rng != null) {
      rng.shuffleInPlace(hiddenByPile[k]!);
    }
  }

  final newPlayers = List<PlayerState>.of(state.players);
  for (final entry in opponentBlindSlots.entries) {
    final pIdx = entry.key;
    final p = newPlayers[pIdx];
    final newRes = List<CardDef>.of(p.reserved);
    final newBlind = Set<String>.of(p.blindReservedIds);
    // Remove all replaced original IDs first to avoid aliasing when a later slot's
    // original card is sampled into an earlier slot.
    for (final slot in entry.value) {
      newBlind.remove(p.reserved[slot].id);
    }
    for (final slot in entry.value) {
      final orig = p.reserved[slot];
      final sampled = hiddenByPile[orig.pileKey]!.removeLast();
      newRes[slot] = sampled;
      newBlind.add(sampled.id);
    }
    newPlayers[pIdx] = p.copyWith(reserved: newRes, blindReservedIds: newBlind);
  }

  final newDecks = <PileKey, DeckState>{
    for (final k in allPiles)
      k: DeckState(
        key: k,
        drawPile: hiddenByPile[k]!,
        faceUp: List<CardDef?>.of(state.decks[k]!.faceUp),
      ),
  };

  return state.copyWith(
    players: newPlayers,
    decks: newDecks,
    rngSeed: 0,
  );
}
