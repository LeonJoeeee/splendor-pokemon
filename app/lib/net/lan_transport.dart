// On-phone LAN / Hotspot transport using native dart:io HttpServer + WebSocket
// + UDP broadcast room discovery (zero external server or internet required).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'protocol.dart';
import 'transport.dart';

class DiscoveredLanRoom {
  final String roomCode;
  final String hostName;
  final String address;
  final int port;
  final int occupiedSeats;
  final int maxSeats;
  final DateTime lastSeen;

  const DiscoveredLanRoom({
    required this.roomCode,
    required this.hostName,
    required this.address,
    required this.port,
    required this.occupiedSeats,
    required this.maxSeats,
    required this.lastSeen,
  });

  String get endpoint => '$address:$port';
}

/// Resolves the phone's best non-loopback IPv4 LAN/Hotspot address.
Future<String?> detectLocalIpv4() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    String? fallback;
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        final ip = addr.address;
        if (ip.startsWith('192.168.') || ip.startsWith('10.')) {
          return ip;
        }
        fallback ??= ip;
      }
    }
    return fallback;
  } catch (_) {
    return null;
  }
}

/// Runs an authoritative WebSocket server directly inside the host's Android phone.
class LanHostTransport implements HostTransport {
  @override
  final String roomCode;
  final int requestedPort;
  final String Function() hostNameProvider;
  final int Function() occupiedSeatsProvider;
  final bool enableDiscoveryBeacon;

  HttpServer? _server;
  RawDatagramSocket? _beaconSocket;
  Timer? _beaconTimer;
  String? _localIp;
  int _boundPort = defaultLanPort;
  int _peerSeq = 0;

  final Map<String, WebSocket> _peers = {};
  final _incomingCtrl = StreamController<IncomingTransportMessage>.broadcast();
  final _disconnectCtrl = StreamController<String>.broadcast();

  LanHostTransport({
    required this.roomCode,
    required this.hostNameProvider,
    required this.occupiedSeatsProvider,
    this.requestedPort = defaultLanPort,
    this.enableDiscoveryBeacon = true,
  });

  int get boundPort => _boundPort;
  String? get localIp => _localIp;

  @override
  String? get joinHint =>
      _localIp != null ? '$_localIp:$_boundPort' : '127.0.0.1:$_boundPort';

  @override
  Stream<IncomingTransportMessage> get incomingFromGuests =>
      _incomingCtrl.stream;

  @override
  Stream<String> get guestDisconnected => _disconnectCtrl.stream;

  @override
  Future<void> start() async {
    _localIp = await detectLocalIpv4();
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, requestedPort);
    } on SocketException {
      // Fallback to ephemeral port if default port is busy.
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    _boundPort = _server!.port;

    _server!.listen((HttpRequest req) async {
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        ws.pingInterval = const Duration(seconds: 4);
        final peerId = 'lan_${++_peerSeq}';
        _peers[peerId] = ws;
        ws.listen(
          (dynamic raw) {
            if (raw is! String) return;
            try {
              final decoded = jsonDecode(raw) as Map<String, dynamic>;
              _incomingCtrl.add(
                IncomingTransportMessage(peerId, WireMessage.fromJson(decoded)),
              );
            } catch (_) {
              // Ignore malformed frames.
            }
          },
          onDone: () {
            _peers.remove(peerId);
            if (!_disconnectCtrl.isClosed) _disconnectCtrl.add(peerId);
          },
          onError: (_) {
            _peers.remove(peerId);
            if (!_disconnectCtrl.isClosed) _disconnectCtrl.add(peerId);
          },
        );
      } else {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'roomCode': roomCode, 'port': _boundPort}))
          ..close();
      }
    });

    if (enableDiscoveryBeacon) {
      await _startBeacon();
    }
  }

  Future<void> _startBeacon() async {
    try {
      _beaconSocket =
          await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _beaconSocket!.broadcastEnabled = true;
      _beaconTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) {
        final payload = utf8.encode(
          jsonEncode({
            'app': 'splendor_pokemon',
            'rc': roomCode,
            'hn': hostNameProvider(),
            'p': _boundPort,
            'occ': occupiedSeatsProvider(),
            'max': maxRoomSeats,
          }),
        );
        try {
          _beaconSocket?.send(
            payload,
            InternetAddress('255.255.255.255'),
            lanDiscoveryPort,
          );
        } catch (_) {
          // Broadcast can fail on cellular-only interfaces; safe to ignore.
        }
      });
    } catch (_) {
      // Discovery beacon is best-effort; manual IP join always works.
    }
  }

  @override
  Future<void> sendToGuest(String guestPeerId, WireMessage message) async {
    final ws = _peers[guestPeerId];
    if (ws != null && ws.readyState == WebSocket.open) {
      ws.add(jsonEncode(message.toJson()));
    }
  }

  @override
  Future<void> broadcast(WireMessage message) async {
    final encoded = jsonEncode(message.toJson());
    for (final ws in List<WebSocket>.of(_peers.values)) {
      if (ws.readyState == WebSocket.open) {
        ws.add(encoded);
      }
    }
  }

  @override
  Future<void> close() async {
    _beaconTimer?.cancel();
    _beaconSocket?.close();
    for (final ws in List<WebSocket>.of(_peers.values)) {
      await ws.close();
    }
    _peers.clear();
    await _server?.close(force: true);
    await _incomingCtrl.close();
    await _disconnectCtrl.close();
  }
}

