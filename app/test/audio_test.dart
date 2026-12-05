import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splendor_pokemon/audio/game_audio.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_events.dart';

class _RecordingAudioBackend implements AudioBackend {
  bool contextConfigured = false;
  String? activeBgmPath;
  bool activeBgmIsFile = false;
  double bgmVolume = 0.0;
  bool bgmPaused = false;
  int stopCount = 0;
  final List<(String, double)> playedSfx = [];

  @override
  Future<void> configureContext() async {
    contextConfigured = true;
  }

  @override
  void setOnFanfareComplete(VoidCallback? callback) {}

  @override
  Future<bool> playBgmLoop(
    String path,
    double volume, {
    bool isDeviceFile = false,
  }) async {
    activeBgmPath = path;
    activeBgmIsFile = isDeviceFile;
    bgmVolume = volume;
    bgmPaused = false;
    return true;
  }

  @override
  Future<void> setBgmVolume(double volume) async {
    bgmVolume = volume;
  }

  @override
  Future<void> pauseBgm() async {
    bgmPaused = true;
  }

  @override
  Future<void> resumeBgm() async {
    bgmPaused = false;
  }

  @override
  Future<void> stopBgm() async {
    activeBgmPath = null;
    bgmPaused = false;
    stopCount++;
  }

  @override
  Future<bool> playSfx(
    String path,
    double volume, {
    bool isDeviceFile = false,
    bool isFanfare = false,
  }) async {
    playedSfx.add((path, volume));
    return true;
  }

  @override
  Future<void> stopFanfare() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  group('GameAudioManager BGM, SFX, Agora ducking & asset integrity', () {
    test('all 13 synthesized audio assets exist on disk and are non-empty', () {
      for (final track in BgmTrack.values) {
        if (track.assetPath == null) continue;
        final f = File('assets/${track.assetPath}');
        expect(f.existsSync(), isTrue, reason: 'Missing BGM asset: ${f.path}');
        expect(f.lengthSync(), greaterThan(1024));
      }
      for (final cue in SfxCue.values) {
        final f = File('assets/${cue.assetPath}');
        expect(f.existsSync(), isTrue, reason: 'Missing SFX asset: ${f.path}');
        expect(f.lengthSync(), greaterThan(512));
      }
    });

    test('independent BGM/SFX toggles and Agora voice 0.22x ducking work cleanly', () async {
      final mock = _RecordingAudioBackend();
      final audio = GameAudioManager.instance;
      await audio.resetForTest(mock);

      expect(mock.contextConfigured, isTrue);

      await audio.setBgmTrack(BgmTrack.table);
      expect(mock.activeBgmPath, equals(BgmTrack.table.assetPath));
      expect(mock.bgmVolume, closeTo(GameAudioManager.normalBgmVolume, 1e-6));

      // Voice call active -> ducks BGM to 0.22x cleanly without stopping track!
      await audio.setVoiceCallActive(true);
      expect(mock.activeBgmPath, equals(BgmTrack.table.assetPath));
      expect(
        mock.bgmVolume,
        closeTo(
          GameAudioManager.normalBgmVolume * GameAudioManager.voiceDuckFactor,
          1e-6,
        ),
      );

      // Voice call ends -> restores normal volume!
      await audio.setVoiceCallActive(false);
      expect(mock.bgmVolume, closeTo(GameAudioManager.normalBgmVolume, 1e-6));

      // Disable BGM independently -> stops BGM while SFX still plays!
      await audio.setBgmEnabled(false);
      expect(mock.activeBgmPath, isNull);
      await audio.playSfx(SfxCue.buyCard);
      expect(mock.playedSfx.length, equals(1));
      expect(mock.playedSfx.last.$1, equals(SfxCue.buyCard.assetPath));

      // Re-enable BGM, disable SFX -> BGM resumes while SFX is silenced!
      await audio.setBgmEnabled(true);
      await audio.setSfxEnabled(false);
      expect(mock.activeBgmPath, equals(BgmTrack.table.assetPath));
      await audio.playSfx(SfxCue.evolve);
      expect(mock.playedSfx.length, equals(1));

      // App background pause/resume lifecycle
      audio.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(mock.bgmPaused, isTrue);
      audio.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(mock.bgmPaused, isFalse);

      await audio.resetForTest(NoopAudioBackend());
    });

    test('playEvents maps tabletop transitions to exact SFX cues and final-round BGM', () async {
      final mock = _RecordingAudioBackend();
      final audio = GameAudioManager.instance;
      await audio.resetForTest(mock);
      await audio.setBgmTrack(BgmTrack.table);

      final normalCard = allCards.firstWhere((c) => c.kind == CardKind.normal);
      final legCard = allCards.firstWhere((c) => c.kind == CardKind.legendary);

      await audio.playEvents(
        [
          BuyCardFx(
            actorIndex: 0,
            card: normalCard,
            boardSlot: const BoardSlotRef(PileKey.tier1, 0),
            refillCard: null,
            paidTokens: const [PayableToken.red],
            pointsGained: normalCard.points,
          ),
          BuyCardFx(
            actorIndex: 0,
            card: legCard,
            boardSlot: const BoardSlotRef(PileKey.legendary, 0),
            refillCard: null,
            paidTokens: const [PayableToken.master],
            pointsGained: legCard.points,
          ),
          EvolveCardFx(
            actorIndex: 0,
            fromCard: normalCard,
            toCard: allCards[40],
            boardSlot: const BoardSlotRef(PileKey.tier2, 0),
            refillCard: null,
            vpGain: 2,
          ),
          // Opponent's turn -> should NOT play myTurn cue!
          const TurnSwitchFx(nextPlayerIndex: 1, nextPlayerName: '电脑1'),
          // Viewer's turn -> SHOULD play myTurn cue!
          const TurnSwitchFx(nextPlayerIndex: 0, nextPlayerName: '小智'),
          const FinalRoundFx(triggeredByIndex: 0, triggeredByName: '小智'),
        ],
        viewerIndex: 0,
      );

      expect(
        mock.playedSfx.map((e) => e.$1).toList(),
        equals([
          SfxCue.buyCard.assetPath,
          SfxCue.buySpecial.assetPath,
          SfxCue.evolve.assetPath,
          SfxCue.myTurn.assetPath,
          SfxCue.finalRound.assetPath,
        ]),
      );
      expect(mock.activeBgmPath, equals(BgmTrack.finalRound.assetPath));

      // When VictoryFx fires in the same batch as BuyCardFx, Victory fanfare wins
      // cleanly without being cut off by a competing buyCard fanfare.
      mock.playedSfx.clear();
      await audio.playEvents(
        [
          BuyCardFx(
            actorIndex: 0,
            card: normalCard,
            boardSlot: const BoardSlotRef(PileKey.tier1, 0),
            refillCard: null,
            paidTokens: const [PayableToken.red],
            pointsGained: normalCard.points,
          ),
          const VictoryFx(winnerIds: ['P0']),
        ],
        viewerIndex: 0,
      );
      expect(
        mock.playedSfx.map((e) => e.$1).toList(),
        equals([SfxCue.victory.assetPath]),
      );

      await audio.resetForTest(NoopAudioBackend());
    });
  });
}
