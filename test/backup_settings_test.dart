import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/backup_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/services/backup_settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));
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

  test('backup settings store persists configuration across loads', () async {
    final store = BackupSettingsStore();
    final settings = BackupSettings(
      enabled: true,
      photosEnabled: true,
      videosEnabled: false,
      documentsEnabled: true,
      wifiOnly: true,
      notifyOnSuccess: false,
      notifyOnDisconnect: true,
      intervalHours: 12,
      destinationPath: 'Devices/Phone/Photos',
      sourceTreeUris: const ['content://tree/DCIM'],
      lastRunAt: DateTime.utc(2026, 12, 29, 10),
    );

    await store.save(settings);
    final restored = await store.load();

    expect(restored.enabled, isTrue);
    expect(restored.photosEnabled, isTrue);
    expect(restored.videosEnabled, isFalse);
    expect(restored.documentsEnabled, isTrue);
    expect(restored.notifyOnSuccess, isFalse);
    expect(restored.intervalHours, 12);
    expect(restored.destinationPath, 'Devices/Phone/Photos');
    expect(restored.sourceTreeUris, ['content://tree/DCIM']);
    expect(restored.lastRunAt, settings.lastRunAt);
  });

  test('corrupt persisted settings fall back to safely disabled defaults', () async {
    SharedPreferences.setMockInitialValues({
      'home_cloud_backup_settings_v1': '{invalid',
    });

    final restored = await BackupSettingsStore().load();

    expect(restored.enabled, isFalse);
    expect(restored.wifiOnly, isTrue);
  });

}
