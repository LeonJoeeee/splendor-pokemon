// v2.7.0 32-Bit Neo-Retro HD Pixel Tabletop visual & layout regression tests:
// 1. Sakura Pink card/discount high-contrast dark ink (>= 5.0:1 WCAG AA/AAA).
// 2. Unified PixelBevelBox framing across BoardCardTile, SpecialCardTile (unambiguous
//    `稀有·余X` / `传说·余X` + light cream CostPips), and 3D stacked DeckStubTile.
// 3. Tablet `_InlineReservedPanel` reuses full-craft `BoardCardTile` + `PixelDashedSlot`.
// 4. Playmat split: `RetroFeltBackground` uses center emblem on `HomeScreen` and
//    pure woven felt (`showCenterEmblem: false`) on `GameScreen`.
// 5. HomeScreen hierarchy: `继续单机对局` stays ABOVE the golden OTA update ribbon,
//    and subtitle reflects `满 18 分触发最终轮`, with zero overflow across 360/412/1363px.
// 6. Deluxe 32-Bit Evolution Theater (`classic_evo_theater`) renders cleanly on phone & tablet.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/state/app_updater.dart';
import 'package:splendor_pokemon/state/game_serialization.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_events.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_overlay.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/screens/home_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';
import 'package:splendor_pokemon/ui/widgets/card_helpers.dart';
import 'package:splendor_pokemon/ui/widgets/card_tile.dart';
import 'package:splendor_pokemon/ui/widgets/pixel_frame.dart';

class _MemFileStore extends AtomicFileStore {
  @override
  Future<void> writeJson(String fileName, Map<String, dynamic> data) async {}

  @override
  Future<Map<String, dynamic>?> readJson(String fileName) async => null;

  @override
  Future<void> delete(String fileName) async {}
}

class _FixedSaveRepo extends SoloSaveRepository {
  final SoloSaveData? seed;
  _FixedSaveRepo(this.seed) : super(_MemFileStore());

  @override
  Future<SoloSaveData?> load() async => seed;
}

class _FixedSettingsStore extends AppSettingsStore {
  @override
  Future<AppSettings> load() async => const AppSettings(
        playerName: '小智',
        updateFeedUrl: 'http://127.0.0.1:18080/latest.json',
      );
}

class _FixedUpdater extends AppUpdater {
  final UpdateCheckResult res;
  _FixedUpdater(this.res);

  @override
  Future<AppVersionInfo> getCurrentVersion() async => res.currentVersion;

