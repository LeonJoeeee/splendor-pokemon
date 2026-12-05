// China 4G/5G remote 4-player room transport + live voice & optional low-bitrate
// camera bubbles backed by Agora RTC Engine (AppID-only testing mode, zero backend).
import 'dart:async';
import 'dart:math';

import 'package:agora_rtc_engine/agora_rtc_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../state/game_session.dart';
import 'protocol.dart';
import 'reliable_frame.dart';
import 'room_foreground_service.dart';
import 'transport.dart';

const int agoraHostUid = 1;

String agoraChannelNameForRoom(String roomCode) => 'spkm_$roomCode';

int generateAgoraGuestUid([Random? rng]) {
  final r = rng ?? Random.secure();
  // Strictly >= 1000 so a guest never collides with agoraHostUid (1).
  return 1000 + r.nextInt(900000000);
}

/// Manages a single Agora RtcEngine lifecycle shared between data transport
/// and voice/video media controls for a room session.
class AgoraRoomSession {
  final String appId;
  final String roomCode;
  final bool isHost;
  final int localUid;
  final List<SeatSnapshot> Function()? seatsProvider;
  final List<int> Function()? playerSeatsProvider;

  late final RtcEngine _engine;
  final ReliableFrameCodec _codec = ReliableFrameCodec();
  final FrameReassembler _reassembler = FrameReassembler();

  int? _dataStreamId;
  bool _initialized = false;
  bool _closed = false;

  bool _micMuted = false;
  bool _cameraOn = false;
  bool _speakerOn = true;

  final Set<int> _connectedUids = {};
  final Set<int> _remoteVideoOnUids = {};
  final Set<int> _speakingUids = {};
  Map<int, SeatMediaStatus>? _lastEmittedMedia;

  final _connStateCtrl =
      StreamController<TransportConnectionState>.broadcast();
  final _incomingFramesCtrl =
      StreamController<(int remoteUid, WireMessage msg)>.broadcast();
  final _userJoinedCtrl = StreamController<int>.broadcast();
  final _userOfflineCtrl = StreamController<int>.broadcast();
  final _mediaCtrl = StreamController<Map<int, SeatMediaStatus>>.broadcast();

  AgoraRoomSession({
    required this.appId,
    required this.roomCode,
    required this.isHost,
    int? localUid,
    this.seatsProvider,
    this.playerSeatsProvider,
  }) : localUid = isHost ? agoraHostUid : (localUid ?? generateAgoraGuestUid());

  String get channelId => agoraChannelNameForRoom(roomCode);
  RtcEngine get engine => _engine;
  bool get micMuted => _micMuted;
  bool get cameraOn => _cameraOn;
  bool get speakerOn => _speakerOn;

  Stream<TransportConnectionState> get connectionState => _connStateCtrl.stream;
  Stream<(int, WireMessage)> get incomingMessages => _incomingFramesCtrl.stream;
  Stream<int> get userJoined => _userJoinedCtrl.stream;
  Stream<int> get userOffline => _userOfflineCtrl.stream;
  Stream<Map<int, SeatMediaStatus>> get mediaUpdates => _mediaCtrl.stream;

  bool isRemoteVideoActive(int uid) => _remoteVideoOnUids.contains(uid);

