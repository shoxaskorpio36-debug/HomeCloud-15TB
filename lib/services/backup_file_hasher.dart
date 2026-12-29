import 'dart:io';

import 'package:crypto/crypto.dart';

/// Immutable content fingerprint used to decide whether a local source needs
/// another backup. The file is streamed; its bytes are never loaded at once.
class BackupFileFingerprint {
  final String sourceId;
  final String localPath;
  final String sha256;
  final int sizeBytes;
  final DateTime lastModified;

  const BackupFileFingerprint({
    required this.sourceId,
    required this.localPath,
    required this.sha256,
    required this.sizeBytes,
    required this.lastModified,
  });
}

class BackupFileHasher {
  /// Computes SHA-256 incrementally and rejects a file that visibly changes
  /// while it is being read. Callers must still revalidate before upload.
  Future<BackupFileFingerprint> fingerprint({
    required String sourceId,
    required File file,
  }) async {
    if (sourceId.trim().isEmpty) {
      throw ArgumentError.value(sourceId, 'sourceId', 'Не может быть пустым.');
    }
    if (!await file.exists()) {
      throw FileSystemException('Исходный файл не найден.', file.path);
    }

    final before = await file.stat();
    if (before.type != FileSystemEntityType.file) {
      throw FileSystemException('Источник не является обычным файлом.', file.path);
    }

    final digest = await sha256.bind(file.openRead()).first;
    final after = await file.stat();

    if (before.size != after.size ||
        before.modified != after.modified ||
        before.type != after.type) {
      throw StateError('Файл изменился во время вычисления SHA-256; повторите проверку.');
    }

    return BackupFileFingerprint(
      sourceId: sourceId,
      localPath: file.path,
      sha256: digest.toString(),
      sizeBytes: after.size,
      lastModified: after.modified.toUtc(),
    );
  }
}
