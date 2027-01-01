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
      final output = <int>[];
      final sink = _CollectingSink(output);
      remote.add([1, 2, 3, 4]);
      await remote.flush();
      final copied = await channel.pipeTo(sink, maxBytes: 4);
      expect(copied, 4);
      expect(output, [1, 2, 3, 4]);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('aborts data stream when byte limit is exceeded', () async {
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
      await expectLater(
        channel.pipeTo(_CollectingSink(<int>[]), maxBytes: 3),
        throwsFormatException,
      );
      expect(channel.isClosed, isTrue);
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
      await expectLater(
        channel.pipeTo(_CollectingSink(<int>[]), maxBytes: -1),
        throwsArgumentError,
      );
      await expectLater(
        channel.pipeTo(_CollectingSink(<int>[]), idleTimeout: Duration.zero),
        throwsArgumentError,
      );
      await channel.close();
      remote.destroy();
      await server.close();
    });
  });
}

class _CollectingSink implements IOSink {
  _CollectingSink(this.bytes);
  final List<int> bytes;
  @override
  void add(List<int> data) => bytes.addAll(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) => throw error;
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) { add(chunk); }
  }
  @override
  Future<void> flush() async {}
  @override
  Future<void> close() async {}
  @override
  Encoding get encoding => utf8;
  @override
  set encoding(Encoding value) {}
  @override
  Future<void> get done async {}
  @override
  void write(Object? object) => add(utf8.encode('$object'));
  @override
  void writeAll(Iterable objects, [String separator = '']) =>
      write(objects.join(separator));
  @override
  void writeCharCode(int charCode) => add([charCode]);
  @override
  void writeln([Object? object = '']) {
    write(object);
    write('\n');
  }
}
