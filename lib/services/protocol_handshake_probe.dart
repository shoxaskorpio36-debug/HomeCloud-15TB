import 'dart:async';
import 'dart:convert';
import 'dart:io';

enum ProtocolProbeStatus { confirmed, candidate, notDetected, unsupported }

class ProtocolProbeResult {
  final String protocol;
  final ProtocolProbeStatus status;
  final String detail;
  final int port;
  const ProtocolProbeResult({required this.protocol, required this.status, required this.detail, required this.port});
  bool get confirmed => status == ProtocolProbeStatus.confirmed;
}

/// Read-only identification only. Does not authenticate or access files.
class ProtocolHandshakeProbe {
  static const _timeout = Duration(seconds: 3);

  static Future<ProtocolProbeResult> probe({
    required String protocol, required String host, required int port,
    bool useTls = false, Duration timeout = _timeout,
  }) async {
    final name = protocol.toLowerCase();
    if (host.trim().isEmpty || port < 1 || port > 65535) {
      return ProtocolProbeResult(protocol: name, status: ProtocolProbeStatus.notDetected, detail: 'Invalid endpoint', port: port);
    }
    switch (name) {
      case 'sftp':
      case 'ssh':
        return _ssh(host, port, timeout);
      case 'ftp':
        return _ftp(host, port, timeout);
      case 'ftps':
        return _ftp(host, port, timeout, tls: useTls || port == 990);
      case 'webdav':
      case 'http':
      case 'https':
        return _http(host, port, timeout, tls: useTls || name == 'https');
      case 'smb':
        return ProtocolProbeResult(protocol: name, status: ProtocolProbeStatus.unsupported, detail: 'SMB2/3 negotiation probe is not implemented yet; an open port is not confirmation.', port: port);
      default:
        return ProtocolProbeResult(protocol: name, status: ProtocolProbeStatus.unsupported, detail: 'Protocol probe is not available.', port: port);
    }
  }

  static Future<ProtocolProbeResult> _ssh(String host, int port, Duration timeout) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      final line = await utf8.decoder.bind(socket).transform(const LineSplitter()).first.timeout(timeout);
      final valid = line.startsWith('SSH-2.0-') || line.startsWith('SSH-1.99-');
      return ProtocolProbeResult(protocol: 'sftp', status: valid ? ProtocolProbeStatus.confirmed : ProtocolProbeStatus.notDetected,
        detail: valid ? 'SSH server banner received. SFTP subsystem and login still need verification.' : 'No valid SSH identification banner.', port: port);
    } catch (_) {
      return ProtocolProbeResult(protocol: 'sftp', status: ProtocolProbeStatus.notDetected, detail: 'SSH identification could not be verified.', port: port);
    } finally { socket?.destroy(); }
  }

  static Future<ProtocolProbeResult> _ftp(String host, int port, Duration timeout, {bool tls = false}) async {
    Socket? socket;
    SecureSocket? secure;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      if (tls) { secure = await SecureSocket.secure(socket, host: host).timeout(timeout); socket = null; }
      final line = await (secure ?? socket!).cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).first.timeout(timeout);
      final valid = line.startsWith('220 ');
      return ProtocolProbeResult(protocol: tls ? 'ftps' : 'ftp', status: valid ? ProtocolProbeStatus.candidate : ProtocolProbeStatus.notDetected,
        detail: valid ? (tls ? 'TLS certificate validated and FTP greeting received.' : 'FTP greeting received; explicit AUTH TLS and certificate validation are still required for FTPS.') : 'No FTP 220 greeting received.', port: port);
    } catch (_) {
      return ProtocolProbeResult(protocol: tls ? 'ftps' : 'ftp', status: ProtocolProbeStatus.notDetected, detail: 'FTP greeting or TLS validation failed.', port: port);
    } finally { secure?.destroy(); socket?.destroy(); }
  }

  static Future<ProtocolProbeResult> _http(String host, int port, Duration timeout, {bool tls = false}) async {
    Socket? socket;
    SecureSocket? secure;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      if (tls) { secure = await SecureSocket.secure(socket, host: host).timeout(timeout); socket = null; }
      final connection = secure ?? socket!;
      connection.write('OPTIONS * HTTP/1.1\r\nHost: $host\r\nConnection: close\r\n\r\n');
      await connection.flush();
      final response = await connection.cast<List<int>>().transform(utf8.decoder).join().timeout(timeout);
      final split = response.indexOf('\r\n\r\n');
      final headers = split < 0 ? response : response.substring(0, split);
      final statusLine = headers.split('\r\n').first;
      final status = RegExp(r'^HTTP/1\.[01] ([0-9]{3})').firstMatch(statusLine);
      if (status == null) {
        return ProtocolProbeResult(protocol: 'webdav', status: ProtocolProbeStatus.notDetected, detail: 'No valid HTTP response.', port: port);
      }
      final code = int.parse(status.group(1)!);
      final dav = RegExp(r'^DAV\s*:', caseSensitive: false, multiLine: true).hasMatch(headers);
      final allow = RegExp(r'^Allow\s*:\s*(.*)$', caseSensitive: false, multiLine: true).firstMatch(headers)?.group(1)?.toUpperCase() ?? '';
      final webdav = dav || allow.contains('PROPFIND');
      return ProtocolProbeResult(protocol: 'webdav', status: webdav ? ProtocolProbeStatus.confirmed : ProtocolProbeStatus.candidate,
        detail: webdav ? 'HTTP endpoint advertises WebDAV capability.' : 'HTTP $code responded, but WebDAV was not advertised.', port: port);
    } catch (_) {
      return ProtocolProbeResult(protocol: 'webdav', status: ProtocolProbeStatus.notDetected, detail: tls ? 'HTTPS response failed or certificate validation failed.' : 'HTTP response could not be verified.', port: port);
    } finally { secure?.destroy(); socket?.destroy(); }
  }
}
