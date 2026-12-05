// Unified Host + Guest multiplayer controller implementing GameSessionController.
// Works identically over LAN WebSocket (Slice 3) and Agora RTC DataStream (Slice 4).
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../ai/policy.dart';
import '../engine/engine.dart';
import '../net/compact_codec.dart';
import '../net/protocol.dart';
import '../net/room_host.dart';
import '../net/transport.dart';
import 'game_session.dart';

class MultiplayerRoomController extends GameSessionController {
  final bool isHost;
  final String localClientId;
  final String localPlayerName;
  final RoomHost? _host;
  final HostTransport? _hostTransport;
  final GuestTransport? _guestTransport;
  final RoomMediaController? mediaController;
  final bool unicastRedaction;

  @override
  final bool hapticsEnabled;

  // Shared lobby/session state (host mirrors _host; guest updates from incoming msgs).
  String _roomCode;
  int _version = 0;
  bool _started = false;
  bool _canStart = false;
  List<SeatSnapshot> _seats = const [];
  List<int> _playerSeats = const [];
  GameState? _guestGame;
  Map<PileKey, int> _guestDrawCounts = {
    for (final k in allPiles) k: 0,
  };
  int? _mySeatIdx;
  String? _statusBanner;
  String? _errorMessage;
  TransportConnectionState _connState = TransportConnectionState.connecting;
  Map<int, SeatMediaStatus> _seatMedia = const {};

  // Draft UI controls (shared behavior with SoloGameController).
  final List<BallColor> _draftTakeColors = [];
  bool _draftTakeTwo = false;
  TokenPool _draftDiscard = TokenPool.zero;

  // Host peer tracking: guestPeerId <-> clientId.
  final Map<String, String> _peerToClient = {};
  final Map<String, String> _clientToPeer = {};
  final Map<String, StreamSubscription<dynamic>> _subs = {};
  Timer? _heartbeatTimer;

  // Unique per-controller nonce ensures reqIds NEVER collide across host restarts or guest reconnects.
  final String _sessionNonce =
      Random.secure().nextInt(0xFFFFFF).toRadixString(36);
  int _reqSeq = 0;
  String? _pendingReqId;
  WireMessage? _pendingReqMsg;
  Timer? _retryTimer;
  int _retryAttempts = 0;
  bool _disposed = false;

  MultiplayerRoomController.host({
    required RoomHost host,
    required HostTransport transport,
    this.mediaController,
    this.unicastRedaction = true,
    this.hapticsEnabled = true,
  })  : isHost = true,
        localClientId = host.hostClientId,
        localPlayerName = host.seats.first.name,
        _host = host,
        _hostTransport = transport,
        _guestTransport = null,
        _roomCode = host.roomCode {
    _mySeatIdx = 0;
    _syncFromLocalHost();
    host.onBroadcastNeeded = _onHostStateChanged;
  }

  MultiplayerRoomController.guest({
    required String roomCode,
    required this.localClientId,
    required this.localPlayerName,
    required GuestTransport transport,
    this.mediaController,
    this.hapticsEnabled = true,
  })  : isHost = false,
        _host = null,
        _hostTransport = null,
        _guestTransport = transport,
        unicastRedaction = false,
        _roomCode = roomCode.trim();

  static String generateClientId() {
    final r = Random.secure();
    return 'c_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}_${r.nextInt(0xFFFFFF).toRadixString(36)}';
  }

  Future<void> start() async {
    _attachMedia();
    if (isHost) {
      await _hostTransport!.start();
      _connState = TransportConnectionState.connected;
      _subs['in'] = _hostTransport.incomingFromGuests.listen(_onGuestMessage);
      _subs['dc'] = _hostTransport.guestDisconnected.listen(_onGuestDisconnected);
      _heartbeatTimer = Timer.periodic(
        const Duration(milliseconds: 2500),
        (_) => _hostTransport.broadcast(_host!.buildHeartbeatMessage()),
      );
      _host!.activateRestoredTimers();
      _syncFromLocalHost();
      notifyListeners();
    } else {
      _subs['st'] = _guestTransport!.connectionState.listen((s) {
        _connState = s;
        if (s == TransportConnectionState.connected) {
          _sendJoinRequest();
        }
        notifyListeners();
      });
      _subs['in'] = _guestTransport.incomingFromHost.listen(_onHostMessage);
      await _guestTransport.connect();
    }
  }

