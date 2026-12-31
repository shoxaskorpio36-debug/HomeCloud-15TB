import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/automatic_backup_run_ledger.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('persists at most two automatic starts per local day', () async {
    final ledger = AutomaticBackupRunLedger();
    final now = DateTime(2026, 12, 29, 9);

    expect(await ledger.runsStartedToday(now: now), 0);
    expect(await ledger.recordStart(now: now), isTrue);
    expect(await ledger.recordStart(now: now.add(const Duration(hours: 1))), isTrue);
    expect(await ledger.recordStart(now: now.add(const Duration(hours: 2))), isFalse);
    expect(await ledger.runsStartedToday(now: now), 2);
    expect(await ledger.lastStartedAt(), now.add(const Duration(hours: 1)));
  });

  test('resets the count on the next local calendar day', () async {
    final ledger = AutomaticBackupRunLedger();
    final firstDay = DateTime(2026, 12, 29, 23, 50);
    expect(await ledger.recordStart(now: firstDay), isTrue);
    expect(await ledger.recordStart(now: firstDay), isTrue);
    expect(await ledger.recordStart(
      now: DateTime(2026, 12, 30, 0, 5),
    ), isTrue);
    expect(await ledger.runsStartedToday(now: DateTime(2026, 12, 30)), 1);
  });

  test('concurrent start reservations cannot exceed daily cap', () async {
    final ledger = AutomaticBackupRunLedger();
    final now = DateTime(2026, 12, 29, 12);
    final results = await Future.wait(List.generate(
      8,
      (index) => ledger.recordStart(now: now.add(Duration(seconds: index))),
    ));

    expect(results.where((accepted) => accepted).length, 2);
    expect(await ledger.runsStartedToday(now: now), 2);
  });

  test('separate ledger instances share serialized daily reservations', () async {
    final first = AutomaticBackupRunLedger();
    final second = AutomaticBackupRunLedger();
    final now = DateTime(2026, 12, 29, 12);
    final results = await Future.wait([
      first.recordStart(now: now),
      second.recordStart(now: now.add(const Duration(seconds: 1))),
      first.recordStart(now: now.add(const Duration(seconds: 2))),
      second.recordStart(now: now.add(const Duration(seconds: 3))),
    ]);
    expect(results.where((accepted) => accepted).length, 2);
    expect(await first.runsStartedToday(now: now), 2);
  });

  test('corrupt negative persisted count fails closed', () async {
    final now = DateTime(2026, 12, 29, 12);
    SharedPreferences.setMockInitialValues({
      'home_cloud_auto_backup_local_date_v1': '2026-12-29',
      'home_cloud_auto_backup_runs_today_v1': -1,
    });
    final ledger = AutomaticBackupRunLedger();
    expect(await ledger.runsStartedToday(now: now), 0);
    expect(await ledger.recordStart(now: now), isFalse);
  });
}
