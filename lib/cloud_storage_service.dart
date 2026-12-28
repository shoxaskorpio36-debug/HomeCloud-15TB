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
  /// Downloads one remote file to a new local file.
  /// The destination is created exclusively; existing local files are never overwritten.
  Future<File> downloadFile(
    CloudConnection c, {
    required String remotePath,
    required String destinationPath,
    int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
  }) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    final safeRemotePath = RemotePath.normalizeDirectory(remotePath);
    if (safeRemotePath.isEmpty) throw ArgumentError('Выберите файл для скачивания');

    final destination = File(destinationPath);
    final parent = destination.parent;
    if (!await parent.exists()) {
      throw FileSystemException('Папка назначения не существует', parent.path);
    }
    if (await destination.exists()) {
      throw FileSystemException('Файл с таким именем уже существует. Выберите другое имя.', destination.path);
    }

    final temporary = File(
      '\${destination.path}.homecloud-\${DateTime.now().microsecondsSinceEpoch}.part',
    );
    if (await temporary.exists()) {
      throw FileSystemException('Не удалось создать временный файл', temporary.path);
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
              safeRemotePath, temporary.path,
              onProgress: (received, total) => onProgress?.call(received, total),
            ).timeout(const Duration(minutes: 30));
          } finally {
            await pool.disconnect();
          }
          break;

        case CloudProtocol.webdav:
          final scheme = c.port == 443 ? 'https' : 'http';
          final root = c.path.trim().replaceAll('\\', '/')
              .replaceAll(RegExp(r'^/+|/+  /// Lists one directory using metadata only. This operation is read-only.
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
), '');
          final baseUrl = '$scheme://\${c.host.trim()}:\${c.port}/$root/';
          final client = WebdavClient.withCredentials(
            c.username, c.password, baseUrl: baseUrl, isPreemptive: false,
          );
          try {
            final encodedPath = safeRemotePath.split('/')
                .map(Uri.encodeComponent).join('/');
            await client.downloadToFile(
              '/$encodedPath', temporary.path,
              onProgress: (received, total) => onProgress?.call(received, total),
            ).timeout(const Duration(minutes: 30));
          } finally {
            client.shutdown();
          }
          break;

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
              if (observedFingerprint != null) {
                if (c.expectedHostFingerprint.trim().isEmpty) {
                  throw StateError(
                    'Новый ключ SFTP-сервера. SHA256 fingerprint: '
                    '\${observedFingerprint!}. Сверьте его по независимому доверенному каналу. Соединение заблокировано.',
                  );
                }
                throw StateError('Ключ SFTP-сервера не совпадает. Соединение заблокировано.');
              }
              throw StateError('SFTP-сервер отклонил соединение.');
            }
            final base = c.path.trim().replaceAll('\\', '/').replaceAll(RegExp(r'/+  /// Lists one directory using metadata only. This operation is read-only.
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
), '');
            final remote = base.isEmpty ? safeRemotePath : '$base/$safeRemotePath';
            final ok = await client.downloadFile(remote, temporary)
                .timeout(const Duration(minutes: 30));
            if (!ok) throw StateError('SFTP не подтвердил скачивание файла.');
          } finally {
            await client.disconnect();
          }
          break;

        case CloudProtocol.ftp:
        case CloudProtocol.ftps:
          final client = FTPConnect(
            c.host.trim(), port: c.port, user: c.username, pass: c.password,
            showLog: false, timeout: 15,
            securityType: c.protocol == CloudProtocol.ftps ? SecurityType.ftps : SecurityType.ftp,
          );
          try {
            await client.connect().timeout(const Duration(seconds: 20));
            final base = c.path.trim().replaceAll('\\', '/').replaceAll(RegExp(r'/+  /// Lists one directory using metadata only. This operation is read-only.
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
), '');
            final remote = base.isEmpty ? safeRemotePath : '$base/$safeRemotePath';
            final ok = await client.downloadFile(remote, temporary)
                .timeout(const Duration(minutes: 30));
            if (!ok) throw StateError('FTP не подтвердил скачивание файла.');
          } finally {
            await client.disconnect();
          }
          break;
      }

      if (!await temporary.exists()) throw StateError('Сервер не создал скачанный файл.');
      final downloadedBytes = await temporary.length();
      if (expectedSizeBytes != null && downloadedBytes != expectedSizeBytes) {
        throw StateError(
          'Размер скачанного файла не совпадает: ожидалось $expectedSizeBytes байт, получено $downloadedBytes байт.',
        );
      }

      // Exclusive creation prevents replacing a file that appeared during transfer.
      await destination.create(exclusive: true);
      try {
        final output = destination.openWrite(mode: FileMode.writeOnlyAppend);
        await output.addStream(temporary.openRead());
        await output.flush();
        await output.close();
        final finalSize = await destination.length();
        if (finalSize != downloadedBytes) {
          throw StateError('Не удалось полностью сохранить файл на телефон.');
        }
      } catch (_) {
        if (await destination.exists()) await destination.delete();
        rethrow;
      }

      onProgress?.call(downloadedBytes, expectedSizeBytes ?? downloadedBytes);
      return destination;
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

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
