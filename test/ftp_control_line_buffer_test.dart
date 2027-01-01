import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_control_line_buffer.dart';

void main() {
  group('FtpControlLineBuffer', () {
    test('reassembles a line split across network chunks', () {
      final buffer = FtpControlLineBuffer();
      expect(buffer.add([50, 50, 48, 32, 82]), isEmpty);
      expect(buffer.add([101, 97, 100, 121, 13]), isEmpty);
      expect(buffer.add([10]), ['220 Ready']);
      buffer.finish();
    });

    test('emits multiple lines from one chunk', () {
      final buffer = FtpControlLineBuffer();
      expect(
        buffer.add([50, 50, 48, 32, 79, 75, 13, 10, 50, 50, 49, 32, 66, 121, 101, 13, 10]),
        ['220 OK', '221 Bye'],
      );
      buffer.finish();
    });

    test('preserves an incomplete trailing line for the next chunk', () {
      final buffer = FtpControlLineBuffer();
      expect(buffer.add([50, 50, 48, 32, 79, 75, 13, 10, 50, 50]), ['220 OK']);
      expect(buffer.add([49, 32, 82, 101, 97, 100, 121, 13, 10]), ['221 Ready']);
      buffer.finish();
    });

    test('rejects bare LF', () {
      final buffer = FtpControlLineBuffer();
      expect(() => buffer.add([50, 50, 48, 10]), throwsFormatException);
    });

    test('rejects CR not followed by LF', () {
      final buffer = FtpControlLineBuffer();
      expect(() => buffer.add([50, 50, 48, 13, 88]), throwsFormatException);
    });

    test('rejects control bytes', () {
      final buffer = FtpControlLineBuffer();
      expect(() => buffer.add([50, 50, 48, 32, 0]), throwsFormatException);
      expect(() => buffer.add([50, 50, 48, 32, 127]), throwsFormatException);
    });

    test('enforces the line length limit', () {
      final buffer = FtpControlLineBuffer(maxLineLength: 4);
      expect(() => buffer.add([65, 66, 67, 68, 69]), throwsFormatException);
    });

    test('rejects a stream ending with an incomplete line', () {
      final buffer = FtpControlLineBuffer();
      buffer.add([50, 50, 48, 32, 79, 75]);
      expect(buffer.finish, throwsFormatException);
    });

    test('rejects a stream ending after CR without LF', () {
      final buffer = FtpControlLineBuffer();
      buffer.add([50, 50, 48, 13]);
      expect(buffer.finish, throwsFormatException);
    });

    test('rejects data after finish', () {
      final buffer = FtpControlLineBuffer();
      buffer.finish();
      expect(() => buffer.add([65]), throwsStateError);
    });
  });
}
