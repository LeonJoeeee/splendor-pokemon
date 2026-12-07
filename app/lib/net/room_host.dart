// Authoritative room referee running directly on the host's Android phone.
// Transport-agnostic: drives both LAN WebSocket and Agora RTC remote rooms.
import 'dart:async';
import 'dart:math';

import '../ai/ai.dart';
import '../data/cards.dart';
import '../engine/engine.dart';
import '../state/ai_pace_prefs.dart';
import '../state/game_serialization.dart';
import '../state/storage.dart';
import 'compact_codec.dart';
import 'protocol.dart';

class HostCheckpointStore {
  static const _fileName = 'host_room_checkpoint.json';
  final AtomicFileStore _store;

  HostCheckpointStore(this._store);

  Future<void> save(Map<String, dynamic> data) =>
      _store.writeJson(_fileName, data);

  Future<Map<String, dynamic>?> load() => _store.readJson(_fileName);

  Future<void> clear() => _store.delete(_fileName);
}

class ActionHandleResult {
  final WireMessage ack;
  final bool stateChanged;

  const ActionHandleResult({required this.ack, required this.stateChanged});
}

class RoomHost {
  final String roomCode;
  final String hostClientId;
  final HostCheckpointStore? checkpointStore;
  final Duration disconnectGrace;
  final Duration? aiPaceDelay;
  final bool useIsolateAi;

  final List<SeatSnapshot> _seats;
  GameState? _game;
  bool _started = false;
  List<int> _playerSeats = const [];
  int _version = 1;
  String? _lastBanner;

  // Deduplication cache for idempotent reqId handling across retries/restarts.
  final Map<String, Map<String, dynamic>> _recentAcks = {};
  final List<String> _recentAckOrder = [];
  static const int _maxAckCache = 64;

  // Track grace timers per disconnected seat.
  final Map<int, Timer> _graceTimers = {};
  final Set<int> _graceExpiredSeats = {};
  Timer? _autoTimer;
  int _autoGen = 0;
  bool _disposed = false;

  /// Callback invoked whenever state/lobby changes so the transport layer can broadcast.
  void Function()? onBroadcastNeeded;

  RoomHost({
    required this.roomCode,
    required this.hostClientId,
    required String hostName,
    int? hostRtcUid,
    this.checkpointStore,
    this.disconnectGrace = const Duration(seconds: 15),
    this.aiPaceDelay,
    this.useIsolateAi = true,
  }) : _seats = List<SeatSnapshot>.generate(maxRoomSeats, (idx) {
          if (idx == 0) {
            return SeatSnapshot(
              idx: 0,
              name: hostName.trim().isEmpty ? '房主' : hostName.trim(),
              kind: SeatKind.human,
              connected: true,
              clientId: hostClientId,
              rtcUid: hostRtcUid,
            );
          }
          return SeatSnapshot(
            idx: idx,
            name: '',
            kind: SeatKind.empty,
            connected: false,
          );
        });

  RoomHost._restored(
    this._seats,
    this._game,
    this._started,
    this._playerSeats,
    this._version,
    this._lastBanner, {
    required this.roomCode,
    required this.hostClientId,
    required Map<String, Map<String, dynamic>> recentAcks,
    this.checkpointStore,
    this.disconnectGrace = const Duration(seconds: 15),
    this.aiPaceDelay,
    this.useIsolateAi = true,
  }) {
    _recentAcks.addAll(recentAcks);
    _recentAckOrder.addAll(recentAcks.keys);
  }

  Future<void> _mutationTail = Future<void>.value();

