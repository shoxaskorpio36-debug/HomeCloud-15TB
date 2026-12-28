import 'dart:convert';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:ftpconnect/ftpconnect.dart';
import 'package:webdav_plus/webdav_plus.dart';

enum CloudProtocol { smb, webdav, sftp, ftp, ftps }

class CloudConnection {
  final CloudProtocol protocol;
  final String host;
  final int port;
  final String username;
  final String password;
  final String path;
  /// OpenSSH SHA256 fingerprint supplied by the user after out-of-band verification.
  final String expectedHostFingerprint;

  const CloudConnection({
    required this.protocol,
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    required this.path,
    this.expectedHostFingerprint = '',
  });
}


/// Real server-reported filesystem/quota values. Null means the server did
/// not expose that metric; the app must never substitute a configured target.
class StorageCapacity {
  final int totalBytes;
  final int freeBytes;
  final int availableBytes;
  const StorageCapacity({required this.totalBytes, required this.freeBytes, required this.availableBytes});
  int get usedBytes => (totalBytes - freeBytes).clamp(0, totalBytes);
}

/// Real protocol handshake + directory listing. This deliberately performs a
/// read-only operation; it never creates, renames, or deletes remote content.
class CloudStorageService {

  /// Reads capacity from the connected server. SMB reports filesystem stats
  /// for the selected share; WebDAV reports RFC 4331 quota for the collection.
  /// Other protocols currently return an explicit unsupported error.
  Future<StorageCapacity> getCapacity(CloudConnection c) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    switch (c.protocol) {
      case CloudProtocol.smb:
        if (c.path.trim().isEmpty) throw ArgumentError('Для SMB укажите имя общей папки (share)');
        final pool = await Smb2Pool.connect(
          host: c.host.trim(), share: c.path.trim(), user: c.username,
          password: c.password, workers: 1,
        ).timeout(const Duration(seconds: 20));
        try {
          final stats = await pool.statvfs('').timeout(const Duration(seconds: 20));
          return StorageCapacity(
            totalBytes: stats.totalSize,
            freeBytes: stats.freeSize,
            availableBytes: stats.availableSize,
          );
        } finally {
          await pool.disconnect();
        }
      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final base = '$scheme://${c.host.trim()}:${c.port}';
        final client = WebdavClient.withCredentials(
          c.username, c.password,
          baseUrl: '${base}/${c.path.trim().replaceAll(RegExp(r'^/+|/+
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    switch (c.protocol) {
      case CloudProtocol.smb:
        if (c.path.trim().isEmpty) {
          throw ArgumentError('Для SMB укажите имя общей папки (share)');
        }
        final pool = await Smb2Pool.connect(
          host: c.host.trim(),
          share: c.path.trim(),
          user: c.username,
          password: c.password,
          workers: 1,
        ).timeout(const Duration(seconds: 20));
        try {
          final entries = await pool.listDirectory('').timeout(const Duration(seconds: 20));
          return entries.map((e) => e.name).toList();
        } finally {
          await pool.disconnect();
        }
      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final base = '$scheme://${c.host.trim()}: ${c.port}'.replaceAll(': ', ':');
        final client = WebdavClient.withCredentials(
          c.username,
          c.password,
          baseUrl: '${base}/${c.path.trim().replaceAll(RegExp(r'^/+|/+$'), '')}/',
          isPreemptive: false,
        );
        try {
          final entries = await client.list('/');
          return entries.map((e) => e.name).toList();
        } finally {
          client.shutdown();
        }
      case CloudProtocol.sftp:
        String? observedFingerprint;
        final client = SFTPConnect(
          c.host.trim(),
          port: c.port,
          user: c.username,
          pass: c.password,
          showLog: false,
          timeout: 15,
          // Never accept an unknown host key. The user must verify the
          // SHA256 fingerprint independently and pin it in the profile.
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
              final expected = c.expectedHostFingerprint.trim();
              if (expected.isEmpty) {
                throw StateError('Новый ключ SFTP-сервера. SHA256 fingerprint: $observedFingerprint. Сверьте его с отпечатком, полученным по независимому доверенному каналу (например, непосредственно на сервере). Затем вставьте подтверждённое значение в поле «SHA256 fingerprint сервера» и повторите проверку. До этого соединение заблокировано.');
              }
              throw StateError('Ключ SFTP-сервера не совпадает с подтверждённым. Ожидался: $expected; получен: $observedFingerprint. Соединение заблокировано.');
            }
            throw StateError('SFTP-сервер отклонил соединение.');
          }
          final entries = await client.listDirectoryContent(
            c.path.trim().isEmpty ? '.' : c.path.trim(),
          ).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
      case CloudProtocol.ftp:
      case CloudProtocol.ftps:
        final client = FTPConnect(
          c.host.trim(),
          port: c.port,
          user: c.username,
          pass: c.password,
          showLog: false,
          timeout: 15,
          securityType: c.protocol == CloudProtocol.ftps
              ? SecurityType.ftps
              : SecurityType.ftp,
        );
        try {
          await client.connect().timeout(const Duration(seconds: 20));
          final entries = await client.listDirectoryContent(
            c.path.trim().isEmpty ? '.' : c.path.trim(),
          ).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
    }
  }
}
), '')}/',
          isPreemptive: false,
        );
        try {
          final quota = await client.getQuota('/');
          final used = quota.quotaUsedBytes;
          final available = quota.quotaAvailableBytes;
          return StorageCapacity(
            totalBytes: used + available,
            freeBytes: available,
            availableBytes: available,
          );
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
        if (c.path.trim().isEmpty) {
          throw ArgumentError('Для SMB укажите имя общей папки (share)');
        }
        final pool = await Smb2Pool.connect(
          host: c.host.trim(),
          share: c.path.trim(),
          user: c.username,
          password: c.password,
          workers: 1,
        ).timeout(const Duration(seconds: 20));
        try {
          final entries = await pool.listDirectory('').timeout(const Duration(seconds: 20));
          return entries.map((e) => e.name).toList();
        } finally {
          await pool.disconnect();
        }
      case CloudProtocol.webdav:
        final scheme = c.port == 443 ? 'https' : 'http';
        final base = '$scheme://${c.host.trim()}: ${c.port}'.replaceAll(': ', ':');
        final client = WebdavClient.withCredentials(
          c.username,
          c.password,
          baseUrl: '${base}/${c.path.trim().replaceAll(RegExp(r'^/+|/+$'), '')}/',
          isPreemptive: false,
        );
        try {
          final entries = await client.list('/');
          return entries.map((e) => e.name).toList();
        } finally {
          client.shutdown();
        }
      case CloudProtocol.sftp:
        String? observedFingerprint;
        final client = SFTPConnect(
          c.host.trim(),
          port: c.port,
          user: c.username,
          pass: c.password,
          showLog: false,
          timeout: 15,
          // Never accept an unknown host key. The user must verify the
          // SHA256 fingerprint independently and pin it in the profile.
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
              final expected = c.expectedHostFingerprint.trim();
              if (expected.isEmpty) {
                throw StateError('Новый ключ SFTP-сервера. SHA256 fingerprint: $observedFingerprint. Сверьте его с отпечатком, полученным по независимому доверенному каналу (например, непосредственно на сервере). Затем вставьте подтверждённое значение в поле «SHA256 fingerprint сервера» и повторите проверку. До этого соединение заблокировано.');
              }
              throw StateError('Ключ SFTP-сервера не совпадает с подтверждённым. Ожидался: $expected; получен: $observedFingerprint. Соединение заблокировано.');
            }
            throw StateError('SFTP-сервер отклонил соединение.');
          }
          final entries = await client.listDirectoryContent(
            c.path.trim().isEmpty ? '.' : c.path.trim(),
          ).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
      case CloudProtocol.ftp:
      case CloudProtocol.ftps:
        final client = FTPConnect(
          c.host.trim(),
          port: c.port,
          user: c.username,
          pass: c.password,
          showLog: false,
          timeout: 15,
          securityType: c.protocol == CloudProtocol.ftps
              ? SecurityType.ftps
              : SecurityType.ftp,
        );
        try {
          await client.connect().timeout(const Duration(seconds: 20));
          final entries = await client.listDirectoryContent(
            c.path.trim().isEmpty ? '.' : c.path.trim(),
          ).timeout(const Duration(seconds: 20));
          return entries.map((e) => e.toString()).toList();
        } finally {
          await client.disconnect();
        }
    }
  }
}