  Future<void> start() async {
    if (_initialized || _closed) return;
    _connStateCtrl.add(TransportConnectionState.connecting);

    // Request microphone + notification permissions gracefully before starting voice & keepalive.
    await [
      Permission.microphone,
      Permission.notification,
    ].request();

    await RoomForegroundServiceBridge.start(
      roomCode: roomCode,
      isHost: isHost,
      withMic: true,
    );

    _engine = createAgoraRtcEngine();
    await _engine.initialize(
      RtcEngineContext(
        appId: appId.trim(),
        channelProfile: ChannelProfileType.channelProfileCommunication,
      ),
    );

    _engine.registerEventHandler(
      RtcEngineEventHandler(
        onJoinChannelSuccess: (RtcConnection conn, int elapsed) async {
          if (_closed) return;
          int? streamId;
          for (var attempt = 0; attempt < 2 && streamId == null; attempt++) {
            try {
              streamId = await _engine.createDataStream(
                const DataStreamConfig(syncWithAudio: false, ordered: true),
              );
            } catch (_) {
              await Future<void>.delayed(const Duration(milliseconds: 200));
            }
          }
          if (_closed) return;
          if (streamId == null) {
            _connStateCtrl.add(TransportConnectionState.disconnected);
            return;
          }
          _dataStreamId = streamId;
          _connStateCtrl.add(TransportConnectionState.connected);
          _emitMediaSnapshot();
        },
        onConnectionStateChanged: (
          RtcConnection conn,
          ConnectionStateType state,
          ConnectionChangedReasonType reason,
        ) {
          if (_closed) return;
          switch (state) {
            case ConnectionStateType.connectionStateConnected:
              _connStateCtrl.add(TransportConnectionState.connected);
            case ConnectionStateType.connectionStateReconnecting:
              _connStateCtrl.add(TransportConnectionState.reconnecting);
            case ConnectionStateType.connectionStateConnecting:
              _connStateCtrl.add(TransportConnectionState.connecting);
            case ConnectionStateType.connectionStateDisconnected:
            case ConnectionStateType.connectionStateFailed:
              _connStateCtrl.add(TransportConnectionState.disconnected);
          }
        },
        onUserJoined: (RtcConnection conn, int remoteUid, int elapsed) {
          if (_closed) return;
          _reassembler.clearSender('u_$remoteUid');
          _connectedUids.add(remoteUid);
          _userJoinedCtrl.add(remoteUid);
          _emitMediaSnapshot();
        },
        onUserOffline: (
          RtcConnection conn,
          int remoteUid,
          UserOfflineReasonType reason,
        ) {
          if (_closed) return;
          _reassembler.clearSender('u_$remoteUid');
          _connectedUids.remove(remoteUid);
          _remoteVideoOnUids.remove(remoteUid);
          _speakingUids.remove(remoteUid);
          _userOfflineCtrl.add(remoteUid);
          _emitMediaSnapshot();
        },
        onRemoteVideoStateChanged: (
          RtcConnection conn,
          int remoteUid,
          RemoteVideoState state,
          RemoteVideoStateReason reason,
          int elapsed,
        ) {
          if (_closed) return;
          if (state == RemoteVideoState.remoteVideoStateDecoding ||
              state == RemoteVideoState.remoteVideoStateStarting) {
            _remoteVideoOnUids.add(remoteUid);
          } else if (state == RemoteVideoState.remoteVideoStateStopped ||
              state == RemoteVideoState.remoteVideoStateFailed) {
            _remoteVideoOnUids.remove(remoteUid);
          }
          _emitMediaSnapshot();
        },
        onAudioVolumeIndication: (
          RtcConnection conn,
          List<AudioVolumeInfo> speakers,
          int speakerNumber,
          int totalVolume,
        ) {
          if (_closed) return;
          _speakingUids.clear();
          for (final info in speakers) {
            final uid = info.uid ?? 0;
            if ((info.volume ?? 0) > 25) {
              _speakingUids.add(uid == 0 ? localUid : uid);
            }
          }
          _emitMediaSnapshot();
        },
        onStreamMessage: (
          RtcConnection conn,
          int remoteUid,
          int streamId,
          Uint8List data,
          int length,
          int sentTs,
        ) {
          if (_closed) return;
          final msg = _reassembler.feed(
            'u_$remoteUid',
            Uint8List.sublistView(data, 0, length),
          );
          if (msg != null) {
            _incomingFramesCtrl.add((remoteUid, msg));
          }
        },
      ),
    );

    // Configure audio-first communication with low-bitrate compact camera profile ready on demand.
    await _engine.enableAudio();
    await _engine.setDefaultAudioRouteToSpeakerphone(true);
    await _engine.enableAudioVolumeIndication(
      interval: 300,
      smooth: 3,
      reportVad: true,
    );
    await _engine.setVideoEncoderConfiguration(
      const VideoEncoderConfiguration(
        dimensions: VideoDimensions(width: 240, height: 320),
        frameRate: 15,
        bitrate: 220,
      ),
    );

    // Enable video pipeline for receiving friends' camera bubbles while keeping
    // our own local camera strictly OFF until the user explicitly toggles it on.
    await _engine.enableVideo();
    await _engine.enableLocalVideo(false);

    await _engine.joinChannel(
      token: '',
      channelId: channelId,
      uid: localUid,
      options: const ChannelMediaOptions(
        clientRoleType: ClientRoleType.clientRoleBroadcaster,
        channelProfile: ChannelProfileType.channelProfileCommunication,
        publishMicrophoneTrack: true,
        publishCameraTrack: false,
        autoSubscribeAudio: true,
        autoSubscribeVideo: true,
      ),
    );
    _initialized = true;
  }

