import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_protocol_primitives.dart';

void main() {
  group('FtpReply', () {
    test('parses a single-line reply', () {
      final reply = FtpReply.parse(['220 Service ready']);
      expect(reply.code, 220);
      expect(reply.message, '220 Service ready');
    });

    test('parses a complete multiline reply', () {
      final reply = FtpReply.parse([
        '220-Welcome',
        'This server supports FTP',
        '220 Ready',
      ]);
      expect(reply.code, 220);
      expect(reply.lines, hasLength(3));
    });

    test('rejects a multiline reply without matching terminator', () {
      expect(
        () => FtpReply.parse(['220-Welcome', '221 Goodbye']),
        throwsFormatException,
      );
    });

    test('rejects mismatched trailing lines for single-line reply', () {
      expect(
        () => FtpReply.parse(['220 Ready', 'extra']),
        throwsFormatException,
      );
    });

    test('rejects status codes outside the FTP reply range', () {
      expect(() => FtpReply.parse(['000 Invalid']), throwsFormatException);
      expect(() => FtpReply.parse(['600 Invalid']), throwsFormatException);
      expect(FtpReply.parse(['421 Service unavailable']).code, 421);
    });

    test('rejects malformed status line', () {
      expect(() => FtpReply.parse(['ABC Ready']), throwsFormatException);
    });

    test('rejects control characters in reply lines', () {
      expect(
        () => FtpReply.parse(['220 Ready\u0000']),
        throwsFormatException,
      );
      expect(
        () => FtpReply.parse(['220 Ready\u001b[31m']),
        throwsFormatException,
      );
      expect(
        () => FtpReply.parse(['220-Welcome', 'text\r\n220 Ready']),
        throwsFormatException,
      );
    });

    test('enforces reply size bounds', () {
      expect(
        () => FtpReply.parse(['220 ' + 'x' * 20], maxLineLength: 10),
        throwsFormatException,
      );
    });
  });

  group('FtpPassiveEndpoint', () {
    test('parses EPSV and uses control host', () {
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        '229 Entering Extended Passive Mode (|||6446|)',
        controlHost: 'nas.local',
      );
      expect(endpoint.host, 'nas.local');
      expect(endpoint.port, 6446);
    });

    test('rejects EPSV payload with an unexpected reply code', () {
      expect(
        () => FtpPassiveEndpoint.parseEpsv(
          '227 Entering Extended Passive Mode (|||2121|)',
          controlHost: 'nas.local',
        ),
        throwsFormatException,
      );
    });

    test('parses EPSV with alternate delimiter', () {
      final endpoint = FtpPassiveEndpoint.parseEpsv(
        '229 Entering Extended Passive Mode (!!!2121!)',
        controlHost: '192.168.1.10',
      );
      expect(endpoint.port, 2121);
    });

    test('parses PASV port but ignores server supplied host', () {
      final endpoint = FtpPassiveEndpoint.parsePasv(
        '227 Entering Passive Mode (10,0,0,9,195,80)',
        controlHost: 'nas.example.test',
      );
      expect(endpoint.host, 'nas.example.test');
      expect(endpoint.port, 50000);
    });

    test('rejects PASV payload with an unexpected reply code', () {
      expect(
        () => FtpPassiveEndpoint.parsePasv(
          '229 Entering Passive Mode (10,0,0,1,8,73)',
          controlHost: 'nas.local',
        ),
        throwsFormatException,
      );
    });

    test('rejects invalid PASV octets and zero port', () {
      expect(
        () => FtpPassiveEndpoint.parsePasv(
          '227 (10,0,0,999,1,1)',
          controlHost: 'nas.local',
        ),
        throwsFormatException,
      );
      expect(
        () => FtpPassiveEndpoint.parsePasv(
          '227 (10,0,0,1,0,0)',
          controlHost: 'nas.local',
        ),
        throwsFormatException,
      );
    });

    test('rejects ambiguous EPSV responses with multiple tuples', () {
      expect(
        () => FtpPassiveEndpoint.parseEpsv(
          '229 (|||2121|) (|||2122|)',
          controlHost: 'nas.local',
        ),
        throwsFormatException,
      );
    });

    test('rejects ambiguous PASV responses with multiple tuples', () {
      expect(
        () => FtpPassiveEndpoint.parsePasv(
          '227 (10,0,0,1,8,73) (10,0,0,1,8,74)',
          controlHost: 'nas.local',
        ),
        throwsFormatException,
      );
    });

    test('rejects malformed EPSV response', () {
      expect(
        () => FtpPassiveEndpoint.parseEpsv(
          '229 no passive endpoint',
          controlHost: 'nas.local',
        ),
        throwsFormatException,
      );
    });
  });
}
