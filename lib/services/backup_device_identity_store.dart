import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/backup_device_identity.dart';

/// Persists one stable identity per Home Cloud installation.
/// A corrupt saved identity fails closed: silently generating a new ID could
/// bind the same phone to a second remote backup directory.
class BackupDeviceIdentityStore {
  static const _key = 'home_cloud_backup_device_identity_v1';

  Future<BackupDeviceIdentity>? _pendingLoad;

  Future<BackupDeviceIdentity> loadOrCreate({
    String defaultName = 'Android device',
  }) {
    return _pendingLoad ??= _loadOrCreate(defaultName: defaultName);
  }

  Future<BackupDeviceIdentity> _loadOrCreate({
    required String defaultName,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw != null) {
      try {
        return BackupDeviceIdentity.decode(raw);
      } on Object catch (error) {
        throw StateError(
          'Не удалось прочитать сохранённый ID устройства. '
          'Привязка резервных копий не изменена: $error',
        );
      }
    }

    final name = defaultName.trim();
    if (name.isEmpty) {
      throw ArgumentError.value(defaultName, 'defaultName');
    }
    final identity = BackupDeviceIdentity(
      deviceId: _newDeviceId(),
      displayName: name,
    );
    final saved = await prefs.setString(_key, identity.encode());
    if (!saved) {
      throw StateError('Не удалось сохранить ID устройства.');
    }
    return identity;
  }

  /// Renaming changes only the visible label. The stable device ID is retained.
  Future<BackupDeviceIdentity> rename(String displayName) async {
    final name = displayName.trim();
    if (name.isEmpty) {
      throw ArgumentError.value(displayName, 'displayName');
    }
    final current = await loadOrCreate();
    final updated = current.copyWith(displayName: name);
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(_key, updated.encode());
    if (!saved) {
      throw StateError('Не удалось сохранить название устройства.');
    }
    _pendingLoad = Future.value(updated);
    return updated;
  }

  static String _newDeviceId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    final hex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return 'DEV-$hex';
  }
}
