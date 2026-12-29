import 'backup_file_hasher.dart';
import 'backup_manifest_store.dart';

enum BackupDecision { alreadyVerified, needsUpload }

class BackupPlanItem {
  final BackupFileFingerprint fingerprint;
  final String remotePath;
  final BackupDecision decision;

  const BackupPlanItem({
    required this.fingerprint,
    required this.remotePath,
    required this.decision,
  });

  bool get needsUpload => decision == BackupDecision.needsUpload;
}

/// Compares streamed local content fingerprints with the persistent manifest.
/// This planner is read-only: it never uploads, overwrites, or mutates remote
/// storage and never marks an item as backed up.
class BackupPlanner {
  final BackupManifestRepository manifest;

  const BackupPlanner({required this.manifest});

  Future<BackupPlanItem> evaluate({
    required String profileId,
    required BackupFileFingerprint fingerprint,
    required String remotePath,
  }) async {
    if (profileId.trim().isEmpty) {
      throw ArgumentError.value(profileId, 'profileId', 'Профиль обязателен.');
    }
    if (remotePath.trim().isEmpty) {
      throw ArgumentError.value(remotePath, 'remotePath', 'Путь назначения обязателен.');
    }

    final verified = await manifest.contains(
      profileId: profileId,
      sourceId: fingerprint.sourceId,
      sha256: fingerprint.sha256,
      sizeBytes: fingerprint.sizeBytes,
      remotePath: remotePath,
    );

    return BackupPlanItem(
      fingerprint: fingerprint,
      remotePath: remotePath,
      decision: verified
          ? BackupDecision.alreadyVerified
          : BackupDecision.needsUpload,
    );
  }

  /// Evaluates a batch sequentially to keep database access predictable and
  /// returns only files that still need upload.
  Future<List<BackupPlanItem>> candidates(
    Iterable<BackupPlanItem> items,
  ) async => items.where((item) => item.needsUpload).toList(growable: false);
}
