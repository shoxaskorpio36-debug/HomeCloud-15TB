import '../models/backup_settings.dart';

/// Explicit remote folder selection for one device and one storage profile.
///
/// Paths must be selected from existing remote directories by the user.
/// This model never creates or modifies remote folders.
class BackupFolderBinding {
  final String profileId;
  final String deviceId;
  final String deviceRootPath;
  final String photosPath;
  final String videosPath;
  final String documentsPath;
  final String sharedRootPath;
  final String sharedPhotosPath;
  final String sharedVideosPath;
  final String sharedDocumentsPath;

  BackupFolderBinding({
    required this.profileId,
    required this.deviceId,
    required this.deviceRootPath,
    required this.photosPath,
    required this.videosPath,
    required this.documentsPath,
    required this.sharedRootPath,
    required this.sharedPhotosPath,
    required this.sharedVideosPath,
    required this.sharedDocumentsPath,
  }) {
    _validate();
  }

  void _validate() {
    if (profileId.trim().isEmpty) {
      throw ArgumentError.value(profileId, 'profileId', 'Профиль обязателен.');
    }
    if (!RegExp(r'^DEV-[A-F0-9]{32}$').hasMatch(deviceId)) {
      throw ArgumentError.value(deviceId, 'deviceId', 'Некорректный ID устройства.');
    }

    final deviceRoot = _normalizeRemotePath(deviceRootPath, 'deviceRootPath');
    final sharedRoot = _normalizeRemotePath(sharedRootPath, 'sharedRootPath');
    final deviceFolders = [
      _normalizeRemotePath(photosPath, 'photosPath'),
      _normalizeRemotePath(videosPath, 'videosPath'),
      _normalizeRemotePath(documentsPath, 'documentsPath'),
    ];
    final sharedFolders = [
      _normalizeRemotePath(sharedPhotosPath, 'sharedPhotosPath'),
      _normalizeRemotePath(sharedVideosPath, 'sharedVideosPath'),
      _normalizeRemotePath(sharedDocumentsPath, 'sharedDocumentsPath'),
    ];

    if (_normalizedSet(deviceFolders).length != deviceFolders.length ||
        _normalizedSet(sharedFolders).length != sharedFolders.length) {
      throw ArgumentError('Папки категорий должны быть разными.');
    }
    if (_hasOverlappingFolders(deviceFolders) ||
        _hasOverlappingFolders(sharedFolders)) {
      throw ArgumentError(
        'Папки категорий не должны содержать друг друга.',
      );
    }
    if (deviceFolders.any((path) => !_isStrictChild(path, deviceRoot))) {
      throw ArgumentError('Папки устройства должны находиться внутри его собственного раздела.');
    }
    if (sharedFolders.any((path) => !_isStrictChild(path, sharedRoot))) {
      throw ArgumentError('Общие папки должны находиться внутри раздела Shared.');
    }
    if (_isSameOrChild(deviceRoot, sharedRoot) ||
        _isSameOrChild(sharedRoot, deviceRoot)) {
      throw ArgumentError('Разделы Devices и Shared не должны пересекаться.');
    }
  }

  static String _normalizeRemotePath(String value, String field) {
    final path = value.trim();
    if (path.isEmpty || path.contains(String.fromCharCode(92)) ||
        path.codeUnits.any((unit) => unit < 32 || unit == 127)) {
      throw ArgumentError.value(value, field, 'Некорректный путь к папке.');
    }
    final segments = path.split('/');
    final meaningful = segments.where((segment) => segment.isNotEmpty).toList();
    if (meaningful.isEmpty ||
        meaningful.any((segment) => segment == '.' || segment == '..')) {
      throw ArgumentError.value(value, field, 'Путь не должен содержать . или ..');
    }
    return meaningful.join('/');
  }

  static bool _hasOverlappingFolders(List<String> paths) {
    for (var i = 0; i < paths.length; i++) {
      for (var j = i + 1; j < paths.length; j++) {
        if (_isSameOrChild(paths[i], paths[j]) ||
            _isSameOrChild(paths[j], paths[i])) {
          return true;
        }
      }
    }
    return false;
  }

  static Set<String> _normalizedSet(List<String> paths) =>
      paths.map((path) => path.toLowerCase()).toSet();

  // Remote SMB shares are commonly case-insensitive. Use conservative
  // case-insensitive containment checks for every protocol so two configured
  // categories cannot alias the same remote directory on such a server.
  static bool _isStrictChild(String candidate, String parent) {
    final child = candidate.toLowerCase();
    final root = parent.toLowerCase();
    return child.startsWith('$root/') && child.length > root.length + 1;
  }

  static bool _isSameOrChild(String candidate, String parent) {
    final child = candidate.toLowerCase();
    final root = parent.toLowerCase();
    return child == root || child.startsWith('$root/');
  }

  /// Resolves a safe destination inside this device's selected category folder.
  String pathForCategory(BackupCategory category, String fileName) {
    final name = fileName.trim();
    if (name.isEmpty || name == '.' || name == '..' ||
        name.contains('/') || name.contains(String.fromCharCode(92)) ||
        name.codeUnits.any((unit) => unit < 32 || unit == 127)) {
      throw ArgumentError.value(fileName, 'fileName', 'Недопустимое имя файла.');
    }
    final directory = switch (category) {
      BackupCategory.photos => photosPath,
      BackupCategory.videos => videosPath,
      BackupCategory.documents => documentsPath,
    };
    return '$directory/$name';
  }

  Map<String, Object?> toJson() => {
        'profileId': profileId,
        'deviceId': deviceId,
        'deviceRootPath': deviceRootPath,
        'photosPath': photosPath,
        'videosPath': videosPath,
        'documentsPath': documentsPath,
        'sharedRootPath': sharedRootPath,
        'sharedPhotosPath': sharedPhotosPath,
        'sharedVideosPath': sharedVideosPath,
        'sharedDocumentsPath': sharedDocumentsPath,
      };

  factory BackupFolderBinding.fromJson(Map<String, Object?> json) =>
      BackupFolderBinding(
        profileId: json['profileId'] as String,
        deviceId: json['deviceId'] as String,
        deviceRootPath: json['deviceRootPath'] as String,
        photosPath: json['photosPath'] as String,
        videosPath: json['videosPath'] as String,
        documentsPath: json['documentsPath'] as String,
        sharedRootPath: json['sharedRootPath'] as String,
        sharedPhotosPath: json['sharedPhotosPath'] as String,
        sharedVideosPath: json['sharedVideosPath'] as String,
        sharedDocumentsPath: json['sharedDocumentsPath'] as String,
      );
}
