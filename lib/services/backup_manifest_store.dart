import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../models/backup_manifest_entry.dart';

/// Persistent index of files whose remote upload has been independently
/// verified. Entries are isolated by storage profile as well as device source,
/// content hash and destination path.
abstract interface class BackupManifestWriter {
  Future<void> recordVerified(
    BackupManifestEntry entry, {
    required bool remoteContentVerified,
  });
}

abstract interface class BackupManifestRepository {
  Future<bool> contains({
    required String profileId,
    required String sourceId,
    required String sha256,
    required int sizeBytes,
    required String remotePath,
  });
}

class BackupManifestStore implements BackupManifestRepository, BackupManifestWriter {
  static const _databaseName = 'home_cloud_backup_manifest.db';
  static const _table = 'verified_backups';

  final Database _database;

  BackupManifestStore._(this._database);

  static Future<BackupManifestStore> open({
    String? databasePath,
    DatabaseFactory? factory,
  }) async {
    final resolvedPath = databasePath ?? p.join(
      (await getApplicationSupportDirectory()).path,
      _databaseName,
    );
    final database = await (factory ?? databaseFactory).openDatabase(
      resolvedPath,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, version) async {
          await _createTable(db);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            // Old rows cannot be safely assigned to a storage profile. Preserve
            // them under an empty legacy profile so they never suppress a backup
            // on any real profile; new records are profile-scoped.
            await db.execute('DROP INDEX IF EXISTS backup_manifest_source');
            await db.execute(
              'ALTER TABLE $_table RENAME TO ${_table}_legacy',
            );
            await _createTable(db);
            await db.execute('''
              INSERT INTO $_table
                (profile_id, source_id, sha256, size_bytes, remote_path, verified_at)
              SELECT '', source_id, sha256, size_bytes, remote_path, verified_at
              FROM ${_table}_legacy
            ''');
            await db.execute('DROP TABLE ${_table}_legacy');
          }
        },
      ),
    );
    return BackupManifestStore._(database);
  }

  static Future<void> _createTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE $_table (
        profile_id TEXT NOT NULL,
        source_id TEXT NOT NULL,
        sha256 TEXT NOT NULL,
        size_bytes INTEGER NOT NULL CHECK(size_bytes >= 0),
        remote_path TEXT NOT NULL,
        verified_at TEXT NOT NULL,
        PRIMARY KEY(profile_id, source_id, sha256, remote_path)
      )
    ''');
    await db.execute(
      'CREATE INDEX backup_manifest_profile_source ON $_table(profile_id, source_id)',
    );
  }

  /// Exact match only, scoped to one storage profile.
  Future<bool> contains({
    required String profileId,
    required String sourceId,
    required String sha256,
    required int sizeBytes,
    required String remotePath,
  }) async {
    _validate(profileId, sourceId, sha256, sizeBytes, remotePath);
    final rows = await _database.query(
      _table,
      columns: const ['size_bytes'],
      where: 'profile_id = ? AND source_id = ? AND sha256 = ? AND remote_path = ?',
      whereArgs: [profileId, sourceId, sha256.toLowerCase(), remotePath],
      limit: 1,
    );
    return rows.isNotEmpty && rows.first['size_bytes'] == sizeBytes;
  }

  /// Call only after the remote server has confirmed the new file exists and
  /// its size/hash has been verified. This method never performs remote I/O.
  Future<void> recordVerified(BackupManifestEntry entry, {
    required bool remoteContentVerified,
  }) async {
    _validate(
      entry.profileId,
      entry.sourceId,
      entry.sha256,
      entry.sizeBytes,
      entry.remotePath,
    );
    if (!remoteContentVerified) {
      throw StateError(
        'Нельзя записать файл в индекс до проверки содержимого на сервере.',
      );
    }
    await _database.insert(
      _table,
      {
        ...entry.toMap(),
        'sha256': entry.sha256.toLowerCase(),
        'verified_at': entry.verifiedAt.toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int> count() async =>
      Sqflite.firstIntValue(await _database.rawQuery(
        'SELECT COUNT(*) FROM $_table',
      )) ?? 0;

  Future<void> close() => _database.close();


  static bool _isSafeRemoteFilePath(String value) {
    final path = value.trim();
    final isAbsolute = path.startsWith('/');
    final relativePart = isAbsolute ? path.substring(1) : path;
    final segments = relativePart.split('/');
    return path.isNotEmpty &&
        path == value &&
        !path.contains(String.fromCharCode(92)) &&
        !path.codeUnits.any((unit) => unit < 32 || unit == 127) &&
        relativePart.isNotEmpty &&
        !segments.any((segment) =>
            segment.isEmpty || segment == '.' || segment == '..');
  }

  static void _validate(
    String profileId,
    String sourceId,
    String sha256,
    int sizeBytes,
    String remotePath,
  ) {
    if (profileId.trim().isEmpty ||
        sourceId.trim().isEmpty ||
        !_isSafeRemoteFilePath(remotePath)) {
      throw ArgumentError(
        'Идентификатор профиля, источника и путь назначения обязательны.',
      );
    }
    if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(sha256)) {
      throw ArgumentError('Ожидается SHA-256 в виде 64 шестнадцатеричных символов.');
    }
    if (sizeBytes < 0) {
      throw ArgumentError.value(sizeBytes, 'sizeBytes');
    }
  }
}
