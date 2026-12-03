// Transport abstraction separating RoomHost/MultiplayerSession from LAN WebSocket
// vs Agora RTC DataStream + Voice/Video media.
import 'dart:async';

import '../state/game_session.dart';
import 'protocol.dart';

class IncomingTransportMessage {
  final String senderId;
  final WireMessage message;
  const IncomingTransportMessage(this.senderId, this.message);
}

enum TransportConnectionState {
  connecting,
  connected,
  reconnecting,
  disconnected,
}

/// Host-side transport bound to a [RoomHost].
abstract class HostTransport {
  String get roomCode;
  String? get joinHint;

  Stream<IncomingTransportMessage> get incomingFromGuests;
  Stream<String> get guestDisconnected;

  Future<void> start();
  Future<void> sendToGuest(String guestPeerId, WireMessage message);
  Future<void> broadcast(WireMessage message);
  Future<void> close();
}

/// Guest-side transport connecting to a host phone.
abstract class GuestTransport {
  Stream<WireMessage> get incomingFromHost;
  Stream<TransportConnectionState> get connectionState;

  Future<void> connect();
  Future<void> sendToHost(WireMessage message);
  Future<void> close();
}

/// Optional voice & video controller attached to remote RTC transports (Slice 4).
abstract class RoomMediaController {
  Stream<Map<int, SeatMediaStatus>> get mediaUpdates;
  bool get micMuted;
  bool get cameraOn;
  bool get speakerOn;
  int? get localUid;

  Future<void> setMicMuted(bool muted);
  Future<void> setCameraEnabled(bool enabled);
  Future<void> setSpeakerphoneOn(bool on);
  Future<void> dispose();
}
