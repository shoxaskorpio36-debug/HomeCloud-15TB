import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/backup_file_hasher.dart';
import 'package:homecloud15tb/services/backup_manifest_store.dart';
import 'package:homecloud15tb/services/backup_planner.dart';

class _MemoryManifest implements BackupManifestRepository {
  final Set<String> verified = <String>{};

  String _key(String sourceId, String hash, int size, String path) =>
      '$sourceId|$hash|$size|$path';

  void add(String sourceId, String hash, int size, String path) {
    verified.add(_key(sourceId, hash, size, path));
  }

  @override
  Future<bool> contains({
    required String sourceId,
    required String sha256,
    required int sizeBytes,
    required String remotePath,
  }) async => verified.contains(_key(sourceId, sha256.toLowerCase(), sizeBytes, remotePath));
}

void main() {
  test('skips only an exact previously verified content and destination', () async {
    final manifest = _MemoryManifest();
    final planner = BackupPlanner(manifest: manifest);
    final fingerprint = BackupFileFingerprint(
      sourceId: 'photo:123',
      localPath: '/local/photo.jpg',
      sha256: 'a' * 64,
      sizeBytes: 120,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    manifest.add('photo:123', 'a' * 64, 120, '/Photos/photo.jpg');

    final exact = await planner.evaluate(
      fingerprint: fingerprint,
      remotePath: '/Photos/photo.jpg',
    );
    final differentDestination = await planner.evaluate(
      fingerprint: fingerprint,
      remotePath: '/Archive/photo.jpg',
    );

    expect(exact.decision, BackupDecision.alreadyVerified);
    expect(differentDestination.decision, BackupDecision.needsUpload);
  });

  test('changed content hash is a new backup candidate', () async {
    final manifest = _MemoryManifest();
    final planner = BackupPlanner(manifest: manifest);
    manifest.add('photo:123', 'a' * 64, 120, '/Photos/photo.jpg');

    final changed = BackupFileFingerprint(
      sourceId: 'photo:123',
      localPath: '/local/photo.jpg',
      sha256: 'b' * 64,
      sizeBytes: 120,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    final result = await planner.evaluate(
      fingerprint: changed,
      remotePath: '/Photos/photo.jpg',
    );

    expect(result.needsUpload, isTrue);
  });

  test('rejects empty remote path', () async {
    final planner = BackupPlanner(manifest: _MemoryManifest());
    final fingerprint = BackupFileFingerprint(
      sourceId: 'doc:1',
      localPath: '/local/doc.txt',
      sha256: 'c' * 64,
      sizeBytes: 1,
      lastModified: DateTime.utc(2026, 12, 29),
    );

    expect(
      () => planner.evaluate(fingerprint: fingerprint, remotePath: ' '),
      throwsArgumentError,
    );
  });
}
