// Pure Dart rules types for Splendor: Pokémon (1:1 contract with src/engine/types.ts).

enum BallColor {
  red,
  blue,
  black,
  pink,
  yellow;

  String get key => name;

  static BallColor fromKey(String key) {
    for (final c in values) {
      if (c.name == key) return c;
    }
    throw ArgumentError('Unknown BallColor: $key');
  }
}

enum PayableToken {
  red,
  blue,
  black,
  pink,
  yellow,
  master;

  String get key => name;

  BallColor? get asBallColor => switch (this) {
        PayableToken.red => BallColor.red,
        PayableToken.blue => BallColor.blue,
        PayableToken.black => BallColor.black,
        PayableToken.pink => BallColor.pink,
        PayableToken.yellow => BallColor.yellow,
        PayableToken.master => null,
      };

  static PayableToken fromBallColor(BallColor c) => switch (c) {
        BallColor.red => PayableToken.red,
        BallColor.blue => PayableToken.blue,
        BallColor.black => PayableToken.black,
        BallColor.pink => PayableToken.pink,
        BallColor.yellow => PayableToken.yellow,
      };

  static PayableToken fromKey(String key) {
    for (final t in values) {
      if (t.name == key) return t;
    }
    throw ArgumentError('Unknown PayableToken: $key');
  }
}

enum CardKind {
  normal,
  rare,
  legendary;

  String get key => name;
}

enum PileKey {
  tier1,
  tier2,
  tier3,
  rare,
  legendary;

  String get wireKey => switch (this) {
        PileKey.tier1 => '1',
        PileKey.tier2 => '2',
        PileKey.tier3 => '3',
        PileKey.rare => 'rare',
        PileKey.legendary => 'legendary',
      };

  bool get isNormalTier =>
      this == PileKey.tier1 || this == PileKey.tier2 || this == PileKey.tier3;

  int? get stageNumber => switch (this) {
        PileKey.tier1 => 1,
        PileKey.tier2 => 2,
        PileKey.tier3 => 3,
        _ => null,
      };

  static PileKey fromStage(int stage) => switch (stage) {
        1 => PileKey.tier1,
        2 => PileKey.tier2,
        3 => PileKey.tier3,
        _ => throw ArgumentError('Invalid stage: $stage'),
      };

  static PileKey fromWireKey(String key) => switch (key) {
        '1' => PileKey.tier1,
        '2' => PileKey.tier2,
        '3' => PileKey.tier3,
        'rare' => PileKey.rare,
        'legendary' => PileKey.legendary,
        _ => throw ArgumentError('Unknown PileKey: $key'),
      };
}

const List<BallColor> colorOrder = BallColor.values;
const List<PayableToken> payableOrder = PayableToken.values;
const List<PileKey> allPiles = PileKey.values;
const List<PileKey> tierPiles = [PileKey.tier1, PileKey.tier2, PileKey.tier3];

const int winThreshold = 18;
const int handLimit = 10;
const int maxReserved = 3;
const int takeTwoMinPile = 4;
const int masterSupply = 5;
const int tierSlots = 4;
const int specialSlots = 1;
const int stalemateLimit = 100;

int colorSupplyForPlayers(int playerCount) => switch (playerCount) {
      2 => 4,
      3 => 5,
      4 => 7,
      _ => throw ArgumentError('Player count must be 2-4, got $playerCount'),
    };

class ColorVector {
  final int red;
  final int blue;
  final int black;
  final int pink;
  final int yellow;

  const ColorVector({
    this.red = 0,
    this.blue = 0,
    this.black = 0,
    this.pink = 0,
    this.yellow = 0,
  });

  static const ColorVector zero = ColorVector();

  int operator [](BallColor color) => switch (color) {
        BallColor.red => red,
        BallColor.blue => blue,
        BallColor.black => black,
        BallColor.pink => pink,
        BallColor.yellow => yellow,
      };

  int get total => red + blue + black + pink + yellow;

  bool meets(ColorVector need) =>
      red >= need.red &&
      blue >= need.blue &&
      black >= need.black &&
      pink >= need.pink &&
      yellow >= need.yellow;

  ColorVector addColor(BallColor color, int delta) => switch (color) {
        BallColor.red => copyWith(red: red + delta),
        BallColor.blue => copyWith(blue: blue + delta),
        BallColor.black => copyWith(black: black + delta),
        BallColor.pink => copyWith(pink: pink + delta),
        BallColor.yellow => copyWith(yellow: yellow + delta),
      };

