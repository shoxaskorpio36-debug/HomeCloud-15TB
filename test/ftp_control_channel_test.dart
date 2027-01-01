import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_control_channel.dart';

Future<(ServerSocket, FtpControlChannel, Socket)> _pair() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final accepted = server.first;
  final channel = await FtpControlChannel.connect(
    InternetAddress.loopbackIPv4.address,
    server.port,
  );
  final remote = await accepted;
  return (server, channel, remote);
}

void main() {
  group('FtpControlChannel', () {
    test('reads a reply split across TCP chunks', () async {
      final (server, channel, remote) = await _pair();
      remote.add(utf8.encode('220 Ready'));
      await remote.flush();
      remote.add([13]);
      await remote.flush();
      remote.add([10]);
      expect((await channel.readReply()).code, 220);
      await channel.close();
      remote.destroy();
      await server.close();
    });

    test('preserves multiple lines received in one TCP chunk', () async {
      final (server, channel, remote) = await _pair();
      remote.add(utf8.encode(
        '220-First\r\nintermediate\r\n220 Ready\r\n221 Bye\r\n',
      ));
      await remote.flush();
      expect((await channel.readReply()).lines, [
        '220-First',
        'intermediate',
        '220 Ready',
      ]);
      expect((await channel.readReply()).code, 221);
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
      remote.add(utf8.encode('220 ${List.filled(4097, 'A').join()}\r\n'));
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
