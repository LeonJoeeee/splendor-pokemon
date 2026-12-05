import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:splendor_pokemon/ai/ai.dart';
import 'package:splendor_pokemon/data/cards.dart';
import 'package:splendor_pokemon/engine/engine.dart';
import 'package:splendor_pokemon/state/game_session.dart';
import 'package:splendor_pokemon/state/solo_controller.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_events.dart';
import 'package:splendor_pokemon/ui/animations/table_fx_overlay.dart';
import 'package:splendor_pokemon/ui/screens/game_screen.dart';
import 'package:splendor_pokemon/ui/theme.dart';

class _JumpVersionController extends GameSessionController {
  GameState _game;
  int _version = 0;

  _JumpVersionController(this._game);

  void stepTo(GameState next, {int deltaVersion = 1}) {
    _game = next;
    _version += deltaVersion;
    notifyListeners();
  }

  @override
  GameState get game => _game;

  @override
  int get stateVersion => _version;

  @override
  int? get viewerIndex => 0;

  @override
  bool get isOnline => true;

  @override
  String? get roomCode => 'TEST';

  @override
  bool get isAiThinking => false;

  @override
  String? get statusBanner => null;

  @override
  String? get errorMessage => null;

  @override
  bool get hapticsEnabled => false;

  @override
  List<BallColor> get draftTakeColors => const [];

  @override
  bool get draftTakeTwo => false;

  @override
  TokenPool get draftDiscard => TokenPool.zero;

  @override
  void adjustDiscard(PayableToken token, int delta) {}

  @override
  void clearDraftDiscard() {}

  @override
  void clearDraftTake() {}

  @override
  void clearError() {}

  @override
  Future<void> confirmDiscard() async {}

  @override
  Future<void> confirmDraftTake() async {}

  @override
  Future<void> dispatchAction(GameAction action) async {
    _game = applyAction(_game, action);
    _version++;
    notifyListeners();
  }

  @override
  void toggleSupplyBall(BallColor color) {}
}

