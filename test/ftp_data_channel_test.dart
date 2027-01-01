import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_data_channel.dart';
import 'package:homecloud15tb/services/ftp_protocol_primitives.dart';

void main() {
  group('FtpDataChannel', () {
    test('connects to passive endpoint on control host and receives bytes', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final channel = await FtpDataChannel.connectPassive(
        controlHost: InternetAddress.loopbackIPv4.address,
        endpoint: FtpPassiveEndpoint(
          host: InternetAddress.loopbackIPv4.address,
          port: server.port,
        ),
      );
      final remote = await accepted;
      remote.add(utf8.encode('payload'));
      await remote.flush();
      final received = await channel.stream.expand((chunk) => chunk).take(7).toList();
      expect(utf8.decode(received), 'payload');
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('rejects passive endpoint on a different host', () async {
      await expectLater(
        FtpDataChannel.connectPassive(
          controlHost: '127.0.0.1',
          endpoint: const FtpPassiveEndpoint(host: '192.0.2.10', port: 2121),
        ),
        throwsArgumentError,
      );
    });

    test('rejects invalid endpoint and timeout values', () async {
      await expectLater(
        FtpDataChannel.connectPassive(
          controlHost: '127.0.0.1',
          endpoint: const FtpPassiveEndpoint(host: '127.0.0.1', port: 0),
        ),
        throwsArgumentError,
      );
      await expectLater(
        FtpDataChannel.connectPassive(
          controlHost: '127.0.0.1',
          endpoint: const FtpPassiveEndpoint(host: '127.0.0.1', port: 21),
          timeout: Duration.zero,
        ),
        throwsArgumentError,
      );
    });

    test('rejects stream access and writes after close', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final channel = await FtpDataChannel.connectPassive(
        controlHost: InternetAddress.loopbackIPv4.address,
        endpoint: FtpPassiveEndpoint(
          host: InternetAddress.loopbackIPv4.address,
          port: server.port,
        ),
      );
      final remote = await accepted;
      await channel.close();
      expect(() => channel.stream, throwsStateError);
      await expectLater(channel.write([1]), throwsStateError);
      remote.destroy();
      await server.close();
    });
  });
}
