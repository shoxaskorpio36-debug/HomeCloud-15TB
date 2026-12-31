import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/protocol_handshake_probe.dart';
import 'package:homecloud15tb/services/smb2_negotiate_probe.dart';

void main() {
  group('Smb2NegotiateProbe', () {
    test('builds a correctly framed SMB2 NEGOTIATE request', () {
      final request = Smb2NegotiateProbe.buildNegotiateRequest();
      expect(request[0], 0);
      final length = (request[1] << 16) | (request[2] << 8) | request[3];
      expect(length, request.length - 4);
      expect(request.sublist(4, 8), [0xfe, 0x53, 0x4d, 0x42]);
      final data = ByteData.sublistView(request, 4);
      expect(data.getUint16(4, Endian.little), 64);
      expect(data.getUint16(64, Endian.little), 36);
      expect(data.getUint16(66, Endian.little), 4);
      expect(
        List<int>.generate(4, (i) => data.getUint16(100 + i * 2, Endian.little)),
        Smb2NegotiateProbe.supportedDialects,
      );
    });

    test('confirms a valid SMB 3.0.2 negotiate response', () {
      final result = Smb2NegotiateProbe.parseNegotiateResponse(_response(dialect: 0x0302));
      expect(result.confirmed, isTrue);
      expect(result.dialect, 0x0302);
      expect(result.detail, contains('SMB 3.0.2'));
    });

    test('rejects an SMB1 response signature', () {
      final frame = _response(dialect: 0x0210);
      frame[4] = 0xff;
      expect(Smb2NegotiateProbe.parseNegotiateResponse(frame).confirmed, isFalse);
    });

    test('rejects a failed negotiate status', () {
      final result = Smb2NegotiateProbe.parseNegotiateResponse(
        _response(dialect: 0x0210, status: 0xc000000d),
      );
      expect(result.confirmed, isFalse);
      expect(result.detail, contains('rejected'));
    });

    test('performs a read-only SMB2 negotiate exchange over TCP', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((client) {
        final received = <int>[];
        client.listen((chunk) {
          received.addAll(chunk);
          if (received.length >= 4) {
            final expected = 4 + (received[1] << 16) + (received[2] << 8) + received[3];
            if (received.length >= expected) {
              client.add(_response(dialect: 0x0300));
            }
          }
        });
      });
      final result = await ProtocolHandshakeProbe.probe(
        protocol: 'smb', host: '127.0.0.1', port: server.port,
      );
      expect(result.confirmed, isTrue);
      expect(result.detail, contains('SMB 3.0'));
      await subscription.cancel();
      await server.close();
    });
  });
}

List<int> _response({required int dialect, int status = 0}) {
  const smbLength = 72;
  final frame = Uint8List(4 + smbLength);
  frame[0] = 0;
  frame[1] = (smbLength >> 16) & 0xff;
  frame[2] = (smbLength >> 8) & 0xff;
  frame[3] = smbLength & 0xff;
  frame.setRange(4, 8, [0xfe, 0x53, 0x4d, 0x42]);
  final data = ByteData.sublistView(frame, 4);
  data.setUint16(4, 64, Endian.little);
  data.setUint32(8, status, Endian.little);
  data.setUint16(12, 0, Endian.little);
  data.setUint32(16, 1, Endian.little); // SERVER_TO_REDIR.
  data.setUint16(64, 65, Endian.little);
  data.setUint16(68, dialect, Endian.little);
  return frame;
}
