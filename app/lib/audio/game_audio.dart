// Dual-channel copyright-free 16-bit BGM + tactile SFX manager for Splendor: Pokémon.
//
// Android Agora RTC voice safety:
// - Configures AndroidAudioFocus.none so game music/SFX NEVER steals audio focus from
//   Agora RTC voice calls or drops friends' microphones/speakers.
// - Automatically ducks BGM volume to 0.22x when a voice call (`hasMediaControls`) is active.
// - Automatically pauses BGM when the app is backgrounded via WidgetsBindingObserver.
// - Uses a silent NoopAudioBackend automatically under `flutter test` for zero platform exceptions.
import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/engine.dart';
import '../ui/animations/table_fx_events.dart';

enum BgmTrack {
  none(null),
  lobby('audio/bgm_lobby.ogg'),
  table('audio/bgm_table.ogg'),
  finalRound('audio/bgm_final_round.ogg');

  final String? assetPath;
  const BgmTrack(this.assetPath);
}

enum SfxCue {
  ballPick('audio/sfx_ball_pick.wav', 0.55),
  ballConfirm('audio/sfx_ball_confirm.wav', 0.65),
  ballDiscard('audio/sfx_ball_discard.wav', 0.60),
  buyCard('audio/sfx_buy_card.wav', 0.72),
  buySpecial('audio/sfx_buy_special.wav', 0.78),
  reserve('audio/sfx_reserve.wav', 0.65),
  evolve('audio/sfx_evolve.wav', 0.80),
  myTurn('audio/sfx_my_turn.wav', 0.55),
  finalRound('audio/sfx_final_round.wav', 0.78),
  victory('audio/sfx_victory.wav', 0.82);

  final String assetPath;
  final double defaultVolume;
  const SfxCue(this.assetPath, this.defaultVolume);
}

/// Abstract audio backend for clean test injection and headless safety.
abstract class AudioBackend {
  Future<void> configureContext();
  Future<void> playBgmLoop(String assetPath, double volume);
  Future<void> setBgmVolume(double volume);
  Future<void> pauseBgm();
  Future<void> resumeBgm();
  Future<void> stopBgm();
  Future<void> playSfx(String assetPath, double volume);
  Future<void> dispose();
}

class NoopAudioBackend implements AudioBackend {
  @override
  Future<void> configureContext() async {}
  @override
  Future<void> playBgmLoop(String assetPath, double volume) async {}
  @override
  Future<void> setBgmVolume(double volume) async {}
  @override
  Future<void> pauseBgm() async {}
  @override
  Future<void> resumeBgm() async {}
  @override
  Future<void> stopBgm() async {}
  @override
  Future<void> playSfx(String assetPath, double volume) async {}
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
  final List<AudioPlayer> _sfxPool = [];
  int _sfxCursor = 0;

