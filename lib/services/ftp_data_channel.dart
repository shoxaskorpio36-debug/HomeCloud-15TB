import 'dart:async';
import 'dart:io';

import 'ftp_protocol_primitives.dart';

/// Passive FTP data socket bound to the control connection's host.
///
/// Plain FTP transport primitive only: no TLS, authentication, transfer
/// commands, or resume support. FTPS remains disabled pending verified TLS
/// handling for both control and data channels.
class FtpDataChannel {
  FtpDataChannel._(this._socket);

  final Socket _socket;
  bool _closed = false;

  /// Connects to an EPSV/PASV endpoint without trusting a server-advertised IP.
  static Future<FtpDataChannel> connectPassive({
    required String controlHost,
    required FtpPassiveEndpoint endpoint,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final host = controlHost.trim();
    if (host.isEmpty ||
        endpoint.host.trim().isEmpty ||
        endpoint.host.trim().toLowerCase() != host.toLowerCase() ||
        endpoint.port < 1 ||
        endpoint.port > 65535 ||
        timeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP passive data endpoint.');
    }
    final socket = await Socket.connect(host, endpoint.port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    return FtpDataChannel._(socket);
  }

  bool get isClosed => _closed;

  /// Incoming data from the server. Consume this stream only once.
  Stream<List<int>> get stream {
    _ensureOpen();
    return _socket;
  }

  Future<void> write(List<int> bytes) async {
    _ensureOpen();
    _socket.add(bytes);
    await _socket.flush();
  }

  /// Copies incoming data to [sink] with bounded memory.
  ///
  /// The stream is consumed once. [maxBytes] limits total accepted data;
  /// [idleTimeout] bounds the wait for each next chunk. The sink is closed
  /// only when [closeSink] is true.
  Future<int> pipeTo(
    IOSink sink, {
    int maxBytes = 1 << 40,
    Duration idleTimeout = const Duration(seconds: 30),
    bool closeSink = false,
  }) async {
    _ensureOpen();
    if (maxBytes < 0 || idleTimeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP stream limits.');
    }
    var total = 0;
    try {
      await for (final chunk in _socket.timeout(idleTimeout)) {
        if (chunk.length > maxBytes - total) {
          throw const FormatException('FTP data stream exceeded its byte limit.');
        }
        sink.add(chunk);
        total += chunk.length;
      }
      await sink.flush();
      return total;
    } catch (_) {
      destroy();
      rethrow;
    } finally {
      if (closeSink) await sink.close();
    }
  }

  /// Streams local data to the FTP server without buffering the whole file.
  ///
  /// The data socket is closed after the source ends so the server can detect
  /// end-of-file. [maxBytes] bounds the total number of bytes sent.
  Future<int> pipeFrom(
    Stream<List<int>> source, {
    int maxBytes = 1 << 40,
    Duration idleTimeout = const Duration(seconds: 30),
  }) async {
    _ensureOpen();
    if (maxBytes < 0 || idleTimeout <= Duration.zero) {
      throw ArgumentError('Invalid FTP stream limits.');
    }
    var total = 0;
    try {
      await for (final chunk in source.timeout(idleTimeout)) {
        if (chunk.length > maxBytes - total) {
          throw const FormatException('FTP upload stream exceeded its byte limit.');
        }
        _socket.add(chunk);
        total += chunk.length;
      }
      await _socket.flush();
      await close();
      return total;
    } catch (_) {
      destroy();
      rethrow;
    }
  }

  /// Gracefully closes after pending writes have been flushed.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _socket.close();
  }

  /// Immediately aborts the data connection.
  void destroy() {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
  }

  void _ensureOpen() {
    if (_closed) throw StateError('FTP data channel is closed.');
  }
}
