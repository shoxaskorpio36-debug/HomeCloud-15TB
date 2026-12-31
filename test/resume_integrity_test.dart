import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/resume_integrity.dart';

void main() {
  group('ResumeIntegrity', () {
    late Directory directory;
    late File partial;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('homecloud-resume-test-');
      partial = File('${directory.path}/partial.part');
    });

    tearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('matches a local prefix when remote reads return short chunks', () async {
      final bytes = List<int>.generate(97, (index) => index % 251);
      await partial.writeAsBytes(bytes);
      final calls = <(int, int)>[];

      final matches = await ResumeIntegrity.localPrefixMatchesRemote(
        localFile: partial,
        readRemote: ({required int offset, required int length}) async {
          calls.add((offset, length));
          final end = (offset + 7 < bytes.length) ? offset + 7 : bytes.length;
          return bytes.sublist(offset, end);
        },
        length: bytes.length,
        chunkSize: 32,
      );

      expect(matches, isTrue);
      expect(calls.length, greaterThan(1));
      expect(calls.first, (0, 32));
    });

    test('rejects a local partial file shorter than the requested prefix', () async {
      await partial.writeAsBytes([1, 2, 3]);
      await expectLater(
        ResumeIntegrity.hashLocalPrefix(partial, 4),
        throwsStateError,
      );
    });

    test('hashes only the requested local prefix', () async {
      await partial.writeAsBytes([1, 2, 3, 4, 5]);
      final prefixHash = await ResumeIntegrity.hashLocalPrefix(partial, 3);
      final expectedHash = await ResumeIntegrity.hashLocalPrefix(
        File('${directory.path}/expected.part')
          ..writeAsBytesSync([1, 2, 3]),
        3,
      );
      expect(prefixHash, expectedHash);
    });

    test('rejects a partial prefix that differs from the remote file', () async {
      await partial.writeAsBytes([1, 2, 3, 4]);
      final matches = await ResumeIntegrity.localPrefixMatchesRemote(
        localFile: partial,
        readRemote: ({required int offset, required int length}) async =>
            [1, 2, 3, 9].sublist(offset, offset + length),
        length: 4,
      );
      expect(matches, isFalse);
    });

    test('rejects an empty remote read before the requested prefix ends', () async {
      await expectLater(
        ResumeIntegrity.hashRemotePrefix(
          ({required int offset, required int length}) async => <int>[],
          10,
        ),
        throwsStateError,
      );
    });

    test('rejects a server response larger than the requested range', () async {
      await expectLater(
        ResumeIntegrity.hashRemotePrefix(
          ({required int offset, required int length}) async =>
              List<int>.filled(length + 1, 1),
          10,
          chunkSize: 4,
        ),
        throwsStateError,
      );
    });

    test('hashes an empty prefix consistently', () async {
      await partial.create();
      final localHash = await ResumeIntegrity.hashLocalPrefix(partial, 0);
      final remoteHash = await ResumeIntegrity.hashRemotePrefix(
        ({required int offset, required int length}) async => <int>[],
        0,
      );
      expect(localHash, remoteHash);
    });

    test('rejects invalid lengths and chunk sizes', () async {
      await expectLater(
        ResumeIntegrity.hashRemotePrefix(
          ({required int offset, required int length}) async => <int>[],
          -1,
        ),
        throwsArgumentError,
      );
      await expectLater(
        ResumeIntegrity.hashRemotePrefix(
          ({required int offset, required int length}) async => <int>[],
          1,
          chunkSize: 0,
        ),
        throwsArgumentError,
      );
    });
  });
}