  void _attachMedia() {
    final mc = mediaController;
    if (mc == null) return;
    _subs['media'] = mc.mediaUpdates.listen((map) {
      if (mapEquals(_seatMedia, map)) return;
      _seatMedia = Map<int, SeatMediaStatus>.unmodifiable(map);
      notifyListeners();
    });
  }

  // ---- Public Lobby & Status getters ----

  bool get started => _started;
  bool get canStart => _canStart;
  List<SeatSnapshot> get seats => List.unmodifiable(_seats);
  List<int> get playerSeats => List.unmodifiable(_playerSeats);
  @override
  int get stateVersion => _version;
  int? get mySeatIndex => _mySeatIdx;
  TransportConnectionState get connectionState => _connState;
  String? get joinHint => _hostTransport?.joinHint;

  @override
  String? get roomCode => _roomCode;

  @override
  bool get isOnline => true;

  @override
  bool get canControlAiPace => isHost;

  @override
  bool get isAiThinking =>
      _started && !game.isGameOver && game.currentPlayer.isAI;

  @override
  String? get statusBanner => _statusBanner;

  @override
  String? get errorMessage => _errorMessage;

  @override
  GameState get game {
    if (isHost) return _host!.game!;
    return _guestGame!;
  }

  @override
  bool get hasActiveGame => isHost ? _host!.game != null : _guestGame != null;

  @override
  int? get viewerIndex {
    if (_mySeatIdx == null) return null;
    final idx = _playerSeats.indexOf(_mySeatIdx!);
    return idx < 0 ? null : idx;
  }

  @override
  int deckRemaining(PileKey pile) {
    if (isHost) return _host!.game!.decks[pile]!.drawPile.length;
    return _guestDrawCounts[pile] ?? 0;
  }

  @override
  Map<int, SeatMediaStatus> get seatMedia => _seatMedia;

  @override
  bool get hasMediaControls => mediaController != null;

  @override
  bool get localMicMuted => mediaController?.micMuted ?? true;

  @override
  bool get localCameraOn => mediaController?.cameraOn ?? false;

  @override
  bool get localSpeakerOn => mediaController?.speakerOn ?? true;

  @override
  Future<void> toggleMic() async {
    final mc = mediaController;
    if (mc == null) return;
    await mc.setMicMuted(!mc.micMuted);
    notifyListeners();
  }

  @override
  Future<void> toggleCamera() async {
    final mc = mediaController;
    if (mc == null) return;
    await mc.setCameraEnabled(!mc.cameraOn);
    notifyListeners();
  }

  @override
  Future<void> toggleSpeaker() async {
    final mc = mediaController;
    if (mc == null) return;
    await mc.setSpeakerphoneOn(!mc.speakerOn);
    notifyListeners();
  }

  // ---- Host lobby controls ----

  Future<void> setSeatAi(int seatIdx, AiDifficulty difficulty) async {
    if (!isHost) return;
    await _host!.setSeatAi(seatIdx, difficulty);
  }

  Future<void> clearSeat(int seatIdx) async {
    if (!isHost) return;
    await _host!.clearSeat(seatIdx);
  }

  Future<bool> startGame({int? seed}) async {
    if (!isHost) return false;
    return _host!.startGame(seed: seed);
  }

  Future<void> resetToLobby() async {
    if (!isHost) return;
    await _host!.resetToLobby();
  }

  // ---- Host message handling ----

  void _syncFromLocalHost() {
    final h = _host!;
    _roomCode = h.roomCode;
    _version = h.version;
    _started = h.started;
    _canStart = h.canStart;
    _seats = h.seats;
    _playerSeats = h.playerSeats;
    _statusBanner = h.lastBanner;
    _resetDrafts();
  }

  void _onHostStateChanged() {
    if (_disposed) return;
    _syncFromLocalHost();
    notifyListeners();
    unawaited(_broadcastCurrentView());
  }

