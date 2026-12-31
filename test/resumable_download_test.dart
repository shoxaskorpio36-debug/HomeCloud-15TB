import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/resumable_download.dart';
import 'package:homecloud15tb/services/transfer_control.dart';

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

    test('accepts short remote reads and continues from actual byte counts', () async {
      final remote = List<int>.generate(29, (i) => i + 10);
      final readOffsets = <int>[];

      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 10,
        readRemote: ({required int offset, required int length}) async {
          readOffsets.add(offset);
          final count = length < 3 ? length : 3;
          final end = offset + count < remote.length
              ? offset + count
              : remote.length;
          return remote.sublist(offset, end);
        },
      );

      expect(readOffsets, contains(3));
      expect(readOffsets, contains(6));
      expect(await partial.readAsBytes(), remote);
    });

    test('handles a zero-length remote file without requesting data', () async {
      var readCalls = 0;
      final result = await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: 0,
        readRemote: ({required int offset, required int length}) async {
          readCalls++;
          return <int>[];
        },
      );

      expect(readCalls, 0);
      expect(await result.length(), 0);
    });

    test('does not append when the saved partial is already complete', () async {
      final remote = List<int>.generate(18, (i) => i * 2);
      await partial.writeAsBytes(remote);
      final downloadOffsets = <int>[];

      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 6,
        readRemote: ({required int offset, required int length}) async {
          downloadOffsets.add(offset);
          return remote.sublist(offset, offset + length);
        },
      );

      expect(downloadOffsets, isNot(contains(remote.length)));
      expect(await partial.readAsBytes(), remote);
    });

    test('rejects remote content that changes during the transfer', () async {
      final remote = List<int>.generate(20, (i) => i + 1);
      var changed = false;

      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: remote.length,
          chunkSize: 5,
          readRemote: ({required int offset, required int length}) async {
            if (offset >= 5 && !changed) {
              changed = true;
              for (var i = 0; i < remote.length; i++) {
                remote[i] = remote[i] + 1;
              }
            }
            return remote.sublist(offset, offset + length);
          },
        ),
        throwsStateError,
      );

      expect(await partial.exists(), isTrue);
      expect(await partial.length(), remote.length);
    });

    test('rejects a same-size source mutation after the final downloaded chunk', () async {
      final remote = List<int>.generate(23, (i) => i + 11);
      final original = List<int>.of(remote);
      var changedAfterDownload = false;

      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: remote.length,
          chunkSize: 8,
          readRemote: ({required int offset, required int length}) async {
            final end = offset + length < remote.length
                ? offset + length
                : remote.length;
            return remote.sublist(offset, end);
          },
          onProgress: (received, total) {
            if (received == total && !changedAfterDownload) {
              changedAfterDownload = true;
              for (var i = 0; i < remote.length; i++) {
                remote[i] = (remote[i] + 1) % 256;
              }
            }
          },
        ),
        throwsStateError,
      );

      expect(changedAfterDownload, isTrue);
      expect(await partial.readAsBytes(), original);
      expect(await partial.length(), remote.length);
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

    test('truncates an oversized local partial and restarts safely at byte zero', () async {
      final remote = List<int>.generate(17, (i) => i + 30);
      await partial.writeAsBytes(List<int>.filled(25, 99));
      final downloadOffsets = <int>[];

      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 6,
        readRemote: ({required int offset, required int length}) async {
          downloadOffsets.add(offset);
          final end = offset + length < remote.length
              ? offset + length
              : remote.length;
          return remote.sublist(offset, end);
        },
      );

      expect(downloadOffsets.first, 0);
      expect(await partial.readAsBytes(), remote);
    });

    test('keeps the existing partial intact if remote prefix validation fails', () async {
      final savedPrefix = List<int>.generate(12, (i) => i + 1);
      await partial.writeAsBytes(savedPrefix);

      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: 30,
          chunkSize: 6,
          readRemote: ({required int offset, required int length}) async {
            throw SocketException('network lost during prefix verification');
          },
        ),
        throwsA(isA<SocketException>()),
      );

      expect(await partial.readAsBytes(), savedPrefix);
    });

    test('reports absolute progress beginning at the verified resume offset', () async {
      final remote = List<int>.generate(31, (i) => i + 4);
      await partial.writeAsBytes(remote.sublist(0, 13));
      final progress = <int>[];

      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 7,
        readRemote: ({required int offset, required int length}) async {
          final end = offset + length < remote.length
              ? offset + length
              : remote.length;
          return remote.sublist(offset, end);
        },
        onProgress: (received, total) => progress.add(received),
      );

      expect(progress.first, 13);
      expect(progress.last, remote.length);
      expect(progress, orderedEquals(progress.toList()..sort()));
      expect(await partial.readAsBytes(), remote);
    });

    test('honors pause during remote prefix verification without altering the partial', () async {
      final savedPrefix = List<int>.generate(12, (i) => i + 1);
      await partial.writeAsBytes(savedPrefix);
      final control = TransferControl();

      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: 24,
          chunkSize: 4,
          control: control,
          readRemote: ({required int offset, required int length}) async {
            control.requestPause();
            return savedPrefix.sublist(offset, offset + length);
          },
        ),
        throwsA(isA<TransferPauseRequested>()),
      );

      expect(await partial.readAsBytes(), savedPrefix);
      // A paused verification must release the per-file writer lock.
      final resumed = await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: savedPrefix.length,
        chunkSize: 4,
        readRemote: ({required int offset, required int length}) async =>
            savedPrefix.sublist(offset, offset + length),
      );
      expect(await resumed.readAsBytes(), savedPrefix);
    });

    test('honors pause during final integrity verification and keeps the complete partial', () async {
      final remote = List<int>.generate(16, (i) => i + 3);
      final control = TransferControl();

      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: remote.length,
          chunkSize: 4,
          control: control,
          onProgress: (received, total) {
            if (received == total) control.requestPause();
          },
          readRemote: ({required int offset, required int length}) async =>
              remote.sublist(offset, offset + length),
        ),
        throwsA(isA<TransferPauseRequested>()),
      );

      expect(await partial.readAsBytes(), remote);
      final resumed = await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 4,
        readRemote: ({required int offset, required int length}) async =>
            remote.sublist(offset, offset + length),
      );
      expect(await resumed.readAsBytes(), remote);
    });

    test('rejects a second writer targeting the same partial file', () async {
      final remote = <int>[1, 2, 3, 4];
      final readStarted = Completer<void>();
      final releaseRead = Completer<void>();

      final firstDownload = ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 4,
        readRemote: ({required int offset, required int length}) async {
          if (!readStarted.isCompleted) readStarted.complete();
          await releaseRead.future;
          return remote.sublist(offset, offset + length);
        },
      );

      await readStarted.future;
      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: remote.length,
          chunkSize: 4,
          readRemote: ({required int offset, required int length}) async =>
              remote.sublist(offset, offset + length),
        ),
        throwsStateError,
      );

      releaseRead.complete();
      await firstDownload;
      expect(await partial.readAsBytes(), remote);
    });

    test('releases the partial-file lock after argument validation fails', () async {
      final remote = <int>[4, 8, 15, 16];

      await expectLater(
        ResumableDownloadWriter.download(
          partialFile: partial,
          remoteSize: -1,
          chunkSize: 2,
          readRemote: ({required int offset, required int length}) async =>
              remote.sublist(offset, offset + length),
        ),
        throwsArgumentError,
      );

      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 2,
        readRemote: ({required int offset, required int length}) async =>
            remote.sublist(offset, offset + length),
      );

      expect(await partial.readAsBytes(), remote);
    });

    test('resumes correctly after multiple consecutive network interruptions', () async {
      final remote = List<int>.generate(53, (i) => (i * 7) % 256);
      final failedOffsets = <int>{10, 20, 30};
      final observedOffsets = <int>[];
      var interruptionCount = 0;

      for (final expectedOffset in <int>[0, 10, 20]) {
        await expectLater(
          ResumableDownloadWriter.download(
            partialFile: partial,
            remoteSize: remote.length,
            chunkSize: 10,
            readRemote: ({required int offset, required int length}) async {
              observedOffsets.add(offset);
              if (offset == expectedOffset + 10 &&
                  failedOffsets.remove(offset)) {
                interruptionCount++;
                throw SocketException('repeated simulated interruption');
              }
              final end = offset + length < remote.length
                  ? offset + length
                  : remote.length;
              return remote.sublist(offset, end);
            },
          ),
          throwsA(isA<SocketException>()),
        );
        expect(await partial.length(), expectedOffset + 10);
      }

      // Final attempt must resume at the exact persisted offset and finish.
      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 10,
        readRemote: ({required int offset, required int length}) async {
          observedOffsets.add(offset);
          final end = offset + length < remote.length
              ? offset + length
              : remote.length;
          return remote.sublist(offset, end);
        },
      );

      expect(interruptionCount, 3);
      expect(observedOffsets, containsAll(<int>[0, 10, 20, 30]));
      expect(await partial.readAsBytes(), remote);
    });

    test('honors pause after persisting the in-flight chunk and resumes', () async {
      final remote = List<int>.generate(30, (i) => i + 1);
      final control = TransferControl();
      final readStarted = Completer<void>();
      final releaseRead = Completer<void>();

      final pausedDownload = ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 10,
        control: control,
        readRemote: ({required int offset, required int length}) async {
          if (offset == 0) {
            readStarted.complete();
            await releaseRead.future;
          }
          return remote.sublist(offset, offset + length);
        },
      );

      await readStarted.future;
      control.requestPause();
      releaseRead.complete();

      await expectLater(pausedDownload, throwsA(isA<TransferPauseRequested>()));
      expect(await partial.readAsBytes(), remote.sublist(0, 10));

      final resumedOffsets = <int>[];
      await ResumableDownloadWriter.download(
        partialFile: partial,
        remoteSize: remote.length,
        chunkSize: 10,
        readRemote: ({required int offset, required int length}) async {
          resumedOffsets.add(offset);
          return remote.sublist(offset, offset + length);
        },
      );

      // The writer first re-reads the saved prefix from byte zero to verify
      // it still matches the remote file, then resumes appending at byte 10.
      expect(resumedOffsets, containsAll(<int>[0, 10, 20]));
      expect(resumedOffsets, contains(10));
      expect(await partial.readAsBytes(), remote);
    });
  });
}
