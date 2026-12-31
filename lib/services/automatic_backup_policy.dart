/// Pure policy for deciding whether an automatic backup may start.
///
/// The caller must derive [trustedHomeNetwork] from the configured home
/// network identity (not merely from internet/VPN reachability), and must
/// provide the count of automatic runs already started on the current local
/// calendar day. This class performs no networking or scheduling itself.
enum AutomaticBackupBlockReason {
  disabled,
  notAtTrustedHome,
  vpnConnection,
  dailyLimitReached,
  invalidDailyRunCount,
  invalidInterval,
  clockBeforeLastRun,
  intervalNotReached,
}

class AutomaticBackupDecision {
  final bool shouldStart;
  final AutomaticBackupBlockReason? blockReason;

  const AutomaticBackupDecision._(this.shouldStart, this.blockReason);

  const AutomaticBackupDecision.start()
      : this._(true, null);

  const AutomaticBackupDecision.blocked(AutomaticBackupBlockReason reason)
      : this._(false, reason);
}

class AutomaticBackupPolicy {
  AutomaticBackupPolicy._();

  static const int maxRunsPerLocalDay = 2;

  static AutomaticBackupDecision evaluate({
    required bool enabled,
    required bool trustedHomeNetwork,
    required bool isVpnConnection,
    required int automaticRunsStartedToday,
    required int intervalHours,
    required DateTime? lastAutomaticRunAt,
    required DateTime now,
  }) {
    if (!enabled) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.disabled,
      );
    }
    if (!trustedHomeNetwork) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.notAtTrustedHome,
      );
    }
    if (isVpnConnection) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.vpnConnection,
      );
    }
    if (automaticRunsStartedToday < 0) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.invalidDailyRunCount,
      );
    }
    if (automaticRunsStartedToday >= maxRunsPerLocalDay) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.dailyLimitReached,
      );
    }
    if (intervalHours < 1) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.invalidInterval,
      );
    }
    if (lastAutomaticRunAt == null) {
      return const AutomaticBackupDecision.start();
    }
    if (now.isBefore(lastAutomaticRunAt)) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.clockBeforeLastRun,
      );
    }
    if (now.difference(lastAutomaticRunAt) < Duration(hours: intervalHours)) {
      return const AutomaticBackupDecision.blocked(
        AutomaticBackupBlockReason.intervalNotReached,
      );
    }
    return const AutomaticBackupDecision.start();
  }
}
