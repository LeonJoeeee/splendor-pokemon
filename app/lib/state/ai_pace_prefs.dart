// Persisted user preference for computer-opponent turn pacing (live-updatable mid-game).
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AiPaceSpeed {
  slow('舒缓', Duration(milliseconds: 2050), Duration(milliseconds: 1350)),
  normal('标准', Duration(milliseconds: 1450), Duration(milliseconds: 1000)),
  fast('快速', Duration(milliseconds: 700), Duration(milliseconds: 480));

  final String labelZh;

  /// Pause before an AI takes a normal turn (gives the player comfortable time
  /// to watch the previous flight animation and read the opponent callout).
  final Duration turnDelay;

  /// Slightly shorter beat before a same-turn follow-up sub-step (discard / evolve).
  final Duration subStepDelay;

  const AiPaceSpeed(this.labelZh, this.turnDelay, this.subStepDelay);

  static AiPaceSpeed fromName(String? raw) {
    for (final s in values) {
      if (s.name == raw) return s;
    }
    return AiPaceSpeed.normal;
  }
}

class AiPacePrefs {
  AiPacePrefs._();

  static const String _kPrefAiPace = 'pref_ai_pace_speed';
  static final ValueNotifier<AiPaceSpeed> speed =
      ValueNotifier<AiPaceSpeed>(AiPaceSpeed.normal);
  static bool _loaded = false;

  static Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      speed.value = AiPaceSpeed.fromName(prefs.getString(_kPrefAiPace));
    } catch (_) {
      speed.value = AiPaceSpeed.normal;
    }
  }

  static Future<void> setSpeed(AiPaceSpeed next) async {
    speed.value = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPrefAiPace, next.name);
    } catch (_) {}
  }
}
