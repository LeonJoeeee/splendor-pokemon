// Flutter-side startup loader & UI ValueNotifier adapter for PokeZeroEngine.
// Keeps `lib/ai/pokezero_ffi.dart` 100% pure Dart for CLI tools & Arena benchmarks.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ai/pokezero_ffi.dart';

class PokeZeroFlutterLoader {
  PokeZeroFlutterLoader._();

  static final ValueNotifier<bool> readyNotifier =
      ValueNotifier<bool>(PokeZeroEngine.instance.isReady);

  static bool _listening = false;
  static Future<bool>? _bootFuture;

  static void _ensureListening() {
    if (_listening) return;
    _listening = true;
    PokeZeroEngine.instance.readyStream.listen((v) {
      readyNotifier.value = v;
    });
  }

  /// Non-blocking startup load from Flutter asset bundle (`assets/models/pokezero_uni_v1.fp16.bin`).
  static Future<bool> initFromBundle() {
    _ensureListening();
    if (PokeZeroEngine.instance.isReady) return Future.value(true);
    return _bootFuture ??= _load();
  }

  static Future<bool> _load() async {
    try {
      final bd = await rootBundle.load(kDefaultPokeZeroAsset);
      final bytes = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      final ok = await PokeZeroEngine.instance.initWithBytes(bytes);
      readyNotifier.value = ok;
      return ok;
    } catch (_) {
      readyNotifier.value = false;
      return false;
    }
  }
}
