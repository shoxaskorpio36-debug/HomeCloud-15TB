import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_control_channel.dart';

Future<(ServerSocket, FtpControlChannel, Socket)> _pair({String greeting = '220 Service ready', Duration greetingTimeout = const Duration(seconds: 1)}) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final accepted = server.first;
  final connecting = FtpControlChannel.connect(
    InternetAddress.loopbackIPv4.address,
    server.port,
    greetingTimeout: greetingTimeout,
  );
  final remote = await accepted;
  remote.add(utf8.encode('$greeting\r\n'));
  await remote.flush();
  final channel = await connecting;
  return (server, channel, remote);
}

void main() {
  group('FtpControlChannel', () {
    test('QUIT receives 221 and closes the channel', () async {
      final (server, channel, remote) = await _pair();
      final reader = StreamIterator<List<int>>(remote);
      final quitting = channel.quit();
      expect(await reader.moveNext(), isTrue);
      expect(utf8.decode(reader.current), 'QUIT\\r\\n');
      remote.add(utf8.encode('221 Goodbye\\r\\n'));
      await remote.flush();
      await quitting;
      await expectLater(channel.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      remote.destroy();
      await server.close();
    });

    test('QUIT rejects unexpected reply but still closes the channel', () async {
      final (server, channel, remote) = await _pair();
      final quitting = channel.quit();
      remote.add(utf8.encode('500 QUIT unavailable\\r\\n'));
      await remote.flush();
      await expectLater(quitting, throwsFormatException);
      await expectLater(channel.sendCommand('NOOP'), throwsStateError);
      remote.destroy();
      await server.close();
    });

    test('QUIT timeout still closes the channel', () async {
      final (server, channel, remote) = await _pair();
      await expectLater(
        channel.quit(timeout: const Duration(milliseconds: 20)),
        throwsA(isA<TimeoutException>()),
      );
      await expectLater(channel.sendCommand('NOOP'), throwsStateError);
      remote.destroy();
      await server.close();
    });


    test('connect consumes and exposes a normal 220 greeting', () async {
      final (server, channel, remote) = await _pair();
      expect(channel.greeting.code, 220);
      expect(channel.greeting.lines, ['220 Service ready']);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('accepts 120 preliminary reply followed by 220 greeting', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final connecting = FtpControlChannel.connect(
        InternetAddress.loopbackIPv4.address, server.port,
      );
      final remote = await accepted;
      remote.add(utf8.encode('120 Service not ready yet\r\n220 Ready\r\n'));
      await remote.flush();
      final channel = await connecting;
      expect(channel.greeting.code, 220);
      expect(channel.greeting.lines, ['220 Ready']);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('rejects non-220 greeting', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final connecting = FtpControlChannel.connect(
        InternetAddress.loopbackIPv4.address, server.port,
      );
      final remote = await accepted;
      remote.add(utf8.encode('530 Login required\r\n'));
      await remote.flush();
      await expectLater(connecting, throwsFormatException);
      remote.destroy();
      await server.close();
    });

    test('times out if the server never sends a greeting', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final connecting = FtpControlChannel.connect(
        InternetAddress.loopbackIPv4.address,
        server.port,
        greetingTimeout: const Duration(milliseconds: 20),
      );
      final remote = await accepted;
      await expectLater(connecting, throwsA(isA<TimeoutException>()));
      remote.destroy();
      await server.close();
    });

    test('reads a reply split across TCP chunks', () async {
      final (server, channel, remote) = await _pair();
      remote.add(utf8.encode('200 Ready'));
      await remote.flush();
      remote.add([13]);
      await remote.flush();
      remote.add([10]);
      expect((await channel.readReply()).code, 200);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('preserves multiple lines received in one TCP chunk', () async {
      final (server, channel, remote) = await _pair();
      remote.add(utf8.encode(
        '200-First\r\nintermediate\r\n200 Ready\r\n221 Bye\r\n',
      ));
      await remote.flush();
      expect((await channel.readReply()).lines, [
        '200-First',
        'intermediate',
        '200 Ready',
      ]);
      expect((await channel.readReply()).code, 221);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('writes commands with exact CRLF framing', () async {
      final (server, channel, remote) = await _pair();
      final reader = StreamIterator<List<int>>(remote);
      await channel.sendCommand('NOOP');
      expect(await reader.moveNext(), isTrue);
      expect(utf8.decode(reader.current), 'NOOP\r\n');
      await reader.cancel();
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('serializes concurrent command and reply transactions', () async {
      final (server, channel, remote) = await _pair();
      final reader = StreamIterator<List<int>>(remote);
      final first = channel.sendCommandAndReadReply('NOOP');
      final second = channel.sendCommandAndReadReply('SYST');

      expect(await reader.moveNext(), isTrue);
      expect(utf8.decode(reader.current), 'NOOP\r\n');
      remote.add(utf8.encode('200 First complete\r\n'));
      await remote.flush();
      expect((await first).code, 200);

      expect(await reader.moveNext(), isTrue);
      expect(utf8.decode(reader.current), 'SYST\r\n');
      remote.add(utf8.encode('215 UNIX Type: L8\r\n'));
      await remote.flush();
      expect((await second).code, 215);

      await reader.cancel();
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('rejects command injection', () async {
      final (server, channel, remote) = await _pair();
      await expectLater(
        channel.sendCommand('NOOP\r\nDELE important.txt'),
        throwsFormatException,
      );
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('rejects an oversized reply line', () async {
      final (server, channel, remote) = await _pair();
      remote.add(utf8.encode('200 ${List.filled(4097, 'A').join()}\r\n'));
      await remote.flush();
      await expectLater(channel.readReply(), throwsFormatException);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('times out and closes the channel when no reply arrives', () async {
      final (server, channel, remote) = await _pair();
      await expectLater(
        channel.readReply(timeout: const Duration(milliseconds: 20)),
        throwsA(isA<TimeoutException>()),
      );
      await expectLater(channel.sendCommand('NOOP'), throwsStateError);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('reports premature connection close', () async {
      final (server, channel, remote) = await _pair();
      remote.destroy();
      await expectLater(channel.readReply(), throwsA(isA<SocketException>()));
      await channel.close();
      await server.close();
    });
  });
}