  /// Serializes async state mutations + checkpoint writes so concurrent guest
  /// messages can never interleave across `await _persistCheckpoint()`.
  Future<T> _serialized<T>(Future<T> Function() fn) {
    final completer = Completer<T>();
    _mutationTail = _mutationTail.then((_) async {
      try {
        completer.complete(await fn());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Updates the host's RTC UID (e.g. when restoring a LAN checkpoint onto Agora).
  void setHostRtcUid(int? rtcUid) {
    if (_seats.isNotEmpty) {
      _seats[0] = _seats[0].copyWith(rtcUid: rtcUid);
    }
  }

  /// Starts disconnect-grace timers and AI turn scheduling after transport binding.
  void activateRestoredTimers() {
    if (_disposed || !_started || _game == null || _game!.isGameOver) return;
    for (var i = 1; i < _seats.length; i++) {
      if (_seats[i].kind == SeatKind.human && !_seats[i].connected) {
        _startDisconnectGrace(i);
      }
    }
    _scheduleAutoIfNeeded();
  }

  List<SeatSnapshot> get seats => List.unmodifiable(_seats);
  GameState? get game => _game;
  bool get started => _started;
  List<int> get playerSeats => List.unmodifiable(_playerSeats);
  int get version => _version;
  String? get lastBanner => _lastBanner;

  List<SeatSnapshot> get activeSeats =>
      _seats.where((s) => s.kind != SeatKind.empty).toList();

  bool get canStart =>
      !_started && activeSeats.length >= 2 && activeSeats.length <= maxRoomSeats;

  int? seatIndexOfClient(String clientId) {
    for (final s in _seats) {
      if (s.clientId == clientId) return s.idx;
    }
    return null;
  }

  int? gamePlayerIndexOfSeat(int seatIdx) {
    final idx = _playerSeats.indexOf(seatIdx);
    return idx < 0 ? null : idx;
  }

  int? gamePlayerIndexOfClient(String clientId) {
    final seatIdx = seatIndexOfClient(clientId);
    if (seatIdx == null) return null;
    return gamePlayerIndexOfSeat(seatIdx);
  }

  // ---- Lobby & seat management ----

  Future<ActionHandleResult> handleJoin({
    required String clientId,
    required String name,
    required String reqId,
    int? rtcUid,
  }) =>
      _serialized(() => _handleJoinSerialized(
            clientId: clientId,
            name: name,
            reqId: reqId,
            rtcUid: rtcUid,
          ));

  Future<ActionHandleResult> _handleJoinSerialized({
    required String clientId,
    required String name,
    required String reqId,
    int? rtcUid,
  }) async {
    final cached = _recentAcks[reqId];
    if (cached != null) {
      return ActionHandleResult(
        ack: WireMessage.fromJson(cached),
        stateChanged: false,
      );
    }

    final cleanName = name.trim().isEmpty ? '训练家' : name.trim();
    final safeName =
        cleanName.length > 10 ? cleanName.substring(0, 10) : cleanName;

    // 1. Reconnect by stable clientId.
    for (var i = 0; i < _seats.length; i++) {
      final s = _seats[i];
      if (s.kind == SeatKind.human && s.clientId == clientId) {
        _seats[i] = s.copyWith(
          connected: true,
          rtcUid: rtcUid ?? s.rtcUid,
          name: _started ? s.name : safeName,
        );
        _cancelGrace(i);
        _version++;
        final ack = WireMessage.ack(
          reqId: reqId,
          ok: true,
          version: _version,
          seatIdx: i,
        );
        _cacheAck(reqId, ack);
        await _persistCheckpoint();
        return ActionHandleResult(ack: ack, stateChanged: true);
      }
    }

    // 2. Reconnect by exact player name on a disconnected human seat.
    for (var i = 0; i < _seats.length; i++) {
      final s = _seats[i];
      if (s.kind == SeatKind.human && !s.connected && s.name == safeName) {
        _seats[i] = s.copyWith(
          connected: true,
          clientId: clientId,
          rtcUid: rtcUid ?? s.rtcUid,
        );
        _cancelGrace(i);
        _version++;
        final ack = WireMessage.ack(
          reqId: reqId,
          ok: true,
          version: _version,
          seatIdx: i,
        );
        _cacheAck(reqId, ack);
        await _persistCheckpoint();
        return ActionHandleResult(ack: ack, stateChanged: true);
      }
    }

    if (_started) {
      final ack = WireMessage.ack(
        reqId: reqId,
        ok: false,
        version: _version,
        err: '对局已开始，仅限原成员重连',
      );
      _cacheAck(reqId, ack);
      return ActionHandleResult(ack: ack, stateChanged: false);
    }

    // 3. Assign first empty seat.
    final emptyIdx = _seats.indexWhere((s) => s.kind == SeatKind.empty);
    if (emptyIdx < 0) {
      final ack = WireMessage.ack(
        reqId: reqId,
        ok: false,
        version: _version,
        err: '房间已满（4/4）',
      );
      _cacheAck(reqId, ack);
      return ActionHandleResult(ack: ack, stateChanged: false);
    }

    // Disambiguate duplicate lobby names cleanly.
    var finalName = safeName;
    if (_seats.any((s) => s.kind != SeatKind.empty && s.name == finalName)) {
      finalName = '$safeName${emptyIdx + 1}';
    }

    _seats[emptyIdx] = SeatSnapshot(
      idx: emptyIdx,
      name: finalName,
      kind: SeatKind.human,
      connected: true,
      clientId: clientId,
      rtcUid: rtcUid,
    );
    _version++;
    final ack = WireMessage.ack(
      reqId: reqId,
      ok: true,
      version: _version,
      seatIdx: emptyIdx,
    );
    _cacheAck(reqId, ack);
    await _persistCheckpoint();
    return ActionHandleResult(ack: ack, stateChanged: true);
  }

  Future<bool> setSeatAi(
    int seatIdx,
    AiDifficulty difficulty,
  ) =>
      _serialized(() => _setSeatAiSerialized(seatIdx, difficulty));

  Future<bool> _setSeatAiSerialized(
    int seatIdx,
    AiDifficulty difficulty,
  ) async {
    if (_started || seatIdx <= 0 || seatIdx >= _seats.length) return false;
    final s = _seats[seatIdx];
    if (s.kind == SeatKind.human && s.connected) return false;
    _seats[seatIdx] = SeatSnapshot(
      idx: seatIdx,
      name: '电脑${seatIdx + 1}(${difficulty.labelZh})',
      kind: SeatKind.ai,
      connected: true,
      aiDifficulty: difficulty,
    );
    _version++;
    await _persistCheckpoint();
    onBroadcastNeeded?.call();
    return true;
  }

  Future<bool> clearSeat(int seatIdx) =>
      _serialized(() => _clearSeatSerialized(seatIdx));

  Future<bool> _clearSeatSerialized(int seatIdx) async {
    if (_started || seatIdx <= 0 || seatIdx >= _seats.length) return false;
    final s = _seats[seatIdx];
    if (s.kind == SeatKind.human && s.connected) return false;
    _seats[seatIdx] = SeatSnapshot(
      idx: seatIdx,
      name: '',
      kind: SeatKind.empty,
      connected: false,
    );
    _version++;
    await _persistCheckpoint();
    onBroadcastNeeded?.call();
    return true;
  }

  Future<void> markClientDisconnected(String clientId) =>
      _serialized(() => _markClientDisconnectedSerialized(clientId));

  Future<void> _markClientDisconnectedSerialized(String clientId) async {
    final idx = seatIndexOfClient(clientId);
    if (idx == null || idx == 0) return; // Host seat never disconnects from itself.
    final s = _seats[idx];
    if (!s.connected) return;

    if (!_started) {
      // In lobby, free up seat immediately when someone leaves.
      _seats[idx] = SeatSnapshot(
        idx: idx,
        name: '',
        kind: SeatKind.empty,
        connected: false,
      );
    } else {
      _seats[idx] = s.copyWith(connected: false);
      _startDisconnectGrace(idx);
    }
    _version++;
    await _persistCheckpoint();
    onBroadcastNeeded?.call();
  }

  Future<bool> startGame({int? seed}) =>
      _serialized(() => _startGameSerialized(seed: seed));

  Future<bool> _startGameSerialized({int? seed}) async {
    if (!canStart) return false;
    final active = activeSeats;
    final seeds = [
      for (final s in active)
        PlayerSeed(id: 'P${s.idx}', name: s.name, isAI: s.kind == SeatKind.ai),
    ];
    final gameSeed = seed ?? Random.secure().nextInt(0x7FFFFFFF);
    _game = createGame(players: seeds, cards: allCards, seed: gameSeed);
    _playerSeats = [for (final s in active) s.idx];
    _started = true;
    _lastBanner = '对局开始！轮到 ${_game!.currentPlayer.name}';
    _graceExpiredSeats.clear();
    _version++;
    await _persistCheckpoint();
    onBroadcastNeeded?.call();
    _scheduleAutoIfNeeded();
    return true;
  }

  Future<void> resetToLobby() async {
    _autoGen++;
    _autoTimer?.cancel();
    for (final t in _graceTimers.values) {
      t.cancel();
    }
    _graceTimers.clear();
    _graceExpiredSeats.clear();
    _game = null;
    _started = false;
    _playerSeats = const [];
    _lastBanner = null;
    // Remove disconnected non-host humans when returning to lobby.
    for (var i = 1; i < _seats.length; i++) {
      if (_seats[i].kind == SeatKind.human && !_seats[i].connected) {
        _seats[i] = SeatSnapshot(
          idx: i,
          name: '',
          kind: SeatKind.empty,
          connected: false,
        );
      }
    }
    _version++;
    await _persistCheckpoint();
    onBroadcastNeeded?.call();
  }

  // ---- Authoritative turn execution ----

  /// Validates and applies a player's action directly via [applyAction]
  /// (accepting arbitrary valid human discards), persists durable checkpoint
  /// BEFORE returning ACK, and schedules AI/auto turns.
  Future<ActionHandleResult> handleAction({
    required String clientId,
    required String reqId,
    required int expectedVersion,
    required GameAction action,
  }) =>
      _serialized(() => _handleActionLocked(
            clientId: clientId,
            reqId: reqId,
            expectedVersion: expectedVersion,
            action: action,
          ));

  Future<ActionHandleResult> _handleActionLocked({
    required String clientId,
    required String reqId,
    required int expectedVersion,
    required GameAction action,
  }) async {
    final cached = _recentAcks[reqId];
    if (cached != null) {
      return ActionHandleResult(
        ack: WireMessage.fromJson(cached),
        stateChanged: false,
      );
    }

    if (!_started || _game == null || _game!.isGameOver) {
      return ActionHandleResult(
        ack: WireMessage.ack(
          reqId: reqId,
          ok: false,
          version: _version,
          err: '对局未进行或已结束',
        ),
        stateChanged: false,
      );
    }

    final pIdx = gamePlayerIndexOfClient(clientId);
    if (pIdx == null) {
      return ActionHandleResult(
        ack: WireMessage.ack(
          reqId: reqId,
          ok: false,
          version: _version,
          err: '你不在当前对局座位中',
        ),
        stateChanged: false,
      );
    }

    if (pIdx != _game!.currentPlayerIndex) {
      return ActionHandleResult(
        ack: WireMessage.ack(
          reqId: reqId,
          ok: false,
          version: _version,
          err: '尚未轮到你的回合',
        ),
        stateChanged: false,
      );
    }

    if (expectedVersion != _version) {
      return ActionHandleResult(
        ack: WireMessage.ack(
          reqId: reqId,
          ok: false,
          version: _version,
          err: '牌局已更新，已为你重新同步',
        ),
        stateChanged: false,
      );
    }

    final prevGame = _game;
    final prevVersion = _version;
    final prevBanner = _lastBanner;
    final prevAcks = Map<String, Map<String, dynamic>>.of(_recentAcks);
    final prevAckOrder = List<String>.of(_recentAckOrder);

    try {
      final actorName = _game!.currentPlayer.name;
      final next = applyAction(_game!, action);
      _game = next;
      _lastBanner = _describeAction(actorName, action);
      _version++;

      final ack = WireMessage.ack(reqId: reqId, ok: true, version: _version);
      _cacheAck(reqId, ack);
      // Persist checkpoint INCLUDING reqId ACK atomically; roll back everything on failure!
      await _persistCheckpoint();
      onBroadcastNeeded?.call();
      _scheduleAutoIfNeeded();
      return ActionHandleResult(ack: ack, stateChanged: true);
    } on GameRuleException catch (e) {
      final ack = WireMessage.ack(
        reqId: reqId,
        ok: false,
        version: _version,
        err: e.message,
      );
      _cacheAck(reqId, ack);
      return ActionHandleResult(ack: ack, stateChanged: false);
    } catch (_) {
      // Roll back uncommitted state & cached ACK if durable checkpoint write fails.
      _game = prevGame;
      _version = prevVersion;
      _lastBanner = prevBanner;
      _recentAcks
        ..clear()
        ..addAll(prevAcks);
      _recentAckOrder
        ..clear()
        ..addAll(prevAckOrder);
      return ActionHandleResult(
        ack: WireMessage.ack(
          reqId: reqId,
          ok: false,
          version: _version,
          err: '房主本地保存失败，请重试',
        ),
        stateChanged: false,
      );
    }
  }

  // ---- Disconnect grace & AI takeover ----

  void _startDisconnectGrace(int seatIdx) {
    _graceTimers[seatIdx]?.cancel();
    _graceTimers[seatIdx] = Timer(disconnectGrace, () {
      if (_disposed || !_started || _game == null || _game!.isGameOver) return;
      if (!_seats[seatIdx].connected) {
        _graceExpiredSeats.add(seatIdx);
        _scheduleAutoIfNeeded();
      }
    });
  }

  void _cancelGrace(int seatIdx) {
    _graceTimers.remove(seatIdx)?.cancel();
    _graceExpiredSeats.remove(seatIdx);
  }

  SeatSnapshot? _currentSeat() {
    final g = _game;
    if (!_started || g == null || g.isGameOver) return null;
    if (g.currentPlayerIndex < 0 || g.currentPlayerIndex >= _playerSeats.length) {
      return null;
    }
    return _seats[_playerSeats[g.currentPlayerIndex]];
  }

  bool _shouldAutoActNow() {
    final s = _currentSeat();
    if (s == null) return false;
    if (s.kind == SeatKind.ai) return true;
    if (s.kind == SeatKind.human &&
        !s.connected &&
        _graceExpiredSeats.contains(s.idx)) {
      return true;
    }
    return false;
  }

  void _scheduleAutoIfNeeded() {
    if (_disposed || !_started || _game == null || _game!.isGameOver) return;

    // Auto-pass safety net if current player has zero legal moves.
    if (hasNoMoves(_game!)) {
      final actorName = _game!.currentPlayer.name;
      _game = passTurn(_game!);
      _lastBanner = '$actorName 无合法动作，已自动跳过';
      _version++;
      unawaited(_persistCheckpoint().then((_) {
        if (!_disposed) {
          onBroadcastNeeded?.call();
          _scheduleAutoIfNeeded();
        }
      }));
      return;
    }

    if (!_shouldAutoActNow()) return;

    final gen = ++_autoGen;
    final isSubStep = _game!.awaitingDiscard || _game!.awaitingEvolve;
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
    _autoTimer?.cancel();
    Future<({GameAction? action, bool ok})>? prefetched;
    final expectedGame = _game!;
    if (useIsolateAi && overrideDelay == null) {
      final seat = _currentSeat();
      if (seat != null && seat.kind == SeatKind.ai) {
        prefetched =
            chooseAiMoveAsync(expectedGame, difficulty: seat.aiDifficulty).then(
          (action) => (action: action, ok: true),
          onError: (Object _) => (action: null, ok: false),
        );
        unawaited(prefetched);
      }
    }
    _autoTimer = Timer(
      delay,
      () => _runAutoStep(
        gen,
        expectedGame: expectedGame,
        prefetchedAction: prefetched,
      ),
    );
  }

  Future<void> _runAutoStep(
    int gen, {
    GameState? expectedGame,
    Future<({GameAction? action, bool ok})>? prefetchedAction,
  }) async {
    if (_disposed ||
        gen != _autoGen ||
        !_started ||
        _game == null ||
        _game!.isGameOver ||
        (expectedGame != null && !identical(_game, expectedGame))) {
      return;
    }
    if (!_shouldAutoActNow()) return;
    final seat = _currentSeat()!;
    final diff =
        seat.kind == SeatKind.ai ? seat.aiDifficulty : AiDifficulty.trainer;
    final snapshot = _game!;
    final actorName = seat.kind == SeatKind.human
        ? '${seat.name}(离线代打)'
        : seat.name;

    GameAction? action;
    if (prefetchedAction != null) {
      final res = await prefetchedAction;
      if (_disposed ||
          gen != _autoGen ||
          _game == null ||
          (expectedGame != null && !identical(_game, expectedGame))) {
        return;
      }
      action = res.ok ? res.action : chooseAiMoveSync(snapshot, difficulty: diff);
    } else {
      action = useIsolateAi
          ? await chooseAiMoveAsync(snapshot, difficulty: diff)
          : chooseAiMoveSync(snapshot, difficulty: diff);
    }

    final committed = await _serialized<bool>(() async {
      if (_disposed ||
          gen != _autoGen ||
          _game == null ||
          _game!.isGameOver ||
          (expectedGame != null && !identical(_game, expectedGame))) {
        return false;
      }
      // Re-check that the seat still requires auto-play (player may have reconnected).
      if (!_shouldAutoActNow()) return false;

      final prevGame = _game;
      final prevVersion = _version;
      final prevBanner = _lastBanner;

      if (action == null) {
        _game = passTurn(_game!);
        _lastBanner = '$actorName 无合法动作，已跳过';
      } else {
        _game = applyAction(_game!, action);
        _lastBanner = _describeAction(actorName, action);
      }
      _version++;
      try {
        await _persistCheckpoint();
        return true;
      } catch (_) {
        // On a live turn, roll back unpersisted mutation so state & checkpoint stay consistent.
        // On game-over, if clearing the checkpoint threw, overwrite it with the finished state
        // tombstone so tryRestoreFromCheckpoint rejects it on restart; only roll back if both fail.
        if (_game != null && _game!.isGameOver && checkpointStore != null) {
          try {
            await checkpointStore!.save(toCheckpointJson());
            return true;
          } catch (_) {}
        }
        _game = prevGame;
        _version = prevVersion;
        _lastBanner = prevBanner;
        return false;
      }
    });
    if (_disposed) return;
    if (committed) {
      onBroadcastNeeded?.call();
      _scheduleAutoIfNeeded();
    } else if (gen == _autoGen && _shouldAutoActNow()) {
      // Transient persistence failure: retry auto-step shortly instead of stalling.
      _autoTimer?.cancel();
      _autoTimer = Timer(const Duration(seconds: 2), () => _runAutoStep(gen));
    }
  }

  // ---- View message builders ----

  WireMessage buildLobbyMessage() => WireMessage.lobby(
        version: _version,
        roomCode: roomCode,
        seats: _seats,
        canStart: canStart,
        started: _started,
      );

  /// Builds a state sync message. For unicast sockets pass [forClientId] to
  /// redact opponents' blind-reserved card IDs on the wire (and redact all blind
  /// cards if [forClientId] is not seated).
  WireMessage buildStateMessage({String? forClientId}) {
    if (!_started || _game == null) return buildLobbyMessage();
    final viewerPIdx =
        forClientId != null ? gamePlayerIndexOfClient(forClientId) : null;
    final redactAll = forClientId != null && viewerPIdx == null;
    return WireMessage.state(
      version: _version,
      roomCode: roomCode,
      seats: _seats,
      playerSeats: _playerSeats,
      snapshot: CompactStateCodec.encodePublicSnapshot(
        _game!,
        forPlayerIndex: viewerPIdx,
        redactAllBlind: redactAll,
      ),
      banner: _lastBanner,
    );
  }

  WireMessage buildHeartbeatMessage() => WireMessage.heartbeat(
        version: _version,
        started: _started,
        roomCode: roomCode,
      );

  // ---- Durable checkpoints ----

  void _cacheAck(String reqId, WireMessage ack) {
    if (!_recentAcks.containsKey(reqId)) {
      _recentAckOrder.add(reqId);
      if (_recentAckOrder.length > _maxAckCache) {
        final oldest = _recentAckOrder.removeAt(0);
        _recentAcks.remove(oldest);
      }
    }
    _recentAcks[reqId] = ack.toJson();
  }

  Map<String, dynamic> toCheckpointJson() => {
        'v': 1,
        'roomCode': roomCode,
        'hostClientId': hostClientId,
        'version': _version,
        'started': _started,
        'playerSeats': _playerSeats,
        'lastBanner': _lastBanner,
        'seats': [for (final s in _seats) s.toJson()],
        'recentAcks': _recentAcks,
        if (_game != null) 'game': encodeFullGameState(_game!),
      };

  static RoomHost? tryRestoreFromCheckpoint(
    Map<String, dynamic> j, {
    HostCheckpointStore? checkpointStore,
    Duration disconnectGrace = const Duration(seconds: 15),
    Duration? aiPaceDelay,
    bool useIsolateAi = true,
    bool autoStartTimers = true,
  }) {
    try {
      final seats = [
        for (final raw in j['seats'] as List<dynamic>)
          SeatSnapshot.fromJson(raw as Map<String, dynamic>),
      ];
      final rawGame = j['game'] as Map<String, dynamic>?;
      final game = rawGame != null ? decodeFullGameState(rawGame) : null;
      if (game != null && game.isGameOver) return null;
      final acks = <String, Map<String, dynamic>>{};
      final rawAcks = j['recentAcks'] as Map<String, dynamic>?;
      if (rawAcks != null) {
        for (final e in rawAcks.entries) {
          acks[e.key] = Map<String, dynamic>.from(e.value as Map);
        }
      }
      // On host restore, mark non-host humans temporarily disconnected until they reconnect.
      final restoredSeats = [
        for (var i = 0; i < seats.length; i++)
          i == 0
              ? seats[i].copyWith(connected: true)
              : (seats[i].kind == SeatKind.human
                  ? seats[i].copyWith(connected: false)
                  : seats[i]),
      ];

      final host = RoomHost._restored(
        restoredSeats,
        game,
        (j['started'] as bool?) ?? false,
        [
          for (final x in (j['playerSeats'] as List<dynamic>?) ?? const [])
            (x as num).toInt(),
        ],
        (j['version'] as num).toInt(),
        j['lastBanner'] as String?,
        roomCode: j['roomCode'] as String,
        hostClientId: j['hostClientId'] as String,
        recentAcks: acks,
        checkpointStore: checkpointStore,
        disconnectGrace: disconnectGrace,
        aiPaceDelay: aiPaceDelay,
        useIsolateAi: useIsolateAi,
      );
      if (autoStartTimers) {
        host.activateRestoredTimers();
      }
      return host;
    } catch (_) {
      return null;
    }
  }

  Future<void> _persistCheckpoint() async {
    final store = checkpointStore;
    if (store == null) return;
    if (_game != null && _game!.isGameOver) {
      await store.clear();
    } else {
      await store.save(toCheckpointJson());
    }
  }

  static String _describeAction(String actor, GameAction action) =>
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

  void dispose() {
    _disposed = true;
    _autoGen++;
    _autoTimer?.cancel();
    for (final t in _graceTimers.values) {
      t.cancel();
    }
    _graceTimers.clear();
  }
}