  ColorVector copyWith({
    int? red,
    int? blue,
    int? black,
    int? pink,
    int? yellow,
  }) =>
      ColorVector(
        red: red ?? this.red,
        blue: blue ?? this.blue,
        black: black ?? this.black,
        pink: pink ?? this.pink,
        yellow: yellow ?? this.yellow,
      );

  List<int> toList() => [red, blue, black, pink, yellow];

  factory ColorVector.fromList(List<int> v) => ColorVector(
        red: v[0],
        blue: v[1],
        black: v[2],
        pink: v[3],
        yellow: v[4],
      );

  @override
  bool operator ==(Object other) =>
      other is ColorVector &&
      red == other.red &&
      blue == other.blue &&
      black == other.black &&
      pink == other.pink &&
      yellow == other.yellow;

  @override
  int get hashCode => Object.hash(red, blue, black, pink, yellow);

  @override
  String toString() => 'ColorVector(r:$red,b:$blue,k:$black,p:$pink,y:$yellow)';
}

class TokenPool {
  final int red;
  final int blue;
  final int black;
  final int pink;
  final int yellow;
  final int master;

  const TokenPool({
    this.red = 0,
    this.blue = 0,
    this.black = 0,
    this.pink = 0,
    this.yellow = 0,
    this.master = 0,
  });

  static const TokenPool zero = TokenPool();

  int operator [](PayableToken token) => switch (token) {
        PayableToken.red => red,
        PayableToken.blue => blue,
        PayableToken.black => black,
        PayableToken.pink => pink,
        PayableToken.yellow => yellow,
        PayableToken.master => master,
      };

  int ofColor(BallColor color) => switch (color) {
        BallColor.red => red,
        BallColor.blue => blue,
        BallColor.black => black,
        BallColor.pink => pink,
        BallColor.yellow => yellow,
      };

  int get total => red + blue + black + pink + yellow + master;

  TokenPool addToken(PayableToken token, int delta) => switch (token) {
        PayableToken.red => copyWith(red: red + delta),
        PayableToken.blue => copyWith(blue: blue + delta),
        PayableToken.black => copyWith(black: black + delta),
        PayableToken.pink => copyWith(pink: pink + delta),
        PayableToken.yellow => copyWith(yellow: yellow + delta),
        PayableToken.master => copyWith(master: master + delta),
      };

  TokenPool addColor(BallColor color, int delta) =>
      addToken(PayableToken.fromBallColor(color), delta);

  TokenPool operator +(TokenPool other) => TokenPool(
        red: red + other.red,
        blue: blue + other.blue,
        black: black + other.black,
        pink: pink + other.pink,
        yellow: yellow + other.yellow,
        master: master + other.master,
      );

  TokenPool operator -(TokenPool other) => TokenPool(
        red: red - other.red,
        blue: blue - other.blue,
        black: black - other.black,
        pink: pink - other.pink,
        yellow: yellow - other.yellow,
        master: master - other.master,
      );

  TokenPool copyWith({
    int? red,
    int? blue,
    int? black,
    int? pink,
    int? yellow,
    int? master,
  }) =>
      TokenPool(
        red: red ?? this.red,
        blue: blue ?? this.blue,
        black: black ?? this.black,
        pink: pink ?? this.pink,
        yellow: yellow ?? this.yellow,
        master: master ?? this.master,
      );

  List<int> toList() => [red, blue, black, pink, yellow, master];

  factory TokenPool.fromList(List<int> v) => TokenPool(
        red: v[0],
        blue: v[1],
        black: v[2],
        pink: v[3],
        yellow: v[4],
        master: v[5],
      );

  Map<String, int> toJson() => {
        'red': red,
        'blue': blue,
        'black': black,
        'pink': pink,
        'yellow': yellow,
        'master': master,
      };

  factory TokenPool.fromJson(Map<String, dynamic> j) => TokenPool(
        red: (j['red'] as num?)?.toInt() ?? 0,
        blue: (j['blue'] as num?)?.toInt() ?? 0,
        black: (j['black'] as num?)?.toInt() ?? 0,
        pink: (j['pink'] as num?)?.toInt() ?? 0,
        yellow: (j['yellow'] as num?)?.toInt() ?? 0,
        master: (j['master'] as num?)?.toInt() ?? 0,
      );

