import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/mdns_discovery.dart';

void main() {
  group('MdnsDiscoveredService.fromResolvedFields', () {
    test('prefers resolved numeric address over hostname', () {
      final service = MdnsDiscoveredService.fromResolvedFields(
        name: 'Home NAS',
        type: '_smb._tcp',
        port: 445,
        hostAddresses: ['192.168.1.20'],
        hostname: 'nas.local',
      );

      expect(service, isNotNull);
      expect(service!.host, '192.168.1.20');
      expect(service.description, 'SMB candidate');
    });

    test('suggests a protocol only for unambiguous service types', () {
      final smb = MdnsDiscoveredService(
        name: 'NAS', type: '_smb._tcp', host: '192.168.1.5', port: 445,
      );
      final ssh = MdnsDiscoveredService(
        name: 'Server', type: '_ssh._tcp', host: '192.168.1.6', port: 22,
      );
      final http = MdnsDiscoveredService(
        name: 'Web', type: '_https._tcp', host: '192.168.1.7', port: 8443,
      );

      expect(smb.suggestedProtocolName, 'smb');
      expect(ssh.suggestedProtocolName, 'sftp');
      expect(http.suggestedProtocolName, isNull);
    });

    test('uses hostname only when no numeric address is available', () {
      final service = MdnsDiscoveredService.fromResolvedFields(
        name: 'SSH server',
        type: '_ssh._tcp',
        port: 22,
        hostAddresses: const [],
        hostname: 'server.local',
      );

      expect(service, isNotNull);
      expect(service!.host, 'server.local');
      expect(service.description, 'SSH / SFTP candidate');
    });

    test('skips IPv6 link-local addresses without interface scope', () {
      final service = MdnsDiscoveredService.fromResolvedFields(
        name: 'NAS',
        type: '_http._tcp',
        port: 8080,
        hostAddresses: ['fe80::1', '192.168.1.8'],
      );

      expect(service, isNotNull);
      expect(service!.host, '192.168.1.8');
      expect(service.description, 'HTTP service (WebDAV not confirmed)');
    });

    test('rejects unusable addresses and invalid ports', () {
      expect(
        MdnsDiscoveredService.fromResolvedFields(
          name: 'NAS',
          type: '_smb._tcp',
          port: 0,
          hostAddresses: ['192.168.1.8'],
        ),
        isNull,
      );
      expect(
        MdnsDiscoveredService.fromResolvedFields(
          name: 'NAS',
          type: '_smb._tcp',
          port: 445,
          hostAddresses: const [],
        ),
        isNull,
      );
    });
  });
}
