import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/remote_file_entry.dart';

/// Disposable cache only. Its directory is isolated from durable app state,
/// downloaded files and transfer partials.
class DisposableCache {
  // Synchronous sequence prevents same-isolate writers from sharing a temp path
  // even when they write the same List<int> instance in the same microsecond.
  static int _tempFileSequence = 0;
  Future<void> _listingMutationTail = Future<void>.value();
  Future<void> _thumbnailMutationTail = Future<void>.value();

  Future<T> _serializeMutation<T>(
    Future<void> Function() getTail,
    void Function(Future<void>) setTail,
    Future<T> Function() action,
  ) async {
    final previous = getTail();
    final result = previous.then((_) => action());
    setTail(result.then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    return result;
  }
  DisposableCache({
    required Directory cacheDirectory,
    this.listingTtl = const Duration(minutes: 5),
    this.maxListingEntries = 200,
    this.maxThumbnailBytes = 64 * 1024 * 1024,
    DateTime Function()? clock,
  }) : _root = cacheDirectory,
       _clock = clock ?? DateTime.now {
    if (listingTtl.isNegative || maxListingEntries < 1 || maxThumbnailBytes < 0) {
      throw ArgumentError('Invalid disposable cache limits.');
    }
  }

  final Directory _root;
  final Duration listingTtl;
  /// Hard cap prevents old directory snapshots accumulating indefinitely.
  final int maxListingEntries;
  final int maxThumbnailBytes;
  final DateTime Function() _clock;

  Directory get _listings => Directory(p.join(_root.path, 'listings'));
  Directory get _thumbnails => Directory(p.join(_root.path, 'thumbnails'));

  Future<void> initialize() async {
    await _listings.create(recursive: true);
    await _thumbnails.create(recursive: true);
  }

  String _key(String value) => sha256.convert(utf8.encode(value)).toString();

  Future<void> putListing(
    String key,
    Iterable<RemoteFileEntry> entries,
  ) => _serializeMutation(
    () => _listingMutationTail,
    (tail) => _listingMutationTail = tail,
    () => _putListingUnlocked(key, entries),
  );

  Future<void> _putListingUnlocked(
    String key,
    Iterable<RemoteFileEntry> entries,
  ) async {
    await initialize();
    final payload = <String, Object?>{
      'fetched_at': _clock().toUtc().toIso8601String(),
      'entries': entries.map((entry) => {
        'name': entry.name,
        'path': entry.path,
        'is_directory': entry.isDirectory,
        'size_bytes': entry.sizeBytes,
        'modified_at': entry.modifiedAt?.toUtc().toIso8601String(),
      }).toList(),
    };
    final target = File(p.join(_listings.path, '${_key(key)}.json'));
    await _writeAtomically(target, utf8.encode(jsonEncode(payload)));
    await target.setLastModified(_clock());
    await _trimListings();
  }

  Future<CachedListing?> getListing(String key) async {
    final file = File(p.join(_listings.path, '${_key(key)}.json'));
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final fetchedAt = DateTime.parse(decoded['fetched_at'] as String).toUtc();
      final rawEntries = decoded['entries'] as List<dynamic>;
      final entries = rawEntries.map((raw) {
        final item = raw as Map<String, dynamic>;
        return RemoteFileEntry(
          name: item['name'] as String,
          path: item['path'] as String,
          isDirectory: item['is_directory'] as bool,
          sizeBytes: item['size_bytes'] as int?,
          modifiedAt: item['modified_at'] == null
              ? null
              : DateTime.parse(item['modified_at'] as String),
        );
      }).toList(growable: false);
      // Use one clock sample to avoid inconsistent TTL decisions at a boundary.
      final now = _clock().toUtc();
      await file.setLastModified(now);
      return CachedListing(
        entries: List.unmodifiable(entries),
        fetchedAt: fetchedAt,
        isStale: now.isBefore(fetchedAt) ||
            now.difference(fetchedAt) >= listingTtl,
      );
    } on FormatException {
      await _deleteBestEffort(file);
      return null;
    } on TypeError {
      await _deleteBestEffort(file);
      return null;
    } on FileSystemException {
      // A disposable cache must never make the file manager fail because an
      // entry disappeared, became unreadable, or was replaced by a directory.
      await _deleteBestEffort(file);
      return null;
    }
  }

  Future<void> putThumbnail(String key, List<int> bytes) => _serializeMutation(
    () => _thumbnailMutationTail,
    (tail) => _thumbnailMutationTail = tail,
    () => _putThumbnailUnlocked(key, bytes),
  );

