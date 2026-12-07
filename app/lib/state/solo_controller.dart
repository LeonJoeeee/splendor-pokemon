// Offline solo game session controller with Isolate AI turns & atomic auto-saves.
import 'dart:async';

import '../ai/ai.dart';
import '../data/cards.dart';
import '../engine/engine.dart';
import 'ai_pace_prefs.dart';
import 'game_serialization.dart';
import 'game_session.dart';
import 'storage.dart';

class SoloGameController extends GameSessionController {
  GameState _game;
  final AiDifficulty difficulty;
  final SoloSaveRepository? saveRepo;
  final Duration? aiPaceDelay;
  final bool useIsolateAi;

  @override
  final bool hapticsEnabled;

  bool _disposed = false;
  int _stateVersion = 0;
  bool _isAiThinking = false;
  int _aiGeneration = 0;
  Timer? _aiTimer;
  Future<void> _pendingSave = Future<void>.value();

  String? _statusBanner;
  String? _errorMessage;

  final List<BallColor> _draftTakeColors = [];
  bool _draftTakeTwo = false;
  TokenPool _draftDiscard = TokenPool.zero;

  SoloGameController({
    required GameState initialGame,
    required this.difficulty,
    this.saveRepo,
    this.hapticsEnabled = true,
    this.aiPaceDelay,
    this.useIsolateAi = true,
  }) : _game = initialGame {
    _scheduleAutomatedTurnIfNeeded();
  }

  static GameState createNewSoloGame({
    required int playerCount,
    required String playerName,
    required int seed,
  }) {
    final trimmed = playerName.trim();
    final players = <PlayerSeed>[
      PlayerSeed(id: 'P0', name: trimmed.isEmpty ? '小智' : trimmed, isAI: false),
      for (var i = 1; i < playerCount; i++)
        PlayerSeed(id: 'P$i', name: '电脑$i', isAI: true),
    ];
    return createGame(players: players, cards: allCards, seed: seed);
  }

  @override
  GameState get game => _game;

  @override
  int get stateVersion => _stateVersion;

  @override
  int? get viewerIndex => 0;

  @override
  bool get isOnline => false;

  @override
  String? get roomCode => null;

  @override
  bool get isAiThinking => _isAiThinking;

  @override
  String? get statusBanner => _statusBanner;

  @override
  String? get errorMessage => _errorMessage;

  @override
  List<BallColor> get draftTakeColors => List.unmodifiable(_draftTakeColors);

  @override
  bool get draftTakeTwo => _draftTakeTwo;

  @override
  TokenPool get draftDiscard => _draftDiscard;

  void _resetDrafts() {
    _draftTakeColors.clear();
    _draftTakeTwo = false;
    _draftDiscard = TokenPool.zero;
  }

  @override
  void clearError() {
    if (_errorMessage != null) {
      _errorMessage = null;
      notifyListeners();
    }
  }

  @override
  void toggleSupplyBall(BallColor color) {
    if (!isMyTurn || _game.awaitingDiscard || _game.awaitingEvolve) return;
    final available = _game.tokenPool.ofColor(color);
    if (available <= 0) return;
    _errorMessage = null;

    if (_draftTakeTwo) {
      if (_draftTakeColors.length == 1 && _draftTakeColors.first == color) {
        _draftTakeColors.clear();
        _draftTakeTwo = false;
      } else {
        _draftTakeTwo = false;
        _draftTakeColors
          ..clear()
          ..add(color);
      }
      notifyListeners();
      return;
    }

    if (_draftTakeColors.contains(color)) {
      if (_draftTakeColors.length == 1 && available >= takeTwoMinPile) {
        _draftTakeTwo = true;
      } else {
        _draftTakeColors.remove(color);
      }
    } else if (_draftTakeColors.length < 3) {
      _draftTakeColors.add(color);
    }
    notifyListeners();
  }

