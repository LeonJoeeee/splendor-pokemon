// Dual-channel 8-bit chiptune BGM + classic handheld SFX manager for Splendor: Pokémon.
//
// Android Agora RTC voice safety:
// - Configures AndroidAudioFocus.none so game music/SFX NEVER steals audio focus from
//   Agora RTC voice calls or drops friends' microphones/speakers.
// - Automatically ducks BGM volume to 0.22x when a voice call (`hasMediaControls`) is active.
// - Briefly ducks BGM during Catch / Evolution / Victory fanfares so celebratory cues shine.
// - Automatically pauses BGM when the app is backgrounded via WidgetsBindingObserver.
// - Uses a silent NoopAudioBackend automatically under `flutter test` for zero platform exceptions.
import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/engine.dart';
import '../ui/animations/table_fx_events.dart';

enum BgmTrack {
  none(null, ''),
  lobby('audio/bgm_lobby.ogg', '大厅音乐'),
  tableEarly('audio/bgm_table.ogg', '对局前期 (0–6分)'),
  tableMid('audio/bgm_table_mid.ogg', '对局中盘 (7–11分)'),
  finalRound('audio/bgm_final_round.ogg', '决胜冲刺 (12+分)');

  /// Backward-compatible alias for the opening battle track.
  static const BgmTrack table = tableEarly;

  final String? assetPath;
  final String labelZh;
  const BgmTrack(this.assetPath, this.labelZh);
}

enum SfxCue {
  ballPick('audio/sfx_ball_pick.wav', 0.55),
  ballConfirm('audio/sfx_ball_confirm.wav', 0.65),
  ballDiscard('audio/sfx_ball_discard.wav', 0.60),
  buyCard(
    'audio/sfx_buy_card.wav',
    0.78,
    isFanfare: true,
    fanfareDuckMs: 1100,
    customSlotKey: 'sfx_buyCard',
    customLabelZh: '收服 / 购卡成功音效',
  ),
  buySpecial(
    'audio/sfx_buy_special.wav',
    0.82,
    isFanfare: true,
    fanfareDuckMs: 1450,
  ),
  reserve('audio/sfx_reserve.wav', 0.65),
  evolve(
    'audio/sfx_evolve.wav',
    0.86,
    isFanfare: true,
    fanfareDuckMs: 2050,
    customSlotKey: 'sfx_evolve',
    customLabelZh: '进化音乐 / 音效',
  ),
  myTurn('audio/sfx_my_turn.wav', 0.55),
  finalRound('audio/sfx_final_round.wav', 0.78),
  victory(
    'audio/sfx_victory.wav',
    0.85,
    isFanfare: true,
    fanfareDuckMs: 1650,
  );

  final String assetPath;
  final double defaultVolume;
  final bool isFanfare;
  final int fanfareDuckMs;
  final String? customSlotKey;
  final String? customLabelZh;

  const SfxCue(
    this.assetPath,
    this.defaultVolume, {
    this.isFanfare = false,
    this.fanfareDuckMs = 0,
    this.customSlotKey,
    this.customLabelZh,
  });
}

/// Abstract audio backend for clean test injection and headless safety.
abstract class AudioBackend {
  Future<void> configureContext();
  void setOnFanfareComplete(VoidCallback? callback);
  Future<bool> playBgmLoop(
    String path,
    double volume, {
    bool isDeviceFile = false,
  });
  Future<void> setBgmVolume(double volume);
  Future<void> pauseBgm();
  Future<void> resumeBgm();
  Future<void> stopBgm();
  Future<bool> playSfx(
    String path,
    double volume, {
    bool isDeviceFile = false,
    bool isFanfare = false,
  });
  Future<void> stopFanfare();
  Future<void> dispose();
}

