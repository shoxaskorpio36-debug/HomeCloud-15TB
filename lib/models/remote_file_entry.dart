/// Broad media/document classification used for lightweight file-list icons.
enum RemoteFileKind { image, video, audio, document, archive, other }

/// Read-only description of an item stored on a remote network share.
///
/// This model deliberately exposes metadata only. It has no mutation methods.
class RemoteFileEntry {
  final String name;
  final String path;
  final bool isDirectory;
  final int? sizeBytes;
  final DateTime? modifiedAt;

  const RemoteFileEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.sizeBytes,
    this.modifiedAt,
  });

  bool get isFile => !isDirectory;

  /// Lowercase extension without the leading dot; empty for extensionless files.
  String get extension {
    if (isDirectory) return '';
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  RemoteFileKind get kind {
    if (isDirectory) return RemoteFileKind.other;
    final dot = name.lastIndexOf('.');
    final extension = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
    if (const {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif', 'avif', 'tif', 'tiff'}.contains(extension)) return RemoteFileKind.image;
    if (const {'mp4', 'mkv', 'mov', 'avi', 'webm', 'm4v', '3gp', 'mpeg', 'mpg'}.contains(extension)) return RemoteFileKind.video;
    if (const {'mp3', 'wav', 'flac', 'aac', 'ogg', 'm4a', 'opus', 'wma'}.contains(extension)) return RemoteFileKind.audio;
    if (const {'pdf', 'doc', 'docx', 'odt', 'rtf', 'txt', 'md', 'xls', 'xlsx', 'csv', 'ppt', 'pptx'}.contains(extension)) return RemoteFileKind.document;
    if (const {'zip', '7z', 'rar', 'tar', 'gz', 'bz2', 'xz'} .contains(extension)) return RemoteFileKind.archive;
    return RemoteFileKind.other;
  }

  /// Stable file-manager ordering. Folders always stay first, while unknown
  /// size/date metadata stays last regardless of sort direction.
  static List<RemoteFileEntry> sortForFileManager(
    Iterable<RemoteFileEntry> entries, {
    String mode = 'name',
    bool descending = false,
  }) {
    final sorted = entries.toList();
    int compareNames(RemoteFileEntry a, RemoteFileEntry b) {
      final folded = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return folded != 0 ? folded : a.name.compareTo(b.name);
    }

    sorted.sort((a, b) {
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }

      int comparison;
      switch (mode) {
        case 'size':
          if (a.sizeBytes == null || b.sizeBytes == null) {
            if (a.sizeBytes == null && b.sizeBytes != null) return 1;
            if (a.sizeBytes != null && b.sizeBytes == null) return -1;
            return compareNames(a, b);
          }
          comparison = a.sizeBytes!.compareTo(b.sizeBytes!);
          break;
        case 'date':
          if (a.modifiedAt == null || b.modifiedAt == null) {
            if (a.modifiedAt == null && b.modifiedAt != null) return 1;
            if (a.modifiedAt != null && b.modifiedAt == null) return -1;
            return compareNames(a, b);
          }
          comparison = a.modifiedAt!.compareTo(b.modifiedAt!);
          break;
        case 'type':
          comparison = a.kind.index.compareTo(b.kind.index);
          break;
        case 'extension':
          comparison = a.extension.compareTo(b.extension);
          break;
        default:
          comparison = compareNames(a, b);
      }

      if (comparison != 0) {
        return descending ? -comparison : comparison;
      }
      return compareNames(a, b);
    });
    return List<RemoteFileEntry>.unmodifiable(sorted);
  }

  /// Hides dot-prefixed entries by default, matching common Unix file-manager
  /// behavior. The returned list is immutable and source order is preserved.
  static List<RemoteFileEntry> filterHidden(
    Iterable<RemoteFileEntry> entries, {
    bool showHidden = false,
  }) {
    final visible = showHidden
        ? entries.toList()
        : entries.where((entry) => !entry.name.startsWith('.')).toList();
    return List<RemoteFileEntry>.unmodifiable(visible);
  }

  /// Backward-compatible default ordering for cache snapshots.
  static List<RemoteFileEntry> sortForDisplay(
    Iterable<RemoteFileEntry> entries,
  ) => sortForFileManager(entries);
}

/// Aggregate metadata for the currently visible directory entries.
class RemoteDirectorySummary {
  final int fileCount;
  final int directoryCount;
  final int knownSizeBytes;
  final int filesWithUnknownSize;

  const RemoteDirectorySummary({
    required this.fileCount,
    required this.directoryCount,
    required this.knownSizeBytes,
    required this.filesWithUnknownSize,
  });

  factory RemoteDirectorySummary.fromEntries(
    Iterable<RemoteFileEntry> entries,
  ) {
    var files = 0;
    var directories = 0;
    var knownBytes = 0;
    var unknownSizes = 0;
    for (final entry in entries) {
      if (entry.isDirectory) {
        directories++;
      } else {
        files++;
        final size = entry.sizeBytes;
        if (size == null) {
          unknownSizes++;
        } else if (size >= 0) {
          knownBytes += size;
        } else {
          unknownSizes++;
        }
      }
    }
    return RemoteDirectorySummary(
      fileCount: files,
      directoryCount: directories,
      knownSizeBytes: knownBytes,
      filesWithUnknownSize: unknownSizes,
    );
  }
}

/// Validates paths before they are passed to a remote read/upload operation.
/// It never creates, renames, moves, or deletes remote resources.
class RemotePath {
  RemotePath._();

  static String normalizeDirectory(String value) {
    final input = value.replaceAll('\\', '/');
    if (input.isEmpty || input == '/') return '';
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(input)) {
      throw ArgumentError.value(value, 'path', 'Путь содержит недопустимый нулевой символ.');
    }
    if (input.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(input)) {
      throw ArgumentError.value(value, 'path', 'Путь должен быть относительным.');
    }
    final parts = input.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.any((part) => part == '.' || part == '..')) {
      throw ArgumentError.value(value, 'path', 'Переход за пределы сетевой папки запрещён.');
    }
    return parts.join('/');
  }

  static String child(String directory, String name) {
    final safeDirectory = normalizeDirectory(directory);
    final safeName = name.replaceAll('\\', '/');
    if (safeName.isEmpty || safeName == '.' || safeName == '..' ||
        safeName.contains('/') || RegExp(r'[\x00-\x1F\x7F]').hasMatch(safeName)) {
      throw ArgumentError.value(name, 'name', 'Недопустимое имя файла или папки.');
    }
    return safeDirectory.isEmpty ? safeName : '$safeDirectory/$safeName';
  }
}
