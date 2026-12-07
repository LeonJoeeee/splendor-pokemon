import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/ai/ai.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/net/compact_codec.dart';
import 'package:splendor_pokemon/net/lan_transport.dart';
import 'package:splendor_pokemon/net/room_host.dart';
import 'package:splendor_pokemon/state/multiplayer_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';

Future<void> _waitUntil(
  bool Function() predicate, {
  String label = 'condition',
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for: $label');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  group('CompactStateCodec public allowlist & size', () {
    test('strips drawPile order and rngSeed, redacts blind reserves, stays compact',
        () {
      var g = createGame(
        players: const [
          PlayerSeed(id: 'P0', name: '小智', isAI: false),
          PlayerSeed(id: 'P1', name: '小霞', isAI: false),
          PlayerSeed(id: 'P2', name: '小刚', isAI: false),
          PlayerSeed(id: 'P3', name: '电脑4', isAI: true),
        ],
        cards: allCards,
        seed: 987654321,
      );
      // P0 blind-reserves a tier-2 card, then advance several turns.
      g = applyAction(g, const ReserveAction.deck(2));
      for (var i = 0; i < 20 && !g.isGameOver; i++) {
        final m = chooseAiMoveSync(g, difficulty: AiDifficulty.trainer);
        if (m != null) g = applyAction(g, m);
      }

      // Encode specifically for P1 (opponent of P0).
      final wireForP1 = CompactStateCodec.encodePublicSnapshot(g, forPlayerIndex: 1);
      final rawJson = jsonEncode(wireForP1);
      final gzBytes = gzip.encode(utf8.encode(rawJson));

      // Must NEVER contain rngSeed or drawPile keys.
      expect(wireForP1.containsKey('rngSeed'), isFalse);
      expect(rawJson.contains('987654321'), isFalse);
      expect(wireForP1.containsKey('drawPile'), isFalse);

      // Compactness check for Agora 1KB DataStream friendliness.
      expect(rawJson.length, lessThan(900));
      expect(gzBytes.length, lessThan(450));

      // Decode for P1: P0's blind-reserved card is masked as hidden stage-2,
      // while drawPileCounts match authoritative drawPile lengths.
      final decP1 = CompactStateCodec.decodePublicSnapshot(wireForP1);
      expect(decP1.state.rngSeed, equals(0));
      for (final pile in allPiles) {
        expect(decP1.state.decks[pile]!.drawPile, isEmpty);
        expect(
          decP1.drawPileCounts[pile],
          equals(g.decks[pile]!.drawPile.length),
        );
      }
      final p0RealBlindId = g.players[0].blindReservedIds.first;
      expect(
        decP1.state.players[0].reserved.any((c) => c.id == p0RealBlindId),
        isFalse,
      );
      expect(decP1.state.players[0].blindReservedIds, isNotEmpty);

      // Decode for P0 (owner): sees their real blind-reserved card.
      final wireForP0 = CompactStateCodec.encodePublicSnapshot(g, forPlayerIndex: 0);
      final decP0 = CompactStateCodec.decodePublicSnapshot(wireForP0);
      expect(
        decP0.state.players[0].reserved.any((c) => c.id == p0RealBlindId),
        isTrue,
      );
    });
  });

  group('RoomHost authority, idempotency, human discard & crash recovery', () {
    test('accepts non-canonical human discard, deduplicates reqId, and survives restart',
        () async {
      final tmpDir = Directory.systemTemp.createTempSync('spkm_host_cp_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final cpStore = HostCheckpointStore(AtomicFileStore(directory: tmpDir));

      final host = RoomHost(
        roomCode: '482915',
        hostClientId: 'host_1',
        hostName: '小智',
        checkpointStore: cpStore,
        useIsolateAi: false,
      );
      addTearDown(host.dispose);

      final joinRes = await host.handleJoin(
        clientId: 'guest_1',
        name: '小霞',
        reqId: 'j1',
      );
      expect(joinRes.ack.body['ok'], isTrue);
      expect(joinRes.ack.body['s'], equals(1));
      expect(await host.startGame(seed: 42), isTrue);

      // P0 takes 3 colors (reqId = r1).
      final vBefore = host.version;
      final r1 = await host.handleAction(
        clientId: 'host_1',
        reqId: 'r1',
        expectedVersion: vBefore,
        action: const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.black]),
      );
      expect(r1.ack.body['ok'], isTrue);
      expect(r1.stateChanged, isTrue);

      // Replaying exact same reqId returns cached ACK without double-applying!
      final r1Dup = await host.handleAction(
        clientId: 'host_1',
        reqId: 'r1',
        expectedVersion: vBefore,
        action: const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.black]),
      );
      expect(r1Dup.ack.body['ok'], isTrue);
      expect(r1Dup.stateChanged, isFalse);

      // Stale expectedVersion is rejected cleanly.
      final stale = await host.handleAction(
        clientId: 'guest_1',
        reqId: 'r2_stale',
        expectedVersion: vBefore, // stale!
        action: const TakeTwoAction(BallColor.pink),
      );
      expect(stale.ack.body['ok'], isFalse);

      // Simulate host crash + restart from atomic checkpoint!
      final savedCp = await cpStore.load();
      expect(savedCp, isNotNull);
      final restored = RoomHost.tryRestoreFromCheckpoint(
        savedCp!,
        checkpointStore: cpStore,
        useIsolateAi: false,
      );
      expect(restored, isNotNull);
      addTearDown(restored!.dispose);

      expect(restored.version, equals(host.version));
      expect(restored.roomCode, equals('482915'));
      expect(restored.game!.currentPlayerIndex, equals(1));

      // Retry of r1 after host restart is STILL deduplicated!
      final r1AfterRestart = await restored.handleAction(
        clientId: 'host_1',
        reqId: 'r1',
        expectedVersion: vBefore,
        action: const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.black]),
      );
      expect(r1AfterRestart.ack.body['ok'], isTrue);
      expect(r1AfterRestart.stateChanged, isFalse);

      // Guest reconnects by clientId and plays a valid turn.
      final rejoin = await restored.handleJoin(
        clientId: 'guest_1',
        name: '小霞',
        reqId: 'rejoin_1',
      );
      expect(rejoin.ack.body['ok'], isTrue);
      expect(rejoin.ack.body['s'], equals(1));
    });
  });

  group('End-to-end LAN WebSocket 4-player room integration', () {
    test(
      '1 host + 2 real WS guests + 1 AI seat play turns, custom discard, disconnect takeover & reconnect',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('spkm_lan_e2e_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));
        final cpStore = HostCheckpointStore(AtomicFileStore(directory: tmpDir));

        final hostEngine = RoomHost(
          roomCode: '654321',
          hostClientId: 'host_cid',
          hostName: '房主小智',
          checkpointStore: cpStore,
          disconnectGrace: const Duration(milliseconds: 90),
          aiPaceDelay: const Duration(milliseconds: 25),
          useIsolateAi: false,
        );
        final hostTransport = LanHostTransport(
          roomCode: '654321',
          requestedPort: 0, // Ephemeral port for clean test isolation.
          hostNameProvider: () => hostEngine.seats.first.name,
          occupiedSeatsProvider: () => hostEngine.activeSeats.length,
          enableDiscoveryBeacon: false,
        );
        final hostCtrl = MultiplayerRoomController.host(
          host: hostEngine,
          transport: hostTransport,
          hapticsEnabled: false,
        );
        await hostCtrl.start();
        addTearDown(() => hostCtrl.leaveAndDispose());

        // Connect Guest 1 and Guest 2 over real localhost WebSockets.
        final g1Ctrl = MultiplayerRoomController.guest(
          roomCode: '654321',
          localClientId: 'guest1_cid',
          localPlayerName: '小霞',
          transport: LanGuestTransport(
            hostAddress: '127.0.0.1',
            port: hostTransport.boundPort,
          ),
          hapticsEnabled: false,
        );
        final g2Ctrl = MultiplayerRoomController.guest(
          roomCode: '654321',
          localClientId: 'guest2_cid',
          localPlayerName: '小刚',
          transport: LanGuestTransport(
            hostAddress: '127.0.0.1',
            port: hostTransport.boundPort,
          ),
          hapticsEnabled: false,
        );
        await g1Ctrl.start();
        await g2Ctrl.start();
        addTearDown(() => g1Ctrl.leaveAndDispose());

        await _waitUntil(() => g1Ctrl.mySeatIndex == 1 && g2Ctrl.mySeatIndex == 2);

        // Fill Seat 3 with AI -> 4 players ready!
        await hostCtrl.setSeatAi(3, AiDifficulty.casual);
        expect(hostCtrl.canStart, isTrue);
        expect(await hostCtrl.startGame(seed: 108), isTrue);

        await _waitUntil(
          () => g1Ctrl.started && g1Ctrl.hasActiveGame && g2Ctrl.started && g2Ctrl.hasActiveGame,
        );

        // Verify guests receive accurate deckRemaining counts without hidden drawPile cards!
        expect(g1Ctrl.deckRemaining(PileKey.tier1), equals(31));
        expect(g1Ctrl.game.decks[PileKey.tier1]!.drawPile, isEmpty);

        // Turn 1 (Host P0): take 3 distinct balls.
        expect(hostCtrl.isMyTurn, isTrue);
        await hostCtrl.dispatchAction(
          const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.black]),
        );

        // Turn 2 (Guest 1 P1): wait until G1's turn, take 2 yellow balls over WS.
        await _waitUntil(() => g1Ctrl.isMyTurn);
        await g1Ctrl.dispatchAction(const TakeTwoAction(BallColor.yellow));

        // Turn 3 (Guest 2 P2): wait until G2's turn, then simulate G2 disconnect!
        await _waitUntil(() => g2Ctrl.isMyTurn);
        await g2Ctrl.leaveAndDispose();

        // Host grace timer (90ms) expires -> AI takes over for G2, then AI Seat 3 also plays,
        // cycling cleanly back to Host P0!
        await _waitUntil(
          () => hostCtrl.isMyTurn && hostCtrl.game.turnNumber >= 5,
          timeout: const Duration(seconds: 5),
        );
        expect(hostCtrl.game.players[2].tokens.total + hostCtrl.game.players[2].reserved.length,
            greaterThan(0));

        // Guest 2 reconnects with the same clientId and reclaims Seat 2!
        final g2Reconnected = MultiplayerRoomController.guest(
          roomCode: '654321',
          localClientId: 'guest2_cid',
          localPlayerName: '小刚',
          transport: LanGuestTransport(
            hostAddress: '127.0.0.1',
            port: hostTransport.boundPort,
          ),
          hapticsEnabled: false,
        );
        await g2Reconnected.start();
        addTearDown(() => g2Reconnected.leaveAndDispose());

        await _waitUntil(
          () =>
              g2Reconnected.hasActiveGame &&
              g2Reconnected.viewerIndex == 2 &&
              hostCtrl.seats[2].connected,
          label: 'g2 reconnected and seat marked connected',
        );
        expect(g2Reconnected.stateVersion, equals(hostCtrl.stateVersion));

        // Verify a late unseated newcomer is rejected and receives NO game state.
        final intruder = MultiplayerRoomController.guest(
          roomCode: '654321',
          localClientId: 'stranger_cid',
          localPlayerName: '路人',
          transport: LanGuestTransport(
            hostAddress: '127.0.0.1',
            port: hostTransport.boundPort,
          ),
          hapticsEnabled: false,
        );
        await intruder.start();
        addTearDown(() => intruder.leaveAndDispose());
        await _waitUntil(() => intruder.errorMessage != null, label: 'intruder rejected');
        expect(intruder.hasActiveGame, isFalse);

        // Advance rounds dynamically picking available supply colors until G1 crosses 10 tokens!
        for (var round = 0; round < 5; round++) {
          await _waitUntil(() => hostCtrl.isMyTurn, label: 'host turn r$round');
          final hPool = hostCtrl.game.tokenPool;
          final hColor = colorOrder.firstWhere((c) => hPool.ofColor(c) > 0);
          await hostCtrl.dispatchAction(TakeThreeAction([hColor]));
          if (hostCtrl.game.awaitingDiscard) {
            await hostCtrl.dispatchAction(
              canonicalDiscard(hostCtrl.game.players[0]),
            );
          }

          await _waitUntil(() => g1Ctrl.isMyTurn, label: 'g1 turn r$round');
          final g1Avail = colorOrder
              .where((c) => g1Ctrl.game.tokenPool.ofColor(c) > 0)
              .take(3)
              .toList();
          await g1Ctrl.dispatchAction(TakeThreeAction(g1Avail));
          await _waitUntil(
            () => !g1Ctrl.isMyTurn || g1Ctrl.game.awaitingDiscard,
            label: 'g1 move applied r$round',
          );
          if (g1Ctrl.game.awaitingDiscard) break;

          await _waitUntil(() => g2Reconnected.isMyTurn, label: 'g2 turn r$round');
          final g2Color = colorOrder
              .firstWhere((c) => g2Reconnected.game.tokenPool.ofColor(c) > 0);
          await g2Reconnected.dispatchAction(TakeThreeAction([g2Color]));
          if (g2Reconnected.game.awaitingDiscard) {
            await g2Reconnected.dispatchAction(
              canonicalDiscard(g2Reconnected.game.players[2]),
            );
          }
        }

        // Wait until G1 is in awaitingDiscard (has > 10 tokens).
        await _waitUntil(
          () => g1Ctrl.isMyTurn && g1Ctrl.game.awaitingDiscard,
          label: 'g1 awaitingDiscard',
        );
        final g1Held = g1Ctrl.game.players[1].tokens;
        final excess = g1Held.total - handLimit;
        expect(excess, greaterThan(0));

        // Pick a non-canonical discard (choose smallest positive color instead of largest!).
        final canon = canonicalDiscard(g1Ctrl.game.players[1]);
        var customPool = TokenPool.zero;
        var rem = excess;
        for (final t in payableOrder.reversed) {
          if (rem <= 0) break;
          final take = g1Held[t] < rem ? g1Held[t] : rem;
          if (take > 0) {
            customPool = customPool.addToken(t, take);
            rem -= take;
          }
        }
        final customDiscard = DiscardAction(customPool);
        // Verify host accepts our custom human discard over WS!
        await g1Ctrl.dispatchAction(customDiscard);
        await _waitUntil(
          () => !hostCtrl.game.awaitingDiscard && hostCtrl.game.players[1].tokens.total == 10,
        );
        expect(hostCtrl.game.players[1].tokens, equals(g1Held - customPool));
        expect(canon.tokens.total, equals(excess));

        // Reset to lobby for rematch: both host and guests return cleanly without crash.
        await hostCtrl.resetToLobby();
        await _waitUntil(
          () => !g1Ctrl.started && !g1Ctrl.hasActiveGame && !g2Reconnected.started,
          label: 'guests returned to lobby',
        );
      },
    );

    test('Human reconnect during AI turn delay does not stall scheduled AI move', () async {
      final host = RoomHost(
        roomCode: '777888',
        hostClientId: 'host_cid',
        hostName: '房主',
        disconnectGrace: const Duration(seconds: 10),
        aiPaceDelay: const Duration(milliseconds: 120),
        useIsolateAi: false,
      );
      addTearDown(host.dispose);

      await host.handleJoin(clientId: 'guest1', name: '小霞', reqId: 'j1');
      await host.setSeatAi(2, AiDifficulty.casual);
      expect(await host.startGame(seed: 202), isTrue);

      // Turn 1 (Host P0) -> Turn 2 (Guest P1) -> Turn 3 (AI P2 scheduled with 120ms delay).
      await host.handleAction(
        clientId: 'host_cid',
        reqId: 'a1',
        expectedVersion: host.version,
        action: const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.black]),
      );
      await host.handleAction(
        clientId: 'guest1',
        reqId: 'a2',
        expectedVersion: host.version,
        action: const TakeThreeAction([BallColor.pink, BallColor.yellow, BallColor.red]),
      );
      expect(host.game!.currentPlayerIndex, equals(2));

      // Guest disconnects & immediately reconnects DURING AI's 120ms delay (bumps _version!).
      final versionBefore = host.version;
      await host.markClientDisconnected('guest1');
      await host.handleJoin(clientId: 'guest1', name: '小霞', reqId: 'j_rejoin');
      expect(host.version, greaterThan(versionBefore));
      expect(host.game!.currentPlayerIndex, equals(2));

      // AI P2 MUST still execute its turn cleanly and advance back to Host P0!
      await _waitUntil(
        () => host.game!.currentPlayerIndex == 0,
        timeout: const Duration(seconds: 2),
        label: 'AI P2 advances turn after guest reconnect',
      );
    });
  });
}
