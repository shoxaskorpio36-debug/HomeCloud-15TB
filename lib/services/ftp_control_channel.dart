import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ftp_control_line_buffer.dart';
import 'ftp_protocol_primitives.dart';

/// Single-reader FTP control connection.
///
/// Commands and replies must be used sequentially. This class intentionally
/// does not implement authentication, TLS, or data transfers.
class FtpControlChannel {
  FtpControlChannel._(this._socket) : _chunks = StreamIterator(_socket) {
    _socket.setOption(SocketOption.tcpNoDelay, true);
  }

  final Socket _socket;
  final StreamIterator<List<int>> _chunks;
  final FtpControlLineBuffer _buffer = FtpControlLineBuffer();
  final List<String> _pendingLines = <String>[];
  bool _closed = false;
  Future<void> _transactionTail = Future<void>.value();
  late final FtpReply greeting;

  static Future<FtpControlChannel> connect(
    String host,
    int port, {
    Duration timeout = const Duration(seconds: 10),
    Duration greetingTimeout = const Duration(seconds: 10),
  }) async {
    if (host.trim().isEmpty || port < 1 || port > 65535) {
      throw ArgumentError('Invalid FTP control endpoint.');
    }
    final socket = await Socket.connect(host, port, timeout: timeout);
    final channel = FtpControlChannel._(socket);
    try {
      var reply = await channel.readReply(timeout: greetingTimeout);
      if (reply.code == 120) {
        reply = await channel.readReply(timeout: greetingTimeout);
      }
      if (reply.code != 220) {
        throw FormatException(
          'FTP server did not send a 220 greeting (received ${reply.code}).',
        );
      }
      channel.greeting = reply;
      return channel;
    } catch (_) {
      await channel.close();
      rethrow;
    }
  }

  /// Writes one command. CR/LF and other control characters are forbidden.
  Future<void> sendCommand(String command) async {
    _ensureOpen();
    if (command.isEmpty ||
        command.length > 510 ||
        command.codeUnits.any((unit) => unit < 0x20 || unit > 0x7e)) {
      throw const FormatException('Invalid FTP command line.');
    }
    _socket.add(utf8.encode('$command\r\n'));
    await _socket.flush();
  }

  /// Reads one complete, bounded FTP reply.
  ///
  /// A timeout closes the channel because the pending stream read cannot be
  /// safely reused as the next reply read.
  Future<FtpReply> readReply({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    _ensureOpen();
    try {
      final lines = <String>[];
      final first = await _nextLine(timeout);
      lines.add(first);
      if (first.length < 4 || !RegExp(r'^\d{3}[- ]').hasMatch(first)) {
        throw const FormatException('Malformed FTP reply status line.');
      }
      final code = first.substring(0, 3);
      if (first[3] == '-') {
        final terminator = '$code ';
        while (true) {
          if (lines.length >= 50) {
            throw const FormatException('FTP reply has too many lines.');
          }
          final line = await _nextLine(timeout);
          lines.add(line);
          if (line.startsWith(terminator)) break;
        }
      }
      return FtpReply.parse(lines);
    } on TimeoutException {
      _closed = true;
      _socket.destroy();
      await _chunks.cancel();
      rethrow;
    }
  }

  /// Sends a command and reads its reply as one serialized transaction.
  ///
  /// Concurrent calls are queued so replies cannot be consumed by the wrong
  /// caller. The initial server greeting is consumed by [connect]. Do not mix
  /// this method with direct [sendCommand]/[readReply] calls on one connection.
  Future<FtpReply> sendCommandAndReadReply(
    String command, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    final previous = _transactionTail;
    final release = Completer<void>();
    _transactionTail = release.future;

    return () async {
      await previous;
      try {
        await sendCommand(command);
        return await readReply(timeout: timeout);
      } finally {
        release.complete();
      }
    }();
  }

  /// Gracefully ends the FTP session and always closes the control socket.
  ///
  /// The server must acknowledge QUIT with 221. Any other reply is treated as
  /// a protocol error; the socket is still closed in all cases.
  Future<void> quit({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    try {
      final reply = await sendCommandAndReadReply('QUIT', timeout: timeout);
      if (reply.code != 221) {
        throw FormatException(
          'FTP server did not confirm QUIT with 221 (received ${reply.code}).',
        );
      }
    } finally {
      await close();
    }
  }

  Future<String> _nextLine(Duration timeout) async {
    while (_pendingLines.isEmpty) {
      final hasChunk = await _chunks.moveNext().timeout(
        timeout,
        onTimeout: () => throw TimeoutException(
          'Timed out waiting for FTP control reply.',
          timeout,
        ),
      );
      if (!hasChunk) {
        _buffer.finish();
        throw const SocketException('FTP control connection closed.');
      }
      _pendingLines.addAll(_buffer.add(_chunks.current));
    }
    return _pendingLines.removeAt(0);
  }

  void _ensureOpen() {
    if (_closed) throw StateError('FTP control channel is closed.');
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _chunks.cancel();
    _socket.destroy();
  }
}
