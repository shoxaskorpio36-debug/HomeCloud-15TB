/// Durable metadata for an app-owned SMB upload staging file.
///
/// This is deliberately only a checkpoint contract: it does not perform SMB
/// writes or claim that a server supports safe offset writes. A resume is
/// allowed only after the caller has independently checked the remote staging
/// length and SHA-256 prefix against this record.
enum UploadResumeDecision {
  resumable,
  invalidCheckpoint,
  profileChanged,
  hostChanged,
  sourceChanged,
  remoteLengthMismatch,
  remotePrefixMismatch,
}

class UploadResumeCheckpoint {
  static const int minimumChunkSize = 64 * 1024;
  static const int maximumChunkSize = 8 * 1024 * 1024;

  final String transferId;
  final String profileId;
  final String hostFingerprint;
  final String shareName;
  final String remoteDirectory;
  final String finalFileName;
  final String stagingFileName;
  final String sourcePath;
  final int sourceSize;
  final int sourceModifiedMicros;
  final String sourceSha256;
  final int confirmedOffset;
  final String confirmedPrefixSha256;
  final int chunkSize;
  final DateTime createdAt;
  final DateTime updatedAt;

  const UploadResumeCheckpoint({
    required this.transferId,
    required this.profileId,
    required this.hostFingerprint,
    required this.shareName,
    required this.remoteDirectory,
    required this.finalFileName,
    required this.stagingFileName,
    required this.sourcePath,
    required this.sourceSize,
    required this.sourceModifiedMicros,
    required this.sourceSha256,
    required this.confirmedOffset,
    required this.confirmedPrefixSha256,
    required this.chunkSize,
    required this.createdAt,
    required this.updatedAt,
  });

  static bool _isSafeRemoteDirectory(String value) {
    if (value.isEmpty || value == '/') return true;
    if (value.contains(String.fromCharCode(92)) ||
        value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
      return false;
    }
    final path = value.startsWith('/') ? value.substring(1) : value;
    if (path.isEmpty || path.endsWith('/')) return false;
    final segments = path.split('/');
    return segments.every((segment) =>
        segment.isNotEmpty && segment != '.' && segment != '..');
  }

  /// The staging name is deterministic, app-owned, and separate from the
  /// user's final filename. It must never be treated as a completed file.
  static String stagingNameFor(String transferId) =>
      '.homecloud-$transferId.uploading';

  bool get hasValidStructure {
    final safeId = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
    final digest = RegExp(r'^[a-f0-9]{64}$');
    final hasControlCharacters = finalFileName.codeUnits.any(
      (unit) => unit < 0x20 || unit == 0x7f,
    );
    final hasUnsafeShareName = shareName.isEmpty ||
        shareName == '.' ||
        shareName == '..' ||
        shareName.contains('/') ||
        shareName.contains(String.fromCharCode(92)) ||
        shareName.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f);
    final hasUnsafeRemoteDirectory = !_isSafeRemoteDirectory(remoteDirectory);
    final safeFinalName = finalFileName.isNotEmpty &&
        finalFileName != '.' &&
        finalFileName != '..' &&
        !finalFileName.contains('/') &&
        !finalFileName.contains(String.fromCharCode(92)) &&
        !hasControlCharacters;
    return safeId.hasMatch(transferId) &&
        profileId.trim().isNotEmpty &&
        hostFingerprint.trim().isNotEmpty &&
        !hasUnsafeShareName &&
        !hasUnsafeRemoteDirectory &&
        safeFinalName &&
        stagingFileName == stagingNameFor(transferId) &&
        sourcePath.trim().isNotEmpty &&
        sourceSize >= 0 &&
        sourceModifiedMicros >= 0 &&
        digest.hasMatch(sourceSha256) &&
        confirmedOffset >= 0 &&
        confirmedOffset <= sourceSize &&
        digest.hasMatch(confirmedPrefixSha256) &&
        chunkSize >= minimumChunkSize &&
        chunkSize <= maximumChunkSize &&
        !updatedAt.isBefore(createdAt);
  }

  UploadResumeDecision evaluate({
    required String currentProfileId,
    required String currentHostFingerprint,
    required String currentSourcePath,
    required int currentSourceSize,
    required int currentSourceModifiedMicros,
    required String currentSourceSha256,
    required int remoteStagingLength,
    required String remotePrefixSha256,
  }) {
    if (!hasValidStructure) return UploadResumeDecision.invalidCheckpoint;
    if (currentProfileId != profileId) {
      return UploadResumeDecision.profileChanged;
    }
    if (currentHostFingerprint != hostFingerprint) {
      return UploadResumeDecision.hostChanged;
    }
    if (currentSourcePath != sourcePath ||
        currentSourceSize != sourceSize ||
        currentSourceModifiedMicros != sourceModifiedMicros ||
        currentSourceSha256 != sourceSha256) {
      return UploadResumeDecision.sourceChanged;
    }
    if (remoteStagingLength != confirmedOffset) {
      return UploadResumeDecision.remoteLengthMismatch;
    }
    if (remotePrefixSha256 != confirmedPrefixSha256) {
      return UploadResumeDecision.remotePrefixMismatch;
    }
    return UploadResumeDecision.resumable;
  }

  Map<String, Object?> toMap() => {
    'transferId': transferId,
    'profileId': profileId,
    'hostFingerprint': hostFingerprint,
    'shareName': shareName,
    'remoteDirectory': remoteDirectory,
    'finalFileName': finalFileName,
    'stagingFileName': stagingFileName,
    'sourcePath': sourcePath,
    'sourceSize': sourceSize,
    'sourceModifiedMicros': sourceModifiedMicros,
    'sourceSha256': sourceSha256,
    'confirmedOffset': confirmedOffset,
    'confirmedPrefixSha256': confirmedPrefixSha256,
    'chunkSize': chunkSize,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory UploadResumeCheckpoint.fromMap(Map<String, Object?> map) {
    try {
      final checkpoint = UploadResumeCheckpoint(
        transferId: map['transferId'] as String,
        profileId: map['profileId'] as String,
        hostFingerprint: map['hostFingerprint'] as String,
        shareName: map['shareName'] as String,
        remoteDirectory: map['remoteDirectory'] as String,
        finalFileName: map['finalFileName'] as String,
        stagingFileName: map['stagingFileName'] as String,
        sourcePath: map['sourcePath'] as String,
        sourceSize: (map['sourceSize'] as num).toInt(),
        sourceModifiedMicros:
            (map['sourceModifiedMicros'] as num).toInt(),
        sourceSha256: map['sourceSha256'] as String,
        confirmedOffset: (map['confirmedOffset'] as num).toInt(),
        confirmedPrefixSha256: map['confirmedPrefixSha256'] as String,
        chunkSize: (map['chunkSize'] as num).toInt(),
        createdAt: DateTime.parse(map['createdAt'] as String),
        updatedAt: DateTime.parse(map['updatedAt'] as String),
      );
      if (!checkpoint.hasValidStructure) {
        throw const FormatException('Некорректная контрольная точка загрузки.');
      }
      return checkpoint;
    } on TypeError catch (_) {
      throw const FormatException('Повреждённая контрольная точка загрузки.');
    } on FormatException {
      rethrow;
    }
  }
}
