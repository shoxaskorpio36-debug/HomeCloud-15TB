import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/backup_manifest_entry.dart';
import '../models/transfer_task.dart';
import 'backup_file_hasher.dart';
import 'backup_manifest_store.dart';
import '../cloud_storage_service.dart';

typedef BackupCloudConnectionResolver = Future<CloudConnection> Function(
  String profileId,
);

/// Uploads a new remote file and returns only after the remote content has
/// been independently verified by the storage adapter.
abstract interface class BackupUploadGateway {
  Future<void> uploadAndVerify({
    required TransferTask task,
    required void Function(int sentBytes, int totalBytes) onProgress,
  });
}

/// Production adapter. CloudStorageService currently enables this safe,
/// non-overwriting and SHA-256-verified path for SMB files up to 1 MiB.
class CloudStorageBackupUploadGateway implements BackupUploadGateway {
  final CloudStorageService storage;
  final BackupCloudConnectionResolver resolveConnection;

  const CloudStorageBackupUploadGateway({
    required this.storage,
    required this.resolveConnection,
  });

  @override
  Future<void> uploadAndVerify({
    required TransferTask task,
    required void Function(int sentBytes, int totalBytes) onProgress,
  }) async {
    _validateRemotePath(task.remotePath);
    if (p.posix.basename(task.remotePath) != task.fileName) {
      throw ArgumentError('Имя файла не совпадает с путём назначения задачи.');
    }

    final connection = await resolveConnection(task.profileId);
    final directory = p.posix.dirname(task.remotePath);
    await storage.uploadNewFile(
      connection,
      localFile: File(task.sourcePath),
      remoteFileName: task.fileName,
      remoteDirectory: directory == '.' ? '' : directory,
      onProgress: onProgress,
    );
  }

  static void _validateRemotePath(String value) {
    final path = value.trim();
    final segments = path.split('/');
    if (path.isEmpty ||
        path != value ||
        path.startsWith('/') ||
        path.contains(String.fromCharCode(92)) ||
        path.codeUnits.any((unit) => unit < 32 || unit == 127) ||
        segments.any((part) =>
            part.isEmpty || part == '.' || part == '..')) {
      throw ArgumentError('Некорректный удалённый путь резервной копии.');
    }
  }
}

/// Executes one queued backup task. A manifest entry is written only after
/// the gateway confirms remote SHA-256 and a second local fingerprint check
/// confirms that the source did not change during upload.
class BackupTransferExecutor {
  final BackupFileHasher hasher;
  final BackupUploadGateway gateway;
  final BackupManifestWriter manifest;
  final DateTime Function() clock;

  BackupTransferExecutor({
    required this.gateway,
    required this.manifest,
    BackupFileHasher? hasher,
    DateTime Function()? clock,
  })  : hasher = hasher ?? BackupFileHasher(),
        clock = clock ?? DateTime.now;

  Future<void> execute(
    TransferTask task,
    Future<void> Function(int transferredBytes) reportProgress,
  ) async {
    if (task.kind != TransferKind.backupPhoto &&
        task.kind != TransferKind.backupVideo &&
        task.kind != TransferKind.backupDocument) {
      throw ArgumentError('Исполнитель принимает только задачи резервного копирования.');
    }

    final sourceId = task.sourceId;
    final expectedHash = task.sha256;
    if (sourceId == null ||
        sourceId.trim().isEmpty ||
        expectedHash == null ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(expectedHash)) {
      throw StateError('В задаче отсутствует корректный отпечаток исходного файла.');
    }
    if (task.profileId.trim().isEmpty || task.totalBytes < 0) {
      throw ArgumentError('Некорректный профиль или размер задачи.');
    }

    final file = File(task.sourcePath);
    final before = await hasher.fingerprint(sourceId: sourceId, file: file);
    _verifyFingerprint(task, before.sha256, before.sizeBytes, expectedHash);

    var lastReported = task.transferredBytes;
    Future<void> progressTail = Future<void>.value();

    void onProgress(int sentBytes, int totalBytes) {
      if (sentBytes < 0 ||
          sentBytes > task.totalBytes ||
          (totalBytes > 0 && totalBytes != task.totalBytes)) {
        throw StateError('Сервер сообщил некорректный прогресс загрузки.');
      }
      // Queue progress is monotonic. A retried non-resumable upload may start
      // its callback at zero; never roll back the already persisted counter.
      if (sentBytes <= lastReported) return;
      lastReported = sentBytes;
      progressTail = progressTail.then((_) => reportProgress(sentBytes));
    }

    await gateway.uploadAndVerify(task: task, onProgress: onProgress);
    await progressTail;

    final after = await hasher.fingerprint(sourceId: sourceId, file: file);
    _verifyFingerprint(task, after.sha256, after.sizeBytes, expectedHash);

    if (lastReported < task.totalBytes) {
      await reportProgress(task.totalBytes);
    }

    await manifest.recordVerified(
      BackupManifestEntry(
        profileId: task.profileId,
        sourceId: sourceId,
        sha256: expectedHash.toLowerCase(),
        sizeBytes: task.totalBytes,
        remotePath: task.remotePath,
        verifiedAt: clock().toUtc(),
      ),
      remoteContentVerified: true,
    );
  }

  void _verifyFingerprint(
    TransferTask task,
    String actualHash,
    int actualSize,
    String expectedHash,
  ) {
    if (actualSize != task.totalBytes ||
        actualHash.toLowerCase() != expectedHash.toLowerCase()) {
      throw StateError(
        'Исходный файл изменился после постановки в очередь. '
        'Резервная копия не принята и не записана в индекс.',
      );
    }
  }
}
