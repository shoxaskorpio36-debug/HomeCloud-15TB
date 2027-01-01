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
            controlSocket.write('502 Command not implemented\r\n');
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
}
