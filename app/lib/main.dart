import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'audio/game_audio.dart';
import 'net/room_host.dart';
import 'state/ai_pace_prefs.dart';
import 'state/storage.dart';
import 'ui/animations/table_fx_overlay.dart';
import 'ui/pokezero_loader.dart';
import 'ui/screens/home_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('assets/fonts/OFL-FusionPixel.txt');
    yield LicenseEntryWithLineBreaks(<String>['FusionPixel12-zh'], text);
  });
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  // Non-blocking startup load of native PokeZero neural engine, audio & UI prefs.
  unawaited(PokeZeroFlutterLoader.initFromBundle());
  unawaited(TableFxPrefs.load());
  unawaited(AiPacePrefs.load());
  unawaited(GameAudioManager.instance.init());
  runApp(const SplendorPokemonApp());
}

class SplendorPokemonApp extends StatelessWidget {
  final SoloSaveRepository? saveRepo;
  final AppSettingsStore? settingsStore;
  final HostCheckpointStore? hostCheckpointStore;

  const SplendorPokemonApp({
    super.key,
    this.saveRepo,
    this.settingsStore,
    this.hostCheckpointStore,
  });

  @override
  Widget build(BuildContext context) {
    final store = AtomicFileStore();
    final repo = saveRepo ?? SoloSaveRepository(store);
    final prefs = settingsStore ?? AppSettingsStore();
    final hostCp = hostCheckpointStore ?? HostCheckpointStore(store);

    return MaterialApp(
      title: '璀璨宝石：宝可梦',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: HomeScreen(
        saveRepo: repo,
        settingsStore: prefs,
        hostCheckpointStore: hostCp,
      ),
    );
  }
}
