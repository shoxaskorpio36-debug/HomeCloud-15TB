import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/backup_folder_binding.dart';

/// Stores local device-to-existing-remote-folder selections.
/// It does not create, rename, move, or delete anything on the server.
class BackupFolderBindingStore {
  static const _key = 'home_cloud_backup_folder_bindings_v1';
  // Shared across store instances so concurrent profile/device saves cannot
  // overwrite each other's read-modify-write snapshots in SharedPreferences.
  static Future<void> _writeTail = Future<void>.value();

  String _bindingKey(String profileId, String deviceId) =>
      '$profileId\n$deviceId';

  Future<BackupFolderBinding?> load({
    required String profileId,
    required String deviceId,
  }) async {
    final all = await _readAll();
    final raw = all[_bindingKey(profileId, deviceId)];
    if (raw == null) return null;
    if (raw is! Map) {
      throw StateError('Повреждена сохранённая привязка папок Home Cloud.');
    }
    try {
      final binding = BackupFolderBinding.fromJson(
        Map<String, Object?>.from(raw),
      );
      if (binding.profileId != profileId || binding.deviceId != deviceId) {
        throw const FormatException('Идентификаторы привязки не совпадают.');
      }
      return binding;
    } on Object catch (error) {
      throw StateError('Не удалось прочитать привязку папок: $error');
    }
  }

  Future<List<BackupFolderBinding>> loadForProfile(String profileId) async {
    final all = await _readAll();
    final result = <BackupFolderBinding>[];
    for (final raw in all.values) {
      if (raw is! Map) {
        throw StateError('Повреждён список привязок папок Home Cloud.');
      }
      try {
        final binding = BackupFolderBinding.fromJson(
          Map<String, Object?>.from(raw),
        );
        if (binding.profileId == profileId) result.add(binding);
      } on Object catch (error) {
        throw StateError('Не удалось прочитать привязки папок: $error');
      }
    }
    return result;
  }

  Future<void> save(BackupFolderBinding binding) {
    final operation = _writeTail.then((_) async {
      final all = await _readAll();
      all[_bindingKey(binding.profileId, binding.deviceId)] =
          binding.toJson();
      final prefs = await SharedPreferences.getInstance();
      final ok = await prefs.setString(_key, jsonEncode(all));
      if (!ok) {
        throw StateError('Не удалось сохранить привязку папок.');
      }
    });
    _writeTail = operation.catchError((Object _) {});
    return operation;
  }

  Future<Map<String, Object?>> _readAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return <String, Object?>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('Ожидался объект привязок.');
      }
      return Map<String, Object?>.from(decoded);
    } on Object catch (error) {
      throw StateError('Список привязок повреждён; сохранённые данные не изменены: $error');
    }
  }
}
