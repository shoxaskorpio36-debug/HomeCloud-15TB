import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/automatic_backup_policy.dart';

void main() {
  final now = DateTime(2026, 12, 29, 18);

  AutomaticBackupDecision evaluate({
    bool enabled = true,
    bool trustedHomeNetwork = true,
    bool isVpnConnection = false,
    int runsToday = 0,
    int intervalHours = 24,
    DateTime? lastRunAt,
    DateTime? at,
  }) => AutomaticBackupPolicy.evaluate(
        enabled: enabled,
        trustedHomeNetwork: trustedHomeNetwork,
        isVpnConnection: isVpnConnection,
        automaticRunsStartedToday: runsToday,
        intervalHours: intervalHours,
        lastAutomaticRunAt: lastRunAt,
        now: at ?? now,
      );

  test('starts first automatic run at trusted home without VPN', () {
    expect(evaluate().shouldStart, isTrue);
  });

  test('disabled automation never starts', () {
    expect(evaluate(enabled: false).blockReason,
        AutomaticBackupBlockReason.disabled);
  });

  test('remote and VPN connections cannot trigger automatic backup', () {
    expect(evaluate(trustedHomeNetwork: false).blockReason,
        AutomaticBackupBlockReason.notAtTrustedHome);
    expect(evaluate(isVpnConnection: true).blockReason,
        AutomaticBackupBlockReason.vpnConnection);
  });

  test('daily cap blocks third run but permits second', () {
    expect(evaluate(runsToday: 1).shouldStart, isTrue);
    expect(evaluate(runsToday: 2).blockReason,
        AutomaticBackupBlockReason.dailyLimitReached);
  });

  test('missed due run can start after returning home if quota remains', () {
    final yesterday = now.subtract(const Duration(hours: 25));
    expect(evaluate(
      trustedHomeNetwork: true,
      runsToday: 1,
      lastRunAt: yesterday,
    ).shouldStart, isTrue);
    expect(evaluate(
      trustedHomeNetwork: false,
      runsToday: 1,
      lastRunAt: yesterday,
    ).blockReason, AutomaticBackupBlockReason.notAtTrustedHome);
  });

  test('does not start before configured interval elapses', () {
    expect(evaluate(
      intervalHours: 12,
      lastRunAt: now.subtract(const Duration(hours: 11, minutes: 59)),
    ).blockReason, AutomaticBackupBlockReason.intervalNotReached);
    expect(evaluate(
      intervalHours: 12,
      lastRunAt: now.subtract(const Duration(hours: 12)),
    ).shouldStart, isTrue);
  });

  test('invalid counters, interval and backward clock fail closed', () {
    expect(evaluate(runsToday: -1).blockReason,
        AutomaticBackupBlockReason.invalidDailyRunCount);
    expect(evaluate(intervalHours: 0).blockReason,
        AutomaticBackupBlockReason.invalidInterval);
    expect(evaluate(lastRunAt: now.add(const Duration(minutes: 1))).blockReason,
        AutomaticBackupBlockReason.clockBeforeLastRun);
  });
}
