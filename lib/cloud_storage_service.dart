import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dart_smb2/dart_smb2.dart';
import 'package:ftpconnect/ftpconnect.dart';
import 'package:webdav_plus/webdav_plus.dart';
import 'models/remote_file_entry.dart';
import 'services/resumable_download.dart';
import 'services/streaming_sha256_hasher.dart';
import 'services/transfer_control.dart';
import 'services/ftp_transfer_session.dart';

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

/// Explicitly reports only operations whose safety is currently implemented
/// by the production storage adapter. A false value means unsupported, not
/// merely untested performance.
class StorageProtocolCapabilities {
  final bool download;
  final bool resumableDownload;
  final bool safeNewFileUpload;
  final int? maxSafeNewFileUploadBytes;

  const StorageProtocolCapabilities({
    required this.download,
    required this.resumableDownload,
    required this.safeNewFileUpload,
    this.maxSafeNewFileUploadBytes,
  });

  /// True only when this protocol can safely create a new remote file
  /// without replacing an existing one and the file fits its verified limit.
  bool allowsSafeNewFileUploadOf(int? sizeBytes) {
    final limit = maxSafeNewFileUploadBytes;
    return safeNewFileUpload && sizeBytes != null && sizeBytes >= 0 &&
        limit != null && sizeBytes <= limit;
  }

  static const unsupported = StorageProtocolCapabilities(
    download: false,
    resumableDownload: false,
    safeNewFileUpload: false,
  );
}

class StorageCapacity {
  final int totalBytes;
  final int freeBytes;
  final int availableBytes;
  const StorageCapacity({required this.totalBytes, required this.freeBytes, required this.availableBytes});
  int get usedBytes => totalBytes > freeBytes ? totalBytes - freeBytes : 0;
}

class CloudStorageService {
  /// Conservative, executable capability map. Do not infer upload-resume or
  /// no-replace semantics from a protocol name alone.
  static StorageProtocolCapabilities capabilitiesFor(CloudProtocol protocol) {
    switch (protocol) {
      case CloudProtocol.smb:
        return const StorageProtocolCapabilities(
          download: true,
          resumableDownload: true,
          safeNewFileUpload: true,
          maxSafeNewFileUploadBytes: safeExclusiveUploadLimitBytes,
        );
      case CloudProtocol.sftp:
        return const StorageProtocolCapabilities(
          download: true,
          resumableDownload: true,
          safeNewFileUpload: false,
        );
      case CloudProtocol.webdav:
      case CloudProtocol.ftp:
        return const StorageProtocolCapabilities(
          download: true,
          resumableDownload: false,
          safeNewFileUpload: false,
        );
      case CloudProtocol.ftps:
        // ftpconnect 3.0.0 accepts invalid FTPS certificates. Keep all
        // production FTPS operations disabled until a strict TLS adapter
        // replaces it; discovery probes do not make the data path secure.
        return StorageProtocolCapabilities.unsupported;
    }
  }

  /// dartssh2 supplies an OpenSSH-style SHA256 fingerprint as UTF-8 bytes.
  /// ftpconnect wraps handshake failures, so translate a rejected host key here
  /// to preserve the observed fingerprint for the first-time trust workflow.
  /// Detects SFTP source metadata changes across a resumed download.
  /// Content is still verified independently with SHA-256 by the resume writer.
  /// SFTP resume is limited to regular files. Symlinks and special nodes
  /// are rejected rather than being treated as byte-addressable file sources.
  static bool sftpSourceIsRegularFile({
    required bool isFile,
    required bool isSymbolicLink,
  }) =>
      isFile && !isSymbolicLink;

  static bool sftpSourceMetadataUnchanged({
    required int? initialSize,
    required int? finalSize,
    required int? initialModifyTime,
    required int? finalModifyTime,
  }) {
    if (initialSize == null || finalSize == null || initialSize != finalSize) {
      return false;
    }
    // A timestamp disappearing or appearing mid-transfer means the
    // server's metadata response changed; do not silently weaken validation.
    if ((initialModifyTime == null) != (finalModifyTime == null)) {
      return false;
    }
    if (initialModifyTime != null &&
        initialModifyTime != finalModifyTime) {
      return false;
    }
    return true;
  }

