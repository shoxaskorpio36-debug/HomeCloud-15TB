import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/cloud_storage_service.dart';

void main() {
  group('CloudStorageService protocol capabilities', () {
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

    test('other protocols do not advertise unverified resume or safe upload', () {
      for (final protocol in [
        CloudProtocol.webdav,
        CloudProtocol.sftp,
        CloudProtocol.ftp,
        CloudProtocol.ftps,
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

    test('unverified protocols fail closed before starting a resumed download', () async {
      final service = CloudStorageService();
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
  });
}
