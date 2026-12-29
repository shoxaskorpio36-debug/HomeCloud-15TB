import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../models/backup_manifest_entry.dart';

/// Persistent index of files whose remote upload has been independently
/// verified. A source is considered backed up only for the exact content hash,
/// size and destination; names and timestamps are never used as proof.
abstract interface class BackupManifestRepository {
  Future<bool> contains({
    required String sourceId,
    required String sha256,
    required int sizeBytes,
    required String remotePath,
  });
}

class BackupManifestStore implements BackupManifestRepository {
  static const _databaseName = 'home_cloud_backup_manifest.db';
  static const _table = 'verified_backups';

  final Database _database;

  BackupManifestStore._(this._database);

  static Future<BackupManifestStore> open() async {
    final directory = await getApplicationSupportDirectory();
    final database = await openDatabase(
      p.join(directory.path, _databaseName),
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_table (
            source_id TEXT NOT NULL,
            sha256 TEXT NOT NULL,
            size_bytes INTEGER NOT NULL CHECK(size_bytes >= 0),
            remote_path TEXT NOT NULL,
            verified_at TEXT NOT NULL,
            PRIMARY KEY(source_id, sha256, remote_path)
          )
        ''');
        await db.execute(
          'CREATE INDEX backup_manifest_source ON $_table(source_id)',
        );
      },
    );
    return BackupManifestStore._(database);
  }

  /// Exact match only. A changed file hash is a new backup candidate.
  Future<bool> contains({
    required String sourceId,
    required String sha256,
    required int sizeBytes,
    required String remotePath,
  }) async {
    _validate(sourceId, sha256, sizeBytes, remotePath);
    final rows = await _database.query(
      _table,
      columns: const ['size_bytes'],
      where: 'source_id = ? AND sha256 = ? AND remote_path = ?',
      whereArgs: [sourceId, sha256.toLowerCase(), remotePath],
      limit: 1,
    );
    return rows.isNotEmpty && rows.first['size_bytes'] == sizeBytes;
  }

  /// Call only after the remote server has confirmed the new file exists and
  /// its size/hash has been verified. This method never performs remote I/O.
  Future<void> recordVerified(BackupManifestEntry entry, {
    required bool remoteContentVerified,
  }) async {
    _validate(entry.sourceId, entry.sha256, entry.sizeBytes, entry.remotePath);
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

  static void _validate(
    String sourceId,
    String sha256,
    int sizeBytes,
    String remotePath,
  ) {
    if (sourceId.trim().isEmpty || remotePath.trim().isEmpty) {
      throw ArgumentError('Идентификатор источника и путь назначения обязательны.');
    }
    if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(sha256)) {
      throw ArgumentError('Ожидается SHA-256 в виде 64 шестнадцатеричных символов.');
    }
    if (sizeBytes < 0) {
      throw ArgumentError.value(sizeBytes, 'sizeBytes');
    }
  }
}
