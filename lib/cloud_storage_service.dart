import 'dart:convert';
import 'dart:io';
import 'package:dart_smb2/dart_smb2.dart';
import 'package:ftpconnect/ftpconnect.dart';
import 'package:webdav_plus/webdav_plus.dart';
import 'models/remote_file_entry.dart';

enum CloudProtocol { smb, webdav, sftp, ftp, ftps }

class CloudConnection {
  final CloudProtocol protocol;
  final String host;
  final int port;
  final String username;
  final String password;
  final String path;
  final String expectedHostFingerprint;
  const CloudConnection({required this.protocol, required this.host, required this.port, required this.username, required this.password, required this.path, this.expectedHostFingerprint = ''});
}

class StorageCapacity {
  final int totalBytes;
  final int freeBytes;
  final int availableBytes;
  const StorageCapacity({required this.totalBytes, required this.freeBytes, required this.availableBytes});
  int get usedBytes => totalBytes > freeBytes ? totalBytes - freeBytes : 0;
}

class CloudStorageService {
  /// Lists one directory using metadata only. This operation is read-only.
  Future<List<RemoteFileEntry>> listDirectory(
    CloudConnection c, {
    String directory = '',
  }) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    final relativeDirectory = RemotePath.normalizeDirectory(directory);

    switch (c.protocol) {
      case CloudProtocol.smb:
        if (c.path.trim().isEmpty) {
          throw ArgumentError('Для SMB укажите имя общей папки (share)');
        }
        final pool = await Smb2Pool.connect(
          host: c.host.trim(), share: c.path.trim(),
          user: c.username, password: c.password,
        ).timeout(const Duration(seconds: 20));
        try {
          final entries = await pool.listDirectory(relativeDirectory)
              .timeout(const Duration(seconds: 20));
          return entries
              .where((e) => e.name != '.' && e.name != '..')
              .map((e) => RemoteFileEntry(
                    name: e.name,
                    path: RemotePath.child(relativeDirectory, e.name),
                    isDirectory: e.isDirectory,
                    sizeBytes: e.isDirectory ? null : e.size,
                  ))
              .toList(growable: false);
        } finally {
          await pool.disconnect();
        }

      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final baseUrl = scheme + '://' + c.host.trim() + ':' + c.port.toString();
        final root = c.path.trim().replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/+|/+$'), '');
        final client = WebdavClient.withCredentials(
          c.username, c.password,
          baseUrl: baseUrl + '/' + root + '/',
          isPreemptive: false,
        );
        try {
          final resources = await client.list(
            relativeDirectory.isEmpty ? '/' : '/' + relativeDirectory + '/',
          ).timeout(const Duration(seconds: 20));
          return resources
              .where((r) => r.name.isNotEmpty && r.name != '.' && r.name != '..')
              .map((r) => RemoteFileEntry(
                    name: r.name,
                    path: RemotePath.child(relativeDirectory, r.name),
                    isDirectory: r.isDirectory,
                    sizeBytes: r.isDirectory ? null : r.contentLength,
                    modifiedAt: r.modified,
                  ))
              .toList(growable: false);
        } finally {
          client.shutdown();
        }

      case CloudProtocol.sftp:
        String? observedFingerprint;
        final client = SFTPConnect(
          c.host.trim(), port: c.port, user: c.username, pass: c.password,
          showLog: false, timeout: 15,
          onVerifyHostKey: (type, fingerprint) {
            observedFingerprint = utf8.decode(fingerprint).trim();
            return observedFingerprint == c.expectedHostFingerprint.trim() &&
                c.expectedHostFingerprint.trim().isNotEmpty;
          },
        );
        try {
          final connected = await client.connect().timeout(
            const Duration(seconds: 20),
          );
          if (!connected) {
            if (observedFingerprint != null) {
              if (c.expectedHostFingerprint.trim().isEmpty) {
                throw StateError(
                  'Новый ключ SFTP-сервера. SHA256 fingerprint: ' +
                  observedFingerprint! +
                  '. Сверьте его по независимому доверенному каналу. Соединение заблокировано.',
                );
              }
              throw StateError('Ключ SFTP-сервера не совпадает. Соединение заблокировано.');
            }
            throw StateError('SFTP-сервер отклонил соединение.');
          }
          final remoteBase = c.path.trim().isEmpty ? '.' : c.path.trim();
          final remoteDirectory = relativeDirectory.isEmpty
              ? remoteBase
              : remoteBase + '/' + relativeDirectory;
          final entries = await client.listDirectoryContent(remoteDirectory)
              .timeout(const Duration(seconds: 20));
          return entries
              .where((e) => e.name != '.' && e.name != '..' &&
                  e.type != FTPEntryType.link && e.type != FTPEntryType.unknown)
              .map((e) => RemoteFileEntry(
                    name: e.name,
                    path: RemotePath.child(relativeDirectory, e.name),
                    isDirectory: e.type == FTPEntryType.dir,
                    sizeBytes: e.type == FTPEntryType.dir ? null : e.size,
                    modifiedAt: e.modifyTime,
                  ))
              .toList(growable: false);
        } finally {
          await client.disconnect();
        }

      case CloudProtocol.ftp:
      case CloudProtocol.ftps:
        final client = FTPConnect(
          c.host.trim(), port: c.port, user: c.username, pass: c.password,
          showLog: false, timeout: 15,
          securityType: c.protocol == CloudProtocol.ftps
              ? SecurityType.ftps : SecurityType.ftp,
        );
        try {
          await client.connect().timeout(const Duration(seconds: 20));
          final remoteBase = c.path.trim().isEmpty ? '.' : c.path.trim();
          final remoteDirectory = relativeDirectory.isEmpty
              ? remoteBase
              : remoteBase + '/' + relativeDirectory;
          final entries = await client.listDirectoryContent(remoteDirectory)
              .timeout(const Duration(seconds: 20));
          return entries
              .where((e) => e.name != '.' && e.name != '..' &&
                  e.type != FTPEntryType.link && e.type != FTPEntryType.unknown)
              .map((e) => RemoteFileEntry(
                    name: e.name,
                    path: RemotePath.child(relativeDirectory, e.name),
                    isDirectory: e.type == FTPEntryType.dir,
                    sizeBytes: e.type == FTPEntryType.dir ? null : e.size,
                    modifiedAt: e.modifyTime,
                  ))
              .toList(growable: false);
        } finally {
          await client.disconnect();
        }
    }
  }

  /// Downloads one remote file to a new local file. Existing local files are
  /// never overwritten. The remote share is only read; no remote mutation API
  /// is called by this operation.
  Future<int> downloadFile(
    CloudConnection c, {
    required String remoteFilePath,
    required String localDestinationPath,
    int? expectedBytes,
    void Function(int received, int total)? onProgress,
  }) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    final remotePath = RemotePath.normalizeDirectory(remoteFilePath);
    if (remotePath.isEmpty) throw ArgumentError('Выберите файл для скачивания');

    final destination = File(localDestinationPath);
    if (await destination.exists()) {
      throw FileSystemException('Файл с таким именем уже существует. Перезапись запрещена.', localDestinationPath);
    }
    if (!await destination.parent.exists()) {
      throw FileSystemException('Папка для сохранения не существует.', destination.parent.path);
    }

    final temporaryPath = '$localDestinationPath.homecloud-part-${DateTime.now().microsecondsSinceEpoch}';
    final temporary = File(temporaryPath);
    if (await temporary.exists()) {
      throw FileSystemException('Не удалось создать временный файл скачивания.', temporaryPath);
    }

    try {
      switch (c.protocol) {
        case CloudProtocol.smb:
          if (c.path.trim().isEmpty) throw ArgumentError('Для SMB укажите имя общей папки (share)');
          final pool = await Smb2Pool.connect(
            host: c.host.trim(), share: c.path.trim(),
            user: c.username, password: c.password,
          ).timeout(const Duration(seconds: 20));
          try {
            await pool.downloadToFile(
              remotePath, temporaryPath,
              onProgress: (received, total) => onProgress?.call(received, total),
            ).timeout(const Duration(minutes: 30));
          } finally {
            await pool.disconnect();
          }

        case CloudProtocol.webdav:
          final scheme = c.port == 443 ? 'https' : 'http';
          final baseUrl = scheme + '://' + c.host.trim() + ':' + c.port.toString();
          final root = c.path.trim().replaceAll('\\', '/')
              .replaceAll(RegExp(r'^/+|/+
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    switch (c.protocol) {
      case CloudProtocol.smb:
        if (c.path.trim().isEmpty) throw ArgumentError('Для SMB укажите имя общей папки (share)');
        final pool = await Smb2Pool.connect(host: c.host.trim(), share: c.path.trim(), user: c.username, password: c.password).timeout(const Duration(seconds: 20));
        try {
          final stats = await pool.statvfs('').timeout(const Duration(seconds: 20));
          return StorageCapacity(totalBytes: stats.totalSize, freeBytes: stats.freeSize, availableBytes: stats.availableSize);
        } finally {
          await pool.disconnect();
        }
      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final base = scheme + '://' + c.host.trim() + ':' + c.port.toString();
        final path = c.path.trim().replaceAll(RegExp(r'^/+|/+$'), '');
        final client = WebdavClient.withCredentials(c.username, c.password, baseUrl: base + '/' + path + '/', isPreemptive: false);
        try {
          final quota = await client.getQuota('/');
          final used = quota.quotaUsedBytes;
          final available = quota.quotaAvailableBytes;
          if (used == null || available == null) {
            throw UnsupportedError('WebDAV-сервер не сообщил полную квоту хранилища.');
          }
          return StorageCapacity(totalBytes: used + available, freeBytes: available, availableBytes: available);
        } finally {
          client.shutdown();
        }
      case CloudProtocol.sftp:
      case CloudProtocol.ftp:
      case CloudProtocol.ftps:
        throw UnsupportedError('Этот серверный протокол пока не предоставляет получение ёмкости в текущем клиенте. Для точных данных потребуется поддержка statvfs/квоты на сервере.');
    }
  }

  Future<List<String>> testAndList(CloudConnection c) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    switch (c.protocol) {
      case CloudProtocol.smb:
        if (c.path.trim().isEmpty) throw ArgumentError('Для SMB укажите имя общей папки (share)');
        final pool = await Smb2Pool.connect(host: c.host.trim(), share: c.path.trim(), user: c.username, password: c.password).timeout(const Duration(seconds: 20));
        try {
          final entries = await pool.listDirectory('').timeout(const Duration(seconds: 20));
          return entries.map((e) => e.name).toList();
        } finally {
          await pool.disconnect();
        }
      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final base = scheme + '://' + c.host.trim() + ':' + c.port.toString();
        final path = c.path.trim().replaceAll(RegExp(r'^/+|/+$'), '');
        final client = WebdavClient.withCredentials(c.username, c.password, baseUrl: base + '/' + path + '/', isPreemptive: false);
        try {
          final entries = await client.list('/');
          return entries.map((e) => e.name).toList();
        } finally {
          client.shutdown();
        }
      case CloudProtocol.sftp:
        String? observedFingerprint;
        final client = SFTPConnect(c.host.trim(), port: c.port, user: c.username, pass: c.password, showLog: false, timeout: 15,
          onVerifyHostKey: (type, fingerprint) {
            observedFingerprint = utf8.decode(fingerprint).trim();
            return observedFingerprint == c.expectedHostFingerprint.trim() && c.expectedHostFingerprint.trim().isNotEmpty;
          },
        );
        try {
          final connected = await client.connect().timeout(const Duration(seconds: 20));
          if (!connected) {
            if (observedFingerprint != null) {
              final expected = c.expectedHostFingerprint.trim();
              if (expected.isEmpty) throw StateError('Новый ключ SFTP-сервера. SHA256 fingerprint: ' + observedFingerprint! + '. Сверьте его по независимому доверенному каналу. Соединение заблокировано до подтверждения.');
              throw StateError('Ключ SFTP-сервера не совпадает. Ожидался: ' + expected + '; получен: ' + observedFingerprint! + '. Соединение заблокировано.');
            }
            throw StateError('SFTP-сервер отклонил соединение.');
          }
          final entries = await client.listDirectoryContent(c.path.trim().isEmpty ? '.' : c.path.trim()).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
      case CloudProtocol.ftp:
      case CloudProtocol.ftps:
        final client = FTPConnect(c.host.trim(), port: c.port, user: c.username, pass: c.password, showLog: false, timeout: 15,
          securityType: c.protocol == CloudProtocol.ftps ? SecurityType.ftps : SecurityType.ftp);
        try {
          await client.connect().timeout(const Duration(seconds: 20));
          final entries = await client.listDirectoryContent(c.path.trim().isEmpty ? '.' : c.path.trim()).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
    }
  }
}
), '');
          final client = WebdavClient.withCredentials(
            c.username, c.password,
            baseUrl: baseUrl + '/' + root + '/',
            isPreemptive: false,
          );
          try {
            await client.downloadToFile(
              '/' + remotePath, temporaryPath,
              onProgress: (received, total) => onProgress?.call(received, total),
            ).timeout(const Duration(minutes: 30));
          } finally {
            client.shutdown();
          }

        case CloudProtocol.sftp:
          String? observedFingerprint;
          final client = SFTPConnect(
            c.host.trim(), port: c.port, user: c.username, pass: c.password,
            showLog: false, timeout: 15,
            onVerifyHostKey: (type, fingerprint) {
              observedFingerprint = utf8.decode(fingerprint).trim();
              return observedFingerprint == c.expectedHostFingerprint.trim() &&
                  c.expectedHostFingerprint.trim().isNotEmpty;
            },
          );
          try {
            final connected = await client.connect().timeout(const Duration(seconds: 20));
            if (!connected) {
              if (observedFingerprint != null && c.expectedHostFingerprint.trim().isEmpty) {
                throw StateError('Новый ключ SFTP-сервера. SHA256 fingerprint: ' +
                    observedFingerprint! + '. Сверьте его по независимому доверенному каналу. Соединение заблокировано.');
              }
              throw StateError('Не удалось подтвердить ключ SFTP-сервера. Соединение заблокировано.');
            }
            final remoteBase = c.path.trim().isEmpty ? '.' : c.path.trim();
            await client.downloadFile(
              remoteBase == '.' ? remotePath : remoteBase + '/' + remotePath,
              temporary,
            ).timeout(const Duration(minutes: 30));
          } finally {
            await client.disconnect();
          }

        case CloudProtocol.ftp:
        case CloudProtocol.ftps:
          final client = FTPConnect(
            c.host.trim(), port: c.port, user: c.username, pass: c.password,
            showLog: false, timeout: 15,
            securityType: c.protocol == CloudProtocol.ftps
                ? SecurityType.ftps : SecurityType.ftp,
          );
          try {
            await client.connect().timeout(const Duration(seconds: 20));
            final remoteBase = c.path.trim().isEmpty ? '.' : c.path.trim();
            final ok = await client.downloadFile(
              remoteBase == '.' ? remotePath : remoteBase + '/' + remotePath,
              temporary,
            ).timeout(const Duration(minutes: 30));
            if (!ok) throw StateError('FTP-сервер не подтвердил скачивание файла.');
          } finally {
            await client.disconnect();
          }
      }

      if (!await temporary.exists()) {
        throw FileSystemException('Сервер не создал файл скачивания.', temporaryPath);
      }
      final receivedBytes = await temporary.length();
      if (expectedBytes != null && receivedBytes != expectedBytes) {
        throw StateError('Размер скачанного файла не совпадает с размером в каталоге. Файл не сохранён.');
      }

      // Reserve the destination with exclusive creation first. This prevents
      // replacing an existing local file, even if its name appears mid-transfer.
      await destination.create(exclusive: true);
      RandomAccessFile? output;
      try {
        output = await destination.open(mode: FileMode.writeOnly);
        await for (final chunk in temporary.openRead()) {
          await output.writeFrom(chunk);
        }
        await output.flush();
      } catch (_) {
        await output?.close();
        output = null;
        if (await destination.exists()) await destination.delete();
        rethrow;
      } finally {
        await output?.close();
      }
      onProgress?.call(receivedBytes, expectedBytes ?? receivedBytes);
      return receivedBytes;
    } catch (_) {
      if (await destination.exists()) {
        // Only remove a destination created by this call. The initial
        // exclusive-create check above guarantees it did not pre-exist.
        // If a transfer failed before reservation, this file does not exist.
        final length = await destination.length();
        if (length == 0) await destination.delete();
      }
      rethrow;
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<StorageCapacity> getCapacity(CloudConnection c) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    switch (c.protocol) {
      case CloudProtocol.smb:
        if (c.path.trim().isEmpty) throw ArgumentError('Для SMB укажите имя общей папки (share)');
        final pool = await Smb2Pool.connect(host: c.host.trim(), share: c.path.trim(), user: c.username, password: c.password).timeout(const Duration(seconds: 20));
        try {
          final stats = await pool.statvfs('').timeout(const Duration(seconds: 20));
          return StorageCapacity(totalBytes: stats.totalSize, freeBytes: stats.freeSize, availableBytes: stats.availableSize);
        } finally {
          await pool.disconnect();
        }
      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final base = scheme + '://' + c.host.trim() + ':' + c.port.toString();
        final path = c.path.trim().replaceAll(RegExp(r'^/+|/+$'), '');
        final client = WebdavClient.withCredentials(c.username, c.password, baseUrl: base + '/' + path + '/', isPreemptive: false);
        try {
          final quota = await client.getQuota('/');
          final used = quota.quotaUsedBytes;
          final available = quota.quotaAvailableBytes;
          if (used == null || available == null) {
            throw UnsupportedError('WebDAV-сервер не сообщил полную квоту хранилища.');
          }
          return StorageCapacity(totalBytes: used + available, freeBytes: available, availableBytes: available);
        } finally {
          client.shutdown();
        }
      case CloudProtocol.sftp:
      case CloudProtocol.ftp:
      case CloudProtocol.ftps:
        throw UnsupportedError('Этот серверный протокол пока не предоставляет получение ёмкости в текущем клиенте. Для точных данных потребуется поддержка statvfs/квоты на сервере.');
    }
  }

  Future<List<String>> testAndList(CloudConnection c) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    switch (c.protocol) {
      case CloudProtocol.smb:
        if (c.path.trim().isEmpty) throw ArgumentError('Для SMB укажите имя общей папки (share)');
        final pool = await Smb2Pool.connect(host: c.host.trim(), share: c.path.trim(), user: c.username, password: c.password).timeout(const Duration(seconds: 20));
        try {
          final entries = await pool.listDirectory('').timeout(const Duration(seconds: 20));
          return entries.map((e) => e.name).toList();
        } finally {
          await pool.disconnect();
        }
      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final base = scheme + '://' + c.host.trim() + ':' + c.port.toString();
        final path = c.path.trim().replaceAll(RegExp(r'^/+|/+$'), '');
        final client = WebdavClient.withCredentials(c.username, c.password, baseUrl: base + '/' + path + '/', isPreemptive: false);
        try {
          final entries = await client.list('/');
          return entries.map((e) => e.name).toList();
        } finally {
          client.shutdown();
        }
      case CloudProtocol.sftp:
        String? observedFingerprint;
        final client = SFTPConnect(c.host.trim(), port: c.port, user: c.username, pass: c.password, showLog: false, timeout: 15,
          onVerifyHostKey: (type, fingerprint) {
            observedFingerprint = utf8.decode(fingerprint).trim();
            return observedFingerprint == c.expectedHostFingerprint.trim() && c.expectedHostFingerprint.trim().isNotEmpty;
          },
        );
        try {
          final connected = await client.connect().timeout(const Duration(seconds: 20));
          if (!connected) {
            if (observedFingerprint != null) {
              final expected = c.expectedHostFingerprint.trim();
              if (expected.isEmpty) throw StateError('Новый ключ SFTP-сервера. SHA256 fingerprint: ' + observedFingerprint! + '. Сверьте его по независимому доверенному каналу. Соединение заблокировано до подтверждения.');
              throw StateError('Ключ SFTP-сервера не совпадает. Ожидался: ' + expected + '; получен: ' + observedFingerprint! + '. Соединение заблокировано.');
            }
            throw StateError('SFTP-сервер отклонил соединение.');
          }
          final entries = await client.listDirectoryContent(c.path.trim().isEmpty ? '.' : c.path.trim()).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
      case CloudProtocol.ftp:
      case CloudProtocol.ftps:
        final client = FTPConnect(c.host.trim(), port: c.port, user: c.username, pass: c.password, showLog: false, timeout: 15,
          securityType: c.protocol == CloudProtocol.ftps ? SecurityType.ftps : SecurityType.ftp);
        try {
          await client.connect().timeout(const Duration(seconds: 20));
          final entries = await client.listDirectoryContent(c.path.trim().isEmpty ? '.' : c.path.trim()).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
    }
  }
}
