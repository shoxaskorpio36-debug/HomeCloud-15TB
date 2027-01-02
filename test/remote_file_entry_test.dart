import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/remote_file_entry.dart';

void main() {
  group('RemoteFileEntry', () {
  
  test('classifies common remote file types without reading file content', () {
    RemoteFileEntry entry(String name) => RemoteFileEntry(
      name: name, path: name, isDirectory: false,
    );
    expect(entry('PHOTO.JPEG').kind, RemoteFileKind.image);
    expect(entry('movie.mkv').kind, RemoteFileKind.video);
    expect(entry('voice.ogg').kind, RemoteFileKind.audio);
    expect(entry('report.PDF').kind, RemoteFileKind.document);
    expect(entry('backup.7z').kind, RemoteFileKind.archive);
    expect(entry('unknown.bin').kind, RemoteFileKind.other);
  });

  test('identifies files and keeps metadata', () {
      const entry = RemoteFileEntry(
        name: 'photo.jpg',
        path: 'Photos/photo.jpg',
        isDirectory: false,
        sizeBytes: 1024,
      );
      expect(entry.isFile, isTrue);
      expect(entry.isDirectory, isFalse);
      expect(entry.sizeBytes, 1024);
    });

    test('sorts folders first and names case-insensitively', () {
      const entries = [
        RemoteFileEntry(name: 'zeta.txt', path: 'zeta.txt', isDirectory: false),
        RemoteFileEntry(name: 'beta', path: 'beta', isDirectory: true),
        RemoteFileEntry(name: 'Alpha.txt', path: 'Alpha.txt', isDirectory: false),
        RemoteFileEntry(name: 'alpha', path: 'alpha', isDirectory: true),
      ];

      final sorted = RemoteFileEntry.sortForDisplay(entries);

      expect(sorted.map((entry) => entry.name).toList(),
          ['alpha', 'beta', 'Alpha.txt', 'zeta.txt']);
      expect(() => sorted.add(entries.first), throwsUnsupportedError);
    });

    test('sorts by size with unknown sizes last in both directions', () {
      const entries = [
        RemoteFileEntry(name: 'unknown-b.txt', path: 'unknown-b.txt', isDirectory: false),
        RemoteFileEntry(name: 'large.txt', path: 'large.txt', isDirectory: false, sizeBytes: 900),
        RemoteFileEntry(name: 'folder', path: 'folder', isDirectory: true),
        RemoteFileEntry(name: 'small.txt', path: 'small.txt', isDirectory: false, sizeBytes: 10),
        RemoteFileEntry(name: 'unknown-a.txt', path: 'unknown-a.txt', isDirectory: false),
      ];

      final ascending = RemoteFileEntry.sortForFileManager(entries, mode: 'size');
      final descending = RemoteFileEntry.sortForFileManager(
        entries, mode: 'size', descending: true,
      );

      expect(ascending.map((entry) => entry.name),
          ['folder', 'small.txt', 'large.txt', 'unknown-a.txt', 'unknown-b.txt']);
      expect(descending.map((entry) => entry.name),
          ['folder', 'large.txt', 'small.txt', 'unknown-a.txt', 'unknown-b.txt']);
    });

    test('sorts by modified date with unknown dates last in both directions', () {
      final old = DateTime.utc(2025);
      final recent = DateTime.utc(2026);
      final entries = [
        const RemoteFileEntry(name: 'unknown-b.txt', path: 'unknown-b.txt', isDirectory: false),
        RemoteFileEntry(name: 'recent.txt', path: 'recent.txt', isDirectory: false, modifiedAt: recent),
        RemoteFileEntry(name: 'old.txt', path: 'old.txt', isDirectory: false, modifiedAt: old),
        const RemoteFileEntry(name: 'unknown-a.txt', path: 'unknown-a.txt', isDirectory: false),
      ];

      final ascending = RemoteFileEntry.sortForFileManager(entries, mode: 'date');
      final descending = RemoteFileEntry.sortForFileManager(
        entries, mode: 'date', descending: true,
      );

      expect(ascending.map((entry) => entry.name),
          ['old.txt', 'recent.txt', 'unknown-a.txt', 'unknown-b.txt']);
      expect(descending.map((entry) => entry.name),
          ['recent.txt', 'old.txt', 'unknown-a.txt', 'unknown-b.txt']);
    });

    test('keeps folders first in descending mode and uses names for type ties', () {
      const entries = [
        RemoteFileEntry(name: 'zeta.jpg', path: 'zeta.jpg', isDirectory: false),
        RemoteFileEntry(name: 'Alpha.jpg', path: 'Alpha.jpg', isDirectory: false),
        RemoteFileEntry(name: 'folder-z', path: 'folder-z', isDirectory: true),
        RemoteFileEntry(name: 'folder-a', path: 'folder-a', isDirectory: true),
      ];

      final sorted = RemoteFileEntry.sortForFileManager(
        entries, mode: 'type', descending: true,
      );

      expect(sorted.map((entry) => entry.name),
          ['folder-a', 'folder-z', 'Alpha.jpg', 'zeta.jpg']);
    });

    test('sorts by file extension case-insensitively with folders first', () {
      const entries = [
        RemoteFileEntry(name: 'zeta.TXT', path: 'zeta.TXT', isDirectory: false),
        RemoteFileEntry(name: 'Photos', path: 'Photos', isDirectory: true),
        RemoteFileEntry(name: 'archive.zip', path: 'archive.zip', isDirectory: false),
        RemoteFileEntry(name: 'README', path: 'README', isDirectory: false),
        RemoteFileEntry(name: 'alpha.txt', path: 'alpha.txt', isDirectory: false),
      ];

      final sorted = RemoteFileEntry.sortForFileManager(
        entries, mode: 'extension',
      );
      expect(sorted.map((entry) => entry.name).toList(),
          ['Photos', 'README', 'archive.zip', 'alpha.txt', 'zeta.TXT']);
      expect(RemoteFileEntry(name: '.env', path: '.env', isDirectory: false).extension, '');
      expect(RemoteFileEntry(name: 'README', path: 'README', isDirectory: false).extension, '');
    });

    test('summarizes visible files and folders without inventing unknown sizes', () {
      const entries = [
        RemoteFileEntry(name: 'Photos', path: 'Photos', isDirectory: true),
        RemoteFileEntry(name: 'one.bin', path: 'one.bin', isDirectory: false, sizeBytes: 120),
        RemoteFileEntry(name: 'two.bin', path: 'two.bin', isDirectory: false, sizeBytes: 80),
        RemoteFileEntry(name: 'unknown.bin', path: 'unknown.bin', isDirectory: false),
        RemoteFileEntry(name: 'invalid.bin', path: 'invalid.bin', isDirectory: false, sizeBytes: -1),
      ];
      final summary = RemoteDirectorySummary.fromEntries(entries);
      expect(summary.fileCount, 4);
      expect(summary.directoryCount, 1);
      expect(summary.knownSizeBytes, 200);
      expect(summary.filesWithUnknownSize, 2);
    });

    test('identifies directories', () {
      const entry = RemoteFileEntry(
        name: 'Photos',
        path: 'Photos',
        isDirectory: true,
      );
      expect(entry.isFile, isFalse);
    });
    test('filters dot-prefixed hidden files and folders unless requested', () {
      const entries = [
        RemoteFileEntry(name: '.private', path: '.private', isDirectory: true),
        RemoteFileEntry(name: '.env', path: '.env', isDirectory: false),
        RemoteFileEntry(name: 'Documents', path: 'Documents', isDirectory: true),
        RemoteFileEntry(name: 'report.pdf', path: 'report.pdf', isDirectory: false),
      ];

      final visible = RemoteFileEntry.filterHidden(entries);
      expect(visible.map((entry) => entry.name).toList(),
          ['Documents', 'report.pdf']);
      expect(() => visible.add(entries.first), throwsUnsupportedError);
      expect(RemoteFileEntry.filterHidden(entries, showHidden: true)
          .map((entry) => entry.name).toList(),
          ['.private', '.env', 'Documents', 'report.pdf']);
    });

  });

  group('RemotePath', () {
    test('normalizes relative directory paths', () {
      expect(RemotePath.normalizeDirectory('Photos/2026//'), 'Photos/2026');
      expect(RemotePath.normalizeDirectory('/'), '');
      expect(RemotePath.normalizeDirectory(''), '');
    });

    test('builds safe child paths', () {
      expect(RemotePath.child('Photos/2026', 'new.jpg'), 'Photos/2026/new.jpg');
      expect(RemotePath.child('', 'new.jpg'), 'new.jpg');
    });

    test('rejects absolute paths and traversal', () {
      expect(() => RemotePath.normalizeDirectory('../private'), throwsArgumentError);
      expect(() => RemotePath.normalizeDirectory('Photos/../../private'), throwsArgumentError);
      expect(() => RemotePath.normalizeDirectory('/etc'), throwsArgumentError);
      expect(() => RemotePath.normalizeDirectory('C:/Windows'), throwsArgumentError);
    });

    test('preserves significant leading and trailing spaces in path segments', () {
      expect(RemotePath.normalizeDirectory('  Photos / 2026  '), '  Photos / 2026  ');
      expect(RemotePath.child('Photos', ' photo.jpg '), 'Photos/ photo.jpg ');
      expect(RemotePath.child('', '   '), '   ');
    });

    test('rejects control characters in remote paths and child names', () {
      expect(() => RemotePath.normalizeDirectory('Photos/\t/private'), throwsArgumentError);
      expect(() => RemotePath.normalizeDirectory('Photos/\u007f/private'), throwsArgumentError);
      expect(() => RemotePath.child('Photos', 'bad\nname.jpg'), throwsArgumentError);
      expect(() => RemotePath.child('Photos', 'bad\tname.jpg'), throwsArgumentError);
    });

    test('rejects null bytes in remote paths and child names', () {
      expect(() => RemotePath.normalizeDirectory('Photos/\u0000/private'), throwsArgumentError);
      expect(() => RemotePath.child('Photos', 'photo\u0000.jpg'), throwsArgumentError);
    });

    test('rejects unsafe child names', () {
      expect(() => RemotePath.child('Photos', '../photo.jpg'), throwsArgumentError);
      expect(() => RemotePath.child('Photos', 'folder/photo.jpg'), throwsArgumentError);
      expect(() => RemotePath.child('Photos', ''), throwsArgumentError);
    });
  });
}
