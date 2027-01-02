import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_control_channel.dart';
import 'package:homecloud15tb/services/ftp_mlsd_listing_session.dart';

Future<(ServerSocket, FtpControlChannel, Socket)> _controlPair() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final accepted = server.first;
  final connecting = FtpControlChannel.connect(
    InternetAddress.loopbackIPv4.address,
    server.port,
  );
  final peer = await accepted;
  peer.add(utf8.encode('220 Ready\r\n'));
  await peer.flush();
  return (server, await connecting, peer);
}

Future<String> _readCommand(StreamIterator<List<int>> reader) async {
  final bytes = <int>[];
  while (await reader.moveNext()) {
    bytes.addAll(reader.current);
    final text = utf8.decode(bytes);
    if (text.contains('\r\n')) return text.split('\r\n').first;
  }
  throw StateError('Control peer closed.');
}

void main() {
  group('FtpMlsdListingSession', () {
    test('lists through EPSV and enforces a strict UTF-8 bounded response', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final future = FtpMlsdListingSession.list(
        control: control,
        controlHost: '127.0.0.1',
        directory: '/docs',
      );
      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||' + passive.port.toString() + '|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'MLSD /docs');
      peer.add(utf8.encode('150 Opening MLSD data connection\r\n'));
      await peer.flush();
      dataPeer.add(utf8.encode('type=file;size=3;hello.txt\r\n'));
      await dataPeer.flush();
      await dataPeer.close();
      peer.add(utf8.encode('226 MLSD complete\r\n'));
      await peer.flush();
      expect(await future, 'type=file;size=3;hello.txt\r\n');
      await reader.cancel();
      await control.close();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('falls back to PASV while connecting only to the control host', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final future = FtpMlsdListingSession.list(
        control: control,
        controlHost: '127.0.0.1',
        directory: '',
      );
      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('502 EPSV unsupported\r\n'));
      await peer.flush();
      expect(await _readCommand(reader), 'PASV');
      final high = passive.port ~/ 256;
      final low = passive.port % 256;
      peer.add(utf8.encode('227 Passive (10,0,0,99,' + high.toString() + ',' + low.toString() + ')\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'MLSD');
      peer.add(utf8.encode('150 Opening data connection\r\n'));
      await peer.flush();
      dataPeer.add(utf8.encode('type=dir;folder\r\n'));
      await dataPeer.flush();
      await dataPeer.close();
      peer.add(utf8.encode('250 MLSD complete\r\n'));
      await peer.flush();
      expect(await future, 'type=dir;folder\r\n');
      await reader.cancel();
      await control.close();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('preserves the control session only for explicit unsupported MLSD', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final future = FtpMlsdListingSession.list(
        control: control,
        controlHost: '127.0.0.1',
        directory: '',
      );
      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||' + passive.port.toString() + '|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'MLSD');
      peer.add(utf8.encode('502 MLSD unsupported\r\n'));
      await peer.flush();
      await expectLater(future, throwsA(isA<FtpMlsdNotSupportedException>()));
      await control.sendCommand('NOOP');
      expect(await _readCommand(reader), 'NOOP');
      peer.add(utf8.encode('200 NOOP okay\r\n'));
      await peer.flush();
      expect((await control.readReply()).code, 200);
      await reader.cancel();
      await control.close();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('preserves significant leading and trailing spaces in directory paths', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final future = FtpMlsdListingSession.list(
        control: control,
        controlHost: '127.0.0.1',
        directory: '/docs/ spaced folder ',
      );
      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||' +
          passive.port.toString() + '|)\\r\\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'MLSD /docs/ spaced folder ');
      peer.add(utf8.encode('150 Opening MLSD data connection\\r\\n'));
      await peer.flush();
      dataPeer.add(utf8.encode('type=file;size=1;file.txt\\r\\n'));
      await dataPeer.flush();
      await dataPeer.close();
      peer.add(utf8.encode('226 MLSD complete\\r\\n'));
      await peer.flush();
      expect(await future, 'type=file;size=1;file.txt\\r\\n');
      await reader.cancel();
      await control.close();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('rejects traversal and command injection before network activity', () async {
      final (server, control, peer) = await _controlPair();
      await expectLater(
        FtpMlsdListingSession.list(
          control: control,
          controlHost: '127.0.0.1',
          directory: '/docs/../private',
        ),
        throwsArgumentError,
      );
      await expectLater(
        FtpMlsdListingSession.list(
          control: control,
          controlHost: '127.0.0.1',
          directory: 'docs\r\nDELE important.txt',
        ),
        throwsArgumentError,
      );
      await control.close();
      peer.destroy();
      await server.close();
    });
  });
}