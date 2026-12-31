import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/cloud_storage_service.dart';
import 'package:homecloud15tb/services/transfer_control.dart';

void main() {
  group('CloudStorageService protocol capabilities', () {
    test('new SFTP host key rejection exposes its SHA256 fingerprint', () {
      expect(
        CloudStorageService.sftpHostKeyRejectionMessage(
          observedFingerprint: 'SHA256:abc123=',
          expectedFingerprint: '',
        ),
        contains('SHA256:abc123='),
      );
    });

    test('SFTP host key mismatch reports expected and observed fingerprints', () {
      final message = CloudStorageService.sftpHostKeyRejectionMessage(
        observedFingerprint: 'SHA256:observed=',
        expectedFingerprint: 'SHA256:expected=',
      );

      expect(message, contains('SHA256:expected='));
      expect(message, contains('SHA256:observed='));
    });

    test('SFTP host key fingerprints are trimmed before display', () {
      expect(
        CloudStorageService.sftpHostKeyRejectionMessage(
          observedFingerprint: '  SHA256:abc123=  ',
          expectedFingerprint: ' ',
        ),
        contains('SHA256:abc123='),
      );
    });

    test('SFTP resume accepts only regular non-symlink files', () {
      expect(
        CloudStorageService.sftpSourceIsRegularFile(
          isFile: true,
          isSymbolicLink: false,
        ),
        isTrue,
      );
      expect(
        CloudStorageService.sftpSourceIsRegularFile(
          isFile: false,
          isSymbolicLink: true,
        ),
        isFalse,
      );
      expect(
        CloudStorageService.sftpSourceIsRegularFile(
          isFile: false,
          isSymbolicLink: false,
        ),
        isFalse,
      );
      expect(
        CloudStorageService.sftpSourceIsRegularFile(
          isFile: true,
          isSymbolicLink: true,
        ),
        isFalse,
      );
    });

    test('SFTP source metadata rejects size or modification time changes', () {
      expect(
        CloudStorageService.sftpSourceMetadataUnchanged(
          initialSize: 100,
          finalSize: 100,
          initialModifyTime: 1000,
          finalModifyTime: 1001,
        ),
        isFalse,
      );
      expect(
        CloudStorageService.sftpSourceMetadataUnchanged(
          initialSize: 100,
          finalSize: 101,
          initialModifyTime: 1000,
          finalModifyTime: 1000,
        ),
        isFalse,
      );
    });

    test('SFTP source metadata rejects timestamp availability changes', () {
      expect(
        CloudStorageService.sftpSourceMetadataUnchanged(
          initialSize: 100,
          finalSize: 100,
          initialModifyTime: 1000,
          finalModifyTime: null,
        ),
        isFalse,
      );
      expect(
        CloudStorageService.sftpSourceMetadataUnchanged(
          initialSize: 100,
          finalSize: 100,
          initialModifyTime: null,
          finalModifyTime: 1000,
        ),
        isFalse,
      );
    });

    test('SFTP source metadata allows unchanged size when server omits timestamps', () {
      expect(
        CloudStorageService.sftpSourceMetadataUnchanged(
          initialSize: 100,
          finalSize: 100,
          initialModifyTime: null,
          finalModifyTime: null,
        ),
        isTrue,
      );
    });

    test('ordinary SFTP connection errors are not mislabeled as host key errors', () {
      expect(
        CloudStorageService.sftpHostKeyRejectionMessage(
          observedFingerprint: null,
          expectedFingerprint: '',
        ),
        isNull,
      );
    });

    test('SMB exposes only the currently implemented safe upload boundary', () {
      final capabilities =
          CloudStorageService.capabilitiesFor(CloudProtocol.smb);

      expect(capabilities.download, isTrue);
      expect(capabilities.resumableDownload, isTrue);
      expect(capabilities.safeNewFileUpload, isTrue);
      expect(
        capabilities.maxSafeNewFileUploadBytes,
        CloudStorageService.safeExclusiveUploadLimitBytes,
      );
    });

    test('safe upload policy accepts only known non-negative sizes within the verified limit', () {
      final smb = CloudStorageService.capabilitiesFor(CloudProtocol.smb);
      final limit = CloudStorageService.safeExclusiveUploadLimitBytes;

      expect(smb.allowsSafeNewFileUploadOf(0), isTrue);
      expect(smb.allowsSafeNewFileUploadOf(limit), isTrue);
      expect(smb.allowsSafeNewFileUploadOf(limit + 1), isFalse);
      expect(smb.allowsSafeNewFileUploadOf(null), isFalse);
      expect(smb.allowsSafeNewFileUploadOf(-1), isFalse);

      for (final protocol in [
        CloudProtocol.webdav,
        CloudProtocol.sftp,
        CloudProtocol.ftp,
        CloudProtocol.ftps,
      ]) {
        expect(
          CloudStorageService.capabilitiesFor(protocol)
              .allowsSafeNewFileUploadOf(1),
          isFalse,
          reason: '$protocol must remain fail-closed for uploads',
        );
      }
    });

    test('SFTP advertises resumable download but not safe upload', () {
      final capabilities =
          CloudStorageService.capabilitiesFor(CloudProtocol.sftp);

      expect(capabilities.download, isTrue);
      expect(capabilities.resumableDownload, isTrue);
      expect(capabilities.safeNewFileUpload, isFalse);
      expect(capabilities.maxSafeNewFileUploadBytes, isNull);
    });

    test('FTPS remains fully disabled until the production client validates TLS certificates', () {
      final capabilities = CloudStorageService.capabilitiesFor(CloudProtocol.ftps);
      expect(capabilities.download, isFalse);
      expect(capabilities.resumableDownload, isFalse);
      expect(capabilities.safeNewFileUpload, isFalse);
      expect(capabilities.maxSafeNewFileUploadBytes, isNull);
    });

    test('FTPS data operations fail closed before any network access', () async {
      final service = CloudStorageService();
      final connection = CloudConnection(
        protocol: CloudProtocol.ftps,
        host: 'example.invalid',
        port: 990,
        username: 'user',
        password: 'secret',
        path: '/',
      );
      await expectLater(
        service.downloadFile(connection, remotePath: 'file.bin', destinationPath: 'unused.bin'),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        service.listDirectory(connection),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        service.testAndList(connection),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('WebDAV and FTP allow ordinary downloads but not resume or upload', () {
      for (final protocol in [
        CloudProtocol.webdav,
        CloudProtocol.ftp,
      ]) {
        final capabilities =
            CloudStorageService.capabilitiesFor(protocol);

        expect(capabilities.download, isTrue, reason: '$protocol');
        expect(capabilities.resumableDownload, isFalse, reason: '$protocol');
        expect(capabilities.safeNewFileUpload, isFalse, reason: '$protocol');
        expect(capabilities.maxSafeNewFileUploadBytes, isNull,
            reason: '$protocol');
      }
    });

    test('FTPS remains fully disabled until strict TLS validation is implemented', () {
      final capabilities =
          CloudStorageService.capabilitiesFor(CloudProtocol.ftps);

      expect(capabilities.download, isFalse);
      expect(capabilities.resumableDownload, isFalse);
      expect(capabilities.safeNewFileUpload, isFalse);
      expect(capabilities.maxSafeNewFileUploadBytes, isNull);
    });

    test('unverified protocols fail closed before starting a resumed download', () async {
      final service = CloudStorageService();
      for (final protocol in [
        CloudProtocol.webdav,
        CloudProtocol.ftp,
        CloudProtocol.ftps,
      ]) {
        final connection = CloudConnection(
          protocol: protocol,
          host: 'example.invalid',
          port: 0,
          username: '',
          password: '',
          path: '',
        );

        await expectLater(
          service.downloadFile(
            connection,
            remotePath: 'remote.bin',
            destinationPath: 'unused.bin',
            resumeFilePath: 'partial.bin',
          ),
          throwsA(isA<UnsupportedError>()),
          reason: '$protocol must reject resume before network access',
        );
      }
    });

    test('unverified protocols fail closed before starting a new-file upload', () async {
      final service = CloudStorageService();
      final source = File('missing-source-for-capability-test.bin');

      for (final protocol in [
        CloudProtocol.webdav,
        CloudProtocol.sftp,
        CloudProtocol.ftp,
        CloudProtocol.ftps,
      ]) {
        final connection = CloudConnection(
          protocol: protocol,
          host: 'example.invalid',
          port: 0,
          username: '',
          password: '',
          path: '',
        );

        await expectLater(
          service.uploadNewFile(
            connection,
            localFile: source,
            remoteDirectory: '',
          ),
          throwsA(isA<UnsupportedError>()),
          reason: '$protocol must reject safe upload before file/network access',
        );
      }
    });

    test('WebDAV resume remains disabled until HTTP range headers are verifiable', () {
      final capabilities =
          CloudStorageService.capabilitiesFor(CloudProtocol.webdav);

      expect(capabilities.download, isTrue);
      expect(capabilities.resumableDownload, isFalse);
      expect(capabilities.safeNewFileUpload, isFalse);
      expect(capabilities.maxSafeNewFileUploadBytes, isNull);
    });

    test('WebDAV rejects resume and pause before any network access', () async {
      final service = CloudStorageService();
      final connection = CloudConnection(
        protocol: CloudProtocol.webdav,
        host: 'example.invalid',
        port: 443,
        username: 'user',
        password: 'password',
        path: '/',
      );

      await expectLater(
        service.downloadFile(
          connection,
          remotePath: 'remote.bin',
          destinationPath: 'unused.bin',
          resumeFilePath: 'partial.bin',
        ),
        throwsA(isA<UnsupportedError>()),
      );

      await expectLater(
        service.downloadFile(
          connection,
          remotePath: 'remote.bin',
          destinationPath: 'unused.bin',
          resumeFilePath: 'partial.bin',
          control: TransferControl(),
        ),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });
}
