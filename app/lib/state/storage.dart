// Crash-safe atomic temp-file storage for game saves & checkpoints,
// plus lightweight SharedPreferences store for user preferences.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ai/policy.dart';
import 'game_serialization.dart';

/// Writes JSON files via unique temporary file (flush: true) + atomic rename,
/// serialized per file name so overlapping autosaves never race.
class AtomicFileStore {
  final Future<Directory> Function() _dirProvider;
  final Map<String, Future<void>> _queues = {};
  int _writeSeq = 0;

  AtomicFileStore({Directory? directory})
      : _dirProvider = directory != null
            ? (() async => directory)
            : getApplicationDocumentsDirectory;

  Future<File> _file(String name) async {
    final dir = await _dirProvider();
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}/$name');
  }

  Future<void> _enqueue(String name, Future<void> Function() task) {
    final prev = _queues[name] ?? Future<void>.value();
    final next = prev.catchError((_) {}).then((_) => task());
    _queues[name] = next;
    return next;
  }

  Future<void> writeJson(String name, Map<String, dynamic> data) {
    return _enqueue(name, () async {
      final target = await _file(name);
      final tmp = File('${target.path}.${++_writeSeq}.tmp');
      final bytes = utf8.encode(jsonEncode(data));
      try {
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(target.path);
      } catch (_) {
        if (tmp.existsSync()) {
          try {
            await tmp.delete();
          } catch (_) {}
        }
        rethrow;
      }
    });
  }

  Future<Map<String, dynamic>?> readJson(String name) async {
    await (_queues[name] ?? Future<void>.value()).catchError((_) {});
    try {
      final target = await _file(name);
      if (!target.existsSync()) return null;
      final text = await target.readAsString();
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> delete(String name) {
    return _enqueue(name, () async {
      final target = await _file(name);
      if (target.existsSync()) {
        await target.delete();
      }
      final parent = target.parent;
      if (parent.existsSync()) {
        final prefix = '${target.path}.';
        for (final ent in parent.listSync()) {
          if (ent is File &&
              ent.path.startsWith(prefix) &&
              ent.path.endsWith('.tmp')) {
            try {
              await ent.delete();
            } catch (_) {}
          }
        }
      }
    });
  }
}

class SoloSaveRepository {
  static const _fileName = 'solo_save.json';
  final AtomicFileStore _store;

  SoloSaveRepository(this._store);

  Future<void> save(SoloSaveData data) => _store.writeJson(_fileName, data.toJson());

  Future<SoloSaveData?> load() async {
    final raw = await _store.readJson(_fileName);
    if (raw == null) return null;
    return SoloSaveData.tryFromJson(raw);
  }

  Future<void> clear() => _store.delete(_fileName);
}

class AppSettings {
  final String playerName;
  final bool hapticsEnabled;
  final AiDifficulty defaultDifficulty;
  final String agoraAppId;
  final String updateFeedUrl;
  final String deviceClientId;

  const AppSettings({
    this.playerName = '小智',
    this.hapticsEnabled = true,
    this.defaultDifficulty = AiDifficulty.trainer,
    this.agoraAppId = '',
    this.updateFeedUrl = '',
    this.deviceClientId = '',
  });

  AppSettings copyWith({
    String? playerName,
    bool? hapticsEnabled,
    AiDifficulty? defaultDifficulty,
    String? agoraAppId,
    String? updateFeedUrl,
    String? deviceClientId,
  }) =>
      AppSettings(
        playerName: playerName ?? this.playerName,
        hapticsEnabled: hapticsEnabled ?? this.hapticsEnabled,
        defaultDifficulty: defaultDifficulty ?? this.defaultDifficulty,
        agoraAppId: agoraAppId ?? this.agoraAppId,
        updateFeedUrl: updateFeedUrl ?? this.updateFeedUrl,
        deviceClientId: deviceClientId ?? this.deviceClientId,
      );
}

class AppSettingsStore {
  static const _kName = 'pref_player_name';
  static const _kHaptics = 'pref_haptics';
  static const _kDiff = 'pref_ai_difficulty';
  static const _kAgoraAppId = 'pref_agora_app_id';
  static const _kUpdateFeedUrl = 'pref_update_feed_url';
  static const _kClientId = 'pref_device_client_id';

  static const String _buildAgoraAppId =
      String.fromEnvironment('AGORA_APP_ID', defaultValue: '');
  static const String _buildUpdateFeedUrl =
      String.fromEnvironment('APP_UPDATE_URL', defaultValue: '');

  static String get buildUpdateFeedUrl => _buildUpdateFeedUrl;

  static String _generateDeviceClientId() {
    final r = Random.secure();
    return 'dev_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}_${r.nextInt(0xFFFFFF).toRadixString(36)}';
  }

  Future<AppSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedAppId = prefs.getString(_kAgoraAppId) ?? '';
      final savedUpdateUrl = prefs.getString(_kUpdateFeedUrl) ?? '';
      var cid = prefs.getString(_kClientId) ?? '';
      if (cid.isEmpty) {
        cid = _generateDeviceClientId();
        await prefs.setString(_kClientId, cid);
      }
      return AppSettings(
        playerName: prefs.getString(_kName) ?? '小智',
        hapticsEnabled: prefs.getBool(_kHaptics) ?? true,
        defaultDifficulty: AiDifficulty.fromName(prefs.getString(_kDiff)),
        agoraAppId: savedAppId.isNotEmpty ? savedAppId : _buildAgoraAppId,
        updateFeedUrl: savedUpdateUrl.isNotEmpty
            ? savedUpdateUrl
            : _buildUpdateFeedUrl,
        deviceClientId: cid,
      );
    } catch (_) {
      return AppSettings(
        agoraAppId: _buildAgoraAppId,
        updateFeedUrl: _buildUpdateFeedUrl,
        deviceClientId: _generateDeviceClientId(),
      );
    }
  }

  Future<void> save(AppSettings s) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kName, s.playerName);
      await prefs.setBool(_kHaptics, s.hapticsEnabled);
      await prefs.setString(_kDiff, s.defaultDifficulty.name);
      await prefs.setString(_kAgoraAppId, s.agoraAppId);
      await prefs.setString(_kUpdateFeedUrl, s.updateFeedUrl);
      if (s.deviceClientId.isNotEmpty) {
        await prefs.setString(_kClientId, s.deviceClientId);
      }
    } catch (_) {
      // Ignore in headless test environments without platform plugin.
    }
  }
}
