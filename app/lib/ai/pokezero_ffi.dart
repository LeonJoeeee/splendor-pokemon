// Pure-Dart native ARM64 NEON C++17 dart:ffi bridge for PokeZero-Uni (PZ02, 2P/3P/4P).
//
// IMPORTANT: Keep this file 100% pure Dart (ZERO package:flutter / dart:ui imports!)
// so standalone Dart CLI tools (`train/scripts/dart_opponent_bridge.dart`,
// `app/tool/benchmark_ai.dart`) compile and run cleanly outside the Flutter engine.
// Flutter asset loading & ValueNotifier UI binding live in `lib/ui/pokezero_loader.dart`.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../data/cards.dart';
import '../engine/engine.dart';

const String kDefaultPokeZeroAsset = 'assets/models/pokezero_uni_v3.fp16.bin';
const int kPublicStateIntCount = 826;
const int kPublicStateByteSize = kPublicStateIntCount * 4; // 3304 bytes

// ---------------- C ABI Function Typedefs ----------------
typedef _LoadBytesNative = Pointer<Void> Function(
    Pointer<Uint8> data, Int32 len);
typedef _LoadBytesDart = Pointer<Void> Function(Pointer<Uint8> data, int len);

typedef _FreeNative = Void Function(Pointer<Void> handle);
typedef _FreeDart = void Function(Pointer<Void> handle);

typedef _StructSizeNative = Int32 Function();
typedef _StructSizeDart = int Function();

typedef _ChooseActionNative = Int32 Function(
  Pointer<Void> handle,
  Pointer<Int32> pubState,
  Uint64 rngSeed,
  Int32 numWorlds,
  Int32 totalSims,
  Pointer<Int32> outAction,
  Pointer<Float> outRootWinProbs,
);
typedef _ChooseActionDart = int Function(
  Pointer<Void> handle,
  Pointer<Int32> pubState,
  int rngSeed,
  int numWorlds,
  int totalSims,
  Pointer<Int32> outAction,
  Pointer<Float> outRootWinProbs,
);

/// Packs strictly public + acting-player-owned state into the flat 826-int32
/// `PZPublicState` wire buffer. Hidden `drawPile` card IDs and opponents'
/// blind-reserved card IDs are NEVER serialized.
Int32List packPublicState(GameState state) {
  final buf = Int32List(kPublicStateIntCount);
  final n = state.players.length;
  final viewer = state.currentPlayerIndex;

  buf[0] = n;
  buf[1] = viewer;
  buf[2] = state.turnNumber;
  buf[3] = state.roundStartIndex;
  buf[4] = state.lastProgressTurn;
  buf[5] = state.endTriggeredByPlayerIndex ?? -1;
  buf[6] = state.awaitingDiscard ? 1 : 0;
  buf[7] = state.awaitingEvolve ? 1 : 0;
  buf[8] = state.config.evolveFromReserved ? 1 : 0;

  // [9..14]: token_pool[6]
  final pool = state.tokenPool.toList();
  for (var t = 0; t < 6; t++) {
    buf[9 + t] = pool[t];
  }

  // [15..28]: face_up[14] (tier1[0..3], tier2[0..3], tier3[0..3], rare[0], leg[0])
  var fIdx = 15;
  for (final pile in allPiles) {
    final fu = state.decks[pile]!.faceUp;
    for (final card in fu) {
      buf[fIdx++] = card?.index ?? -1;
    }
  }

  // [29..33]: public draw_pile_counts[5] ONLY (never hidden card IDs!)
  for (var p = 0; p < allPiles.length; p++) {
    buf[29 + p] = state.decks[allPiles[p]]!.drawPile.length;
  }

  // Per-player fields
  for (var p = 0; p < n; p++) {
    final pl = state.players[p];

    // [34..57]: tokens[4][6]
    final pt = pl.tokens.toList();
    for (var t = 0; t < 6; t++) {
      buf[34 + p * 6 + t] = pt[t];
    }

    // [58..61]: purchased_len[4], [62..421]: purchased[4][90]
    final plen = pl.purchased.length.clamp(0, 90);
    buf[58 + p] = plen;
    for (var i = 0; i < plen; i++) {
      buf[62 + p * 90 + i] = pl.purchased[i].index;
    }

    // [422..425]: evolved_len[4], [426..785]: evolved[4][90]
    final elen = pl.evolved.length.clamp(0, 90);
    buf[422 + p] = elen;
    for (var i = 0; i < elen; i++) {
      buf[426 + p * 90 + i] = pl.evolved[i].index;
    }

    // [786..789]: reserved_len[4], [790..801]: reserved[4][3],
    // [802..813]: reserved_is_blind[4][3], [814..825]: reserved_blind_pile[4][3]
    final rlen = pl.reserved.length.clamp(0, 3);
    buf[786 + p] = rlen;
    for (var j = 0; j < rlen; j++) {
      final card = pl.reserved[j];
      final isBlind = pl.blindReservedIds.contains(card.id);
      buf[802 + p * 3 + j] = isBlind ? 1 : 0;
      buf[814 + p * 3 + j] = card.pileKey.index.clamp(0, 2);
      // NEVER transmit opponents' blind-reserved card index across FFI!
      buf[790 + p * 3 + j] = (p == viewer || !isBlind) ? card.index : -1;
    }
  }

  return buf;
}

