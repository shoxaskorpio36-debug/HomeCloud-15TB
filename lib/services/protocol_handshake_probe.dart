import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'smb2_negotiate_probe.dart';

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
        return _ftp(host, port, timeout, tlsMode: port == 990 ? _FtpTlsMode.implicit : (useTls ? _FtpTlsMode.explicit : _FtpTlsMode.none));
      case 'ftps':
        return _ftp(host, port, timeout, tlsMode: port == 990 ? _FtpTlsMode.implicit : _FtpTlsMode.explicit);
      case 'webdav':
      case 'http':
      case 'https':
        return _http(host, port, timeout, tls: useTls || name == 'https');
      case 'smb':
        final smb = await Smb2NegotiateProbe.probe(host: host, port: port, timeout: timeout);
        return ProtocolProbeResult(protocol: name, status: smb.confirmed ? ProtocolProbeStatus.confirmed : ProtocolProbeStatus.notDetected, detail: smb.detail, port: port);
      default:
        return ProtocolProbeResult(protocol: name, status: ProtocolProbeStatus.unsupported, detail: 'Protocol probe is not available.', port: port);
    }
  }

  static Future<ProtocolProbeResult> _ssh(String host, int port, Duration timeout) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      var bytesRead = 0;
      var valid = false;
      final lines = utf8.decoder.bind(socket).transform(const LineSplitter());
      await for (final line in lines.timeout(timeout)) {
        bytesRead += utf8.encode(line).length + 2;
        if (line.startsWith('SSH-2.0-') || line.startsWith('SSH-1.99-')) {
          valid = true;
          break;
        }
        // RFC 4253 permits a small number of pre-banner lines. Bound both
        // count and bytes so a non-SSH service cannot keep this probe busy.
        if (bytesRead > 8192) break;
      }
      return ProtocolProbeResult(protocol: 'sftp', status: valid ? ProtocolProbeStatus.confirmed : ProtocolProbeStatus.notDetected,
        detail: valid ? 'SSH server banner received. SFTP subsystem and login still need verification.' : 'No valid SSH identification banner.', port: port);
    } catch (_) {
      return ProtocolProbeResult(protocol: 'sftp', status: ProtocolProbeStatus.notDetected, detail: 'SSH identification could not be verified.', port: port);
    } finally { socket?.destroy(); }
  }

  static Future<ProtocolProbeResult> _ftp(String host, int port, Duration timeout, {required _FtpTlsMode tlsMode}) async {
    Socket? socket;
    SecureSocket? secure;
    StreamIterator<List<int>>? iterator;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      if (tlsMode == _FtpTlsMode.implicit) {
        secure = await SecureSocket.secure(socket, host: host).timeout(timeout);
        socket = null;
      }
      final connection = secure ?? socket!;
      iterator = StreamIterator<List<int>>(connection);
      final reader = _FtpReplyReader(iterator);
      final greeting = await reader.readReply(timeout);
      if (greeting != 220) {
        return ProtocolProbeResult(protocol: tlsMode == _FtpTlsMode.none ? 'ftp' : 'ftps',
          status: ProtocolProbeStatus.notDetected, detail: 'No FTP 220 greeting received.', port: port);
      }

      if (tlsMode == _FtpTlsMode.explicit) {
        connection.write('AUTH TLS\\r\\n');
        await connection.flush();
        final authReply = await reader.readReply(timeout);
        if (authReply != 234) {
          return ProtocolProbeResult(protocol: 'ftps', status: ProtocolProbeStatus.notDetected,
            detail: 'FTP server did not accept AUTH TLS (expected 234).', port: port);
        }
        // Stop reading the plaintext stream before upgrading the same socket.
        await iterator.cancel();
        iterator = null;
        secure = await SecureSocket.secure(socket!, host: host).timeout(timeout);
        socket = null;
      }

      final isTls = tlsMode != _FtpTlsMode.none;
      return ProtocolProbeResult(protocol: isTls ? 'ftps' : 'ftp',
        status: ProtocolProbeStatus.candidate,
        detail: isTls
          ? 'FTP over TLS established with certificate and hostname validation. Login and file access remain untested.'
          : 'FTP greeting received; explicit AUTH TLS and certificate validation are still required for FTPS.',
        port: port);
    } catch (_) {
      return ProtocolProbeResult(protocol: tlsMode == _FtpTlsMode.none ? 'ftp' : 'ftps',
        status: ProtocolProbeStatus.notDetected,
        detail: 'FTP greeting or TLS certificate validation failed.', port: port);
    } finally {
      await iterator?.cancel();
      secure?.destroy();
      socket?.destroy();
    }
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
      // Read headers only. A server may keep the HTTP connection alive or
      // stream a body; neither should make capability detection wait for EOF.
      final lines = connection.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter());
      final headerLines = <String>[];
      var headerBytes = 0;
      await for (final line in lines.timeout(timeout)) {
        headerBytes += utf8.encode(line).length + 2;
        if (line.isEmpty) break;
        headerLines.add(line);
        if (headerLines.length > 100 || headerBytes > 16384) break;
      }
      final headers = headerLines.join('\r\n');
      final statusLine = headerLines.isEmpty ? '' : headerLines.first;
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


enum _FtpTlsMode { none, explicit, implicit }

/// Reads bounded FTP replies, including RFC-style multiline greetings.
class _FtpReplyReader {
  final StreamIterator<List<int>> _iterator;
  final List<int> _buffer = <int>[];

  _FtpReplyReader(this._iterator);

  Future<String?> _readLine(Duration timeout) async {
    while (true) {
      final newline = _buffer.indexOf(10);
      if (newline >= 0) {
        final bytes = _buffer.sublist(0, newline);
        _buffer.removeRange(0, newline + 1);
        if (bytes.isNotEmpty && bytes.last == 13) bytes.removeLast();
        return String.fromCharCodes(bytes);
      }
      if (_buffer.length > 4096) return null;
      if (!await _iterator.moveNext().timeout(timeout)) return null;
      _buffer.addAll(_iterator.current);
    }
  }

  Future<int?> readReply(Duration timeout) async {
    final first = await _readLine(timeout);
    if (first == null || first.length < 4) return null;
    final code = int.tryParse(first.substring(0, 3));
    if (code == null || (first[3] != ' ' && first[3] != '-')) return null;
    if (first[3] == ' ') return code;
    for (var count = 0; count < 50; count++) {
      final line = await _readLine(timeout);
      if (line == null) return null;
      if (line.startsWith('$code ')) return code;
    }
    return null;
  }
}
