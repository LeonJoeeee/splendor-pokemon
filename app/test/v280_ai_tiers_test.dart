import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/net/protocol.dart';
import 'package:splendor_pokemon/state/game_serialization.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/ui/pokezero_loader.dart';
import 'package:splendor_pokemon/ui/screens/solo_setup_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';

void main() {
  group('v2.8.0 5-tier Pokémon Trainer AI ladder', () {
    test('5 tiers are ordered by strictly increasing Elo with exact PokeZero flags', () {
      expect(AiDifficulty.values.length, equals(5));
      expect(
        AiDifficulty.values.map((d) => d.labelZh).toList(),
        equals(const ['新手', '训练家', '馆主', '四天王', '冠军']),
      );
      expect(
        AiDifficulty.values.map((d) => d.usesPokeZero).toList(),
        equals(const [false, false, false, true, true]),
      );

      for (var i = 1; i < AiDifficulty.values.length; i++) {
        expect(
          AiDifficulty.values[i].eloEstimate,
          greaterThan(AiDifficulty.values[i - 1].eloEstimate),
        );
      }
      expect(AiDifficulty.eliteFour.pokeZeroWorlds, equals(1));
      expect(AiDifficulty.eliteFour.pokeZeroSims, equals(0));
      expect(AiDifficulty.champion.pokeZeroWorlds, equals(4));
      expect(AiDifficulty.champion.pokeZeroSims, equals(4096));
    });

    test('serialization & protocol roundtrip preserve all 5 tiers and legacy defaults', () {
      for (final d in AiDifficulty.values) {
        expect(AiDifficulty.fromName(d.name), equals(d));
        final seat = SeatSnapshot(
          idx: 1,
          kind: SeatKind.ai,
          name: '电脑2(${d.labelZh})',
          connected: true,
          aiDifficulty: d,
        );
        final decodedSeat = SeatSnapshot.fromJson(seat.toJson());
        expect(decodedSeat.aiDifficulty, equals(d));

        final game = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 77,
        );
        final save = SoloSaveData(
          game: game,
          difficulty: d,
          savedAt: DateTime(2026, 12, 7),
        );
        final decodedSave = SoloSaveData.tryFromJson(save.toJson());
        expect(decodedSave, isNotNull);
        expect(decodedSave!.difficulty, equals(d));
      }
      expect(AiDifficulty.fromName(null), equals(AiDifficulty.trainer));
      expect(AiDifficulty.fromName('legacy_unknown'), equals(AiDifficulty.trainer));
    });

    testWidgets('SoloSetupScreen renders all 5 tiers cleanly with zero overflow and truthful fallback Elo', (tester) async {
      final prevReady = PokeZeroFlutterLoader.readyNotifier.value;
      addTearDown(() => PokeZeroFlutterLoader.readyNotifier.value = prevReady);

      for (final ready in const [true, false]) {
        PokeZeroFlutterLoader.readyNotifier.value = ready;
        for (final vp in const [
          Size(360, 780),
          Size(412, 915),
          Size(1363, 909),
        ]) {
          tester.view.physicalSize = vp;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final prevOnError = FlutterError.onError;
          final errors = <String>[];
          FlutterError.onError = (details) => errors.add(details.exceptionAsString());
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: vp,
                    textScaler: vp.width <= 360
                        ? const TextScaler.linear(1.25)
                        : TextScaler.noScaling,
                  ),
                  child: const SoloSetupScreen(
                    initialName: '小智',
                    initialDifficulty: AiDifficulty.eliteFour,
                    hasExistingSave: false,
                  ),
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 50));

            for (final d in AiDifficulty.values) {
              expect(find.text(d.labelZh), findsOneWidget);
            }
            if (ready) {
              expect(find.text('Elo ~1990'), findsOneWidget);
              expect(find.text('Elo ~2340'), findsOneWidget);
              expect(find.text('神经网络已就绪'), findsNWidgets(2));
            } else {
              // Both PokeZero tiers truthfully report Master ISMC fallback strength (~1630).
              expect(find.text('Elo ~1990'), findsNothing);
              expect(find.text('Elo ~2340'), findsNothing);
              expect(find.text('Elo ~1630'), findsNWidgets(3));
              expect(find.text('降级 ISMC'), findsNWidgets(2));
            }
            expect(errors, isEmpty, reason: 'Layout errors on $vp (ready=$ready): $errors');
          } finally {
            FlutterError.onError = prevOnError;
          }
        }
      }
    });
  });
}
