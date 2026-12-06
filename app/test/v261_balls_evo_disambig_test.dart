// v2.6.1 UI & UX tests:
// 1. Uniform single-color Poké Ball upper dome (zero cross-color stripes/dots/arcs
//    at both thumbnail 14px and large 44px orb sizes; Master Ball retains crisp white "M").
// 2. Duplicate evolution target disambiguation (`进化 A` / `进化 B` synced between board/
//    reserved cards and EvolutionStrip, exact location + cost pips, same-species source dedupe,
//    and zero layout overflow across tablet & phone viewports).
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:splendor_pokemon/ai/policy.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/state/storage.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';
import 'package:splendor_pokemon/ui/widgets/card_helpers.dart';
import 'package:splendor_pokemon/ui/widgets/pokeball_widget.dart';

class _MemFileStore extends AtomicFileStore {
  @override
  Future<void> writeJson(String fileName, Map<String, dynamic> data) async {}
  @override
  Future<Map<String, dynamic>?> readJson(String fileName) async => null;
  @override
  Future<void> delete(String fileName) async {}
}

Future<List<(int r, int g, int b)>> _sampleUpperDomePixels(
  WidgetTester tester,
  Widget ballWidget,
  int canvasPx,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Center(child: ballWidget),
    ),
  );
  await tester.pump();

  final cp = tester.widget<CustomPaint>(
    find.descendant(
      of: find.byWidget(ballWidget),
      matching: find.byType(CustomPaint),
    ).first,
  );
  final painter = cp.painter!;
  final bytes = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    painter.paint(canvas, Size(canvasPx.toDouble(), canvasPx.toDouble()));
    final picture = recorder.endRecording();
    final image = await picture.toImage(canvasPx, canvasPx);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    picture.dispose();
    return data!.buffer.asUint8List();
  });
  final rawBytes = bytes!;
  final cx = canvasPx / 2.0;
  final cy = canvasPx / 2.0;
  final innerR = canvasPx * 0.38;
  final pixels = <(int, int, int)>[];

  // Sample strictly inside the upper dome (above center belt, inside outer rim).
  final yMin = (canvasPx * 0.14).ceil();
  final yMax = (canvasPx * 0.35).floor();
  for (var y = yMin; y <= yMax; y++) {
    for (var x = 0; x < canvasPx; x++) {
      final dx = x + 0.5 - cx;
      final dy = y + 0.5 - cy;
      if (dx * dx + dy * dy <= innerR * innerR) {
        final off = (y * canvasPx + x) * 4;
        pixels.add((rawBytes[off], rawBytes[off + 1], rawBytes[off + 2]));
      }
    }
  }
  return pixels;
}