/// Decodes the fixed 8-int32 action tuple returned by `pz_mobile_choose_action`.
GameAction? decodeMobileAction(Int32List act) {
  switch (act[0]) {
    case 0:
      return null; // PASS (no legal moves)
    case 1:
      return BuyAction(cardId: allCards[act[1]].id, fromReserved: false);
    case 2:
      return BuyAction(cardId: allCards[act[1]].id, fromReserved: true);
    case 3:
      return ReserveAction.board(allCards[act[1]].id);
    case 4:
      return ReserveAction.deck(act[1]);
    case 5:
      final cnt = act[1].clamp(1, 3);
      return TakeThreeAction([
        for (var i = 0; i < cnt; i++) BallColor.values[act[2 + i]],
      ]);
    case 6:
      return TakeTwoAction(BallColor.values[act[1]]);
    case 7:
      return DiscardAction(TokenPool(
        red: act[1],
        blue: act[2],
        black: act[3],
        pink: act[4],
        yellow: act[5],
        master: act[6],
      ));
    case 8:
      return EvolveAction(
        fromCardId: allCards[act[1]].id,
        toCardId: allCards[act[2]].id,
      );
    case 9:
      return const EndTurnAction();
    default:
      return null;
  }
}

class PokeZeroDecision {
  final GameAction? action;
  final List<double> rootWinProbs;

  const PokeZeroDecision({
    required this.action,
    required this.rootWinProbs,
  });
}

// ---------------- Native Worker Bindings (Owned by ONE Isolate) ----------------
class _NativeWorkerHandle {
  final _FreeDart _free;
  final _ChooseActionDart _chooseAction;
  Pointer<Void> _modelPtr;
  final Pointer<Int32> _stateBuf;
  final Pointer<Int32> _outAction;
  final Pointer<Float> _outWinProbs;

  _NativeWorkerHandle._(
    this._free,
    this._chooseAction,
    this._modelPtr,
    this._stateBuf,
    this._outAction,
    this._outWinProbs,
  );