  static String? sftpHostKeyRejectionMessage({
    required String? observedFingerprint,
    required String expectedFingerprint,
  }) {
    final observed = observedFingerprint?.trim();
    if (observed == null || observed.isEmpty) return null;
    final expected = expectedFingerprint.trim();
    if (expected.isEmpty) {
      return 'Новый ключ SFTP-сервера. SHA256 fingerprint: $observed. '
          'Сверьте его по независимому доверенному каналу. Соединение заблокировано.';
    }
    return 'Ключ SFTP-сервера не совпадает. Ожидался: $expected; '
        'получен: $observed. Соединение заблокировано.';
  }

  Future<bool> _connectSftp(
    SFTPConnect client,
    String? Function() observedFingerprint,
    String expectedFingerprint,
  ) async {
    try {
      final connected =
          await client.connect().timeout(const Duration(seconds: 20));
      if (!connected) {
        throw StateError('SFTP-сервер отклонил соединение.');
      }
      return true;
    } catch (_) {
      final message = sftpHostKeyRejectionMessage(
        observedFingerprint: observedFingerprint(),
        expectedFingerprint: expectedFingerprint,
      );
      if (message != null) throw StateError(message);
      rethrow;
    }
  }

  /// Downloads one remote file to a new local file.
  /// The destination is created exclusively; existing local files are never overwritten.
  Future<File> downloadFile(
    CloudConnection c, {
    required String remotePath,
    required String destinationPath,
    int? expectedSizeBytes,
    String? resumeFilePath,
    void Function(int received, int? total)? onProgress,
    TransferControl? control,
  }) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    if (c.protocol == CloudProtocol.ftps) {
      throw UnsupportedError('FTPS временно отключён: текущий FTP-клиент не проверяет сертификаты безопасно. Подключение будет включено после замены клиента.');
    }
    final safeRemotePath = RemotePath.normalizeDirectory(remotePath);
    if (safeRemotePath.isEmpty) throw ArgumentError('Выберите файл для скачивания');
    if (control != null && resumeFilePath == null) {
      throw ArgumentError('Для безопасной приостановки требуется постоянный путь частичного файла.');
    }
    if (control != null && !capabilitiesFor(c.protocol).resumableDownload) {
      throw UnsupportedError('Кооперативная приостановка поддерживается только для возобновляемых передач SMB и SFTP.');
    }
    if (resumeFilePath != null) {
      if (!capabilitiesFor(c.protocol).resumableDownload) {
        throw UnsupportedError('Возобновление с места обрыва пока не подтверждено для этого протокола. Используйте обычное скачивание.');
      }
      if (c.protocol == CloudProtocol.sftp) {
        return _downloadSftpResumable(
          c, remotePath: safeRemotePath, partialPath: resumeFilePath,
          expectedSizeBytes: expectedSizeBytes, onProgress: onProgress,
          control: control,
        );
      }
      return _downloadSmbResumable(
        c, remotePath: safeRemotePath, partialPath: resumeFilePath,
        expectedSizeBytes: expectedSizeBytes, onProgress: onProgress,
        control: control,
      );
    }

    final destination = File(destinationPath);
    final parent = destination.parent;
    if (!await parent.exists()) {
      throw FileSystemException('Папка назначения не существует', parent.path);
    }
    if (await destination.exists()) {
      throw FileSystemException('Файл с таким именем уже существует. Выберите другое имя.', destination.path);
    }

    final temporary = File(
      '${destination.path}.homecloud-${DateTime.now().microsecondsSinceEpoch}.part',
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
              .replaceAll(RegExp(r'^/+|/+$'), '');
          final baseUrl = '$scheme://${c.host.trim()}:${c.port}/$root/';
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
            final connected = await _connectSftp(client, () => observedFingerprint, c.expectedHostFingerprint);
            if (!connected) {
              if (observedFingerprint != null) {
                if (c.expectedHostFingerprint.trim().isEmpty) {
                  throw StateError(
                    'Новый ключ SFTP-сервера. SHA256 fingerprint: '
                    '${observedFingerprint!}. Сверьте его по независимому доверенному каналу. Соединение заблокировано.',
                  );
                }
                throw StateError('Ключ SFTP-сервера не совпадает. Соединение заблокировано.');
              }
              throw StateError('SFTP-сервер отклонил соединение.');
            }
            final base = c.path.trim().replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
            final remote = base.isEmpty ? safeRemotePath : '$base/$safeRemotePath';
            final ok = await client.downloadFile(remote, temporary)
                .timeout(const Duration(minutes: 30));
            if (!ok) throw StateError('SFTP не подтвердил скачивание файла.');
          } finally {
            await client.disconnect();
          }
          break;

