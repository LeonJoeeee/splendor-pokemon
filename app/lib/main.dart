import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'state/storage.dart';
import 'ui/screens/home_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  runApp(const SplendorPokemonApp());
}

class SplendorPokemonApp extends StatelessWidget {
  final SoloSaveRepository? saveRepo;
  final AppSettingsStore? settingsStore;

  const SplendorPokemonApp({
    super.key,
    this.saveRepo,
    this.settingsStore,
  });

  @override
  Widget build(BuildContext context) {
    final repo = saveRepo ?? SoloSaveRepository(AtomicFileStore());
    final prefs = settingsStore ?? AppSettingsStore();

    return MaterialApp(
      title: '璀璨宝石：宝可梦',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: HomeScreen(
        saveRepo: repo,
        settingsStore: prefs,
      ),
    );
  }
}
