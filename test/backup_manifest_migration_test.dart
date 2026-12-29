import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/backup_manifest_entry.dart';
import 'package:homecloud15tb/services/backup_manifest_store.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  test('v1 database migrates rows into isolated legacy profile', () async {
    final directory = await Directory.systemTemp.createTemp('homecloud-manifest-');
    final databasePath = '${directory.path}/manifest.db';
    final legacyHash = 'a' * 64;
    final legacyVerifiedAt = DateTime.utc(2026, 12, 1).toIso8601String();

    final legacyDatabase = await databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE verified_backups (
              source_id TEXT NOT NULL,
              sha256 TEXT NOT NULL,
              size_bytes INTEGER NOT NULL CHECK(size_bytes >= 0),
              remote_path TEXT NOT NULL,
              verified_at TEXT NOT NULL,
              PRIMARY KEY(source_id, sha256, remote_path)
            )
          ''');
          await db.execute(
            'CREATE INDEX backup_manifest_source '
            'ON verified_backups(source_id)',
          );
          await db.insert('verified_backups', {
            'source_id': 'device:legacy-photo',
            'sha256': legacyHash,
            'size_bytes': 4096,
            'remote_path': '/Photos/legacy.jpg',
            'verified_at': legacyVerifiedAt,
          });
        },
      ),
    );
    await legacyDatabase.close();

    try {
      final store = await BackupManifestStore.open(
        databasePath: databasePath,
        factory: databaseFactoryFfi,
      );

      // The old record survives, but it is not treated as verified for any
      // real storage profile because its historical profile is unknowable.
      expect(await store.count(), 1);
      expect(
        await store.contains(
          profileId: 'nas-profile-a',
          sourceId: 'device:legacy-photo',
          sha256: legacyHash,
          sizeBytes: 4096,
          remotePath: '/Photos/legacy.jpg',
        ),
        isFalse,
      );

      final currentEntry = BackupManifestEntry(
        profileId: 'nas-profile-a',
        sourceId: 'device:new-photo',
        sha256: 'b' * 64,
        sizeBytes: 8192,
        remotePath: '/Photos/new.jpg',
        verifiedAt: DateTime.utc(2026, 12, 29),
      );
      await store.recordVerified(
        currentEntry,
        remoteContentVerified: true,
      );
      expect(await store.count(), 2);

      for (final unsafePath in [
        '../outside.jpg',
        'Photos/../outside.jpg',
        r'Photos\\outside.jpg',
        'Photos/file.jpg/',
        'Photos//file.jpg',
        '/Photos//file.jpg',
        '//Photos/file.jpg',
        ' Photos/file.jpg ',
        'Photos/file\u0001name.jpg',
      ]) {
        final unsafeEntry = BackupManifestEntry(
          profileId: 'nas-profile-a',
          sourceId: 'device:unsafe-${unsafePath.hashCode}',
          sha256: 'c' * 64,
          sizeBytes: 10,
          remotePath: unsafePath,
          verifiedAt: DateTime.utc(2026, 12, 29),
        );
        await expectLater(
          store.recordVerified(
            unsafeEntry,
            remoteContentVerified: true,
          ),
          throwsArgumentError,
        );
      }
      expect(await store.count(), 2);
      await store.close();

      final reopened = await BackupManifestStore.open(
        databasePath: databasePath,
        factory: databaseFactoryFfi,
      );
      expect(await reopened.count(), 2);
      expect(
        await reopened.contains(
          profileId: 'nas-profile-a',
          sourceId: 'device:new-photo',
          sha256: 'b' * 64,
          sizeBytes: 8192,
          remotePath: '/Photos/new.jpg',
        ),
        isTrue,
      );
      await reopened.close();
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