void main() {
  group('v2.6.1+ High-Distinction Iconic Poké Ball Upper Domes', () {
    testWidgets(
      'Thumbnails (10px, 14px) and large orbs (44px) prevent Blue<->Yellow & Red<->Pink confusion while keeping iconic markings',
      (tester) async {
        for (final sz in const [10, 14, 44]) {
          final isMini = sz < 24;
          Widget makeBall(PayableToken t) => isMini
              ? MiniBallIcon(token: t, size: sz.toDouble())
              : PokeBallOrb(token: t, size: sz.toDouble());

          // Blue ball (Great Ball): icy-white wings, ZERO crimson/red bleed!
          final bluePx = await _sampleUpperDomePixels(
            tester,
            makeBall(PayableToken.blue),
            sz,
          );
          expect(bluePx, isNotEmpty);
          expect(
            bluePx.where((p) => p.$1 > p.$3 + 20),
            isEmpty,
            reason: 'Blue ball ($sz px) must not have red wing stripes',
          );

          // Black ball (Ultra Ball): obsidian charcoal dominates (>= 60% dark pixels)
          // while large 44px orb keeps its sleek iconic gold H-stripe.
          final blackPx = await _sampleUpperDomePixels(
            tester,
            makeBall(PayableToken.black),
            sz,
          );
          expect(blackPx, isNotEmpty);
          final darkCount =
              blackPx.where((p) => p.$1 < 95 && p.$2 < 100 && p.$3 < 115).length;
          expect(
            darkCount / blackPx.length,
            greaterThanOrEqualTo(0.60),
            reason: 'Black ball ($sz px) must remain unmistakably dark obsidian',
          );
          if (sz == 44) {
            expect(
              blackPx.where((p) => p.$1 > 200 && p.$2 > 160 && p.$3 < 90),
              isNotEmpty,
              reason: 'Large Ultra Ball (44px) should keep sleek gold H-stripe',
            );
          }

          // Red vs Pink: strong color separation (Sakura Pink has much higher blue channel
          // than Scarlet Red, and ZERO golden-yellow crest pixels).
          final redPx = await _sampleUpperDomePixels(
            tester,
            makeBall(PayableToken.red),
            sz,
          );
          final pinkPx = await _sampleUpperDomePixels(
            tester,
            makeBall(PayableToken.pink),
            sz,
          );
          expect(redPx, isNotEmpty);
          expect(pinkPx, isNotEmpty);
          expect(
            pinkPx.where((p) => p.$1 > 200 && p.$2 > 170 && p.$3 < 110),
            isEmpty,
            reason: 'Pink ball ($sz px) must not have yellow crest arc',
          );
          final redAvgB =
              redPx.fold<int>(0, (s, p) => s + p.$3) / redPx.length;
          final pinkAvgB =
              pinkPx.fold<int>(0, (s, p) => s + p.$3) / pinkPx.length;
          expect(
            pinkAvgB - redAvgB,
            greaterThanOrEqualTo(80.0),
            reason: 'Pink ($sz px) must be clearly separated from Scarlet Red',
          );

          // Yellow ball (Quick Ball): cream/amber X-crest, ZERO blue side dots!
          final yellowPx = await _sampleUpperDomePixels(
            tester,
            makeBall(PayableToken.yellow),
            sz,
          );
          expect(yellowPx, isNotEmpty);
          expect(
            yellowPx.where((p) => p.$3 > p.$1 + 15),
            isEmpty,
            reason: 'Yellow ball ($sz px) must not have blue side accents',
          );
          if (sz == 44) {
            expect(
              yellowPx.where((p) => p.$1 > 235 && p.$2 > 225 && p.$3 > 160),
              isNotEmpty,
              reason: 'Large Quick Ball (44px) should render its bright cream X-crest',
            );
          }

          // Master ball: orchid-violet pads (ZERO rose-magenta clash with pink), HAS crisp white "M".
          final masterPx = await _sampleUpperDomePixels(
            tester,
            makeBall(PayableToken.master),
            sz,
          );
          expect(masterPx, isNotEmpty);
          expect(
            masterPx.where((p) => p.$1 > 215 && p.$2 < 120 && p.$3 > 160),
            isEmpty,
            reason: 'Master ball ($sz px) must not have rose-magenta side bumps',
          );
          expect(
            masterPx.where((p) => p.$1 > 195 && p.$2 > 195 && p.$3 > 195),
            isNotEmpty,
            reason: 'Master ball ($sz px) should keep a crisp white M',
          );
        }
      },
    );
  });

  group('v2.6.1 Duplicate Evolution Target Disambiguation (A / B)', () {
    GameState buildDuplicateIvysaurGame({
      required bool secondInReserved,
      bool ownTwoBulbasaurs = true,
    }) {
      final bulba0 = cardById['bulbasaur-0']!;
      final bulba1 = cardById['bulbasaur-1']!;
      final ivyCheapYellow = cardById['ivysaur-36']!; // cost: yellow 6
      final ivyMultiColor = cardById['ivysaur-35']!; // cost: red 4, pink 4, blue 1

      var game = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 202,
      );
      final players = List<PlayerState>.from(game.players);
      players[0] = players[0].copyWith(
        purchased: ownTwoBulbasaurs ? [bulba0, bulba1] : [bulba0],
        reserved: secondInReserved ? [ivyMultiColor] : const [],
        bonuses: const ColorVector(red: 4, blue: 4, black: 4, pink: 4, yellow: 4),
        points: ownTwoBulbasaurs ? 2 : 1,
      );

      final decks = Map<PileKey, DeckState>.from(game.decks);
      final t2 = decks[PileKey.tier2]!;
      final faceUp = List<CardDef?>.from(t2.faceUp);
      if (secondInReserved) {
        faceUp[0] = ivyCheapYellow;
        if (faceUp[1]?.speciesId == 'IVYSAUR') faceUp[1] = cardById['pidgeotto-45']!;
        if (faceUp[2]?.speciesId == 'IVYSAUR') faceUp[2] = cardById['nidorina-47']!;
        if (faceUp[3]?.speciesId == 'IVYSAUR') faceUp[3] = cardById['gloom-49']!;
      } else {
        faceUp[0] = cardById['pidgeotto-45']!;
        faceUp[1] = ivyCheapYellow; // 场上·左2 -> A
        faceUp[2] = cardById['nidorina-47']!;
        faceUp[3] = ivyMultiColor; // 场上·左4 -> B
      }
      decks[PileKey.tier2] = t2.copyWith(faceUp: faceUp);

      return game.copyWith(
        players: players,
        decks: decks,
        awaitingEvolve: true,
      );
    }

    test('Deduplicates same-species owned sources and assigns deterministic A/B tags + locations', () {
      // 1. Two identical Lv2 Ivysaurs on board (slot 2 & slot 4) + two owned Bulbasaurs:
      //    Raw legalEvolutions has 2x2=4 actions; UI helper collapses to 2 crisp options (A & B).
      final boardDupGame = buildDuplicateIvysaurGame(
        secondInReserved: false,
        ownTwoBulbasaurs: true,
      );
      expect(legalEvolutions(boardDupGame, boardDupGame.players[0]).length, 4);

      final opts = buildEvolutionOptionDisplays(
        boardDupGame,
        boardDupGame.players[0],
      );
      expect(opts.length, 2);
      expect(opts[0].toCard.id, 'ivysaur-36');
      expect(opts[0].duplicateTag, 'A');
      expect(opts[0].locationLabel, '场上·左2');
      expect(opts[0].cardBadgeLabel, '进化 A');

      expect(opts[1].toCard.id, 'ivysaur-35');
      expect(opts[1].duplicateTag, 'B');
      expect(opts[1].locationLabel, '场上·左4');
      expect(opts[1].cardBadgeLabel, '进化 B');

      // 2. Split across board (slot 1 -> A) and reserved (slot 1 -> B).
      final splitGame = buildDuplicateIvysaurGame(
        secondInReserved: true,
        ownTwoBulbasaurs: false,
      );
      final splitOpts = buildEvolutionOptionDisplays(
        splitGame,
        splitGame.players[0],
      );
      expect(splitOpts.length, 2);
      expect(splitOpts[0].toCard.id, 'ivysaur-36');
      expect(splitOpts[0].duplicateTag, 'A');
      expect(splitOpts[0].locationLabel, '场上·左1');
      expect(splitOpts[1].toCard.id, 'ivysaur-35');
      expect(splitOpts[1].duplicateTag, 'B');
      expect(splitOpts[1].locationLabel, '预订 #1');
    });

    testWidgets(
      'Shows matching 进化 A / 进化 B on board & EvolutionStrip with ZERO overflow, and lets player evolve A vs B specifically',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final game = buildDuplicateIvysaurGame(
          secondInReserved: false,
          ownTwoBulbasaurs: true,
        );

        // Verify zero overflow across tablet & phone sizes, and exact A/B labels.
        for (final vp in const [
          Size(1363, 909),
          Size(1024, 680),
          Size(412, 915),
          Size(360, 780),
        ]) {
          tester.view.physicalSize = vp;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final ctrl = SoloGameController(
            initialGame: game,
            difficulty: AiDifficulty.casual,
            saveRepo: SoloSaveRepository(_MemFileStore()),
            aiPaceDelay: const Duration(milliseconds: 200),
          );
          addTearDown(ctrl.dispose);

          final prevOnError = FlutterError.onError;
          final captured = <String>[];
          FlutterError.onError = (d) => captured.add(d.toString());
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(),
                home: GameScreen(controller: ctrl, onExit: () {}),
              ),
            );
            await tester.pump();
          } finally {
            FlutterError.onError = prevOnError;
          }
          expect(
            captured,
            isEmpty,
            reason: 'Overflow with duplicate Lv2 evolution at $vp:\n${captured.join("\n")}',
          );

          // Board tiles must show synced `进化 A` and `进化 B` badges.
          expect(find.text('进化 A'), findsOneWidget);
          expect(find.text('进化 B'), findsOneWidget);

          // EvolutionStrip must be deduplicated to exactly 2 buttons (NOT 4!).
          final btn0 = find.byKey(const Key('evolve_btn_0'));
          final btn1 = find.byKey(const Key('evolve_btn_1'));
          expect(btn0, findsOneWidget);
          expect(btn1, findsOneWidget);
          expect(find.byKey(const Key('evolve_btn_2')), findsNothing);
          expect(find.text('场上·左2 ·'), findsOneWidget);
          expect(find.text('场上·左4 ·'), findsOneWidget);

          // Verify exact cost pips distinguish A (yellow 6) from B (red 4, pink 4, blue 1).
          final btn0Tokens = tester
              .widgetList<MiniBallIcon>(
                find.descendant(of: btn0, matching: find.byType(MiniBallIcon)),
              )
              .map((w) => w.token)
              .toList();
          expect(btn0Tokens, [PayableToken.yellow]);
          expect(
            find.descendant(of: btn0, matching: find.text('6')),
            findsOneWidget,
          );

          final btn1Tokens = tester
              .widgetList<MiniBallIcon>(
                find.descendant(of: btn1, matching: find.byType(MiniBallIcon)),
              )
              .map((w) => w.token)
              .toList();
          expect(
            btn1Tokens,
            [PayableToken.red, PayableToken.pink, PayableToken.blue],
          );
          expect(
            find.descendant(of: btn1, matching: find.text('4')),
            findsNWidgets(2),
          );
          expect(
            find.descendant(of: btn1, matching: find.text('1')),
            findsOneWidget,
          );
        }

        // Now verify tapping Button A evolves strictly into ivysaur-36 (leaving ivysaur-35 on board).
        tester.view.physicalSize = const Size(1363, 909);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final ctrlA = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 500),
        );
        addTearDown(ctrlA.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrlA, onExit: () {}),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('evolve_btn_0')));
        await tester.pump();
        expect(
          ctrlA.game.players[0].purchased.any((c) => c.id == 'ivysaur-36'),
          isTrue,
        );
        expect(
          ctrlA.game.decks[PileKey.tier2]!.faceUp.any((c) => c?.id == 'ivysaur-35'),
          isTrue,
        );

        // And tapping Button B evolves strictly into ivysaur-35 (leaving ivysaur-36 on board).
        final ctrlB = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 500),
        );
        addTearDown(ctrlB.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrlB, onExit: () {}),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('evolve_btn_1')));
        await tester.pump();
        expect(
          ctrlB.game.players[0].purchased.any((c) => c.id == 'ivysaur-35'),
          isTrue,
        );
        expect(
          ctrlB.game.decks[PileKey.tier2]!.faceUp.any((c) => c?.id == 'ivysaur-36'),
          isTrue,
        );

        // Also verify tapping card B on the board shows `[B · 场上·左4]` in CardActionSheet.
        final ctrlSheet = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 500),
        );
        addTearDown(ctrlSheet.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrlSheet, onExit: () {}),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('card_ivysaur-35')));
        await tester.pumpAndSettle();
        expect(find.textContaining('妙蛙草 [B · 场上·左4] (净+2分)'), findsOneWidget);
        await tester.tap(find.byKey(const Key('sheet_free_evolve_btn')));
        await tester.pump();
        expect(
          ctrlSheet.game.players[0].purchased.any((c) => c.id == 'ivysaur-35'),
          isTrue,
        );
      },
    );

    testWidgets(
      'Board + Reserved duplicate Lv2 shows 进化 A on board and 进化 B on reserved panel, and button B evolves reserved copy',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1363, 909);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final game = buildDuplicateIvysaurGame(
          secondInReserved: true,
          ownTwoBulbasaurs: false,
        );
        final ctrl = SoloGameController(
          initialGame: game,
          difficulty: AiDifficulty.casual,
          saveRepo: SoloSaveRepository(_MemFileStore()),
          aiPaceDelay: const Duration(milliseconds: 500),
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(controller: ctrl, onExit: () {}),
          ),
        );
        await tester.pump();

        expect(find.text('进化 A'), findsOneWidget);
        expect(find.text('进化 B'), findsOneWidget);
        expect(find.text('场上·左1 ·'), findsOneWidget);
        expect(find.text('预订 #1 ·'), findsOneWidget);

        await tester.tap(find.byKey(const Key('evolve_btn_1')));
        await tester.pump();
        expect(ctrl.game.players[0].reserved, isEmpty);
        expect(
          ctrl.game.players[0].purchased.any((c) => c.id == 'ivysaur-35'),
          isTrue,
        );
        expect(
          ctrl.game.decks[PileKey.tier2]!.faceUp.any((c) => c?.id == 'ivysaur-36'),
          isTrue,
        );
      },
    );
  });
}
