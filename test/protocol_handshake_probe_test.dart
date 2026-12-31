import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/protocol_handshake_probe.dart';

void main() {
  group('ProtocolHandshakeProbe', () {
    test('confirms SSH only after a valid server banner', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((socket) { socket.write('SSH-2.0-TestServer\r\n'); socket.flush(); });
      final result = await ProtocolHandshakeProbe.probe(protocol: 'sftp', host: '127.0.0.1', port: server.port);
      expect(result.confirmed, isTrue);
      expect(result.detail, contains('SFTP subsystem'));
      await subscription.cancel(); await server.close();
    });

    test('recognizes FTP greeting without claiming FTPS security', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((socket) { socket.write('220 Test FTP ready\r\n'); socket.flush(); });
      final result = await ProtocolHandshakeProbe.probe(protocol: 'ftp', host: '127.0.0.1', port: server.port);
      expect(result.status, ProtocolProbeStatus.candidate);
      expect(result.detail, contains('AUTH TLS'));
      await subscription.cancel(); await server.close();
    });

    test('confirms WebDAV only when DAV is advertised', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((socket) {
        socket.listen((_) async {
          socket.write('HTTP/1.1 200 OK\r\nDAV: 1, 2\r\nConnection: close\r\n\r\n');
          await socket.flush();
          await socket.close();
        });
      });
      final result = await ProtocolHandshakeProbe.probe(protocol: 'webdav', host: '127.0.0.1', port: server.port);
      expect(result.confirmed, isTrue);
      await subscription.cancel(); await server.close();
    });

    test('does not infer SMB from an open port without a negotiate response', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((client) {
        // Accept TCP but deliberately do not return an SMB2 NEGOTIATE reply.
        client.listen((_) {});
      });
      final result = await ProtocolHandshakeProbe.probe(
        protocol: 'smb',
        host: '127.0.0.1',
        port: server.port,
        timeout: const Duration(milliseconds: 150),
      );
      expect(result.status, ProtocolProbeStatus.notDetected);
      await subscription.cancel();
      await server.close();
    });


    test('accepts SSH banner after legal pre-banner text', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((socket) async {
        // Let the client establish its stream subscription before greeting.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        socket.write('NOTICE: maintenance window\r\nSSH-2.0-TestServer\r\n');
        await socket.flush();
      });
      final result = await ProtocolHandshakeProbe.probe(
        protocol: 'sftp', host: '127.0.0.1', port: server.port,
      );
      expect(result.confirmed, isTrue);
      await subscription.cancel();
      await server.close();
    });

    test('accepts a multiline FTP 220 greeting', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((socket) async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        socket.write('220-Test FTP\r\n220 Ready\r\n');
        await socket.flush();
      });
      final result = await ProtocolHandshakeProbe.probe(
        protocol: 'ftp', host: '127.0.0.1', port: server.port,
      );
      expect(result.status, ProtocolProbeStatus.candidate);
      await subscription.cancel();
      await server.close();
    });

    test('uses explicit AUTH TLS for FTPS on the control port', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var received = '';
      final subscription = server.listen((client) async {
        client.write('220 Test FTP ready\\r\\n');
        await client.flush();
        client.listen((bytes) async {
          received += String.fromCharCodes(bytes);
          if (received.contains('AUTH TLS\\r\\n')) {
            client.write('500 AUTH TLS unavailable\\r\\n');
            await client.flush();
          }
        });
      });
      final result = await ProtocolHandshakeProbe.probe(
        protocol: 'ftps', host: '127.0.0.1', port: server.port,
      );
      expect(received, contains('AUTH TLS'));
      expect(result.protocol, 'ftps');
      expect(result.status, ProtocolProbeStatus.notDetected);
      await subscription.cancel();
      await server.close();
    });

    test('rejects invalid endpoints', () async {
      final result = await ProtocolHandshakeProbe.probe(protocol: 'sftp', host: '', port: 22);
      expect(result.status, ProtocolProbeStatus.notDetected);
    });
  });
}
