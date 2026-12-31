import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/tcp_endpoint_probe.dart';

void main() {
  group('TcpEndpointProbe', () {
    test('reports a listening local TCP endpoint as reachable', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final result = await TcpEndpointProbe.isReachable(
        InternetAddress.loopbackIPv4.address,
        server.port,
      );

      expect(result, isTrue);
      await server.close();
    });

    test('reports a closed local TCP endpoint as unreachable', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();

      expect(
        await TcpEndpointProbe.isReachable(
          InternetAddress.loopbackIPv4.address,
          port,
          timeout: const Duration(milliseconds: 500),
        ),
        isFalse,
      );
    });

    test('rejects invalid endpoints without opening a socket', () async {
      expect(await TcpEndpointProbe.isReachable('', 445), isFalse);
      expect(await TcpEndpointProbe.isReachable('127.0.0.1', 0), isFalse);
      expect(await TcpEndpointProbe.isReachable('127.0.0.1', 65536), isFalse);
    });
  });
}
