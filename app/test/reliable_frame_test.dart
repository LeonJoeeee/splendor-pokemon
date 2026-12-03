import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/net/invite_codec.dart';
import 'package:splendor_pokemon/net/protocol.dart';
import 'package:splendor_pokemon/net/reliable_frame.dart';
import 'package:splendor_pokemon/net/room_host.dart';
import 'package:splendor_pokemon/net/transport.dart';
import 'package:splendor_pokemon/state/game_session.dart';
import 'package:splendor_pokemon/state/multiplayer_controller.dart';

/// Simulates Agora's broadcast DataStream channel with configurable packet drop
/// and chunk reordering so we can prove end-to-end self-healing under cellular loss.
class _LossyBroadcastHub {
  final double dropRate;
  final Random _rng;
  final Map<int, void Function(int fromUid, Uint8List frame)> _listeners = {};

  _LossyBroadcastHub({required this.dropRate, int seed = 2026})
      : _rng = Random(seed);

  void register(int uid, void Function(int fromUid, Uint8List frame) onFrame) {
    _listeners[uid] = onFrame;
  }

  void unregister(int uid) => _listeners.remove(uid);

  void broadcastFrames(int fromUid, List<Uint8List> frames) {
    final shuffled = List<Uint8List>.of(frames);
    if (shuffled.length > 1) shuffled.shuffle(_rng);
    for (final entry in _listeners.entries.toList()) {
      if (entry.key == fromUid) continue;
      for (final frame in shuffled) {
        if (_rng.nextDouble() < dropRate) continue; // Simulate cellular UDP drop!
        final delayMs = 2 + _rng.nextInt(12);
        Future<void>.delayed(Duration(milliseconds: delayMs), () {
          _listeners[entry.key]?.call(fromUid, Uint8List.fromList(frame));
        });
      }
    }
  }
}

class _SimBroadcastHostTransport implements HostTransport {
  @override
  final String roomCode;
  final _LossyBroadcastHub hub;
  final _codec = ReliableFrameCodec();
  final _reassembler = FrameReassembler();
  final _inCtrl = StreamController<IncomingTransportMessage>.broadcast();
  final _dcCtrl = StreamController<String>.broadcast();

  _SimBroadcastHostTransport(this.roomCode, this.hub);

  @override
  String? get joinHint => null;

  @override
  Stream<IncomingTransportMessage> get incomingFromGuests => _inCtrl.stream;

  @override
  Stream<String> get guestDisconnected => _dcCtrl.stream;

  @override
  Future<void> start() async {
    hub.register(1, (fromUid, frame) {
      if (fromUid <= 1) return;
      final msg = _reassembler.feed('u_$fromUid', frame);
      if (msg != null && !_inCtrl.isClosed) {
        _inCtrl.add(IncomingTransportMessage('agora_$fromUid', msg));
      }
    });
  }

  @override
  Future<void> broadcast(WireMessage message) async {
    hub.broadcastFrames(1, _codec.encode(message));
  }

  @override
  Future<void> sendToGuest(String guestPeerId, WireMessage message) =>
      broadcast(message);

  @override
  Future<void> close() async {
    hub.unregister(1);
    await _inCtrl.close();
    await _dcCtrl.close();
  }
}

class _SimBroadcastGuestTransport implements GuestTransport {
  final int uid;
  final _LossyBroadcastHub hub;
  final _codec = ReliableFrameCodec();
  final _reassembler = FrameReassembler();
  final _inCtrl = StreamController<WireMessage>.broadcast();
  final _stCtrl = StreamController<TransportConnectionState>.broadcast();

  _SimBroadcastGuestTransport(this.uid, this.hub);

  @override
  Stream<WireMessage> get incomingFromHost => _inCtrl.stream;

  @override
  Stream<TransportConnectionState> get connectionState => _stCtrl.stream;

  @override
  Future<void> connect() async {
    hub.register(uid, (fromUid, frame) {
      if (fromUid != 1) return;
      final msg = _reassembler.feed('u_$fromUid', frame);
      if (msg != null && !_inCtrl.isClosed) {
        _inCtrl.add(msg);
      }
    });
    _stCtrl.add(TransportConnectionState.connected);
  }

  @override
  Future<void> sendToHost(WireMessage message) async {
    hub.broadcastFrames(uid, _codec.encode(message));
  }

  @override
  Future<void> close() async {
    hub.unregister(uid);
    await _inCtrl.close();
    await _stCtrl.close();
  }
}

