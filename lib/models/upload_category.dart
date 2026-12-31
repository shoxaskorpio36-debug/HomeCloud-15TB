enum UploadCategory { photos, videos, documents, other }

class UploadCategoryInfo {
  final UploadCategory category;
  final List<String> folderNames;

  const UploadCategoryInfo(this.category, this.folderNames);
}

class UploadCategoryClassifier {
  UploadCategoryClassifier._();

  static const _photo = {
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'bmp', 'tif', 'tiff',
    'raw', 'dng', 'cr2', 'nef', 'arw', 'orf', 'rw2',
  };
  static const _video = {
    'mp4', 'm4v', 'mov', 'avi', 'mkv', 'webm', '3gp', 'mpeg', 'mpg', 'mts', 'm2ts',
  };
  static const _document = {
    'pdf', 'doc', 'docx', 'odt', 'rtf', 'txt', 'md', 'xls', 'xlsx', 'ods',
    'ppt', 'pptx', 'odp', 'csv',
  };

  static UploadCategoryInfo classify(String fileName) {
    final name = fileName.trim();
    final dot = name.lastIndexOf('.');
    final extension = dot < 0 || dot == name.length - 1
        ? ''
        : name.substring(dot + 1).toLowerCase();
    if (_photo.contains(extension)) {
      return const UploadCategoryInfo(UploadCategory.photos, ['Фото', 'Photos']);
    }
    if (_video.contains(extension)) {
      return const UploadCategoryInfo(UploadCategory.videos, ['Видео', 'Videos']);
    }
    if (_document.contains(extension)) {
      return const UploadCategoryInfo(UploadCategory.documents, ['Документы', 'Documents']);
    }
    return const UploadCategoryInfo(UploadCategory.other, ['Другое', 'Other']);
  }

  /// Resolves only an already-existing top-level directory.
  /// It never creates or modifies remote directories.
  static String? findExistingFolder(
    Iterable<String> existingDirectoryNames,
    UploadCategoryInfo category,
  ) {
    final existing = existingDirectoryNames.toList(growable: false);
    for (final candidate in category.folderNames) {
      for (final name in existing) {
        if (name.toLowerCase() == candidate.toLowerCase()) return name;
      }
    }
    return null;
  }
}
