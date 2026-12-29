import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/models/transfer_task.dart';
import 'package:homecloud15tb/services/transfer_queue_store.dart';

Map<String, Object?> _validTaskJson(String id) {
  final now = DateTime.utc(2026, 12, 29);
  return TransferTask(
    id: id,
    profileId: 'nas',
    sourcePath: '/phone/$id',
    remotePath: '/backup/$id',
    fileName: id,
    kind: TransferKind.upload,
    status: TransferStatus.queued,
    totalBytes: 10,
    createdAt: now,
    updatedAt: now,
  ).toJson();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('rejects a malformed queue entry instead of silently dropping it', () async {
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonEncode([_validTaskJson('valid'), 'not-a-map']);
    await prefs.setString('home_cloud_transfer_queue_v1', raw);

    final store = TransferQueueStore();
    await expectLater(store.load(), throwsStateError);

    // Reading must not rewrite or erase the original bytes.
    expect(prefs.getString('home_cloud_transfer_queue_v1'), raw);
  });

  test('rejects duplicate task IDs and preserves stored queue', () async {
    final prefs = await SharedPreferences.getInstance();
    final task = _validTaskJson('duplicate');
    final raw = jsonEncode([task, task]);
    await prefs.setString('home_cloud_transfer_queue_v1', raw);

    await expectLater(TransferQueueStore().load(), throwsStateError);
    expect(prefs.getString('home_cloud_transfer_queue_v1'), raw);
  });
}
