import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class Smb2NegotiateResult {
  final bool confirmed;
  final int? dialect;
  final String detail;

  const Smb2NegotiateResult({
    required this.confirmed,
    required this.detail,
    this.dialect,
  });
}

/// Read-only SMB2/3 dialect negotiation. No credentials, session setup,
/// tree connection, or file operation is performed.
class Smb2NegotiateProbe {
  static const List<int> supportedDialects = <int>[
    0x0202, // SMB 2.0.2
    0x0210, // SMB 2.1
    0x0300, // SMB 3.0
    0x0302, // SMB 3.0.2
  ];

  static Future<Smb2NegotiateResult> probe({
    required String host,
    required int port,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (host.trim().isEmpty || port < 1 || port > 65535) {
      return const Smb2NegotiateResult(confirmed: false, detail: 'Invalid SMB endpoint.');
    }
    Socket? socket;
    StreamIterator<List<int>>? iterator;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      iterator = StreamIterator<List<int>>(socket);
      socket.add(buildNegotiateRequest());
      await socket.flush();
      final frame = await _readNetBiosFrame(iterator).timeout(timeout);
      if (frame == null) {
        return const Smb2NegotiateResult(confirmed: false, detail: 'No valid SMB2/3 negotiate response received.');
      }
      return parseNegotiateResponse(frame);
    } on TimeoutException {
      return const Smb2NegotiateResult(confirmed: false, detail: 'SMB2/3 negotiation timed out.');
    } on SocketException {
      return const Smb2NegotiateResult(confirmed: false, detail: 'SMB endpoint could not be reached.');
    } catch (_) {
      return const Smb2NegotiateResult(confirmed: false, detail: 'SMB2/3 negotiation could not be verified.');
    } finally {
      await iterator?.cancel();
      socket?.destroy();
    }
  }

  /// NetBIOS Session Service framed SMB2 NEGOTIATE request.
  /// SMB 3.1.1 is deliberately not offered until its negotiate contexts
  /// (including pre-authentication integrity) are implemented.
  static Uint8List buildNegotiateRequest() {
    final random = Random.secure();
    final guid = List<int>.generate(16, (_) => random.nextInt(256));
    const bodyLength = 36 + 8;
    const smbLength = 64 + bodyLength;
    final bytes = Uint8List(4 + smbLength);
    bytes[0] = 0;
    bytes[1] = (smbLength >> 16) & 0xff;
    bytes[2] = (smbLength >> 8) & 0xff;
    bytes[3] = smbLength & 0xff;
    bytes.setRange(4, 8, const [0xfe, 0x53, 0x4d, 0x42]);

    final data = ByteData.sublistView(bytes, 4);
    data.setUint16(4, 64, Endian.little);
    data.setUint16(12, 0, Endian.little); // NEGOTIATE command.
    data.setUint16(14, 1, Endian.little); // Credit request.
    data.setUint64(24, 0, Endian.little); // Message ID.
    data.setUint32(32, 0xfeff, Endian.little); // Process ID.
    final body = ByteData.sublistView(bytes, 4 + 64);
    body.setUint16(0, 36, Endian.little);
    body.setUint16(2, supportedDialects.length, Endian.little);
    body.setUint16(4, 1, Endian.little); // Signing enabled, not required.
    body.setUint32(8, 0x00000004, Endian.little); // LARGE_MTU.
    bytes.setRange(4 + 64 + 12, 4 + 64 + 28, guid);
    body.setUint32(28, 0, Endian.little); // No negotiate contexts.
    body.setUint16(32, 0, Endian.little);
    body.setUint16(34, 0, Endian.little);
    for (var i = 0; i < supportedDialects.length; i++) {
      body.setUint16(36 + i * 2, supportedDialects[i], Endian.little);
    }
    return bytes;
  }

  /// Parses one complete NetBIOS-framed SMB2 NEGOTIATE response.
  static Smb2NegotiateResult parseNegotiateResponse(List<int> frame) {
    if (frame.length < 4 + 64 + 8 || frame[0] != 0) {
      return const Smb2NegotiateResult(confirmed: false, detail: 'Invalid SMB session frame.');
    }
    final declared = (frame[1] << 16) | (frame[2] << 8) | frame[3];
    if (declared != frame.length - 4) {
      return const Smb2NegotiateResult(confirmed: false, detail: 'SMB frame length mismatch.');
    }
    if (frame[4] != 0xfe || frame[5] != 0x53 || frame[6] != 0x4d || frame[7] != 0x42) {
      return const Smb2NegotiateResult(confirmed: false, detail: 'Server did not return an SMB2 protocol header.');
    }
    final bytes = Uint8List.fromList(frame);
    final data = ByteData.sublistView(bytes, 4);
    final headerSize = data.getUint16(4, Endian.little);
    final status = data.getUint32(8, Endian.little);
    final command = data.getUint16(12, Endian.little);
    final flags = data.getUint32(16, Endian.little);
    if (headerSize != 64 || command != 0 || (flags & 1) == 0) {
      return const Smb2NegotiateResult(confirmed: false, detail: 'Response is not a valid SMB2 NEGOTIATE reply.');
    }
    if (status != 0) {
      return Smb2NegotiateResult(
        confirmed: false,
        detail: 'SMB2 NEGOTIATE was rejected (status 0x${status.toRadixString(16)}).',
      );
    }
    final bodySize = data.getUint16(64, Endian.little);
    if (bodySize != 65 || frame.length < 4 + 64 + 8) {
      return const Smb2NegotiateResult(confirmed: false, detail: 'Invalid SMB2 NEGOTIATE response body.');
    }
    final dialect = data.getUint16(68, Endian.little);
    if (!supportedDialects.contains(dialect)) {
      return Smb2NegotiateResult(
        confirmed: false,
        dialect: dialect,
        detail: 'Server selected an unsupported or unoffered SMB dialect (0x${dialect.toRadixString(16)}).',
      );
    }
    return Smb2NegotiateResult(
      confirmed: true,
      dialect: dialect,
      detail: 'SMB2/3 NEGOTIATE confirmed: ${dialectName(dialect)}. Authentication and share access remain untested.',
    );
  }

  static String dialectName(int dialect) {
    switch (dialect) {
      case 0x0202: return 'SMB 2.0.2';
      case 0x0210: return 'SMB 2.1';
      case 0x0300: return 'SMB 3.0';
      case 0x0302: return 'SMB 3.0.2';
      default: return 'unknown dialect';
    }
  }

  static Future<List<int>?> _readNetBiosFrame(StreamIterator<List<int>> iterator) async {
    final buffered = <int>[];
    Future<bool> fill(int required) async {
      while (buffered.length < required) {
        if (!await iterator.moveNext()) return false;
        buffered.addAll(iterator.current);
      }
      return true;
    }
    if (!await fill(4) || buffered[0] != 0) return null;
    final length = (buffered[1] << 16) | (buffered[2] << 8) | buffered[3];
    if (length < 72 || length > 65536) return null;
    if (!await fill(4 + length)) return null;
    return buffered.sublist(0, 4 + length);
  }
}
