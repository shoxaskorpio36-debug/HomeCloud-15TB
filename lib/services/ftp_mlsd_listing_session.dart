import 'dart:convert';
import 'dart:typed_data';

import 'ftp_control_channel.dart';
import 'ftp_data_channel.dart';
import 'ftp_protocol_primitives.dart';

/// The server explicitly rejected MLSD as an unsupported command.
class FtpMlsdNotSupportedException implements Exception {
  const FtpMlsdNotSupportedException(this.replyCode);
  final int replyCode;
}

/// Performs a bounded RFC 3659 MLSD listing on an authenticated FTP session.
///
/// This helper is deliberately separate from file transfers. It uses the
/// existing serialized control channel and passive data-channel primitives;
/// it does not authenticate, enable FTPS, or mutate remote resources.
class FtpMlsdListingSession {
  FtpMlsdListingSession._();

  static Future<String> list({
    required FtpControlChannel control,
    required String controlHost,
    required String directory,
    Duration replyTimeout = const Duration(seconds: 30),
    Duration dataConnectTimeout = const Duration(seconds: 10),
    Duration idleTimeout = const Duration(seconds: 30),
    int maxBytes = 4 * 1024 * 1024,
  }) => control.withTransaction(() async {
    final requested = directory.trim().replaceAll(String.fromCharCode(92), '/');
    final normalized = requested == '.'
        ? ''
        : requested.replaceAll(RegExp(r'/+
    if (controlHost.trim().isEmpty ||
        replyTimeout <= Duration.zero ||
        dataConnectTimeout <= Duration.zero ||
        idleTimeout <= Duration.zero ||
        maxBytes < 0 ||
        normalized.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        normalized.split('/').any((part) => part == '.' || part == '..')) {
      throw ArgumentError('Invalid FTP MLSD parameters.');
    }
    final command = normalized.isEmpty ? 'MLSD' : 'MLSD ' + normalized;
    if (command.length > 510) {
      throw ArgumentError('FTP MLSD command is too long.');
    }

    FtpDataChannel? data;
    try {
      await control.sendCommand('EPSV');
      final epsv = await control.readReply(timeout: replyTimeout);
      late final FtpPassiveEndpoint endpoint;
      if (epsv.code == 229) {
        endpoint = FtpPassiveEndpoint.parseEpsv(
          epsv.lines.single,
          controlHost: controlHost,
        );
      } else if (const {500, 501, 502, 504, 522}.contains(epsv.code)) {
        await control.sendCommand('PASV');
        final pasv = await control.readReply(timeout: replyTimeout);
        if (pasv.code != 227) {
          throw FormatException('FTP PASV failed (reply ' + pasv.code.toString() + ').');
        }
        endpoint = FtpPassiveEndpoint.parsePasv(
          pasv.lines.single,
          controlHost: controlHost,
        );
      } else {
        throw FormatException('FTP EPSV failed (reply ' + epsv.code.toString() + ').');
      }

      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );
      await control.sendCommand(command);
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (const {500, 501, 502, 504}.contains(preliminary.code)) {
        data.destroy();
        data = null;
        throw FtpMlsdNotSupportedException(preliminary.code);
      }
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP MLSD was not accepted (reply ' + preliminary.code.toString() + ').',
        );
      }

      final bytes = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in data.stream.timeout(idleTimeout)) {
        if (chunk.length > maxBytes - total) {
          throw const FormatException('FTP MLSD listing exceeded its byte limit.');
        }
        bytes.add(chunk);
        total += chunk.length;
      }
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP MLSD did not complete (reply ' + completion.code.toString() + ').',
        );
      }
      return utf8.decode(bytes.takeBytes(), allowMalformed: false);
    } catch (error) {
      data?.destroy();
      if (error is FtpMlsdNotSupportedException) rethrow;
      await control.close();
      rethrow;
    }
  });
}), '');
    if (controlHost.trim().isEmpty ||
        replyTimeout <= Duration.zero ||
        dataConnectTimeout <= Duration.zero ||
        idleTimeout <= Duration.zero ||
        maxBytes < 0 ||
        normalized.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        normalized.split('/').any((part) => part == '.' || part == '..')) {
      throw ArgumentError('Invalid FTP MLSD parameters.');
    }
    final command = normalized.isEmpty ? 'MLSD' : 'MLSD ' + normalized;
    if (command.length > 510) {
      throw ArgumentError('FTP MLSD command is too long.');
    }

    FtpDataChannel? data;
    try {
      await control.sendCommand('EPSV');
      final epsv = await control.readReply(timeout: replyTimeout);
      late final FtpPassiveEndpoint endpoint;
      if (epsv.code == 229) {
        endpoint = FtpPassiveEndpoint.parseEpsv(
          epsv.lines.single,
          controlHost: controlHost,
        );
      } else if (const {500, 501, 502, 504, 522}.contains(epsv.code)) {
        await control.sendCommand('PASV');
        final pasv = await control.readReply(timeout: replyTimeout);
        if (pasv.code != 227) {
          throw FormatException('FTP PASV failed (reply ' + pasv.code.toString() + ').');
        }
        endpoint = FtpPassiveEndpoint.parsePasv(
          pasv.lines.single,
          controlHost: controlHost,
        );
      } else {
        throw FormatException('FTP EPSV failed (reply ' + epsv.code.toString() + ').');
      }

      data = await FtpDataChannel.connectPassive(
        controlHost: controlHost,
        endpoint: endpoint,
        timeout: dataConnectTimeout,
      );
      await control.sendCommand(command);
      final preliminary = await control.readReply(timeout: replyTimeout);
      if (const {500, 501, 502, 504}.contains(preliminary.code)) {
        data.destroy();
        data = null;
        throw FtpMlsdNotSupportedException(preliminary.code);
      }
      if (preliminary.code != 125 && preliminary.code != 150) {
        throw FormatException(
          'FTP MLSD was not accepted (reply ' + preliminary.code.toString() + ').',
        );
      }

      final bytes = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in data.stream.timeout(idleTimeout)) {
        if (chunk.length > maxBytes - total) {
          throw const FormatException('FTP MLSD listing exceeded its byte limit.');
        }
        bytes.add(chunk);
        total += chunk.length;
      }
      await data.close();
      data = null;
      final completion = await control.readReply(timeout: replyTimeout);
      if (completion.code != 226 && completion.code != 250) {
        throw FormatException(
          'FTP MLSD did not complete (reply ' + completion.code.toString() + ').',
        );
      }
      return utf8.decode(bytes.takeBytes(), allowMalformed: false);
    } catch (error) {
      data?.destroy();
      if (error is FtpMlsdNotSupportedException) rethrow;
      await control.close();
      rethrow;
    }
  });
}