  Future<void> _putThumbnailUnlocked(String key, List<int> bytes) async {
    if (maxThumbnailBytes == 0 || bytes.isEmpty || bytes.length > maxThumbnailBytes) {
      return;
    }
    await initialize();
    final file = File(p.join(_thumbnails.path, _key(key)));
    await _writeAtomically(file, bytes);
    // Use the injected clock consistently for LRU ordering, independent of
    // the filesystem's wall clock or temporary-file creation timestamp.
    await file.setLastModified(_clock());
    await _trimThumbnails();
  }

  Future<List<int>?> getThumbnail(String key) async {
    final file = File(p.join(_thumbnails.path, _key(key)));
    if (!await file.exists()) return null;
    try {
      final length = await file.length();
      if (length == 0 || length > maxThumbnailBytes) {
        await _deleteBestEffort(file);
        return null;
      }
      final bytes = await file.readAsBytes();
      await file.setLastModified(_clock());
      return bytes;
    } on FileSystemException {
      // Thumbnail data is disposable; an I/O race or malformed filesystem
      // entry is a cache miss, not an application-level failure.
      await _deleteBestEffort(file);
      return null;
    }
  }

  Future<void> _deleteBestEffort(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Best effort only: cache cleanup must not mask the original result.
    }
  }

  Future<int> thumbnailBytesUsed() async {
    if (!await _thumbnails.exists()) return 0;
    var total = 0;
    await for (final entity in _thumbnails.list(followLinks: false)) {
      if (entity is File) total += await entity.length();
    }
    return total;
  }

  Future<void> _trimListings() async {
    // Listing snapshots are disposable. Keep a bounded LRU set so browsing
    // many directories cannot grow the cache without limit.
    try {
      final records = <({File file, DateTime touched})>[];
      if (await _listings.exists()) {
        await for (final entity in _listings.list(followLinks: false)) {
          if (entity is! File || !entity.path.endsWith('.json')) continue;
          try {
            records.add((file: entity, touched: await entity.lastModified()));
          } on FileSystemException {
            // A concurrent replacement/eviction may remove this entry.
          }
        }
      }
      records.sort((a, b) => b.touched.compareTo(a.touched));
      for (final record in records.skip(maxListingEntries)) {
        try {
          await record.file.delete();
        } on FileSystemException {
          // Continue evicting other stale entries.
        }
      }
    } on FileSystemException {
      // Cache maintenance must never break directory browsing.
    }
  }

  Future<void> _trimThumbnails() async {
    // Trimming is maintenance, never a reason to fail a thumbnail write.
    try {
      final files = <File>[];
      if (await _thumbnails.exists()) {
        await for (final entity in _thumbnails.list(followLinks: false)) {
          if (entity is File && !entity.path.endsWith('.tmp')) files.add(entity);
        }
      }
      final records = <({File file, DateTime touched, int size})>[];
      for (final file in files) {
        try {
          records.add((
            file: file,
            touched: await file.lastModified(),
            size: await file.length(),
          ));
        } on FileSystemException {
          // A concurrent cache eviction/write can remove an entry mid-scan.
        }
      }
      records.sort((a, b) => a.touched.compareTo(b.touched));
      var total = records.fold<int>(0, (sum, item) => sum + item.size);
      for (final item in records) {
        if (total <= maxThumbnailBytes) break;
        try {
          await item.file.delete();
          total -= item.size;
          if (total < 0) total = 0;
        } on FileSystemException {
          // Keep going; one undeletable cache entry must not block others.
        }
      }
    } on FileSystemException {
      // Cache listing/cleanup is best-effort; callers still keep the new item.
    }
  }

  Future<void> _writeAtomically(File target, List<int> bytes) async {
    await target.parent.create(recursive: true);
    final sequence = _tempFileSequence++;
    final temp = File(
      '${target.path}.${pid}.${DateTime.now().microsecondsSinceEpoch}.$sequence.${identityHashCode(bytes)}.tmp',
    );
    try {
      await temp.writeAsBytes(bytes, flush: true);
      // On Android/Linux rename replaces the target atomically, avoiding a
      // window where readers observe a missing cache entry.
      await temp.rename(target.path);
    } finally {
      // A failed rename (for example, because the target became a directory)
      // must not accumulate abandoned temporary files inside the cache.
      try {
        if (await temp.exists()) await temp.delete();
      } on FileSystemException {
        // Cleanup is best-effort and must not hide the original write error.
      }
    }
  }
}

class CachedListing {
  const CachedListing({
    required this.entries,
    required this.fetchedAt,
    required this.isStale,
  });

  final List<RemoteFileEntry> entries;
  final DateTime fetchedAt;
  final bool isStale;
}
