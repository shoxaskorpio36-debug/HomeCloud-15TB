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

/// Real protocol handshake + directory listing. This deliberately performs a
/// read-only operation; it never creates, renames, or deletes remote content.
class CloudStorageService {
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
        final client = SFTPConnect(
          c.host.trim(),
          port: c.port,
          user: c.username,
          pass: c.password,
          showLog: false,
          timeout: 15,
          onVerifyHostKey: (type, fingerprint) {
            final received = utf8.decode(fingerprint).trim();
            final expected = c.expectedHostFingerprint.trim();
            if (expected.isEmpty) {
              throw StateError('Новый ключ SFTP-сервера ($type). SHA256 fingerprint: $received. Подтвердите его по независимому доверенному каналу на самом сервере, затем вставьте это значение в поле «SHA256 fingerprint сервера» и повторите проверку. До подтверждения соединение отклонено.');
            }
            if (received != expected) {
              throw StateError('Ключ SFTP-сервера изменился или не совпадает с сохранённым отпечатком. Ожидался: $expected; получен: $received. Соединение отклонено. Проверьте сервер — не принимайте новый ключ автоматически.');
            }
            return true;
          },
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
