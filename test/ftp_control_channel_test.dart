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

    test('writes commands with exact CRLF framing', () async {
      final (server, channel, remote) = await _pair();
      final reader = StreamIterator<List<int>>(remote);
      await channel.sendCommand('NOOP');
      expect(await reader.moveNext(), isTrue);
      expect(utf8.decode(reader.current), 'NOOP\\r\\n');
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
      expect(utf8.decode(reader.current), 'NOOP\\r\\n');
      remote.add(utf8.encode('200 First complete\\r\\n'));
      await remote.flush();
      expect((await first).code, 200);

      expect(await reader.moveNext(), isTrue);
      expect(utf8.decode(reader.current), 'SYST\\r\\n');
      remote.add(utf8.encode('215 UNIX Type: L8\\r\\n'));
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
