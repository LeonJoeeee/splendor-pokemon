// Shared session view-model interface for both Solo and Multiplayer tabletop UIs.
import 'package:flutter/foundation.dart';

import '../engine/engine.dart';

/// Per-seat voice/video overlay metadata (used by multiplayer RTC in Slice 4;
/// null/inactive in solo & LAN modes).
class SeatMediaStatus {
  final int seatIndex;
  final bool connected;
  final bool micMuted;
  final bool cameraOn;
  final bool speaking;
  final int? rtcUid;

  const SeatMediaStatus({
    required this.seatIndex,
    this.connected = true,
    this.micMuted = true,
    this.cameraOn = false,
    this.speaking = false,
    this.rtcUid,
  });

  @override
  bool operator ==(Object other) =>
      other is SeatMediaStatus &&
      seatIndex == other.seatIndex &&
      connected == other.connected &&
      micMuted == other.micMuted &&
      cameraOn == other.cameraOn &&
      speaking == other.speaking &&
      rtcUid == other.rtcUid;

  @override
  int get hashCode =>
      Object.hash(seatIndex, connected, micMuted, cameraOn, speaking, rtcUid);
}

abstract class GameSessionController extends ChangeNotifier {
  GameState get game;

  /// Monotonic state version incremented by +1 on each applied game action.
  /// Used by UI FX overlays to animate strictly consecutive transitions and
  /// suppress replay on reconnect/resync jumps.
  int get stateVersion => 0;

  /// False briefly while an online session returns to the room lobby for rematch.
  bool get hasActiveGame => true;

  /// Index of the local human player in [game.players], or null for spectator.
  int? get viewerIndex;

  bool get isOnline;
  /// True when this device controls AI turn pacing (solo sessions and multiplayer host).
  bool get canControlAiPace => !isOnline;
  String? get roomCode;
  bool get isAiThinking;
  String? get statusBanner;
  String? get errorMessage;
  bool get hapticsEnabled;

  /// Whether it is currently the local human's turn to act.
  bool get isMyTurn =>
      !game.isGameOver &&
      viewerIndex != null &&
      game.currentPlayerIndex == viewerIndex;

  /// Current token-picking draft in the bottom dock.
  List<BallColor> get draftTakeColors;
  bool get draftTakeTwo;

  /// Current discard selection when [game.awaitingDiscard] is true.
  TokenPool get draftDiscard;

  /// Remaining face-down deck count for [pile]. Overridden by online guest
  /// controllers where hidden drawPile cards are stripped from network snapshots.
  int deckRemaining(PileKey pile) => game.decks[pile]!.drawPile.length;

  /// Optional voice/video overlay states keyed by player index in [game.players].
  Map<int, SeatMediaStatus> get seatMedia => const {};

  bool get hasMediaControls => false;
  bool get localMicMuted => true;
  bool get localCameraOn => false;
  bool get localSpeakerOn => true;

  void toggleSupplyBall(BallColor color);
  void clearDraftTake();
  Future<void> confirmDraftTake();

  void adjustDiscard(PayableToken token, int delta);
  void clearDraftDiscard();
  Future<void> confirmDiscard();

  Future<void> dispatchAction(GameAction action);
  void clearError();

  Future<void> toggleMic() async {}
  Future<void> toggleCamera() async {}
  Future<void> toggleSpeaker() async {}

  /// Optional widget builder for live RTC video rendering inside avatar bubbles.
  /// Returns null when camera is off or in offline/LAN mode.
  Object? videoViewTokenForPlayer(int playerIndex) => null;
}
