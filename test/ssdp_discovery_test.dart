import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ssdp_discovery.dart';

void main() {
  group('SSDP response parsing', () {
    test('extracts device location and advertisement headers', () {
      final device = SsdpDiscovery.parseResponse(
        'HTTP/1.1 200 OK\\r\\n'
        'CACHE-CONTROL: max-age=120\\r\\n'
        'LOCATION: http://192.168.1.1:5000/rootDesc.xml\\r\\n'
        'SERVER: RouterOS/7 UPnP/1.1\\r\\n'
        'ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\\r\\n'
        'USN: uuid:router-1::upnp:rootdevice\\r\\n\\r\\n',
      );

      expect(device, isNotNull);
      expect(device!.host, '192.168.1.1');
      expect(device.location.port, 5000);
      expect(device.server, 'RouterOS/7 UPnP/1.1');
      expect(device.serviceType, contains('InternetGatewayDevice'));
      expect(device.uniqueServiceName, contains('router-1'));
    });

    test('rejects responses without a valid HTTP location', () {
      expect(SsdpDiscovery.parseResponse('NOTIFY * HTTP/1.1\\r\\n'), isNull);
      expect(
        SsdpDiscovery.parseResponse(
          'HTTP/1.1 200 OK\\r\\nLOCATION: file:///etc/passwd\\r\\n',
        ),
        isNull,
      );
      expect(
        SsdpDiscovery.parseResponse('HTTP/1.1 200 OK\\r\\nSERVER: device\\r\\n'),
        isNull,
      );
    });

    test('accepts HTTPS device descriptions', () {
      final device = SsdpDiscovery.parseResponse(
        'HTTP/1.1 200 OK\\r\\nLOCATION: https://nas.local:8443/device.xml\\r\\n',
      );
      expect(device?.host, 'nas.local');
      expect(device?.location.scheme, 'https');
    });
  });
}
