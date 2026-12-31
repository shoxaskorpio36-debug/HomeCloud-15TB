import 'dart:async';
import 'dart:io';

/// Performs a short TCP reachability check for a discovered service.
/// Never treats an open port as proof of SMB, SFTP, FTP, or WebDAV support.
/// This verifies only that a TCP listener accepts connections; the selected
/// storage protocol must still authenticate and pass its own capability test.
class TcpEndpointProbe {
  static Future<bool> isReachable(
    String host,
    int port, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final normalizedHost = host.trim();
    if (normalizedHost.isEmpty || port < 1 || port > 65535) return false;

    Socket? socket;
    try {
      socket = await Socket.connect(
        normalizedHost,
        port,
        timeout: timeout,
      );
      return true;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
  }
}
