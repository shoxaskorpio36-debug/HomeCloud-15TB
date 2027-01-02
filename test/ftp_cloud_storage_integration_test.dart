import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/cloud_storage_service.dart';

void main() {
  test('CloudStorageService downloads FTP files through authenticated streaming session', () async {
    final controlServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final payload = List<int>.generate(8193, (index) => index % 251);
    final commands = <String>[];
    final serverDone = Completer<void>();
    ServerSocket? passiveServer;

    controlServer.listen((controlSocket) async {
      try {
        controlSocket.write('220 HomeCloud test FTP ready\r\n');
        await controlSocket.flush();

        await for (final command in utf8.decoder
            .bind(controlSocket)
            .transform(const LineSplitter())) {
          commands.add(command);
          if (command.startsWith('USER ')) {
            controlSocket.write('331 Password required\r\n');
          } else if (command.startsWith('PASS ')) {
            controlSocket.write('230 Login successful\r\n');
          } else if (command == 'EPSV') {
            passiveServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            controlSocket.write(
              '229 Entering Extended Passive Mode (|||\u0000${passiveServer!.port}|)\r\n'
                  .replaceFirst('\u0000', ''),
            );
          } else if (command.startsWith('RETR ')) {
            controlSocket.write('150 Opening data connection\r\n');
            await controlSocket.flush();
            final dataSocket = await passiveServer!.first.timeout(
              const Duration(seconds: 5),
            );
            dataSocket.add(payload);
            await dataSocket.flush();
            await dataSocket.close();
            await passiveServer!.close();
            controlSocket.write('226 Transfer complete\r\n');
          } else if (command == 'QUIT') {
            controlSocket.write('221 Goodbye\r\n');
            await controlSocket.flush();
            break;
          } else {
            controlSocket.write('502 Command not implemented: $command\r\n');
          }
          await controlSocket.flush();
        }
        await controlSocket.close();
        serverDone.complete();
      } catch (error, stack) {
        if (!serverDone.isCompleted) serverDone.completeError(error, stack);
        controlSocket.destroy();
      } finally {
        await passiveServer?.close();
      }
    });

    final tempDir = await Directory.systemTemp.createTemp('homecloud-ftp-service-');
    try {
      final destination = '${tempDir.path}/download.bin';
      final progress = <(int, int?)>[];
      final result = await CloudStorageService().downloadFile(
        CloudConnection(
          protocol: CloudProtocol.ftp,
          host: InternetAddress.loopbackIPv4.address,
          port: controlServer.port,
          username: 'home-user',
          password: 'secret',
          path: '/share',
        ),
        remotePath: 'nested/file.bin',
        destinationPath: destination,
        expectedSizeBytes: payload.length,
        onProgress: (received, total) => progress.add((received, total)),
      );

      expect(await result.readAsBytes(), payload);
      expect(commands, contains('USER home-user'));
      expect(commands, contains('PASS secret'));
      expect(commands, contains('RETR /share/nested/file.bin'));
      expect(commands.last, 'QUIT');
      expect(progress, [(payload.length, payload.length)]);
      await serverDone.future.timeout(const Duration(seconds: 5));
    } finally {
      await passiveServer?.close();
      await controlServer.close();
      await tempDir.delete(recursive: true);
    }
  });

  test('CloudStorageService uploads FTP files with STOU and verifies remote SHA-256', () async {
    final controlServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final tempDir = await Directory.systemTemp.createTemp('homecloud-ftp-upload-');
    final payload = List<int>.generate(4097, (index) => (index * 7) % 253);
    final source = File('${tempDir.path}/source.bin');
    await source.writeAsBytes(payload);
    final commands = <String>[];
    final serverDone = Completer<void>();
    ServerSocket? passiveServer;
    var transferCount = 0;

    controlServer.listen((controlSocket) async {
      try {
        controlSocket.write('220 HomeCloud test FTP ready\r\n');
        await controlSocket.flush();

        await for (final command in utf8.decoder
            .bind(controlSocket)
            .transform(const LineSplitter())) {
          commands.add(command);
          if (command.startsWith('USER ')) {
            controlSocket.write('331 Password required\r\n');
          } else if (command.startsWith('PASS ')) {
            controlSocket.write('230 Login successful\r\n');
          } else if (command == 'EPSV') {
            transferCount++;
            passiveServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            controlSocket.write(
              '229 Entering Extended Passive Mode (|||${passiveServer!.port}|)\r\n',
            );
          } else if (command == 'STOU /share/inbox') {
            controlSocket.write('150 FILE: /share/inbox/generated.bin\r\n');
            await controlSocket.flush();
            final dataSocket = await passiveServer!.first.timeout(
              const Duration(seconds: 5),
            );
            final received = <int>[];
            await for (final chunk in dataSocket) {
              received.addAll(chunk);
            }
            expect(received, payload);
            await passiveServer!.close();
            controlSocket.write('226 Transfer complete\r\n');
          } else if (command == 'RETR /share/inbox/generated.bin') {
            controlSocket.write('150 Opening data connection\r\n');
            await controlSocket.flush();
            final dataSocket = await passiveServer!.first.timeout(
              const Duration(seconds: 5),
            );
            dataSocket.add(payload);
            await dataSocket.flush();
            await dataSocket.close();
            await passiveServer!.close();
            controlSocket.write('226 Transfer complete\r\n');
          } else if (command == 'QUIT') {
            controlSocket.write('221 Goodbye\r\n');
            await controlSocket.flush();
            break;
          } else {
            controlSocket.write('502 Command not implemented\r\n');
          }
          await controlSocket.flush();
        }
        await controlSocket.close();
        if (!serverDone.isCompleted) serverDone.complete();
      } catch (error, stack) {
        if (!serverDone.isCompleted) serverDone.completeError(error, stack);
        controlSocket.destroy();
      } finally {
        await passiveServer?.close();
      }
    });

    try {
      final progress = <(int, int)>[];
      final remotePath = await CloudStorageService().uploadUniqueFile(
        CloudConnection(
          protocol: CloudProtocol.ftp,
          host: InternetAddress.loopbackIPv4.address,
          port: controlServer.port,
          username: 'home-user',
          password: 'secret',
          path: '/share',
        ),
        localFile: source,
        remoteDirectory: 'inbox',
        onProgress: (sent, total) => progress.add((sent, total)),
      );

      expect(remotePath, '/share/inbox/generated.bin');
      expect(commands, contains('USER home-user'));
      expect(commands, contains('PASS secret'));
      expect(commands, contains('STOU /share/inbox'));
      expect(commands, contains('RETR /share/inbox/generated.bin'));
      expect(commands.last, 'QUIT');
      expect(transferCount, 2);
      expect(progress, [(payload.length, payload.length)]);
      await serverDone.future.timeout(const Duration(seconds: 5));
    } finally {
      await passiveServer?.close();
      await controlServer.close();
      await tempDir.delete(recursive: true);
    }
  });

  test('CloudStorageService lists FTP directories through MLSD', () async {
    final controlServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final commands = <String>[];
    final serverDone = Completer<void>();
    ServerSocket? passiveServer;

    controlServer.listen((controlSocket) async {
      try {
        controlSocket.write('220 HomeCloud test FTP ready\r\n');
        await controlSocket.flush();
        await for (final command in utf8.decoder
            .bind(controlSocket)
            .transform(const LineSplitter())) {
          commands.add(command);
          if (command.startsWith('USER ')) {
            controlSocket.write('331 Password required\r\n');
          } else if (command.startsWith('PASS ')) {
            controlSocket.write('230 Login successful\r\n');
          } else if (command == 'EPSV') {
            passiveServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            controlSocket.write('229 Entering Extended Passive Mode (|||' +
                passiveServer!.port.toString() + '|)\r\n');
          } else if (command == 'MLSD /share/docs') {
            controlSocket.write('150 Opening MLSD data connection\r\n');
            await controlSocket.flush();
            final dataSocket = await passiveServer!.first.timeout(
              const Duration(seconds: 5),
            );
            dataSocket.add(utf8.encode(
              'type=file;size=12;modify=20270102030405; report.txt\r\n'
              'type=dir; folder\r\n',
            ));
            await dataSocket.flush();
            await dataSocket.close();
            await passiveServer!.close();
            controlSocket.write('226 MLSD complete\r\n');
          } else if (command == 'QUIT') {
            controlSocket.write('221 Goodbye\r\n');
            await controlSocket.flush();
            break;
          } else {
            controlSocket.write('502 Command not implemented\r\n');
          }
          await controlSocket.flush();
        }
        await controlSocket.close();
        if (!serverDone.isCompleted) serverDone.complete();
      } catch (error, stack) {
        if (!serverDone.isCompleted) serverDone.completeError(error, stack);
        controlSocket.destroy();
      } finally {
        await passiveServer?.close();
      }
    });

    try {
      final entries = await CloudStorageService().listDirectory(
        CloudConnection(
          protocol: CloudProtocol.ftp,
          host: InternetAddress.loopbackIPv4.address,
          port: controlServer.port,
          username: 'home-user',
          password: 'secret',
          path: '/share',
        ),
        directory: 'docs',
      );

      expect(commands, contains('USER home-user'));
      expect(commands, contains('PASS secret'));
      expect(commands, contains('EPSV'));
      expect(commands, contains('MLSD /share/docs'));
      expect(commands.last, 'QUIT');
      expect(entries, hasLength(2));
      expect(entries[0].name, 'report.txt');
      expect(entries[0].path, 'docs/report.txt');
      expect(entries[0].sizeBytes, 12);
      expect(entries[1].name, 'folder');
      expect(entries[1].isDirectory, isTrue);
      await serverDone.future.timeout(const Duration(seconds: 5));
    } finally {
      await passiveServer?.close();
      await controlServer.close();
    }
  });


  test('CloudStorageService does not fall back when MLSD fails for a reason other than unsupported command', () async {
    final controlServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final commands = <String>[];
    final serverDone = Completer<void>();
    ServerSocket? passiveServer;
    Socket? dataSocket;

    controlServer.listen((controlSocket) async {
      try {
        controlSocket.write('220 HomeCloud test FTP ready\r\n');
        await controlSocket.flush();
        await for (final command in utf8.decoder
            .bind(controlSocket)
            .transform(const LineSplitter())) {
          commands.add(command);
          if (command.startsWith('USER ')) {
            controlSocket.write('331 Password required\r\n');
          } else if (command.startsWith('PASS ')) {
            controlSocket.write('230 Login successful\r\n');
          } else if (command == 'EPSV') {
            passiveServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            controlSocket.write('229 Entering Extended Passive Mode (|||' +
                passiveServer!.port.toString() + '|)\r\n');
          } else if (command == 'MLSD /share/private') {
            dataSocket = await passiveServer!.first.timeout(
              const Duration(seconds: 5),
            );
            controlSocket.write('550 Permission denied\r\n');
          } else {
            controlSocket.write('502 Command not implemented\r\n');
          }
          await controlSocket.flush();
        }
        if (!serverDone.isCompleted) serverDone.complete();
      } catch (error, stack) {
        if (!serverDone.isCompleted) serverDone.completeError(error, stack);
        controlSocket.destroy();
      } finally {
        dataSocket?.destroy();
        await passiveServer?.close();
      }
    });

    try {
      await expectLater(
        CloudStorageService().listDirectory(
          CloudConnection(
            protocol: CloudProtocol.ftp,
            host: InternetAddress.loopbackIPv4.address,
            port: controlServer.port,
            username: 'home-user',
            password: 'secret',
            path: '/share',
          ),
          directory: 'private',
        ),
        throwsA(isA<FormatException>()),
      );

      expect(commands, contains('USER home-user'));
      expect(commands, contains('PASS secret'));
      expect(commands, contains('EPSV'));
      expect(commands, contains('MLSD /share/private'));
      expect(commands, isNot(contains('SYST')));
      expect(commands, isNot(contains('TYPE I')));
      expect(commands, hasLength(4));
      await serverDone.future.timeout(const Duration(seconds: 5));
    } finally {
      dataSocket?.destroy();
      await passiveServer?.close();
      await controlServer.close();
    }
  });

  test('CloudStorageService testAndList uses the MLSD-backed FTP listing', () async {
    final controlServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final commands = <String>[];
    final serverDone = Completer<void>();
    ServerSocket? passiveServer;

    controlServer.listen((controlSocket) async {
      try {
        controlSocket.write('220 HomeCloud test FTP ready\r\n');
        await controlSocket.flush();
        await for (final command in utf8.decoder
            .bind(controlSocket)
            .transform(const LineSplitter())) {
          commands.add(command);
          if (command.startsWith('USER ')) {
            controlSocket.write('331 Password required\r\n');
          } else if (command.startsWith('PASS ')) {
            controlSocket.write('230 Login successful\r\n');
          } else if (command == 'EPSV') {
            passiveServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            controlSocket.write('229 Entering Extended Passive Mode (|||' +
                passiveServer!.port.toString() + '|)\r\n');
          } else if (command == 'MLSD /share') {
            controlSocket.write('150 Opening MLSD data connection\r\n');
            await controlSocket.flush();
            final dataSocket = await passiveServer!.first.timeout(
              const Duration(seconds: 5),
            );
            dataSocket.add(utf8.encode(
              'type=file;size=5; hello.txt\r\n'
              'type=dir; photos\r\n',
            ));
            await dataSocket.flush();
            await dataSocket.close();
            await passiveServer!.close();
            controlSocket.write('226 MLSD complete\r\n');
          } else if (command == 'QUIT') {
            controlSocket.write('221 Goodbye\r\n');
            await controlSocket.flush();
            break;
          } else {
            controlSocket.write('502 Command not implemented\r\n');
          }
          await controlSocket.flush();
        }
        if (!serverDone.isCompleted) serverDone.complete();
      } catch (error, stack) {
        if (!serverDone.isCompleted) serverDone.completeError(error, stack);
        controlSocket.destroy();
      } finally {
        await passiveServer?.close();
      }
    });

    try {
      final names = await CloudStorageService().testAndList(
        CloudConnection(
          protocol: CloudProtocol.ftp,
          host: InternetAddress.loopbackIPv4.address,
          port: controlServer.port,
          username: 'home-user',
          password: 'secret',
          path: '/share',
        ),
      );

      expect(names, ['hello.txt', 'photos']);
      expect(commands, contains('MLSD /share'));
      expect(commands, isNot(contains('SYST')));
      expect(commands.last, 'QUIT');
      await serverDone.future.timeout(const Duration(seconds: 5));
    } finally {
      await passiveServer?.close();
      await controlServer.close();
    }
  });

  test('CloudStorageService falls back to LIST when the FTP server rejects MLSD', () async {
    final controlServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final commands = <String>[];
    final serverDone = Completer<void>();
    final acceptedConnections = <Socket>[];
    ServerSocket? passiveServer;
    var controlConnectionCount = 0;

    controlServer.listen((controlSocket) async {
      final connectionNumber = ++controlConnectionCount;
      acceptedConnections.add(controlSocket);
      try {
        controlSocket.write('220 HomeCloud test FTP ready\r\n');
        await controlSocket.flush();
        await for (final command in utf8.decoder
            .bind(controlSocket)
            .transform(const LineSplitter())) {
          commands.add(command);
          if (command.startsWith('USER ')) {
            controlSocket.write('331 Password required\r\n');
          } else if (command.startsWith('PASS ')) {
            controlSocket.write('230 Login successful\r\n');
          } else if (command == 'EPSV') {
            await passiveServer?.close();
            passiveServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            controlSocket.write('229 Entering Extended Passive Mode (|||${passiveServer!.port}|)\r\n');
          } else if (command == 'PASV') {
            await passiveServer?.close();
            passiveServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            final port = passiveServer!.port;
            controlSocket.write('227 Entering Passive Mode (127,0,0,1,${port >> 8},${port & 255})\r\n');
          } else if (connectionNumber == 1 && command == 'MLSD /share/docs') {
            controlSocket.write('500 MLSD is not supported\r\n');
          } else if (connectionNumber == 2 && command.toUpperCase().startsWith('LIST')) {
            controlSocket.write('150 Opening LIST data connection\r\n');
            await controlSocket.flush();
            final dataSocket = await passiveServer!.first.timeout(const Duration(seconds: 5));
            dataSocket.add(utf8.encode(
              '-rw-r--r-- 1 owner group 12 Jan 02 03:04 report.txt\r\n'
              'drwxr-xr-x 2 owner group 0 Jan 02 03:04 folder\r\n',
            ));
            await dataSocket.flush();
            await dataSocket.close();
            await passiveServer!.close();
            controlSocket.write('226 LIST complete\r\n');
          } else if (command == 'SYST') {
            controlSocket.write('215 UNIX Type: L8\r\n');
          } else if (command.startsWith('TYPE ')) {
            controlSocket.write('200 Transfer type accepted\r\n');
          } else if (command == 'PWD') {
            controlSocket.write('257 "/share/docs" is current directory\r\n');
          } else if (command.startsWith('CWD ')) {
            controlSocket.write('250 Directory changed\r\n');
          } else if (command == 'QUIT') {
            controlSocket.write('221 Goodbye\r\n');
            await controlSocket.flush();
            break;
          } else {
            controlSocket.write('502 Command not implemented: $command\r\n');
          }
          await controlSocket.flush();
        }
        await controlSocket.close();
        if (connectionNumber == 2 && !serverDone.isCompleted) serverDone.complete();
      } catch (error, stack) {
        if (!serverDone.isCompleted) serverDone.completeError(error, stack);
        controlSocket.destroy();
      } finally {
        await passiveServer?.close();
      }
    });

    try {
      final entries = await CloudStorageService().listDirectory(
        CloudConnection(
          protocol: CloudProtocol.ftp,
          host: InternetAddress.loopbackIPv4.address,
          port: controlServer.port,
          username: 'home-user',
          password: 'secret',
          path: '/share',
        ),
        directory: 'docs',
      );

      expect(controlConnectionCount, 2);
      expect(commands, contains('MLSD /share/docs'));
      expect(commands.any((command) => command.toLowerCase() == 'list /share/docs'), isTrue);
      expect(commands.where((command) => command.startsWith('MLSD')).length, 1);
      expect(entries, hasLength(2));
      expect(entries.map((entry) => entry.name), containsAll(['report.txt', 'folder']));
      expect(entries.firstWhere((entry) => entry.name == 'report.txt').sizeBytes, 12);
      await serverDone.future.timeout(const Duration(seconds: 5));
    } finally {
      for (final socket in acceptedConnections) {
        socket.destroy();
      }
      await passiveServer?.close();
      await controlServer.close();
    }
  });
}