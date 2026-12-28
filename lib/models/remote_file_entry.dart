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
}

/// Validates paths before they are passed to a remote read/upload operation.
/// It never creates, renames, moves, or deletes remote resources.
class RemotePath {
  RemotePath._();

  static String normalizeDirectory(String value) {
    final input = value.trim().replaceAll('\\\\', '/');
    if (input.isEmpty || input == '/') return '';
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
    final safeName = name.trim().replaceAll('\\\\', '/');
    if (safeName.isEmpty || safeName == '.' || safeName == '..' ||
        safeName.contains('/') || safeName.contains('\\\\')) {
      throw ArgumentError.value(name, 'name', 'Недопустимое имя файла или папки.');
    }
    return safeDirectory.isEmpty ? safeName : '$safeDirectory/$safeName';
  }
}