class NoopAudioBackend implements AudioBackend {
  @override
  Future<void> configureContext() async {}
  @override
  void setOnFanfareComplete(VoidCallback? callback) {}
  @override
  Future<bool> playBgmLoop(
    String path,
    double volume, {
    bool isDeviceFile = false,
  }) async =>
      true;
  @override
  Future<void> setBgmVolume(double volume) async {}
  @override
  Future<void> pauseBgm() async {}
  @override
  Future<void> resumeBgm() async {}
  @override
  Future<void> stopBgm() async {}
  @override
  Future<bool> playSfx(
    String path,
    double volume, {
    bool isDeviceFile = false,
    bool isFanfare = false,
  }) async =>
      true;
  @override
  Future<void> stopFanfare() async {}
  @override
  Future<void> dispose() async {}
}

class _AudioplayersBackend implements AudioBackend {
  static const int _sfxPoolSize = 3;

  static final AudioContext _noFocusContext = AudioContext(
    android: const AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: false,
      contentType: AndroidContentType.sonification,
      usageType: AndroidUsageType.game,
      audioFocus: AndroidAudioFocus.none,
    ),
  );

  // Lazily created AFTER global AudioContext (AUDIOFOCUS_NONE) is configured so
  // no Android MediaPlayer/SoundPool instance ever inherits AUDIOFOCUS_GAIN!
  AudioPlayer? _bgmPlayer;
  // Dedicated MediaPlayer channel for fanfares & user-imported custom SFX so
  // longer Evolution BGM / Catch jingle MP3s never hit Android SoundPool's 1MB cap.
  AudioPlayer? _fanfarePlayer;
  StreamSubscription<void>? _fanfareCompleteSub;
  VoidCallback? _onFanfareComplete;
  bool _fanfareActive = false;
  final List<AudioPlayer> _sfxPool = [];
  int _sfxCursor = 0;

  @override
  void setOnFanfareComplete(VoidCallback? callback) {
    _onFanfareComplete = callback;
  }

  @override
  Future<void> configureContext() async {
    try {
      await AudioPlayer.global.setAudioContext(_noFocusContext);
      _bgmPlayer ??= AudioPlayer(playerId: 'spkm_bgm');
      await _bgmPlayer!.setAudioContext(_noFocusContext);
      await _bgmPlayer!.setReleaseMode(ReleaseMode.loop);

      if (_fanfarePlayer == null) {
        _fanfarePlayer = AudioPlayer(playerId: 'spkm_fanfare');
        await _fanfarePlayer!.setAudioContext(_noFocusContext);
        await _fanfarePlayer!.setPlayerMode(PlayerMode.mediaPlayer);
        await _fanfarePlayer!.setReleaseMode(ReleaseMode.stop);
        _fanfareCompleteSub = _fanfarePlayer!.onPlayerComplete.listen((_) {
          if (!_fanfareActive) return;
          _fanfareActive = false;
          _onFanfareComplete?.call();
        });
      }

      if (_sfxPool.isEmpty) {
        for (var i = 0; i < _sfxPoolSize; i++) {
          final p = AudioPlayer(playerId: 'spkm_sfx_$i');
          await p.setAudioContext(_noFocusContext);
          await p.setPlayerMode(PlayerMode.lowLatency);
          await p.setReleaseMode(ReleaseMode.stop);
          _sfxPool.add(p);
        }
      }
    } catch (_) {}
  }

  @override
  Future<bool> playBgmLoop(
    String path,
    double volume, {
    bool isDeviceFile = false,
  }) async {
    try {
      final p = _bgmPlayer;
      if (p == null) return false;
      await p.stop();
      await p.setReleaseMode(ReleaseMode.loop);
      await p.setVolume(volume.clamp(0.0, 1.0));
      await p.play(isDeviceFile ? DeviceFileSource(path) : AssetSource(path));
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setBgmVolume(double volume) async {
    try {
      await _bgmPlayer?.setVolume(volume.clamp(0.0, 1.0));
    } catch (_) {}
  }

  @override
  Future<void> pauseBgm() async {
    try {
      await _bgmPlayer?.pause();
    } catch (_) {}
  }

  @override
  Future<void> resumeBgm() async {
    try {
      await _bgmPlayer?.resume();
    } catch (_) {}
  }

  @override
  Future<void> stopBgm() async {
    try {
      await _bgmPlayer?.stop();
    } catch (_) {}
  }

  @override
  Future<bool> playSfx(
    String path,
    double volume, {
    bool isDeviceFile = false,
    bool isFanfare = false,
  }) async {
    try {
      if (isDeviceFile || isFanfare) {
        final fp = _fanfarePlayer;
        if (fp == null) return false;
        _fanfareActive = false;
        await fp.stop();
        await fp.setVolume(volume.clamp(0.0, 1.0));
        _fanfareActive = true;
        await fp.play(
          isDeviceFile ? DeviceFileSource(path) : AssetSource(path),
        );
        return true;
      }
      if (_sfxPool.isEmpty) return false;
      final p = _sfxPool[_sfxCursor];
      _sfxCursor = (_sfxCursor + 1) % _sfxPool.length;
      await p.stop();
      await p.setVolume(volume.clamp(0.0, 1.0));
      await p.play(AssetSource(path));
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> stopFanfare() async {
    try {
      _fanfareActive = false;
      await _fanfarePlayer?.stop();
    } catch (_) {}
  }

  @override
  Future<void> dispose() async {
    try {
      await _fanfareCompleteSub?.cancel();
      _fanfareCompleteSub = null;
      await _bgmPlayer?.dispose();
      _bgmPlayer = null;
      await _fanfarePlayer?.dispose();
      _fanfarePlayer = null;
      for (final p in _sfxPool) {
        await p.dispose();
      }
      _sfxPool.clear();
    } catch (_) {}
  }
}

class GameAudioManager with WidgetsBindingObserver {
  GameAudioManager._();
  static final GameAudioManager instance = GameAudioManager._();

  /// Score cutoffs for the 3-stage dynamic battle soundtrack:
  ///   - Stage 1 (0–6 VP):  [BgmTrack.tableEarly]
  ///   - Stage 2 (7–11 VP): [BgmTrack.tableMid]
  ///   - Stage 3 (12+ VP or final round triggered): [BgmTrack.finalRound]
  static const int midBattleScoreThreshold = 6;
  static const int climaxScoreThreshold = 11;

  /// Single source of truth mapping live table state to the active battle BGM track.
  static BgmTrack battleTrackForState(GameState game) {
    if (game.endTriggeredByPlayerIndex != null) return BgmTrack.finalRound;
    var maxScore = 0;
    for (final p in game.players) {
      if (p.points > maxScore) maxScore = p.points;
    }
    if (maxScore > climaxScoreThreshold) return BgmTrack.finalRound;
    if (maxScore > midBattleScoreThreshold) return BgmTrack.tableMid;
    return BgmTrack.tableEarly;
  }

  static bool isClimaxPhase(GameState game) =>
      battleTrackForState(game) == BgmTrack.finalRound;

  static const List<SfxCue> customizableSfxCues = [
    SfxCue.buyCard,
    SfxCue.evolve,
  ];

  static const String _kPrefBgm = 'pref_bgm_enabled';
  static const String _kPrefSfx = 'pref_sfx_enabled';
  static const String _kPrefCustomBgmPrefix = 'pref_custom_bgm_path_';
  static const String _kPrefCustomBgmNamePrefix = 'pref_custom_bgm_name_';
  static const String _kPrefCustomSfxPrefix = 'pref_custom_sfx_path_';
  static const String _kPrefCustomSfxNamePrefix = 'pref_custom_sfx_name_';
  static const MethodChannel _customBgmChannel =
      MethodChannel('com.leonjoe.splendor_pokemon/custom_bgm');

  static const double normalBgmVolume = 0.36;
  static const double voiceDuckFactor = 0.22;
  static const double fanfareDuckFactor = 0.14;

  final ValueNotifier<bool> bgmEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<bool> sfxEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<Map<BgmTrack, String>> customBgmNames =
      ValueNotifier<Map<BgmTrack, String>>(const {});
  final ValueNotifier<Map<SfxCue, String>> customSfxNames =
      ValueNotifier<Map<SfxCue, String>>(const {});

  final Map<BgmTrack, String> _customBgmPaths = {};
  final Map<SfxCue, String> _customSfxPaths = {};

  AudioBackend _backend = NoopAudioBackend();
  bool _initialized = false;
  bool _observerAttached = false;
  bool _appBackgrounded = false;
  bool _voiceCallActive = false;
  bool _fanfareDuckActive = false;
  Timer? _fanfareDuckTimer;
  int _fanfareDuckGen = 0;
  int _activeFanfareGen = 0;
  int _fanfareStartGen = 0;
  int _bgmEventSeq = 0;

  BgmTrack _desiredTrack = BgmTrack.none;
  BgmTrack _playingTrack = BgmTrack.none;
  String? _playingSourceKey;

  BgmTrack get currentTrack => _desiredTrack;
  bool get voiceCallActive => _voiceCallActive;
  bool get fanfareDuckActive => _fanfareDuckActive;

  double get effectiveBgmVolume {
    var v = _voiceCallActive
        ? normalBgmVolume * voiceDuckFactor
        : normalBgmVolume;
    if (_fanfareDuckActive) {
      v *= fanfareDuckFactor;
    }
    return v;
  }

  static bool _isRunningInTest() =>
      Platform.environment.containsKey('FLUTTER_TEST');

  Future<void> init({AudioBackend? overrideBackend}) async {
    if (_initialized && overrideBackend == null) return;
    _initialized = true;

    if (overrideBackend != null) {
      _backend = overrideBackend;
    } else if (_isRunningInTest()) {
      _backend = NoopAudioBackend();
    } else {
      _backend = _AudioplayersBackend();
    }

    if (overrideBackend == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        bgmEnabled.value = prefs.getBool(_kPrefBgm) ?? true;
        sfxEnabled.value = prefs.getBool(_kPrefSfx) ?? true;

        final loadedBgmNames = <BgmTrack, String>{};
        for (final t in BgmTrack.values) {
          if (t == BgmTrack.none) continue;
          var p = prefs.getString('$_kPrefCustomBgmPrefix${t.name}');
          var n = prefs.getString('$_kPrefCustomBgmNamePrefix${t.name}');
          // Migrate legacy 'table' preference key smoothly into 'tableEarly'.
          if (t == BgmTrack.tableEarly && (p == null || p.isEmpty)) {
            p = prefs.getString('${_kPrefCustomBgmPrefix}table');
            n = prefs.getString('${_kPrefCustomBgmNamePrefix}table');
          }
          if (p != null && p.isNotEmpty && File(p).existsSync()) {
            _customBgmPaths[t] = p;
            loadedBgmNames[t] = (n != null && n.isNotEmpty) ? n : '自定义音轨';
          }
        }
        customBgmNames.value = Map.unmodifiable(loadedBgmNames);

        final loadedSfxNames = <SfxCue, String>{};
        for (final c in customizableSfxCues) {
          final p = prefs.getString('$_kPrefCustomSfxPrefix${c.name}');
          final n = prefs.getString('$_kPrefCustomSfxNamePrefix${c.name}');
          if (p != null && p.isNotEmpty && File(p).existsSync()) {
            _customSfxPaths[c] = p;
            loadedSfxNames[c] = (n != null && n.isNotEmpty) ? n : '自定义音效';
          }
        }
        customSfxNames.value = Map.unmodifiable(loadedSfxNames);
      } catch (_) {}
    }

    await _backend.configureContext();
    _backend.setOnFanfareComplete(_onBackendFanfareComplete);

    if (!_observerAttached) {
      try {
        WidgetsBinding.instance.addObserver(this);
        _observerAttached = true;
      } catch (_) {}
    }

    if (_desiredTrack != BgmTrack.none) {
      await _syncBgm();
    }
  }

  /// Resets internal state for isolated unit tests.
  @visibleForTesting
  Future<void> resetForTest(AudioBackend mockBackend) async {
    _fanfareDuckTimer?.cancel();
    _fanfareDuckTimer = null;
    _fanfareDuckGen++;
    _activeFanfareGen = 0;
    _fanfareStartGen = 0;
    _bgmEventSeq = 0;
    _fanfareDuckActive = false;
    _backend = mockBackend;
    _initialized = true;
    _appBackgrounded = false;
    _voiceCallActive = false;
    _desiredTrack = BgmTrack.none;
    _playingTrack = BgmTrack.none;
    _playingSourceKey = null;
    _customBgmPaths.clear();
    _customSfxPaths.clear();
    customBgmNames.value = const {};
    customSfxNames.value = const {};
    bgmEnabled.value = true;
    sfxEnabled.value = true;
    await _backend.configureContext();
    _backend.setOnFanfareComplete(_onBackendFanfareComplete);
  }

  /// Opens the native Android SAF audio picker to import a local MP3/OGG/WAV
  /// for [track] (e.g., classic Pokémon themes stored on the user's device).
  /// Returns the imported file name, or null if cancelled.
  Future<String?> pickCustomBgm(BgmTrack track) async {
    if (track == BgmTrack.none) return null;
    final raw = await _customBgmChannel.invokeMapMethod<String, dynamic>(
      'pickAudio',
      {'trackKey': track.name},
    );
    if (raw == null) return null;
    final path = raw['path'] as String?;
    final name = raw['name'] as String?;
    if (path == null || path.isEmpty) return null;
    await setCustomBgmFile(
      track,
      path: path,
      displayName: (name != null && name.isNotEmpty) ? name : '自定义音轨',
    );
    return customBgmNames.value[track];
  }

  void _pruneReplacedCustomFile(String? prevPath, String newPath) {
    if (prevPath == null || prevPath.isEmpty || prevPath == newPath) return;
    if (!prevPath.contains('custom_bgm')) return;
    try {
      final f = File(prevPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  Future<void> setCustomBgmFile(
    BgmTrack track, {
    required String path,
    required String displayName,
  }) async {
    if (track == BgmTrack.none) return;
    final prevPath = _customBgmPaths[track];
    _customBgmPaths[track] = path;
    final nextNames = Map<BgmTrack, String>.from(customBgmNames.value)
      ..[track] = displayName;
    customBgmNames.value = Map.unmodifiable(nextNames);
    var persisted = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final okPath =
          await prefs.setString('$_kPrefCustomBgmPrefix${track.name}', path);
      final okName = await prefs.setString(
          '$_kPrefCustomBgmNamePrefix${track.name}', displayName);
      persisted = okPath && okName;
    } catch (_) {}
    if (persisted) {
      _pruneReplacedCustomFile(prevPath, path);
    }
    if (_desiredTrack == track) {
      _playingSourceKey = null;
      await _syncBgm();
    }
  }

  Future<void> clearCustomBgm(BgmTrack track) async {
    if (track == BgmTrack.none) return;
    _customBgmPaths.remove(track);
    final nextNames = Map<BgmTrack, String>.from(customBgmNames.value)
      ..remove(track);
    customBgmNames.value = Map.unmodifiable(nextNames);
    try {
      await _customBgmChannel
          .invokeMethod<void>('clearAudio', {'trackKey': track.name});
      if (track == BgmTrack.tableEarly) {
        await _customBgmChannel
            .invokeMethod<void>('clearAudio', {'trackKey': 'table'});
      }
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_kPrefCustomBgmPrefix${track.name}');
      await prefs.remove('$_kPrefCustomBgmNamePrefix${track.name}');
      if (track == BgmTrack.tableEarly) {
        await prefs.remove('${_kPrefCustomBgmPrefix}table');
        await prefs.remove('${_kPrefCustomBgmNamePrefix}table');
      }
    } catch (_) {}
    if (_desiredTrack == track) {
      _playingSourceKey = null;
      await _syncBgm();
    }
  }

  /// Opens the native Android SAF audio picker to import a local MP3/OGG/WAV
  /// for customizable SFX ([SfxCue.buyCard] or [SfxCue.evolve]).
  Future<String?> pickCustomSfx(SfxCue cue) async {
    final slotKey = cue.customSlotKey;
    if (slotKey == null) return null;
    final raw = await _customBgmChannel.invokeMapMethod<String, dynamic>(
      'pickAudio',
      {'trackKey': slotKey},
    );
    if (raw == null) return null;
    final path = raw['path'] as String?;
    final name = raw['name'] as String?;
    if (path == null || path.isEmpty) return null;
    await setCustomSfxFile(
      cue,
      path: path,
      displayName: (name != null && name.isNotEmpty) ? name : '自定义音效',
    );
    return customSfxNames.value[cue];
  }

  Future<void> setCustomSfxFile(
    SfxCue cue, {
    required String path,
    required String displayName,
  }) async {
    if (cue.customSlotKey == null) return;
    final prevPath = _customSfxPaths[cue];
    _customSfxPaths[cue] = path;
    final nextNames = Map<SfxCue, String>.from(customSfxNames.value)
      ..[cue] = displayName;
    customSfxNames.value = Map.unmodifiable(nextNames);
    var persisted = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final okPath =
          await prefs.setString('$_kPrefCustomSfxPrefix${cue.name}', path);
      final okName = await prefs.setString(
          '$_kPrefCustomSfxNamePrefix${cue.name}', displayName);
      persisted = okPath && okName;
    } catch (_) {}
    if (persisted) {
      _pruneReplacedCustomFile(prevPath, path);
    }
  }

  Future<void> clearCustomSfx(SfxCue cue) async {
    final slotKey = cue.customSlotKey;
    if (slotKey == null) return;
    _customSfxPaths.remove(cue);
    final nextNames = Map<SfxCue, String>.from(customSfxNames.value)
      ..remove(cue);
    customSfxNames.value = Map.unmodifiable(nextNames);
    try {
      await _customBgmChannel
          .invokeMethod<void>('clearAudio', {'trackKey': slotKey});
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_kPrefCustomSfxPrefix${cue.name}');
      await prefs.remove('$_kPrefCustomSfxNamePrefix${cue.name}');
    } catch (_) {}
  }

  Future<void> setBgmEnabled(bool enabled) async {
    bgmEnabled.value = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPrefBgm, enabled);
    } catch (_) {}
    await _syncBgm();
  }

  Future<void> setSfxEnabled(bool enabled) async {
    sfxEnabled.value = enabled;
    if (!enabled) {
      await _backend.stopFanfare();
      _restoreFromFanfareDuck();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPrefSfx, enabled);
    } catch (_) {}
  }

  Future<void> setVoiceCallActive(bool active) async {
    if (_voiceCallActive == active) return;
    _voiceCallActive = active;
    if (_playingTrack != BgmTrack.none && bgmEnabled.value && !_appBackgrounded) {
      await _backend.setBgmVolume(effectiveBgmVolume);
    }
  }

  Future<void> setBgmTrack(BgmTrack track) async {
    _bgmEventSeq++;
    await _setBgmTrackInternal(track);
  }

  Future<void> _setBgmTrackInternal(BgmTrack track) async {
    _desiredTrack = track;
    await _syncBgm();
  }

  void _onBackendFanfareComplete() {
    // Ignore stale onPlayerComplete events belonging to a fanfare that was
    // already replaced by a newer playSfx(fanfare) call.
    if (_activeFanfareGen == 0 || _activeFanfareGen != _fanfareStartGen) {
      return;
    }
    _activeFanfareGen = 0;
    _restoreFromFanfareDuck();
  }

  void _restoreFromFanfareDuck() {
    _fanfareDuckTimer?.cancel();
    _fanfareDuckTimer = null;
    _fanfareDuckGen++;
    _activeFanfareGen = 0;
    if (!_fanfareDuckActive) return;
    _fanfareDuckActive = false;
    if (_playingTrack != BgmTrack.none &&
        bgmEnabled.value &&
        !_appBackgrounded) {
      unawaited(_backend.setBgmVolume(effectiveBgmVolume));
    }
  }

  Future<void> _duckBgmForFanfare(int maxDurationMs) async {
    if (maxDurationMs <= 0 ||
        _playingTrack == BgmTrack.none ||
        !bgmEnabled.value ||
        _appBackgrounded) {
      return;
    }
    _fanfareDuckGen++;
    final gen = _fanfareDuckGen;
    _fanfareDuckTimer?.cancel();
    _fanfareDuckActive = true;
    await _backend.setBgmVolume(effectiveBgmVolume);
    // Safety cap timer in case a backend never fires onPlayerComplete; normally
    // _restoreFromFanfareDuck runs immediately when the fanfare clip completes.
    _fanfareDuckTimer = Timer(Duration(milliseconds: maxDurationMs), () {
      if (gen != _fanfareDuckGen) return;
      _restoreFromFanfareDuck();
    });
  }

  Future<void> _syncBgm() async {
    if (!_initialized) return;
    if (!bgmEnabled.value || _desiredTrack == BgmTrack.none) {
      if (_playingTrack != BgmTrack.none) {
        _playingTrack = BgmTrack.none;
        _playingSourceKey = null;
        await _backend.stopBgm();
      }
      return;
    }
    if (_appBackgrounded) return;
    final customPath = _customBgmPaths[_desiredTrack];
    final useDeviceFile =
        customPath != null && customPath.isNotEmpty && File(customPath).existsSync();
    final resolvedPath = useDeviceFile ? customPath : _desiredTrack.assetPath;
    if (resolvedPath == null) return;
    final sourceKey = '${useDeviceFile ? "file" : "asset"}:$resolvedPath';
    if (_playingTrack == _desiredTrack && _playingSourceKey == sourceKey) {
      await _backend.setBgmVolume(effectiveBgmVolume);
      return;
    }
    final ok = await _backend.playBgmLoop(
      resolvedPath,
      effectiveBgmVolume,
      isDeviceFile: useDeviceFile,
    );
    if (ok) {
      _playingTrack = _desiredTrack;
      _playingSourceKey = sourceKey;
      return;
    }
    // If a corrupt/unreadable custom device file fails playback, fall back safely
    // to the built-in 8-bit asset so the slot never goes silent.
    if (useDeviceFile && _desiredTrack.assetPath != null) {
      final fallbackPath = _desiredTrack.assetPath!;
      final fbOk = await _backend.playBgmLoop(
        fallbackPath,
        effectiveBgmVolume,
        isDeviceFile: false,
      );
      if (fbOk) {
        _playingTrack = _desiredTrack;
        _playingSourceKey = 'asset:$fallbackPath';
      }
    }
  }

  Future<void> playSfx(SfxCue cue) async {
    if (!_initialized || !sfxEnabled.value || _appBackgrounded) return;
    final vol = _voiceCallActive ? cue.defaultVolume * 0.72 : cue.defaultVolume;
    // Allow a user-imported Catch SFX (`buyCard`) to also cover Rare/Legendary captures (`buySpecial`).
    final customPath = _customSfxPaths[cue] ??
        (cue == SfxCue.buySpecial ? _customSfxPaths[SfxCue.buyCard] : null);
    final useDeviceFile = customPath != null &&
        customPath.isNotEmpty &&
        File(customPath).existsSync();

    if (cue.fanfareDuckMs > 0) {
      // Mark the incoming fanfare generation BEFORE awaiting stop/play so any
      // stale onPlayerComplete emitted for an interrupted fanfare is ignored.
      _fanfareStartGen++;
      final myFanfareGen = _fanfareStartGen;
      _activeFanfareGen = 0;
      final maxDuckMs = useDeviceFile ? 15000 : cue.fanfareDuckMs + 400;
      await _duckBgmForFanfare(maxDuckMs);

      var ok = false;
      if (useDeviceFile) {
        ok = await _backend.playSfx(
          customPath,
          vol,
          isDeviceFile: true,
          isFanfare: true,
        );
      }
      if (!ok) {
        ok = await _backend.playSfx(
          cue.assetPath,
          vol,
          isDeviceFile: false,
          isFanfare: cue.isFanfare,
        );
      }
      if (ok && myFanfareGen == _fanfareStartGen) {
        _activeFanfareGen = myFanfareGen;
      } else if (!ok && myFanfareGen == _fanfareStartGen) {
        _restoreFromFanfareDuck();
      }
      return;
    }

    if (useDeviceFile) {
      final ok = await _backend.playSfx(
        customPath,
        vol,
        isDeviceFile: true,
        isFanfare: true,
      );
      if (ok) return;
    }
    await _backend.playSfx(
      cue.assetPath,
      vol,
      isDeviceFile: false,
      isFanfare: cue.isFanfare,
    );
  }

  /// Dispatches tactile SFX and dynamic 3-stage battle BGM shifts for strictly
  /// consecutive tabletop events (0–6 VP -> 7–11 VP -> 12+ VP / final round).
  Future<void> playEvents(
    List<TableFxEvent> events, {
    required int? viewerIndex,
    GameState? nextGame,
  }) async {
    final eventSeq = ++_bgmEventSeq;
    var triggeredFinalCue = false;
    final hasVictory = events.any((e) => e is VictoryFx);
    for (final ev in events) {
      switch (ev) {
        case BuyCardFx():
          if (!hasVictory) {
            final isSpecial = ev.card.kind == CardKind.rare ||
                ev.card.kind == CardKind.legendary;
            await playSfx(isSpecial ? SfxCue.buySpecial : SfxCue.buyCard);
          }
        case ReserveCardFx():
          await playSfx(SfxCue.reserve);
        case EvolveCardFx():
          if (!hasVictory) {
            await playSfx(SfxCue.evolve);
          }
        case TakeTokensFx():
          await playSfx(SfxCue.ballConfirm);
        case DiscardTokensFx():
          await playSfx(SfxCue.ballDiscard);
        case TurnSwitchFx():
          if (viewerIndex != null && ev.nextPlayerIndex == viewerIndex) {
            await playSfx(SfxCue.myTurn);
          }
        case FinalRoundFx():
          triggeredFinalCue = true;
          await playSfx(SfxCue.finalRound);
          if (eventSeq == _bgmEventSeq) {
            await _setBgmTrackInternal(BgmTrack.finalRound);
          }
        case VictoryFx():
          await playSfx(SfxCue.victory);
      }
    }

    // Dynamic 3-stage battle soundtrack progression across 0–6 / 7–11 / 12+ VP.
    // Ignore stale async playEvents completions so an older snapshot never rolls BGM back.
    if (eventSeq == _bgmEventSeq &&
        nextGame != null &&
        !nextGame.isGameOver &&
        _desiredTrack != BgmTrack.none &&
        _desiredTrack != BgmTrack.lobby) {
      final desired = battleTrackForState(nextGame);
      if (desired != _desiredTrack) {
        if (desired == BgmTrack.finalRound && !triggeredFinalCue) {
          await playSfx(SfxCue.finalRound);
        }
        if (eventSeq == _bgmEventSeq) {
          await _setBgmTrackInternal(desired);
        }
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _appBackgrounded = true;
      _fanfareDuckTimer?.cancel();
      _fanfareDuckTimer = null;
      _fanfareDuckGen++;
      _fanfareDuckActive = false;
      unawaited(_backend.stopFanfare());
      if (_playingTrack != BgmTrack.none) {
        unawaited(_backend.pauseBgm());
      }
    } else if (state == AppLifecycleState.resumed) {
      _appBackgrounded = false;
      if (bgmEnabled.value && _desiredTrack != BgmTrack.none) {
        if (_playingTrack == _desiredTrack) {
          unawaited(_backend.setBgmVolume(effectiveBgmVolume));
          unawaited(_backend.resumeBgm());
        } else {
          unawaited(_syncBgm());
        }
      }
    }
  }
}