  @override
  bool operator ==(Object other) =>
      other is TokenPool &&
      red == other.red &&
      blue == other.blue &&
      black == other.black &&
      pink == other.pink &&
      yellow == other.yellow &&
      master == other.master;

  @override
  int get hashCode => Object.hash(red, blue, black, pink, yellow, master);

  @override
  String toString() =>
      'TokenPool(r:$red,b:$blue,k:$black,p:$pink,y:$yellow,m:$master)';
}

class CardDef {
  final int index;
  final String id;
  final String speciesId;
  final String name;
  final String nameZh;
  final int dexId;
  final CardKind kind;
  final int stage;
  final TokenPool cost;
  final BallColor bonus;
  final int bonusAmount;
  final int points;
  final ColorVector? evolveCost;
  final String? evolvesToSpeciesId;

  const CardDef({
    required this.index,
    required this.id,
    required this.speciesId,
    required this.name,
    required this.nameZh,
    required this.dexId,
    required this.kind,
    required this.stage,
    required this.cost,
    required this.bonus,
    required this.bonusAmount,
    required this.points,
    this.evolveCost,
    this.evolvesToSpeciesId,
  });

  PileKey get pileKey => switch (kind) {
        CardKind.rare => PileKey.rare,
        CardKind.legendary => PileKey.legendary,
        CardKind.normal => PileKey.fromStage(stage),
      };

  bool get canEvolve =>
      kind == CardKind.normal &&
      stage < 3 &&
      evolveCost != null &&
      evolvesToSpeciesId != null;

  @override
  bool operator ==(Object other) => other is CardDef && id == other.id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'CardDef($id, $nameZh)';
}

class GameConfig {
  final bool evolveFromReserved;

  const GameConfig({this.evolveFromReserved = true});

  @override
  bool operator ==(Object other) =>
      other is GameConfig && evolveFromReserved == other.evolveFromReserved;

  @override
  int get hashCode => evolveFromReserved.hashCode;
}

class PlayerSeed {
  final String id;
  final String name;
  final bool isAI;

  const PlayerSeed({
    required this.id,
    required this.name,
    required this.isAI,
  });
}

class PlayerState {
  final String id;
  final String name;
  final bool isAI;
  final TokenPool tokens;
  final List<CardDef> purchased;
  final List<CardDef> reserved;
  final List<CardDef> evolved;
  final Set<String> blindReservedIds;
  final ColorVector bonuses;
  final Set<String> ownedSpecies;
  final int points;

  const PlayerState({
    required this.id,
    required this.name,
    required this.isAI,
    required this.tokens,
    required this.purchased,
    required this.reserved,
    required this.evolved,
    required this.blindReservedIds,
    required this.bonuses,
    required this.ownedSpecies,
    required this.points,
  });

  int get totalOwnedCount => purchased.length + evolved.length;

  PlayerState copyWith({
    String? name,
    bool? isAI,
    TokenPool? tokens,
    List<CardDef>? purchased,
    List<CardDef>? reserved,
    List<CardDef>? evolved,
    Set<String>? blindReservedIds,
    ColorVector? bonuses,
    Set<String>? ownedSpecies,
    int? points,
  }) =>
      PlayerState(
        id: id,
        name: name ?? this.name,
        isAI: isAI ?? this.isAI,
        tokens: tokens ?? this.tokens,
        purchased: purchased ?? List<CardDef>.of(this.purchased),
        reserved: reserved ?? List<CardDef>.of(this.reserved),
        evolved: evolved ?? List<CardDef>.of(this.evolved),
        blindReservedIds:
            blindReservedIds ?? Set<String>.of(this.blindReservedIds),
        bonuses: bonuses ?? this.bonuses,
        ownedSpecies: ownedSpecies ?? Set<String>.of(this.ownedSpecies),
        points: points ?? this.points,
      );
}

class DeckState {
  final PileKey key;
  final List<CardDef> drawPile;
  final List<CardDef?> faceUp;

  const DeckState({
    required this.key,
    required this.drawPile,
    required this.faceUp,
  });