  @override
  void clearDraftTake() {
    if (_draftTakeColors.isEmpty && !_draftTakeTwo) return;
    _draftTakeColors.clear();
    _draftTakeTwo = false;
    notifyListeners();
  }

  @override
  Future<void> confirmDraftTake() async {
    if (_draftTakeColors.isEmpty) return;
    final action = _draftTakeTwo
        ? TakeTwoAction(_draftTakeColors.first)
        : TakeThreeAction(List<BallColor>.of(_draftTakeColors));
    await dispatchAction(action);
  }

  @override
  void adjustDiscard(PayableToken token, int delta) {
    if (!isMyTurn || !_game.awaitingDiscard) return;
    final me = _game.currentPlayer;
    final excess = me.tokens.total - handLimit;
    final current = _draftDiscard[token];
    final next = current + delta;
    if (next < 0 || next > me.tokens[token]) return;
    if (delta > 0 && _draftDiscard.total >= excess) return;
    _draftDiscard = _draftDiscard.addToken(token, delta);
    _errorMessage = null;
    notifyListeners();
  }

  @override
  void clearDraftDiscard() {
    _draftDiscard = TokenPool.zero;
    notifyListeners();
  }

  @override
  Future<void> confirmDiscard() async {
    await dispatchAction(DiscardAction(_draftDiscard));
  }

  @override
  Future<void> dispatchAction(GameAction action) async {
    if (_disposed || !isMyTurn) return;
    try {
      final actorName = _game.currentPlayer.name;
      final next = applyAction(_game, action);
      _game = next;
      _stateVersion++;
      _errorMessage = null;
      _resetDrafts();
      _statusBanner = _describeAction(actorName, action, next);
      notifyListeners();
      await _persistSave();
      _scheduleAutomatedTurnIfNeeded();
    } on GameRuleException catch (e) {
      _errorMessage = e.message;
      notifyListeners();
    }
  }

  Future<void> restartWithNewGame(GameState freshGame) async {
    _aiGeneration++;
    _aiTimer?.cancel();
    _isAiThinking = false;
    _game = freshGame;
    _stateVersion = 0;
    _errorMessage = null;
    _statusBanner = null;
    _resetDrafts();
    notifyListeners();
    await _persistSave();
    _scheduleAutomatedTurnIfNeeded();
  }

  Future<void> flushSaves() => _pendingSave;

  Future<void> _persistSave() {
    final repo = saveRepo;
    if (repo == null) return Future<void>.value();
    final snapshot = _game;
    final op = _pendingSave.then((_) async {
      try {
        if (snapshot.isGameOver) {
          await repo.clear();
        } else {
          await repo.save(
            SoloSaveData(
              game: snapshot,
              difficulty: difficulty,
              savedAt: DateTime.now(),
            ),
          );
        }
      } catch (_) {
        if (!_disposed) {
          _errorMessage = '自动存档失败，请检查手机存储空间';
          notifyListeners();
        }
      }
    });
    _pendingSave = op;
    return op;
  }