Future<void> _waitUntil(
  bool Function() predicate, {
  String label = 'condition',
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for: $label');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

class _FakeMediaController implements RoomMediaController {
  final int uid;
  final _ctrl = StreamController<Map<int, SeatMediaStatus>>.broadcast();
  bool disposed = false;

  _FakeMediaController(this.uid);

  @override
  Stream<Map<int, SeatMediaStatus>> get mediaUpdates => _ctrl.stream;

  @override
  bool get micMuted => false;

  @override
  bool get cameraOn => false;

  @override
  bool get speakerOn => true;

  @override
  int? get localUid => uid;

  void emitSame() {
    if (!_ctrl.isClosed) {
      _ctrl.add({0: SeatMediaStatus(seatIndex: 0, rtcUid: uid)});
    }
  }

  @override
  Future<void> setMicMuted(bool muted) async {}

  @override
  Future<void> setCameraEnabled(bool enabled) async {}

  @override
  Future<void> setSpeakerphoneOn(bool on) async {}

  @override
  Future<void> dispose() async {
    disposed = true;
    await _ctrl.close();
  }
}

void main() {
  group('ReliableFrameCodec & FrameReassembler', () {
    test('chunks large messages <= 800B, survives reordering, duplicates & corruption',
        () {
      final codec = ReliableFrameCodec();
      final reassembler = FrameReassembler();

      // Build a large high-entropy payload so even after gzip it splits into >= 3 chunks.
      final rng = Random(7);
      final randomNoise = List<String>.generate(
        360,
        (i) =>
            '${rng.nextInt(0x7FFFFFFF).toRadixString(36)}${rng.nextInt(0x7FFFFFFF).toRadixString(36)}',
      );
      final bigMsg = WireMessage('state', {
        'v': 42,
        'rc': '123456',
        'noise': randomNoise,
      });

      final frames = codec.encode(bigMsg);
      expect(frames.length, greaterThanOrEqualTo(3));
      for (final f in frames) {
        expect(f.length, lessThanOrEqualTo(ReliableFrameCodec.maxPacketBytes));
      }

      // Corrupt a copy of chunk 0 -> must be rejected by CRC-16.
      final corrupted = Uint8List.fromList(frames.first);
      corrupted[corrupted.length - 1] ^= 0xFF;
      expect(reassembler.feed('peerA', corrupted), isNull);

      // Deliver chunks in reverse order + duplicate chunk 1.
      WireMessage? decoded;
      for (final f in frames.reversed) {
        decoded = reassembler.feed('peerA', f);
      }
      expect(decoded, isNotNull);
      expect(decoded!.type, equals('state'));
      expect(decoded.body['v'], equals(42));
      expect((decoded.body['noise'] as List).length, equals(360));

      // Duplicate replay of same msgId must be ignored.
      expect(reassembler.feed('peerA', frames.first), isNull);
    });

    test('prunes stale incomplete partial messages after timeout', () {
      final codec = ReliableFrameCodec();
      final reassembler =
          FrameReassembler(staleTimeout: const Duration(seconds: 5));
      final rng = Random(99);
      final big = WireMessage('state', {
        'blob': List<int>.generate(1500, (_) => rng.nextInt(100000)),
      });
      final frames = codec.encode(big);
      expect(frames.length, greaterThan(1));

      final t0 = DateTime.utc(2026, 12, 3, 10, 0, 0);
      expect(reassembler.feed('p1', frames.first, now: t0), isNull);
      expect(reassembler.pendingCount, equals(1));

      // After staleTimeout passes, feeding any packet prunes the stale partial.
      final tiny = codec.encode(WireMessage.heartbeat(version: 1, started: false, roomCode: '111111'));
      final t1 = t0.add(const Duration(seconds: 6));
      expect(reassembler.feed('p2', tiny.first, now: t1), isNotNull);
      expect(reassembler.pendingCount, equals(0));
    });
  });

  group('InviteCodec one-tap WeChat sharing', () {
    test('round-trips room code and 32-char hex Agora AppID', () {
      const appId = '0123456789abcdef0123456789abcdef';
      final share = InviteCodec.buildWeChatInvite(
        roomCode: '482915',
        hostName: '小智',
        agoraAppId: appId,
      );
      final parsed = InviteCodec.parse(share);
      expect(parsed, isNotNull);
      expect(parsed!.roomCode, equals('482915'));
      expect(parsed.agoraAppId, equals(appId));

      final plain = InviteCodec.parse('房间号 778899');
      expect(plain, isNotNull);
      expect(plain!.roomCode, equals('778899'));
      expect(plain.agoraAppId, isNull);

      expect(InviteCodec.isValidAgoraAppId('not-a-valid-appid'), isFalse);
      expect(InviteCodec.parse('no digits here'), isNull);
    });
  });

  group('Lossy 25%-drop broadcast transport self-healing E2E', () {
    test('4-player game converges over 25% random UDP drop + reordering',
        () async {
      final hub = _LossyBroadcastHub(dropRate: 0.25, seed: 42);
      final hostEngine = RoomHost(
        roomCode: '888666',
        hostClientId: 'host_cell',
        hostName: '小智',
        hostRtcUid: 1,
        aiPaceDelay: const Duration(milliseconds: 20),
        useIsolateAi: false,
      );
      final hostCtrl = MultiplayerRoomController.host(
        host: hostEngine,
        transport: _SimBroadcastHostTransport('888666', hub),
        unicastRedaction: false,
        hapticsEnabled: false,
      );
      final g1 = MultiplayerRoomController.guest(
        roomCode: '888666',
        localClientId: 'g1_cell',
        localPlayerName: '小霞',
        transport: _SimBroadcastGuestTransport(1001, hub),
        hapticsEnabled: false,
      );
      final g2 = MultiplayerRoomController.guest(
        roomCode: '888666',
        localClientId: 'g2_cell',
        localPlayerName: '小刚',
        transport: _SimBroadcastGuestTransport(1002, hub),
        hapticsEnabled: false,
      );

      await hostCtrl.start();
      await g1.start();
      await g2.start();
      addTearDown(() async {
        await g1.leaveAndDispose();
        await g2.leaveAndDispose();
        await hostCtrl.leaveAndDispose();
      });

      // Even with 25% drop, JOIN retries + heartbeats seat both guests cleanly
      // (order depends on which guest's packet arrives first under random loss!).
      await _waitUntil(
        () =>
            g1.mySeatIndex != null &&
            g2.mySeatIndex != null &&
            g1.mySeatIndex != g2.mySeatIndex,
        label: 'both cellular guests seated under 25% drop',
      );
      final firstGuest = g1.mySeatIndex == 1 ? g1 : g2;
      final secondGuest = g1.mySeatIndex == 1 ? g2 : g1;

      await hostCtrl.setSeatAi(3, AiDifficulty.casual);
      expect(await hostCtrl.startGame(seed: 321), isTrue);

      await _waitUntil(
        () => firstGuest.hasActiveGame && secondGuest.hasActiveGame,
        label: 'both guests synced game start under 25% drop',
      );

      // Play a full 4-player cycle (Host -> Seat1 -> Seat2 -> AI -> Host) under 25% packet drop!
      await hostCtrl.dispatchAction(
        const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.pink]),
      );

      await _waitUntil(() => firstGuest.isMyTurn, label: 'seat1 turn under loss');
      await firstGuest.dispatchAction(const TakeTwoAction(BallColor.yellow));

      await _waitUntil(() => secondGuest.isMyTurn, label: 'seat2 turn under loss');
      await secondGuest.dispatchAction(const ReserveAction.deck(1));

      await _waitUntil(
        () =>
            hostCtrl.isMyTurn &&
            hostCtrl.game.turnNumber >= 5 &&
            firstGuest.stateVersion == hostCtrl.stateVersion &&
            secondGuest.stateVersion == hostCtrl.stateVersion,
        label: 'all 3 human phones converged to same version after full 4-player round',
      );

      expect(firstGuest.game.players[0].tokens.red, equals(1));
      expect(secondGuest.game.players[1].tokens.yellow, equals(2));
      expect(firstGuest.game.players[2].reserved.length, equals(1));
    });

    test('media binding dedup prevents infinite loop and rejected guest exits voice channel',
        () async {
      final hub = _LossyBroadcastHub(dropRate: 0.0, seed: 1);
      final hostMedia = _FakeMediaController(1);
      final hostEngine = RoomHost(
        roomCode: '999000',
        hostClientId: 'h_media',
        hostName: '小智',
        hostRtcUid: 1,
        useIsolateAi: false,
      );
      final hostCtrl = MultiplayerRoomController.host(
        host: hostEngine,
        transport: _SimBroadcastHostTransport('999000', hub),
        mediaController: hostMedia,
        unicastRedaction: false,
        hapticsEnabled: false,
      );

      var notifyCount = 0;
      hostCtrl.addListener(() {
        notifyCount++;
        hostMedia.emitSame();
      });

      await hostCtrl.start();
      addTearDown(() => hostCtrl.leaveAndDispose());
      hostMedia.emitSame();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Deduplication ensures identical media snapshots never trigger an infinite loop!
      expect(notifyCount, lessThan(6));

      // Fill seats and start game; then test that a rejected newcomer leaves voice channel.
      await hostCtrl.setSeatAi(1, AiDifficulty.casual);
      expect(await hostCtrl.startGame(seed: 5), isTrue);

      final rejectedMedia = _FakeMediaController(2005);
      final intruder = MultiplayerRoomController.guest(
        roomCode: '999000',
        localClientId: 'uninvited_cid',
        localPlayerName: '路人甲',
        transport: _SimBroadcastGuestTransport(2005, hub),
        mediaController: rejectedMedia,
        hapticsEnabled: false,
      );
      await intruder.start();
      addTearDown(() => intruder.leaveAndDispose());

      await _waitUntil(
        () => intruder.errorMessage != null && rejectedMedia.disposed,
        label: 'rejected guest disposed voice/media channel immediately',
      );
      expect(intruder.connectionState, equals(TransportConnectionState.disconnected));
    });
  });
}