  Future<void> sendWireMessage(WireMessage message) async {
    if (_closed || !_initialized) return;
    final sid = _dataStreamId;
    if (sid == null) return;
    final frames = _codec.encode(message);
    for (var i = 0; i < frames.length; i++) {
      if (_closed) return;
      final frame = frames[i];
      try {
        await _engine.sendStreamMessage(
          streamId: sid,
          data: frame,
          length: frame.length,
        );
      } catch (_) {}
      // Pace multi-chunk sends so we stay safely below Agora's 6 KB/s cap.
      if (i + 1 < frames.length) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }
  }

  Future<void> setMicMuted(bool muted) async {
    _micMuted = muted;
    if (_initialized && !_closed) {
      await _engine.muteLocalAudioStream(muted);
    }
    _emitMediaSnapshot();
  }

  Future<void> setCameraEnabled(bool enabled) async {
    if (enabled) {
      final status = await Permission.camera.request();
      if (!status.isGranted) return;
    }
    _cameraOn = enabled;
    if (_initialized && !_closed) {
      if (enabled) {
        await _engine.enableVideo();
        await _engine.enableLocalVideo(true);
        await _engine.startPreview();
      } else {
        await _engine.stopPreview();
        await _engine.enableLocalVideo(false);
      }
      await _engine.updateChannelMediaOptions(
        ChannelMediaOptions(publishCameraTrack: enabled),
      );
    }
    _emitMediaSnapshot();
  }

  Future<void> setSpeakerphoneOn(bool on) async {
    _speakerOn = on;
    if (_initialized && !_closed) {
      await _engine.setEnableSpeakerphone(on);
    }
    _emitMediaSnapshot();
  }

  /// Builds a live video widget for [rtcUid] when video is active; returns null otherwise.
  Widget? buildVideoWidget({
    required int? rtcUid,
    required bool isLocal,
  }) {
    if (!_initialized || _closed) return null;
    if (isLocal) {
      if (!_cameraOn) return null;
      return AgoraVideoView(
        controller: VideoViewController(
          rtcEngine: _engine,
          canvas: const VideoCanvas(
            uid: 0,
            renderMode: RenderModeType.renderModeHidden,
          ),
        ),
      );
    }
    if (rtcUid == null || !_remoteVideoOnUids.contains(rtcUid)) return null;
    return AgoraVideoView(
      controller: VideoViewController.remote(
        rtcEngine: _engine,
        canvas: VideoCanvas(
          uid: rtcUid,
          renderMode: RenderModeType.renderModeHidden,
        ),
        connection: RtcConnection(channelId: channelId),
      ),
    );
  }

  void _emitMediaSnapshot() {
    if (_mediaCtrl.isClosed) return;
    final seats = seatsProvider?.call();
    final playerSeats = playerSeatsProvider?.call();
    if (seats == null || playerSeats == null) {
      _mediaCtrl.add(const {});
      return;
    }
    final map = <int, SeatMediaStatus>{};
    for (var pIdx = 0; pIdx < playerSeats.length; pIdx++) {
      final sIdx = playerSeats[pIdx];
      if (sIdx < 0 || sIdx >= seats.length) continue;
      final seat = seats[sIdx];
      final uid = seat.rtcUid;
      final isSelf = uid == localUid;
      map[pIdx] = SeatMediaStatus(
        seatIndex: sIdx,
        connected: seat.connected || (uid != null && _connectedUids.contains(uid)),
        micMuted: isSelf ? _micMuted : false,
        cameraOn: isSelf
            ? _cameraOn
            : (uid != null && _remoteVideoOnUids.contains(uid)),
        speaking: uid != null && _speakingUids.contains(uid),
        rtcUid: uid,
      );
    }
    if (_lastEmittedMedia != null && mapEquals(_lastEmittedMedia, map)) {
      return;
    }
    _lastEmittedMedia = Map<int, SeatMediaStatus>.unmodifiable(map);
    _mediaCtrl.add(_lastEmittedMedia!);
  }

  void refreshMediaBindings() => _emitMediaSnapshot();

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _reassembler.clear();
    if (_initialized) {
      try {
        await _engine.stopPreview();
        await _engine.leaveChannel();
        await _engine.release();
      } catch (_) {}
    }
    await RoomForegroundServiceBridge.stop();
    await _connStateCtrl.close();
    await _incomingFramesCtrl.close();
    await _userJoinedCtrl.close();
    await _userOfflineCtrl.close();
    await _mediaCtrl.close();
  }
}

