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

    test('identifies directories', () {
      const entry = RemoteFileEntry(
        name: 'Photos',
        path: 'Photos',
        isDirectory: true,
      );
      expect(entry.isFile, isFalse);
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

    test('rejects unsafe child names', () {
      expect(() => RemotePath.child('Photos', '../photo.jpg'), throwsArgumentError);
      expect(() => RemotePath.child('Photos', 'folder/photo.jpg'), throwsArgumentError);
      expect(() => RemotePath.child('Photos', ''), throwsArgumentError);
    });
  });
}