  DeckState copyWith({
    List<CardDef>? drawPile,
    List<CardDef?>? faceUp,
  }) =>
      DeckState(
        key: key,
        drawPile: drawPile ?? List<CardDef>.of(this.drawPile),
        faceUp: faceUp ?? List<CardDef?>.of(this.faceUp),
      );
}

class GameState {
  final List<PlayerState> players;
  final int currentPlayerIndex;
  final TokenPool tokenPool;
  final Map<PileKey, DeckState> decks;
  final int turnNumber;
  final int roundStartIndex;
  final int lastProgressTurn;
  final GameConfig config;
  final int? endTriggeredByPlayerIndex;
  final bool isGameOver;
  final String? winnerId;
  final bool awaitingDiscard;
  final bool awaitingEvolve;
  final int rngSeed;
  final List<String> log;

  const GameState({
    required this.players,
    required this.currentPlayerIndex,
    required this.tokenPool,
    required this.decks,
    required this.turnNumber,
    required this.roundStartIndex,
    required this.lastProgressTurn,
    required this.config,
    required this.endTriggeredByPlayerIndex,
    required this.isGameOver,
    required this.winnerId,
    required this.awaitingDiscard,
    required this.awaitingEvolve,
    required this.rngSeed,
    required this.log,
  });

  PlayerState get currentPlayer => players[currentPlayerIndex];

  GameState copyWith({
    List<PlayerState>? players,
    int? currentPlayerIndex,
    TokenPool? tokenPool,
    Map<PileKey, DeckState>? decks,
    int? turnNumber,
    int? roundStartIndex,
    int? lastProgressTurn,
    GameConfig? config,
    Object? endTriggeredByPlayerIndex = _sentinel,
    bool? isGameOver,
    Object? winnerId = _sentinel,
    bool? awaitingDiscard,
    bool? awaitingEvolve,
    int? rngSeed,
    List<String>? log,
  }) =>
      GameState(
        players: players ?? List<PlayerState>.of(this.players),
        currentPlayerIndex: currentPlayerIndex ?? this.currentPlayerIndex,
        tokenPool: tokenPool ?? this.tokenPool,
        decks: decks ??
            {
              for (final k in allPiles) k: this.decks[k]!.copyWith(),
            },
        turnNumber: turnNumber ?? this.turnNumber,
        roundStartIndex: roundStartIndex ?? this.roundStartIndex,
        lastProgressTurn: lastProgressTurn ?? this.lastProgressTurn,
        config: config ?? this.config,
        endTriggeredByPlayerIndex:
            identical(endTriggeredByPlayerIndex, _sentinel)
                ? this.endTriggeredByPlayerIndex
                : endTriggeredByPlayerIndex as int?,
        isGameOver: isGameOver ?? this.isGameOver,
        winnerId: identical(winnerId, _sentinel)
            ? this.winnerId
            : winnerId as String?,
        awaitingDiscard: awaitingDiscard ?? this.awaitingDiscard,
        awaitingEvolve: awaitingEvolve ?? this.awaitingEvolve,
        rngSeed: rngSeed ?? this.rngSeed,
        log: log ?? List<String>.of(this.log),
      );
}

const Object _sentinel = Object();

class BuyResolution {
  final TokenPool baseCost;
  final ColorVector afterBonuses;
  final int masterRequired;
  final int colorShortfallToMaster;
  final int masterSpent;
  final TokenPool payment;

  const BuyResolution({
    required this.baseCost,
    required this.afterBonuses,
    required this.masterRequired,
    required this.colorShortfallToMaster,
    required this.masterSpent,
    required this.payment,
  });
}

class GameRuleException implements Exception {
  final String message;
  const GameRuleException(this.message);

  @override
  String toString() => 'GameRuleException: $message';
}

// ----------------------------- Actions ---------------------------------------

sealed class GameAction {
  const GameAction();

  String get type;
  Map<String, dynamic> toJson();

