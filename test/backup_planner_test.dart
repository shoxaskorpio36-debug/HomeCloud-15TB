import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/backup_file_hasher.dart';
import 'package:homecloud15tb/services/backup_manifest_store.dart';
import 'package:homecloud15tb/services/backup_planner.dart';

class _MemoryManifest implements BackupManifestRepository {
  final Set<String> verified = <String>{};

  String _key(String profileId, String sourceId, String hash, int size, String path) =>
      '$profileId|$sourceId|$hash|$size|$path';

  void add(String profileId, String sourceId, String hash, int size, String path) {
    verified.add(_key(profileId, sourceId, hash, size, path));
  }

  @override
  Future<bool> contains({
    required String profileId,
    required String sourceId,
    required String sha256,
    required int sizeBytes,
    required String remotePath,
  }) async => verified.contains(
    _key(profileId, sourceId, sha256.toLowerCase(), sizeBytes, remotePath),
  );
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
    manifest.add('nas-a', 'photo:123', 'a' * 64, 120, '/Photos/photo.jpg');

    final exact = await planner.evaluate(
      profileId: 'nas-a',
      fingerprint: fingerprint,
      remotePath: '/Photos/photo.jpg',
    );
    final differentDestination = await planner.evaluate(
      profileId: 'nas-a',
      fingerprint: fingerprint,
      remotePath: '/Archive/photo.jpg',
    );

    expect(exact.decision, BackupDecision.alreadyVerified);
    expect(differentDestination.decision, BackupDecision.needsUpload);
  });

  test('same device content on another storage profile is not considered backed up', () async {
    final manifest = _MemoryManifest();
    final planner = BackupPlanner(manifest: manifest);
    final fingerprint = BackupFileFingerprint(
      sourceId: 'photo:123',
      localPath: '/local/photo.jpg',
      sha256: 'a' * 64,
      sizeBytes: 120,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    manifest.add('nas-a', 'photo:123', 'a' * 64, 120, '/Photos/photo.jpg');

    final otherProfile = await planner.evaluate(
      profileId: 'nas-b',
      fingerprint: fingerprint,
      remotePath: '/Photos/photo.jpg',
    );

    expect(otherProfile.decision, BackupDecision.needsUpload);
  });

  test('changed content hash is a new backup candidate', () async {
    final manifest = _MemoryManifest();
    final planner = BackupPlanner(manifest: manifest);
    manifest.add('nas-a', 'photo:123', 'a' * 64, 120, '/Photos/photo.jpg');

    final changed = BackupFileFingerprint(
      sourceId: 'photo:123',
      localPath: '/local/photo.jpg',
      sha256: 'b' * 64,
      sizeBytes: 120,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    final result = await planner.evaluate(
      profileId: 'nas-a',
      fingerprint: changed,
      remotePath: '/Photos/photo.jpg',
    );

    expect(result.needsUpload, isTrue);
  });

  test('rejects empty profile identifier', () async {
    final planner = BackupPlanner(manifest: _MemoryManifest());
    final fingerprint = BackupFileFingerprint(
      sourceId: 'doc:1',
      localPath: '/local/doc.txt',
      sha256: 'c' * 64,
      sizeBytes: 1,
      lastModified: DateTime.utc(2026, 12, 29),
    );

    expect(
      () => planner.evaluate(
        profileId: ' ',
        fingerprint: fingerprint,
        remotePath: '/Docs/doc.txt',
      ),
      throwsArgumentError,
    );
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
      () => planner.evaluate(
        profileId: 'nas-a',
        fingerprint: fingerprint,
        remotePath: ' ',
      ),
      throwsArgumentError,
    );
  });
  test('rejects unsafe remote file paths', () async {
    final planner = BackupPlanner(manifest: _MemoryManifest());
    final fingerprint = BackupFileFingerprint(
      sourceId: 'doc:unsafe',
      localPath: '/local/doc.txt',
      sha256: 'd' * 64,
      sizeBytes: 10,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    for (final path in [
      '../outside.txt',
      'Photos/../outside.txt',
      r'Photos\\outside.txt',
      'Photos/hidden/..',
      'Photos/file.txt/',
      'Photos//file.txt',
      '/Photos//file.txt',
      '//Photos/file.txt',
      ' Photos/file.txt ',
      'Photos/file\nname.txt',
    ]) {
      await expectLater(
        planner.evaluate(
          profileId: 'nas-a',
          fingerprint: fingerprint,
          remotePath: path,
        ),
        throwsArgumentError,
        reason: 'Rejected unsafe destination: $path',
      );
    }
  });

  test('accepts a safe relative or absolute remote file path', () async {
    final planner = BackupPlanner(manifest: _MemoryManifest());
    final fingerprint = BackupFileFingerprint(
      sourceId: 'doc:safe',
      localPath: '/local/doc.txt',
      sha256: 'e' * 64,
      sizeBytes: 10,
      lastModified: DateTime.utc(2026, 12, 29),
    );
    final relative = await planner.evaluate(
      profileId: 'nas-a',
      fingerprint: fingerprint,
      remotePath: 'Documents/report.pdf',
    );
    final absolute = await planner.evaluate(
      profileId: 'nas-a',
      fingerprint: fingerprint,
      remotePath: '/Documents/report.pdf',
    );
    expect(relative.needsUpload, isTrue);
    expect(absolute.needsUpload, isTrue);
  });

}
