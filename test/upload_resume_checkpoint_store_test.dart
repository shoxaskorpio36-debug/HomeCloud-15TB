import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/services/upload_resume_checkpoint.dart';
import 'package:homecloud15tb/services/upload_resume_checkpoint_store.dart';

void main() {
  const digestA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const digestB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  UploadResumeCheckpoint checkpoint({
    String id = 'upload-1',
    int offset = 1024,
    String prefix = digestA,
    DateTime? updatedAt,
    String finalFileName = 'backup.bin',
  }) {
    final time = DateTime.utc(2026, 12, 29);
    return UploadResumeCheckpoint(
      transferId: id,
      profileId: 'profile-1',
      hostFingerprint: 'pinned-host-1',
      shareName: 'Media',
      remoteDirectory: '/Incoming',
      finalFileName: finalFileName,
      stagingFileName: UploadResumeCheckpoint.stagingNameFor(id),
      sourcePath: '/storage/emulated/0/backup.bin',
      sourceSize: 4096,
      sourceModifiedMicros: 123456,
      sourceSha256: digestB,
      confirmedOffset: offset,
      confirmedPrefixSha256: prefix,
      chunkSize: 1024 * 1024,
      createdAt: time,
      updatedAt: updatedAt ?? time,
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('UploadResumeCheckpointStore', () {
    test('loads empty when no checkpoint has been saved', () async {
      expect(await UploadResumeCheckpointStore().load(), isEmpty);
    });

    test('persists and restores checkpoint metadata', () async {
      final store = UploadResumeCheckpointStore();
      await store.upsert(checkpoint());
      final restored = await store.load();
      expect(restored, hasLength(1));
      expect(restored.single.toMap(), checkpoint().toMap());
    });

    test('upsert replaces the checkpoint for the same transfer ID', () async {
      final store = UploadResumeCheckpointStore();
      await store.upsert(checkpoint(offset: 1024));
      await store.upsert(checkpoint(offset: 2048, prefix: digestB));
      final restored = await store.load();
      expect(restored, hasLength(1));
      expect(restored.single.confirmedOffset, 2048);
      expect(restored.single.confirmedPrefixSha256, digestB);
    });

    test('rejects confirmed progress rollback', () async {
      final store = UploadResumeCheckpointStore();
      await store.upsert(checkpoint(offset: 2048));
      await expectLater(
        store.upsert(checkpoint(offset: 1024)),
        throwsStateError,
      );
      expect((await store.load()).single.confirmedOffset, 2048);
    });

    test('rejects changing transfer identity for an existing ID', () async {
      final store = UploadResumeCheckpointStore();
      await store.upsert(checkpoint(offset: 1024));
      await expectLater(
        store.upsert(checkpoint(offset: 2048, finalFileName: 'other.bin')),
        throwsStateError,
      );
      expect((await store.load()).single.finalFileName, 'backup.bin');
    });

    test('rejects changing prefix hash without advancing offset', () async {
      final store = UploadResumeCheckpointStore();
      await store.upsert(checkpoint(offset: 1024, prefix: digestA));
      await expectLater(
        store.upsert(checkpoint(offset: 1024, prefix: digestB)),
        throwsStateError,
      );
      expect((await store.load()).single.confirmedPrefixSha256, digestA);
    });

    test('keeps independent transfers and removes metadata only by ID', () async {
      final store = UploadResumeCheckpointStore();
      await store.save([checkpoint(), checkpoint(id: 'upload-2')]);
      await store.removeCheckpoint('upload-1');
      final restored = await store.load();
      expect(restored.map((item) => item.transferId), ['upload-2']);
    });

    test('serializes concurrent upserts from separate store instances', () async {
      final firstStore = UploadResumeCheckpointStore();
      final secondStore = UploadResumeCheckpointStore();
      await Future.wait([
        firstStore.upsert(checkpoint(id: 'parallel-1')),
        secondStore.upsert(checkpoint(id: 'parallel-2')),
      ]);
      final restored = await firstStore.load();
      expect(
        restored.map((item) => item.transferId).toSet(),
        {'parallel-1', 'parallel-2'},
      );
    });

    test('rejects duplicate IDs instead of persisting ambiguous state', () async {
      final store = UploadResumeCheckpointStore();
      await expectLater(
        store.save([checkpoint(), checkpoint()]),
        throwsFormatException,
      );
    });

    test('does not overwrite corrupt persisted metadata as an empty list', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(UploadResumeCheckpointStore.storageKey, '{broken');
      final store = UploadResumeCheckpointStore();
      await expectLater(store.load(), throwsStateError);
      expect(prefs.getString(UploadResumeCheckpointStore.storageKey), '{broken');
    });
  });
}
