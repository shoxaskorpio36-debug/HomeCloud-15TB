import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/services/transfer_queue_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('rejects a malformed queue entry instead of silently dropping it', () async {
    final prefs = await SharedPreferences.getInstance();
    const raw = '[{"id":"valid"},{"not":"a task object"}]';
    await prefs.setString('home_cloud_transfer_queue_v1', raw);

    final store = TransferQueueStore();
    await expectLater(store.load(), throwsStateError);

    // Reading must not rewrite or erase the original bytes.
    expect(prefs.getString('home_cloud_transfer_queue_v1'), raw);
  });

  test('rejects duplicate task IDs and preserves stored queue', () async {
    final prefs = await SharedPreferences.getInstance();
    final task = {
      'id': 'duplicate',
      'profileId': 'nas',
      'sourcePath': '/phone/a',
      'remotePath': '/backup/a',
      'fileName': 'a',
      'kind': 'upload',
      'status': 'queued',
      'totalBytes': 10,
      'transferredBytes': 0,
      'attempts': 0,
      'maxAttempts': 3,
      'createdAt': DateTime.utc(2026, 12, 29).toIso8601String(),
      'updatedAt': DateTime.utc(2026, 12, 29).toIso8601String(),
    };
    final raw = jsonEncode([task, task]);
    await prefs.setString('home_cloud_transfer_queue_v1', raw);

    await expectLater(TransferQueueStore().load(), throwsStateError);
    expect(prefs.getString('home_cloud_transfer_queue_v1'), raw);
  });
}