  @override
  Future<UpdateCheckResult> checkForUpdate(
    String feedUrl, {
    Duration timeout = const Duration(seconds: 5),
  }) async =>
      res;
}

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final hi = l1 > l2 ? l1 : l2;
  final lo = l1 > l2 ? l2 : l1;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('v2.7.0 32-Bit Modern HD Pixel Art System', () {
    test('Sakura Pink visual uses dark ink with >= 5.0:1 WCAG contrast', () {
      final pink = visualOfColor(BallColor.pink);
      expect(pink.onColor, AppPalette.inkDark);
      expect(_contrastRatio(pink.primary, pink.onColor), greaterThan(5.0));
    });

    testWidgets(
      'BoardCardTile, SpecialCardTile & DeckStubTile render 32-Bit pixel craft cleanly with zero overflow',
      (tester) async {
        final metapod = allCards.firstWhere((c) => c.speciesId == 'METAPOD');
        final mewtwo = allCards.firstWhere((c) => c.kind == CardKind.legendary);
        final snorlax = allCards.firstWhere((c) => c.kind == CardKind.rare);

        final prevOnError = FlutterError.onError;
        final errors = <String>[];
        FlutterError.onError = (d) => errors.add(d.toString());
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: Scaffold(
                body: Column(
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: 31,
                          height: 118,
                          child: const DeckStubTile(
                            stage: 2,
                            remaining: 20,
                            canReserve: true,
                            width: 31,
                          ),
                        ),
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 88,
                          height: 118,
                          child: BoardCardTile(
                            card: metapod,
                            affordable: true,
                            buyStatus: CardBuyStatus.direct,
                            isEvolutionTarget: false,
                            viewerBonuses: const ColorVector(
                              red: 4,
                              blue: 4,
                              black: 4,
                              pink: 4,
                              yellow: 4,
                            ),
                            showReservedBookmark: true,
                            isBlindReserved: true,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        SizedBox(
                          width: 190,
                          height: 62,
                          child: SpecialCardTile(
                            card: mewtwo,
                            deckRemaining: 4,
                            isLegendary: true,
                            affordable: false,
                          ),
                        ),
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 190,
                          height: 62,
                          child: SpecialCardTile(
                            card: snorlax,
                            deckRemaining: 4,
                            isLegendary: false,
                            affordable: true,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pump();
        } finally {
          FlutterError.onError = prevOnError;
        }

        expect(errors, isEmpty);
        final bevelBoxes = find.byType(PixelBevelBox);
        expect(bevelBoxes, findsWidgets);
        // Verify PixelBevelBox paints its border in foregroundPainter above opaque headers.
        final cp = tester.widget<CustomPaint>(
          find.descendant(
            of: bevelBoxes.first,
            matching: find.byType(CustomPaint),
          ).first,
        );
        expect(cp.foregroundPainter, isNotNull);
        // Met evolution badge renders crisp check icon even on phone card size.
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
        expect(find.text('暗订'), findsOneWidget);
        expect(find.text('传说·余4'), findsOneWidget);
        expect(find.text('稀有·余4'), findsOneWidget);
        expect(find.text('订'), findsOneWidget);
      },
    );

    testWidgets(
      'Tablet GameScreen reuses BoardCardTile in inline reserved panel and uses pure woven felt playmat',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1363, 909);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var game = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 77,
        );
        final gengar = allCards.firstWhere((c) => c.speciesId == 'GENGAR');
        final players = List<PlayerState>.from(game.players);
        players[0] = players[0].copyWith(reserved: [gengar]);
        game = game.copyWith(players: players);

        final ctrl = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 50),
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrl, onExit: () {}),
          ),
        );
        await tester.pump();

        final felt = tester.widget<RetroFeltBackground>(
          find.byType(RetroFeltBackground),
        );
        expect(felt.showCenterEmblem, isFalse);
        expect(felt.showMatBorder, isTrue);

        final resCardFinder = find.byKey(Key('inline_res_${gengar.id}'));
        expect(resCardFinder, findsOneWidget);
        expect(tester.widget(resCardFinder), isA<BoardCardTile>());
        expect(find.byType(PixelDashedSlot), findsNWidgets(2));
      },
    );

    testWidgets(
      'HomeScreen prioritizes Continue Solo above golden OTA ribbon, fixes 18pt copy, and has zero overflow across viewports',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final game = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 9,
        );
        final save = SoloSaveData(
          game: game,
          difficulty: AiDifficulty.master,
          savedAt: DateTime(2026, 12, 6),
        );
        final updateRes = UpdateCheckResult(
          currentVersion:
              const AppVersionInfo(versionCode: 3700, versionName: '2.7.0'),
          manifest: UpdateManifest(
            versionCode: 3701,
            versionName: '2.7.1-beta.1',
            apkUri: Uri.parse('http://127.0.0.1:18080/app.apk'),
            sha256: 'a' * 64,
            sizeBytes: 100 * 1024 * 1024,
            publishedAt: '2026-12-06T12:00:00Z',
            notes: const ['Test note'],
          ),
        );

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
          FlutterError.onError = (d) => errors.add(d.toString());
          try {
            await tester.pumpWidget(
              MaterialApp(
                key: ValueKey('home_$vp'),
                theme: buildAppTheme(),
                builder: (ctx, child) => MediaQuery(
                  data: MediaQuery.of(ctx).copyWith(
                    textScaler: vp.width <= 360
                        ? const TextScaler.linear(1.25)
                        : TextScaler.noScaling,
                  ),
                  child: child!,
                ),
                home: HomeScreen(
                  saveRepo: _FixedSaveRepo(save),
                  settingsStore: _FixedSettingsStore(),
                  appUpdater: _FixedUpdater(updateRes),
                ),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 120));
          } finally {
            FlutterError.onError = prevOnError;
          }

          expect(errors, isEmpty, reason: 'Zero layout overflow at $vp');
          // Primary CTAs retain InkWell for keyboard/D-pad focus & ripple feedback.
          expect(
            find.descendant(
              of: find.byKey(const Key('resume_solo_btn')),
              matching: find.byType(InkWell),
            ),
            findsOneWidget,
          );
          final felt = tester.widget<RetroFeltBackground>(
            find.byType(RetroFeltBackground),
          );
          expect(felt.showCenterEmblem, isTrue);
          expect(
            find.text('收集宝可梦球 · 捕捉与免费进化 · 满 18 分触发最终轮'),
            findsOneWidget,
          );
          final resumeRect =
              tester.getRect(find.byKey(const Key('resume_solo_btn')));
          final updateRect =
              tester.getRect(find.byKey(const Key('home_update_banner_btn')));
          expect(
            resumeRect.top,
            lessThan(updateRect.top),
            reason: 'Primary Continue Solo CTA must sit above OTA update ribbon at $vp',
          );
        }
      },
    );

    testWidgets(
      'Deluxe 32-Bit Evolution Theater renders cleanly during reveal phase with zero overflow',
      (tester) async {
        TableFxPrefs.animationsEnabled.value = true;
        TableFxPrefs.fancyEffectsEnabled.value = true;

        final charmander =
            allCards.firstWhere((c) => c.speciesId == 'CHARMANDER');
        final charmeleon =
            allCards.firstWhere((c) => c.speciesId == 'CHARMELEON');

        for (final vp in const [Size(412, 915), Size(1363, 909)]) {
          tester.view.physicalSize = vp;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final fx = TableFxController();
          addTearDown(fx.clearAll);
          final anchors = TableAnchorRegistry();

          final prevOnError = FlutterError.onError;
          final errors = <String>[];
          FlutterError.onError = (d) => errors.add(d.toString());
          try {
            await tester.pumpWidget(
              MaterialApp(
                key: ValueKey('evo_$vp'),
                theme: buildAppTheme(),
                home: Scaffold(
                  body: Stack(
                    children: [
                      const SizedBox.expand(),
                      TableFxOverlay(controller: fx, anchors: anchors),
                    ],
                  ),
                ),
              ),
            );
            await tester.pump();
            fx.emit(
              [
                EvolveCardFx(
                  actorIndex: 0,
                  actorName: '小智',
                  fromCard: charmander,
                  toCard: charmeleon,
                  boardSlot: const BoardSlotRef(PileKey.tier2, 0),
                  refillCard: null,
                  vpGain: 2,
                ),
              ],
              viewerIndex: 0,
            );
            // Advance into reveal phase (rawT ~ 0.74 of 2150ms = ~1600ms).
            await tester.pump(const Duration(milliseconds: 50));
            await tester.pump(const Duration(milliseconds: 1550));

            expect(find.byKey(const Key('classic_evo_theater')), findsOneWidget);
            expect(find.text('★ 免费进化完成 ★'), findsOneWidget);
            expect(find.text('净+2分'), findsOneWidget);
            expect(find.text('恭喜！小火龙 进化成了 火恐龙！'), findsOneWidget);

            // Drain overlay cleanly before tearDown.
            await tester.pumpAndSettle();
          } finally {
            FlutterError.onError = prevOnError;
          }
          expect(errors, isEmpty, reason: 'Zero Evo Theater overflow at $vp');
        }
      },
    );
  });
}