/// Guest WebSocket client connecting to a [LanHostTransport] on Wi-Fi or hotspot.
class LanGuestTransport implements GuestTransport {
  final String hostAddress;
  final int port;

  WebSocket? _ws;
  final _incomingCtrl = StreamController<WireMessage>.broadcast();
  final _stateCtrl = StreamController<TransportConnectionState>.broadcast();
  bool _closed = false;

  LanGuestTransport({
    required this.hostAddress,
    this.port = defaultLanPort,
  });

  @override
  Stream<WireMessage> get incomingFromHost => _incomingCtrl.stream;

  @override
  Stream<TransportConnectionState> get connectionState => _stateCtrl.stream;

  @override
  Future<void> connect() async {
    if (_closed) return;
    _stateCtrl.add(TransportConnectionState.connecting);
    final url = 'ws://$hostAddress:$port';
    _ws = await WebSocket.connect(url).timeout(const Duration(seconds: 6));
    _ws!.pingInterval = const Duration(seconds: 5);
    _stateCtrl.add(TransportConnectionState.connected);

    _ws!.listen(
      (dynamic raw) {
        if (raw is! String) return;
        try {
          final decoded = jsonDecode(raw) as Map<String, dynamic>;
          _incomingCtrl.add(WireMessage.fromJson(decoded));
        } catch (_) {}
      },
      onDone: () {
        if (!_closed && !_stateCtrl.isClosed) {
          _stateCtrl.add(TransportConnectionState.disconnected);
        }
      },
      onError: (_) {
        if (!_closed && !_stateCtrl.isClosed) {
          _stateCtrl.add(TransportConnectionState.disconnected);
        }
      },
    );
  }

  @override
  Future<void> sendToHost(WireMessage message) async {
    if (_ws != null && _ws!.readyState == WebSocket.open) {
      _ws!.add(jsonEncode(message.toJson()));
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _ws?.close();
    await _incomingCtrl.close();
    await _stateCtrl.close();
  }
}

/// Listens for nearby LAN/Hotspot rooms broadcast by [LanHostTransport].
class LanRoomScanner {
  RawDatagramSocket? _socket;
  Timer? _pruneTimer;
  final Map<String, DiscoveredLanRoom> _rooms = {};
  final _ctrl = StreamController<List<DiscoveredLanRoom>>.broadcast();

  Stream<List<DiscoveredLanRoom>> get rooms => _ctrl.stream;

  Future<void> start() async {
    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        lanDiscoveryPort,
        reuseAddress: true,
      );
      _socket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _socket!.receive();
        if (dg == null) return;
        try {
          final map = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
          if (map['app'] != 'splendor_pokemon') return;
          final room = DiscoveredLanRoom(
            roomCode: map['rc'] as String,
            hostName: (map['hn'] as String?) ?? '房主',
            address: dg.address.address,
            port: (map['p'] as num).toInt(),
            occupiedSeats: (map['occ'] as num).toInt(),
            maxSeats: (map['max'] as num).toInt(),
            lastSeen: DateTime.now(),
          );
          _rooms['${room.address}:${room.port}'] = room;
          if (!_ctrl.isClosed) _ctrl.add(_rooms.values.toList());
        } catch (_) {}
      });

      _pruneTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        final now = DateTime.now();
        final before = _rooms.length;
        _rooms.removeWhere(
          (_, r) => now.difference(r.lastSeen) > const Duration(seconds: 5),
        );
        if (_rooms.length != before && !_ctrl.isClosed) {
          _ctrl.add(_rooms.values.toList());
        }
      });
    } catch (_) {
      // Port may already be in use on same device; manual IP still works.
    }
  }

  void dispose() {
    _pruneTimer?.cancel();
    _socket?.close();
    _ctrl.close();
  }
}