        case CloudProtocol.ftp:
          final base = c.path.trim().replaceAll('\\', '/')
              .replaceAll(RegExp(r'/+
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



  /// Resumes an SFTP download using one authenticated SSH/SFTP session.
  /// The same remote handle is retained for prefix checks, appended reads and
  /// final SHA-256 verification; host-key pinning is identical to normal SFTP.
  Future<File> _downloadSftpResumable(
    CloudConnection c, {
    required String remotePath,
    required String partialPath,
    int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
    TransferControl? control,
  }) async {
    String? observedFingerprint;
    final client = SFTPConnect(
      c.host.trim(),
      port: c.port,
      user: c.username,
      pass: c.password,
      showLog: false,
      timeout: 15,
      onVerifyHostKey: (type, fingerprint) {
        observedFingerprint = utf8.decode(fingerprint).trim();
        return observedFingerprint == c.expectedHostFingerprint.trim() &&
            c.expectedHostFingerprint.trim().isNotEmpty;
      },
    );

    try {
      await _connectSftp(
        client,
        () => observedFingerprint,
        c.expectedHostFingerprint,
      );
      var base = c.path.trim().replaceAll(String.fromCharCode(92), '/');
      while (base.endsWith('/')) {
        base = base.substring(0, base.length - 1);
      }
      final remotePathOnServer =
          base.isEmpty || base == '.' ? remotePath : '$base/$remotePath';

      // lstat (followLink:false) rejects a path that is itself a symlink.
      // fstat on the opened handle below separately confirms a regular file.
      final pathStat = await client.sftpClient
          .stat(remotePathOnServer, followLink: false)
          .timeout(const Duration(seconds: 20));
      if (!sftpSourceIsRegularFile(
        isFile: pathStat.isFile,
        isSymbolicLink: pathStat.isSymbolicLink,
      )) {
        throw StateError(
          'Возобновление SFTP разрешено только для обычных файлов; '
          'символические ссылки и специальные объекты отклонены.',
        );
      }

      final remote = await client.sftpClient.open(remotePathOnServer)
          .timeout(const Duration(seconds: 20));
      try {
        final initialStat = await remote.stat()
            .timeout(const Duration(seconds: 20));
        if (!sftpSourceIsRegularFile(
          isFile: initialStat.isFile,
          isSymbolicLink: initialStat.isSymbolicLink,
        )) {
          throw StateError(
            'Открытый SFTP-объект не является обычным файлом. '
            'Возобновление остановлено.',
          );
        }
        final remoteSize = initialStat.size;
        if (remoteSize == null || remoteSize < 0) {
          throw StateError('SFTP-сервер не сообщил размер исходного файла.');
        }
        if (expectedSizeBytes != null && remoteSize != expectedSizeBytes) {
          throw StateError(
            'Размер исходного файла изменился. Возобновление остановлено для защиты от повреждения.',
          );
        }

        final downloaded = await ResumableDownloadWriter.download(
          partialFile: File(partialPath),
          remoteSize: remoteSize,
          readRemote: ({required int offset, required int length}) =>
              remote.readBytes(length: length, offset: offset)
                  .timeout(const Duration(minutes: 2)),
          onProgress: onProgress,
          control: control,
        );

        final finalStat = await remote.stat()
            .timeout(const Duration(seconds: 20));
        if (!sftpSourceMetadataUnchanged(
          initialSize: initialStat.size,
          finalSize: finalStat.size,
          initialModifyTime: initialStat.modifyTime,
          finalModifyTime: finalStat.modifyTime,
        )) {
          throw StateError(
            'Метаданные исходного файла изменились во время скачивания. '
            'Результат не принят, локальная частичная копия сохранена.',
          );
        }
        return downloaded;
      } finally {
        await remote.close();
      }
    } finally {
      await client.disconnect();
    }
  }

  /// The existing prefix is compared with the current remote prefix before
  /// appending. The SMB read handle is kept open so a reconnect cannot silently
  /// switch to a different file at the same path.
  Future<File> _downloadSmbResumable(
    CloudConnection c, {
    required String remotePath,
    required String partialPath,
    int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
    TransferControl? control,
  }) async {
    final partial = File(partialPath);
    final pool = await Smb2Pool.connect(
      host: c.host.trim(),
      share: c.path.trim(),
      user: c.username,
      password: c.password,
    ).timeout(const Duration(seconds: 20));
    try {
      final remote = await pool.openFile(remotePath)
          .timeout(const Duration(seconds: 20));
      try {
        final remoteSize = remote.size;
        if (remoteSize == null || remoteSize < 0) {
          throw StateError('SMB-сервер не сообщил размер исходного файла.');
        }
        if (expectedSizeBytes != null && remoteSize != expectedSizeBytes) {
          throw StateError('Размер исходного файла изменился. Возобновление остановлено для защиты от повреждения.');
        }
        final downloaded = await ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: remoteSize,
          readRemote: ({required int offset, required int length}) =>
              remote.read(offset: offset, length: length)
                  .timeout(const Duration(minutes: 2)),
          onProgress: onProgress,
          control: control,
        );
        // Detect a remote file whose size changed while the transfer was running.
        // Keep the local partial for inspection/retry; never modify the remote file.
        if (remote.size != remoteSize) {
          throw StateError(
            'Размер исходного файла изменился во время скачивания. '
            'Результат не принят, локальная частичная копия сохранена.',
          );
        }
        return downloaded;
      } finally {
        await remote.close();
      }
    } finally {
      await pool.disconnect();
    }
  }

  /// The SMB library guarantees exclusive creation for uploads up to 1 MiB.
  /// Its documentation warns that concurrent large uploads can race during
  /// final rename on some servers, so larger files are deliberately blocked.
  static const int safeExclusiveUploadLimitBytes = 1024 * 1024;

  static bool canSafelyUploadSize(int sizeBytes) =>
      sizeBytes >= 0 && sizeBytes <= safeExclusiveUploadLimitBytes;

  /// Accepts one plain remote filename, never a path or a parent-directory token.
  static bool isSafeRemoteFileName(String name) =>
      name.isNotEmpty && name != '.' && name != '..' &&
      !RegExp(r'[/\\]').hasMatch(name) &&
      !RegExp(r'[\x00-\x1F\x7F]').hasMatch(name);

  /// Adds a new file to an existing SMB directory without replacing anything.
  /// Other protocols stay disabled until their clients expose a verified
  /// server-side exclusive-create operation.
  Future<void> uploadNewFile(
    CloudConnection c, {
    required File localFile,
    String? remoteFileName,
    required String remoteDirectory,
    void Function(int sent, int total)? onProgress,
  }) async {
    final capabilities = capabilitiesFor(c.protocol);
    if (!capabilities.safeNewFileUpload) {
      throw UnsupportedError(
        'Безопасная загрузка без перезаписи пока не подтверждена для этого протокола. '
        'Для остальных протоколов функция временно заблокирована.',
      );
    }
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    if (c.path.trim().isEmpty) {
      throw ArgumentError('Для SMB укажите имя общей папки (share)');
    }
    if (!await localFile.exists()) {
      throw FileSystemException('Выбранный файл не найден', localFile.path);
    }
    final size = await localFile.length();
    if (!capabilities.allowsSafeNewFileUploadOf(size)) {
      throw UnsupportedError(
        'Размер файла превышает подтверждённый безопасный предел для этого протокола. '
        'Большие файлы будут включены после дополнительной проверки безопасной атомарной записи на сервере.',
      );
    }
    final fileName = remoteFileName ??
        (localFile.uri.pathSegments.isEmpty ? '' : localFile.uri.pathSegments.last);
    if (!isSafeRemoteFileName(fileName)) {
      throw ArgumentError('Недопустимое имя файла. Используйте обычное имя без путей и управляющих символов.');
    }
    final directory = RemotePath.normalizeDirectory(remoteDirectory);
    final remotePath = RemotePath.child(directory, fileName);

    final pool = await Smb2Pool.connect(
      host: c.host.trim(),
      share: c.path.trim(),
      user: c.username,
      password: c.password,
    ).timeout(const Duration(seconds: 20));
    try {
      final currentEntries = await pool.listDirectory(directory)
          .timeout(const Duration(seconds: 20));
      final collision = currentEntries.any((entry) =>
          entry.name.toLowerCase() == fileName.toLowerCase());
      if (collision) {
        throw FileSystemException(
          'На диске уже есть файл с таким именем. Переименуйте файл на телефоне и повторите загрузку.',
          remotePath,
        );
      }

      // Hash the source before transfer so a file changed during upload
      // cannot be reported as a verified copy.
      final sourceDigestBefore = await sha256.bind(localFile.openRead()).first;

      await pool.uploadFile(
        localFile.path,
        remotePath,
        overwrite: false,
        onProgress: (sent, total) => onProgress?.call(sent, total),
      ).timeout(const Duration(minutes: 30));

      final uploadedEntries = await pool.listDirectory(directory)
          .timeout(const Duration(seconds: 20));
      final uploaded = uploadedEntries.where((entry) =>
          entry.name.toLowerCase() == fileName.toLowerCase()).toList();
      if (uploaded.length != 1 || uploaded.single.size != size) {
        throw StateError(
          'Сервер не подтвердил размер загруженного файла. '
          'Проверьте содержимое папки перед повторной попыткой.',
        );
      }

      // Confirm the local source stayed stable and hash the remote bytes
      // without loading the complete file into memory.
      final sourceDigestAfter = await sha256.bind(localFile.openRead()).first;
      if (sourceDigestAfter.toString() != sourceDigestBefore.toString()) {
        throw StateError(
          'Исходный файл изменился во время загрузки. '
          'Копия на сервере не считается проверенной.',
        );
      }
      final remoteHasher = StreamingSha256Hasher();
      await pool.readChunks(remotePath, remoteHasher.add)
          .timeout(const Duration(minutes: 30));
      final remoteDigest = remoteHasher.close();
      if (remoteDigest.toString() != sourceDigestBefore.toString()) {
        throw StateError(
          'Контрольная сумма SHA-256 удалённого файла не совпадает. '
          'Копия не считается проверенной; проверьте папку перед повторной попыткой.',
        );
      }
      onProgress?.call(size, size);
    } finally {
      await pool.disconnect();
    }
  }

  /// Lists one directory using metadata only. This operation is read-only.
  Future<List<RemoteFileEntry>> listDirectory(
    CloudConnection c, {
    String directory = '',
  }) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    if (c.protocol == CloudProtocol.ftps) {
      throw UnsupportedError(
        'FTPS временно отключён: текущий FTP-клиент не проверяет сертификаты безопасно.',
      );
    }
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
          final connected = await _connectSftp(client, () => observedFingerprint, c.expectedHostFingerprint);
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
          final quota = await client.getQuota('/').timeout(const Duration(seconds: 20));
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
    if (c.protocol == CloudProtocol.ftps) {
      throw UnsupportedError('FTPS временно отключён: текущий FTP-клиент не проверяет сертификаты безопасно.');
    }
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
          final entries = await client.list('/').timeout(const Duration(seconds: 20));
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
          final connected = await _connectSftp(client, () => observedFingerprint, c.expectedHostFingerprint);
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



  /// Resumes an SMB download into one app-owned persistent partial file.
  /// The existing prefix is compared with the current remote prefix before
  /// appending. The SMB read handle is kept open so a reconnect cannot silently
  /// switch to a different file at the same path.
}
), '');
          final remote = base.isEmpty ? safeRemotePath : '$base/$safeRemotePath';
          final session = await FtpTransferSession.connectAuthenticated(
            host: c.host.trim(),
            port: c.port,
            username: c.username,
            password: c.password,
          ).timeout(const Duration(seconds: 30));
          try {
            final sink = temporary.openWrite(mode: FileMode.writeOnly);
            final received = await session.download(
              remote,
              sink,
              maxBytes: expectedSizeBytes ?? (1 << 40),
              closeSink: true,
            ).timeout(const Duration(minutes: 30));
            if (expectedSizeBytes != null && received != expectedSizeBytes) {
              throw StateError(
                'Размер FTP-файла не совпадает: ожидалось $expectedSizeBytes байт, получено $received байт.',
              );
            }
            await session.control.quit().timeout(const Duration(seconds: 10));
          } finally {
            await session.control.close();
          }
          break;

        case CloudProtocol.ftps:
          throw UnsupportedError(
            'FTPS временно отключён до внедрения клиента со строгой проверкой TLS-сертификатов.',
          );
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



  /// Resumes an SFTP download using one authenticated SSH/SFTP session.
  /// The same remote handle is retained for prefix checks, appended reads and
  /// final SHA-256 verification; host-key pinning is identical to normal SFTP.
  Future<File> _downloadSftpResumable(
    CloudConnection c, {
    required String remotePath,
    required String partialPath,
    int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
    TransferControl? control,
  }) async {
    String? observedFingerprint;
    final client = SFTPConnect(
      c.host.trim(),
      port: c.port,
      user: c.username,
      pass: c.password,
      showLog: false,
      timeout: 15,
      onVerifyHostKey: (type, fingerprint) {
        observedFingerprint = utf8.decode(fingerprint).trim();
        return observedFingerprint == c.expectedHostFingerprint.trim() &&
            c.expectedHostFingerprint.trim().isNotEmpty;
      },
    );

    try {
      await _connectSftp(
        client,
        () => observedFingerprint,
        c.expectedHostFingerprint,
      );
      var base = c.path.trim().replaceAll(String.fromCharCode(92), '/');
      while (base.endsWith('/')) {
        base = base.substring(0, base.length - 1);
      }
      final remotePathOnServer =
          base.isEmpty || base == '.' ? remotePath : '$base/$remotePath';

      // lstat (followLink:false) rejects a path that is itself a symlink.
      // fstat on the opened handle below separately confirms a regular file.
      final pathStat = await client.sftpClient
          .stat(remotePathOnServer, followLink: false)
          .timeout(const Duration(seconds: 20));
      if (!sftpSourceIsRegularFile(
        isFile: pathStat.isFile,
        isSymbolicLink: pathStat.isSymbolicLink,
      )) {
        throw StateError(
          'Возобновление SFTP разрешено только для обычных файлов; '
          'символические ссылки и специальные объекты отклонены.',
        );
      }

      final remote = await client.sftpClient.open(remotePathOnServer)
          .timeout(const Duration(seconds: 20));
      try {
        final initialStat = await remote.stat()
            .timeout(const Duration(seconds: 20));
        if (!sftpSourceIsRegularFile(
          isFile: initialStat.isFile,
          isSymbolicLink: initialStat.isSymbolicLink,
        )) {
          throw StateError(
            'Открытый SFTP-объект не является обычным файлом. '
            'Возобновление остановлено.',
          );
        }
        final remoteSize = initialStat.size;
        if (remoteSize == null || remoteSize < 0) {
          throw StateError('SFTP-сервер не сообщил размер исходного файла.');
        }
        if (expectedSizeBytes != null && remoteSize != expectedSizeBytes) {
          throw StateError(
            'Размер исходного файла изменился. Возобновление остановлено для защиты от повреждения.',
          );
        }

        final downloaded = await ResumableDownloadWriter.download(
          partialFile: File(partialPath),
          remoteSize: remoteSize,
          readRemote: ({required int offset, required int length}) =>
              remote.readBytes(length: length, offset: offset)
                  .timeout(const Duration(minutes: 2)),
          onProgress: onProgress,
          control: control,
        );

        final finalStat = await remote.stat()
            .timeout(const Duration(seconds: 20));
        if (!sftpSourceMetadataUnchanged(
          initialSize: initialStat.size,
          finalSize: finalStat.size,
          initialModifyTime: initialStat.modifyTime,
          finalModifyTime: finalStat.modifyTime,
        )) {
          throw StateError(
            'Метаданные исходного файла изменились во время скачивания. '
            'Результат не принят, локальная частичная копия сохранена.',
          );
        }
        return downloaded;
      } finally {
        await remote.close();
      }
    } finally {
      await client.disconnect();
    }
  }

  /// The existing prefix is compared with the current remote prefix before
  /// appending. The SMB read handle is kept open so a reconnect cannot silently
  /// switch to a different file at the same path.
  Future<File> _downloadSmbResumable(
    CloudConnection c, {
    required String remotePath,
    required String partialPath,
    int? expectedSizeBytes,
    void Function(int received, int? total)? onProgress,
    TransferControl? control,
  }) async {
    final partial = File(partialPath);
    final pool = await Smb2Pool.connect(
      host: c.host.trim(),
      share: c.path.trim(),
      user: c.username,
      password: c.password,
    ).timeout(const Duration(seconds: 20));
    try {
      final remote = await pool.openFile(remotePath)
          .timeout(const Duration(seconds: 20));
      try {
        final remoteSize = remote.size;
        if (remoteSize == null || remoteSize < 0) {
          throw StateError('SMB-сервер не сообщил размер исходного файла.');
        }
        if (expectedSizeBytes != null && remoteSize != expectedSizeBytes) {
          throw StateError('Размер исходного файла изменился. Возобновление остановлено для защиты от повреждения.');
        }
        final downloaded = await ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: remoteSize,
          readRemote: ({required int offset, required int length}) =>
              remote.read(offset: offset, length: length)
                  .timeout(const Duration(minutes: 2)),
          onProgress: onProgress,
          control: control,
        );
        // Detect a remote file whose size changed while the transfer was running.
        // Keep the local partial for inspection/retry; never modify the remote file.
        if (remote.size != remoteSize) {
          throw StateError(
            'Размер исходного файла изменился во время скачивания. '
            'Результат не принят, локальная частичная копия сохранена.',
          );
        }
        return downloaded;
      } finally {
        await remote.close();
      }
    } finally {
      await pool.disconnect();
    }
  }

  /// The SMB library guarantees exclusive creation for uploads up to 1 MiB.
  /// Its documentation warns that concurrent large uploads can race during
  /// final rename on some servers, so larger files are deliberately blocked.
  static const int safeExclusiveUploadLimitBytes = 1024 * 1024;

  static bool canSafelyUploadSize(int sizeBytes) =>
      sizeBytes >= 0 && sizeBytes <= safeExclusiveUploadLimitBytes;

  /// Accepts one plain remote filename, never a path or a parent-directory token.
  static bool isSafeRemoteFileName(String name) =>
      name.isNotEmpty && name != '.' && name != '..' &&
      !RegExp(r'[/\\]').hasMatch(name) &&
      !RegExp(r'[\x00-\x1F\x7F]').hasMatch(name);

  /// Adds a new file to an existing SMB directory without replacing anything.
  /// Other protocols stay disabled until their clients expose a verified
  /// server-side exclusive-create operation.
  Future<void> uploadNewFile(
    CloudConnection c, {
    required File localFile,
    String? remoteFileName,
    required String remoteDirectory,
    void Function(int sent, int total)? onProgress,
  }) async {
    final capabilities = capabilitiesFor(c.protocol);
    if (!capabilities.safeNewFileUpload) {
      throw UnsupportedError(
        'Безопасная загрузка без перезаписи пока не подтверждена для этого протокола. '
        'Для остальных протоколов функция временно заблокирована.',
      );
    }
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    if (c.path.trim().isEmpty) {
      throw ArgumentError('Для SMB укажите имя общей папки (share)');
    }
    if (!await localFile.exists()) {
      throw FileSystemException('Выбранный файл не найден', localFile.path);
    }
    final size = await localFile.length();
    if (!capabilities.allowsSafeNewFileUploadOf(size)) {
      throw UnsupportedError(
        'Размер файла превышает подтверждённый безопасный предел для этого протокола. '
        'Большие файлы будут включены после дополнительной проверки безопасной атомарной записи на сервере.',
      );
    }
    final fileName = remoteFileName ??
        (localFile.uri.pathSegments.isEmpty ? '' : localFile.uri.pathSegments.last);
    if (!isSafeRemoteFileName(fileName)) {
      throw ArgumentError('Недопустимое имя файла. Используйте обычное имя без путей и управляющих символов.');
    }
    final directory = RemotePath.normalizeDirectory(remoteDirectory);
    final remotePath = RemotePath.child(directory, fileName);

    final pool = await Smb2Pool.connect(
      host: c.host.trim(),
      share: c.path.trim(),
      user: c.username,
      password: c.password,
    ).timeout(const Duration(seconds: 20));
    try {
      final currentEntries = await pool.listDirectory(directory)
          .timeout(const Duration(seconds: 20));
      final collision = currentEntries.any((entry) =>
          entry.name.toLowerCase() == fileName.toLowerCase());
      if (collision) {
        throw FileSystemException(
          'На диске уже есть файл с таким именем. Переименуйте файл на телефоне и повторите загрузку.',
          remotePath,
        );
      }

      // Hash the source before transfer so a file changed during upload
      // cannot be reported as a verified copy.
      final sourceDigestBefore = await sha256.bind(localFile.openRead()).first;

      await pool.uploadFile(
        localFile.path,
        remotePath,
        overwrite: false,
        onProgress: (sent, total) => onProgress?.call(sent, total),
      ).timeout(const Duration(minutes: 30));

      final uploadedEntries = await pool.listDirectory(directory)
          .timeout(const Duration(seconds: 20));
      final uploaded = uploadedEntries.where((entry) =>
          entry.name.toLowerCase() == fileName.toLowerCase()).toList();
      if (uploaded.length != 1 || uploaded.single.size != size) {
        throw StateError(
          'Сервер не подтвердил размер загруженного файла. '
          'Проверьте содержимое папки перед повторной попыткой.',
        );
      }

      // Confirm the local source stayed stable and hash the remote bytes
      // without loading the complete file into memory.
      final sourceDigestAfter = await sha256.bind(localFile.openRead()).first;
      if (sourceDigestAfter.toString() != sourceDigestBefore.toString()) {
        throw StateError(
          'Исходный файл изменился во время загрузки. '
          'Копия на сервере не считается проверенной.',
        );
      }
      final remoteHasher = StreamingSha256Hasher();
      await pool.readChunks(remotePath, remoteHasher.add)
          .timeout(const Duration(minutes: 30));
      final remoteDigest = remoteHasher.close();
      if (remoteDigest.toString() != sourceDigestBefore.toString()) {
        throw StateError(
          'Контрольная сумма SHA-256 удалённого файла не совпадает. '
          'Копия не считается проверенной; проверьте папку перед повторной попыткой.',
        );
      }
      onProgress?.call(size, size);
    } finally {
      await pool.disconnect();
    }
  }

  /// Lists one directory using metadata only. This operation is read-only.
  Future<List<RemoteFileEntry>> listDirectory(
    CloudConnection c, {
    String directory = '',
  }) async {
    if (c.host.trim().isEmpty) throw ArgumentError('Укажите адрес сервера');
    if (c.protocol == CloudProtocol.ftps) {
      throw UnsupportedError(
        'FTPS временно отключён: текущий FTP-клиент не проверяет сертификаты безопасно.',
      );
    }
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
          final connected = await _connectSftp(client, () => observedFingerprint, c.expectedHostFingerprint);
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
          final quota = await client.getQuota('/').timeout(const Duration(seconds: 20));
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
    if (c.protocol == CloudProtocol.ftps) {
      throw UnsupportedError('FTPS временно отключён: текущий FTP-клиент не проверяет сертификаты безопасно.');
    }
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
          final entries = await client.list('/').timeout(const Duration(seconds: 20));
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
          final connected = await _connectSftp(client, () => observedFingerprint, c.expectedHostFingerprint);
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



  /// Resumes an SMB download into one app-owned persistent partial file.
  /// The existing prefix is compared with the current remote prefix before
  /// appending. The SMB read handle is kept open so a reconnect cannot silently
  /// switch to a different file at the same path.
}