  Future<void> _broadcastCurrentView() async {
    final h = _host;
    final t = _hostTransport;
    if (h == null || t == null) return;
    if (!h.started) {
      await t.broadcast(h.buildLobbyMessage());
      return;
    }
    if (unicastRedaction && _peerToClient.isNotEmpty) {
      for (final entry in Map<String, String>.of(_peerToClient).entries) {
        await t.sendToGuest(
          entry.key,
          h.buildStateMessage(forClientId: entry.value),
        );
      }
    } else {
      await t.broadcast(h.buildStateMessage());
    }
  }

  Future<void> _sendViewToPeer(String peerId, String? clientId) async {
    final h = _host!;
    final msg = h.started
        ? h.buildStateMessage(
            forClientId: unicastRedaction ? clientId : null,
          )
        : h.buildLobbyMessage();
    if (unicastRedaction) {
      await _hostTransport!.sendToGuest(peerId, msg);
    } else {
      await _hostTransport!.broadcast(msg);
    }
  }

  Future<void> _onGuestMessage(IncomingTransportMessage incoming) async {
    if (_disposed || !isHost) return;
    final peerId = incoming.senderId;
    final msg = incoming.message;
    final h = _host!;

    switch (msg.type) {
      case 'join':
        final cid = (msg.body['cid'] as String?) ?? peerId;
        final name = (msg.body['n'] as String?) ?? '训练家';
        final rid = (msg.body['rid'] as String?) ?? 'join_$cid';
        final rtcUid = (msg.body['u'] as num?)?.toInt();
        final res = await h.handleJoin(
          clientId: cid,
          name: name,
          reqId: rid,
          rtcUid: rtcUid,
        );
        final accepted = (res.ack.body['ok'] as bool?) ?? false;
        if (!accepted) {
          // Do not bind rejected peer or leak game state to unseated clients.
          await _sendAck(peerId, res.ack);
          return;
        }
        final prevPeer = _clientToPeer[cid];
        if (prevPeer != null && prevPeer != peerId) {
          _peerToClient.remove(prevPeer);
        }
        _peerToClient[peerId] = cid;
        _clientToPeer[cid] = peerId;
        await _sendAck(peerId, res.ack);
        _syncFromLocalHost();
        notifyListeners();
        if (res.stateChanged) {
          await _broadcastCurrentView();
        } else {
          await _sendViewToPeer(peerId, cid);
        }

      case 'act':
        // Strictly use transport-bound clientId from join, never trust message-supplied cid.
        final cid = _peerToClient[peerId];
        final rid = (msg.body['rid'] as String?) ?? '';
        if (cid == null) {
          await _sendAck(
            peerId,
            WireMessage.ack(
              reqId: rid,
              ok: false,
              version: h.version,
              err: '尚未加入房间',
            ),
          );
          return;
        }
        final ev = (msg.body['ev'] as num?)?.toInt() ?? -1;
        final rawAct = msg.body['a'];
        if (rawAct is! Map<String, dynamic>) return;
        late final GameAction action;
        try {
          action = GameAction.fromJson(rawAct);
        } catch (_) {
          await _sendAck(
            peerId,
            WireMessage.ack(
              reqId: rid,
              ok: false,
              version: h.version,
              err: '动作格式无效',
            ),
          );
          return;
        }
        final res = await h.handleAction(
          clientId: cid,
          reqId: rid,
          expectedVersion: ev,
          action: action,
        );
        await _sendAck(peerId, res.ack);
        if (!res.stateChanged) {
          // Always send fresh view if action was rejected due to stale version.
          await _sendViewToPeer(peerId, cid);
        }

      case 'sync':
        final cid = _peerToClient[peerId];
        final rid = msg.body['rid'] as String?;
        if (cid == null) return;
        if (rid != null) {
          await _sendAck(
            peerId,
            WireMessage.ack(reqId: rid, ok: true, version: h.version),
          );
        }
        await _sendViewToPeer(peerId, cid);

      case 'leave':
        final cid = _peerToClient.remove(peerId);
        if (cid != null) {
          if (_clientToPeer[cid] == peerId) _clientToPeer.remove(cid);
          await h.markClientDisconnected(cid);
        }
    }
  }

  Future<void> _sendAck(String peerId, WireMessage ack) async {
    if (unicastRedaction) {
      await _hostTransport!.sendToGuest(peerId, ack);
    } else {
      await _hostTransport!.broadcast(ack);
    }
  }