  @override
  Future<void> configureContext() async {
    try {
      await AudioPlayer.global.setAudioContext(_noFocusContext);
      _bgmPlayer ??= AudioPlayer(playerId: 'spkm_bgm');
      await _bgmPlayer!.setAudioContext(_noFocusContext);
      await _bgmPlayer!.setReleaseMode(ReleaseMode.loop);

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
  Future<void> playBgmLoop(String assetPath, double volume) async {
    try {
      final p = _bgmPlayer;
      if (p == null) return;
      await p.setReleaseMode(ReleaseMode.loop);
      await p.setVolume(volume.clamp(0.0, 1.0));
      await p.play(AssetSource(assetPath));
    } catch (_) {}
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
  Future<void> playSfx(String assetPath, double volume) async {
    try {
      if (_sfxPool.isEmpty) return;
      final p = _sfxPool[_sfxCursor];
      _sfxCursor = (_sfxCursor + 1) % _sfxPool.length;
      await p.stop();
      await p.setVolume(volume.clamp(0.0, 1.0));
      await p.play(AssetSource(assetPath));
    } catch (_) {}
  }

  @override
  Future<void> dispose() async {
    try {
      await _bgmPlayer?.dispose();
      _bgmPlayer = null;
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

  static const String _kPrefBgm = 'pref_bgm_enabled';
  static const String _kPrefSfx = 'pref_sfx_enabled';

  static const double normalBgmVolume = 0.36;
  static const double voiceDuckFactor = 0.22;

  final ValueNotifier<bool> bgmEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<bool> sfxEnabled = ValueNotifier<bool>(true);

  AudioBackend _backend = NoopAudioBackend();
  bool _initialized = false;
  bool _observerAttached = false;
  bool _appBackgrounded = false;
  bool _voiceCallActive = false;
  BgmTrack _desiredTrack = BgmTrack.none;
  BgmTrack _playingTrack = BgmTrack.none;

  BgmTrack get currentTrack => _desiredTrack;
  bool get voiceCallActive => _voiceCallActive;
  double get effectiveBgmVolume =>
      _voiceCallActive ? normalBgmVolume * voiceDuckFactor : normalBgmVolume;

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
      } catch (_) {}
    }

    await _backend.configureContext();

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
    _backend = mockBackend;
    _initialized = true;
    _appBackgrounded = false;
    _voiceCallActive = false;
    _desiredTrack = BgmTrack.none;
    _playingTrack = BgmTrack.none;
    bgmEnabled.value = true;
    sfxEnabled.value = true;
    await _backend.configureContext();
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
    _desiredTrack = track;
    await _syncBgm();
  }

  Future<void> _syncBgm() async {
    if (!_initialized) return;
    if (!bgmEnabled.value || _desiredTrack == BgmTrack.none) {
      if (_playingTrack != BgmTrack.none) {
        _playingTrack = BgmTrack.none;
        await _backend.stopBgm();
      }
      return;
    }
    if (_appBackgrounded) return;
    if (_playingTrack == _desiredTrack) {
      await _backend.setBgmVolume(effectiveBgmVolume);
      return;
    }
    final path = _desiredTrack.assetPath;
    if (path != null) {
      _playingTrack = _desiredTrack;
      await _backend.playBgmLoop(path, effectiveBgmVolume);
    }
  }

  Future<void> playSfx(SfxCue cue) async {
    if (!_initialized || !sfxEnabled.value || _appBackgrounded) return;
    final vol = _voiceCallActive ? cue.defaultVolume * 0.72 : cue.defaultVolume;
    await _backend.playSfx(cue.assetPath, vol);
  }

  /// Dispatches tactile SFX and dynamic BGM shifts for strictly consecutive tabletop events.
  Future<void> playEvents(
    List<TableFxEvent> events, {
    required int? viewerIndex,
  }) async {
    for (final ev in events) {
      switch (ev) {
        case BuyCardFx():
          final isSpecial = ev.card.kind == CardKind.rare ||
              ev.card.kind == CardKind.legendary;
          await playSfx(isSpecial ? SfxCue.buySpecial : SfxCue.buyCard);
        case ReserveCardFx():
          await playSfx(SfxCue.reserve);
        case EvolveCardFx():
          await playSfx(SfxCue.evolve);
        case TakeTokensFx():
          await playSfx(SfxCue.ballConfirm);
        case DiscardTokensFx():
          await playSfx(SfxCue.ballDiscard);
        case TurnSwitchFx():
          if (viewerIndex != null && ev.nextPlayerIndex == viewerIndex) {
            await playSfx(SfxCue.myTurn);
          }
        case FinalRoundFx():
          await playSfx(SfxCue.finalRound);
          await setBgmTrack(BgmTrack.finalRound);
        case VictoryFx():
          await playSfx(SfxCue.victory);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _appBackgrounded = true;
      if (_playingTrack != BgmTrack.none) {
        unawaited(_backend.pauseBgm());
      }
    } else if (state == AppLifecycleState.resumed) {
      _appBackgrounded = false;
      if (bgmEnabled.value && _desiredTrack != BgmTrack.none) {
        if (_playingTrack == _desiredTrack) {
          unawaited(_backend.resumeBgm());
        } else {
          unawaited(_syncBgm());
        }
      }
    }
  }
}
