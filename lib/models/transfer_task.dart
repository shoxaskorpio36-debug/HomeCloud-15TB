enum TransferKind { upload, download, backupPhoto, backupVideo, backupDocument }
/// Manual transfers always outrank background automatic backups.
enum TransferPriority { manual, automatic }
enum TransferStatus { queued, running, paused, retrying, completed, failed, skipped }

class TransferTask {
  final String id;
  final String profileId;
  final String sourcePath;
  final String remotePath;
  final String fileName;
  /// Stable source identifier and content fingerprint for backup tasks.
  final String? sourceId;
  final String? sha256;
  final TransferKind kind;
  final TransferPriority priority;
  final TransferStatus status;
  final int totalBytes;
  final int transferredBytes;
  final int attempts;
  final int maxAttempts;
  final String? error;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? completedAt;

  const TransferTask({
    required this.id,
    required this.profileId,
    required this.sourcePath,
    required this.remotePath,
    required this.fileName,
    this.sourceId,
    this.sha256,
    required this.kind,
    this.priority = TransferPriority.manual,
    required this.status,
    required this.totalBytes,
    this.transferredBytes = 0,
    this.attempts = 0,
    this.maxAttempts = 3,
    this.error,
    required this.createdAt,
    required this.updatedAt,
    this.completedAt,
  });

  double get progress => totalBytes <= 0
      ? (status == TransferStatus.completed ? 1.0 : 0.0)
      : (transferredBytes / totalBytes).clamp(0.0, 1.0).toDouble();

  bool get isTerminal => status == TransferStatus.completed ||
      status == TransferStatus.failed || status == TransferStatus.skipped;

  TransferTask copyWith({
    TransferStatus? status,
    int? transferredBytes,
    int? attempts,
    String? error,
    bool clearError = false,
    DateTime? updatedAt,
    DateTime? completedAt,
    bool clearCompletedAt = false,
  }) => TransferTask(
    id: id,
    profileId: profileId,
    sourcePath: sourcePath,
    remotePath: remotePath,
    fileName: fileName,
    sourceId: sourceId,
    sha256: sha256,
    kind: kind,
    priority: priority,
    status: status ?? this.status,
    totalBytes: totalBytes,
    transferredBytes: transferredBytes ?? this.transferredBytes,
    attempts: attempts ?? this.attempts,
    maxAttempts: maxAttempts,
    error: clearError ? null : (error ?? this.error),
    createdAt: createdAt,
    updatedAt: updatedAt ?? DateTime.now(),
    completedAt: clearCompletedAt ? null : (completedAt ?? this.completedAt),
  );

  Map<String, Object?> toJson() => {
    'id': id, 'profileId': profileId, 'sourcePath': sourcePath,
    'remotePath': remotePath, 'fileName': fileName,
    'sourceId': sourceId, 'sha256': sha256, 'kind': kind.name,
    'priority': priority.name, 'status': status.name, 'totalBytes': totalBytes,
    'transferredBytes': transferredBytes, 'attempts': attempts,
    'maxAttempts': maxAttempts, 'error': error,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'completedAt': completedAt?.toIso8601String(),
  };

  factory TransferTask.fromJson(Map<String, Object?> json) => TransferTask(
    id: json['id'] as String,
    profileId: json['profileId'] as String,
    sourcePath: json['sourcePath'] as String,
    remotePath: json['remotePath'] as String,
    fileName: json['fileName'] as String,
    sourceId: json['sourceId'] as String?,
    sha256: json['sha256'] as String?,
    kind: TransferKind.values.byName(json['kind'] as String),
    priority: TransferPriority.values.firstWhere(
      (value) => value.name == json['priority'],
      orElse: () => TransferPriority.manual,
    ),
    status: TransferStatus.values.byName(json['status'] as String),
    totalBytes: (json['totalBytes'] as num).toInt(),
    transferredBytes: (json['transferredBytes'] as num?)?.toInt() ?? 0,
    attempts: (json['attempts'] as num?)?.toInt() ?? 0,
    maxAttempts: (json['maxAttempts'] as num?)?.toInt() ?? 3,
    error: json['error'] as String?,
    createdAt: DateTime.parse(json['createdAt'] as String),
    updatedAt: DateTime.parse(json['updatedAt'] as String),
    completedAt: json['completedAt'] == null
        ? null : DateTime.parse(json['completedAt'] as String),
  );
}
