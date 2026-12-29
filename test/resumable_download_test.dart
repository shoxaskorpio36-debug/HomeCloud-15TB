import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/resumable_download.dart';

void main() {
  group('ResumableDownloadWriter', () {
    late Directory directory;
    late File partial;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('homecloud-download-test-');
      partial = File('${directory.path}/download.part');
    });

    tearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('continues from the exact saved byte offset', () async {
      final remote = List<int>.generate(100, (i) => i);
      await partial.writeAsBytes(remote.sublist(0, 37));
      final offsets = <int>[];

      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 16,
        readRemote: ({required int offset, required int length}) async {
          offsets.add(offset);
          final end = offset + length < remote.length ? offset + length : remote.length;
          return remote.sublist(offset, end);
        },
      );

      expect(offsets, contains(37));
      expect(await partial.readAsBytes(), remote);
    });

    test('preserves partial bytes after interruption and resumes later', () async {
      final remote = List<int>.generate(40, (i) => i + 1);
      var interrupted = false;

      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: remote.length,
          chunkSize: 10,
          readRemote: ({required int offset, required int length}) async {
            if (offset >= 10 && !interrupted) {
              interrupted = true;
              throw SocketException('simulated interruption');
            }
            return remote.sublist(offset, offset + length);
          },
        ),
        throwsA(isA<SocketException>()),
      );
      expect(await partial.length(), 10);

      final offsets = <int>[];
      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 10,
        readRemote: ({required int offset, required int length}) async {
          offsets.add(offset);
          return remote.sublist(offset, offset + length);
        },
      );
      expect(offsets, contains(10));
      expect(await partial.readAsBytes(), remote);
    });

    test('resets only the local partial when its prefix differs', () async {
      final remote = List<int>.generate(24, (i) => i + 5);
      await partial.writeAsBytes(List<int>.filled(12, 0));
      final offsets = <int>[];

      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 8,
        readRemote: ({required int offset, required int length}) async {
          offsets.add(offset);
          return remote.sublist(offset, offset + length);
        },
      );

      expect(offsets.first, 0);
      expect(await partial.readAsBytes(), remote);
    });

    test('rejects empty reads and retains the partial file', () async {
      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: 8,
          chunkSize: 4,
          readRemote: ({required int offset, required int length}) async =>
              offset == 0 ? [1, 2, 3, 4] : <int>[],
        ),
        throwsStateError,
      );
      expect(await partial.readAsBytes(), [1, 2, 3, 4]);
    });

    test('rejects oversized remote reads', () async {
      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: 4,
          chunkSize: 4,
          readRemote: ({required int offset, required int length}) async =>
              [1, 2, 3, 4, 5],
        ),
        throwsStateError,
      );
    });
  });
}
