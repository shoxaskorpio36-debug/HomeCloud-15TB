import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ws_discovery.dart';

void main() {
  group('WsDiscovery.parseResponse', () {
    test('parses namespaced XAddrs and decoded device name', () {
      const response = '''
<d:ProbeMatch xmlns:d="urn:discovery">
 <d:Scopes>onvif://www.onvif.org/name/Camera dn:Office%20NAS</d:Scopes>
 <d:XAddrs>http://192.168.1.25:5000/onvif/device_service</d:XAddrs>
</d:ProbeMatch>''';

      final device = WsDiscovery.parseResponse(response);

      expect(device, isNotNull);
      expect(device!.host, '192.168.1.25');
      expect(device.address.port, 5000);
      expect(device.displayName, 'Office NAS');
    });

    test('accepts HTTPS and a different namespace prefix', () {
      const response = '''
<x:ProbeMatch>
 <x:XAddrs>https://nas.local:8443/device http://bad</x:XAddrs>
</x:ProbeMatch>''';

      final device = WsDiscovery.parseResponse(response);

      expect(device, isNotNull);
      expect(device!.host, 'nas.local');
      expect(device.address.scheme, 'https');
    });

    test('rejects missing, invalid and non-HTTP addresses', () {
      expect(WsDiscovery.parseResponse('<ProbeMatch/>'), isNull);
      expect(
        WsDiscovery.parseResponse('<XAddrs>file:///etc/passwd</XAddrs>'),
        isNull,
      );
      expect(
        WsDiscovery.parseResponse('<XAddrs>not a uri</XAddrs>'),
        isNull,
      );
    });

    test('deduplicates devices by host and address', () {
      const xml = '<XAddrs>http://192.168.1.8:8080/service</XAddrs>';
      final first = WsDiscovery.parseResponse(xml);
      final second = WsDiscovery.parseResponse(xml);

      expect(first, isNotNull);
      expect(first, second);
      expect(<WsDiscoveredDevice>{first!, second!}, hasLength(1));
    });
  });
}
