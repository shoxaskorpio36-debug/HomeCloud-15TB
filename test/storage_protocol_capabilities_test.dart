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
  });
}