  static _NativeWorkerHandle? open(String? libPath, Uint8List modelBytes) {
    DynamicLibrary lib;
    try {
      if (libPath != null && libPath.isNotEmpty) {
        lib = DynamicLibrary.open(libPath);
      } else if (Platform.isAndroid) {
        lib = DynamicLibrary.open('libpokezero_mobile.so');
      } else {
        return null;
      }
    } catch (_) {
      return null;
    }

    try {
      final structSize =
          lib.lookupFunction<_StructSizeNative, _StructSizeDart>(
              'pz_mobile_struct_size');
      if (structSize() != kPublicStateByteSize) return null;

      final loadBytes = lib.lookupFunction<_LoadBytesNative, _LoadBytesDart>(
          'pz_mobile_load_bytes');
      final freeFn =
          lib.lookupFunction<_FreeNative, _FreeDart>('pz_mobile_free');
      final chooseFn =
          lib.lookupFunction<_ChooseActionNative, _ChooseActionDart>(
              'pz_mobile_choose_action');

      final rawPtr = calloc<Uint8>(modelBytes.length);
      Pointer<Void> modelPtr = nullptr;
      try {
        rawPtr.asTypedList(modelBytes.length).setAll(0, modelBytes);
        modelPtr = loadBytes(rawPtr, modelBytes.length);
      } finally {
        calloc.free(rawPtr);
      }
      if (modelPtr == nullptr) return null;

      return _NativeWorkerHandle._(
        freeFn,
        chooseFn,
        modelPtr,
        calloc<Int32>(kPublicStateIntCount),
        calloc<Int32>(8),
        calloc<Float>(4),
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, Object?> search(
    Int32List packedState,
    int rngSeed,
    int numWorlds,
    int totalSims,
  ) {
    if (_modelPtr == nullptr) return {'rc': -1};
    _stateBuf.asTypedList(kPublicStateIntCount).setAll(0, packedState);
    final rc = _chooseAction(
      _modelPtr,
      _stateBuf,
      rngSeed,
      numWorlds,
      totalSims,
      _outAction,
      _outWinProbs,
    );
    return {
      'rc': rc,
      'action': Int32List.fromList(_outAction.asTypedList(8)),
      'winProbs': Float32List.fromList(_outWinProbs.asTypedList(4)),
    };
  }

  void dispose() {
    if (_modelPtr != nullptr) {
      _free(_modelPtr);
      _modelPtr = nullptr;
    }
    calloc.free(_stateBuf);
    calloc.free(_outAction);
    calloc.free(_outWinProbs);
  }
}

void _pokeZeroIsolateMain(List<Object?> initMsg) {
  final replyPort = initMsg[0] as SendPort;
  final libPath = initMsg[1] as String?;
  final modelData = initMsg[2] as TransferableTypedData;
  final modelBytes = modelData.materialize().asUint8List();

  final handle = _NativeWorkerHandle.open(libPath, modelBytes);
  if (handle == null) {
    replyPort.send(null);
    return;
  }

  final cmdPort = ReceivePort();
  replyPort.send(cmdPort.sendPort);

  cmdPort.listen((dynamic message) {
    if (message == 'CLOSE') {
      handle.dispose();
      cmdPort.close();
      return;
    }
    if (message is List && message.isNotEmpty && message[0] == 'CLOSE') {
      final ackPort = message.length > 1 ? message[1] as SendPort? : null;
      handle.dispose();
      cmdPort.close();
      ackPort?.send(true);
      return;
    }
    final req = message as List<Object?>;
    final respPort = req[0] as SendPort;
    final stateTransfer = req[1] as TransferableTypedData;
    final seed = req[2] as int;
    final worlds = req[3] as int;
    final sims = req[4] as int;

    final packed = stateTransfer.materialize().asInt32List();
    final res = handle.search(packed, seed, worlds, sims);
    respPort.send(res);
  });
}

/// Pure-Dart singleton manager for the native PokeZero-Uni engine.
/// Holds ONE persistent background Isolate so weights load once and UI never hitches.
class PokeZeroEngine {
  PokeZeroEngine._();
  static final PokeZeroEngine instance = PokeZeroEngine._();

  bool _isReady = false;
  bool get isReady => _isReady;

  final StreamController<bool> _readyController =
      StreamController<bool>.broadcast();
  Stream<bool> get readyStream => _readyController.stream;

  void _setReady(bool value) {
    if (_isReady != value) {
      _isReady = value;
      _readyController.add(value);
    }
  }

  SendPort? _workerPort;
  Isolate? _isolate;
  _NativeWorkerHandle? _syncHandle;

  /// Starts the persistent native worker Isolate from raw PZ02 FP16 [modelBytes].
  /// Returns `true` iff native neural inference loaded and verified cleanly.
  Future<bool> initWithBytes(
    Uint8List modelBytes, {
    String? overrideLibPath,
    bool alsoEnableSyncForTests = false,
  }) async {
    await dispose();
    if (modelBytes.length < 36) {
      _setReady(false);
      return false;
    }

    final readyPort = ReceivePort();
    try {
      _isolate = await Isolate.spawn(
        _pokeZeroIsolateMain,
        [
          readyPort.sendPort,
          overrideLibPath,
          TransferableTypedData.fromList([modelBytes]),
        ],
        debugName: 'pokezero_native_worker',
      );
      final port = await readyPort.first as SendPort?;
      readyPort.close();
      if (port == null) {
        _isolate?.kill(priority: Isolate.immediate);
        _isolate = null;
        _setReady(false);
        return false;
      }
      _workerPort = port;
      if (alsoEnableSyncForTests) {
        _syncHandle = _NativeWorkerHandle.open(overrideLibPath, modelBytes);
      }
      _setReady(true);
      return true;
    } catch (_) {
      readyPort.close();
      await dispose();
      return false;
    }
  }

  static const int defaultWorlds = 4;
  static const int defaultSims = 4096;

  final Set<ReceivePort> _pendingPorts = {};

  /// Runs fair Multi-World MaxN CRN-PUCT search on the background worker Isolate.
  /// Returns `null` if native engine is not ready or encounters an error.
  Future<PokeZeroDecision?> chooseMoveAsync(
    GameState fairState, {
    required int pubSeed,
    int numWorlds = defaultWorlds,
    int totalSims = defaultSims,
  }) async {
    final port = _workerPort;
    if (!_isReady || port == null) return null;

    final packed = packPublicState(fairState);
    final respPort = ReceivePort();
    _pendingPorts.add(respPort);
    try {
      port.send([
        respPort.sendPort,
        TransferableTypedData.fromList([packed]),
        pubSeed,
        numWorlds,
        totalSims,
      ]);
      final raw = await respPort.first;
      if (raw is! Map<String, Object?>) return null;
      return _parseAndValidate(fairState, raw);
    } catch (_) {
      return null;
    } finally {
      _pendingPorts.remove(respPort);
      respPort.close();
    }
  }

  /// Optional synchronous search (used when initialized with `alsoEnableSyncForTests: true`).
  PokeZeroDecision? chooseMoveSync(
    GameState fairState, {
    required int pubSeed,
    int numWorlds = defaultWorlds,
    int totalSims = defaultSims,
  }) {
    final h = _syncHandle;
    if (h == null) return null;
    final packed = packPublicState(fairState);
    final res = h.search(packed, pubSeed, numWorlds, totalSims);
    return _parseAndValidate(fairState, res);
  }

  PokeZeroDecision? _parseAndValidate(
    GameState fairState,
    Map<String, Object?> res,
  ) {
    final rc = (res['rc'] as int?) ?? -1;
    if (rc < 0) return null;
    final winList = res['winProbs'] as Float32List?;
    final winProbs = winList != null
        ? List<double>.generate(4, (i) => winList[i].toDouble())
        : const [0.25, 0.25, 0.25, 0.25];
    if (rc == 0) {
      return PokeZeroDecision(action: null, rootWinProbs: winProbs);
    }
    final actTuple = res['action'] as Int32List;
    final action = decodeMobileAction(actTuple);
    if (action == null) return null;
    // Defense-in-depth legality verification against Dart authoritative rules engine!
    try {
      applyAction(fairState, action);
    } catch (_) {
      return null;
    }
    return PokeZeroDecision(action: action, rootWinProbs: winProbs);
  }

  Future<void> dispose() async {
    _setReady(false);
    final port = _workerPort;
    final isolate = _isolate;
    _workerPort = null;
    _isolate = null;
    if (port != null) {
      final ackPort = ReceivePort();
      try {
        port.send(['CLOSE', ackPort.sendPort]);
        await ackPort.first.timeout(const Duration(seconds: 6));
      } catch (_) {
      } finally {
        ackPort.close();
      }
    }
    isolate?.kill(priority: Isolate.beforeNextEvent);
    // Unblock any in-flight chooseMoveAsync calls immediately instead of hanging.
    for (final p in List<ReceivePort>.of(_pendingPorts)) {
      try {
        p.sendPort.send(null);
      } catch (_) {}
    }
    _pendingPorts.clear();
    _syncHandle?.dispose();
    _syncHandle = null;
  }
}
