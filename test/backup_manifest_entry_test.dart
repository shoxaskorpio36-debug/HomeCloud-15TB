import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/backup_manifest_entry.dart';

void main() {
  test('manifest entry round trips without losing verification metadata', () {
    final entry = BackupManifestEntry(
      profileId: 'nas-profile-a',
      sourceId: 'media:content://photo/123',
      sha256: 'a' * 64,
      sizeBytes: 4096,
      remotePath: '/Photos/photo.jpg',
      verifiedAt: DateTime.utc(2026, 12, 29),
    );

    final restored = BackupManifestEntry.fromMap(entry.toMap());

    expect(restored.profileId, entry.profileId);
    expect(restored.sourceId, entry.sourceId);
    expect(restored.sha256, entry.sha256);
    expect(restored.sizeBytes, entry.sizeBytes);
    expect(restored.remotePath, entry.remotePath);
    expect(restored.verifiedAt, entry.verifiedAt);
  });
}