  Future<void> _onGuestDisconnected(String peerId) async {
    if (_disposed || !isHost) return;
    final cid = _peerToClient.remove(peerId);
    if (cid != null && _clientToPeer[cid] == peerId) {
      _clientToPeer.remove(cid);
      await _host!.markClientDisconnected(cid);
    }
  }

  // ---- Guest message handling & reliable request retry ----

  String _nextReqId(String prefix) =>
      '${prefix}_${_sessionNonce}_${++_reqSeq}';

  void _sendJoinRequest() {
    final msg = WireMessage.join(
      clientId: localClientId,
      name: localPlayerName,
      reqId: _nextReqId('j'),
      rtcUid: mediaController?.localUid,
    );
    _sendReliableFromGuest(msg);
  }

  void _sendSyncRequest() {
    final msg = WireMessage.syncReq(
      clientId: localClientId,
      lastVersion: _version,
      reqId: _nextReqId('s'),
    );
    _sendReliableFromGuest(msg);
  }

  void _sendReliableFromGuest(WireMessage msg) {
    final rid = msg.body['rid'] as String;
    _pendingReqId = rid;
    _pendingReqMsg = msg;
    _retryAttempts = 0;
    _retryTimer?.cancel();
    unawaited(_guestTransport?.sendToHost(msg));
    _retryTimer = Timer.periodic(const Duration(milliseconds: 650), (_) {
      if (_disposed || _pendingReqId != rid) {
        _retryTimer?.cancel();
        return;
      }
      _retryAttempts++;
      if (_retryAttempts > 6) {
        _retryTimer?.cancel();
        _pendingReqId = null;
        _pendingReqMsg = null;
        _errorMessage = '房主暂未响应，请检查网络或重试';
        notifyListeners();
        return;
      }
      unawaited(_guestTransport?.sendToHost(_pendingReqMsg!));
    });
  }

  void _clearPendingReq(String rid) {
    if (_pendingReqId == rid) {
      _pendingReqId = null;
      _pendingReqMsg = null;
      _retryTimer?.cancel();
    }
  }

  void _onHostMessage(WireMessage msg) {
    if (_disposed || isHost) return;
    switch (msg.type) {
      case 'ack':
        final rid = msg.body['rid'] as String?;
        // On broadcast transports (Agora DataStream), ignore ACKs addressed to other guests.
        if (rid == null || rid != _pendingReqId) return;
        final wasJoin = _pendingReqMsg?.type == 'join';
        _clearPendingReq(rid);
        final ok = (msg.body['ok'] as bool?) ?? false;
        final err = msg.body['e'] as String?;
        final seat = (msg.body['s'] as num?)?.toInt();
        if (seat != null) _mySeatIdx = seat;
        if (!ok) {
          _errorMessage = err ?? '操作失败';
          if (wasJoin) {
            // Rejected joiner must immediately leave RTC/network channel so they
            // do not remain in the room's live voice conversation.
            _connState = TransportConnectionState.disconnected;
            unawaited(_disconnectRejectedGuest());
          } else if (err == '尚未加入房间') {
            // Host likely restarted and cleared its peer map; re-send JOIN to rebind!
            _sendJoinRequest();
          }
        }
        notifyListeners();

      case 'lobby':
        final v = (msg.body['v'] as num).toInt();
        if (v < _version) return;
        _version = v;
        _roomCode = (msg.body['rc'] as String?) ?? _roomCode;
        _seats = [
          for (final raw in msg.body['seats'] as List<dynamic>)
            SeatSnapshot.fromJson(raw as Map<String, dynamic>),
        ];
        _canStart = (msg.body['cs'] as bool?) ?? false;
        _started = (msg.body['st'] as bool?) ?? false;
        if (!_started) _guestGame = null;
        final confirmed = _updateMySeatFromSeats();
        if (confirmed && _pendingReqMsg?.type == 'join') {
          _clearPendingReq(_pendingReqId!);
        }
        notifyListeners();

      case 'state':
        final v = (msg.body['v'] as num).toInt();
        if (v < _version) return;
        _version = v;
        _roomCode = (msg.body['rc'] as String?) ?? _roomCode;
        _seats = [
          for (final raw in msg.body['seats'] as List<dynamic>)
            SeatSnapshot.fromJson(raw as Map<String, dynamic>),
        ];
        _playerSeats = [
          for (final x in msg.body['ps'] as List<dynamic>) (x as num).toInt(),
        ];
        final decoded = CompactStateCodec.decodePublicSnapshot(
          msg.body['gs'] as Map<String, dynamic>,
        );
        _guestGame = decoded.state;
        _guestDrawCounts = decoded.drawPileCounts;
        _started = true;
        _statusBanner = msg.body['b'] as String?;
        final confirmed = _updateMySeatFromSeats();
        if (confirmed && _pendingReqMsg?.type == 'join') {
          _clearPendingReq(_pendingReqId!);
        }
        _resetDrafts();
        notifyListeners();

      case 'hb':
        final hostV = (msg.body['v'] as num).toInt();
        if (_mySeatIdx != null && hostV > _version && _pendingReqId == null) {
          _sendSyncRequest();
        }
    }
  }

