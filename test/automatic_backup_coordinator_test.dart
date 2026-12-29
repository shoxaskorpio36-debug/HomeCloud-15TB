import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/services/automatic_backup_coordinator.dart';
import 'package:homecloud15tb/services/automatic_backup_policy.dart';
import 'package:homecloud15tb/services/automatic_backup_run_ledger.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('does not reserve or start outside trusted home network', () async {
    final ledger = AutomaticBackupRunLedger();
    final coordinator = AutomaticBackupCoordinator(ledger: ledger);
    var starts = 0;

    final decision = await coordinator.tryStart(
      enabled: true,
      trustedHomeNetwork: false,
      isVpnConnection: false,
      intervalHours: 12,
      now: DateTime(2026, 12, 29, 10),
      startWorker: () async { starts++; },
    );

    expect(decision.blockReason, AutomaticBackupBlockReason.notAtTrustedHome);
    expect(starts, 0);
    expect(await ledger.runsStartedToday(now: DateTime(2026, 12, 29, 10)), 0);
  });

  test('reserves the daily slot before starting worker', () async {
    final ledger = AutomaticBackupRunLedger();
    final coordinator = AutomaticBackupCoordinator(ledger: ledger);
    final now = DateTime(2026, 12, 29, 10);
    var observedCountInsideWorker = -1;

    final decision = await coordinator.tryStart(
      enabled: true,
      trustedHomeNetwork: true,
      isVpnConnection: false,
      intervalHours: 12,
      now: now,
      startWorker: () async {
        observedCountInsideWorker = await ledger.runsStartedToday(now: now);
      },
    );

    expect(decision.shouldStart, isTrue);
    expect(observedCountInsideWorker, 1);
  });

  test('concurrent coordinator calls cannot exceed two daily starts', () async {
    final first = AutomaticBackupCoordinator(ledger: AutomaticBackupRunLedger());
    final second = AutomaticBackupCoordinator(ledger: AutomaticBackupRunLedger());
    final now = DateTime(2026, 12, 29, 10);
    var starts = 0;

    final decisions = await Future.wait(List.generate(6, (index) {
      final coordinator = index.isEven ? first : second;
      return coordinator.tryStart(
        enabled: true,
        trustedHomeNetwork: true,
        isVpnConnection: false,
        intervalHours: 1,
        now: now.add(Duration(hours: index)),
        startWorker: () async { starts++; },
      );
    }));

    expect(decisions.where((decision) => decision.shouldStart).length, 2);
    expect(starts, 2);
  });

  test('does not start when connected through VPN', () async {
    final coordinator = AutomaticBackupCoordinator(
      ledger: AutomaticBackupRunLedger(),
    );
    var starts = 0;

    final decision = await coordinator.tryStart(
      enabled: true,
      trustedHomeNetwork: true,
      isVpnConnection: true,
      intervalHours: 1,
      now: DateTime(2026, 12, 29, 10),
      startWorker: () async => starts++,
    );

    expect(decision.blockReason, AutomaticBackupBlockReason.vpnConnection);
    expect(starts, 0);
  });

  test('worker startup failure keeps the reserved daily slot consumed', () async {
    final ledger = AutomaticBackupRunLedger();
    final coordinator = AutomaticBackupCoordinator(ledger: ledger);
    final now = DateTime(2026, 12, 29, 10);

    await expectLater(
      coordinator.tryStart(
        enabled: true,
        trustedHomeNetwork: true,
        isVpnConnection: false,
        intervalHours: 1,
        now: now,
        startWorker: () async {
          throw StateError('worker unavailable');
        },
      ),
      throwsStateError,
    );

    expect(await ledger.runsStartedToday(now: now), 1);
    var secondStartAttempted = false;
    final second = await coordinator.tryStart(
      enabled: true,
      trustedHomeNetwork: true,
      isVpnConnection: false,
      intervalHours: 1,
      now: now.add(const Duration(minutes: 1)),
      startWorker: () async { secondStartAttempted = true; },
    );
    expect(second.shouldStart, isFalse);
    expect(second.blockReason, AutomaticBackupBlockReason.intervalNotElapsed);
    expect(secondStartAttempted, isFalse);
  });

}
