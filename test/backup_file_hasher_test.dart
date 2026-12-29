import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/backup_file_hasher.dart';

void main() {
  late Directory directory;
  late BackupFileHasher hasher;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('home_cloud_backup_hash_');
    hasher = BackupFileHasher();
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('streams a file and returns its SHA-256 and exact size', () async {
    final file = File('${directory.path}/sample.txt');
    await file.writeAsString('abc');

    final result = await hasher.fingerprint(sourceId: 'document:sample', file: file);

    expect(result.sourceId, 'document:sample');
    expect(result.sizeBytes, 3);
    expect(result.sha256,
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
  });

  test('detects changed content even when file size stays the same', () async {
    final file = File('${directory.path}/sample.txt');
    await file.writeAsString('first');
    final first = await hasher.fingerprint(sourceId: 'document:sample', file: file);

    await file.writeAsString('other');
    final second = await hasher.fingerprint(sourceId: 'document:sample', file: file);

    expect(second.sizeBytes, first.sizeBytes);
    expect(second.sha256, isNot(first.sha256));
  });

  test('rejects an empty source identifier', () async {
    final file = File('${directory.path}/sample.txt');
    await file.writeAsString('abc');

    expect(
      () => hasher.fingerprint(sourceId: ' ', file: file),
      throwsArgumentError,
    );
  });

  test('rejects a missing file', () async {
    final file = File('${directory.path}/missing.txt');

    expect(
      () => hasher.fingerprint(sourceId: 'document:missing', file: file),
      throwsA(isA<FileSystemException>()),
    );
  });
}
