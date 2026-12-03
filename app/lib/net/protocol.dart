// Multiplayer room protocol shared by LAN WebSocket and Agora RTC DataStream transports.
import 'dart:math';

import '../ai/policy.dart';
import '../engine/types.dart';

const int maxRoomSeats = 4;
const int defaultLanPort = 41876;
const int lanDiscoveryPort = 41877;

String generateRoomCode([Random? rng]) {
  final r = rng ?? Random.secure();
  return (100000 + r.nextInt(900000)).toString();
}

enum SeatKind {
  empty,
  human,
  ai;

  static SeatKind fromName(String? s) {
    for (final v in values) {
      if (v.name == s) return v;
    }
    return SeatKind.empty;
  }
}

class SeatSnapshot {
  final int idx;
  final String name;
  final SeatKind kind;
  final bool connected;
  final String? clientId;
  final AiDifficulty aiDifficulty;
  final int? rtcUid;

  const SeatSnapshot({
    required this.idx,
    required this.name,
    required this.kind,
    required this.connected,
    this.clientId,
    this.aiDifficulty = AiDifficulty.trainer,
    this.rtcUid,
  });

  SeatSnapshot copyWith({
    String? name,
    SeatKind? kind,
    bool? connected,
    Object? clientId = _unset,
    AiDifficulty? aiDifficulty,
    Object? rtcUid = _unset,
  }) =>
      SeatSnapshot(
        idx: idx,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        connected: connected ?? this.connected,
        clientId: identical(clientId, _unset) ? this.clientId : clientId as String?,
        aiDifficulty: aiDifficulty ?? this.aiDifficulty,
        rtcUid: identical(rtcUid, _unset) ? this.rtcUid : rtcUid as int?,
      );

  Map<String, dynamic> toJson() => {
        'i': idx,
        'n': name,
        'k': kind.name,
        'c': connected,
        if (clientId != null) 'cid': clientId,
        if (kind == SeatKind.ai) 'd': aiDifficulty.name,
        if (rtcUid != null) 'u': rtcUid,
      };

  factory SeatSnapshot.fromJson(Map<String, dynamic> j) => SeatSnapshot(
        idx: (j['i'] as num).toInt(),
        name: (j['n'] as String?) ?? '',
        kind: SeatKind.fromName(j['k'] as String?),
        connected: (j['c'] as bool?) ?? false,
        clientId: j['cid'] as String?,
        aiDifficulty: AiDifficulty.fromName(j['d'] as String?),
        rtcUid: (j['u'] as num?)?.toInt(),
      );
}

const Object _unset = Object();

/// Wire envelope exchanged between host phone and guest phones.
class WireMessage {
  final String type;
  final Map<String, dynamic> body;

  const WireMessage(this.type, this.body);

  Map<String, dynamic> toJson() => {'t': type, ...body};

  factory WireMessage.fromJson(Map<String, dynamic> j) {
    final t = j['t'] as String;
    final body = Map<String, dynamic>.of(j)..remove('t');
    return WireMessage(t, body);
  }

  // ---- Builders ----
  factory WireMessage.join({
    required String clientId,
    required String name,
    required String reqId,
    int? rtcUid,
  }) =>
      WireMessage('join', {
        'cid': clientId,
        'n': name,
        'rid': reqId,
        'u': ?rtcUid,
      });

  factory WireMessage.action({
    required String clientId,
    required String reqId,
    required int expectedVersion,
    required GameAction action,
  }) =>
      WireMessage('act', {
        'cid': clientId,
        'rid': reqId,
        'ev': expectedVersion,
        'a': action.toJson(),
      });

  factory WireMessage.syncReq({
    required String clientId,
    required int lastVersion,
    required String reqId,
  }) =>
      WireMessage('sync', {
        'cid': clientId,
        'v': lastVersion,
        'rid': reqId,
      });

  factory WireMessage.leave({required String clientId}) =>
      WireMessage('leave', {'cid': clientId});

  factory WireMessage.ack({
    required String reqId,
    required bool ok,
    required int version,
    String? err,
    int? seatIdx,
  }) =>
      WireMessage('ack', {
        'rid': reqId,
        'ok': ok,
        'v': version,
        'e': ?err,
        's': ?seatIdx,
      });

  factory WireMessage.lobby({
    required int version,
    required String roomCode,
    required List<SeatSnapshot> seats,
    required bool canStart,
    required bool started,
  }) =>
      WireMessage('lobby', {
        'v': version,
        'rc': roomCode,
        'seats': [for (final s in seats) s.toJson()],
        'cs': canStart,
        'st': started,
      });

  factory WireMessage.state({
    required int version,
    required String roomCode,
    required List<SeatSnapshot> seats,
    required List<int> playerSeats,
    required Map<String, dynamic> snapshot,
    String? banner,
  }) =>
      WireMessage('state', {
        'v': version,
        'rc': roomCode,
        'seats': [for (final s in seats) s.toJson()],
        'ps': playerSeats,
        'gs': snapshot,
        'b': ?banner,
      });

  factory WireMessage.heartbeat({
    required int version,
    required bool started,
    required String roomCode,
  }) =>
      WireMessage('hb', {'v': version, 'st': started, 'rc': roomCode});
}