  void _scheduleAutomatedTurnIfNeeded() {
    if (_disposed || _game.isGameOver) {
      _isAiThinking = false;
      return;
    }

    final current = _game.currentPlayer;
    // Safety net: if human has zero legal moves, auto-pass so game never stalls.
    if (!current.isAI) {
      if (hasNoMoves(_game)) {
        _game = passTurn(_game);
        _stateVersion++;
        _statusBanner = '${current.name} 无合法动作，已自动跳过';
        notifyListeners();
        unawaited(_persistSave());
        _scheduleAutomatedTurnIfNeeded();
      }
      return;
    }

    final gen = ++_aiGeneration;
    _isAiThinking = true;
    notifyListeners();

    final isSubStep = _game.awaitingDiscard || _game.awaitingEvolve;
    final overrideDelay = aiPaceDelay;
    final Duration delay;
    if (overrideDelay != null) {
      delay = isSubStep
          ? Duration(milliseconds: (overrideDelay.inMilliseconds * 0.65).round())
          : overrideDelay;
    } else {
      final pace = AiPacePrefs.speed.value;
      delay = isSubStep ? pace.subStepDelay : pace.turnDelay;
    }

    _aiTimer?.cancel();
    // Overlap background AI search with the visual reading pause in live gameplay so
    // deep multi-world MCTS (~0.6-1.2s) completes inside the 1.45s turn beat with zero extra wait.
    Future<({GameAction? action, bool ok})>? prefetched;
    final expectedGame = _game;
    if (useIsolateAi && overrideDelay == null) {
      prefetched = chooseAiMoveAsync(expectedGame, difficulty: difficulty).then(
        (action) => (action: action, ok: true),
        onError: (Object _) => (action: null, ok: false),
      );
      unawaited(prefetched);
    }
    _aiTimer = Timer(
      delay,
      () => _runAiStep(
        gen,
        expectedGame: expectedGame,
        prefetchedAction: prefetched,
      ),
    );
  }

  Future<void> _runAiStep(
    int gen, {
    required GameState expectedGame,
    Future<({GameAction? action, bool ok})>? prefetchedAction,
  }) async {
    if (_disposed ||
        gen != _aiGeneration ||
        !identical(_game, expectedGame) ||
        _game.isGameOver) {
      return;
    }
    final snapshot = _game;
    final actorName = snapshot.currentPlayer.name;
    GameAction? action;
    if (prefetchedAction != null) {
      final res = await prefetchedAction;
      if (_disposed || gen != _aiGeneration || !identical(_game, expectedGame)) {
        return;
      }
      action = res.ok
          ? res.action
          : chooseAiMoveSync(snapshot, difficulty: difficulty);
    } else {
      action = useIsolateAi
          ? await chooseAiMoveAsync(snapshot, difficulty: difficulty)
          : chooseAiMoveSync(snapshot, difficulty: difficulty);
    }

    if (_disposed || gen != _aiGeneration || !identical(_game, expectedGame)) {
      return;
    }

    if (action == null) {
      _game = passTurn(_game);
      _statusBanner = '$actorName 无合法动作，已跳过';
    } else {
      _game = applyAction(_game, action);
      _statusBanner = _describeAction(actorName, action, _game);
    }
    _stateVersion++;
    _isAiThinking = false;
    notifyListeners();
    await _persistSave();
    _scheduleAutomatedTurnIfNeeded();
  }

  String _describeAction(String actor, GameAction action, GameState after) =>
      switch (action) {
        TakeThreeAction(:final colors) =>
          '$actor 拿取了 ${colors.map(_colorZh).join("、")}',
        TakeTwoAction(:final color) => '$actor 拿取了 2 颗${_colorZh(color)}',
        ReserveAction(:final cardId, :final deckStage) => cardId != null
            ? '$actor 预订了 ${cardById[cardId]?.nameZh ?? "宝可梦"}'
            : '$actor 盲订了第 $deckStage 阶牌库顶',
        BuyAction(:final cardId) =>
          '$actor 捕捉了 ${cardById[cardId]?.nameZh ?? "宝可梦"}！',
        DiscardAction(:final tokens) => '$actor 弃回了 ${tokens.total} 颗球',
        EvolveAction(:final fromCardId, :final toCardId) =>
          '$actor 免费进化 ${cardById[fromCardId]?.nameZh ?? ""} → ${cardById[toCardId]?.nameZh ?? ""}！',
        EndTurnAction() => '$actor 跳过进化，结束回合',
      };

  static String _colorZh(BallColor c) => switch (c) {
        BallColor.red => '红球',
        BallColor.blue => '蓝球',
        BallColor.black => '黑球',
        BallColor.pink => '粉球',
        BallColor.yellow => '黄球',
      };

  @override
  void dispose() {
    _disposed = true;
    _aiGeneration++;
    _aiTimer?.cancel();
    super.dispose();
  }
}
