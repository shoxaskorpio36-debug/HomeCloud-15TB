import 'dart:async';

import 'automatic_backup_policy.dart';
import 'automatic_backup_run_ledger.dart';

/// Serializes policy evaluation and daily-slot reservation before handing work
/// to the platform worker. The actual network/WorkManager integration remains
/// the caller's responsibility.
class AutomaticBackupCoordinator {
  static Future<void> _reservationTail = Future<void>.value();

  final AutomaticBackupRunLedger ledger;

  const AutomaticBackupCoordinator({required this.ledger});

  Future<T> _serializeReservation<T>(Future<T> Function() action) {
    final result = _reservationTail.then((_) => action());
    _reservationTail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<AutomaticBackupDecision> tryStart({
    required bool enabled,
    required bool trustedHomeNetwork,
    required bool isVpnConnection,
    required int intervalHours,
    required DateTime now,
    required Future<void> Function() startWorker,
  }) async {
    final decision = await _serializeReservation(() async {
      final count = await ledger.runsStartedToday(now: now);
      final lastRun = await ledger.lastStartedAt();
      final evaluated = AutomaticBackupPolicy.evaluate(
        enabled: enabled,
        trustedHomeNetwork: trustedHomeNetwork,
        isVpnConnection: isVpnConnection,
        automaticRunsStartedToday: count,
        intervalHours: intervalHours,
        lastAutomaticRunAt: lastRun,
        now: now,
      );
      if (!evaluated.shouldStart) return evaluated;

      final reserved = await ledger.recordStart(now: now);
      if (!reserved) {
        return const AutomaticBackupDecision.blocked(
          AutomaticBackupBlockReason.dailyLimitReached,
        );
      }
      return evaluated;
    });

    if (!decision.shouldStart) return decision;

    // Reservation is durable before invoking the worker. If worker startup
    // fails, the slot remains consumed to preserve the hard daily cap.
    await startWorker();
    return decision;
  }
}
