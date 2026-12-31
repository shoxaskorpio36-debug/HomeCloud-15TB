import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'upload_resume_checkpoint.dart';

/// Persists upload resume metadata only. It never removes remote staging files
/// and never treats a checkpoint as proof that remote bytes are valid.
class UploadResumeCheckpointStore {
  static const storageKey = 'home_cloud_upload_resume_checkpoints_v1';

  // Serialize read-modify-write operations across store instances in this
  // Dart isolate. SharedPreferences has no transactional update primitive.
  static Future<void> _writeTail = Future<void>.value();

  static Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _writeTail.then((_) => operation());
    _writeTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<List<UploadResumeCheckpoint>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return <UploadResumeCheckpoint>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) {
        throw const FormatException('Корень контрольных точек должен быть списком.');
      }
      final result = <UploadResumeCheckpoint>[];
      final ids = <String>{};
      for (var index = 0; index < decoded.length; index++) {
        final item = decoded[index];
        if (item is! Map<String, dynamic>) {
          throw FormatException('Контрольная точка №${index + 1} имеет неверный формат.');
        }
        final checkpoint = UploadResumeCheckpoint.fromMap(item);
        if (!ids.add(checkpoint.transferId)) {
          throw FormatException('Повторяющийся ID передачи: ${checkpoint.transferId}');
        }
        result.add(checkpoint);
      }
      result.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      return result;
    } on Object catch (error) {
      // Preserve corrupt metadata for recovery; never overwrite it as empty.
      throw StateError(
        'Не удалось прочитать контрольные точки загрузок; '
        'сохранённые данные не изменены: $error',
      );
    }
  }

  Future<void> save(List<UploadResumeCheckpoint> checkpoints) =>
      _serialize(() => _saveUnlocked(checkpoints));

  Future<void> _saveUnlocked(List<UploadResumeCheckpoint> checkpoints) async {
    final ids = <String>{};
    for (final checkpoint in checkpoints) {
      if (!checkpoint.hasValidStructure) {
        throw const FormatException('Нельзя сохранить некорректную контрольную точку.');
      }
      if (!ids.add(checkpoint.transferId)) {
        throw FormatException('Повторяющийся ID передачи: ${checkpoint.transferId}');
      }
    }
    final prefs = await SharedPreferences.getInstance();
    final payload = jsonEncode(checkpoints.map((item) => item.toMap()).toList());
    final saved = await prefs.setString(storageKey, payload);
    if (!saved) throw StateError('Не удалось сохранить контрольные точки загрузок.');
  }

  Future<void> upsert(UploadResumeCheckpoint checkpoint) => _serialize(() async {
    if (!checkpoint.hasValidStructure) {
      throw const FormatException('Некорректная контрольная точка загрузки.');
    }
    final items = await load();
    final index = items.indexWhere((item) => item.transferId == checkpoint.transferId);
    if (index < 0) {
      items.add(checkpoint);
    } else {
      final previous = items[index];
      final identityChanged = previous.profileId != checkpoint.profileId ||
          previous.hostFingerprint != checkpoint.hostFingerprint ||
          previous.shareName != checkpoint.shareName ||
          previous.remoteDirectory != checkpoint.remoteDirectory ||
          previous.finalFileName != checkpoint.finalFileName ||
          previous.stagingFileName != checkpoint.stagingFileName ||
          previous.sourcePath != checkpoint.sourcePath ||
          previous.sourceSize != checkpoint.sourceSize ||
          previous.sourceModifiedMicros != checkpoint.sourceModifiedMicros ||
          previous.sourceSha256 != checkpoint.sourceSha256 ||
          previous.chunkSize != checkpoint.chunkSize ||
          previous.createdAt != checkpoint.createdAt;
      if (identityChanged) {
        throw StateError(
          'Нельзя изменить идентичность существующей контрольной точки загрузки.',
        );
      }
      if (checkpoint.confirmedOffset < previous.confirmedOffset) {
        throw StateError('Подтверждённый прогресс загрузки не может уменьшаться.');
      }
      if (checkpoint.confirmedOffset == previous.confirmedOffset &&
          checkpoint.confirmedPrefixSha256 != previous.confirmedPrefixSha256) {
        throw StateError(
          'Хеш подтверждённого префикса не может измениться без продвижения смещения.',
        );
      }
      if (checkpoint.updatedAt.isBefore(previous.updatedAt)) {
        throw StateError('Время обновления контрольной точки не может уменьшаться.');
      }
      items[index] = checkpoint;
    }
    await _saveUnlocked(items);
  });

  Future<void> removeCheckpoint(String transferId) => _serialize(() async {
    final items = await load();
    items.removeWhere((item) => item.transferId == transferId);
    await _saveUnlocked(items);
  });
}
