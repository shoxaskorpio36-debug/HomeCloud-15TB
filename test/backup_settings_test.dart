import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/backup_settings.dart';

void main() {
  test('backup preferences survive JSON round trip', () {
    final settings = BackupSettings(
      enabled: true,
      photosEnabled: true,
      videosEnabled: false,
      documentsEnabled: true,
      wifiOnly: true,
      intervalHours: 12,
      destinationPath: '/HomeCloud/Phone',
      sourceTreeUris: const ['content://tree/photos', 'content://tree/docs'],
      lastRunAt: DateTime.utc(2026, 12, 28),
    );
    final restored = BackupSettings.fromJson(settings.toJson());
    expect(restored.enabled, isTrue);
    expect(restored.videosEnabled, isFalse);
    expect(restored.intervalHours, 12);
    expect(restored.sourceTreeUris, settings.sourceTreeUris);
    expect(restored.lastRunAt, settings.lastRunAt);
  });

  test('default backup is safely disabled and Wi-Fi only', () {
    const settings = BackupSettings();
    expect(settings.enabled, isFalse);
    expect(settings.wifiOnly, isTrue);
    expect(settings.hasAnyCategory, isTrue);
  });
}
