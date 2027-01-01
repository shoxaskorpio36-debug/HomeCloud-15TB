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