  Future<void> _disconnectRejectedGuest() async {
    try {
      await _guestTransport?.close();
    } catch (_) {}
    try {
      await mediaController?.dispose();
    } catch (_) {}
  }

  /// Updates [_mySeatIdx] from incoming seat list. Returns true ONLY when the
  /// host has actively bound THIS live session (connected == true and matching
  /// rtcUid when media is active), preventing stale disconnected seat snapshots
  /// from prematurely cancelling a reconnect JOIN retry under packet loss.
  bool _updateMySeatFromSeats() {
    final expectedUid = mediaController?.localUid;
    for (final s in _seats) {
      if (s.clientId == localClientId) {
        _mySeatIdx = s.idx;
        if (!s.connected) return false;
        if (expectedUid != null && s.rtcUid != expectedUid) return false;
        return true;
      }
    }
    return false;
  }

  // ---- Shared tabletop draft & action controls ----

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
    if (!hasActiveGame || !isMyTurn || game.awaitingDiscard || game.awaitingEvolve) {
      return;
    }
    final available = game.tokenPool.ofColor(color);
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
    if (!hasActiveGame || !isMyTurn || !game.awaitingDiscard) return;
    final me = game.currentPlayer;
    final excess = me.tokens.total - handLimit;
    final next = _draftDiscard[token] + delta;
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
    if (_disposed || !hasActiveGame || !isMyTurn) return;
    if (isHost) {
      final res = await _host!.handleAction(
        clientId: localClientId,
        reqId: _nextReqId('h'),
        expectedVersion: _host.version,
        action: action,
      );
      if (!(res.ack.body['ok'] as bool)) {
        _errorMessage = (res.ack.body['e'] as String?) ?? '操作无效';
        notifyListeners();
      }
    } else {
      final msg = WireMessage.action(
        clientId: localClientId,
        reqId: _nextReqId('a'),
        expectedVersion: _version,
        action: action,
      );
      _sendReliableFromGuest(msg);
    }
  }

  bool _superDisposed = false;

  Future<void> leaveAndDispose() async {
    if (_disposed) return;
    _disposed = true;
    _heartbeatTimer?.cancel();
    _retryTimer?.cancel();
    for (final s in _subs.values) {
      await s.cancel();
    }
    _subs.clear();
    if (!isHost && _guestTransport != null) {
      try {
        await _guestTransport.sendToHost(
          WireMessage.leave(clientId: localClientId),
        );
      } catch (_) {}
      await _guestTransport.close();
    }
    if (isHost) {
      await _hostTransport?.close();
      _host?.dispose();
    }
    await mediaController?.dispose();
    if (!_superDisposed) {
      _superDisposed = true;
      super.dispose();
    }
  }

  @override
  void dispose() {
    if (!_disposed) {
      _disposed = true;
      _heartbeatTimer?.cancel();
      _retryTimer?.cancel();
      unawaited(Future.wait([for (final s in _subs.values) s.cancel()]));
      _subs.clear();
      if (!isHost && _guestTransport != null) {
        unawaited(_guestTransport.close());
      }
      if (isHost) {
        unawaited(_hostTransport?.close() ?? Future<void>.value());
        _host?.dispose();
      }
      unawaited(mediaController?.dispose() ?? Future<void>.value());
    }
    if (!_superDisposed) {
      _superDisposed = true;
      super.dispose();
    }
  }
}
