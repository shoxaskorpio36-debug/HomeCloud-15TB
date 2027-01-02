import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_control_channel.dart';
import 'package:homecloud15tb/services/ftp_transfer_session.dart';

Future<(ServerSocket, FtpControlChannel, Socket)> _controlPair() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final accepted = server.first;
  final connecting = FtpControlChannel.connect(
    InternetAddress.loopbackIPv4.address, server.port,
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
  group('FtpTransferSession', () {
    test('downloads with EPSV RETR and validates final 226', () async {
      final (controlServer, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final file = File('${Directory.systemTemp.path}/ftp-retr-${DateTime.now().microsecondsSinceEpoch}.bin');
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.download('/remote.bin', file.openWrite(), closeSink: true);

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'RETR /remote.bin');
      peer.add(utf8.encode('150 Opening data connection\r\n'));
      await peer.flush();
      dataPeer.add([1, 2, 3, 4]);
      await dataPeer.flush();
      await dataPeer.close();
      peer.add(utf8.encode('226 Transfer complete\r\n'));
      await peer.flush();
      expect(await future, 4);
      // Completion reply is consumed before the transfer future resolves.
      expect(await file.readAsBytes(), [1, 2, 3, 4]);
      await file.delete();
      dataPeer.destroy();
      await reader.cancel();
      await control.close();
      peer.destroy();
      await passive.close();
      await controlServer.close();
    });

    test('falls back to PASV when the server does not support EPSV', () async {
      final (controlServer, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final file = File('${Directory.systemTemp.path}/ftp-pasv-${DateTime.now().microsecondsSinceEpoch}.bin');
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.download('/legacy.bin', file.openWrite(), closeSink: true);

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('502 EPSV is not implemented\r\n'));
      await peer.flush();

      expect(await _readCommand(reader), 'PASV');
      final portHigh = passive.port ~/ 256;
      final portLow = passive.port % 256;
      peer.add(utf8.encode(
        '227 Entering Passive Mode (10,0,0,99,$portHigh,$portLow)\r\n',
      ));
      await peer.flush();

      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'RETR /legacy.bin');
      peer.add(utf8.encode('150 Opening data connection\r\n'));
      await peer.flush();
      dataPeer.add([5, 4, 3, 2, 1]);
      await dataPeer.flush();
      await dataPeer.close();
      peer.add(utf8.encode('226 Transfer complete\r\n'));
      await peer.flush();

      expect(await future, 5);
      expect(await file.readAsBytes(), [5, 4, 3, 2, 1]);
      await file.delete();
      dataPeer.destroy();
      await reader.cancel();
      await control.close();
      peer.destroy();
      await passive.close();
      await controlServer.close();
    });

    test('uploads with EPSV STOR and validates final 250', () async {
      final (controlServer, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.upload(
        '/upload.bin',
        Stream<List<int>>.fromIterable([[1, 2], [3, 4]]),
      );

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOR /upload.bin');
      peer.add(utf8.encode('150 Opening data connection\r\n'));
      await peer.flush();
      final bytes = await dataPeer.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      expect(bytes, [1, 2, 3, 4]);
      peer.add(utf8.encode('250 Requested file action okay\r\n'));
      await peer.flush();
      expect(await future, 4);
      await reader.cancel();
      await control.close();
      peer.destroy();
      await passive.close();
      await controlServer.close();
    });


    test(
      'connects, authenticates, then downloads on the same control session',
      () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final acceptedControl = server.first;
      final connecting = FtpTransferSession.connectAuthenticated(
        host: InternetAddress.loopbackIPv4.address,
        port: server.port,
        username: 'home-user',
        password: 'secret-value',
      );
      final peer = await acceptedControl;
      // Let the client finish Socket.connect and attach its single reader
      // before the server emits the greeting in this loopback test.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      peer.add(utf8.encode('220 Ready\r\n'));
      await peer.flush();
      final reader = StreamIterator<List<int>>(peer);

      expect(await _readCommand(reader), 'USER home-user');
      peer.add(utf8.encode('331 Password required\r\n'));
      await peer.flush();
      expect(await _readCommand(reader), 'PASS secret-value');
      peer.add(utf8.encode('230 Logged in\r\n'));
      await peer.flush();

      final session = await connecting;
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final acceptedData = passive.first;
      final file = File('${Directory.systemTemp.path}/ftp-auth-retr-${DateTime.now().microsecondsSinceEpoch}.bin');
      final download = session.download('/after-login.bin', file.openWrite(), closeSink: true);

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await acceptedData;
      expect(await _readCommand(reader), 'RETR /after-login.bin');
      peer.add(utf8.encode('150 Opening data connection\r\n'));
      await peer.flush();
      dataPeer.add([7, 8, 9]);
      await dataPeer.flush();
      await dataPeer.close();
      peer.add(utf8.encode('226 Transfer complete\r\n'));
      await peer.flush();

      expect(await download, 3);
      expect(await file.readAsBytes(), [7, 8, 9]);
      await file.delete();
      await reader.cancel();
      await session.control.close();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('uploads with STOU and returns only the server-confirmed unique name', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final payload = [9, 8, 7, 6];
      final future = transfer.uploadUnique(
        directory: '/uploads',
        source: Stream<List<int>>.fromIterable([payload.sublist(0, 2), payload.sublist(2)]),
        maxBytes: payload.length,
      );

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOU /uploads');
      peer.add(utf8.encode('150 FILE: unique-0001.bin\r\n'));
      await peer.flush();
      final received = await dataPeer.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));
      expect(received, payload);
      peer.add(utf8.encode('226 Transfer complete\r\n'));
      await peer.flush();

      final result = await future;
      expect(result.remotePath, '/uploads/unique-0001.bin');
      expect(result.bytes, payload.length);
      await reader.cancel();
      await control.close();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('rejects STOU reply without an explicit unique filename', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.uploadUnique(
        directory: '/uploads',
        source: Stream<List<int>>.empty(),
      );
      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOU /uploads');
      peer.add(utf8.encode('150 Opening unique data connection\r\n'));
      await peer.flush();
      await expectLater(future, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      dataPeer.destroy();
      await reader.cancel();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('rejects a RETR command without preliminary acceptance', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.download('/missing.bin', File('/tmp/ftp-no-file').openWrite());
      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'RETR /missing.bin');
      peer.add(utf8.encode('550 File unavailable\r\n'));
      await peer.flush();
      await expectLater(future, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      dataPeer.destroy();
      await reader.cancel();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('rejects parent traversal in unique upload directory before network commands', () async {
      final (server, control, peer) = await _controlPair();
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');

      await expectLater(
        transfer.uploadUnique(
          directory: '/uploads/../outside',
          source: Stream<List<int>>.empty(),
        ),
        throwsArgumentError,
      );

      await control.close();
      peer.destroy();
      await server.close();
    });

    test('rejects invalid remote path before network commands', () async {
      final (server, control, peer) = await _controlPair();
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      await expectLater(
        transfer.download('/bad\r\nDELE x', File('/tmp/ftp-invalid').openWrite()),
        throwsArgumentError,
      );
      await control.close();
      peer.destroy();
      await server.close();
    });

    test('rejects unsuccessful final transfer reply and closes control', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.upload('/x', Stream<List<int>>.empty());
      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOR /x');
      peer.add(utf8.encode('150 Data connection open\r\n'));
      await peer.flush();
      await dataPeer.drain<void>();
      peer.add(utf8.encode('451 Local error\r\n'));
      await peer.flush();
      await expectLater(future, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('closes data and control channels when STOU source exceeds byte limit', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.uploadUnique(
        directory: '/uploads',
        source: Stream<List<int>>.value([1, 2, 3]),
        maxBytes: 2,
      );

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOU /uploads');
      peer.add(utf8.encode('150 FILE: oversized.bin\r\n'));
      await peer.flush();

      await expectLater(future, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });
  });

    test('rejects STOU filename reported outside the requested directory', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.uploadUnique(
        directory: '/uploads',
        source: Stream<List<int>>.value([1, 2, 3]),
      );

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOU /uploads');
      peer.add(utf8.encode('150 FILE: /outside/unique.bin\r\n'));
      await peer.flush();

      await expectLater(future, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });


    test('closes control channel when STOU final completion is rejected', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.uploadUnique(
        directory: '/uploads',
        source: Stream<List<int>>.value([1, 2, 3]),
      );

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOU /uploads');
      peer.add(utf8.encode('150 FILE: /uploads/failed.bin\r\n'));
      await peer.flush();

      final received = await dataPeer.fold<List<int>>(
        <int>[],
        (all, chunk) => all..addAll(chunk),
      );
      expect(received, [1, 2, 3]);
      peer.add(utf8.encode('550 Upload rejected\r\n'));
      await peer.flush();

      await expectLater(future, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('rejects STOU filename that is a parent-directory token', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
      final future = transfer.uploadUnique(
        directory: '/uploads',
        source: Stream<List<int>>.value([1, 2, 3]),
      );

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'STOU /uploads');
      peer.add(utf8.encode('150 FILE: /uploads/..\r\n'));
      await peer.flush();

      await expectLater(future, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });


  test('rejects STOU reply containing multiple candidate filenames', () async {
    final (server, control, peer) = await _controlPair();
    final reader = StreamIterator<List<int>>(peer);
    final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = passive.first;
    final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
    final future = transfer.uploadUnique(
      directory: '/uploads',
      source: Stream<List<int>>.value([1, 2, 3]),
    );

    expect(await _readCommand(reader), 'EPSV');
    peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
    await peer.flush();
    final dataPeer = await accepted;
    expect(await _readCommand(reader), 'STOU /uploads');
    peer.add(utf8.encode(
      '150-Unique file allocation\r\n'
      ' FILE: /uploads/first.bin\r\n'
      ' FILE: /uploads/second.bin\r\n'
      '150 Allocation details complete\r\n',
    ));
    await peer.flush();

    await expectLater(future, throwsFormatException);
    expect(() => control.sendCommand('NOOP'), throwsStateError);
    await reader.cancel();
    dataPeer.destroy();
    peer.destroy();
    await passive.close();
    await server.close();
  });

  test('does not treat explanatory text containing FILE as a filename field', () async {
    final (server, control, peer) = await _controlPair();
    final reader = StreamIterator<List<int>>(peer);
    final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = passive.first;
    final transfer = FtpTransferSession(control: control, controlHost: '127.0.0.1');
    final future = transfer.uploadUnique(
      directory: '/uploads',
      source: Stream<List<int>>.value([1, 2, 3]),
    );

    expect(await _readCommand(reader), 'EPSV');
    peer.add(utf8.encode('229 Entering Extended Passive Mode (|||${passive.port}|)\r\n'));
    await peer.flush();
    final dataPeer = await accepted;
    expect(await _readCommand(reader), 'STOU /uploads');
    peer.add(utf8.encode('150 Allocation note: FILE: /uploads/fake.bin\r\n'));
    await peer.flush();

    await expectLater(future, throwsFormatException);
    expect(() => control.sendCommand('NOOP'), throwsStateError);
    await reader.cancel();
    dataPeer.destroy();
    peer.destroy();
    await passive.close();
    await server.close();
  });


  group('FtpTransferSession.listMlsd', () {
    test('requests MLSD over EPSV and returns the bounded UTF-8 listing', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(
        control: control,
        controlHost: '127.0.0.1',
      );
      final future = transfer.listMlsd(directory: '/docs');

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode(
        '229 Entering Extended Passive Mode (|||' + passive.port.toString() + '|)\r\n',
      ));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'MLSD /docs');
      peer.add(utf8.encode('150 Opening MLSD data connection\r\n'));
      await peer.flush();
      dataPeer.add(utf8.encode(
        'type=file;size=3;modify=20270102030405;hello.txt\r\n',
      ));
      await dataPeer.flush();
      await dataPeer.close();
      peer.add(utf8.encode('226 MLSD complete\r\n'));
      await peer.flush();

      expect(await future, 'type=file;size=3;modify=20270102030405;hello.txt\r\n');
      await reader.cancel();
      await control.close();
      dataPeer.destroy();
      peer.destroy();
      await passive.close();
      await server.close();
    });

    test('keeps control session usable when MLSD is explicitly unsupported', () async {
      final (server, control, peer) = await _controlPair();
      final reader = StreamIterator<List<int>>(peer);
      final passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = passive.first;
      final transfer = FtpTransferSession(
        control: control,
        controlHost: '127.0.0.1',
      );
      final future = transfer.listMlsd();

      expect(await _readCommand(reader), 'EPSV');
      peer.add(utf8.encode(
        '229 Entering Extended Passive Mode (|||' + passive.port.toString() + '|)\r\n',
      ));
      await peer.flush();
      final dataPeer = await accepted;
      expect(await _readCommand(reader), 'MLSD');
      peer.add(utf8.encode('502 MLSD is not implemented\r\n'));
      await peer.flush();

      await expectLater(
        future,
        throwsA(isA<FtpMlsdNotSupportedException>()),
      );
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

    test('rejects traversal before opening a data connection', () async {
      final (server, control, peer) = await _controlPair();
      final transfer = FtpTransferSession(
        control: control,
        controlHost: '127.0.0.1',
      );
      await expectLater(
        transfer.listMlsd(directory: '/docs/../private'),
        throwsArgumentError,
      );
      await control.close();
      peer.destroy();
      await server.close();
    });
  });

}