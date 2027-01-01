import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_authenticator.dart';
import 'package:homecloud15tb/services/ftp_control_channel.dart';

Future<(ServerSocket, FtpControlChannel, Socket)> _pair() async {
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

Future<String> _command(StreamIterator<List<int>> reader) async {
  final bytes = <int>[];
  while (await reader.moveNext()) {
    bytes.addAll(reader.current);
    final text = utf8.decode(bytes);
    if (text.contains('\r\n')) return text.split('\r\n').first;
  }
  throw StateError('Control peer closed.');
}

void main() {
  group('FtpAuthenticator', () {
    test('performs USER then PASS and accepts 230', () async {
      final (server, control, peer) = await _pair();
      final reader = StreamIterator<List<int>>(peer);
      final login = FtpAuthenticator.login(
        control: control,
        username: 'home-user',
        password: 'secret-value',
      );

      expect(await _command(reader), 'USER home-user');
      peer.add(utf8.encode('331 Password required\r\n'));
      await peer.flush();
      expect(await _command(reader), 'PASS secret-value');
      peer.add(utf8.encode('230 Logged in\r\n'));
      await peer.flush();
      await login;

      await reader.cancel();
      await control.close();
      peer.destroy();
      await server.close();
    });

    test('accepts USER response 230 without sending PASS', () async {
      final (server, control, peer) = await _pair();
      final reader = StreamIterator<List<int>>(peer);
      final login = FtpAuthenticator.login(
        control: control,
        username: 'anonymous',
        password: '',
      );
      expect(await _command(reader), 'USER anonymous');
      peer.add(utf8.encode('230 Already logged in\r\n'));
      await peer.flush();
      await login;
      await reader.cancel();
      await control.close();
      peer.destroy();
      await server.close();
    });

    test('rejects PASS failure without exposing the password', () async {
      final (server, control, peer) = await _pair();
      final reader = StreamIterator<List<int>>(peer);
      const password = 'top-secret-test-password';
      final login = FtpAuthenticator.login(
        control: control,
        username: 'user',
        password: password,
      );
      expect(await _command(reader), 'USER user');
      peer.add(utf8.encode('331 Continue\r\n'));
      await peer.flush();
      expect(await _command(reader), 'PASS $password');
      peer.add(utf8.encode('530 Login incorrect\r\n'));
      await peer.flush();
      Object? failure;
      try {
        await login;
      } catch (error) {
        failure = error;
      }
      expect(failure, isA<FormatException>());
      expect(failure.toString(), isNot(contains(password)));
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      peer.destroy();
      await server.close();
    });

    test('rejects account challenge without attempting ACCT', () async {
      final (server, control, peer) = await _pair();
      final reader = StreamIterator<List<int>>(peer);
      final login = FtpAuthenticator.login(
        control: control,
        username: 'user',
        password: 'secret',
      );
      expect(await _command(reader), 'USER user');
      peer.add(utf8.encode('332 Account required\r\n'));
      await peer.flush();
      await expectLater(login, throwsFormatException);
      expect(() => control.sendCommand('NOOP'), throwsStateError);
      await reader.cancel();
      peer.destroy();
      await server.close();
    });

    test('rejects control characters before sending credentials', () async {
      final (server, control, peer) = await _pair();
      await expectLater(
        FtpAuthenticator.login(
          control: control,
          username: 'user\r\nDELE file',
          password: 'secret',
        ),
        throwsArgumentError,
      );
      await control.close();
      peer.destroy();
      await server.close();
    });
  });
}