  static GameAction fromJson(Map<String, dynamic> j) {
    final type = j['type'] as String;
    switch (type) {
      case 'TAKE_THREE':
        return TakeThreeAction(
          (j['colors'] as List<dynamic>)
              .map((e) => BallColor.fromKey(e as String))
              .toList(),
        );
      case 'TAKE_TWO':
        return TakeTwoAction(BallColor.fromKey(j['color'] as String));
      case 'RESERVE':
        final src = j['source'] as Map<String, dynamic>;
        if (src['kind'] == 'board') {
          return ReserveAction.board(src['cardId'] as String);
        }
        return ReserveAction.deck((src['pile'] as num).toInt());
      case 'BUY':
        final src = j['source'] as Map<String, dynamic>;
        final fromReserved = src['kind'] == 'reserved';
        return BuyAction(
          cardId: src['cardId'] as String,
          fromReserved: fromReserved,
          payment: j['payment'] != null
              ? TokenPool.fromJson(j['payment'] as Map<String, dynamic>)
              : null,
        );
      case 'DISCARD':
        return DiscardAction(
          TokenPool.fromJson(j['tokens'] as Map<String, dynamic>),
        );
      case 'EVOLVE':
        return EvolveAction(
          fromCardId: j['fromCardId'] as String,
          toCardId: j['toCardId'] as String,
        );
      case 'END_TURN':
        return const EndTurnAction();
      default:
        throw ArgumentError('Unknown action type: $type');
    }
  }
}

class TakeThreeAction extends GameAction {
  final List<BallColor> colors;
  const TakeThreeAction(this.colors);

  @override
  String get type => 'TAKE_THREE';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'colors': [for (final c in colors) c.key],
      };

  @override
  bool operator ==(Object other) {
    if (other is! TakeThreeAction || colors.length != other.colors.length) {
      return false;
    }
    for (var i = 0; i < colors.length; i++) {
      if (colors[i] != other.colors[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll([type, ...colors]);
}

class TakeTwoAction extends GameAction {
  final BallColor color;
  const TakeTwoAction(this.color);

  @override
  String get type => 'TAKE_TWO';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'color': color.key};

  @override
  bool operator ==(Object other) =>
      other is TakeTwoAction && color == other.color;

  @override
  int get hashCode => Object.hash(type, color);
}

class ReserveAction extends GameAction {
  final String? cardId;
  final int? deckStage;

  const ReserveAction.board(String this.cardId) : deckStage = null;
  const ReserveAction.deck(int this.deckStage) : cardId = null;

  bool get isFromBoard => cardId != null;

  @override
  String get type => 'RESERVE';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'source': isFromBoard
            ? {'kind': 'board', 'cardId': cardId}
            : {'kind': 'deck', 'pile': deckStage},
      };

  @override
  bool operator ==(Object other) =>
      other is ReserveAction &&
      cardId == other.cardId &&
      deckStage == other.deckStage;

  @override
  int get hashCode => Object.hash(type, cardId, deckStage);
}

class BuyAction extends GameAction {
  final String cardId;
  final bool fromReserved;
  final TokenPool? payment;

  const BuyAction({
    required this.cardId,
    required this.fromReserved,
    this.payment,
  });

  @override
  String get type => 'BUY';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'source': {
          'kind': fromReserved ? 'reserved' : 'board',
          'cardId': cardId,
        },
        if (payment != null) 'payment': payment!.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is BuyAction &&
      cardId == other.cardId &&
      fromReserved == other.fromReserved &&
      payment == other.payment;

  @override
  int get hashCode => Object.hash(type, cardId, fromReserved, payment);
}

class DiscardAction extends GameAction {
  final TokenPool tokens;
  const DiscardAction(this.tokens);

  @override
  String get type => 'DISCARD';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'tokens': tokens.toJson()};

  @override
  bool operator ==(Object other) =>
      other is DiscardAction && tokens == other.tokens;

  @override
  int get hashCode => Object.hash(type, tokens);
}

class EvolveAction extends GameAction {
  final String fromCardId;
  final String toCardId;
  const EvolveAction({required this.fromCardId, required this.toCardId});

  @override
  String get type => 'EVOLVE';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'fromCardId': fromCardId,
        'toCardId': toCardId,
      };

  @override
  bool operator ==(Object other) =>
      other is EvolveAction &&
      fromCardId == other.fromCardId &&
      toCardId == other.toCardId;

  @override
  int get hashCode => Object.hash(type, fromCardId, toCardId);
}

class EndTurnAction extends GameAction {
  const EndTurnAction();

  @override
  String get type => 'END_TURN';

  @override
  Map<String, dynamic> toJson() => {'type': type};

  @override
  bool operator ==(Object other) => other is EndTurnAction;

  @override
  int get hashCode => type.hashCode;
}
