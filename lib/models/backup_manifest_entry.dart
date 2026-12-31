class BackupManifestEntry {
  final String profileId;
  final String sourceId;
  final String sha256;
  final int sizeBytes;
  final String remotePath;
  final DateTime verifiedAt;

  const BackupManifestEntry({
    required this.profileId,
    required this.sourceId,
    required this.sha256,
    required this.sizeBytes,
    required this.remotePath,
    required this.verifiedAt,
  });

  Map<String, Object?> toMap() => {
    'profile_id': profileId,
    'source_id': sourceId,
    'sha256': sha256,
    'size_bytes': sizeBytes,
    'remote_path': remotePath,
    'verified_at': verifiedAt.toUtc().toIso8601String(),
  };

  factory BackupManifestEntry.fromMap(Map<String, Object?> map) =>
      BackupManifestEntry(
        profileId: map['profile_id']! as String,
        sourceId: map['source_id']! as String,
        sha256: map['sha256']! as String,
        sizeBytes: map['size_bytes']! as int,
        remotePath: map['remote_path']! as String,
        verifiedAt: DateTime.parse(map['verified_at']! as String).toUtc(),
      );
}
