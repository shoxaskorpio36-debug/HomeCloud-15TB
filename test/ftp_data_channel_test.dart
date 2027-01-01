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

    test('pipes incoming data with bounded byte count', () async {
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
      final file = File('${Directory.systemTemp.path}/ftp-pipe-${DateTime.now().microsecondsSinceEpoch}.bin');
      final sink = file.openWrite();
      remote.add([1, 2, 3, 4]);
      await remote.flush();
      await remote.close();
      final copied = await channel.pipeTo(sink, maxBytes: 4, closeSink: true);
      expect(copied, 4);
      expect(await file.readAsBytes(), [1, 2, 3, 4]);
      await file.delete();
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('aborts incoming stream when byte limit is exceeded', () async {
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
      remote.add([1, 2, 3, 4]);
      await remote.flush();
      final file = File('${Directory.systemTemp.path}/ftp-limit-${DateTime.now().microsecondsSinceEpoch}.bin');
      await expectLater(
        channel.pipeTo(file.openWrite(), maxBytes: 3, closeSink: true),
        throwsFormatException,
      );
      expect(channel.isClosed, isTrue);
      if (await file.exists()) await file.delete();
      remote.destroy();
      await server.close();
    });

    test('rejects invalid stream limits', () async {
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
      final firstSink = File('${Directory.systemTemp.path}/ftp-invalid-limit-a').openWrite();
      await expectLater(
        channel.pipeTo(firstSink, maxBytes: -1),
        throwsArgumentError,
      );
      await firstSink.close();
      final secondSink = File('${Directory.systemTemp.path}/ftp-invalid-limit-b').openWrite();
      await expectLater(
        channel.pipeTo(secondSink, idleTimeout: Duration.zero),
        throwsArgumentError,
      );
      await secondSink.close();
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('streams upload data and closes the data socket at EOF', () async {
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
      final receivedFuture = remote.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      final sent = await channel.pipeFrom(
        Stream<List<int>>.fromIterable([[1, 2], [3, 4, 5]]),
        maxBytes: 5,
      );
      expect(sent, 5);
      expect(await receivedFuture, [1, 2, 3, 4, 5]);
      expect(channel.isClosed, isTrue);
      remote.destroy();
      await server.close();
    });

    test('aborts upload when byte limit is exceeded', () async {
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
      await expectLater(
        channel.pipeFrom(
          Stream<List<int>>.fromIterable([[1, 2], [3, 4]]),
          maxBytes: 3,
        ),
        throwsFormatException,
      );
      expect(channel.isClosed, isTrue);
      remote.destroy();
      await server.close();
    });
  });
}
