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

    test('rejects malformed status line', () {
      expect(() => FtpReply.parse(['ABC Ready']), throwsFormatException);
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

  group('FtpReplyStreamDecoder', () {
    test('decodes a reply split across TCP chunks', () {
      final decoder = FtpReplyStreamDecoder();
      expect(decoder.add('220 Service'.codeUnits), isEmpty);
      expect(decoder.hasPartialReply, isTrue);
      final replies = decoder.add(' ready\\r\\n'.codeUnits);
      expect(replies, hasLength(1));
      expect(replies.single.code, 220);
      expect(replies.single.message, '220 Service ready');
      expect(decoder.hasPartialReply, isFalse);
    });

    test('decodes multiline replies split across chunks', () {
      final decoder = FtpReplyStreamDecoder();
      expect(decoder.add('220-Welcome\\r\\nServer'.codeUnits), isEmpty);
      final replies = decoder.add(' ready\\r\\n220 Complete\\r\\n'.codeUnits);
      expect(replies, hasLength(1));
      expect(replies.single.code, 220);
      expect(replies.single.lines, ['220-Welcome', 'Server ready', '220 Complete']);
    });

    test('decodes multiple replies from one TCP chunk', () {
      final decoder = FtpReplyStreamDecoder();
      final replies = decoder.add('220 Ready\\r\\n331 Password required\\r\\n'.codeUnits);
      expect(replies.map((reply) => reply.code), [220, 331]);
    });

    test('rejects LF-only framing', () {
      final decoder = FtpReplyStreamDecoder();
      expect(() => decoder.add('220 Ready\\n'.codeUnits), throwsFormatException);
      expect(decoder.hasPartialReply, isFalse);
    });

    test('enforces line length before a terminator arrives', () {
      final decoder = FtpReplyStreamDecoder(maxLineLength: 8);
      expect(() => decoder.add('220 12345'.codeUnits), throwsFormatException);
    });

    test('does not emit an incomplete multiline reply', () {
      final decoder = FtpReplyStreamDecoder();
      expect(decoder.add('220-Welcome\\r\\nStill waiting\\r\\n'.codeUnits), isEmpty);
      expect(decoder.hasPartialReply, isTrue);
    });
  });

}
