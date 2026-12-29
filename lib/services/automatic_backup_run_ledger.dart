import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

/// Durable conservative counter for automatic backup starts.
///
/// A start is recorded before the worker is launched, so a process crash
/// cannot accidentally allow more than two launches in the same local day.
/// Calls are serialized within this app process.
class AutomaticBackupRunLedger {
  static const _dateKey = 'home_cloud_auto_backup_local_date_v1';
  static const _countKey = 'home_cloud_auto_backup_runs_today_v1';
  static const _lastStartedKey = 'home_cloud_auto_backup_last_started_v1';

  static Future<void> _tail = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  static String _localDateKey(DateTime value) {
    final local = value.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return '${local.year}-$month-$day';
  }

  Future<int> runsStartedToday({DateTime? now}) => _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final dateKey = _localDateKey(now ?? DateTime.now());
        if (prefs.getString(_dateKey) != dateKey) return 0;
        final count = prefs.getInt(_countKey) ?? 0;
        return count < 0 ? 0 : count;
      });

  Future<DateTime?> lastStartedAt() => _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_lastStartedKey);
        if (raw == null) return null;
        try {
          return DateTime.parse(raw).toLocal();
        } on FormatException {
          return null;
        }
      });

  /// Reserves one of the two daily automatic starts. Returns false at the cap.
  /// Persisting the reservation before starting work is intentionally
  /// conservative if the process is killed immediately afterwards.
  Future<bool> recordStart({DateTime? now}) => _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final timestamp = (now ?? DateTime.now()).toLocal();
        final dateKey = _localDateKey(timestamp);
        final storedDate = prefs.getString(_dateKey);
        final storedCount = storedDate == dateKey
            ? (prefs.getInt(_countKey) ?? 0)
            : 0;
        if (storedCount < 0 || storedCount >= 2) return false;

        final nextCount = storedCount + 1;
        final okDate = await prefs.setString(_dateKey, dateKey);
        final okCount = await prefs.setInt(_countKey, nextCount);
        final okLast = await prefs.setString(
          _lastStartedKey,
          timestamp.toIso8601String(),
        );
        if (!okDate || !okCount || !okLast) {
          throw StateError('Не удалось сохранить дневной лимит автоматического резервирования.');
        }
        return true;
      });
}