class AgoraMediaController implements RoomMediaController {
  final AgoraRoomSession session;
  AgoraMediaController(this.session);

  @override
  Stream<Map<int, SeatMediaStatus>> get mediaUpdates => session.mediaUpdates;

  @override
  bool get micMuted => session.micMuted;

  @override
  bool get cameraOn => session.cameraOn;

  @override
  bool get speakerOn => session.speakerOn;

  @override
  int? get localUid => session.localUid;

  @override
  Future<void> setMicMuted(bool muted) => session.setMicMuted(muted);

  @override
  Future<void> setCameraEnabled(bool enabled) =>
      session.setCameraEnabled(enabled);

  @override
  Future<void> setSpeakerphoneOn(bool on) => session.setSpeakerphoneOn(on);

  @override
  Future<void> dispose() => session.close();
}

class AgoraHostTransport implements HostTransport {
  final AgoraRoomSession session;
  final WireMessage Function() heartbeatBuilder;

  final _inCtrl = StreamController<IncomingTransportMessage>.broadcast();
  final _dcCtrl = StreamController<String>.broadcast();
  final List<StreamSubscription<dynamic>> _subs = [];

  AgoraHostTransport({
    required this.session,
    required this.heartbeatBuilder,
  });

  @override
  String get roomCode => session.roomCode;

  @override
  String? get joinHint => null;

  @override
  Stream<IncomingTransportMessage> get incomingFromGuests => _inCtrl.stream;

  @override
  Stream<String> get guestDisconnected => _dcCtrl.stream;

  @override
  Future<void> start() async {
    _subs.add(
      session.incomingMessages.listen((event) {
        final (uid, msg) = event;
        if (uid <= agoraHostUid) return;
        _inCtrl.add(IncomingTransportMessage('agora_$uid', msg));
      }),
    );
    _subs.add(
      session.userJoined.listen((uid) {
        // Immediately notify newly joined/reconnected peers of current host version.
        if (uid > agoraHostUid) {
          unawaited(session.sendWireMessage(heartbeatBuilder()));
        }
      }),
    );
    _subs.add(
      session.userOffline.listen((uid) {
        if (uid > agoraHostUid && !_dcCtrl.isClosed) {
          _dcCtrl.add('agora_$uid');
        }
      }),
    );
    await session.start();
  }

  @override
  Future<void> sendToGuest(String guestPeerId, WireMessage message) =>
      session.sendWireMessage(message);

  @override
  Future<void> broadcast(WireMessage message) =>
      session.sendWireMessage(message);

  @override
  Future<void> close() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _inCtrl.close();
    await _dcCtrl.close();
    await session.close();
  }
}

class AgoraGuestTransport implements GuestTransport {
  final AgoraRoomSession session;

  final _inCtrl = StreamController<WireMessage>.broadcast();
  final _connCtrl = StreamController<TransportConnectionState>.broadcast();
  StreamSubscription<(int, WireMessage)>? _sub;
  StreamSubscription<TransportConnectionState>? _connSub;
  StreamSubscription<int>? _hostRejoinSub;

  AgoraGuestTransport({required this.session});

  @override
  Stream<WireMessage> get incomingFromHost => _inCtrl.stream;

  @override
  Stream<TransportConnectionState> get connectionState => _connCtrl.stream;

  @override
  Future<void> connect() async {
    _connSub = session.connectionState.listen((s) {
      if (!_connCtrl.isClosed) _connCtrl.add(s);
    });
    // If host restarts and rejoins channel as uid=1 while guest remained connected,
    // re-emit connected so guest controller immediately sends JOIN to rebind peer.
    _hostRejoinSub = session.userJoined.listen((uid) {
      if (uid == agoraHostUid && !_connCtrl.isClosed) {
        _connCtrl.add(TransportConnectionState.connected);
      }
    });
    _sub = session.incomingMessages.listen((event) {
      final (uid, msg) = event;
      // Only trust messages sent by the authoritative host UID (1).
      if (uid != agoraHostUid) return;
      _inCtrl.add(msg);
    });
    await session.start();
  }

  @override
  Future<void> sendToHost(WireMessage message) =>
      session.sendWireMessage(message);

  @override
  Future<void> close() async {
    await _sub?.cancel();
    await _connSub?.cancel();
    await _hostRejoinSub?.cancel();
    await _inCtrl.close();
    await _connCtrl.close();
    await session.close();
  }
}