void main() {
  group('detectTableTransition pure state diff', () {
    test('detects take tokens, board reserve, blind reserve (masked), buy, and turn switch', () {
      final g0 = createGame(
        cards: allCards,
        players: const [
          PlayerSeed(id: 'P0', name: '小智', isAI: false),
          PlayerSeed(id: 'P1', name: '小茂', isAI: true),
        ],
        seed: 2026,
      );

      // 1. P0 takes 3 balls
      final g1 = applyAction(
        g0,
        const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.yellow]),
      );
      final ev1 = detectTableTransition(g0, g1, viewerIndex: 0);
      final takeFx = ev1.whereType<TakeTokensFx>().single;
      expect(takeFx.actorIndex, equals(0));
      expect(takeFx.tokens.length, equals(3));
      expect(ev1.whereType<TurnSwitchFx>().single.nextPlayerIndex, equals(1));

      // 2. P1 blind-reserves from tier 2 deck -> card must be NULL for viewer 0 (zero info leak!)
      final g2 = applyAction(g1, const ReserveAction.deck(2));
      final ev2 = detectTableTransition(g1, g2, viewerIndex: 0);
      final resFx = ev2.whereType<ReserveCardFx>().single;
      expect(resFx.actorIndex, equals(1));
      expect(resFx.boardSlot, isNull);
      expect(resFx.blindDeckStage, equals(2));
      expect(resFx.card, isNull);
      expect(resFx.gotMasterBall, isTrue);

      // 3. P0 reserves a visible board card
      final target = g2.decks[PileKey.tier1]!.faceUp.first!;
      final g3 = applyAction(g2, ReserveAction.board(target.id));
      final ev3 = detectTableTransition(g2, g3, viewerIndex: 0);
      final boardRes = ev3.whereType<ReserveCardFx>().single;
      expect(boardRes.actorIndex, equals(0));
      expect(boardRes.boardSlot, equals(const BoardSlotRef(PileKey.tier1, 0)));
      expect(boardRes.card?.id, equals(target.id));
      expect(boardRes.refillCard, isNotNull);

      // 4. Give P0 enough tokens to buy another tier1 card cleanly
      final buyCard = g3.decks[PileKey.tier1]!.faceUp[1]!;
      final richP0 = g3.players[0].copyWith(
        tokens: const TokenPool(red: 3, blue: 3, black: 3, pink: 3, yellow: 3, master: 2),
      );
      final gRich = g3.copyWith(
        players: [richP0, g3.players[1]],
        currentPlayerIndex: 0,
      );
      final gBought = applyAction(
        gRich,
        BuyAction(cardId: buyCard.id, fromReserved: false),
      );
      final evBuy = detectTableTransition(gRich, gBought, viewerIndex: 0);
      final buyFx = evBuy.whereType<BuyCardFx>().single;
      expect(buyFx.actorIndex, equals(0));
      expect(buyFx.card.id, equals(buyCard.id));
      expect(buyFx.boardSlot, equals(const BoardSlotRef(PileKey.tier1, 1)));
      expect(buyFx.paidTokens, isNotEmpty);
    });
  });

  group('TableFxOverlay widget lifecycle, responsiveness & version-gap reset', () {
    for (final viewport in const [Size(360, 780), Size(412, 915)]) {
      testWidgets('renders cleanly at ${viewport.width.toInt()}x${viewport.height.toInt()} with non-blocking FX and clean dispose',
          (tester) async {
        TableFxPrefs.animationsEnabled.value = true;
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final init = SoloGameController.createNewSoloGame(
          playerCount: 4,
          playerName: '小智',
          seed: 4242,
        );
        final ctrl = SoloGameController(
          initialGame: init,
          difficulty: AiDifficulty.casual,
          hapticsEnabled: false,
          useIsolateAi: false,
          aiPaceDelay: const Duration(milliseconds: 50),
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: GameScreen(
              controller: ctrl,
              onExit: () {},
            ),
          ),
        );
        await tester.pump();

        // Trigger a human TakeThree move -> spawns flying Pokéball FX!
        await tester.tap(find.byKey(const Key('supply_red')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('supply_blue')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('supply_yellow')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('confirm_take_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // Pump through all animations and verify zero exceptions / zero overflow / clean ticker teardown.
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('suppresses FX on reconnect version gap (newVer > prevVer + 1)',
        (tester) async {
      TableFxPrefs.animationsEnabled.value = true;
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final g0 = createGame(
        cards: allCards,
        players: const [
          PlayerSeed(id: 'P0', name: '小智', isAI: false),
          PlayerSeed(id: 'P1', name: '小茂', isAI: true),
        ],
        seed: 888,
      );
      final ctrl = _JumpVersionController(g0);
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: ctrl, onExit: () {}),
        ),
      );
      await tester.pump();

      // Consecutive step (+1) -> MUST actually spawn FX!
      final g1 = applyAction(
        g0,
        const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.yellow]),
      );
      ctrl.stepTo(g1, deltaVersion: 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final overlay = tester.widget<TableFxOverlay>(find.byType(TableFxOverlay));
      expect(overlay.controller.activeCountForTest, greaterThan(0));

      // Simulated reconnect jump (+4) -> clears active FX immediately!
      final g2 = applyAction(
        g1,
        const TakeThreeAction([BallColor.black, BallColor.pink, BallColor.red]),
      );
      ctrl.stepTo(g2, deltaVersion: 4);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(overlay.controller.activeCountForTest, equals(0));

      // Same-frame queued consecutive step followed immediately by a version jump -> queued callback suppressed!
      final g3 = applyAction(
        g2,
        const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.yellow]),
      );
      final g4 = applyAction(
        g3,
        const TakeThreeAction([BallColor.black, BallColor.pink, BallColor.blue]),
      );
      ctrl.stepTo(g3, deltaVersion: 1);
      ctrl.stepTo(g4, deltaVersion: 3);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(overlay.controller.activeCountForTest, equals(0));
    });

    testWidgets(
        'landscape tablet keeps tabletop FX running at full duration even when OS disableAnimations is true',
        (tester) async {
      TableFxPrefs.animationsEnabled.value = true;
      TableFxPrefs.fancyEffectsEnabled.value = true;
      addTearDown(() {
        TableFxPrefs.animationsEnabled.value = true;
        TableFxPrefs.fancyEffectsEnabled.value = true;
      });

      tester.view.physicalSize = const Size(1363, 909);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.view.reset);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      final init = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 2026,
      );
      final ctrl = SoloGameController(
        initialGame: init,
        difficulty: AiDifficulty.casual,
        hapticsEnabled: false,
        useIsolateAi: false,
        aiPaceDelay: const Duration(milliseconds: 5000),
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: ctrl, onExit: () {}),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('landscape_tablet_layout')), findsOneWidget);

      final overlay =
          tester.widget<TableFxOverlay>(find.byType(TableFxOverlay));

      // Take 3 balls -> MUST spawn FX and remain animating past 350ms
      // (proving both no silent MediaQuery block AND AnimationBehavior.preserve).
      await tester.tap(find.byKey(const Key('supply_red')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('supply_blue')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('supply_yellow')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('confirm_take_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(overlay.controller.activeCountForTest, greaterThanOrEqualTo(6));

      // 420ms later: ring bursts finished (380ms), balls & popups MUST still be mid-flight!
      await tester.pump(const Duration(milliseconds: 420));
      expect(overlay.controller.activeCountForTest, greaterThanOrEqualTo(3));
      expect(find.text('+1 红'), findsOneWidget);

      // Pump through full completion and verify clean controller retirement (zero leaks/exceptions).
      await tester.pump(const Duration(milliseconds: 1100));
      await tester.pump();
      expect(overlay.controller.activeCountForTest, equals(0));
      expect(tester.takeException(), isNull);

      // Respect explicit in-app switch when user turns animations off.
      TableFxPrefs.animationsEnabled.value = false;
      final gNow = ctrl.game;
      final nextState = applyAction(
        gNow,
        const TakeThreeAction([BallColor.red, BallColor.blue, BallColor.black]),
      );
      final jumpCtrl = _JumpVersionController(gNow);
      addTearDown(jumpCtrl.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: jumpCtrl, onExit: () {}),
        ),
      );
      await tester.pump();
      jumpCtrl.stepTo(nextState, deltaVersion: 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final offOverlay =
          tester.widget<TableFxOverlay>(find.byType(TableFxOverlay));
      expect(offOverlay.controller.activeCountForTest, equals(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'portrait-to-landscape resize preserves TableFxOverlay attachment & staggered disposal',
        (tester) async {
      TableFxPrefs.animationsEnabled.value = true;
      tester.view.physicalSize = const Size(909, 1363);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final init = SoloGameController.createNewSoloGame(
        playerCount: 4,
        playerName: '小智',
        seed: 777,
      );
      final ctrl = SoloGameController(
        initialGame: init,
        difficulty: AiDifficulty.casual,
        hapticsEnabled: false,
        useIsolateAi: false,
        aiPaceDelay: const Duration(milliseconds: 5000),
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: GameScreen(controller: ctrl, onExit: () {}),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('landscape_tablet_layout')), findsNothing);

      final overlayStateBefore =
          tester.state(find.byType(TableFxOverlay));

      // Trigger FX BEFORE resizing so we prove resizing neither remounts
      // TableFxOverlay nor drops in-flight effects!
      await tester.tap(find.byKey(const Key('supply_red')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('supply_blue')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('supply_yellow')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('confirm_take_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final overlay =
          tester.widget<TableFxOverlay>(find.byType(TableFxOverlay));
      expect(overlay.controller.activeCountForTest, greaterThanOrEqualTo(6));

      // Switch to landscape tablet viewport mid-flight!
      tester.view.physicalSize = const Size(1363, 909);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byKey(const Key('landscape_tablet_layout')), findsOneWidget);
      expect(
        identical(overlayStateBefore, tester.state(find.byType(TableFxOverlay))),
        isTrue,
      );
      expect(overlay.controller.activeCountForTest, greaterThanOrEqualTo(6));

      // Step through staggered completion windows (380ms rings -> 920ms balls -> 1320ms popups).
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(overlay.controller.activeCountForTest, equals(0));
      expect(tester.takeException(), isNull);
    });
  });
}
