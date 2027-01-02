import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/ftp_directory_listing_parser.dart';

void main() {
  group('FtpDirectoryListingParser.parseMlsd', () {
    test('parses files, directories, size and UTC modify timestamp', () {
      final entries = FtpDirectoryListingParser.parseMlsd(
        'type=file;size=2048;modify=20261231112233.456 photo archive.zip\r\n'
        'type=dir;modify=20260101000000; folder name\r\n',
        directory: 'Backups',
      );

      expect(entries, hasLength(2));
      expect(entries[0].name, 'photo archive.zip');
      expect(entries[0].path, 'Backups/photo archive.zip');
      expect(entries[0].isDirectory, isFalse);
      expect(entries[0].sizeBytes, 2048);
      expect(entries[0].modifiedAt, DateTime.utc(2026, 12, 31, 11, 22, 33, 456));
      expect(entries[1].name, 'folder name');
      expect(entries[1].isDirectory, isTrue);
      expect(entries[1].sizeBytes, isNull);
    });

    test('preserves significant spaces in remote names', () {
      final entries = FtpDirectoryListingParser.parseMlsd(
        'type=file;size=1;  leading and trailing.txt ',
      );

      expect(entries.single.name, ' leading and trailing.txt ');
    });

    test('ignores pseudo entries, links, unknown types and malformed records', () {
      final entries = FtpDirectoryListingParser.parseMlsd(
        'type=cdir; .\r\n'
        'type=pdir; ..\r\n'
        'type=OS.unix=slink; target link\r\n'
        'type=unknown; mystery\r\n'
        'type=file;size=-1; negative.bin\r\n'
        'type=file;size=nope; invalid.bin\r\n'
        'type=file;size=1; ../escape.bin\r\n'
        'not-an-mlsd-record\r\n'
        'type=file;size=1;valid.bin\r\n',
      );

      expect(entries.map((entry) => entry.name), ['valid.bin']);
    });

    test('rejects duplicate or malformed facts without failing the listing', () {
      final entries = FtpDirectoryListingParser.parseMlsd(
        'type=file;size=1;size=2; duplicate.bin\r\n'
        'type=file;broken; malformed.bin\r\n'
        'type=file;size=3;good.bin',
      );

      expect(entries.map((entry) => entry.name), ['good.bin']);
    });

    test('ignores entries whose names contain control characters', () {
      final entries = FtpDirectoryListingParser.parseMlsd(
        'type=file;size=1;bad\\tname.txt\\r\\n'
        'type=file;size=2;valid.txt',
      );
      expect(entries.map((entry) => entry.name), ['valid.txt']);
    });

    test('keeps invalid timestamps unknown instead of inventing a date', () {
      final entries = FtpDirectoryListingParser.parseMlsd(
        'type=file;size=4;modify=20260230010203;bad-date.bin\r\n'
        'type=file;size=5;modify=not-a-date;unknown-date.bin',
      );

      expect(entries, hasLength(2));
      expect(entries.every((entry) => entry.modifiedAt == null), isTrue);
    });

    test('returns an immutable list and rejects unsafe base directories', () {
      final entries = FtpDirectoryListingParser.parseMlsd(
        'type=file;size=1;file.bin',
      );

      expect(() => entries.add(entries.single), throwsUnsupportedError);
      expect(
        () => FtpDirectoryListingParser.parseMlsd(
          'type=file;size=1;file.bin',
          directory: '../outside',
        ),
        throwsArgumentError,
      );
    });
  });
}
