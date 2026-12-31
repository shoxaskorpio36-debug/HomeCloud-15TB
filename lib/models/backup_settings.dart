enum BackupCategory { photos, videos, documents }

class BackupSettings {
  final bool enabled;
  final bool photosEnabled;
  final bool videosEnabled;
  final bool documentsEnabled;
  final bool wifiOnly;
  final bool notifyOnSuccess;
  final bool notifyOnDisconnect;
  final int intervalHours;
  final String? destinationPath;
  final List<String> sourceTreeUris;
  final DateTime? lastRunAt;

  const BackupSettings({
    this.enabled = false,
    this.photosEnabled = true,
    this.videosEnabled = true,
    this.documentsEnabled = true,
    this.wifiOnly = true,
    this.notifyOnSuccess = true,
    this.notifyOnDisconnect = true,
    this.intervalHours = 24,
    this.destinationPath,
    this.sourceTreeUris = const [],
    this.lastRunAt,
  });

  bool get hasAnyCategory =>
      photosEnabled || videosEnabled || documentsEnabled;

  BackupSettings copyWith({
    bool? enabled,
    bool? photosEnabled,
    bool? videosEnabled,
    bool? documentsEnabled,
    bool? wifiOnly,
    bool? notifyOnSuccess,
    bool? notifyOnDisconnect,
    int? intervalHours,
    String? destinationPath,
    bool clearDestinationPath = false,
    List<String>? sourceTreeUris,
    DateTime? lastRunAt,
  }) => BackupSettings(
    enabled: enabled ?? this.enabled,
    photosEnabled: photosEnabled ?? this.photosEnabled,
    videosEnabled: videosEnabled ?? this.videosEnabled,
    documentsEnabled: documentsEnabled ?? this.documentsEnabled,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    notifyOnSuccess: notifyOnSuccess ?? this.notifyOnSuccess,
    notifyOnDisconnect: notifyOnDisconnect ?? this.notifyOnDisconnect,
    intervalHours: intervalHours ?? this.intervalHours,
    destinationPath: clearDestinationPath
        ? null : (destinationPath ?? this.destinationPath),
    sourceTreeUris: sourceTreeUris ?? this.sourceTreeUris,
    lastRunAt: lastRunAt ?? this.lastRunAt,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'photosEnabled': photosEnabled,
    'videosEnabled': videosEnabled,
    'documentsEnabled': documentsEnabled,
    'wifiOnly': wifiOnly,
    'notifyOnSuccess': notifyOnSuccess,
    'notifyOnDisconnect': notifyOnDisconnect,
    'intervalHours': intervalHours,
    'destinationPath': destinationPath,
    'sourceTreeUris': sourceTreeUris,
    'lastRunAt': lastRunAt?.toIso8601String(),
  };

  factory BackupSettings.fromJson(Map<String, Object?> json) =>
      BackupSettings(
        enabled: json['enabled'] as bool? ?? false,
        photosEnabled: json['photosEnabled'] as bool? ?? true,
        videosEnabled: json['videosEnabled'] as bool? ?? true,
        documentsEnabled: json['documentsEnabled'] as bool? ?? true,
        wifiOnly: json['wifiOnly'] as bool? ?? true,
        notifyOnSuccess: json['notifyOnSuccess'] as bool? ?? true,
        notifyOnDisconnect: json['notifyOnDisconnect'] as bool? ?? true,
        intervalHours: (json['intervalHours'] as num?)?.toInt() ?? 24,
        destinationPath: json['destinationPath'] as String?,
        sourceTreeUris: (json['sourceTreeUris'] as List<dynamic>?)
                ?.whereType<String>().toList() ?? const [],
        lastRunAt: json['lastRunAt'] == null
            ? null : DateTime.parse(json['lastRunAt'] as String),
      );
}
