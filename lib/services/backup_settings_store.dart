import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/backup_settings.dart';

class BackupSettingsStore {
  static const _key = 'home_cloud_backup_settings_v1';

  Future<BackupSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return const BackupSettings();
    try {
      return BackupSettings.fromJson(
        jsonDecode(raw) as Map<String, Object?>,
      );
    } on Object {
      return const BackupSettings();
    }
  }

  Future<void> save(BackupSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(_key, jsonEncode(settings.toJson()));
    if (!ok) throw StateError('Не удалось сохранить настройки резервного копирования.');
  }
}
