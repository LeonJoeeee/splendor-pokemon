import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'audio/game_audio.dart';
import 'net/room_host.dart';
import 'state/ai_pace_prefs.dart';
import 'state/storage.dart';
import 'ui/animations/table_fx_overlay.dart';
import 'ui/layout_metrics.dart';
import 'ui/pokezero_loader.dart';
import 'ui/screens/home_screen.dart';
import 'ui/theme.dart';

bool _detectTabletDisplay() {
  final views = WidgetsBinding.instance.platformDispatcher.views;
  if (views.isEmpty) return false;
  final v = views.first;
  final dpr = v.devicePixelRatio > 0 ? v.devicePixelRatio : 1.0;
  // Prefer hardware display size (non-zero even on cold start and split-screen),
  // falling back to physicalSize if display size is unavailable.
  final phys = (v.display.size.width > 0 && v.display.size.height > 0)
      ? v.display.size
      : v.physicalSize;
  if (phys.width <= 0 || phys.height <= 0) return false;
  final shortestDp = math.min(phys.width, phys.height) / dpr;
  return shortestDp >= kTabletShortestSideDp;
}

Future<void> _applyOrientationPolicy(bool isTablet) {
  return SystemChrome.setPreferredOrientations(
    isTablet
        ? const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]
        : const [
            DeviceOrientation.portraitUp,
          ],
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('assets/fonts/OFL-FusionPixel.txt');
    yield LicenseEntryWithLineBreaks(<String>['FusionPixel12-zh'], text);
  });
  await _applyOrientationPolicy(_detectTabletDisplay());
  // Non-blocking startup load of native PokeZero neural engine, audio & UI prefs.
  unawaited(PokeZeroFlutterLoader.initFromBundle());
  unawaited(TableFxPrefs.load());
  unawaited(AiPacePrefs.load());
  unawaited(GameAudioManager.instance.init());
  runApp(const SplendorPokemonApp());
}

class SplendorPokemonApp extends StatefulWidget {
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
  State<SplendorPokemonApp> createState() => _SplendorPokemonAppState();
}

class _SplendorPokemonAppState extends State<SplendorPokemonApp>
    with WidgetsBindingObserver {
  bool? _lastIsTablet;
  late final AtomicFileStore _store;
  late final SoloSaveRepository _saveRepo;
  late final AppSettingsStore _settingsStore;
  late final HostCheckpointStore _hostCheckpointStore;

  @override
  void initState() {
    super.initState();
    _store = AtomicFileStore();
    _saveRepo = widget.saveRepo ?? SoloSaveRepository(_store);
    _settingsStore = widget.settingsStore ?? AppSettingsStore();
    _hostCheckpointStore =
        widget.hostCheckpointStore ?? HostCheckpointStore(_store);
    WidgetsBinding.instance.addObserver(this);
    _syncOrientationIfChanged();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    _syncOrientationIfChanged();
  }

  void _syncOrientationIfChanged() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final v = views.first;
    final phys = (v.display.size.width > 0 && v.display.size.height > 0)
        ? v.display.size
        : v.physicalSize;
    if (phys.width <= 0 || phys.height <= 0) return;
    final isTablet = _detectTabletDisplay();
    if (_lastIsTablet != isTablet) {
      _lastIsTablet = isTablet;
      unawaited(_applyOrientationPolicy(isTablet));
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '璀璨宝石：宝可梦',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: HomeScreen(
        saveRepo: _saveRepo,
        settingsStore: _settingsStore,
        hostCheckpointStore: _hostCheckpointStore,
      ),
    );
  }
}
