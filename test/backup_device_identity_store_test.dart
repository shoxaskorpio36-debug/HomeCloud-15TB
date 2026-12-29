import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:homecloud15tb/services/backup_device_identity_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('creates and persists one stable unique device ID', () async {
    final store = BackupDeviceIdentityStore();
    final first = await store.loadOrCreate(defaultName: 'Samsung S22 Ultra');
    final second = await BackupDeviceIdentityStore().loadOrCreate(
      defaultName: 'A different name',
    );

    expect(first.deviceId, matches(RegExp(r'^DEV-[A-F0-9]{32}$')));
    expect(second.deviceId, first.deviceId);
    expect(second.displayName, 'Samsung S22 Ultra');
  });

  test('renaming changes label but never changes device ID', () async {
    final store = BackupDeviceIdentityStore();
    final original = await store.loadOrCreate(
      defaultName: 'Android device',
    );

    final renamed = await store.rename('My phone');
    final reloaded = await BackupDeviceIdentityStore().loadOrCreate();

    expect(renamed.deviceId, original.deviceId);
    expect(renamed.displayName, 'My phone');
    expect(reloaded.deviceId, original.deviceId);
    expect(reloaded.displayName, 'My phone');
  });

  test('rejects corrupted identity instead of silently creating a new ID',
      () async {
    SharedPreferences.setMockInitialValues({
      'home_cloud_backup_device_identity_v1': '{"deviceId":"invalid"}',
    });

    await expectLater(
      BackupDeviceIdentityStore().loadOrCreate(),
      throwsA(isA<StateError>()),
    );
  });

  test('rejects empty device display name', () async {
    await expectLater(
      BackupDeviceIdentityStore().loadOrCreate(defaultName: '  '),
      throwsArgumentError,
    );
  });
}
