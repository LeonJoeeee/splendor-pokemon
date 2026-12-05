// Reliable framing layer over Agora RTC DataStream (strict 1 KB / packet limit,
// 6 KB/s rate cap, UDP-based). Handles automatic gzip compression, <= 800 B
// chunking, CRC-16/CCITT integrity verification, out-of-order reassembly,
// duplicate suppression, and stale partial-frame pruning.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'protocol.dart';

class ReliableFrameCodec {
  static const int magic = 0x53; // 'S'
  static const int headerBytes = 8;
  static const int maxPacketBytes = 800; // Safe margin below Agora's 1024B cap.
  static const int maxPayloadPerChunk = maxPacketBytes - headerBytes;
  static const int _flagGzip = 0x01;

  int _msgSeq;

  /// Starts from a cryptographically random 16-bit sequence so a host restarting
  /// after a crash won't collide with guests' recent 128-message dedupe window.
  ReliableFrameCodec({int? initialSeq})
      : _msgSeq = (initialSeq ?? _randomSeq()) & 0xFFFF;

  static int _randomSeq() {
    try {
      return math.Random.secure().nextInt(0x10000);
    } catch (_) {
      return math.Random().nextInt(0x10000);
    }
  }

  static int crc16Ccitt(List<int> data, [int start = 0, int? end]) {
    var crc = 0xFFFF;
    final limit = end ?? data.length;
    for (var i = start; i < limit; i++) {
      crc ^= (data[i] & 0xFF) << 8;
      for (var bit = 0; bit < 8; bit++) {
        if ((crc & 0x8000) != 0) {
          crc = ((crc << 1) ^ 0x1021) & 0xFFFF;
        } else {
          crc = (crc << 1) & 0xFFFF;
        }
      }
    }
    return crc;
  }

  /// Encodes [message] into 1..N packets, each guaranteed <= [maxPacketBytes].
  List<Uint8List> encode(WireMessage message) {
    final raw = utf8.encode(jsonEncode(message.toJson()));
    final gz = gzip.encode(raw);
    final useGzip = gz.length < raw.length;
    final payload = useGzip ? gz : raw;
    final flags = useGzip ? _flagGzip : 0;

    final totalChunks =
        ((payload.length + maxPayloadPerChunk - 1) ~/ maxPayloadPerChunk)
            .clamp(1, 255);
    if (payload.length > maxPayloadPerChunk * 255) {
      throw ArgumentError('WireMessage exceeds maximum frameable size');
    }

    final msgId = (++_msgSeq) & 0xFFFF;
    final frames = <Uint8List>[];

    for (var idx = 0; idx < totalChunks; idx++) {
      final start = idx * maxPayloadPerChunk;
      final end = (start + maxPayloadPerChunk).clamp(0, payload.length);
      final chunkLen = end - start;
      final crc = crc16Ccitt(payload, start, end);

      final out = Uint8List(headerBytes + chunkLen);
      out[0] = magic;
      out[1] = flags;
      out[2] = (msgId >> 8) & 0xFF;
      out[3] = msgId & 0xFF;
      out[4] = idx;
      out[5] = totalChunks;
      out[6] = (crc >> 8) & 0xFF;
      out[7] = crc & 0xFF;
      for (var i = 0; i < chunkLen; i++) {
        out[headerBytes + i] = payload[start + i];
      }
      frames.add(out);
    }

    return frames;
  }
}

class _PartialMessage {
  final int totalChunks;
  final bool gzipped;
  final DateTime createdAt;
  final List<Uint8List?> chunks;
  int receivedCount = 0;

  _PartialMessage({
    required this.totalChunks,
    required this.gzipped,
    required this.createdAt,
  }) : chunks = List<Uint8List?>.filled(totalChunks, null);
}

/// Reassembles incoming frames per sender, verifying CRC-16 and pruning stale partials.
class FrameReassembler {
  final Duration staleTimeout;
  final Map<String, _PartialMessage> _partials = {};
  final Set<String> _completedRecently = {};
  final List<String> _completedOrder = [];
  static const int _maxCompletedCache = 128;

  FrameReassembler({this.staleTimeout = const Duration(seconds: 10)});

  int get pendingCount => _partials.length;

  /// Clears partial frames and dedupe history for [senderKey] (e.g. when a peer
  /// or restarted host disconnects/rejoins an Agora channel).
  void clearSender(String senderKey) {
    final prefix = '$senderKey#';
    _partials.removeWhere((k, _) => k.startsWith(prefix));
    _completedRecently.removeWhere((k) => k.startsWith(prefix));
    _completedOrder.removeWhere((k) => k.startsWith(prefix));
  }

  /// Feeds one raw packet from [senderKey]. Returns decoded [WireMessage] when complete.
  WireMessage? feed(String senderKey, Uint8List packet, {DateTime? now}) {
    final ts = now ?? DateTime.now();
    _pruneStale(ts);

    if (packet.length < ReliableFrameCodec.headerBytes) return null;
    if (packet[0] != ReliableFrameCodec.magic) return null;

    final flags = packet[1];
    final msgId = (packet[2] << 8) | packet[3];
    final chunkIdx = packet[4];
    final chunkTotal = packet[5];
    final expectedCrc = (packet[6] << 8) | packet[7];

    if (chunkTotal == 0 || chunkIdx >= chunkTotal) return null;

    final actualCrc = ReliableFrameCodec.crc16Ccitt(
      packet,
      ReliableFrameCodec.headerBytes,
      packet.length,
    );
    if (actualCrc != expectedCrc) return null;

    final key = '$senderKey#$msgId';
    if (_completedRecently.contains(key)) return null;

    final payloadSlice = Uint8List.sublistView(
      packet,
      ReliableFrameCodec.headerBytes,
    );
    final isGzip = (flags & 0x01) != 0;

    if (chunkTotal == 1) {
      _markCompleted(key);
      return _decodePayload(payloadSlice, isGzip);
    }

    var partial = _partials[key];
    if (partial == null || partial.totalChunks != chunkTotal) {
      partial = _PartialMessage(
        totalChunks: chunkTotal,
        gzipped: isGzip,
        createdAt: ts,
      );
      _partials[key] = partial;
    }

    if (partial.chunks[chunkIdx] == null) {
      partial.chunks[chunkIdx] = Uint8List.fromList(payloadSlice);
      partial.receivedCount++;
    }

    if (partial.receivedCount < partial.totalChunks) return null;

    _partials.remove(key);
    _markCompleted(key);

    final builder = BytesBuilder(copy: false);
    for (final c in partial.chunks) {
      if (c == null) return null;
      builder.add(c);
    }
    return _decodePayload(builder.takeBytes(), partial.gzipped);
  }

  WireMessage? _decodePayload(Uint8List bytes, bool isGzip) {
    try {
      final raw = isGzip ? gzip.decode(bytes) : bytes;
      final map = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
      return WireMessage.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  void _markCompleted(String key) {
    if (_completedRecently.add(key)) {
      _completedOrder.add(key);
      if (_completedOrder.length > _maxCompletedCache) {
        _completedRecently.remove(_completedOrder.removeAt(0));
      }
    }
  }

  void _pruneStale(DateTime now) {
    _partials.removeWhere((_, p) => now.difference(p.createdAt) > staleTimeout);
  }

  void clear() {
    _partials.clear();
    _completedRecently.clear();
    _completedOrder.clear();
  }
}
