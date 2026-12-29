import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/upload_resume_checkpoint.dart';

void main() {
  final created = DateTime.utc(2026, 12, 29);
  const prefix = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const sourceHash = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  UploadResumeCheckpoint makeCheckpoint({
    int offset = 1024,
    String? stagingName,
    String? profileId,
    String? hostFingerprint,
    String remoteDirectory = '/Incoming',
  }) => UploadResumeCheckpoint(
    transferId: 'transfer_123',
    profileId: profileId ?? 'profile-A',
    hostFingerprint: hostFingerprint ?? 'host-pin-A',
    shareName: 'Media',
    remoteDirectory: remoteDirectory,
    finalFileName: 'archive.bin',
    stagingFileName:
        stagingName ?? UploadResumeCheckpoint.stagingNameFor('transfer_123'),
    sourcePath: '/phone/archive.bin',
    sourceSize: 4096,
    sourceModifiedMicros: 123456789,
    sourceSha256: sourceHash,
    confirmedOffset: offset,
    confirmedPrefixSha256: prefix,
    chunkSize: 1024 * 1024,
    createdAt: created,
    updatedAt: created,
  );

  Map<String, Object?> current({
    String profile = 'profile-A',
    String host = 'host-pin-A',
    String path = '/phone/archive.bin',
    int size = 4096,
    int modified = 123456789,
    String hash = sourceHash,
    int remoteLength = 1024,
    String remotePrefix = prefix,
  }) => {
    'currentProfileId': profile,
    'currentHostFingerprint': host,
    'currentSourcePath': path,
    'currentSourceSize': size,
    'currentSourceModifiedMicros': modified,
    'currentSourceSha256': hash,
    'remoteStagingLength': remoteLength,
    'remotePrefixSha256': remotePrefix,
  };

  UploadResumeDecision evaluate(
    UploadResumeCheckpoint checkpoint, [
    Map<String, Object?>? values,
  ]) {
    final v = values ?? current();
    return checkpoint.evaluate(
      currentProfileId: v['currentProfileId']! as String,
      currentHostFingerprint: v['currentHostFingerprint']! as String,
      currentSourcePath: v['currentSourcePath']! as String,
      currentSourceSize: v['currentSourceSize']! as int,
      currentSourceModifiedMicros:
          v['currentSourceModifiedMicros']! as int,
      currentSourceSha256: v['currentSourceSha256']! as String,
      remoteStagingLength: v['remoteStagingLength']! as int,
      remotePrefixSha256: v['remotePrefixSha256']! as String,
    );
  }

  group('UploadResumeCheckpoint', () {
    test('round trips persisted metadata and allows a verified resume', () {
      final checkpoint = makeCheckpoint();
      final restored = UploadResumeCheckpoint.fromMap(checkpoint.toMap());
      expect(restored.hasValidStructure, isTrue);
      expect(restored.stagingFileName,
          '.homecloud-transfer_123.uploading');
      expect(evaluate(restored), UploadResumeDecision.resumable);
    });

    test('rejects a checkpoint from another profile or pinned host', () {
      expect(evaluate(makeCheckpoint(), current(profile: 'profile-B')),
          UploadResumeDecision.profileChanged);
      expect(evaluate(makeCheckpoint(), current(host: 'host-pin-B')),
          UploadResumeDecision.hostChanged);
    });

    test('rejects changed source even when size is unchanged', () {
      expect(evaluate(makeCheckpoint(), current(modified: 123456790)),
          UploadResumeDecision.sourceChanged);
      expect(evaluate(makeCheckpoint(), current(hash: 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc')),
          UploadResumeDecision.sourceChanged);
    });

    test('requires exact remote staging length and prefix digest', () {
      expect(evaluate(makeCheckpoint(), current(remoteLength: 1023)),
          UploadResumeDecision.remoteLengthMismatch);
      expect(evaluate(makeCheckpoint(), current(remotePrefix: 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd')),
          UploadResumeDecision.remotePrefixMismatch);
    });

    test('rejects a staging path that is not app-owned', () {
      expect(
        makeCheckpoint(stagingName: 'archive.bin').hasValidStructure,
        isFalse,
      );
    });

    test('rejects path traversal in the final filename', () {
      final checkpoint = makeCheckpoint();
      final invalid = UploadResumeCheckpoint(
        transferId: checkpoint.transferId,
        profileId: checkpoint.profileId,
        hostFingerprint: checkpoint.hostFingerprint,
        shareName: checkpoint.shareName,
        remoteDirectory: checkpoint.remoteDirectory,
        finalFileName: '../archive.bin',
        stagingFileName: checkpoint.stagingFileName,
        sourcePath: checkpoint.sourcePath,
        sourceSize: checkpoint.sourceSize,
        sourceModifiedMicros: checkpoint.sourceModifiedMicros,
        sourceSha256: checkpoint.sourceSha256,
        confirmedOffset: checkpoint.confirmedOffset,
        confirmedPrefixSha256: checkpoint.confirmedPrefixSha256,
        chunkSize: checkpoint.chunkSize,
        createdAt: checkpoint.createdAt,
        updatedAt: checkpoint.updatedAt,
      );
      expect(invalid.hasValidStructure, isFalse);
    });

    test('rejects traversal segments in the remote directory', () {
      final checkpoint = makeCheckpoint();
      final invalid = UploadResumeCheckpoint(
        transferId: checkpoint.transferId,
        profileId: checkpoint.profileId,
        hostFingerprint: checkpoint.hostFingerprint,
        shareName: checkpoint.shareName,
        remoteDirectory: '/Incoming/../Private',
        finalFileName: checkpoint.finalFileName,
        stagingFileName: checkpoint.stagingFileName,
        sourcePath: checkpoint.sourcePath,
        sourceSize: checkpoint.sourceSize,
        sourceModifiedMicros: checkpoint.sourceModifiedMicros,
        sourceSha256: checkpoint.sourceSha256,
        confirmedOffset: checkpoint.confirmedOffset,
        confirmedPrefixSha256: checkpoint.confirmedPrefixSha256,
        chunkSize: checkpoint.chunkSize,
        createdAt: checkpoint.createdAt,
        updatedAt: checkpoint.updatedAt,
      );
      expect(invalid.hasValidStructure, isFalse);
    });

    test('rejects ambiguous remote directory separators and trailing slash', () {
      for (final path in <String>[
        'Incoming//Archive',
        '/Incoming//Archive',
        'Incoming/',
        '/Incoming/Archive/',
        '//Incoming',
        'Incoming/./Archive',
        'Incoming/../Archive',
      ]) {
        expect(
          makeCheckpoint(remoteDirectory: path).hasValidStructure,
          isFalse,
          reason: 'must reject $path',
        );
      }
    });

    test('allows root and canonical relative or absolute remote directories', () {
      for (final path in <String>['', '/', 'Incoming', '/Incoming/Archive']) {
        expect(
          makeCheckpoint(remoteDirectory: path).hasValidStructure,
          isTrue,
          reason: 'must allow $path',
        );
      }
    });

    test('rejects path separators and control characters in SMB share names', () {
      final checkpoint = makeCheckpoint();
      final invalid = UploadResumeCheckpoint(
        transferId: checkpoint.transferId,
        profileId: checkpoint.profileId,
        hostFingerprint: checkpoint.hostFingerprint,
        shareName: r'..\\OtherShare',
        remoteDirectory: checkpoint.remoteDirectory,
        finalFileName: checkpoint.finalFileName,
        stagingFileName: checkpoint.stagingFileName,
        sourcePath: checkpoint.sourcePath,
        sourceSize: checkpoint.sourceSize,
        sourceModifiedMicros: checkpoint.sourceModifiedMicros,
        sourceSha256: checkpoint.sourceSha256,
        confirmedOffset: checkpoint.confirmedOffset,
        confirmedPrefixSha256: checkpoint.confirmedPrefixSha256,
        chunkSize: checkpoint.chunkSize,
        createdAt: checkpoint.createdAt,
        updatedAt: checkpoint.updatedAt,
      );
      expect(invalid.hasValidStructure, isFalse);
    });

    test('rejects malformed persisted records', () {
      final map = makeCheckpoint().toMap()..['confirmedOffset'] = -1;
      expect(() => UploadResumeCheckpoint.fromMap(map), throwsFormatException);
    });
  });
}
